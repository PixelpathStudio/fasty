import AppKit
import Carbon
import CoreGraphics
import FastyPlatform
import Foundation

/// Watches the user's own input and delivers Fasty's hotkeys (plan 8.3).
///
/// - A listen-only event tap (Input Monitoring) sees physical input; events carrying Fasty's tag
///   are ignored. It cannot consume anything.
/// - Hotkeys are registered with `RegisterEventHotKey`, so the frontmost app never sees them.
/// - While a task runs, an active tap turns Escape pressed twice within a second into `.escapeTwice`.
public final class InputArbiter: UserInputMonitor, @unchecked Sendable {
    public struct HotkeySpec: Sendable, Equatable {
        public var keyCode: UInt32
        public var modifiers: UInt32
        public init(keyCode: UInt32, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }

    public static let defaultHotkeys: [Hotkey: HotkeySpec] = [
        .talkPressed: HotkeySpec(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
        .typeInput: HotkeySpec(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey)),
        .stop: HotkeySpec(keyCode: UInt32(kVK_Escape), modifiers: UInt32(controlKey | optionKey)),
        .approve: HotkeySpec(keyCode: UInt32(kVK_Return), modifiers: UInt32(controlKey | optionKey)),
        .decline: HotkeySpec(keyCode: UInt32(kVK_Delete), modifiers: UInt32(controlKey | optionKey)),
    ]

    private struct State {
        var count = 0
        /// Fasty's own key presses the tap heard.
        var ownKeys = 0
        var last: MonoInstant?
        var lastAction: MonoInstant?
        var lastMove: MonoInstant?
        var lastMouse: CGPoint?
        var lastMoveAt: MonoInstant?
        var moveAccum: Double = 0
        var lastEscape: MonoInstant?
        var listenTap: CFMachPort?
        var guardTap: CFMachPort?
        var guardSource: CFRunLoopSource?
        var hotkeyRefs: [EventHotKeyRef] = []
        var hotkeyCodes: [(UInt32, CGEventFlags)] = []
        /// Fasty's own windows in global top-left coordinates, and whether its text field has the keyboard.
        var ownRects: [CGRect] = []
        var ownTyping = false
        /// The windows Fasty's tasks are working in, while they work.
        var workAreas: [CGRect] = []
    }

    private let state = Locked(State())
    private let physical = Broadcaster<PhysicalInputEvent>()
    private let touched = Broadcaster<PhysicalInputEvent>()
    private let keys = Broadcaster<Hotkey>()
    private let thread = RunLoopThread(name: "dev.fasty.input")
    private var handlerRef: EventHandlerRef?

    public init() {}

    // MARK: UserInputMonitor

    public func physicalInput() -> AsyncStream<PhysicalInputEvent> { physical.stream() }
    public func touches() -> AsyncStream<PhysicalInputEvent> { touched.stream() }
    public func ownWindows() async -> [CGRect] { state.current.ownRects }
    public func hotkeys() -> AsyncStream<Hotkey> { keys.stream() }
    public func physicalInputCount() async -> Int { state.current.count }
    public func lastPhysicalInput() async -> MonoInstant? { state.current.last }
    /// Your last counted key, click, drag or scroll (not a pointer move: the hands lease's
    /// `isAction`), read under the lock from any thread: the actuator checks it right before it
    /// posts (VERIFIED_9 R2).
    public func lastCountedAction() -> MonoInstant? { state.withLock { $0.lastAction } }
    /// Your last counted pointer move: a real movement of yours inside the window Fasty works in.
    /// The actuator reads it while it holds the pointer for a stroke, and lets go when it changes.
    public func lastCountedMove() -> MonoInstant? { state.withLock { $0.lastMove } }

