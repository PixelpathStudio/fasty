// The Actuator lives in FastyMac: these tests compile only with FASTY_EAR_TESTS_MAC (see
// AudioRoutingTests.swift).
#if FASTY_EAR_TESTS_MAC
import CoreGraphics
import FastyPlatform
import Foundation
@testable import FastyMac
import Synchronization
import Testing

/// VERIFIED_10: the real Actuator's posting path, with its events recorded instead of posted.
/// Your key or click is "heard" at a chosen event, as if it reached the Mac in the gap after it.
@Suite("The actuator holds back everything after your input but the releases it owes", .serialized)
struct ActuatorPostingTests {
    struct Event: Equatable, CustomStringConvertible {
        var type: CGEventType
        var code: Int
        var at: CGPoint
        var description: String { "\(type.rawValue)/\(code)" }
    }

    final class Recorder: Sendable {
        let events = Mutex<[Event]>([])
        let warps = Mutex<[CGPoint]>([])
        let yourInput = Mutex<MonoInstant?>(nil)
        /// Your mouse button is held when your input arrives (a press), or not (a key).
        let yourButtonDown = Mutex(false)
        let yourInputIsAPress: Bool
        /// Your input arrives right after the event that makes this true goes out.
        let youActAfter: @Sendable ([Event]) -> Bool
        init(yourInputIsAPress: Bool = false, youActAfter: @escaping @Sendable ([Event]) -> Bool) {
            self.yourInputIsAPress = yourInputIsAPress
            self.youActAfter = youActAfter
        }

        var output: EventOutput {
            EventOutput(post: { [self] e in
                let n = events.withLock { list -> [Event] in
                    list.append(Event(type: e.type, code: PostGuard.identity(of: e), at: e.location))
                    return list
                }
                if youActAfter(n) {
                    yourInput.withLock { if $0 == nil { $0 = .now } }
                    if yourInputIsAPress { yourButtonDown.withLock { $0 = true } }
                }
            }, warpPointer: { [self] p in warps.withLock { $0.append(p) } },
               mouseButtonDown: { [self] in yourButtonDown.withLock { $0 } }, insertsThroughAccessibility: false)
        }
        var types: [CGEventType] { events.withLock { $0.map(\.type) } }
    }

    func actuator(_ r: Recorder) async -> Actuator {
        let a = Actuator(ax: AXReader(), output: r.output)
        await a.setYourInputClock { r.yourInput.withLock { $0 } }
        await a.setSpeed(.fast)
        return a
    }

