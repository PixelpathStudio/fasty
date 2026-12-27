import FastyCore
import FastyPlatform
import Foundation
import Testing

/// Turns, in-turn repair, the early-action ledger and the hands lease (realtime plan 4.2, 4.3).
@Suite("Turns and repairs")
struct TurnTrackerTests {
    let t0 = MonoInstant.now
    func at(_ s: Double) -> MonoInstant { t0.advanced(by: .milliseconds(Int(s * 1000))) }

    @Test func aSplitStartsATurnOfItsOwn() {
        var tr = TurnTracker()
        let a = tr.speechStarted(at: at(0))
        let u1 = tr.add("open Safari")
        tr.decided(u1, joined: false, accepted: true, at: at(0.5))
        let r4 = tr.speechStarted(at: at(1))
        #expect(r4 == a)
        let u2 = tr.add("find lo-fi on YouTube")
        let b = tr.decided(u2, joined: false, accepted: true, at: at(2))
        #expect(b != a)
        #expect(tr.current?.heardText == "find lo-fi on YouTube")
        #expect(tr.current?.utterances == [u2])
    }

    @Test func speechLongAfterAnAcceptedTurnIsANewTurn() {
        var tr = TurnTracker()
        let a = tr.speechStarted(at: at(0))
        let u1 = tr.add("write to Sam")
        tr.decided(u1, joined: false, accepted: true, at: at(1))
        let r5 = tr.speechStarted(at: at(4))
        #expect(r5 != a)
        // Ignored speech is never continued.
        var tr2 = TurnTracker()
        let b = tr2.speechStarted(at: at(0))
        let v1 = tr2.add("I love this song")
        tr2.decided(v1, joined: false, accepted: false, at: at(1))
        let r6 = tr2.speechStarted(at: at(1.5))
        #expect(r6 != b)
    }

}

@Suite("Hands lease")
struct LeasesTests {
    let t0 = MonoInstant.now
    func at(_ s: Double) -> MonoInstant { t0.advanced(by: .milliseconds(Int(s * 1000))) }

    @Test func recentInputMakesTheUserTheOwner() {
        var h = Leases()
        let task = Leases.Owner.task(UUID())
        let r18 = h.acquire(task)
        #expect(r18)
        #expect(h.owner(now: at(0)) == task)
        #expect(h.mayActivate(for: task, frontFullScreen: false, now: at(0)))
        _ = h.userInput(.keyDown, at: at(1), frontPID: 10)
        #expect(h.owner(now: at(2)) == .user)
        #expect(!h.mayActivate(for: task, frontFullScreen: false, now: at(2.5)))
        #expect(h.mayActivate(for: task, frontFullScreen: false, now: at(3.1)))
        // Moving the pointer or pressing a modifier is not acting.
        _ = h.userInput(.mouseMove, at: at(4), frontPID: 10)
        _ = h.userInput(.flagsChanged, at: at(4), frontPID: 10)
        #expect(h.mayActivate(for: task, frontFullScreen: false, now: at(4.5)))
    }

    @Test func inputPreemptsTheTaskInItsWindows() {
        var h = Leases()
        let id = UUID()
        h.acquire(.task(id))
        let r19 = h.userInput(.mouseDown, at: at(0), frontPID: 10)
        #expect(r19 == .task(id))
        let r20 = h.userInput(.mouseMove, at: at(0), frontPID: 10, mouseGrace: true)
        #expect(r20 == nil)
        // The task works in pids 20 and 30, side by side (VISIBLE_MULTITASK_PLAN 9): input in
        // the user's own app is theirs (the task's steps wait for the hands); in a task window it
        // takes the hands back.
        _ = h.claim(20, for: id)
        _ = h.claim(30, for: id)
        let r21 = h.userInput(.keyDown, at: at(1), frontPID: 10)
        #expect(r21 == nil)
        let r22 = h.userInput(.keyDown, at: at(1), frontPID: 30)
        #expect(r22 == .task(id))
        #expect(!h.mayActivate(for: .task(id), frontFullScreen: false, now: at(1.5)), "it never comes forward while you type")
    }

    @Test func oneHolderAtATime() {
        var h = Leases()
        let a = Leases.Owner.task(UUID())
        let e = Leases.Owner.task(UUID())
        let r23 = h.acquire(a)
        #expect(r23)
        let r24 = h.acquire(e)
        #expect(!r24)
        #expect(!h.mayActivate(for: e, frontFullScreen: false, now: at(0)))
        h.release(a)
        let r25 = h.acquire(e)
        #expect(r25)
        #expect(h.mayActivate(for: e, frontFullScreen: false, now: at(0)))
        #expect(!h.mayActivate(for: e, frontFullScreen: true, now: at(0)))
        let r26 = h.userInput(.keyDown, at: at(0), frontPID: 10)
        #expect(r26 == e)
        #expect(h.mayActivate(for: .user, frontFullScreen: true, now: at(0)))
    }
}
