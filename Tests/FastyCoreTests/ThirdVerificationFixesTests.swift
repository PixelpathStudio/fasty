import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_3.md: the third verifier's new problems.

@Suite("Third verification fixes: the first look keeps its header", .serialized)
struct ThirdFirstLookTests {
    /// The Fixture is read through screenshots, which show your window while it is behind
    /// yours: the first look is the one that waits for the hands to bring it forward, so a key,
    /// "wait" or a stop can come before it.
    /// Decided from what the window holds (SMART_DESIGN_PLAN 5.3): it lists no elements.
    func seenByPixels(_ h: Harness) { h.ax.elements = [] }

    func waiting(_ h: Harness) async -> Bool {
        for _ in 0..<100 {
            if await h.session.taskSummaries.contains(where: { $0.step == Session.waitingFullScreen }) { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return false
    }

    func firstRequest(_ h: Harness, within: Duration = .seconds(8)) async -> String? {
        let deadline = ContinuousClock.now + within
        while ContinuousClock.now < deadline {
            if let r = h.model.allRequests.first { return entriesText(r) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    @Test("Problem 1: your key during the wait for the hands: the task's first turn still has its header")
    func aKeyDuringTheWait() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\n" + #"done "ok""#], scene: scene)
        try? await Task.sleep(for: .milliseconds(50))
        seenByPixels(h)
        await h.session.handle(.task(TaskRequest(text: "make it bold", snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        #expect(await waiting(h))
        h.user.simulateUser()
        try? await Task.sleep(for: .milliseconds(100))
        scene.fullScreen.withLock { $0 = false }
        let first = await firstRequest(h)
        #expect(first?.contains("harness: the task's record") == true)
        #expect(first?.contains("make it bold") == true)
        await h.session.stop()
    }

    @Test("Problem 1: wait, then continue: the task's first turn still has its header")
    func haltThenContinue() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: ["on o1\n" + #"done "ok""#], scene: scene)
        seenByPixels(h)
        await h.session.handle(.task(TaskRequest(text: "make it bold", snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        #expect(await waiting(h))
        await h.session.handle(.control(.halt, source: .voice))
        try? await Task.sleep(for: .milliseconds(200))
        scene.fullScreen.withLock { $0 = false }
        await h.session.handle(.control(.resume, source: .voice))
        let first = await firstRequest(h)
        #expect(first?.contains("harness: the task's record") == true)
        await h.session.stop()
    }
}

@Suite("Third verification fixes: answers, cleanup and stops")
struct ThirdAnswerAndCleanupTests {

}