    @Test("A click: your mouse press in the gap after the pointer move: no press, no release, no move back under your button")
    func click() async {
        let r = Recorder(yourInputIsAPress: true) { $0.count == 1 }
        let a = await actuator(r)
        let o = await a.perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), refusingInputAfter: .now)
        #expect(o == .yourInput(partial: false))
        #expect(r.types == [.mouseMoved])
        #expect(r.warps.withLock { $0 }.isEmpty)
    }

    @Test("A click: your key in the gap after the pointer move: no press, no release, and the pointer goes back")
    func clickTrippedByAKey() async {
        let r = Recorder { $0.count == 1 }
        let a = await actuator(r)
        let back = Actuator.pointerNow()
        let o = await a.perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), refusingInputAfter: .now)
        #expect(o == .yourInput(partial: false))
        #expect(r.types == [.mouseMoved])
        #expect(r.warps.withLock { $0.count } == (back == nil ? 0 : 1))
    }

    @Test("A click with your input before it starts posts nothing at all")
    func clickBeforeItStarts() async {
        let r = Recorder { _ in false }
        let a = await actuator(r)
        let since = MonoInstant.now
        r.yourInput.withLock { $0 = .now }
        let o = await a.perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), refusingInputAfter: since)
        #expect(o == .yourInput(partial: false))
        #expect(r.types.isEmpty)
    }

    @Test("A click with no input of yours goes out whole, and the pointer goes back")
    func clickUntouched() async {
        let r = Recorder { _ in false }
        let a = await actuator(r)
        let o = await a.perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), refusingInputAfter: .now)
        #expect(o.isOK)
        #expect(r.types == [.mouseMoved, .leftMouseDown, .leftMouseUp])
        try? await Task.sleep(for: .milliseconds(80))
        #expect(r.warps.withLock { $0.count } == 1)
    }

    @Test("A drag: nothing after the trip but the release of Fasty's own press, where its pointer is")
    func drag() async {
        let r = Recorder { list in list.filter { $0.type == .leftMouseDragged }.count == 3 }
        let a = await actuator(r)
        let o = await a.perform(.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 260, y: 100)), refusingInputAfter: .now)
        #expect(o == .yourInput(partial: true))
        let events = r.events.withLock { $0 }
        #expect(events.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
        #expect(events.last?.at == events.dropLast().last?.at)
    }

    @Test("Typing tripped after the first chunk: that chunk only, and the step says it is partly done",
          .enabled(if: !KeyboardLayout.inputMethodActive(), "an input method types by paste"))
    func typing() async {
        let r = Recorder { list in list.contains { $0.type == .keyUp } }
        let a = await actuator(r)
        let o = await a.perform(.type("abcdefghijklmnopqrstuvwxyz0123456789", sensitive: false), refusingInputAfter: .now)
        #expect(o == .yourInput(partial: true))
        #expect(r.types == [.keyDown, .keyUp])
    }

    @Test("A chord tripped after its modifier: the key never goes out, the modifier is released")
    func chord() async {
        let r = Recorder { $0.count == 1 }
        let a = await actuator(r)
        let o = await a.perform(.key([KeyChord(modifiers: [.command], key: "a")]), refusingInputAfter: .now)
        #expect(o == .yourInput(partial: true))
        let events = r.events.withLock { $0 }
        #expect(events.count == 2)
        #expect(events.first?.code == events.last?.code)          // the modifier, pressed and released
        #expect(!events.contains { $0.code == 0 })                // "a" never pressed or released
        #expect(await a.heldModifiers().isEmpty)
    }
}
/// Final plan 5.4: the step's grant is asked for right before every post by the real Actuator.
@Suite("The actuator posts nothing after the step's grant went but the releases it owes", .serialized)
struct ActuatorGrantTests {
    typealias Recorder = ActuatorPostingTests.Recorder

    func perform(_ action: PlatformAction, revokeWhen: @escaping @Sendable ([ActuatorPostingTests.Event]) -> Bool,
                 revokedBefore: Bool = false) async -> (ActionOutcome, Recorder) {
        let permit = InputPermit()
        let grant = InputGrant(task: UUID(), revision: 0, run: 1, step: 1)
        permit.give(grant)
        if revokedBefore { permit.revoke() }
        let r = Recorder { list in
            if revokeWhen(list) { permit.revoke() }
            return false
        }
        let a = Actuator(ax: AXReader(), output: r.output)
        await a.setSpeed(.fast)
        // No clock for your input here: the grant alone must hold the step back.
        let o = await InputPermit.$bound.withValue((grant, permit)) { await a.perform(action, refusingInputAfter: nil) }
        return (o, r)
    }

    @Test("A click whose grant went before it starts posts nothing at all")
    func clickWithdrawnBeforeItStarts() async {
        let (o, r) = await perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), revokeWhen: { _ in false }, revokedBefore: true)
        #expect(o == .failed(PostGuard.withdrawnMessage))
        #expect(r.types.isEmpty)
    }

    @Test("A click whose grant goes after the pointer move: no press, no release")
    func clickWithdrawnOnItsWay() async {
        let (o, r) = await perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), revokeWhen: { $0.count == 1 })
        #expect(o == .failed(PostGuard.withdrawnMessage))
        #expect(r.types == [.mouseMoved])
    }

    @Test("A drag whose grant goes part-way: nothing more but the release of its own press, and it says it stopped part-way")
    func dragWithdrawnPartway() async {
        let (o, r) = await perform(.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 260, y: 100)),
                                   revokeWhen: { list in list.filter { $0.type == .leftMouseDragged }.count == 3 })
        #expect(o == .failed(PostGuard.withdrawnPartwayMessage))
        #expect(r.types == [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged, .leftMouseUp])
    }

    @Test("A chord whose grant goes after its modifier: the key never goes out, the modifier is released")
    func chordWithdrawn() async {
        let (o, r) = await perform(.key([KeyChord(modifiers: [.command], key: "a")]), revokeWhen: { $0.count == 1 })
        if case .failed(let why) = o { #expect(why.hasPrefix("withdrawn") || why.hasPrefix("stopped part-way")) } else { Issue.record("\(o)") }
        let events = r.events.withLock { $0 }
        #expect(events.count == 2)
        #expect(events.last?.type == .flagsChanged || events.last?.type == .keyUp)
    }

    @Test("With the grant held throughout, the click goes out whole")
    func clickGranted() async {
        let (o, r) = await perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), revokeWhen: { _ in false })
        #expect(o.isOK)
        #expect(r.types == [.mouseMoved, .leftMouseDown, .leftMouseUp])
    }
}

