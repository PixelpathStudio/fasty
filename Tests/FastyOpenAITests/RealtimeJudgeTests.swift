import FastyCore
@testable import FastyOpenAI
import Foundation
import Synchronization
import Testing

// MARK: - Fake Realtime server

/// How the fake server answers one `response.create`.
enum FakeReply: Sendable {
    /// Streams `args` in pieces: the first `firstChunk` characters, then `gap`, then the rest.
    case answer(String, firstChunk: Int = 24, gap: Duration = .milliseconds(5), usage: JSONValue? = nil)
    /// Answers only after `delay`.
    case delayed(Duration, String)
    /// Never answers.
    case silent
    /// An `error` event naming the create's event id.
    case error
}

final class FakeTransport: RealtimeTransport, Sendable {
    struct State {
        var sent: [JSONValue] = []
        var raw: [String] = []
        var closed = false
        var items = 0
        var responses = 0
        var doneEmitted = 0
    }

    let state = Mutex(State())
    let policy: @Sendable (_ phase: String) -> FakeReply
    let appendDelay: Duration?
    let openFails: Bool
    let continuation: AsyncStream<JSONValue>.Continuation
    let events: AsyncStream<JSONValue>

    init(policy: @escaping @Sendable (String) -> FakeReply, appendDelay: Duration? = nil, openFails: Bool = false) {
        self.policy = policy
        self.appendDelay = appendDelay
        self.openFails = openFails
        (events, continuation) = AsyncStream.makeStream(of: JSONValue.self)
    }

    var sent: [JSONValue] { state.withLock { $0.sent } }
    var raw: [String] { state.withLock { $0.raw } }
    var closed: Bool { state.withLock { $0.closed } }
    func sent(_ type: String) -> [JSONValue] { sent.filter { $0["type"]?.stringValue == type } }

    func open() async throws {
        if openFails { throw RealtimeTransportError.handshake("test") }
    }

    func sendText(_ text: String) async throws {
        state.withLock { $0.raw.append(text) }
        try await send(JSONValue.parse(text))
    }

    func close() {
        state.withLock { $0.closed = true }
        continuation.finish()
    }

    func emit(_ ev: JSONValue) { continuation.yield(ev) }

    func send(_ ev: JSONValue) async throws {
        if state.withLock({ $0.closed }) { throw RealtimeTransportError.closed }
        state.withLock { $0.sent.append(ev) }
        switch ev["type"]?.stringValue {
        case "input_audio_buffer.append":
            if let appendDelay { try? await Task.sleep(for: appendDelay) }
        case "input_audio_buffer.commit":
            let n = state.withLock { s -> Int in s.items += 1; return s.items }
            emit(["type": "input_audio_buffer.committed", "item_id": .string("item_\(n)"), "previous_item_id": nil])
        case "response.create":
            let n = state.withLock { s -> Int in s.responses += 1; return s.responses }
            let rid = "resp_\(n)"
            let meta = ev["response"]?["metadata"] ?? .null
            emit(["type": "response.created", "response": ["id": .string(rid), "status": "in_progress", "metadata": meta]])
            let reply = policy(meta["phase"]?.stringValue ?? "")
            let eid = ev["event_id"] ?? .null
            Task { await self.play(reply, rid: rid, eventID: eid) }
        default:
            break
        }
    }

    private func play(_ reply: FakeReply, rid: String, eventID: JSONValue) async {
        switch reply {
        case .silent:
            return
        case .error:
            emit(["type": "error", "error": ["type": "server_error", "code": "server_error", "message": "boom", "event_id": eventID]])
        case .delayed(let d, let args):
            try? await Task.sleep(for: d)
            await play(.answer(args), rid: rid, eventID: eventID)
        case .answer(let args, let first, let gap, let usage):
            let head = String(args.prefix(first)), tail = String(args.dropFirst(first))
            emit(["type": "response.function_call_arguments.delta", "response_id": .string(rid), "delta": .string(head)])
            try? await Task.sleep(for: gap)
            if state.withLock({ $0.closed }) { return }
            if !tail.isEmpty { emit(["type": "response.function_call_arguments.delta", "response_id": .string(rid), "delta": .string(tail)]) }
            emit(["type": "response.function_call_arguments.done", "response_id": .string(rid), "arguments": .string(args)])
            state.withLock { $0.doneEmitted += 1 }
            emit(["type": "response.done", "response": ["id": .string(rid), "status": "completed", "usage": usage ?? Self.usage]])
        }
    }

