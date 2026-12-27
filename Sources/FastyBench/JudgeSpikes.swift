@preconcurrency import AVFoundation
import FastyCore
import FastyOpenAI
import Foundation
import Synchronization

/// Phase 0 spikes for the audio judge (docs/VOICE_PLAN.md section 13). These call the live
/// Realtime and Responses APIs with the user's key; they are run by hand, never by tests.
/// The key is never printed.
enum JudgeSpikes {
    // MARK: S1: the judge from Swift

    /// Each clip through `RealtimeJudge`: latency from commit to the first field, the decision,
    /// usage and cost, whether `item_reference` to audio worked, and item deletion.
    static func s1(audioFiles: [URL], key: String, model: String) async {
        print("S1: \(audioFiles.count) clips on \(model)")
        let rig = SpikeRig(key: key, model: model)
        guard await rig.connect() else { return }
        for url in audioFiles {
            let pcm: Data
            do { pcm = try pcm24k(url) } catch {
                print("  \(url.lastPathComponent): cannot read audio (\(error))")
                continue
            }
            let r = await rig.run(pcm)
            print("  \(url.lastPathComponent): \(String(format: "%.1f", Double(pcm.count) / 48_000)) s, \(r.chunks) chunk(s)")
            print("    verdict: \(r.verdictText)")
            print("    commit → first field: \(r.firstFieldMs.map { String(format: "%.0f ms", $0) } ?? "none")")
            print("    item_reference to audio: \(r.itemReferenceWorked ? "worked" : "no answer / error")")
            print("    usage cost: $\(String(format: "%.6f", r.cost))")
        }
        try? await Task.sleep(for: .seconds(1))
        print("  items deleted (server confirmed): \(rig.spy.count("conversation.item.deleted")), committed: \(rig.spy.count("input_audio_buffer.committed"))")
        print("  server errors: \(rig.spy.errorCodes().joined(separator: ", ").ifEmpty("none"))")
        print("  total cost: $\(String(format: "%.5f", rig.totalCost))")
        await rig.judge.stop()
    }

    // MARK: S2: accuracy on a labelled set

    struct Label: Decodable {
        var file: String
        var for_fasty: String
        var kind: String?
    }

