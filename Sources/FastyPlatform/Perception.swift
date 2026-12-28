import CoreGraphics
import Foundation

/// Scroll state of a scroll area, so the model knows what it is not seeing.
public struct ScrollInfo: Sendable, Equatable {
    public var verticalPosition: Double?
    public var moreAbove: Bool
    public var moreBelow: Bool
    public init(verticalPosition: Double?, moreAbove: Bool, moreBelow: Bool) {
        self.verticalPosition = verticalPosition
        self.moreAbove = moreAbove
        self.moreBelow = moreBelow
    }
}

/// One accessibility element as the harness sees it. Frames are global Quartz points
/// (origin top-left of the main display).
public struct ElementSummary: Sendable, Equatable {
    public var id: ElementID
    /// Process that owns the element.
    public var pid: pid_t
    public var role: String
    public var subrole: String?
    public var identifier: String?
    public var label: String
    public var value: String?
    public var frame: CGRect
    public var enabled: Bool
    public var focused: Bool
    public var isDefault: Bool
    public var isSecure: Bool
    public var valueSettable: Bool
    public var depth: Int
    public var scroll: ScrollInfo?
    public var actions: [String]
    /// The form a value for this box is written in, for a box that takes only one (a date: `YYYY-MM-DD`).
    public var takes: String?
    /// A list's own word that it is open; nil where it says nothing about it.
    public var expanded: Bool?

    public init(id: ElementID, pid: pid_t = 0, role: String, subrole: String? = nil, identifier: String? = nil,
                label: String, value: String? = nil, frame: CGRect, enabled: Bool = true,
                focused: Bool = false, isDefault: Bool = false, isSecure: Bool = false,
                valueSettable: Bool = false, depth: Int = 0, scroll: ScrollInfo? = nil,
                actions: [String] = [], takes: String? = nil, expanded: Bool? = nil) {
        self.takes = takes
        self.expanded = expanded
        self.id = id
        self.pid = pid
        self.role = role
        self.subrole = subrole
        self.identifier = identifier
        self.label = label
        self.value = value
        self.frame = frame
        self.enabled = enabled
        self.focused = focused
        self.isDefault = isDefault
        self.isSecure = isSecure
        self.valueSettable = valueSettable
        self.depth = depth
        self.scroll = scroll
        self.actions = actions
    }

    /// A list one item is picked from, or a button that opens a menu: its items show only while it is open.
    public var isList: Bool { ["AXPopUpButton", "AXMenuButton"].contains(role) }
    /// A date or time box of the system's or the browser's own, not a text field for a date.
    public var isDateBox: Bool { Self.dateRoles.contains(role) }
    public static let dateRoles: Set<String> = ["AXDateField", "AXTimeField", "AXDateTimeArea"]

    /// Short role name for observations: `AXButton` → `button`.
    public var shortRole: String {
        var r = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        if r.isEmpty { r = "element" }
        return r.prefix(1).lowercased() + r.dropFirst()
    }
}

public enum AXScope: Sendable, Equatable {
    /// The focused window of an app, including attached sheets and popovers.
    case focusedWindow(pid: pid_t)
    /// A specific window, matched by bounds when the window number is not available through AX.
    case window(pid: pid_t, bounds: CGRect)
    /// Every window of an app.
    case app(pid: pid_t)
    /// The app's menu bar.
    case menuBar(pid: pid_t)

    public var pid: pid_t {
        switch self {
        case .focusedWindow(let p), .window(let p, _), .app(let p), .menuBar(let p): p
        }
    }
}

public struct AXSnapshot: Sendable, Equatable {
    public var pid: pid_t
    public var appName: String
    public var bundleID: String?
    public var windowTitle: String?
    public var windowFrame: CGRect?
    public var elements: [ElementSummary]
    /// Elements pruned by the count or depth cap.
    public var truncatedCount: Int
    public var focused: ElementID?
    /// Page URL when the snapshot came from a browser web area.
    public var url: String?
    public var capturedAt: MonoInstant
    /// False when the app timed out or returned errors part-way.
    public var complete: Bool

    public init(pid: pid_t, appName: String, bundleID: String?, windowTitle: String?, windowFrame: CGRect?,
                elements: [ElementSummary], truncatedCount: Int, focused: ElementID?, url: String?,
                capturedAt: MonoInstant, complete: Bool) {
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.elements = elements
        self.truncatedCount = truncatedCount
        self.focused = focused
        self.url = url
        self.capturedAt = capturedAt
        self.complete = complete
    }

