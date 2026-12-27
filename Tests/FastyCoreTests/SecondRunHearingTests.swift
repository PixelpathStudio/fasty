@testable import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

// SECOND_RUN_PLAN 3.E and 3.F: the voice is read continuously and the Gate is asked at every
// pause unless the voice is clearly someone else's; a reading stays with its own utterance;
// words that continue a turn say so; the Gate's call is made ready when speech starts; and audio
// leaves a callback through a hand-off that is measured.

private func tasks(_ out: [PipelineAction]) -> [TaskRequest] {
    out.directives.compactMap { if case .task(let r) = $0 { r } else { nil } }
}

/// Counts the Gate model's questions and the times its call was made ready.
private final class WarmCounting: GateClassifier, Sendable {
    let asked = Mutex(0)
    let warmed = Mutex(0)
    func classify(_ input: GateModelInput) async -> ForFasty? {
        asked.withLock { $0 += 1 }
        return .yes
    }

    func warm() async { warmed.withLock { $0 += 1 } }
}

@Suite("What a similarity is worth depends on how much voice it was made on")
struct SpeakerEvidenceTests {
    @Test("A match on part of an utterance is a match; a low score on little voice is not yet another person")
    func littleVoiceDoesNotReject() {
        let v = { (score: Float?, seconds: Double, final: Bool) in
            SpeakerEvidence.verdict(score: score, voiceSeconds: seconds, accept: 0.75, reject: 0.55, final: final)
        }
        #expect(v(0.8, 1.0, false) == .me)
        #expect(v(0.4, 1.0, false) == .unsure)
        #expect(v(0.6, 1.0, false) == .unsure)
        // Enough voice to settle it, or all the voice there will be: the whole-utterance thresholds.
        #expect(v(0.4, SpeakerEvidence.settledSeconds, false) == .other)
        #expect(v(0.4, 1.0, true) == .other)
        #expect(v(0.6, 5, true) == .unsure)
        // Too little voice to compare at all.
        #expect(v(nil, 0.3, false) == .unsure)
        #expect(v(nil, 0.3, true) == .unsure)
    }

    @Test("Confidence grows with the voice heard and stops at one")
    func confidence() {
        #expect(SpeakerReading(.unsure, score: 0.5, voiceSeconds: 0).confidence == 0)
        #expect(SpeakerReading(.unsure, score: 0.5, voiceSeconds: SpeakerEvidence.settledSeconds / 2).confidence == 0.5)
        #expect(SpeakerReading(.me, score: 0.9, voiceSeconds: 30).confidence == 1)
    }
}

@Suite("The Gate is asked at every pause unless the voice is clearly someone else's")
struct PauseAsksTests {
    let script = PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6")

    /// Speech start, the readings, the words, then the pause.
    func pause(_ h: inout PipelineDriver, readings: [SpeakerReading]) async -> [PipelineAction] {
        var out = await h.send(.speechStarted)
        for p in script.partials { out += await h.send(.partial(p)) }
        var atPause: [PipelineAction] = []
        for r in readings { atPause += await h.send(.speaker(r, final: false)) }
        atPause += await h.send(.voiceEnded(script.text))
        _ = out
        return atPause
    }

    @Test("A voice not matched yet: the Gate's question starts at the pause, no task starts beside it and no screen is prepared")
    func unsureIsAsked() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        let out = await pause(&h, readings: [SpeakerReading(.unsure, score: 0.6, voiceSeconds: 1.2)])
        #expect(out.asksAtPause.count == 1)
        #expect(out.starts.isEmpty)
        #expect(!out.contains(.prewarm))
    }

    @Test("Matched by the pause on the newest reading: the task starts beside the question, unseen")
    func matchedByThePauseStarts() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        // The driver's own speaker is never set: the pipeline's record of the reading decides.
        let out = await pause(&h, readings: [SpeakerReading(.unsure, score: 0.6, voiceSeconds: 1.0),
                                             SpeakerReading(.me, score: 0.79, voiceSeconds: 1.6)])
        #expect(out.asksAtPause.count == 1)
        #expect(out.starts.map(\.confirmed) == [false])
        #expect(out.contains(.prewarm))
    }

    @Test("Clearly someone else's voice: nothing is asked and nothing starts")
    func anotherVoiceIsNotAsked() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        let out = await pause(&h, readings: [SpeakerReading(.other, score: 0.3, voiceSeconds: 3.2)])
        #expect(out.asksAtPause.isEmpty && out.starts.isEmpty)
    }

    @Test("Speech starting makes the Gate's call ready, when there is a Gate model and the speech can reach it")
    func speechStartWarmsTheGate() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        #expect(await h.send(.speechStarted).contains(.warmGate))
        var none = PipelineDriver(classifier: nil, handsFree: true)
        #expect(!(await none.send(.speechStarted)).contains(.warmGate))
        var muted = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        muted.context.muted = true
        #expect(!(await muted.send(.speechStarted)).contains(.warmGate))
        var media = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        media.context.playingThroughSpeakers = true
        #expect(!(await media.send(.speechStarted)).contains(.warmGate))
        #expect(PipelineAction.warmGate.path == .immediate)
    }

    @Test("The Gate's call is made ready once: not again while it is fresh, nor right after a question")
    func warmOncePerWindow() async {
        let model = WarmCounting()
        let gate = Gate(classifier: model)
        let t0 = MonoInstant.now
        #expect(await gate.warm(now: t0))
        #expect(!(await gate.warm(now: t0.advanced(by: .seconds(5)))))
        let later = t0.advanced(by: .seconds(Int(Gate.warmSeconds) + 1))
        #expect(await gate.warm(now: later))
        // A question asked at a pause counts as use.
        let asked = later.advanced(by: .seconds(Int(Gate.warmSeconds) + 1))
        await gate.askAtPause(Utterance(text: "find the cheapest flight", source: .handsFree), context: GateContext(mode: .open, speaker: .me), now: asked)
        #expect(!(await gate.warm(now: asked.advanced(by: .seconds(2)))))
        for _ in 0..<100 where model.warmed.withLock({ $0 }) < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.warmed.withLock { $0 } == 2)
        // No model: nothing to make ready.
        #expect(!(await Gate().warm()))
    }
}

