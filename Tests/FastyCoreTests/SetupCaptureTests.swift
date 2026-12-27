import FastyCore
import FastyPlatform
import Foundation
import Testing

/// Voice set-up asks you to read sentences that sound like requests. While a set-up window is
/// open nothing heard is a request, and speech that crosses its opening or closing is dropped
/// whole (DECISIONS: setup capture).
@Suite("Setup capture", .serialized)
struct SetupCaptureTests {
    /// Words with the audio time each ends at, 0.3 s apart.
    static func said(_ text: String) -> PartialScript {
        var t = 0.0
        return PartialScript(text.split(separator: " ").map { w -> String in
            t += 0.3
            return "\(w)@\(t)"
        }.joined(separator: " "))
    }

    /// Command-like set-up readings, as the set-up asks for.
    static let readings = [
        said("please check my calendar for thursday and move the budget meeting to half past four"),
        said("open YouTube in the browser and search for the latest cricket highlights and play the first video"),
        said("can you write a short note in my Google Doc about today's meeting and send it to the team"),
        said("open Safari and stop"),
    ]

    /// Anything the speech could have set going.
    static func actedOn(_ out: [PipelineAction]) -> [PipelineAction] {
        out.filter {
            switch $0 {
            case .route, .perform, .askGate, .heardSoFar, .softStop, .stopReply,
                 .showWords, .speakerCheckStarted, .takeSnapshot, .connectEarly, .warmGate, .screen, .logUser: true
            default: false
            }
        }
    }

    static func voiced() async -> PipelineHarness {
        var h = await PipelineHarness(model: ScriptedGateModel())
        h.context.hasVoiceProfile = true
        // He spoke to Fasty a moment ago: hands-free, early opens need the engaged window.
        await h.gate.noteAddressed(now: h.clock)
        return h
    }

    @Test func speechStillUnderWayWhenSetupClosesIsDroppedWhole() async {
        var h = await Self.voiced()
        await h.send(.setupCapture(true))
        let reading = Self.readings[0]
        var out = await h.send(.speechStarted)
        h.context.speaker = .me
        let partials = reading.partials
        for p in partials.prefix(5) { out += await h.send(.partial(p)) }
        // The user presses stop and the window closes while they finish the sentence: the Ear
        // sends no new start for speech that goes on.
        out += await h.send(.setupCapture(false))
        for p in partials.dropFirst(5) { out += await h.send(.partial(p)) }
        out += await h.send(.speaker(.me, final: true))
        out += await h.send(.voiceEnded(reading.text))
        out += await h.send(.segment(reading.segment(), voiceEndedAt: h.clock))
        out += await h.settle(within: 10)
        #expect(Self.actedOn(out).isEmpty)
        #expect(out.traces("utterance").isEmpty)
        // The next speech is heard.
        h.advance(2)
        var next = await h.speak(Self.said("open notes"))
        next += await h.settle(within: 10)
        #expect(next.routes.map(\.utterance.text) == ["open notes"])
    }

    @Test func aSegmentOnItsWayWhenSetupOpensIsDroppedWhenItComesBack() async {
        var p = ListeningPipeline()
        var c = ListeningContext()
        c.hasVoiceProfile = true
        c.speaker = .me
        let reading = Self.said("open notes and make a list")
        _ = p.handle(.speechStarted, c)
        for x in reading.partials { _ = p.handle(.partial(x), c) }
        let out = p.handle(.segment(reading.segment(), voiceEndedAt: c.now), c)
        guard let check = out.compactMap({ a -> SegmentCheck? in if case .screen(let s) = a { s } else { nil } }).first else {
            Issue.record("no screen check"); return
        }
        _ = p.handle(.setupCapture(true), c)
        let back = p.handle(.screened(check, media: false, otherApp: nil, taskRunning: false), c)
        #expect(back.routes.isEmpty)
        #expect(back.traces("utterance").first?["rule"] == "setup")
        // A typed line is not speech: it still goes to the Gate during set-up.
        let typed = p.handle(.typed("what time is it", clicked: false, snapshot: nil), c)
        #expect(typed.routes.map(\.utterance.text) == ["what time is it"])
    }

    @Test func aPressUnderWayWhenSetupOpensIsLetGo() async {
        var h = await PipelineHarness(handsFree: false)
        await h.send(.keyDown)
        h.advance(0.35)
        await h.fire(.pushToTalkHold)
        #expect(h.pipeline.keyHeld)
        await h.send(.partial(Partial(text: "open notes")))
        await h.send(.setupCapture(true))
        #expect(!h.pipeline.keyHeld)
        var out = await h.send(.keyUp)
        out += await h.send(.segment(PartialScript("open@0.3 notes@0.6").segment(), voiceEndedAt: h.clock))
        out += await h.settle(within: 3)
        #expect(Self.actedOn(out).isEmpty)
        // The microphone stays on for the set-up, even with hold-to-talk.
        h.context.micRunning = false
        #expect(h.pipeline.microphone(h.context).start)
        #expect(h.pipeline.voiceState(h.context) == .notListening)
    }

}