/// SMART_DESIGN_PLAN 5.6: a stroke is one compound action with a guaranteed release.
@Suite("Strokes: keys held are carried, and everything pressed is let go whatever ends the stroke", .serialized)
struct ActuatorStrokeTests {
    struct Posted: Equatable {
        var type: CGEventType
        var flags: CGEventFlags
        var at: CGPoint
    }

    final class Tape: Sendable {
        let posted = Mutex<[Posted]>([])
        let warps = Mutex(0)
        let yourKey = Mutex<MonoInstant?>(nil)
        let yourMove = Mutex<MonoInstant?>(nil)
        /// Called with everything posted so far, right after each event goes out.
        let after: @Sendable (Tape, [Posted]) -> Void
        init(after: @escaping @Sendable (Tape, [Posted]) -> Void = { _, _ in }) { self.after = after }
        var output: EventOutput {
            EventOutput(post: { [self] e in
                let all = posted.withLock { list -> [Posted] in
                    list.append(Posted(type: e.type, flags: e.flags, at: e.location))
                    return list
                }
                after(self, all)
            }, warpPointer: { [self] _ in warps.withLock { $0 += 1 } }, mouseButtonDown: { false }, insertsThroughAccessibility: false)
        }
        var all: [Posted] { posted.withLock { $0 } }
        var types: [CGEventType] { all.map(\.type) }
    }

    func actuator(_ t: Tape) async -> Actuator {
        let a = Actuator(ax: AXReader(), output: t.output)
        await a.setYourInputClock { t.yourKey.withLock { $0 } }
        await a.setYourPointerClock { t.yourMove.withLock { $0 } }
        await a.setSpeed(.fast)
        return a
    }

    static func dragged(_ list: [Posted]) -> Int { list.filter { $0.type == .leftMouseDragged }.count }

