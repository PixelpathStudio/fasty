import AppKit
import ApplicationServices
import Carbon
import FastyPlatform
import Foundation

/// Performs actions on the Mac (plan 8). Semantic accessibility actions first; synthetic,
/// tagged CGEvents when there is no semantic way.
public actor Actuator: InputSink {
    private let ax: AXReader
    private var held: Set<Modifier> = [] {
        didSet { let h = held; Self.holding.withLock { $0.modifiers = h } }
    }
    private var mouseDown = false {
        didSet { let m = mouseDown; Self.holding.withLock { $0.mouse = m } }
    }
    /// What Fasty is pressing right now, readable without the actor (at quit).
    private static let holding = Locked(Holding())
    private struct Holding { var modifiers: Set<Modifier> = []; var mouse = false }
    private var speed: ActuationSpeed = .balanced
    /// Called before a synthetic click, scroll or drag at a point, so Fasty's own always-visible
    /// island can let it through to the app underneath.
    private var pointerGuard: (@Sendable (CGPoint) async -> Void)?
    public func setPointerGuard(_ g: @escaping @Sendable (CGPoint) async -> Void) { pointerGuard = g }
    /// Your last key, click, drag or scroll as the input monitor counted it (`InputArbiter.lastCountedAction`).
    private var yourLastAction: (@Sendable () -> MonoInstant?)?
    public func setYourInputClock(_ c: @escaping @Sendable () -> MonoInstant?) { yourLastAction = c }
    /// When you last moved the pointer in the window Fasty works in, as the input monitor counted
    /// it (`InputArbiter.lastCountedMove`). A stroke in progress is let go the moment it changes.
    private var yourLastMove: (@Sendable () -> MonoInstant?)?
    public func setYourPointerClock(_ c: @escaping @Sendable () -> MonoInstant?) { yourLastMove = c }
    /// The check of one `perform`, task-local so an activation the session makes meanwhile on the
    /// same actor neither clears nor inherits it.
    @TaskLocal static var postGuard: PostGuard?
    let source: CGEventSource?
    /// Bumped by `abortCurrentAction`; long actions stop when it changes.
    private let abortGeneration = Locked(0)
    /// Where events go: the system, or a recorder in tests.
    private let output: EventOutput

    public init(ax: AXReader, output: EventOutput = .system) {
        self.ax = ax
        self.output = output
        // A private state source, so events never pick up modifier keys the user is physically
        // holding (for example ⌥ while holding the talk hotkey while a task starts on the words so far).
        source = CGEventSource(stateID: .privateState)
        source?.userData = fastyEventTag
    }

    public nonisolated func abortCurrentAction() {
        abortGeneration.withLock { $0 += 1 }
    }

    /// Release every modifier key and the mouse buttons synchronously, from any thread. Used at
    /// quit and by the crash watchdog, when the actor may never run again (plan 8.3).
    /// `onlyIfFastyHolds`: at a normal quit, do nothing unless Fasty pressed something. The crash
    /// watchdog cannot know, so it releases everything.
    public nonisolated static func releaseEverythingNow(onlyIfFastyHolds: Bool = false) {
        if onlyIfFastyHolds {
            let h = holding.withLock { $0 }
            if h.modifiers.isEmpty && !h.mouse { return }
        }
        let src = CGEventSource(stateID: .privateState)
        src?.userData = fastyEventTag
        for code in KeyboardLayout.modifierKeyCodes.values {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
            e?.flags = []
            e?.setIntegerValueField(.eventSourceUserData, value: fastyEventTag)
            e?.post(tap: .cghidEventTap)
        }
        let loc = CGEvent(source: nil)?.location ?? .zero
        for (type, button) in [(CGEventType.leftMouseUp, CGMouseButton.left), (.rightMouseUp, .right)] {
            // Only if a button is down, so a stray up event never reaches an app.
            guard CGEventSource.buttonState(.hidSystemState, button: button) else { continue }
            let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: loc, mouseButton: button)
            e?.setIntegerValueField(.eventSourceUserData, value: fastyEventTag)
            e?.post(tap: .cghidEventTap)
        }
    }

    nonisolated func currentGeneration() -> Int { abortGeneration.withLock { $0 } }

    public func setSpeed(_ speed: ActuationSpeed) { self.speed = speed }

    public func heldModifiers() -> Set<Modifier> { held }

    var gap: Duration {
        switch speed {
        case .deliberate: .milliseconds(40)
        case .balanced: .milliseconds(8)
        case .fast: .milliseconds(2)
        }
    }

    /// Posts one event; false when it was not posted (no event, or the last-moment check of
    /// your input held it back, `PostGuard`).
    @discardableResult
    func post(_ e: CGEvent?, flags: CGEventFlags = []) -> Bool {
        guard let e else { return false }
        // Your key or click since the session last saw you idle: nothing lands in the middle of
        // your typing or under your button, and no release goes out for a press Fasty didn't post.
        if let g = Self.postGuard, !g.allows(e.type, code: PostGuard.identity(of: e)) { return false }
        e.setIntegerValueField(.eventSourceUserData, value: fastyEventTag)
        // Explicit flags on every event: only the modifiers Fasty itself means to press. A stroke
        // with keys held passes them, so the app sees the keys on every press, move and release.
        e.flags = flags
        output.post(e)
        return true
    }

    /// Whether the pointer stays where Fasty's move left it: the check held back the action
    /// because of your input while your own mouse button is down. Moving it back then would move
    /// it under your held button (a drag of yours). A trip from your key moves it back as usual:
    /// a warp posts no event, so it is never input.
    private func leavePointerForYou() -> Bool {
        guard let g = Self.postGuard, g.refused else { return false }
        return output.mouseButtonDown()
    }

    public func releaseAll() {
        for m in held {
            if let code = KeyboardLayout.modifierKeyCodes[m] { post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)) }
        }
        held = []
        if mouseDown {
            let loc = CGEvent(source: nil)?.location ?? .zero
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left))
            mouseDown = false
        }
    }

    // MARK: Dispatch

    public func performInPlace(_ action: PlatformAction, pid: pid_t) async -> ActionOutcome {
        func element(_ id: ElementID) -> AXUIElement? {
            guard let (e, owner) = ax.axElement(for: id), owner == pid else { return nil }
            return e
        }
        switch action {
        case .click(.element(let id, _), button: .left, count: 1):
            guard let e = element(id) else { return .failed("element \(id) is not in that app any more") }
            let role = AXReader.string(AXReader.attr(e, kAXRoleAttribute)) ?? ""
            guard Self.pressableRoles.contains(role) else { return .unsupported("needs the real pointer") }
            return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success ? .ok(detail: "ax:press in place") : .failed("the app did not press it")
        case .setValue(let id, let value):
            guard let e = element(id) else { return .failed("element \(id) is not in that app any more") }
            let role = AXReader.string(AXReader.attr(e, kAXRoleAttribute)) ?? ""
            // An open list lies over its window, and a date box takes keys.
            if Self.listRoles.contains(role) || ElementSummary.dateRoles.contains(role) { return .unsupported("needs its window in front") }
            if role == "AXCheckBox" || role == "AXSwitch" || role == "AXRadioButton" {
                let want = ["1", "true", "on", "yes", "checked"].contains(value.lowercased())
                let current = (AXReader.attr(e, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
                if want != current, AXUIElementPerformAction(e, kAXPressAction as CFString) != .success { return .failed("the app did not press it") }
                return .ok(detail: "ax:press in place")
            }
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
            guard settable.boolValue, AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, value as CFString) == .success else {
                return .unsupported("needs the real keyboard")
            }
            try? await Task.sleep(for: .milliseconds(15))
            // Some fields show the text but keep their old value inside (web pages): only a value
            // that reads back is done.
            return (AXReader.string(AXReader.attr(e, kAXValueAttribute)) ?? "") == value ? .ok(detail: "ax:set in place") : .unsupported("needs the real keyboard")
        case .readValue(let id):
            guard element(id) != nil else { return .failed("element \(id) is not in that app any more") }
            return readValue(id)
        default:
            return .unsupported("needs the screen")
        }
    }

    /// Moves the app's window whose frame is nearest `from` to `frame` (global points, top-left
    /// origin) through Accessibility, without raising it or taking focus (VISIBLE_MULTITASK_PLAN
    /// 9). The system keeps a window below the menu bar: a window pushed down is made shorter, so
    /// it still ends where `frame` does. Returns the frame it really has then.
    public func placeWindow(pid: pid_t, from: CGRect, to frame: CGRect) async -> CGRect? {
        guard let w = Self.window(of: pid, near: from) else { return nil }
        // An app whose pages are read has this on (`AXReader.prepare`), and then it animates every
        // change of a window's frame and answers with a frame of the middle of it: the next change
        // starts from there. It is off while the window moves.
        let app = AXUIElementCreateApplication(pid), enhanced = "AXEnhancedUserInterface" as CFString
        let animates = (AXReader.attr(app, enhanced as String) as? Bool) == true
        if animates { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanFalse) }
        defer { if animates { AXUIElementSetAttributeValue(app, enhanced, kCFBooleanTrue) } }
        func set(_ name: String, _ value: AXValue?) -> Bool {
            guard let value else { return false }
            return AXUIElementSetAttributeValue(w, name as CFString, value) == .success
        }
        var origin = frame.origin
        var size = frame.size
        // Size first, then position, then size again: a large window can't move where it doesn't fit.
        _ = set(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
        // A busy app answers late and has moved all the same: its frame says what became of it.
        let moved = set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
        var landed = AXReader.frame(of: w)
        for _ in 0..<5 where !moved && landed.origin != origin {
            try? await Task.sleep(for: .milliseconds(40))
            landed = AXReader.frame(of: w)
        }
        guard moved || landed.origin == origin else { return nil }
        size.height = frame.maxY - max(landed.minY, frame.minY)
        _ = set(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
        return AXReader.frame(of: w)
    }

    /// The app's window whose frame is nearest `frame`, of those `wanted` keeps.
    private static func window(of pid: pid_t, near frame: CGRect, where wanted: (AXUIElement) -> Bool = { _ in true }) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        guard let windows = AXReader.attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        func gap(_ r: CGRect) -> CGFloat {
            abs(r.minX - frame.minX) + abs(r.minY - frame.minY) + abs(r.width - frame.width) + abs(r.height - frame.height)
        }
        return windows.filter(wanted).min { gap(AXReader.frame(of: $0)) < gap(AXReader.frame(of: $1)) }
    }

    /// Changes a window's arrangement through its own Accessibility attributes (THIRD_RUN_PLAN
    /// L10). Only the request is reported: the change itself takes the length of an animation.
    private func arrange(_ act: WindowAct, pid: pid_t, near frame: CGRect) async -> ActionOutcome {
        func isSet(_ w: AXUIElement, _ name: String) -> Bool { (AXReader.attr(w, name) as? Bool) == true }
        func set(_ w: AXUIElement?, _ name: String, _ on: Bool, none: String) -> ActionOutcome {
            guard let w else { return .failed(none) }
            return AXUIElementSetAttributeValue(w, name as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == .success
                ? .ok(detail: "ax:window") : .failed("the window does not take that")
        }
        let minimised = kAXMinimizedAttribute as String
        switch act {
        case .fullScreen:
            return set(Self.window(of: pid, near: frame) { !isSet($0, minimised) }, "AXFullScreen", true, none: "the app has no window to put in full screen")
        case .exitFullScreen:
            // Only a window that is in full screen: the nearest to where the target window is now.
            return set(Self.window(of: pid, near: frame) { isSet($0, "AXFullScreen") }, "AXFullScreen", false, none: "no window of the app is in full screen")
        case .minimise:
            return set(Self.window(of: pid, near: frame) { !isSet($0, minimised) }, minimised, true, none: "the app has no window to minimise")
        case .restore:
            return set(Self.window(of: pid, near: frame) { isSet($0, minimised) }, minimised, false, none: "no window of the app is minimised")
        case .zoom:
            guard let w = Self.window(of: pid, near: frame, where: { !isSet($0, minimised) }), let b = AXReader.attr(w, kAXZoomButtonAttribute),
                  CFGetTypeID(b) == AXUIElementGetTypeID() else { return .failed("the window has no zoom control") }
            let button = b as! AXUIElement
            // The control of a window that can go full screen does that when pressed: it zooms
            // by an action of its own.
            var names: CFArray?
            AXUIElementCopyActionNames(button, &names)
            let zoom = "AXZoomWindow"
            let action: String
            if ((names as? [String]) ?? []).contains(zoom) {
                action = zoom
            } else if AXReader.string(AXReader.attr(button, kAXSubroleAttribute)) == (kAXZoomButtonSubrole as String) {
                action = kAXPressAction as String
            } else {
                return .failed("the window cannot be zoomed")
            }
            return AXUIElementPerformAction(button, action as CFString) == .success ? .ok(detail: "ax:window") : .failed("the window does not take that")
        case .move(let to):
            return await placeWindow(pid: pid, from: frame, to: to) != nil ? .ok(detail: "ax:window") : .failed("the window cannot be moved")
        }
    }

    public func perform(_ action: PlatformAction, refusingInputAfter since: MonoInstant?) async -> ActionOutcome {
        // The step's grant (final plan 5.4), asked for right before every post like your input.
        let granted = InputPermit.bound.map { b in { @Sendable in b.permit.holds(b.grant) } }
        let clock = since == nil ? nil : yourLastAction
        // A stroke or a click sequence holds the pointer for a while: your own pointer moving in
        // the window meanwhile lets it go (SMART_DESIGN_PLAN 5.6: the owner always wins).
        let moves = since == nil || !Self.holdsThePointer(action) ? nil : yourLastMove
        guard clock != nil || granted != nil || moves != nil else { return await dispatch(action) }
        // A trip ends the action at once: its loops stop, and Paused shows without delay.
        let g = PostGuard(since: since ?? .now, yourLastAction: clock ?? { nil }, yourLastMove: moves, granted: granted,
                          onTrip: { [weak self] in self?.abortCurrentAction() })
        // Accessibility presses and value sets post no event, and a click's first event is a
        // pointer move: the check comes before the action too.
        if !g.stillIdle() { return g.withdrawn ? .failed(PostGuard.withdrawnMessage) : .yourInput(partial: false) }
        let outcome = await Self.$postGuard.withValue(g) { await dispatch(action) }
        if g.withdrawn { return .failed(g.postedAPress ? PostGuard.withdrawnPartwayMessage : PostGuard.withdrawnMessage) }
        return g.refused ? .yourInput(partial: g.postedAPress) : outcome
    }

    private func dispatch(_ action: PlatformAction) async -> ActionOutcome {
        switch action {
        case .click(let target, let button, let count): return await click(target, button: button, count: count)
        case .type(let text, let sensitive): return await type(text, sensitive: sensitive)
        case .key(let chords): return await keys(chords)
        case .scroll(let p, let dir, let amount): return await scroll(at: p, direction: dir, amount: amount)
        case .scrollToVisible(let id): return scrollToVisible(id)
        case .drag(let from, let to): return await stroke([from, to], modifiers: [])
        case .stroke(let points, let modifiers): return await stroke(points, modifiers: modifiers)
        case .clicks(let points): return await clicks(points)
        case .setValue(let id, let v): return await setValue(id, v)
        case .menu(let pid, let path): return menu(pid: pid, path: path)
        case .arrange(let act, let pid, let near): return await arrange(act, pid: pid, near: near)
        case .open(let kind, let value, let activate): return await open(kind, value, activate: activate)
        case .openURL(let value, let app, let activate): return await openURL(value, in: app, activate: activate)
        case .readValue(let id): return readValue(id)
        case .activate(let pid): return await activate(pid)
        case .raise(let window): return await raise(window)
        case .newWindow(let pid): return newWindow(pid)
        }
    }

    // MARK: Pointer

    static let pressableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuBarItem", "AXPopUpButton", "AXMenuButton",
        "AXLink", "AXTab", "AXDisclosureTriangle", "AXDockItem", "AXSwitch", "AXToggle", "AXIncrementor",
    ]

    private func click(_ target: ResolvedTarget, button: MouseButton, count: Int) async -> ActionOutcome {
        var point = target.point
        if case .element(let id, _) = target, let (e, _) = ax.axElement(for: id) {
            let role = AXReader.string(AXReader.attr(e, kAXRoleAttribute)) ?? ""
            if button == .left, count == 1, Self.pressableRoles.contains(role) {
                if AXUIElementPerformAction(e, kAXPressAction as CFString) == .success { return .ok(detail: "ax:press") }
            }
            if button == .right {
                if AXUIElementPerformAction(e, kAXShowMenuAction as CFString) == .success { return .ok(detail: "ax:showmenu") }
            }
            // Text fields: focus semantically so a following `type` lands there even if the click misses.
            let isText = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role)
            // No point means the session found another window covering the element (plan 5.3):
            // never click through it.
            if point == nil { return .failed("another window covers the element, so it cannot be clicked; it can only be pressed semantically") }
            if isText { AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
        }
        guard let p = point else { return .failed("the element has no position on screen") }
        let back = Self.pointerNow()
        await syntheticClick(at: p, button: button, count: count)
        await putPointerBack(back)
        return .ok(detail: "synthetic")
    }

    /// Where your pointer is now (global, top-left origin).
    static func pointerNow() -> CGPoint? { CGEvent(source: nil)?.location }

    /// Fasty's clicks borrow the real pointer only for the click itself (listening plan 4B): your
    /// pointer goes back to where you left it, without a move event, so it is not a takeover.
    /// Fasty's own drawn ring shows where it clicked.
    private func putPointerBack(_ p: CGPoint?) async {
        guard let p else { return }
        try? await Task.sleep(for: .milliseconds(40))  // let the app receive the click first
        // Checked after the wait, so a press of yours inside it keeps the pointer under it too.
        guard !leavePointerForYou() else { return }
        output.warpPointer(p)
    }

    func syntheticClick(at p: CGPoint, button: MouseButton, count: Int) async {
        await pointerGuard?(p)
        let (down, up, btn): (CGEventType, CGEventType, CGMouseButton) = button == .left
            ? (.leftMouseDown, .leftMouseUp, .left) : (.rightMouseDown, .rightMouseUp, .right)
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: btn))
        try? await Task.sleep(for: gap)
        for i in 1...max(count, 1) {
            let d = CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: p, mouseButton: btn)
            d?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            guard post(d) else { return }
            mouseDown = button == .left
            let u = CGEvent(mouseEventSource: source, mouseType: up, mouseCursorPosition: p, mouseButton: btn)
            u?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
            post(u)
            mouseDown = false
            if i < count { try? await Task.sleep(for: .milliseconds(30)) }
        }
    }

    private func scroll(at p: CGPoint, direction: ScrollDirection, amount: Int) async -> ActionOutcome {
        let back = Self.pointerNow()
        defer { Task { await self.putPointerBack(back) } }
        await pointerGuard?(p)
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        try? await Task.sleep(for: gap)
        let lines = Int32(max(amount, 1) * 3)
        var dy: Int32 = 0
        var dx: Int32 = 0
        switch direction {
        case .up: dy = lines
        case .down: dy = -lines
        case .left: dx = lines
        case .right: dx = -lines
        }
        post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        return .ok(detail: "synthetic")
    }

    /// Actions that keep the pointer for more than one press.
    static func holdsThePointer(_ a: PlatformAction) -> Bool {
        switch a {
        case .drag, .stroke, .clicks: true
        default: false
        }
    }

    /// The longest a stroke's moves take in all, however many points it has: well inside the
    /// session's deadline for one action.
    static let strokeBudgetMs = 3000.0

    /// One compound action (SMART_DESIGN_PLAN 5.6): the keys go down, the button is pressed at
    /// the first point, the pointer moves through every other point, the button is released, the
    /// keys go up. The release is guaranteed: whatever ends the stroke early (a stop, the step's
    /// grant taken away, your own key, click or pointer, a deadline), the button and every key it
    /// pressed are let go where the pointer is, and the stroke says how far it got instead of
    /// "ok". A drag is the stroke of two points.
    private func stroke(_ points: [CGPoint], modifiers: Set<Modifier>) async -> ActionOutcome {
        guard let first = points.first else { return .failed("a stroke needs at least one point") }
        for p in points { await pointerGuard?(p) }
        let generation = currentGeneration()
        func alive() -> Bool { currentGeneration() == generation && !Task.isCancelled }
        let flags = KeyboardLayout.flags(modifiers)
        let back = Self.pointerNow()
        var keysDown: [Modifier] = []
        var buttonDown = false
        var at = first
        var reached = 0
        var whole = false

        var soFar = Set<Modifier>()
        for m in modifiers.sorted() {
            guard alive(), let code = KeyboardLayout.modifierKeyCodes[m] else { break }
            soFar.insert(m)
            guard post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true), flags: KeyboardLayout.flags(soFar)) else { break }
            held.insert(m)
            keysDown.append(m)
        }
        if keysDown.count == modifiers.count, alive(),
           post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: first, mouseButton: .left), flags: flags) {
            try? await Task.sleep(for: .milliseconds(20))
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: first, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: 1)
            if alive(), post(down, flags: flags) {
                mouseDown = true
                buttonDown = true
                reached = 1
                // Moves about 10 points apart, at least two a segment, paced to fit the budget.
                let segments = zip(points, points.dropFirst()).map { a, b in min(24, max(2, Int(hypot(b.x - a.x, b.y - a.y) / 10))) }
                let moves = segments.reduce(0, +)
                let pause = moves == 0 ? 0 : min(12, max(2, Self.strokeBudgetMs / Double(moves)))
                whole = true
                moving: for (i, next) in points.dropFirst().enumerated() {
                    let from = points[i]
                    for step in 1...segments[i] {
                        let t = CGFloat(step) / CGFloat(segments[i])
                        let p = CGPoint(x: from.x + (next.x - from.x) * t, y: from.y + (next.y - from.y) * t)
                        guard alive(), post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left), flags: flags) else {
                            whole = false
                            break moving
                        }
                        at = p
                        try? await Task.sleep(for: .milliseconds(Int(pause)))
                    }
                    reached += 1
                }
            }
        }
        // The releases of what this stroke pressed, where its pointer is. They go out even after
        // a trip: the check lets through the release of every press it let through.
        if buttonDown {
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: at, mouseButton: .left)
            up?.setIntegerValueField(.mouseEventClickState, value: 1)
            post(up, flags: flags)
            mouseDown = false
        }
        var remaining = Set(keysDown)
        for m in keysDown.reversed() {
            remaining.remove(m)
            if let code = KeyboardLayout.modifierKeyCodes[m] {
                post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false), flags: KeyboardLayout.flags(remaining))
            }
            held.remove(m)
        }
        guard whole else {
            return .failed(reached == 0 ? "the stroke was not begun: nothing was pressed"
                                        : "the stroke was let go after \(reached) of \(points.count) points: look, then draw it again")
        }
        await putPointerBack(back)
        return .ok(detail: "synthetic")
    }

    /// A click at each point in turn, with no look between. It stops at the first click that is
    /// held back and says how many went out.
    private func clicks(_ points: [CGPoint]) async -> ActionOutcome {
        let generation = currentGeneration()
        let back = Self.pointerNow()
        var done = 0
        for p in points {
            guard currentGeneration() == generation, !Task.isCancelled else { break }
            if let g = Self.postGuard, !g.stillIdle() { break }
            await syntheticClick(at: p, button: .left, count: 1)
            if let g = Self.postGuard, g.refused { break }
            done += 1
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard done == points.count else {
            return .failed("stopped after \(done) of \(points.count) clicks: look before clicking the rest")
        }
        await putPointerBack(back)
        return .ok(detail: "synthetic")
    }

    private func scrollToVisible(_ id: ElementID) -> ActionOutcome {
        guard let (e, _) = ax.axElement(for: id) else { return .failed("element \(id) no longer exists") }
        if AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) == .success { return .ok(detail: "ax:scrolltovisible") }
        return .unsupported("the app cannot scroll this element into view; use scroll")
    }

    // MARK: Keyboard

    func keys(_ chords: [KeyChord]) async -> ActionOutcome {
        for chord in chords {
            guard let code = KeyboardLayout.keyCode(for: chord.key) else { return .failed("unknown key \"\(chord.key)\"") }
            let flags = KeyboardLayout.flags(chord.modifiers)
            for m in chord.modifiers.sorted() {
                guard let mc = KeyboardLayout.modifierKeyCodes[m] else { continue }
                if post(CGEvent(keyboardEventSource: source, virtualKey: mc, keyDown: true), flags: flags) { held.insert(m) }
            }
            post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true), flags: flags)
            try? await Task.sleep(for: gap)
            post(CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false), flags: flags)
            var remaining = chord.modifiers
            for m in chord.modifiers.sorted().reversed() {
                guard let mc = KeyboardLayout.modifierKeyCodes[m] else { continue }
                remaining.remove(m)
                post(CGEvent(keyboardEventSource: source, virtualKey: mc, keyDown: false), flags: KeyboardLayout.flags(remaining))
                held.remove(m)
            }
            try? await Task.sleep(for: gap)
        }
        return .ok(detail: "synthetic")
    }

    /// Text entry (plan 8.2): Unicode keyboard events, newline and tab as keys; paste for long
    /// non-sensitive text.
    private func type(_ text: String, sensitive: Bool) async -> ActionOutcome {
        if IsSecureEventInputEnabled() {
            return .failed("another app has turned on secure keyboard entry, so typing is blocked; ask the user to type this")
        }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let learned = pid.flatMap { textMethod[$0] }
        let ime = KeyboardLayout.inputMethodActive()
        let multiline = text.contains("\n") || text.contains("\t")
        // Order (plan 8.2): insert through accessibility at the cursor, then Unicode key events,
        // then paste. A newline is a Return key press (it may submit), so such text is typed.
        // Into Fasty's own window (setup's practice field) keys are typed: it never asks itself
        // through accessibility.
        if pid != ProcessInfo.processInfo.processIdentifier, !multiline, learned != "unicode", learned != "paste", output.insertsThroughAccessibility, let f = focusedElement(), insertAtCursor(f, text) {
            if let pid { textMethod[pid] = "set" }
            return .ok(detail: "text:set")
        }
        if !sensitive, !text.contains("\t"), text.count > 300 || ime || learned == "paste" {
            if let pid { textMethod[pid] = "paste" }
            return await paste(text)
        }
        if let pid, learned == nil { textMethod[pid] = "unicode" }
        let generation = currentGeneration()
        var chunk: [UniChar] = []
        var typed = 0
        for ch in text {
            if currentGeneration() != generation {
                return .failed("stopped after \(typed) of \(text.count) characters because the user took over")
            }
            typed += 1
            if ch == "\n" || ch == "\r\n" {
                await postUnicode(chunk); chunk = []
                _ = await keys([KeyChord(modifiers: [], key: "return")])
            } else if ch == "\t" {
                await postUnicode(chunk); chunk = []
                _ = await keys([KeyChord(modifiers: [], key: "tab")])
            } else {
                let units = Array(String(ch).utf16)
                if chunk.count + units.count > 16 { await postUnicode(chunk); chunk = [] }
                chunk += units
            }
        }
        await postUnicode(chunk)
        return .ok(detail: "text:unicode")
    }

    /// Text-entry method that worked per process (plan 8.2: remembered per app).
    private var textMethod: [pid_t: String] = [:]

    private func focusedElement() -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Replace the selection (an empty selection is the cursor) with the text, then check the value
    /// changed. Secure fields are never touched this way.
    private func insertAtCursor(_ e: AXUIElement, _ text: String) -> Bool {
        let role = AXReader.string(AXReader.attr(e, kAXRoleAttribute)) ?? ""
        let subrole = AXReader.string(AXReader.attr(e, kAXSubroleAttribute)) ?? ""
        guard ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role), subrole != "AXSecureTextField" else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue else { return false }
        let before = AXReader.string(AXReader.attr(e, kAXValueAttribute)) ?? ""
        guard AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        let after = AXReader.string(AXReader.attr(e, kAXValueAttribute)) ?? ""
        let probe = String(text.suffix(16))
        return after != before && after.contains(probe)
    }

    private func postUnicode(_ chunk: [UniChar]) async {
        guard !chunk.isEmpty else { return }
        let d = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
        d?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
        post(d)
        let u = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        u?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
        post(u)
        try? await Task.sleep(for: gap)
    }

    private func paste(_ text: String) async -> ActionOutcome {
        let pb = NSPasteboard.general
        let saved = pb.pasteboardItems?.compactMap { item -> [NSPasteboard.PasteboardType: Data]? in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { d[t] = item.data(forType: t) }
            return d
        } ?? []
        // Only on this Mac: not handed to your other devices.
        pb.prepareForNewContents(with: .currentHostOnly)
        pb.setString(text, forType: .string)
        // Mark the content as transient and private so clipboard managers skip it.
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        _ = await keys([KeyChord(modifiers: [.command], key: "v")])
        try? await Task.sleep(for: .milliseconds(250))
        pb.clearContents()
        for entry in saved {
            let item = NSPasteboardItem()
            for (t, d) in entry { item.setData(d, forType: t) }
            pb.writeObjects([item])
        }
        return .ok(detail: "text:paste")
    }

    // MARK: Semantic

    /// Whether the element is its app's keyboard focus.
    static func hasFocus(_ e: AXUIElement) -> Bool {
        if let f = AXReader.attr(e, kAXFocusedAttribute) as? NSNumber, f.boolValue { return true }
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success else { return false }
        let app = AXUIElementCreateApplication(pid)
        guard let focused = AXReader.attr(app, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(focused, e)
    }

    private func setValue(_ id: ElementID, _ value: String) async -> ActionOutcome {
        guard let (e, owner) = ax.axElement(for: id) else { return .failed("element \(id) no longer exists") }
        let role = AXReader.string(AXReader.attr(e, kAXRoleAttribute)) ?? ""
        // These are never typed into blind: what they hold is read back (LISTS_AND_DATES_PLAN).
        if Self.listRoles.contains(role) { return await pick(value, in: e, pid: owner) }
        if ElementSummary.dateRoles.contains(role) { return await fillDate(e, role: role, value) }
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if role == "AXCheckBox" || role == "AXSwitch" || role == "AXRadioButton" {
            let want = ["1", "true", "on", "yes", "checked"].contains(value.lowercased())
            let current = (AXReader.attr(e, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
            if want != current { AXUIElementPerformAction(e, kAXPressAction as CFString) }
            return .ok(detail: "ax:press")
        }
        if role == "AXSlider", let d = Double(value) {
            if AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, d as CFNumber) == .success { return .ok(detail: "ax:set") }
        }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
        if settable.boolValue, AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, value as CFString) == .success {
            try? await Task.sleep(for: .milliseconds(15))
            let readBack = AXReader.string(AXReader.attr(e, kAXValueAttribute)) ?? ""
            if readBack == value {
                // Web pages in Chromium browsers can ignore the focus request, so a Return that
                // follows would go to another field (19 Dec: Gmail's "Ask Gmail" box instead of
                // its search). If focus did not move, click the field: its value stays.
                if !Self.hasFocus(e) {
                    let p = AXReader.frame(of: e).mid
                    if p != .zero { await syntheticClick(at: p, button: .left, count: 1) }
                    return .ok(detail: "ax:set+click-focus")
                }
                return .ok(detail: "ax:set")
            }
        }
        // Fallback: focus, select all, type (plan 8.2).
        let p = AXReader.frame(of: e).mid
        if p != .zero { await syntheticClick(at: p, button: .left, count: 1) }
        _ = await keys([KeyChord(modifiers: [.command], key: "a")])
        if value.isEmpty {
            _ = await keys([KeyChord(modifiers: [], key: "delete")])
            return .ok(detail: "text:unicode")
        }
        return await type(value, sensitive: AXReader.string(AXReader.attr(e, kAXSubroleAttribute)) == "AXSecureTextField")
    }

    private func readValue(_ id: ElementID) -> ActionOutcome {
        guard let (e, _) = ax.axElement(for: id) else { return .failed("element \(id) no longer exists") }
        if AXReader.string(AXReader.attr(e, kAXSubroleAttribute)) == "AXSecureTextField" { return .failed("password fields cannot be read") }
        if let v = AXReader.string(AXReader.attr(e, kAXValueAttribute)), !v.isEmpty { return .value(v) }
        // Containers: concatenate the text of descendants.
        var parts: [String] = []
        var stack: [(AXUIElement, Int)] = [(e, 0)]
        while let (el, d) = stack.popLast(), parts.count < 400 {
            let r = AXReader.read(el)
            if r.subrole == "AXSecureTextField" { continue }
            if let s = AXReader.string(r.value), !s.isEmpty { parts.append(s) } else if let t = r.title, !t.isEmpty { parts.append(t) }
            else if r.role == "AXStaticText", let ds = r.desc, !ds.isEmpty { parts.append(ds) }
            if d < 30 { for c in r.children.reversed() { stack.append((c, d + 1)) } }
        }
        let text = parts.joined(separator: "\n")
        return text.isEmpty ? .failed("the element has no readable text") : .value(text)
    }

    private func menu(pid: pid_t, path: [String]) -> ActionOutcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let mbRef = AXReader.attr(app, kAXMenuBarAttribute), CFGetTypeID(mbRef) == AXUIElementGetTypeID() else {
            return .unsupported("the app has no accessible menu bar")
        }
        var current = mbRef as! AXUIElement
        for (i, name) in path.enumerated() {
            var children = (AXReader.attr(current, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            // Below a menu bar item or a submenu item is an AXMenu whose children are the items.
            if children.count == 1, AXReader.string(AXReader.attr(children[0], kAXRoleAttribute)) == "AXMenu" {
                children = (AXReader.attr(children[0], kAXChildrenAttribute) as? [AXUIElement]) ?? []
            }
            let want = normalizedTitle(name)
            let match = children.first { normalizedTitle(AXReader.string(AXReader.attr($0, kAXTitleAttribute)) ?? "") == want }
                ?? children.first { normalizedTitle(AXReader.string(AXReader.attr($0, kAXTitleAttribute)) ?? "").hasPrefix(want) && !want.isEmpty }
            guard let item = match else {
                let names = children.compactMap { AXReader.string(AXReader.attr($0, kAXTitleAttribute)) }.filter { !$0.isEmpty }
                return .failed("no menu item \"\(name)\"; available: \(names.prefix(25).joined(separator: ", "))")
            }
            if i == path.count - 1 {
                if (AXReader.attr(item, kAXEnabledAttribute) as? Bool) == false { return .failed("\"\(name)\" is disabled") }
                let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
                return err == .success ? .ok(detail: "ax:menu") : .failed("the menu item did not respond (\(err.rawValue))")
            }
            current = item
        }
        return .failed("empty menu path")
    }

    /// Opens an app, a page or a file. `activate` false: it opens behind the front window, so
    /// nothing you are typing lands in it (realtime plan 4.3).
    private func open(_ kind: OpenKind, _ value: String, activate: Bool) async -> ActionOutcome {
        let ws = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        let target: URL
        switch kind {
        case .url:
            guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel", "facetime", "maps"].contains(scheme) else {
                return .failed("only web, mail and similar links can be opened")
            }
            target = url
        case .file:
            let path = (value as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return .failed("no such file: \(value)") }
            target = URL(fileURLWithPath: path)
        case .app:
            guard let url = Self.appURL(named: value) else { return .failed("no app named \"\(value)\"") }
            do {
                let app = try await ws.openApplication(at: url, configuration: config)
                return Self.opened(app, detail: activate ? "open:app" : "open:app behind")
            } catch {
                return .failed("could not open \(value): \(error.localizedDescription)")
            }
        }
        do {
            // The app the file or link went to (Preview for a PDF, Mail for mailto:, the browser
            // for a page), as the system reports it.
            let app = try await ws.open(target, configuration: config)
            return Self.opened(app, detail: "open:\(kind.rawValue)" + (activate ? "" : " behind"))
        } catch {
            return .failed(kind == .url ? "could not open the link" : "could not open the file")
        }
    }

    /// A page in a named browser; "browser" is the default one.
    private func openURL(_ value: String, in app: String, activate: Bool) async -> ActionOutcome {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            return .failed("only web links open in a browser")
        }
        guard let appURL = Self.appURL(named: app) else { return .failed("no app named \"\(app)\"") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        do {
            let app = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
            return Self.opened(app, detail: "open:url in app" + (activate ? "" : " behind"))
        } catch {
            return .failed("could not open the link in \(app)")
        }
    }

    public func installedBrowserCount() async -> Int { Self.browserCount() }

    /// Apps that open https links.
    public static func browserCount() -> Int {
        guard let probe = URL(string: "https://example.com") else { return 1 }
        return max(1, Set(NSWorkspace.shared.urlsForApplications(toOpen: probe).map(\.standardizedFileURL)).count)
    }

    /// What an open returns: the app it went to, or plain `.ok` when the system reported none.
    /// The completion handler's app is nullable though Swift imports it as non-optional: a nil
    /// one reads as pid 0, which is no app.
    static func opened(_ app: NSRunningApplication?, detail: String) -> ActionOutcome {
        guard let pid = app?.processIdentifier, pid > 0 else { return .ok(detail: detail) }
        return .opened(pid: pid, detail: detail)
    }

    public func runningPID(ofApp name: String) async -> pid_t? {
        guard let url = Self.appURL(named: name)?.standardizedFileURL else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url }?.processIdentifier
    }

    static func appURL(named name: String) -> URL? {
        let ws = NSWorkspace.shared
        if ["browser", "web browser", "default browser"].contains(name.lowercased()), let probe = URL(string: "https://example.com") {
            return ws.urlForApplication(toOpen: probe)
        }
        if name.contains("."), let u = ws.urlForApplication(withBundleIdentifier: name) { return u }
        let wanted = normalizedTitle(name).replacingOccurrences(of: ".app", with: "")
        if let running = ws.runningApplications.first(where: { normalizedTitle($0.localizedName ?? "") == wanted }), let u = running.bundleURL {
            return u
        }
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        for d in dirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
            if let hit = items.first(where: { normalizedTitle(($0 as NSString).deletingPathExtension) == wanted && $0.hasSuffix(".app") }) {
                return URL(fileURLWithPath: d).appendingPathComponent(hit)
            }
        }
        for d in dirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
            if let hit = items.first(where: { $0.hasSuffix(".app") && normalizedTitle(($0 as NSString).deletingPathExtension).hasPrefix(wanted) }) {
                return URL(fileURLWithPath: d).appendingPathComponent(hit)
            }
        }
        return nil
    }

    private func activate(_ pid: pid_t) async -> ActionOutcome {
        guard pid != ProcessInfo.processInfo.processIdentifier else { return .ok(detail: nil) }
        let app = AXUIElementCreateApplication(pid)
        var how: String
        if AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success {
            how = "ax:frontmost"
        } else if NSRunningApplication(processIdentifier: pid)?.activate() == true {
            how = "activate"
        } else {
            return .failed("could not bring the app to the front")
        }
        // Activation can switch Spaces, which animates for a few hundred ms. Wait until the app is
        // frontmost and has a window on screen, so the next observation sees it (plan 5.3).
        let deadline = MonoInstant.now.advanced(by: .milliseconds(900))
        var switched = false
        while MonoInstant.now < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, Self.hasOnScreenWindow(pid) {
                return .ok(detail: switched ? how + ", after a Space switch" : how)
            }
            switched = true
            try? await Task.sleep(for: .milliseconds(30))
        }
        how += "; the app did not come to the front within 900 ms (it may be on another Space or have no window)"
        return .ok(detail: how)
    }

    /// One window of an app, with its app: made its main window, raised over the app's others.
    private func raise(_ w: WindowInfo) async -> ActionOutcome {
        guard w.pid != ProcessInfo.processInfo.processIdentifier else { return .ok(detail: nil) }
        guard let window = Self.window(of: w.pid, like: w) else { return .failed("that window is gone") }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        let app = await activate(w.pid)
        guard app.isOK else { return app }
        // Its app coming forward may have put the window it used last on top.
        let from = MonoInstant.now
        while Self.topWindow(of: w.pid) != w.number, from.duration(to: .now) < .milliseconds(500) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            try? await Task.sleep(for: .milliseconds(30))
        }
        return Self.topWindow(of: w.pid) == w.number ? .opened(pid: w.pid, detail: "ax:raise") : .failed("the window did not come to the front")
    }

    /// The app's window at `w`'s frame, by its title where several share the frame.
    private static func window(of pid: pid_t, like w: WindowInfo) -> AXUIElement? {
        let title = w.title ?? ""
        func titled(_ e: AXUIElement) -> Bool { AXReader.string(AXReader.attr(e, kAXTitleAttribute)) == title }
        func at(_ e: AXUIElement) -> Bool {
            let f = AXReader.frame(of: e)
            return abs(f.minX - w.bounds.minX) < 2 && abs(f.minY - w.bounds.minY) < 2 && abs(f.width - w.bounds.width) < 2 && abs(f.height - w.bounds.height) < 2
        }
        return (title.isEmpty ? nil : window(of: pid, near: w.bounds) { at($0) && titled($0) }) ?? window(of: pid, near: w.bounds)
    }

    /// The number of the app's ordinary window in front of its others.
    private static func topWindow(of pid: pid_t) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowNumber as String] as? Int
    }

    /// The app's New Window command: the menu item whose key is Command-N alone, so it is found
    /// in any language.
    private func newWindow(_ pid: pid_t) -> ActionOutcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let ref = AXReader.attr(app, kAXMenuBarAttribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else {
            return .unsupported("the app has no accessible menu bar")
        }
        for menu in (AXReader.attr(ref as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            for list in (AXReader.attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                for item in (AXReader.attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                    guard AXReader.string(AXReader.attr(item, kAXMenuItemCmdCharAttribute))?.uppercased() == "N",
                          (AXReader.attr(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? 0 == 0 else { continue }
                    let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    return err == .success ? .ok(detail: "ax:new window") : .failed("the app did not make a window (\(err.rawValue))")
                }
            }
        }
        return .unsupported("the app has no New Window command")
    }

    public func opensAddresses(pid: pid_t) async -> Bool {
        guard let probe = URL(string: "https://example.com"), let own = NSRunningApplication(processIdentifier: pid)?.bundleURL?.standardizedFileURL else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).contains { $0.standardizedFileURL == own }
    }

    private static func hasOnScreenWindow(_ pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return true }
        return list.contains { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    }
}

/// Where the actuator's events go. `.system` posts them; tests record them, so the posting path
/// itself (what goes out, and what the last-moment check holds back) is tested without touching
/// the Mac.
public struct EventOutput: Sendable {
    public var post: @Sendable (CGEvent) -> Void
    public var warpPointer: @Sendable (CGPoint) -> Void
    /// Whether a physical mouse button (left or right) is down now.
    public var mouseButtonDown: @Sendable () -> Bool
    /// Text may be inserted through Accessibility at the system's focused element before key
    /// events are tried. A recorder says no, so typing goes through `post`.
    public var insertsThroughAccessibility: Bool

    public init(post: @escaping @Sendable (CGEvent) -> Void, warpPointer: @escaping @Sendable (CGPoint) -> Void,
                mouseButtonDown: @escaping @Sendable () -> Bool, insertsThroughAccessibility: Bool) {
        self.post = post
        self.warpPointer = warpPointer
        self.mouseButtonDown = mouseButtonDown
        self.insertsThroughAccessibility = insertsThroughAccessibility
    }

    public static let system = EventOutput(
        post: { e in e.post(tap: .cghidEventTap) },
        warpPointer: { p in
            CGWarpMouseCursorPosition(p)
            CGAssociateMouseAndMouseCursorPosition(1)
        },
        mouseButtonDown: {
            // Any physical button: left, right, middle and the others (side buttons, a pan).
            (0...31).contains { CGMouseButton(rawValue: $0).map { CGEventSource.buttonState(.hidSystemState, button: $0) } ?? false }
        },
        insertsThroughAccessibility: true)
}

/// The last-moment check of one action (VERIFIED_9 R2, VERIFIED_10). Your key, click, drag or
/// scroll after `since` (the moment the session last saw you idle) trips it, checked before every
/// press, pointer move, drag step and scroll the action would post to the app in front. Once
/// tripped, nothing more goes out but the releases of presses Fasty actually posted, so nothing
/// stays held and no release ever goes out for a press it didn't post. Tripping ends the action
/// (`onTrip`).
///
/// The step's grant is checked at the same moments (final plan 5.4): once the session has taken
/// it away (stop, cancel, a change that replaces the step), the guard trips the same way, so a
/// retry, a drag step or a step posted from a detached task posts nothing more.
public final class PostGuard: Sendable {
    let since: MonoInstant
    let yourLastAction: @Sendable () -> MonoInstant?
    /// When you last moved the pointer in the window Fasty works in; nil for an action that does
    /// not hold the pointer. A move after `since` trips the check like a key or a click.
    let yourLastMove: (@Sendable () -> MonoInstant?)?
    /// Whether the step still has the grant; nil: the action is not a step.
    let granted: (@Sendable () -> Bool)?
    let onTrip: @Sendable () -> Void
    static let withdrawnMessage = "withdrawn: the step was stopped or replaced before it was posted"
    /// Some of the step went out before its grant went (part of a text, a drag begun).
    static let withdrawnPartwayMessage = "stopped part-way: the step was stopped or replaced after some of it was posted"
    private struct State {
        var tripped = false
        var withdrawn = false
        var postedAPress = false
        /// Presses posted and not yet released: key codes, and mouse buttons as negative ids.
        var down: [Int: Int] = [:]
    }
    private let state = Locked(State())

    public init(since: MonoInstant, yourLastAction: @escaping @Sendable () -> MonoInstant?, yourLastMove: (@Sendable () -> MonoInstant?)? = nil,
                granted: (@Sendable () -> Bool)? = nil, onTrip: @escaping @Sendable () -> Void = {}) {
        self.since = since
        self.yourLastAction = yourLastAction
        self.yourLastMove = yourLastMove
        self.granted = granted
        self.onTrip = onTrip
    }

    /// Whether the grant was taken away (as opposed to your input holding the step back).
    public var withdrawn: Bool { state.withLock { $0.withdrawn } }

    /// Whether your input held something back.
    public var refused: Bool { state.withLock { $0.tripped } }
    /// Whether any press (a key, a button, a scroll) went out before that: a refusal then leaves
    /// the action partly done.
    public var postedAPress: Bool { state.withLock { $0.postedAPress } }

    /// The key code of a keyboard event; a mouse button as a negative id.
    public static func identity(of e: CGEvent) -> Int {
        switch e.type {
        case .keyDown, .keyUp, .flagsChanged: Int(e.getIntegerValueField(.keyboardEventKeycode))
        default: -1 - Int(e.getIntegerValueField(.mouseEventButtonNumber))
        }
    }

    static let presses: Set<CGEventType> = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    static let releases: Set<CGEventType> = [.keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp]
    /// Events that use the pointer or act without a release: checked like presses.
    static let motions: Set<CGEventType> = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]

    /// Your input since `since` has not come, and the grant is still the step's: checks both now,
    /// and trips if not.
    public func stillIdle() -> Bool {
        let tripNow = state.withLock { s -> Bool in
            if s.tripped { return false }
            if let granted, !granted() {
                s.tripped = true
                s.withdrawn = true
                return true
            }
            let acted = yourLastAction().map { $0 > since } ?? false
            let moved = yourLastMove?().map { $0 > since } ?? false
            guard acted || moved else { return false }
            s.tripped = true
            return true
        }
        if tripNow { onTrip() }
        return !refused
    }

    /// Whether this event may go out, recording what it presses or releases.
    public func allows(_ type: CGEventType, code: Int) -> Bool {
        var kind = type
        if type == .flagsChanged {
            // A modifier's own event: its press, or the release of a press posted before.
            kind = state.withLock { ($0.down[code] ?? 0) > 0 } ? .keyUp : .keyDown
        }
        if Self.releases.contains(kind) {
            return state.withLock { s in
                guard let n = s.down[code], n > 0 else { return false }
                s.down[code] = n - 1
                return true
            }
        }
        guard Self.presses.contains(kind) || Self.motions.contains(kind) else { return !refused }
        if !stillIdle() { return false }
        state.withLock { s in
            if Self.presses.contains(kind) {
                s.down[code, default: 0] += 1
                s.postedAPress = true
            } else if kind == .scrollWheel {
                s.postedAPress = true
            }
        }
        return true
    }
}
