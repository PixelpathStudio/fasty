import Carbon
import CoreGraphics
import FastyPlatform
import Foundation

/// Maps key names and characters to virtual key codes for the current keyboard layout (plan 8.2).
public enum KeyboardLayout {
    static let named: [String: CGKeyCode] = [
        "return": 36, "enter": 76, "tab": 48, "space": 49, "delete": 51, "esc": 53, "escape": 53,
        "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126, "help": 114,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113,
        "capslock": 57,
    ]

    static let modifierKeyCodes: [Modifier: CGKeyCode] = [
        .command: 55, .shift: 56, .option: 58, .control: 59, .function: 63,
    ]

    static func flags(_ m: Set<Modifier>) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }

    private static let cache = Locked<(id: String, map: [String: CGKeyCode])?>(nil)

    // MARK: Main-thread snapshot
    //
    // Text Input Sources (TIS/TSM) calls must run on the main thread: macOS traps the process
    // otherwise. The actuator types from a background actor, so everything it needs is read on
    // the main thread into a snapshot, refreshed whenever the input source changes.

    struct Snapshot: Sendable {
        var name: String
        var id: String
        var inputMethod: Bool
        var map: [String: CGKeyCode]
    }

    private static let snapshot = Locked<Snapshot?>(nil)
    nonisolated(unsafe) private static var observing = false

    private static func current() -> Snapshot {
        if let s = snapshot.current { return s }
        return onMain {
            startObserving()
            let s = readSnapshot()
            snapshot.withLock { $0 = s }
            return s
        }
    }

    /// Runs `body` on the main thread, synchronously.
    private static func onMain<T>(_ body: () -> T) -> T {
        if Thread.isMainThread { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    /// Main thread only.
    private static func startObserving() {
        guard !observing else { return }
        observing = true
        let refresh: (Notification) -> Void = { _ in
            let s = readSnapshot()
            snapshot.withLock { $0 = s }
        }
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                           object: nil, queue: .main, using: refresh)
        center.addObserver(forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                           object: nil, queue: .main, using: refresh)
    }

    /// Main thread only.
    private static func readSnapshot() -> Snapshot {
        Snapshot(name: readName(), id: readID(), inputMethod: readInputMethodActive(), map: readCharacterMap())
    }

    /// Read the keyboard state now (call on the main thread at launch so the first `type` does not wait).
    public static func prime() { _ = current() }

    /// Name of the current layout, for the prompt prefix.
    public static func currentName() -> String { current().name }

    /// An input method (Japanese, Chinese, Korean…) is the current input source (plan 8.2).
    /// Synthetic Unicode key events would go through its composition, so text is inserted
    /// through accessibility or pasted instead.
    public static func inputMethodActive() -> Bool { current().inputMethod }

    static func currentID() -> String { current().id }

    /// Character → key code for unshifted keys of the current layout.
    static func characterMap() -> [String: CGKeyCode] { current().map }

    private static func readName() -> String {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyLocalizedName) else { return "unknown" }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private static func readInputMethodActive() -> Bool {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyInputSourceType) else { return false }
        let type = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue()
        return CFEqual(type, kTISTypeKeyboardInputMode)
    }

    private static func readID() -> String {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return "unknown" }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private static func readCharacterMap() -> [String: CGKeyCode] {
        let id = readID()
        if let c = cache.current, c.id == id { return c.map }
        var map: [String: CGKeyCode] = [:]
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return fallbackANSI }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let err = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                guard err == noErr, len > 0 else { continue }
                let s = String(utf16CodeUnits: chars, count: len).lowercased()
                if !s.isEmpty, map[s] == nil, s.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    map[s] = CGKeyCode(code)
                }
            }
        }
        if map.isEmpty { map = fallbackANSI }
        cache.withLock { $0 = (id, map) }
        return map
    }

    static let fallbackANSI: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    /// Key code for a chord's key. Letters and symbols use the current layout, so `cmd+z` is the
    /// key labelled Z on this keyboard, whatever its position.
    public static func keyCode(for key: String) -> CGKeyCode? {
        let k = key.lowercased()
        if let c = named[k] { return c }
        if let c = characterMap()[k] { return c }
        if let c = fallbackANSI[k] { return c }
        return nil
    }
}
