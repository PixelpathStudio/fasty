import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED.md: the problems the verifier found in the review fixes, and the
// tests it asked for.

@Suite("Verification fixes: stop, hands and focus", .serialized)
struct HandsVerificationFixesTests {
    func keys(_ h: Harness) async -> Int {
        await h.input.actions.filter { if case .key = $0 { return true } else { return false } }.count
    }

    func clicks(_ h: Harness) async -> Int {
        await h.input.actions.filter { if case .click = $0 { return true } else { return false } }.count
    }

    @Test("Problem 1 (high): a stop while a step waits for the hands posts nothing into your window")
    func stopDuringTheHandsWaitPostsNothing() async {
        // The task works behind your full-screen window; ⌘B needs its app in front, so it waits.
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nkey cmd+b\n" + #"done "bold""#], scene: scene, configure: { $0.confirmations = .never })
        let run = Task { await h.runFromFixture("make it bold", timeout: .seconds(6)) }
        for _ in 0..<60 where !(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen }) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen })
        await h.session.stop(from: .key)
        _ = await run.value
        #expect(await keys(h) == 0, "⌘B never reached your window")
        #expect(await h.input.activations.isEmpty)
    }

    @Test("Problem 7: after the wait for the hands, the step shows what it showed before")
    func theStepComesBack() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nkey cmd+b\n" + #"done "bold""#], scene: scene, configure: { $0.confirmations = .never })
        // The app comes forward when activated.
        await h.input.setOnPerform { if case .activate(let pid) = $0 { scene.switchTo(pid) } }
        let run = Task { await h.runFromFixture("make it bold", timeout: .seconds(6)) }
        var steps: [String?] = []
        for _ in 0..<200 {
            let now = await h.session.taskSummaries.first?.step
            if steps.last != now { steps.append(now) }
            if now == Session.waitingFullScreen { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(steps.last == Session.waitingFullScreen)
        let before = steps.dropLast().last ?? nil
        scene.fullScreen.withLock { $0 = false }
        var after: String?? = nil
        for _ in 0..<200 {
            let now = await h.session.taskSummaries.first?.step
            if now != Session.waitingFullScreen { after = .some(now); break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(after == .some(before), "the step before the wait, not a cleared one")
        _ = await run.value
        let acts = await h.input.actions
        #expect(await keys(h) == 1, "\(acts)")
    }

    @Test("Problem 3: a wait for the hands never holds `handle`; the task's own run waits, and a stop there posts nothing")
    func theWaitIsTheTasksOwn() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nclick e2\n" + #"done "ok""#], scene: scene)
        let started = ContinuousClock.now
        await h.session.handle(.task(TaskRequest(text: "make it bold", snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        #expect(ContinuousClock.now - started < .milliseconds(500), "handle returned while the hands were withheld")
        for _ in 0..<60 where !(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen }) {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen })
        await h.session.stop(from: .key)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await clicks(h) == 0)
        #expect(await h.input.activations.isEmpty)
    }
}

@Suite("Verification fixes: what a stop overtakes (one rule, in the pipeline)")
struct StopOrderingVerificationFixesTests {
    let context = GateContext(mode: .open)

    func route(_ text: String, endedAt: MonoInstant, id: UInt64 = 900) -> RouteRequest {
        RouteRequest(id: UtteranceID(id), utterance: Utterance(text: text, source: .handsFree, at: endedAt, turn: TurnID(1)))
    }

    func stopped(at t: MonoInstant) -> (ListeningPipeline, ListeningContext) {
        var p = ListeningPipeline()
        var c = ListeningContext()
        c.now = t
        _ = p.handle(.userStopped, c)
        return (p, c)
    }

    func dropped(_ out: [PipelineAction]) -> Bool {
        out.contains { if case .brief(let b, _) = $0 { b.hasPrefix("Stopped. Also dropped") } else { false } }
            && out.contains { if case .trace("stop.dropped", _) = $0 { true } else { false } }
    }

    @Test("Speech that ended after the stop goes ahead")
    func laterSpeechRuns() {
        let t0 = MonoInstant.now
        var (p, c) = stopped(at: t0)
        c.now = t0.advanced(by: .seconds(1))
        let d = GateDecision(kind: .task, forFasty: .yes, text: "open notes", rule: "test")
        let out = p.handle(.decided(route("open notes", endedAt: t0.advanced(by: .milliseconds(400))), d, context, routedAt: c.now, decidedAt: c.now), c)
        #expect(out.contains { if case .act = $0 { true } else { false } })
        #expect(!dropped(out))
    }
}

@Suite("Verification fixes: early opens follow their speech")
struct EarlyMoveVerificationFixesTests {

    @Test("A segment split off as its own request takes its speech's early opens")
    func aSplitTakesItsOpens() {
        var tr = TurnTracker()
        let t0 = MonoInstant.now
        let first = tr.speechStarted(at: t0)
        let u1 = tr.add("open Safari", at: t0)
        _ = tr.decided(u1, joined: false, accepted: true, at: t0.advanced(by: .milliseconds(300)))
        #expect(tr.speechStarted(at: t0.advanced(by: .seconds(1))) == first, "continues the accepted turn, for now")
        let u2 = tr.add("play some jazz", at: t0.advanced(by: .seconds(2)))
        let own = tr.decided(u2, joined: false, accepted: true, at: t0.advanced(by: .seconds(2.3)))
        #expect(own != first)
        #expect(tr.takeMoves() == [TurnTracker.Move(from: first, to: own!, fromSpeech: tr.speech)])
    }
}

@Suite("Verification fixes: learned shortcuts", .serialized)
struct ShortcutVerificationFixesTests {

}

@Suite("Verification fixes: tests the verifier listed")
struct ListedVerificationTests {

    var press: EarlyContext {
        var c = EarlyContext()
        c.pushToTalk = true
        return c
    }

}