    /// `dir` holds audio files plus `labels.jsonl` ({"file":…, "for_fasty":"yes"|"no", "kind":…}).
    static func s2(dir: URL, key: String, models: [String]) async {
        let labelsURL = dir.appendingPathComponent("labels.jsonl")
        guard let text = try? String(contentsOf: labelsURL, encoding: .utf8) else {
            print("S2: no labels.jsonl in \(dir.path)")
            return
        }
        let labels = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Label.self, from: Data($0.utf8)) }
        print("S2: \(labels.count) labelled clips, models: \(models.joined(separator: ", "))")
        var clips: [(Label, Data)] = []
        for l in labels {
            if let pcm = try? pcm24k(dir.appendingPathComponent(l.file)) { clips.append((l, pcm)) } else { print("  skip \(l.file): cannot read") }
        }
        for model in models {
            let rig = SpikeRig(key: key, model: model)
            guard await rig.connect() else { continue }
            var correct = 0, falseAccepts = 0, likelyOnNo = 0, misses = 0, late = 0, kindRight = 0, kindTotal = 0
            var latencies: [Double] = []
            for (l, pcm) in clips {
                let r = await rig.run(pcm)
                if let ms = r.firstFieldMs { latencies.append(ms) }
                let wantYes = l.for_fasty == "yes"
                switch r.verdict {
                case .decided(let d):
                    let accepted = d.forFasty != .no
                    if accepted == wantYes { correct += 1 }
                    if !wantYes, d.forFasty == .yes { falseAccepts += 1 }
                    if !wantYes, d.forFasty == .likely { likelyOnNo += 1 }
                    if wantYes, d.forFasty == .no { misses += 1 }
                    if let k = l.kind, wantYes, accepted {
                        kindTotal += 1
                        if d.kind?.rawValue == k { kindRight += 1 }
                    }
                case .late, .skipped, .none:
                    late += 1
                    if wantYes { misses += 1 } else { correct += 1 }
                }
            }
            let n = max(clips.count, 1)
            print("  \(model): accuracy \(String(format: "%.1f", 100 * Double(correct) / Double(n)))% (\(correct)/\(clips.count))")
            print("    false accepts (yes on no): \(falseAccepts), likely on no: \(likelyOnNo), misses: \(misses), late/failed: \(late)")
            print("    kind right on accepted yes: \(kindRight)/\(kindTotal)")
            print("    commit → first field: p50 \(fmt(Stats.percentile(latencies, 0.5))) ms, p90 \(fmt(Stats.percentile(latencies, 0.9))) ms (n=\(latencies.count))")
            print("    cost: $\(String(format: "%.5f", rig.totalCost))")
            await rig.judge.stop()
        }
    }

    // MARK: S4: does gpt-6.1-terra take audio over the Responses API?

    static func s4(audioFile: URL, key: String) async {
        let pcm: Data
        do { pcm = try pcm24k(audioFile) } catch {
            print("S4: cannot read audio (\(error))")
            return
        }
        let wav = wavFile(pcm16: pcm, rate: 24_000)
        let body: JSONValue = [
            "model": "gpt-6.1-terra",
            "max_output_tokens": 64,
            "store": false,
            "input": [[
                "role": "user",
                "content": [
                    ["type": "input_text", "text": "Transcribe this audio."],
                    ["type": "input_audio", "input_audio": ["data": .string(wav.base64EncodedString()), "format": "wav"]],
                ],
            ]],
        ]
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body.canonicalData()
        req.timeoutInterval = 60
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let err = (try? JSONValue.parse(data))?["error"]
            print("S4: HTTP \(status)")
            if let err {
                print("  error code: \(err["code"]?.stringValue ?? err["type"]?.stringValue ?? "none")")
                print("  error message: \(err["message"]?.stringValue ?? "")")
            } else {
                print("  accepted: audio input works on the Responses API")
            }
        } catch {
            print("S4: request failed: \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    // MARK: S5: rotation without gaps

    /// Holds a session for `minutes` with rotation every few minutes, judging a short utterance
    /// every 5 s, and reports state changes, gaps (not ready) and failed decisions.
    static func s5(key: String, minutes: Int) async {
        let rotateAfter = max(60, minutes * 60 / 3)
        print("S5: \(minutes) min, rotation every \(rotateAfter) s")
        let start = ContinuousClock.now
        let gaps = SpikeBox<[(Double, JudgeConnectionState)]>([])
        let rig = SpikeRig(key: key, model: "gpt-realtime-2.1-mini", rotateAfter: .seconds(rotateAfter)) { s in
            let t = Double(start.duration(to: .now).components.seconds)
            gaps.update { $0.append((t, s)) }
            print(String(format: "  [%6.0f s] state %@", t, s.rawValue))
        }
        guard await rig.connect() else { return }
        let end = start + .seconds(minutes * 60)
        var ok = 0, failed = 0, notReady = 0
        // Half a second of quiet noise.
        let pcm = Data((0..<12_000).flatMap { _ -> [UInt8] in let v = Int16.random(in: -40...40); return [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)] })
        while ContinuousClock.now < end {
            if await rig.judge.ready {
                let r = await rig.run(pcm)
                if case .decided = r.verdict { ok += 1 } else {
                    failed += 1
                    print(String(format: "  [%6.0f s] decision failed: %@", Double(start.duration(to: .now).components.seconds), r.verdictText))
                }
            } else {
                notReady += 1
            }
            try? await Task.sleep(for: .seconds(5))
        }
        let changes = gaps.value
        var gapSeconds = 0.0
        var lastNotReady: Double?
        for (t, s) in changes {
            let isReady = s == .ready || s == .rotating
            if !isReady, lastNotReady == nil { lastNotReady = t }
            if isReady, let g = lastNotReady { gapSeconds += t - g; lastNotReady = nil }
        }
        print("  decisions ok: \(ok), failed: \(failed), ticks not ready: \(notReady), time not ready: \(String(format: "%.0f", gapSeconds)) s")
        print("  sessions opened: \(rig.spy.sessions), cost: $\(String(format: "%.5f", rig.totalCost))")
        await rig.judge.stop()
    }

    // MARK: Shared

    static func fmt(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "n/a" }

    /// Any audio file → 24 kHz mono PCM16 little-endian.
    static func pcm24k(_ url: URL) throws -> Data {
        let file = try AVAudioFile(forReading: url)
        let src = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(max(file.length, 1))) else { throw SpikeError.audio }
        try file.read(into: input)
        guard let dst = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true),
              let conv = AVAudioConverter(from: src, to: dst) else { throw SpikeError.audio }
        conv.downmix = true
        let cap = AVAudioFrameCount(Double(input.frameLength) * 24_000 / src.sampleRate) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: cap) else { throw SpikeError.audio }
        let fed = SpikeBox(false)
        var error: NSError?
        let status = conv.convert(to: out, error: &error) { _, st in
            if fed.update({ f in defer { f = true }; return f }) {
                st.pointee = .endOfStream
                return nil
            }
            st.pointee = .haveData
            return input
        }
        if status == .error { throw error ?? SpikeError.audio }
        guard let ch = out.int16ChannelData else { throw SpikeError.audio }
        return Data(bytes: ch[0], count: Int(out.frameLength) * 2)
    }

    static func wavFile(pcm16: Data, rate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm16.count))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm16.count))
        d.append(pcm16)
        return d
    }

    enum SpikeError: Error { case audio }
}

/// A judge on the live API plus a spy on the server events (counts only).
final class SpikeRig: Sendable {
    struct Result {
        var verdict: JudgeVerdict?
        var firstFieldMs: Double?
        var chunks: Int
        var cost: Double