    static let usage: JSONValue = [
        "input_tokens": 1500, "output_tokens": 40,
        "input_token_details": ["audio_tokens": 1000, "text_tokens": 500, "cached_tokens": 400,
                                "cached_tokens_details": ["text_tokens": 400, "audio_tokens": 0]],
    ]
}

final class Recorder<T: Sendable>: Sendable {
    let values = Mutex<[T]>([])
    func add(_ v: T) { values.withLock { $0.append(v) } }
    var all: [T] { values.withLock { $0 } }
}

final class FakeClock: Sendable {
    let t = Mutex<Double>(1000)
    func now() -> Double { t.withLock { $0 } }
    func advance(_ s: Double) { t.withLock { $0 += s } }
}

final class Flag: Sendable {
    let v: Mutex<Bool>
    init(_ b: Bool) { v = Mutex(b) }
    var value: Bool { v.withLock { $0 } }
    func set(_ b: Bool) { v.withLock { $0 = b } }
}

struct Rig {
    let judge: RealtimeJudge
    let transports: Recorder<FakeTransport>
    let states: Recorder<JudgeConnectionState>
    let costs: Recorder<Double>
    let late: Recorder<JudgeDecision>
    let clock: FakeClock
    let allowed: Flag

    var t0: FakeTransport { transports.all[0] }
}

let yesArgs = #"{"for_fasty":"yes","kind":"task","target_task":0,"transcript_ok":true,"front":true,"cue":"imperative","request":"open my calendar"}"#
let noArgs = #"{"for_fasty":"no","kind":"chat","target_task":0,"transcript_ok":true,"front":false,"cue":"none","request":""}"#

func makeRig(model: String = "gpt-realtime-2.1-mini", budget: Duration = .milliseconds(700), lateLimit: Duration = .seconds(2),
             rotateAfter: Duration = .seconds(55 * 60), forceRotateAfter: Duration = .seconds(58 * 60),
             backoff: [Duration] = [.milliseconds(20)], allowed: Bool = true, appendDelay: Duration? = nil,
             openFails: Int = 0, policy: @escaping @Sendable (String) -> FakeReply = { _ in .answer(yesArgs) }) -> Rig {
    let transports = Recorder<FakeTransport>()
    let states = Recorder<JudgeConnectionState>()
    let costs = Recorder<Double>()
    let late = Recorder<JudgeDecision>()
    let clock = FakeClock()
    let flag = Flag(allowed)
    let judge = RealtimeJudge(
        transportFactory: {
            let t = FakeTransport(policy: policy, appendDelay: appendDelay, openFails: transports.all.count < openFails)
            transports.add(t)
            return t
        },
        model: model, onCost: { costs.add($0) }, onState: { states.add($0) }, allowed: { flag.value },
        budget: budget, lateLimit: lateLimit, rotateAfter: rotateAfter, forceRotateAfter: forceRotateAfter,
        backoff: backoff, tick: nil, now: { clock.now() }, log: { if ProcessInfo.processInfo.environment["JLOG"] != nil { print(ContinuousClock.now, $0) } }, onLate: { _, d in late.add(d) })
    return Rig(judge: judge, transports: transports, states: states, costs: costs, late: late, clock: clock, allowed: flag)
}

