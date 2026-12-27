import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// The realtime reviews of 22 December (docs/REVIEW_P0_P1.md, docs/REVIEW_P2_P3.md): each test
// names the finding it covers.

@Suite("Review fixes 2026-12-22: learned shortcuts (W5)")
struct ShortcutReviewFixesTests {
    static let ask = "open TextEdit and type hello"

    func step(_ line: String, _ app: String? = nil, _ bundle: String? = nil) -> ShortcutStep {
        ShortcutStep.from(line: line, app: app, bundleID: bundle, tier: .r1)!
    }

    @Test("P2/P3 bug 1: a routine saved before the rule loads as a hint")
    func oldRoutinesLoadAsHints() throws {
        var r = Routine(request: "make it bold", intent: ["make", "bold"], steps: [step("key cmd+b", "Notes", "com.apple.Notes")],
                        endApp: "Notes", endBundleID: "com.apple.Notes", createdAt: Date(), lastWorkedAt: Date())
        r.state = .promoted
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        json.removeValue(forKey: "complete")
        let old = try JSONDecoder().decode(Routine.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.complete == false)
        #expect(old.state == .shadow)
    }
}

@Suite("Review fixes 2026-12-22: repairs and control words")
struct RepairReviewFixesTests {

}

@Suite("Review fixes 2026-12-22: listening off the event path (B3)")
struct ListenerLaneReviewFixesTests {

    @Test("Speech while an earlier segment is decided belongs to that segment's turn until the decision")
    func undecidedSpeechJoinsItsTurn() {
        var tr = TurnTracker()
        let t0 = MonoInstant.now
        let first = tr.speechStarted(at: t0)
        let u1 = tr.add("open Safari", at: t0)
        // Nothing accepted yet, so before the fix this opened a new turn and the decision lost
        // the segment.
        #expect(tr.speechStarted(at: t0.advanced(by: .seconds(1.5))) == first)
        #expect(tr.decided(u1, joined: false, accepted: true, at: t0.advanced(by: .seconds(1.6))) == first)
        let u2 = tr.add("play some jazz", at: t0.advanced(by: .seconds(2)))
        let second = tr.decided(u2, joined: false, accepted: true, at: t0.advanced(by: .seconds(2.5)))
        #expect(second != nil && second != first, "decided on its own, it is a turn of its own")
    }
}

@Suite("Review fixes 2026-12-22: stop, focus and undo in the session", .serialized)
struct SessionReviewFixesTests {
    func clicks(_ h: Harness) async -> Int {
        await h.input.actions.filter { if case .click = $0 { return true } else { return false } }.count
    }

    // B3's drop of requests said before a stop is the pipeline's (`stoppedAt`): see
    // StopOrderingVerificationFixesTests and PipelineTests.

    @Test("Patchwork: the held look comes from the session's freeze, one event each way")
    func softStopIsOneEvent() async {
        let h = await Harness(scripts: [])
        let events = h.session.events
        let collector = Task { () -> [Bool] in
            var out: [Bool] = []
            for await e in events { if case .softStop(let on) = e { out.append(on); if out.count == 2 { break } } }
            return out
        }
        try? await Task.sleep(for: .milliseconds(50))
        await h.session.softFreeze()
        await h.session.resumeAfterSoftStop()
        let timer = Task { try? await Task.sleep(for: .seconds(2)); collector.cancel() }
        #expect(await collector.value == [true, false])
        timer.cancel()
    }

    @Test("B1: a full-screen window in front holds the task until you leave it; nothing comes forward without the grant")
    func fullScreenHoldsTheHands() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\nclick e2\ndone \"ok\""], scene: scene)
        let run = Task { await h.runFromFixture("make it bold", timeout: .seconds(8)) }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(await h.input.activations.isEmpty)
        #expect(await h.session.taskSummaries.contains { $0.step == Session.waitingFullScreen })
        #expect(await clicks(h) == 0)
        scene.fullScreen.withLock { $0 = false }
        _ = await run.value
        #expect(await h.input.activations.first == 4242)
    }
}
