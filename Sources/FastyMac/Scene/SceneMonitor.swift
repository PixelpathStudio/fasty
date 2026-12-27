import AppKit
import CoreGraphics
import FastyPlatform
import Foundation

/// The whole desktop: windows of every app, displays, Spaces, app lifecycle (plan 5.3).
public final class SceneMonitor: SceneSource, @unchecked Sendable {
    private let broadcaster = Broadcaster<SceneEvent>()
    private let generations = Locked((display: 0, space: 0))
    private var observers: [NSObjectProtocol] = []
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init() {
        let ws = NSWorkspace.shared.notificationCenter
        let map: [(NSNotification.Name, SceneEventKind)] = [
            (NSWorkspace.didLaunchApplicationNotification, .appLaunched),
            (NSWorkspace.didTerminateApplicationNotification, .appTerminated),
            (NSWorkspace.didActivateApplicationNotification, .appActivated),
            (NSWorkspace.didHideApplicationNotification, .appHidden),
            (NSWorkspace.activeSpaceDidChangeNotification, .spaceChanged),
            (NSWorkspace.screensDidSleepNotification, .screensSlept),
            (NSWorkspace.screensDidWakeNotification, .screensWoke),
        ]
        for (name, kind) in map {
            observers.append(ws.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard let self else { return }
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if kind == .spaceChanged { self.generations.withLock { $0.space += 1 } }
                self.broadcaster.yield(SceneEvent(kind: kind, pid: app?.processIdentifier, bundleID: app?.bundleIdentifier))
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.generations.withLock { $0.display += 1 }
            self.broadcaster.yield(SceneEvent(kind: .displaysChanged))
        })
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, ctx in
            guard let ctx, !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<SceneMonitor>.fromOpaque(ctx).takeUnretainedValue()
            me.generations.withLock { $0.display += 1 }
            me.broadcaster.yield(SceneEvent(kind: .displaysChanged))
        }, ctx)
    }

    deinit {
        for o in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(o)
            NotificationCenter.default.removeObserver(o)
        }
    }

    public func events() -> AsyncStream<SceneEvent> { broadcaster.stream() }

    public static func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let main = CGMainDisplayID()
        let usable = usableAreas()
        return ids.map { id in
            let mode = CGDisplayCopyDisplayMode(id)
            let scale = mode.map { $0.width > 0 ? CGFloat($0.pixelWidth) / CGFloat($0.width) : 1 } ?? 1
            return DisplayInfo(id: id, frame: CGDisplayBounds(id), scale: scale, isMain: id == main, usable: usable[id])
        }
    }

    /// Where windows may sit on each display, in global Quartz points: AppKit's visible frame,
    /// without the menu bar and the Dock, turned from its bottom-left origin.
    static func usableAreas() -> [CGDirectDisplayID: CGRect] {
        let screens = NSScreen.screens
        // AppKit measures up from the bottom of the first screen, the one with the origin.
        guard let top = screens.first?.frame.maxY else { return [:] }
        var out: [CGDirectDisplayID: CGRect] = [:]
        for s in screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let v = s.visibleFrame
            guard v.width > 0, v.height > 0 else { continue }
            out[id.uint32Value] = CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height)
        }
        return out
    }

    /// Normal (layer 0) windows per process that are not on screen: minimized, hidden or on
    /// another Space (plan 5.3). The model cannot read them until they are brought forward.
    static func offscreenWindowCounts(onScreen: Set<Int>) -> [pid_t: Int] {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var counts: [pid_t: Int] = [:]
        for w in raw {
            guard let number = w[kCGWindowNumber as String] as? Int, !onScreen.contains(number),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], WindowInfo.isWindow(CGSize(width: b["Width"] ?? 0, height: b["Height"] ?? 0)),
                  (w[kCGWindowName as String] as? String).map({ !$0.isEmpty }) ?? false
            else { continue }
            counts[pid, default: 0] += 1
        }
        return counts
    }

    public static func windowList() -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var bundleCache: [pid_t: String?] = [:]
        return raw.compactMap { w in
            guard let number = w[kCGWindowNumber as String] as? Int,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { return nil }
            let alpha = w[kCGWindowAlpha as String] as? Double ?? 1
            let bundle: String?
            if let cached = bundleCache[pid] { bundle = cached } else {
                bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                bundleCache[pid] = bundle
            }
            return WindowInfo(number: number, pid: pid, ownerName: w[kCGWindowOwnerName as String] as? String ?? "",
                              bundleID: bundle, title: w[kCGWindowName as String] as? String, bounds: bounds,
                              layer: w[kCGWindowLayer as String] as? Int ?? 0, alpha: alpha)
        }
    }

    public func scene() async -> Scene {
        let front = NSWorkspace.shared.frontmostApplication
        let g = generations.current
        var s = Scene(windows: Self.windowList(), displays: Self.displays(), frontmostPID: front?.processIdentifier,
                      frontmostBundleID: front?.bundleIdentifier, frontmostName: front?.localizedName,
                      displayGeneration: g.display, spaceGeneration: g.space)
        s.offscreenWindowCounts = Self.offscreenWindowCounts(onScreen: Set(s.windows.map(\.number)))
        return s
    }

    public func frontWindowIsFullScreen() async -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return Self.focusedWindowIsFullScreen(pid: pid)
    }

    /// `AXFullScreen` of the app's focused window: macOS full screen, read from the window
    /// itself rather than guessed from its size. False when it can't be read.
    static func focusedWindowIsFullScreen(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        // An app that doesn't answer must not hold the hands decision: 100 ms for each read.
        AXUIElementSetMessagingTimeout(app, 0.1)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let w = window, CFGetTypeID(w) == AXUIElementGetTypeID() else { return false }
        let element = w as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value) == .success else { return false }
        return (value as? Bool) ?? false
    }

    public func windowFlags(pid: pid_t, frame: CGRect?) async -> WindowFlags? {
        Self.windowFlags(pid: pid, frame: frame)
    }

    /// `AXFullScreen` of the app's window at `frame` (the target window; the main, else the
    /// focused window when none sits there) and `AXMinimized` of each of its windows, read
    /// from the windows themselves. Nil when the app does not answer.
    static func windowFlags(pid: pid_t, frame: CGRect?) -> WindowFlags? {
        let app = AXUIElementCreateApplication(pid)
        // Read around every step: an app that doesn't answer costs 100 ms a read, no more.
        AXUIElementSetMessagingTimeout(app, 0.1)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = list as? [AXUIElement] else { return nil }
        func flag(_ w: AXUIElement, _ name: String) -> Bool {
            AXUIElementSetMessagingTimeout(w, 0.1)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, name as CFString, &value) == .success else { return false }
            return (value as? Bool) ?? false
        }
        func window(_ name: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success,
                  let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return (v as! AXUIElement)
        }
        /// The window whose frame is `frame`, within a few points: the target window itself.
        func at(_ frame: CGRect) -> AXUIElement? {
            func rect(_ w: AXUIElement) -> CGRect? {
                var p: CFTypeRef?, s: CFTypeRef?
                guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
                      AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success,
                      let pv = p, let sv = s, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
                var origin = CGPoint.zero, size = CGSize.zero
                guard AXValueGetValue(pv as! AXValue, .cgPoint, &origin), AXValueGetValue(sv as! AXValue, .cgSize, &size) else { return nil }
                return CGRect(origin: origin, size: size)
            }
            return windows.prefix(16).first { w in
                guard let r = rect(w) else { return false }
                return abs(r.minX - frame.minX) + abs(r.minY - frame.minY) + abs(r.width - frame.width) + abs(r.height - frame.height) <= 8
            }
        }
        let main = frame.flatMap(at) ?? window(kAXMainWindowAttribute as String) ?? window(kAXFocusedWindowAttribute as String) ?? windows.first
        return WindowFlags(fullScreen: main.map { flag($0, "AXFullScreen") } ?? false,
                           minimised: windows.prefix(16).filter { flag($0, kAXMinimizedAttribute as String) }.count)
    }

    public func topmostWindow(at point: CGPoint) async -> WindowInfo? {
        Self.windowList().first { w in
            w.pid != ownPID && w.alpha > 0.01 && w.ownerName != "Window Server" && w.bounds.contains(point)
        }
    }
}
