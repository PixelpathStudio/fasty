import CoreGraphics
import Foundation

public enum PhysicalInputKind: String, Sendable, Codable {
    case mouseMove, mouseDown, mouseDrag, scroll, keyDown, flagsChanged
}

/// Input that came from the user's hardware, not from Fasty.
public struct PhysicalInputEvent: Sendable, Equatable {
    public var kind: PhysicalInputKind
    public var at: MonoInstant
    public var location: CGPoint?
    public var keyCode: Int?
    /// ⌘ was held with the key (⌘Z, ⌘W and ⌘Q end a learned shortcut's admission, realtime W5).
    public var command: Bool
    public init(kind: PhysicalInputKind, at: MonoInstant = .now, location: CGPoint? = nil, keyCode: Int? = nil, command: Bool = false) {
        self.kind = kind
        self.at = at
        self.location = location
        self.keyCode = keyCode
        self.command = command
    }
}

/// Global hotkeys (plan 8.3). Delivered through the system, never seen by the frontmost app.
public enum Hotkey: String, Sendable, Codable, CaseIterable {
    case talkPressed, talkReleased, typeInput, stop, approve, decline
    /// Escape pressed twice within one second while the escape guard is active.
    case escapeTwice
}

public enum PermissionKind: String, Sendable, Codable, CaseIterable {
    case screenRecording, accessibility, inputMonitoring, postEvents, microphone, speechRecognition

    public var displayName: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .postEvents: "Accessibility (control input)"
        case .microphone: "Microphone"
        case .speechRecognition: "Speech Recognition"
        }
    }
}

public enum PermissionState: String, Sendable, Codable {
    case granted, denied, notDetermined, unknown
}

/// What the health monitor knows about the machine right now (plan 10.3).
public struct HealthStatus: Sendable, Equatable {
    public var permissions: [PermissionKind: PermissionState]
    public var listenTapHealthy: Bool
    public var captureRunning: Bool
    public var secureInputActive: Bool
    public var issues: [String]
    public var checkedAt: MonoInstant

    public init(permissions: [PermissionKind: PermissionState], listenTapHealthy: Bool, captureRunning: Bool,
                secureInputActive: Bool, issues: [String], checkedAt: MonoInstant = .now) {
        self.permissions = permissions
        self.listenTapHealthy = listenTapHealthy
        self.captureRunning = captureRunning
        self.secureInputActive = secureInputActive
        self.issues = issues
        self.checkedAt = checkedAt
    }

    public func has(_ p: PermissionKind) -> Bool { permissions[p] == .granted }

    /// Fasty may act only when it can also detect the user taking over.
    public var canAct: Bool {
        has(.accessibility) && has(.postEvents) && has(.inputMonitoring) && listenTapHealthy
    }

    public var canSeePixels: Bool { has(.screenRecording) }
    public var canReadUI: Bool { has(.accessibility) }

    public var mode: OperatingMode {
        if canAct && canSeePixels { return .full }
        if canAct { return .accessibilityOnly }
        if canReadUI || canSeePixels { return .guideOnly }
        return .unavailable
    }
}

/// What Fasty can do given the permissions it has (plan 10.1).
public enum OperatingMode: String, Sendable, Codable {
    /// Sees pixels and accessibility, can act.
    case full
    /// No Screen Recording: accessibility only, can act, no pixel-mode apps.
    case accessibilityOnly
    /// Can see but not act: annotations and explanations only.
    case guideOnly
    /// Nothing works until permissions are granted.
    case unavailable
}

public enum ActuationSpeed: String, Sendable, Codable, CaseIterable {
    case deliberate, balanced, fast
}

public enum MouseButton: String, Sendable, Codable {
    case left, right
}

/// A command target after the core resolved it to something the platform can act on.
public enum ResolvedTarget: Sendable, Equatable {
    /// An accessibility element; `center` is its global centre for synthetic fallback.
    case element(ElementID, center: CGPoint?)
    /// A global point.
    case point(CGPoint)

    public var point: CGPoint? {
        switch self {
        case .element(_, let c): c
        case .point(let p): p
        }
    }
}

/// What the platform is asked to do. All coordinates are global Quartz points.
public enum PlatformAction: Sendable, Equatable {
    case click(ResolvedTarget, button: MouseButton, count: Int)
    case type(String, sensitive: Bool)
    case key([KeyChord])
    case scroll(at: CGPoint, direction: ScrollDirection, amount: Int)
    case scrollToVisible(ElementID)
    case drag(from: CGPoint, to: CGPoint)
    /// One press, moved through every point, one release, with `modifiers` held from before the
    /// press until after the release (SMART_DESIGN_PLAN 5.6). One point: a click with the keys
    /// held. Whatever interrupts it, the button and the keys it pressed are released.
    case stroke(points: [CGPoint], modifiers: Set<Modifier>)
    /// A click at each point in turn.
    case clicks([CGPoint])
    case setValue(ElementID, String)
    case menu(pid: pid_t, path: [String])
    /// Changes how the app's window nearest `near` (global points) is arranged, through
    /// Accessibility alone, with no pointer or keyboard. Done means the app took the request:
    /// whether the window changed is read afterwards.
    case arrange(WindowAct, pid: pid_t, near: CGRect)
    /// `activate` false: the app or page opens behind the front window (realtime plan 4.3).
    case open(OpenKind, String, activate: Bool)
    /// A web page in a named browser ("open YouTube in Chrome"; realtime W6). `app` as `open(.app, …)` names it.
    case openURL(String, app: String, activate: Bool)
    case readValue(ElementID)
    case activate(pid: pid_t)
    /// One window of an app comes to the front, with its app: the window a task works in, of an
    /// app that shows windows of several tasks (STAGE_PLAN 8.1).
    case raise(WindowInfo)
    /// The app's own New Window command, pressed in its menu with no pointer or keyboard.
    case newWindow(pid: pid_t)
}

public enum ActionOutcome: Sendable, Equatable {
    case ok(detail: String?)
    /// An `open` done: the running app it went to (an app, the app a file or link opens in, the
    /// browser a page opens in), as the system reports it. Never looked up by name afterwards.
    case opened(pid: pid_t, detail: String?)
    case value(String)
    case failed(String)
    case unsupported(String)
    /// Held back: your own key or click reached the Mac after the session last saw you idle, so
    /// the rest of the step would have landed in the middle of your typing. `partial`: some of it
    /// (a key, a click, part of a text) went out first, so what it did is unknown. The session
    /// treats it as you taking over (VERIFIED_9 R2, VERIFIED_10).
    case yourInput(partial: Bool)

    /// Done (an action), as opposed to a value read, a failure or a refusal.
    public var isOK: Bool {
        switch self {
        case .ok, .opened: true
        default: false
        }
    }

    /// The app an `open` went to. A pid of 0 or less is no app (the system reported none).
    public var openedPID: pid_t? { if case .opened(let pid, _) = self, pid > 0 { pid } else { nil } }
}
