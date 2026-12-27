import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_2.md: the second verifier's new problems.

@Suite("Second verification fixes: learned shortcuts", .serialized)
struct SecondShortcutFixesTests {

}

@Suite("Second verification fixes: the stop rule")
struct SecondStopFixesTests {
    let context = GateContext(mode: .open)

    func route(_ text: String, endedAt: MonoInstant) -> RouteRequest {
        RouteRequest(id: UtteranceID(901), utterance: Utterance(text: text, source: .handsFree, at: endedAt, turn: TurnID(1)))
    }

    func briefs(_ out: [PipelineAction]) -> [String] {
        out.compactMap { if case .brief(let b, _) = $0 { b } else { nil } }
    }

    @Test("Problem 3: speech the Gate ignored, decided after a stop, is let go silently: never put on screen")
    func ignoredSpeechIsNotShown() {
        let t0 = MonoInstant.now
        var p = ListeningPipeline()
        var c = ListeningContext()
        c.now = t0.advanced(by: .milliseconds(500))
        _ = p.handle(.userStopped, c)
        c.now = t0.advanced(by: .seconds(1))
        // What the Gate makes of speech that is not a request: ignored, or not understood.
        for kind in [GateKind.ignore, .unclear] {
            let d = GateDecision(kind: kind, forFasty: .no, text: "the match starts at nine", rule: "test")
            let out = p.handle(.decided(route("the match starts at nine", endedAt: t0), d, context, routedAt: t0, decidedAt: c.now), c)
            #expect(briefs(out).isEmpty, "\(kind)")
            #expect(out.contains { if case .trace("stop.dropped", _) = $0 { true } else { false } })
        }
        let ignored = ActRequest(route: route("the match starts at nine", endedAt: t0),
                                 decision: GateDecision(kind: .ignore, forFasty: .no, text: "x", rule: "t"), context: context)
        let out = p.handle(.outcome(ignored, .ignored), c)
        #expect(briefs(out).isEmpty)
    }

    @Test("Problem 4d: a stop typed in Fasty's window overtakes what was said before it, like every stop")
    func aTypedStopSetsTheRule() {
        let t0 = MonoInstant.now
        var p = ListeningPipeline()
        var c = ListeningContext()
        c.now = t0.advanced(by: .milliseconds(500))
        let typed = RouteRequest(id: UtteranceID(902), utterance: Utterance(text: "stop", source: .typed, at: c.now))
        let stop = ActRequest(route: typed, decision: GateDecision(kind: .control, forFasty: .yes, text: "stop", control: .stop, rule: "t"), context: context)
        _ = p.handle(.outcome(stop, .directive(.control(.stop, source: .typed))), c)
        c.now = t0.advanced(by: .seconds(1))
        let d = GateDecision(kind: .task, forFasty: .yes, text: "open notes", rule: "test")
        let out = p.handle(.decided(route("open notes", endedAt: t0), d, context, routedAt: t0, decidedAt: c.now), c)
        #expect(!out.contains { if case .act = $0 { true } else { false } })
        #expect(briefs(out).contains { $0.hasPrefix("Stopped. Also dropped") })
    }
}

@Suite("Second verification fixes: the hands", .serialized)
struct SecondHandsFixesTests {
    func clicks(_ h: Harness) async -> Int {
        await h.input.actions.filter { if case .click = $0 { return true } else { return false } }.count
    }

    /// The first look is read where the app is (behind your window, VERIFIED_5's one mechanism);
    /// the wait for the hands is at the first step that acts, and a stop there posts nothing.
    @Test("Problem 4a: a stop during the wait for the hands posts nothing, and nothing more is read")
    func noFirstLookAfterAStop() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nclick e2\n" + #"done "ok""#], scene: scene)
        await h.session.handle(.task(TaskRequest(text: "make it bold", snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        for _ in 0..<60 where !(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen }) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        await h.session.stop(from: .key)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.model.allRequests.count == 1, "only the first look, taken behind; nothing after the stop")
        #expect(await clicks(h) == 0)
        #expect(await h.input.activations.isEmpty)
    }

    @Test("Pointer retry: an element click that needs the real pointer behind your window waits for the hands; a stop there posts nothing")
    func pointerRetryPostsNothingAfterAStop() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nclick e2\n" + #"done "ok""#], scene: scene, configure: { $0.confirmations = .never })
        await h.input.setElementClicksNeedPointer()
        let run = Task { await h.runFromFixture("click bold", timeout: .seconds(6)) }
        for _ in 0..<100 where !(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen }) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        await h.session.stop(from: .key)
        _ = await run.value
        #expect(await clicks(h) == 0)
        #expect(await h.input.activations.isEmpty)
    }
}