@Suite("A voice reading stays with its own utterance")
struct VoiceStampTests {
    @Test("Decided after the next speech began: the Gate and the trace read the utterance's own reading, not the live one")
    func theStampOutlivesTheNextSpeech() {
        var p = ListeningPipeline()
        var c = ListeningContext()
        c.hasVoiceProfile = true
        c.hasGateModel = true
        // The first utterance, in the owner's voice.
        _ = p.handle(.speechStarted, c)
        _ = p.handle(.speaker(SpeakerReading(.unsure, score: 0.5, voiceSeconds: 1.0), final: false), c)
        _ = p.handle(.speaker(SpeakerReading(.me, score: 0.81, voiceSeconds: 2.4), final: true), c)
        let first = p.handle(.segment(PartialScript("find@0.3 the@0.5 news@0.9").segment(audio: 1), voiceEndedAt: c.now), c)
        guard case .screen(let check)? = first.first(where: { if case .screen = $0 { true } else { false } }) else {
            Issue.record("the segment was not screened")
            return
        }
        #expect(check.utterance.speaker == .me)
        // The next speech begins, in another voice, before the first is decided. The app's own
        // record of the live voice has moved on too.
        _ = p.handle(.speechStarted, c)
        _ = p.handle(.speaker(SpeakerReading(.other, score: 0.2, voiceSeconds: 3.5), final: false), c)
        c.speaker = .other
        let screened = p.handle(.screened(check, media: false, otherApp: nil, taskRunning: false), c)
        guard let route = screened.routes.first else {
            Issue.record("the segment was not routed")
            return
        }
        let g = ListeningPipeline.gateContext(for: route, session: SessionFacts(), c)
        #expect(g.speaker == .me)
        let d = GateDecision(kind: .task, forFasty: .yes, text: route.utterance.text, rule: "model yes")
        let decided = p.handle(.decided(route, d, g, routedAt: c.now, decidedAt: c.now), c)
        let trace = decided.traces("utterance").first
        #expect(trace?["voice"] == .string("me"))
        #expect(trace?["voiceActedOn"] == .string("me"))
        #expect(trace?["voiceScore"] == .number(0.81))
        #expect(trace?["voiceSeconds"] == .number(2.4))
        #expect(trace?["voiceReadings"] == .number(2))
        #expect(trace?["firstSpeakerVerdict"] == .string("unsure"))
        #expect(trace?["firstMatchVoiceSeconds"] == .number(2.4))
    }

    @Test("The pause's answer and the number of pauses are in the utterance's trace")
    func thePauseIsTraced() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        h.context.speechInTraces = false
        let script = PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1")
        var out = await h.send(.speechStarted)
        for p in script.partials { out += await h.send(.partial(p)) }
        out += await h.send(.speaker(SpeakerReading(.unsure, score: 0.6, voiceSeconds: 1.1), final: false))
        out += await h.send(.voiceEnded(script.text))
        out += await h.send(.speaker(SpeakerReading(.me, score: 0.8, voiceSeconds: 1.3), final: true))
        out += await h.send(.segment(script.segment(), voiceEndedAt: h.clock))
        let trace = out.traces("utterance").last
        #expect(trace?["pauses"] == .number(1))
        #expect(trace?["voiceAtPause"] == .string("unsure"))
        #expect(trace?["voice"] == .string("me"))
    }
}