    public static func empty(pid: pid_t, appName: String) -> AXSnapshot {
        AXSnapshot(pid: pid, appName: appName, bundleID: nil, windowTitle: nil, windowFrame: nil,
                   elements: [], truncatedCount: 0, focused: nil, url: nil, capturedAt: .now, complete: false)
    }
}

public enum AXEventKind: String, Sendable, Codable {
    case focusChanged, valueChanged, windowCreated, windowDestroyed, menuOpened, menuClosed
    case sheetShown, layoutChanged, titleChanged, appActivated
}

public struct AXEvent: Sendable, Equatable {
    public var kind: AXEventKind
    public var pid: pid_t
    public var at: MonoInstant
    public init(kind: AXEventKind, pid: pid_t, at: MonoInstant = .now) {
        self.kind = kind
        self.pid = pid
        self.at = at
    }
}

/// An on-screen window from the window server. Bounds are global Quartz points.
public struct WindowInfo: Sendable, Equatable {
    public var number: Int
    public var pid: pid_t
    public var ownerName: String
    public var bundleID: String?
    public var title: String?
    public var bounds: CGRect
    public var layer: Int
    public var alpha: Double

    public init(number: Int, pid: pid_t, ownerName: String, bundleID: String?, title: String?,
                bounds: CGRect, layer: Int, alpha: Double = 1) {
        self.number = number
        self.pid = pid
        self.ownerName = ownerName
        self.bundleID = bundleID
        self.title = title
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
    }

    /// A window one can work in. An app also draws small things at the same level (the address
    /// a browser shows for the link under the pointer, a tooltip, a bubble): they are part of
    /// what they lie on.
    public var isOrdinary: Bool { layer == 0 && Self.isWindow(bounds.size) }
    /// The window an open menu or list is drawn in: the system gives those a level of their own,
    /// in every app measured (LISTS_AND_DATES_PLAN 5, step 0).
    public var isMenu: Bool { layer == Self.menuLayer }
    /// `kCGPopUpMenuWindowLevel`.
    public static let menuLayer = 101
    /// The least size of a window one can work in.
    public static func isWindow(_ size: CGSize) -> Bool { size.width >= 100 && size.height >= 80 }
}

public struct DisplayInfo: Sendable, Equatable {
    public var id: UInt32
    /// Global Quartz points.
    public var frame: CGRect
    public var scale: CGFloat
    public var isMain: Bool
    /// The part of `frame` where windows may sit: without the menu bar and the Dock.
    public var usable: CGRect
    public init(id: UInt32, frame: CGRect, scale: CGFloat, isMain: Bool, usable: CGRect? = nil) {
        self.id = id
        self.frame = frame
        self.usable = usable ?? frame
        self.scale = scale
        self.isMain = isMain
    }
}

/// The whole desktop at one instant (plan 5.3).
public struct Scene: Sendable, Equatable {
    /// On-screen windows, front to back.
    public var windows: [WindowInfo]
    public var displays: [DisplayInfo]
    public var frontmostPID: pid_t?
    public var frontmostBundleID: String?
    public var frontmostName: String?
    /// Incremented on every display reconfiguration.
    public var displayGeneration: Int
    /// Incremented on every Space change.
    public var spaceGeneration: Int
    public var capturedAt: MonoInstant
    /// Windows per process that exist but are not on screen (minimized, hidden, or on another Space).
    public var offscreenWindowCounts: [pid_t: Int] = [:]
    public init(windows: [WindowInfo], displays: [DisplayInfo], frontmostPID: pid_t?, frontmostBundleID: String?,
                frontmostName: String?, displayGeneration: Int, spaceGeneration: Int, capturedAt: MonoInstant = .now) {
        self.windows = windows
        self.displays = displays
        self.frontmostPID = frontmostPID
        self.frontmostBundleID = frontmostBundleID
        self.frontmostName = frontmostName
        self.displayGeneration = displayGeneration
        self.spaceGeneration = spaceGeneration
        self.capturedAt = capturedAt
    }

    /// Normal app windows (layer 0) of a process, front to back.
    public func windows(of pid: pid_t) -> [WindowInfo] {
        windows.filter { $0.pid == pid && $0.isOrdinary }
    }

