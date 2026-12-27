// InputArbiter lives in FastyMac: these tests compile only with FASTY_EAR_TESTS_MAC (see
// AudioRoutingTests.swift).
#if FASTY_EAR_TESTS_MAC
import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
@testable import FastyMac
import Testing

/// VERIFIED_8 Q2: the session's notion of your input (`Leases.lastUserInput`, which holds the
/// hands and pre-empts a task in front) is fed only by what InputArbiter's filters pass. The
/// events go through the arbiter's own stream into the lease, as the session's input loop does.
@Suite("InputArbiter's filters feed the hands lease")
struct InputArbiterFilterTests {
    /// Feeds `events` through the arbiter and returns what the lease made of them.
    func lease(_ arbiter: InputArbiter, holder: Leases.Owner?,
               _ events: (InputArbiter) -> Void) async -> (input: Bool, preempted: [Leases.Owner]) {
        var leases = Leases()
        if let holder { _ = leases.acquiring(holder) }
        let stream = arbiter.physicalInput()
        events(arbiter)
        arbiter.hear(.flagsChanged, location: .zero) // ignored: modifiers alone
        // A marker with the filters cleared, so the stream is read up to it.
        arbiter.setOwnUI(rects: [], typing: false)
        await arbiter.setWorkAreas([])
        arbiter.hear(.keyDown, location: .zero, keyCode: 999)
        var pre: [Leases.Owner] = []
        for await e in stream {
            if e.keyCode == 999 { break }
            if let o = leases.userInput(e.kind, at: e.at, frontPID: nil) { pre.append(o) }
        }
        return (leases.lastUserInput != nil, pre)
    }

    /// What the quick test reads instead of asking you to press a key.
    @Test("Fasty's own key presses are counted as heard, and never taken for yours; yours are not counted as its own")
    func ownKeysAreHeard() throws {
        let a = InputArbiter()
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        a.handleListen(type: .keyDown, event: key)
        #expect(a.ownKeysHeard == 0)
        let yours = try #require(a.lastCountedAction())
        key.setIntegerValueField(.eventSourceUserData, value: fastyEventTag)
        a.handleListen(type: .keyDown, event: key)
        #expect(a.ownKeysHeard == 1)
        #expect(a.lastCountedAction() == yours, "not taken for yours")
    }

    @Test("Fasty's hotkeys, typing in its own field and clicks on its windows are not your input")
    func fastysOwn() async {
        let a = InputArbiter()
        a.knowHotkeys([(49, [.maskAlternate])])
        a.setOwnUI(rects: [CGRect(x: 600, y: 700, width: 300, height: 80)], typing: true)
        let task = Leases.Owner.task(UUID())
        let r = await lease(a, holder: task) { a in
            a.hear(.keyDown, location: .zero, keyCode: 49, flags: [.maskAlternate]) // the talk key
            a.hear(.keyDown, location: .zero, keyCode: 0)                         // typing in Fasty's field
            a.hear(.mouseDown, location: CGPoint(x: 650, y: 720))                 // a click on the capsule
        }
        #expect(!r.input)
        #expect(r.preempted.isEmpty)
    }

    @Test("Clicks and scrolls outside the window Fasty works in are yours, not a takeover")
    func outsideTheWorkArea() async {
        let a = InputArbiter()
        await a.setWorkAreas([CGRect(x: 100, y: 100, width: 800, height: 600)])
        let r = await lease(a, holder: .task(UUID())) { a in
            a.hear(.mouseDown, location: CGPoint(x: 1200, y: 800))
            a.hear(.scroll, location: CGPoint(x: 1200, y: 800))
        }
        #expect(!r.input)
        #expect(r.preempted.isEmpty)
    }

    @Test("A click in the work area or a key in the app in front is your input and takes the hands back")
    func yourInput() async {
        let a = InputArbiter()
        await a.setWorkAreas([CGRect(x: 100, y: 100, width: 800, height: 600)])
        let task = Leases.Owner.task(UUID())
        let click = await lease(a, holder: task) { a in
            a.hear(.mouseDown, location: CGPoint(x: 300, y: 300))
        }
        #expect(click.input)
        #expect(click.preempted == [task])
        let key = await lease(a, holder: task) { a in
            a.hear(.keyDown, location: .zero, keyCode: 0)
        }
        #expect(key.input)
        #expect(key.preempted == [task])
    }

    /// VERIFIED_9 R2, VERIFIED_10: the actuator's last-moment check reads the arbiter's own
    /// count. A pointer move or a click on Fasty's card doesn't trip it; your key after the check
    /// does, and then only releases of presses that went out are allowed.
    @Test("The post guard trips on your counted key or click, and pairs releases with posted presses")
    func postGuard() async throws {
        let a = InputArbiter()
        a.setOwnUI(rects: [CGRect(x: 600, y: 700, width: 300, height: 80)], typing: false)
        a.hear(.keyDown, location: .zero, keyCode: 0) // before the check: how you asked
        try await Task.sleep(for: .milliseconds(5))
        let g = PostGuard(since: .now, yourLastAction: { a.lastCountedAction() })
        #expect(g.allows(.keyDown, code: 0))
        a.hear(.mouseMove, location: CGPoint(x: 10, y: 10), delta: (40, 0)) // moving: not acting
        a.hear(.mouseDown, location: CGPoint(x: 650, y: 720))               // Fasty's card
        #expect(g.allows(.leftMouseDown, code: -1))
        a.hear(.keyDown, location: .zero, keyCode: 0)                       // you, now
        #expect(!g.allows(.keyDown, code: 5))
        #expect(g.refused && g.postedAPress)
        #expect(!g.allows(.mouseMoved, code: -1))
        #expect(!g.allows(.leftMouseDragged, code: -1))
        #expect(!g.allows(.keyUp, code: 5))   // its press never went out
        #expect(g.allows(.keyUp, code: 0))
        #expect(!g.allows(.keyUp, code: 0))  // released once only
        #expect(g.allows(.leftMouseUp, code: -1))
    }
}
#endif
