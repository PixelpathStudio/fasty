import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import CoreGraphics
import FastyPlatform
import Foundation
import Speech

/// Permission checks and requests (plan 10.1). Fasty only ever asks macOS to show its own
/// prompts or opens the right System Settings pane; the user grants everything.
public enum Permissions {
    public static func state(_ p: PermissionKind) -> PermissionState {
        switch p {
        case .screenRecording: return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .accessibility: return AXIsProcessTrusted() ? .granted : .denied
        case .inputMonitoring: return CGPreflightListenEventAccess() ? .granted : .denied
        case .postEvents: return CGPreflightPostEventAccess() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
    }

    public static func all() -> [PermissionKind: PermissionState] {
        Dictionary(uniqueKeysWithValues: PermissionKind.allCases.map { ($0, state($0)) })
    }

    /// Ask macOS to show its prompt (only shown the first time; afterwards use `openSettings`).
    public static func request(_ p: PermissionKind) async {
        switch p {
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        case .postEvents: _ = CGRequestPostEventAccess()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in c.resume() }
            }
        }
    }

    public static func settingsURL(_ p: PermissionKind) -> URL {
        let anchor: String
        switch p {
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .accessibility, .postEvents: anchor = "Privacy_Accessibility"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        case .microphone: anchor = "Privacy_Microphone"
        case .speechRecognition: anchor = "Privacy_SpeechRecognition"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }

    @MainActor
    public static func openSettings(_ p: PermissionKind) {
        NSWorkspace.shared.open(settingsURL(p))
    }

    public static func why(_ p: PermissionKind) -> String {
        switch p {
        case .screenRecording: "See apps that have no accessibility information (canvases, games, video)."
        case .accessibility: "Read controls in apps, and press buttons and fill fields for you."
        case .inputMonitoring: "Notice when you move the mouse or type, so Fasty stops and lets you take over."
        case .postEvents: "Click and type for you."
        case .microphone: "Hear you while you hold the talk key. Speech is recognised on this Mac."
        case .speechRecognition: "Turn your voice into text on this Mac."
        }
    }
}

/// Watches permissions and the input tap and reports changes (plan 10.3).
public final class HealthMonitor: SystemHealth, @unchecked Sendable {
    private let broadcaster = Broadcaster<HealthStatus>()
    private let last = Locked<HealthStatus?>(nil)
    private let arbiter: InputArbiter?
    private let capture: ScreenCapturer?
    private var timer: Task<Void, Never>?

    public init(arbiter: InputArbiter?, capture: ScreenCapturer?) {
        self.arbiter = arbiter
        self.capture = capture
    }

    public func startPolling(every interval: Duration = .seconds(2)) {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let s = await self.status()
                let changed = self.last.withLock { prev -> Bool in
                    defer { prev = s }
                    guard let p = prev else { return true }
                    return p.permissions != s.permissions || p.listenTapHealthy != s.listenTapHealthy
                        || p.captureRunning != s.captureRunning || p.secureInputActive != s.secureInputActive
                }
                if changed { self.broadcaster.yield(s) }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() { timer?.cancel() }

    public func status() async -> HealthStatus {
        let perms = Permissions.all()
        // A tap that exists but was disabled by macOS is restarted on the next poll.
        if perms[.inputMonitoring] == .granted, let arbiter, !arbiter.listenTapHealthy { arbiter.startListening() }
        let tap = arbiter?.listenTapHealthy ?? false
        let capturing = capture?.isRunning ?? false
        let secure = IsSecureEventInputEnabled()
        var issues: [String] = []
        for p in [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording] where perms[p] != .granted {
            issues.append("\(p.displayName) is not granted")
        }
        if perms[.inputMonitoring] == .granted && !tap { issues.append("the input monitor is not running") }
        if secure { issues.append("secure keyboard entry is on in another app; Fasty cannot type") }
        return HealthStatus(permissions: perms, listenTapHealthy: tap, captureRunning: capturing, secureInputActive: secure, issues: issues)
    }

    public func changes() -> AsyncStream<HealthStatus> { broadcaster.stream() }
}

/// Facts about this Mac for the prompt prefix (plan 7.1).
public enum MachineInfo {
    public static func runningAppNames() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap(\.localizedName)
            .sorted()
    }

    public static func uiLanguage() -> String {
        Locale.preferredLanguages.first ?? Locale.current.identifier
    }

    public static func today() -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE d MMMM yyyy"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }
}
