import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_9.md: your input while a step's card is up, and the last
// milliseconds before a post.
@Suite("Ninth verification fixes", .serialized)
struct NinthVerificationFixesTests {
    /// The task's app (Fixture) is in front; you type in it while the Send card is up, then the
    /// card is answered (its countdown approving, or the approve key mid-typing).
    func cardWhileTyping(_ answer: ApprovalDecision) async -> (lastKey: ContinuousClock.Instant?, click: ContinuousClock.Instant?) {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        // ⌘Return sends (R2 risk): with no judge it gets a card with a countdown, which approves
        // on timeout when `approveOnTimeout` is on.
        // The step that met your typing is not posted on the old look (final plan 5.4): it comes
        // back for a second look, and that turn's step is the one that is posted.
        let h = await Harness(scripts: ["on o1\nkey cmd+return\n" + #"done "old""#, "on o2\nkey cmd+return\n" + #"done "Sent""#], approval: answer, scene: scene,
                              configure: { $0.approveOnTimeout = true })
        h.approvals.upFor.withLock { $0 = .milliseconds(1000) }
        let clickedAt = InstantBox()
        await h.input.setOnPerform { a in if case .key = a { clickedAt.m.withLock { $0 = .now } } }
        let lastKey = InstantBox()
        let typing = Task {
            // You type in Mail's body (the task's app) while the card is up, until it is answered.
            while h.approvals.shown.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(10)) }
            let end = ContinuousClock.now + .milliseconds(900)
            while ContinuousClock.now < end {
                h.user.simulateUser()
                lastKey.m.withLock { $0 = .now }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        _ = await h.runFromFixture("press send", timeout: .seconds(8))
        typing.cancel()
        if answer == .timedOut { #expect(h.approvals.shown.withLock { $0.first?.approveOnTimeout } == true) }
        return (lastKey.m.withLock { $0 }, clickedAt.m.withLock { $0 })
    }

    @Test("R1: the card is approved (countdown, or the approve key) while you type in the task's app: the step waits until you pause",
          arguments: [ApprovalDecision.timedOut, .approved])
    func cardApprovedWhileTyping(answer: ApprovalDecision) async {
        let r = await cardWhileTyping(answer)
        #expect(r.lastKey != nil)
        #expect(r.click != nil, "the approved step was never posted")
        if let k = r.lastKey, let c = r.click {
            let gap = k.duration(to: c)
            print("R1 (\(answer)): step \(gap) after your last key")
            #expect(gap >= .milliseconds(1900), "the step came \(gap) after your last key")
        }
    }

    /// Q1 still holds next to R1: input from before the step never holds it.
    @Test("R1: a card approved with no input since the step began posts at once")
    func cardWithoutTyping() async {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\nclick e3\n" + #"done "Sent""#], approval: .approved, scene: scene)
        let clickedAt = InstantBox()
        await h.input.setOnPerform { a in if case .click = a { clickedAt.m.withLock { $0 = .now } } }
        h.user.simulateUser() // a click into the app before asking
        try? await Task.sleep(for: .milliseconds(200))
        let asked = ContinuousClock.now
        _ = await h.runFromFixture("press send", timeout: .seconds(5))
        let c = clickedAt.m.withLock { $0 }
        #expect(c != nil)
        if let c { #expect(asked.duration(to: c) < .milliseconds(300), "clicked \(asked.duration(to: c)) after the request") }
    }

    /// R2: your key reaches the Mac between the session's last check and the post. The input
    /// sink refuses (as the actuator does, reading InputArbiter's count), nothing is pressed,
    /// and the session treats it as you taking over.
    @Test("R2: a post refused for your input is a takeover, and nothing is pressed")
    func refusedPostIsATakeover() async {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\n" + #"type "thanks""#, #"done "ok""#], scene: scene,
                              configure: { $0.confirmations = .never })
        // Your key always "just" arrived: every guarded post meets it.
        await h.input.setYourInputClock { .now }
        let events = await h.runFromFixture("type thanks", timeout: .seconds(3))
        #expect(await !h.input.actions.contains { if case .type = $0 { true } else { false } })
        #expect(await h.input.refused.contains { if case .type = $0 { true } else { false } })
        #expect(events.contains { if case .state(.paused, _) = $0 { true } else { false } })
        await h.session.stop()
    }
}
