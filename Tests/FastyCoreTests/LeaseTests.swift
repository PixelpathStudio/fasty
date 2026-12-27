import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// The apps tasks work in (realtime plan 4.3, M3; SMART_DESIGN_PLAN 5.10): each app is one
/// task's at a time, and an early open for the next request keeps out of them.
@Suite("The tasks' apps")
struct LeaseTests {
    let screen = UUID()

    @Test("The user never holds the hands; holding them claims no app")
    func theUserNeverHoldsTheHands() {
        var l = Leases()
        let userTook = l.acquire(.user)
        #expect(!userTook)
        l.acquire(.task(screen))
        #expect(l.claimedApps.isEmpty)
        #expect(l.handsTask == screen)
        #expect(Leases.Change(event: .grant, owner: .task(screen)).traceFields == ["resource": "hands", "event": "grant", "owner": "task"])
    }
}

/// What went, in order (a Sendable box for the tasks below).
private final class Admitted: Sendable {
    let m = Mutex<[CallPriority]>([])
    func add(_ p: CallPriority) { m.withLock { $0.append(p) } }
    var all: [CallPriority] { m.withLock { $0 } }
}

/// Model calls on the shared key by priority (realtime plan M2): the voice, then the task on screen.
@Suite("Model-call priority")
struct CallSchedulerTests {
    /// Waits until `ok` holds, at most 2 s.
    func until(_ ok: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if ok() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return ok()
    }

    @Test("Screen calls are capped; the voice never waits")
    func screenIsCappedVoiceIsNot() async throws {
        let s = CallScheduler(limits: .init(capacity: 2))
        let s1 = try await s.admit(.screen)
        let s2 = try await s.admit(.screen)
        let third = Admitted()
        let waiter = Task {
            let t = try await s.admit(.screen)
            third.add(.screen)
            return t
        }
        #expect(await until { s.waitingCount[.screen] == 1 })
        let voice1 = try await s.admit(.voice)
        let voice2 = try await s.admit(.voice)
        #expect(s.inFlight == [.screen: 2, .voice: 2])
        #expect(third.all.isEmpty)
        s.done(s1)
        let s3 = try await waiter.value
        #expect(third.all == [.screen])
        [s2, s3, voice1, voice2].forEach(s.done)
        #expect(s.inFlight.isEmpty)
    }

    @Test("A call cancelled while it waits leaves the queue")
    func cancelledWhileWaiting() async throws {
        let s = CallScheduler(limits: .init(capacity: 1))
        let first = try await s.admit(.screen)
        let waiter = Task { try await s.admit(.screen) }
        #expect(await until { s.waitingCount[.screen] == 1 })
        waiter.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiter.value }
        #expect(s.waitingCount.isEmpty)
        s.done(first)
        #expect(s.inFlight.isEmpty)
    }
}
