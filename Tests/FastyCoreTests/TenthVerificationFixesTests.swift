import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_10.md: what the session does with a post your input held back
// partway, and the learned-shortcut replay's own last-moment check. The actuator's posting path
// itself is tested in FastyEarTests (ActuatorPostingTests).
@Suite("Tenth verification fixes", .serialized)
struct TenthVerificationFixesTests {
    @Test("A text partly typed before your key held the rest back is logged as partly typed, result unknown")
    func partlyTyped() async {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\n" + #"type "thanks for the update""#, #"done "ok""#], scene: scene,
                              configure: { $0.confirmations = .never })
        await h.input.setYourInputClock { .now }
        await h.input.setRefusesPartway()
        let events = await h.runFromFixture("type thanks for the update", timeout: .seconds(3))
        #expect(events.contains { if case .state(.paused, _) = $0 { true } else { false } })
        let steps = await h.session.tasks.items.flatMap(\.executedSteps)
        #expect(steps.contains(#"type "thanks for the update" (partly typed, result unknown)"#), "\(steps)")
        await h.session.stop()
    }

    @Test("A text held back before anything went out is not logged as done or partly done")
    func nothingTyped() async {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\n" + #"type "thanks""#, #"done "ok""#], scene: scene,
                              configure: { $0.confirmations = .never })
        await h.input.setYourInputClock { .now }
        _ = await h.runFromFixture("type thanks", timeout: .seconds(3))
        #expect(await h.session.tasks.items.flatMap(\.executedSteps).isEmpty)
        await h.session.stop()
    }
}