func eventually(_ timeout: Duration = .seconds(2), _ cond: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + timeout
    while ContinuousClock.now < end {
        if await cond() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await cond()
}

let second = Data(repeating: 1, count: 48_000)

// MARK: - Tests

@Suite("Realtime judge")
struct RealtimeJudgeTests {
    @Test func sessionUpdateContents() async throws {
        let rig = makeRig()
        await rig.judge.start()
        #expect(await rig.judge.state == .ready)
        let raw = try #require(rig.t0.raw.first)
        let ev = try JSONValue.parse(raw)
        #expect(ev["type"]?.stringValue == "session.update")
        let s = try #require(ev["session"])
        #expect(s["type"]?.stringValue == "realtime")
        #expect(s["output_modalities"] == ["text"])
        #expect(s["audio"]?["input"]?["turn_detection"] == .null)
        #expect(s["audio"]?["input"]?["format"] == ["type": "audio/pcm", "rate": 24000])
        #expect(s["audio"]?["input"]?["noise_reduction"]?["type"]?.stringValue == "far_field")
        #expect(s["audio"]?["input"]?["transcription"] == .null)
        #expect(s["instructions"]?.stringValue == RealtimeJudge.instructions)
        let tool = try #require(s["tools"]?[0])
        #expect(tool["name"]?.stringValue == "decide")
        let order = ["for_fasty", "kind", "target_task", "transcript_ok", "front", "cue", "request"]
        #expect(tool["parameters"]?["required"] == .array(order.map { .string($0) }))
        // Properties keep their order on the wire (the decision streams first).
        let props = try #require(raw.range(of: "\"properties\":"))
        let positions = order.map { raw.range(of: "\"\($0)\":", range: props.upperBound..<raw.endIndex)!.lowerBound }
        #expect(positions == positions.sorted())
        // Byte-stable prefix across sessions.
        let rig2 = makeRig()
        await rig2.judge.start()
        #expect(rig2.t0.raw.first == raw)
        // Headset: near field.
        await rig.judge.setNoiseReduction(.nearField)
        #expect(await eventually { rig.t0.sent("session.update").count == 2 })
        #expect(rig.t0.sent("session.update").last?["session"]?["audio"]?["input"]?["noise_reduction"]?["type"]?.stringValue == "near_field")
    }

    @Test func appendCommitAndItemMapping() async throws {
        let rig = makeRig()
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        await rig.judge.commitChunk(utterance: u)
        await rig.judge.append(utterance: u, pcm16: Data(repeating: 2, count: 9_600))
        let first = Recorder<ForFasty>()
        let v = await rig.judge.decide(utterance: u, context: JudgeContext(macTranscript: "open my calendar")) { first.add($0) }
        guard case .decided(let d) = v else { Issue.record("expected decided, got \(v)"); return }
        #expect(d.forFasty == .yes && d.kind == .task && d.request == "open my calendar" && d.complete)
        #expect(first.all == [.yes])
        let bytes = rig.t0.sent("input_audio_buffer.append").compactMap { $0["audio"]?.stringValue.flatMap { Data(base64Encoded: $0) }?.count }.reduce(0, +)
        #expect(bytes == 48_000 + 9_600)
        #expect(rig.t0.sent("input_audio_buffer.commit").count == 2)
        let create = try #require(rig.t0.sent("response.create").last?["response"])
        #expect(create["conversation"]?.stringValue == "none")
        #expect(create["tool_choice"] == ["type": "function", "name": "decide"])
        #expect(create["max_output_tokens"] == 400)
        #expect(create["output_modalities"] == ["text"])
        #expect(create["metadata"]?["phase"]?.stringValue == "final")
        #expect(create["metadata"]?["utterance"]?.stringValue == u.uuidString)
        let input = try #require(create["input"]?.arrayValue)
        #expect(input.count == 3)
        #expect(input[0] == ["type": "item_reference", "id": "item_1"])
        #expect(input[1] == ["type": "item_reference", "id": "item_2"])
        #expect(input[2]["content"]?[0]?["text"]?.stringValue?.contains("open my calendar") == true)
        // Order on the wire: audio, commit, audio, commit, ask.
        let types = rig.t0.sent.compactMap { $0["type"]?.stringValue }.filter { $0 != "session.update" }
        #expect(Array(types.prefix(5)) == ["input_audio_buffer.append", "input_audio_buffer.commit", "input_audio_buffer.append", "input_audio_buffer.commit", "response.create"])
    }

    @Test func earlyAskThenFinalCancelsEarly() async throws {
        let rig = makeRig { $0 == "early" ? .silent : .answer(yesArgs) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        await rig.judge.commitChunk(utterance: u)
        await rig.judge.askEarly(utterance: u, context: JudgeContext())
        #expect(await eventually { rig.t0.sent("response.create").count == 1 })
        let early = try #require(rig.t0.sent("response.create").first?["response"])
        #expect(early["metadata"]?["phase"]?.stringValue == "early")
        #expect(early["input"]?.arrayValue?.count == 2)
        try await Task.sleep(for: .milliseconds(30))
        await rig.judge.append(utterance: u, pcm16: second)
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(v == .decided(DecisionStreamParser.validate(yesArgs)))
        let types = rig.t0.sent.compactMap { $0["type"]?.stringValue }
        let cancel = try #require(types.firstIndex(of: "response.cancel"))
        #expect(cancel < types.lastIndex(of: "response.create")!)
        #expect(rig.t0.sent("response.cancel").first?["response_id"]?.stringValue == "resp_1")
    }

    @Test func firstFieldFiresBeforeDone() async {
        let rig = makeRig { _ in .answer(yesArgs, firstChunk: 22, gap: .milliseconds(150)) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        let before = Recorder<Bool>()
        let t = rig.t0
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in before.add(t.state.withLock { $0.doneEmitted == 0 }) }
        #expect(before.all == [true])
        if case .decided(let d) = v { #expect(d.forFasty == .yes) } else { Issue.record("\(v)") }
    }

    @Test func noSendsResponseCancel() async {
        let rig = makeRig { _ in .answer(noArgs, firstChunk: 20, gap: .milliseconds(900)) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        let start = ContinuousClock.now
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(start.duration(to: .now) < .milliseconds(750))
        if case .decided(let d) = v { #expect(d.forFasty == .no) } else { Issue.record("\(v)") }
        #expect(await eventually { rig.t0.sent("response.cancel").first?["response_id"]?.stringValue == "resp_1" })
    }

    @Test func malformedArgumentsAreMalformed() async {
        let rig = makeRig { _ in .answer(#"{"for_fasty":"yes","kind":"teleport"}"#) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(v == .decided(.malformed))
    }

    @Test func aCutOffAnswerKeepsItsFields() async {
        let rig = makeRig { _ in .answer(#"{"for_fasty":"yes","kind":"task","target_task":0,"transcript_ok":true,"front":false,"cue":"imperative","request":"write back saying that the"#) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        if case .decided(let d) = v {
            #expect(d.forFasty == .yes && d.kind == .task && d.request == nil && d.transcriptOK == true)
        } else { Issue.record("\(v)") }
    }

    @Test func budgetExceededIsLateAndLateAnswerIsDelivered() async {
        let rig = makeRig(budget: .milliseconds(100)) { _ in .delayed(.milliseconds(900), yesArgs) }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        let start = ContinuousClock.now
        let first = Recorder<ForFasty>()
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { first.add($0) }
        #expect(v == .late)
        #expect(start.duration(to: .now) < .milliseconds(750))
        #expect(await eventually { rig.late.all.first?.forFasty == .yes })
        #expect(first.all.isEmpty)
        // Its item is deleted once the late answer is in.
        #expect(await eventually { rig.t0.sent("conversation.item.delete").count == 1 })
    }

    @Test func itemsDeletedAfterDecideAndDiscard() async throws {
        let rig = makeRig()
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        await rig.judge.commitChunk(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        _ = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(await eventually { Set(rig.t0.sent("conversation.item.delete").compactMap { $0["item_id"]?.stringValue }) == ["item_1", "item_2"] })

        let w = UUID()
        await rig.judge.begin(utterance: w)
        await rig.judge.append(utterance: w, pcm16: second)
        await rig.judge.commitChunk(utterance: w)
        try await Task.sleep(for: .milliseconds(50))
        await rig.judge.append(utterance: w, pcm16: second)
        await rig.judge.discard(utterance: w)
        #expect(await eventually { rig.t0.sent("conversation.item.delete").contains { $0["item_id"]?.stringValue == "item_3" } })
        // Uncommitted audio is cleared so it cannot leak into the next utterance; nothing is asked.
        #expect(await eventually { rig.t0.sent("input_audio_buffer.clear").count == 1 })
        #expect(rig.t0.sent("response.create").count == 1)
        #expect(await rig.judge.decide(utterance: w, context: JudgeContext()) { _ in } == .skipped("not ready"))
    }

    @Test func sweepDeletesLeftoversAfterTenSeconds() async {
        let rig = makeRig(budget: .milliseconds(50), lateLimit: .seconds(60)) { _ in .silent }
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        #expect(await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in } == .late)
        await rig.judge.maintenance()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(rig.t0.sent("conversation.item.delete").isEmpty)
        rig.clock.advance(11)
        await rig.judge.maintenance()
        #expect(await eventually { rig.t0.sent("conversation.item.delete").first?["item_id"]?.stringValue == "item_1" })
        #expect(rig.t0.sent("response.cancel").count == 1)
    }

    @Test func threeErrorsDegradeThenBackoffAndProbe() async throws {
        let rig = makeRig(backoff: [.milliseconds(30), .milliseconds(60)]) { $0 == "probe" ? .answer(noArgs) : .error }
        await rig.judge.start()
        for _ in 0..<3 {
            let u = UUID()
            await rig.judge.begin(utterance: u)
            await rig.judge.append(utterance: u, pcm16: second)
            #expect(await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in } == .late)
        }
        #expect(rig.states.all.contains(.degraded))
        #expect(rig.t0.closed)
        // After the backoff a fresh session runs a text-only test decision, then it is ready again.
        #expect(await eventually { rig.transports.all.count == 2 && rig.states.all.last == .ready })
        let probe = try #require(rig.transports.all[1].sent("response.create").first?["response"])
        #expect(probe["metadata"]?["phase"]?.stringValue == "probe")
        #expect(probe["input"]?.arrayValue?.count == 1)
        #expect(rig.states.all == [.connecting, .ready, .degraded, .ready])
    }

    @Test func connectFailuresBackOffThenDegrade() async {
        let rig = makeRig(backoff: [.milliseconds(10), .milliseconds(20), .milliseconds(30)], openFails: 3) { $0 == "probe" ? .answer(noArgs) : .answer(yesArgs) }
        await rig.judge.start()
        #expect(await eventually { rig.states.all.last == .ready })
        #expect(rig.transports.all.count == 4)
        #expect(rig.states.all == [.connecting, .degraded, .ready])
    }

    @Test func rotationWithUtteranceInFlight() async throws {
        let rig = makeRig(rotateAfter: .seconds(30), forceRotateAfter: .seconds(50))
        await rig.judge.start()
        let u1 = UUID()
        await rig.judge.begin(utterance: u1)
        await rig.judge.append(utterance: u1, pcm16: second)
        // Due, but not a quiet moment.
        rig.clock.advance(35)
        await rig.judge.maintenance()
        #expect(rig.transports.all.count == 1)
        // Past the hard limit: rotate anyway; u1 finishes on the old session.
        rig.clock.advance(20)
        await rig.judge.maintenance()
        #expect(rig.transports.all.count == 2)
        #expect(rig.states.all.suffix(2) == [.rotating, .ready])
        let (old, new) = (rig.transports.all[0], rig.transports.all[1])
        let u2 = UUID()
        await rig.judge.begin(utterance: u2)
        await rig.judge.append(utterance: u2, pcm16: second)
        await rig.judge.append(utterance: u1, pcm16: second)
        let v1 = await rig.judge.decide(utterance: u1, context: JudgeContext()) { _ in }
        if case .decided = v1 {} else { Issue.record("u1: \(v1)") }
        #expect(old.sent("input_audio_buffer.commit").count == 1 && old.sent("response.create").count == 1)
        let v2 = await rig.judge.decide(utterance: u2, context: JudgeContext()) { _ in }
        if case .decided = v2 {} else { Issue.record("u2: \(v2)") }
        #expect(new.sent("input_audio_buffer.commit").count == 1 && new.sent("response.create").count == 1)
        #expect(old.sent("input_audio_buffer.append").count >= 1 && new.sent("input_audio_buffer.append").count == 1)
        #expect(!old.closed)
        rig.clock.advance(11)
        await rig.judge.maintenance()
        #expect(old.closed && !new.closed)
    }

    @Test func backlogSkipsTheJudge() async {
        let rig = makeRig(appendDelay: .seconds(3))
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        for _ in 0..<6 { await rig.judge.append(utterance: u, pcm16: Data(repeating: 3, count: 24_000)) }
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(v == .skipped("backlog"))
        #expect(rig.t0.sent("response.create").isEmpty)
    }

    @Test func preRollIsDroppedBeforeLiveSpeech() async {
        let rig = makeRig(appendDelay: .seconds(3))
        await rig.judge.start()
        // Something already in flight blocks the socket.
        let a = UUID()
        await rig.judge.begin(utterance: a)
        await rig.judge.append(utterance: a, pcm16: Data(repeating: 0, count: 1000))
        #expect(await eventually { rig.t0.sent("input_audio_buffer.append").count == 1 })
        await rig.judge.discard(utterance: a)
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: Data(repeating: 1, count: 14_400)) // pre-roll
        await rig.judge.append(utterance: u, pcm16: Data(repeating: 2, count: 90_000)) // live speech
        // Dropping the pre-roll brought it back under 2 s: not skipped.
        await rig.judge.append(utterance: u, pcm16: Data(repeating: 2, count: 100))
        let v = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(v != .skipped("backlog"))
    }

    @Test func costFromUsage() async {
        let rig = makeRig(model: "gpt-realtime-2.1-mini")
        await rig.judge.start()
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        _ = await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in }
        #expect(await eventually { rig.costs.all.count == 1 })
        let expected = RealtimePrices.mini.cost(audioIn: 1000, audioCached: 0, textIn: 500, textCached: 400, textOut: 40)
        #expect(abs((rig.costs.all.first ?? 0) - expected) < 1e-12)
        #expect(abs(expected - (1000 * 10 + 100 * 0.6 + 400 * 0.06 + 40 * 2.4) / 1e6) < 1e-12)
    }

    @Test func nothingSentWhenNotAllowed() async {
        let rig = makeRig(allowed: false)
        await rig.judge.start()
        #expect(await rig.judge.state == .off)
        #expect(rig.transports.all.isEmpty)
        let u = UUID()
        await rig.judge.begin(utterance: u)
        await rig.judge.append(utterance: u, pcm16: second)
        #expect(await rig.judge.decide(utterance: u, context: JudgeContext()) { _ in } == .skipped("not ready"))

        // Allowed, then muted mid-utterance.
        rig.allowed.set(true)
        await rig.judge.start()
        #expect(await rig.judge.ready)
        let w = UUID()
        await rig.judge.begin(utterance: w)
        rig.allowed.set(false)
        await rig.judge.append(utterance: w, pcm16: second)
        await rig.judge.commitChunk(utterance: w)
        let v = await rig.judge.decide(utterance: w, context: JudgeContext()) { _ in }
        if case .skipped = v {} else { Issue.record("\(v)") }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.t0.sent("input_audio_buffer.append").isEmpty)
        #expect(rig.t0.sent("input_audio_buffer.commit").isEmpty)
        #expect(rig.t0.sent("response.create").isEmpty)
        await rig.judge.maintenance()
        #expect(await rig.judge.state == .off)
    }
}