    /// A menu or a list of the app's is open on screen.
    public func showsMenu(of pid: pid_t) -> Bool { windows.contains { $0.pid == pid && $0.isMenu } }

    /// The window of `pid` a task reads: in front, the app's focused window (with what is open
    /// over it); beside the window in front, the one at its place on screen, whichever window
    /// has the focus. The one rule for a look, a wait for a page and a reading (VISUAL_PLAN 3.6).
    public func scope(of pid: pid_t) -> AXScope {
        guard frontmostPID != pid, let w = windows(of: pid).first else { return .focusedWindow(pid: pid) }
        return .window(pid: pid, bounds: w.bounds)
    }

    /// The app in front, as a task sees it, when the window in front is another task's window of
    /// an app they both work in: never this task's app in front, and no app of the owner's.
    public static let anotherTasksWindow: pid_t = -1

    /// The screen as one task sees it (STAGE_PLAN 8.1). `others`: the windows of other tasks in
    /// apps this task also has a window of; they are not there for it, and one of them in front
    /// is not this task's app in front. `mine`: of such an app, the task's own windows; no other
    /// window of the app is the task's.
    public func seen(without others: Set<Int>, mine: [pid_t: Set<Int>]) -> Scene {
        guard !others.isEmpty || !mine.isEmpty else { return self }
        var s = self
        if let front = frontmostPID, let own = mine[front], let top = windows(of: front).first, !own.contains(top.number) {
            s.frontmostPID = Self.anotherTasksWindow
        }
        s.windows = windows.filter { w in
            if others.contains(w.number) { return false }
            guard w.isOrdinary, let own = mine[w.pid] else { return true }
            return own.contains(w.number)
        }
        return s
    }

    /// The display a window with this frame is on: the one that shows the most of it. Nil when
    /// no display shows any of it. Never a guess: a frame on no display has no display
    /// (THIRD_RUN_PLAN F).
    public func display(showing frame: CGRect) -> DisplayInfo? {
        if frame.width <= 0 || frame.height <= 0 { return displays.first { $0.frame.contains(frame.origin) } }
        var best: (display: DisplayInfo, area: CGFloat)?
        for d in displays {
            let shown = d.frame.intersection(frame)
            guard !shown.isNull, shown.width > 0, shown.height > 0 else { continue }
            let area = shown.width * shown.height
            if best.map({ area > $0.area }) ?? true { best = (d, area) }
        }
        return best?.display
    }

    public func display(containing point: CGPoint) -> DisplayInfo? {
        displays.first { $0.frame.contains(point) } ?? displays.first { $0.isMain } ?? displays.first
    }
}

public enum SceneEventKind: String, Sendable, Codable {
    case appLaunched, appTerminated, appActivated, appHidden, spaceChanged, displaysChanged, screensSlept, screensWoke
}

public struct SceneEvent: Sendable, Equatable {
    public var kind: SceneEventKind
    public var pid: pid_t?
    public var bundleID: String?
    public var at: MonoInstant
    public init(kind: SceneEventKind, pid: pid_t? = nil, bundleID: String? = nil, at: MonoInstant = .now) {
        self.kind = kind
        self.pid = pid
        self.bundleID = bundleID
        self.at = at
    }
}

/// An encoded image ready to send to the model.
public struct EncodedImage: Sendable, Equatable {
    public var data: Data
    public var mimeType: String
    public var width: Int
    public var height: Int
    public init(data: Data, mimeType: String, width: Int, height: Int) {
        self.data = data
        self.mimeType = mimeType
        self.width = width
        self.height = height
    }
    public var dataURL: String { "data:\(mimeType);base64,\(data.base64EncodedString())" }
}

public enum ImageFormat: String, Sendable, Codable {
    case png
    case jpeg
}

/// Metadata of a captured screen frame. The pixels stay inside the screen source until encoded.
public struct FrameInfo: Sendable, Equatable {
    public var sequence: Int
    public var displayID: UInt32
    public var capturedAt: MonoInstant
    /// Display bounds in global points.
    public var displayFrame: CGRect
    public var pixelWidth: Int
    public var pixelHeight: Int
    public init(sequence: Int, displayID: UInt32, capturedAt: MonoInstant, displayFrame: CGRect,
                pixelWidth: Int, pixelHeight: Int) {
        self.sequence = sequence
        self.displayID = displayID
        self.capturedAt = capturedAt
        self.displayFrame = displayFrame
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}