    /// Whether the listen tap exists and is enabled.
    public var listenTapHealthy: Bool {
        guard let tap = state.current.listenTap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Fasty's own key presses that came past the listen tap: they are never taken for yours, and
    /// they show that the tap hears keys at all (the quick test).
    public var ownKeysHeard: Int { state.current.ownKeys }

    // MARK: Listen tap

    /// Install the listen-only tap. Returns false without Input Monitoring.
    @discardableResult
    public func startListening() -> Bool {
        if listenTapHealthy { return true }
        let mask: CGEventMask = [CGEventType.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                 .rightMouseDragged, .scrollWheel, .keyDown, .flagsChanged]
            .reduce(0) { $0 | (1 << $1.rawValue) }
        // The tap lives as long as its run loop and may fire after the last owner lets go: it keeps
        // the arbiter alive (a freed arbiter crashed the speed test mid-run).
        let refcon = Unmanaged.passRetained(self).toOpaque()
        let tap: CFMachPort? = thread.sync {
            guard let tap = Permissions.besideNoTap({ CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                              eventsOfInterest: mask, callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<InputArbiter>.fromOpaque(refcon).takeUnretainedValue()
                me.handleListen(type: type, event: event)
                return Unmanaged.passUnretained(event)
            }, userInfo: refcon) }) else { return nil }
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            return tap
        }
        if tap == nil { Unmanaged<InputArbiter>.fromOpaque(refcon).release() }
        state.withLock { $0.listenTap = tap }
        return tap != nil
    }

    func handleListen(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = state.current.listenTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == fastyEventTag {
            if type == .keyDown { state.withLock { $0.ownKeys += 1 } }
            return
        }
        let kind: PhysicalInputKind
        switch type {
        case .mouseMoved: kind = .mouseMove
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .leftMouseDragged, .rightMouseDragged: kind = .mouseDrag
        case .scrollWheel: kind = .scroll
        case .keyDown: kind = .keyDown
        case .flagsChanged: kind = .flagsChanged
        default: return
        }
        let loc = event.location
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        hear(kind, location: loc, delta: (event.getDoubleValueField(.mouseEventDeltaX), event.getDoubleValueField(.mouseEventDeltaY)),
             keyCode: code, flags: event.flags)
    }

    /// An event the tap heard: what passes `filter` goes to the session's `physicalInput` stream.
    func hear(_ kind: PhysicalInputKind, location: CGPoint, delta: (Double, Double) = (0, 0),
              keyCode: Int = 0, flags: CGEventFlags = []) {
        // One event, one time: the session knows both streams' copies for the same.
        let at = MonoInstant.now
        if touches(kind, location: location, keyCode: keyCode, flags: flags) {
            touched.yield(PhysicalInputEvent(kind: kind, at: at, location: location, keyCode: kind == .keyDown ? keyCode : nil,
                                             command: kind == .keyDown && flags.contains(.maskCommand)))
        }
        if var e = filter(kind, location: location, delta: delta, keyCode: keyCode, flags: flags) {
            e.at = at
            physical.yield(e)
        }
    }

    /// A press, scroll or key of yours that is for the Mac and not for Fasty's own windows.
    func touches(_ kind: PhysicalInputKind, location: CGPoint, keyCode: Int, flags: CGEventFlags) -> Bool {
        let s = state.current
        switch kind {
        case .mouseDown, .scroll: return !s.ownRects.contains { $0.contains(location) }
        case .keyDown:
            let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            return !s.ownTyping && !s.hotkeyCodes.contains { Int($0.0) == keyCode && $0.1 == held }
        case .mouseMove, .mouseDrag, .flagsChanged: return false
        }
    }