        var itemReferenceWorked: Bool {
            if case .decided(let d) = verdict { return d != .malformed }
            return false
        }

        var verdictText: String {
            switch verdict {
            case .decided(let d)?:
                return "for_fasty=\(d.forFasty.rawValue) kind=\(d.kind?.rawValue ?? "-") cue=\(d.cue?.rawValue ?? "-") transcript_ok=\(d.transcriptOK.map(String.init) ?? "-") request=\"\(d.request ?? "")\"\(d == .malformed ? " (malformed)" : "")"
            case .late?: return "late"
            case .skipped(let s)?: return "skipped (\(s))"
            case nil: return "not judged"
            }
        }
    }

    let judge: RealtimeJudge
    let spy: SpyCounts
    let costs = SpikeBox<Double>(0)

    init(key: String, model: String, rotateAfter: Duration = .seconds(55 * 60), onState: @escaping @Sendable (JudgeConnectionState) -> Void = { _ in }) {
        let spy = SpyCounts()
        let costs = self.costs
        self.spy = spy
        judge = RealtimeJudge(
            transportFactory: {
                spy.sessionOpened()
                return SpyTransport(inner: URLSessionRealtimeTransport(model: model, key: key), spy: spy)
            },
            model: model,
            onCost: { c in costs.update { $0 += c } },
            onState: onState,
            allowed: { true },
            budget: .seconds(5), lateLimit: .seconds(8),
            rotateAfter: rotateAfter, forceRotateAfter: rotateAfter + .seconds(60))
    }

    var totalCost: Double { costs.value }

    func connect() async -> Bool {
        await judge.start()
        let end = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < end {
            if await judge.ready { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        print("  could not connect (state \(await judge.state.rawValue); errors: \(spy.errorCodes().joined(separator: ", ")))")
        return false
    }

    /// Streams one clip faster than real time: a first chunk committed at 1.2 s, then the rest.
    func run(_ pcm: Data) async -> Result {
        let before = totalCost
        let id = UUID()
        await judge.begin(utterance: id)
        var chunks = 0
        var offset = 0
        let step = 4_800 // 100 ms
        while offset < pcm.count {
            let end = min(offset + step, pcm.count)
            await judge.append(utterance: id, pcm16: pcm.subdata(in: offset..<end))
            offset = end
            if chunks == 0, offset >= 57_600, offset < pcm.count - 9_600 {
                await judge.commitChunk(utterance: id)
                chunks = 1
            }
        }
        chunks += 1
        let first = SpikeBox<ContinuousClock.Instant?>(nil)
        let start = ContinuousClock.now
        let v = await judge.decide(utterance: id, context: JudgeContext(macTranscript: "")) { _ in
            first.update { if $0 == nil { $0 = .now } }
        }
        try? await Task.sleep(for: .milliseconds(300))
        let ms = first.value.map { t -> Double in
            let c = start.duration(to: t).components
            return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
        }
        return Result(verdict: v, firstFieldMs: ms, chunks: chunks, cost: totalCost - before)
    }
}

final class SpyCounts: Sendable {
    private let state = Mutex<(counts: [String: Int], errors: [String], sessions: Int)>(([:], [], 0))
    func record(_ ev: JSONValue) {
        let type = ev["type"]?.stringValue ?? "?"
        state.withLock { s in
            s.counts[type, default: 0] += 1
            if type == "error" { s.errors.append(ev["error"]?["code"]?.stringValue ?? ev["error"]?["type"]?.stringValue ?? "unknown") }
        }
    }
    func sessionOpened() { state.withLock { $0.sessions += 1 } }
    func count(_ type: String) -> Int { state.withLock { $0.counts[type] ?? 0 } }
    func errorCodes() -> [String] { state.withLock { $0.errors } }
    var sessions: Int { state.withLock { $0.sessions } }
}

/// Forwards to the real transport and counts server events by type.
final class SpyTransport: RealtimeTransport {
    let inner: URLSessionRealtimeTransport
    let events: AsyncStream<JSONValue>

    init(inner: URLSessionRealtimeTransport, spy: SpyCounts) {
        self.inner = inner
        let source = inner.events
        events = AsyncStream { cont in
            let t = Task {
                for await ev in source {
                    spy.record(ev)
                    cont.yield(ev)
                }
                cont.finish()
            }
            cont.onTermination = { _ in t.cancel() }
        }
    }

    func open() async throws { try await inner.open() }
    func send(_ event: JSONValue) async throws { try await inner.send(event) }
    func sendText(_ text: String) async throws { try await inner.sendText(text) }
    func close() { inner.close() }
}

final class SpikeBox<T: Sendable>: Sendable {
    private let m: Mutex<T>
    init(_ v: T) { m = Mutex(v) }
    var value: T { m.withLock { $0 } }
    @discardableResult func update<R: Sendable>(_ f: (inout T) -> R) -> R { m.withLock { f(&$0) } }
}

extension String {
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
}