@Suite("Words that continue a turn say so")
struct TurnContinuationTests {
    @Test("The first part of a turn carries no mark; a part said after a pause names the turn it continues")
    func theSecondPartIsMarked() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        var out = await h.speak(PartialScript("find@0.3 the@0.5 morning@0.8 news@1.1"))
        out += await h.settle(within: 3)
        let first = tasks(out)
        #expect(first.count == 1)
        #expect(first.first?.continues == nil)
        // He goes on within the continuation window.
        h.advance(0.6)
        var more = await h.speak(PartialScript("about@0.3 new@0.5 chips@0.9"))
        more += await h.settle(within: 3)
        let second = tasks(more)
        #expect(second.count == 1)
        #expect(second.first?.turn == first.first?.turn)
        #expect(second.first?.continues == first.first?.turn)
        #expect(second.first?.turnText == "find the morning news about new chips")
        #expect(more.traces("utterance").last?["joined"] == .bool(true))
    }

    @Test("Speech after the window is a turn of its own, with no mark")
    func aNewTurnIsNotMarked() async {
        var h = PipelineDriver(classifier: WarmCounting(), handsFree: true)
        h.context.hasVoiceProfile = true
        _ = await h.speak(PartialScript("find@0.3 the@0.5 morning@0.8 news@1.1"))
        _ = await h.settle(within: 3)
        h.advance(TurnTracker.continuationSeconds + 5)
        var more = await h.speak(PartialScript("close@0.3 this@0.5 window@0.9"))
        more += await h.settle(within: 3)
        #expect(tasks(more).first?.continues == nil)
        #expect(tasks(more).first?.turnText == nil)
    }
}

@Suite("Audio leaves a callback through the hand-off")
struct AudioHandoffTests {
    /// One callback: `channels` interleaved channels, mixed to mono.
    func callback(_ h: AudioHandoff, _ frames: [Float], channels: Int, host: UInt64, valid: Bool = true) -> Bool {
        let n = frames.count / channels
        guard h.begin(frames: n) else { return false }
        frames.withUnsafeBufferPointer { p in
            for c in 0..<channels { h.add(p.baseAddress! + c, stride: channels, scale: 1 / Float(channels)) }
        }
        h.commit(hostTime: host, hostTimeValid: valid)
        return true
    }

    @Test("Channels are mixed to mono, and each piece keeps its host time")
    func mixesToMono() {
        let h = AudioHandoff(sampleRate: 48000)
        #expect(callback(h, [1, 0, 0.5, 0.5, -1, 1], channels: 2, host: 77))
        #expect(callback(h, [0.25, 0.75], channels: 1, host: 0, valid: false))
        let pieces = h.drainNow()
        #expect(pieces.map(\.samples) == [[0.5, 0.5, 0], [0.25, 0.75]])
        #expect(pieces.map(\.hostTime) == [77, nil])
        #expect(h.drainNow().isEmpty)
    }

    @Test("Pieces come out whole and in order across the ring's end")
    func wrapsAround() {
        let h = AudioHandoff(sampleRate: 1000, seconds: 1)   // 1,024 samples
        var next: Float = 0
        var got: [Float] = []
        for _ in 0..<40 {
            let piece = (0..<300).map { _ -> Float in next += 1; return next }
            #expect(callback(h, piece, channels: 1, host: 1))
            for p in h.drainNow() { got += p.samples }
        }
        #expect(got == (1...12000).map(Float.init))
    }

    @Test("A full ring drops the piece and counts it; nothing blocks and nothing is overwritten")
    func dropsWhenFull() {
        let h = AudioHandoff(sampleRate: 1000, seconds: 1)
        let piece = [Float](repeating: 0.5, count: 400)
        #expect(callback(h, piece, channels: 1, host: 1))
        #expect(callback(h, piece, channels: 1, host: 2))
        #expect(!callback(h, piece, channels: 1, host: 3))
        #expect(h.gauge.dropped == 1)
        #expect(h.drainNow().map(\.hostTime) == [1, 2])
        // Room again once the worker has caught up.
        #expect(callback(h, piece, channels: 1, host: 4))
        #expect(h.gauge.callbacks == 4)
    }

    @Test("The callback thread's stack is measured: its size and the deepest use seen")
    func measuresTheStack() {
        let h = AudioHandoff(sampleRate: 16000)
        #expect(h.gauge.stackSize == 0 && h.gauge.threads == 0)
        #expect(callback(h, [0.1, 0.2], channels: 1, host: 1))
        let g = h.gauge
        #expect(g.threads == 1)
        #expect(g.stackSize > 0)
        #expect(g.deepestStack > 0 && g.deepestStack < g.stackSize)
    }

    @Test("The worker hands every piece on, in order, off the callback's thread")
    func theWorkerDrains() async {
        let h = AudioHandoff(sampleRate: 16000)
        let got = Mutex<[UInt64]>([])
        let worker = Mutex<String?>(nil)
        h.start(name: "test.handoff") { piece in
            got.withLock { $0.append(piece.hostTime ?? 0) }
            worker.withLock { $0 = Thread.current.name }
        }
        for i in 1...50 { #expect(callback(h, [Float](repeating: 0.1, count: 160), channels: 1, host: UInt64(i))) }
        for _ in 0..<200 where got.withLock({ $0.count }) < 50 { try? await Task.sleep(for: .milliseconds(10)) }
        h.stop()
        #expect(got.withLock { $0 } == (1...50).map(UInt64.init))
        #expect(worker.withLock { $0 } == "test.handoff")
    }
}