    /// The one decision on every event the tap hears: the event the session sees, or nil when it
    /// isn't you acting on the Mac (a hotkey, typing in Fasty's own field, a click on its windows
    /// or outside the window it works in). Counted events update `lastPhysicalInput`.
    func filter(_ kind: PhysicalInputKind, location loc: CGPoint, delta: (Double, Double) = (0, 0),
                keyCode code: Int = 0, flags: CGEventFlags = []) -> PhysicalInputEvent? {
        let (dx, dy) = delta
        let ignore = state.withLock { s -> Bool in
            if kind == .mouseMove {
                // Count the user's own movement (the event's deltas), not the distance from the last
                // known position: after Fasty moves the pointer, that distance is large even for a
                // tiny touch of the trackpad. Small movements add up; a pause resets them.
                let now = MonoInstant.now
                if let t = s.lastMoveAt, t.duration(to: now) > .milliseconds(300) { s.moveAccum = 0 }
                s.lastMoveAt = now
                s.moveAccum += hypot(dx, dy)
                s.lastMouse = loc
                if s.moveAccum < 6 { return true }
                s.moveAccum = 0
            }
            if kind == .keyDown {
                let flags = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
                if s.hotkeyCodes.contains(where: { Int($0.0) == code && $0.1 == flags }) { return true }
            }
            if kind == .flagsChanged { return true } // Modifier presses alone are not a takeover.
            // Input aimed at Fasty's own windows (its field, an answer, a card, the menu) is not a
            // takeover, and does not make Fasty's planned commands stale (conversation plan 4.6).
            if kind == .keyDown, s.ownTyping { return true }
            if kind != .keyDown, s.ownRects.contains(where: { $0.contains(loc) }) { return true }
            // Moving the pointer toward Fasty (to click an answer, the card, or its menu) is not a
            // takeover either (situation 36).
            if kind == .mouseMove, s.ownRects.contains(where: { $0.insetBy(dx: -90, dy: -90).contains(loc) }) { return true }
            // Your mouse outside the windows Fasty works in is yours (listening plan 4B): moving,
            // clicking or scrolling there does not stop Fasty. If a click there changes which app
            // is in front, Fasty's freshness check sees that on its own.
            if kind != .keyDown, !s.workAreas.isEmpty, !s.workAreas.contains(where: { $0.insetBy(dx: -8, dy: -8).contains(loc) }) { return true }
            // A move of the pointer changes nothing on the screen: it makes no look old (SPEED_PLAN 3.7).
            if kind != .mouseMove { s.count += 1 }
            s.last = .now
            if [.keyDown, .mouseDown, .mouseDrag, .scroll].contains(kind) { s.lastAction = s.last }
            if kind == .mouseMove { s.lastMove = s.last }
            return false
        }
        if ignore { return nil }
        return PhysicalInputEvent(kind: kind, location: loc, keyCode: kind == .keyDown ? code : nil,
                                  command: kind == .keyDown && flags.contains(.maskCommand))
    }

    public func setWorkAreas(_ rects: [CGRect]) async {
        state.withLock { $0.workAreas = rects }
    }

    /// Fasty's own windows (global points, origin top-left) and whether its text field is focused.
    /// Mouse input inside them and typing into the field are not the user taking over.
    public func setOwnUI(rects: [CGRect], typing: Bool) {
        state.withLock {
            $0.ownRects = rects
            $0.ownTyping = typing
        }
    }

    // MARK: Escape guard