    @Test("A path goes through every point as one press and one release")
    func pathThroughPoints() async {
        let t = Tape()
        let a = await actuator(t)
        let points = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 200, y: 180)]
        let o = await a.perform(.stroke(points: points, modifiers: []), refusingInputAfter: .now)
        #expect(o.isOK)
        let all = t.all
        #expect(all.first?.type == .mouseMoved)
        #expect(all.filter { $0.type == .leftMouseDown }.count == 1)
        #expect(all.filter { $0.type == .leftMouseUp }.count == 1)
        #expect(all.last?.type == .leftMouseUp)
        #expect(all.last?.at == points.last)
        // The corner is reached exactly: a move lands on every point given.
        for p in points.dropFirst() { #expect(all.contains { $0.type == .leftMouseDragged && $0.at == p }) }
        #expect(all.allSatisfy { $0.flags.intersection([.maskShift, .maskCommand, .maskAlternate, .maskControl]).isEmpty })
    }

    @Test("A hold carries its keys on the press, every move and the release, and lets the keys go after")
    func heldKeysAreCarried() async {
        let t = Tape()
        let a = await actuator(t)
        let o = await a.perform(.stroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 160)], modifiers: [.shift]), refusingInputAfter: .now)
        #expect(o.isOK)
        let all = t.all
        // Shift goes down before anything of the mouse, and up after its release.
        #expect(all.first?.type == .flagsChanged || all.first?.type == .keyDown)
        #expect(all.last?.type == .flagsChanged || all.last?.type == .keyUp)
        #expect(!(all.last?.flags.contains(.maskShift) ?? true))
        let mouse = all.filter { [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp].contains($0.type) }
        #expect(mouse.count >= 4)
        #expect(mouse.allSatisfy { $0.flags.contains(.maskShift) })
        #expect(await a.heldModifiers().isEmpty)
    }

    @Test("A plain drag carries no keys")
    func aDragCarriesNoKeys() async {
        let t = Tape()
        let a = await actuator(t)
        _ = await a.perform(.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100)), refusingInputAfter: .now)
        #expect(t.all.allSatisfy { !$0.flags.contains(.maskShift) && !$0.flags.contains(.maskCommand) })
    }

    @Test("Your pointer moving mid-stroke: the button and the keys are let go where the stroke was, and it is not ok")
    func yourPointerEndsTheStroke() async {
        let t = Tape { tape, list in
            if Self.dragged(list) == 3 { tape.yourMove.withLock { if $0 == nil { $0 = .now } } }
        }
        let a = await actuator(t)
        let o = await a.perform(.stroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 100), CGPoint(x: 400, y: 400)], modifiers: [.shift]),
                                refusingInputAfter: .now)
        #expect(o == .yourInput(partial: true))
        let all = t.all
        #expect(Self.dragged(all) == 3)
        #expect(all.filter { $0.type == .leftMouseUp }.count == 1)
        // The release is where the stroke had got to, never at the point it was heading for.
        let lastDrag = all.last { $0.type == .leftMouseDragged }
        #expect(all.first { $0.type == .leftMouseUp }?.at == lastDrag?.at)
        // Shift is released after the button.
        #expect(all.last?.type == .flagsChanged || all.last?.type == .keyUp)
        #expect(await a.heldModifiers().isEmpty)
        // The pointer is left where you have it.
        try? await Task.sleep(for: .milliseconds(80))
        #expect(t.warps.withLock { $0 } == 0)
    }

    @Test("Your pointer does not end a single click: only actions that keep the pointer watch it")
    func aClickIgnoresThePointerClock() async {
        let t = Tape { tape, list in if list.count == 1 { tape.yourMove.withLock { $0 = .now } } }
        let a = await actuator(t)
        let o = await a.perform(.click(.point(CGPoint(x: 400, y: 300)), button: .left, count: 1), refusingInputAfter: .now)
        #expect(o.isOK)
        #expect(t.types == [.mouseMoved, .leftMouseDown, .leftMouseUp])
    }

    @Test("A drag refused before it starts is not reported ok")
    func aRefusedDragIsNotOK() async {
        let t = Tape()
        let a = await actuator(t)
        // Your key came after the session last saw you idle: nothing may be posted.
        let idle = MonoInstant.now
        try? await Task.sleep(for: .milliseconds(5))
        t.yourKey.withLock { $0 = .now }
        let o = await a.perform(.drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 260, y: 100)), refusingInputAfter: idle)
        #expect(!o.isOK)
        #expect(t.types.isEmpty)
    }

    @Test("A stop mid-stroke releases the button and the keys")
    func aStopReleases() async {
        let box = Mutex<Actuator?>(nil)
        let t = Tape { _, list in
            if Self.dragged(list) == 2 { box.withLock { $0 }?.abortCurrentAction() }
        }
        let a = await actuator(t)
        box.withLock { $0 = a }
        let o = await a.perform(.stroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 700, y: 100), CGPoint(x: 700, y: 700)], modifiers: [.option]),
                                refusingInputAfter: .now)
        #expect(!o.isOK)
        let all = t.all
        #expect(all.filter { $0.type == .leftMouseDown }.count == 1)
        #expect(all.filter { $0.type == .leftMouseUp }.count == 1)
        #expect(await a.heldModifiers().isEmpty)
    }

    @Test("Clicks: one press and release at each point, in order")
    func clicksInOrder() async {
        let t = Tape()
        let a = await actuator(t)
        let points = [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 120), CGPoint(x: 500, y: 140)]
        let o = await a.perform(.clicks(points), refusingInputAfter: .now)
        #expect(o.isOK)
        #expect(t.all.filter { $0.type == .leftMouseDown }.map(\.at) == points)
        #expect(t.all.filter { $0.type == .leftMouseUp }.map(\.at) == points)
    }

    @Test("Clicks stop at your key: the clicks after it never go out")
    func clicksStopAtYourKey() async {
        let t = Tape { tape, list in
            if list.filter({ $0.type == .leftMouseUp }).count == 1 { tape.yourKey.withLock { if $0 == nil { $0 = .now } } }
        }
        let a = await actuator(t)
        let o = await a.perform(.clicks([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 120), CGPoint(x: 500, y: 140)]), refusingInputAfter: .now)
        #expect(!o.isOK)
        #expect(t.all.filter { $0.type == .leftMouseDown }.count == 1)
    }
}
#endif