    /// Check and change happen together on the tap thread, which runs one block at a time, so two
    /// quick calls can neither leak a second tap nor leave one installed (review finding B5).
    public func setEscapeGuard(_ active: Bool) async {
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let state = self.state
        thread.sync {
            let current = state.withLock { ($0.guardTap, $0.guardSource) }
            if active == (current.0 != nil) { return }
            if !active {
                if let tap = current.0 { CGEvent.tapEnable(tap: tap, enable: false) }
                if let src = current.1 { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .commonModes) }
                state.withLock { $0.guardTap = nil; $0.guardSource = nil }
                return
            }
            guard let tap = Permissions.besideNoTap({ CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<InputArbiter>.fromOpaque(refcon).takeUnretainedValue()
                return me.handleGuard(type: type, event: event)
            }, userInfo: refcon) }) else { return }
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)!
            CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            state.withLock { $0.guardTap = tap; $0.guardSource = src }
        }
    }

    private func handleGuard(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = state.current.guardTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown, event.getIntegerValueField(.eventSourceUserData) != fastyEventTag,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape),
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return Unmanaged.passUnretained(event) }
        let now = MonoInstant.now
        let second = state.withLock { s -> Bool in
            if let last = s.lastEscape, last.duration(to: now) < .seconds(1) {
                s.lastEscape = nil
                return true
            }
            s.lastEscape = now
            return false
        }
        if second {
            keys.yield(.escapeTwice)
            return nil // Consume the second Escape.
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: Hotkeys

    /// Register global hotkeys. Must be called on the main thread of an app with an event loop.
    @MainActor
    public func registerHotkeys(_ specs: [Hotkey: HotkeySpec] = InputArbiter.defaultHotkeys) -> [Hotkey] {
        unregisterHotkeys()
        var specsArr = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                        EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return OSStatus(eventNotHandledErr) }
            let me = Unmanaged<InputArbiter>.fromOpaque(refcon).takeUnretainedValue()
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            me.deliver(hotkeyIndex: Int(id.id), pressed: pressed)
            return noErr
        }, 2, &specsArr, refcon, &handlerRef)

        var failed: [Hotkey] = []
        var refs: [EventHotKeyRef] = []
        var codes: [(UInt32, CGEventFlags)] = []
        for (i, hk) in Self.order.enumerated() {
            guard let s = specs[hk] else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x4653_5459), id: UInt32(i))
            let status = RegisterEventHotKey(s.keyCode, s.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                codes.append((s.keyCode, Self.cgFlags(s.modifiers)))
            } else {
                failed.append(hk)
            }
        }
        state.withLock { $0.hotkeyRefs = refs }
        knowHotkeys(codes)
        return failed
    }

    /// The hotkeys whose presses are Fasty's, not you acting on the Mac.
    func knowHotkeys(_ codes: [(UInt32, CGEventFlags)]) {
        state.withLock { $0.hotkeyCodes = codes }
    }

    static let order: [Hotkey] = [.talkPressed, .typeInput, .stop, .approve, .decline]

    static func cgFlags(_ carbon: UInt32) -> CGEventFlags {
        var f: CGEventFlags = []
        if carbon & UInt32(cmdKey) != 0 { f.insert(.maskCommand) }
        if carbon & UInt32(optionKey) != 0 { f.insert(.maskAlternate) }
        if carbon & UInt32(controlKey) != 0 { f.insert(.maskControl) }
        if carbon & UInt32(shiftKey) != 0 { f.insert(.maskShift) }
        return f
    }

    private func deliver(hotkeyIndex: Int, pressed: Bool) {
        guard Self.order.indices.contains(hotkeyIndex) else { return }
        let hk = Self.order[hotkeyIndex]
        if hk == .talkPressed {
            keys.yield(pressed ? .talkPressed : .talkReleased)
        } else if pressed {
            keys.yield(hk)
        }
    }

    @MainActor
    public func unregisterHotkeys() {
        let refs = state.withLock { s -> [EventHotKeyRef] in
            defer { s.hotkeyRefs = []; s.hotkeyCodes = [] }
            return s.hotkeyRefs
        }
        for r in refs { UnregisterEventHotKey(r) }
        if let h = handlerRef {
            RemoveEventHandler(h)
            handlerRef = nil
        }
    }

    /// Human-readable description of a hotkey, e.g. "⌥Space".
    public static func describe(_ spec: HotkeySpec) -> String {
        var s = ""
        if spec.modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if spec.modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if spec.modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if spec.modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        switch Int(spec.keyCode) {
        case kVK_Space: s += "Space"
        case kVK_Escape: s += "Esc"
        case kVK_Return: s += "Return"
        case kVK_Delete: s += "Delete"
        default: s += "key \(spec.keyCode)"
        }
        return s
    }
}
