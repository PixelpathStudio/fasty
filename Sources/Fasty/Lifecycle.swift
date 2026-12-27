import AppKit
import FastyMac
import Foundation

/// Fasty's files in Application Support.
enum AppPaths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Fasty", isDirectory: true)
    }
    static var traces: URL { support.appendingPathComponent("Traces", isDirectory: true) }
    /// Written at a normal quit and removed at launch; missing at launch means the last run ended abnormally.
    static var cleanQuitMarker: URL { support.appendingPathComponent("clean-quit") }
    /// Summary of the last task, kept so it can be shown after a crash (plan 11).
    static var lastTask: URL { support.appendingPathComponent("last-task.txt") }
    /// The task list, kept 24 h so unfinished tasks can be offered after a crash (conversation plan 4.5).
    static var taskList: URL { support.appendingPathComponent("tasks.json") }
    /// Facts you told Fasty and routines that worked, encrypted with a key in the Keychain.
    static var memory: URL { support.appendingPathComponent("memory.sealed") }
}

/// What the previous run left behind (plan 11: "On relaunch, offer the last task's summary;
/// never resume acting automatically").
enum LastRun {
    /// Call once at launch. Returns the previous task's summary when the previous run did not
    /// quit cleanly, and arms the marker for this run.
    static func begin() -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        let hadMarker = fm.fileExists(atPath: AppPaths.cleanQuitMarker.path)
        try? fm.removeItem(at: AppPaths.cleanQuitMarker)
        // No marker and no summary: first launch, or a crash before any task. Nothing to show.
        guard !hadMarker, let text = try? String(contentsOf: AppPaths.lastTask, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func markCleanQuit() {
        FileManager.default.createFile(atPath: AppPaths.cleanQuitMarker.path, contents: Data())
    }

    static var quitCleanly: Bool { FileManager.default.fileExists(atPath: AppPaths.cleanQuitMarker.path) }

    static func saveSummary(_ summary: String) {
        try? FileManager.default.createDirectory(at: AppPaths.support, withIntermediateDirectories: true)
        try? summary.write(to: AppPaths.lastTask, atomically: true, encoding: .utf8)
    }
}

/// Crash safety (plan 8.3): a second copy of the executable waits for Fasty to exit and then
/// releases every modifier key and mouse button, so a crash mid-action never leaves ⌘ or the
/// mouse button held down.
enum Watchdog {
    static let flag = "--watchdog"

    /// Called first thing in main.swift. Runs the watchdog and never returns if the process was
    /// started with `--watchdog <pid>`; otherwise returns immediately.
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count, let parent = pid_t(args[i + 1]) else { return }
        run(parent: parent)
    }

    private static func run(parent: pid_t) -> Never {
        // Ctrl-C in a terminal reaches the whole process group; the watchdog must outlive Fasty.
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        source.setEventHandler { finish() }
        source.resume()
        // The parent may have died before the source was armed.
        if kill(parent, 0) != 0, errno == ESRCH { finish() }
        dispatchMain()
    }

    private static func finish() -> Never {
        // A normal quit already released everything; skip it so a key the user is holding
        // (⌘ of ⌘Q) is not reported as released.
        if !LastRun.quitCleanly { Actuator.releaseEverythingNow() }
        exit(0)
    }

    /// Start the watchdog for this process. Returns nil when the executable cannot be found.
    @discardableResult
    static func spawn() -> Process? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let p = Process()
        p.executableURL = exe
        p.arguments = [flag, String(ProcessInfo.processInfo.processIdentifier)]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            return p
        } catch {
            return nil
        }
    }
}

/// Plan 10.6: permission grants break when the app runs from a translocated or quarantined
/// location. Fasty asks the user to move it; it never moves itself.
enum LaunchLocation {
    static func needsMove(bundlePath: String = Bundle.main.bundlePath) -> Bool {
        guard bundlePath.hasSuffix(".app") else { return false } // `swift run` builds are not bundles
        if bundlePath.contains("/AppTranslocation/") { return true }
        let quarantined = getxattr(bundlePath, "com.apple.quarantine", nil, 0, 0, 0) >= 0
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inApplications = bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/")
        return quarantined && !inApplications
    }

    /// Shows the alert if needed. Returns false if the user chose to quit.
    @MainActor
    static func checkAndWarn() -> Bool {
        guard needsMove() else { return true }
        let translocated = Bundle.main.bundlePath.contains("/AppTranslocation/")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move Fasty to your Applications folder"
        alert.informativeText = (translocated
            ? "macOS is running Fasty from a temporary, read-only copy because it was opened straight from a download. "
            : "Fasty is running from \(Bundle.main.bundleURL.deletingLastPathComponent().path), not from Applications. ")
            + "Permissions such as Accessibility and Screen Recording may not stick here. Quit Fasty, drag Fasty.app into the Applications folder, and open it from there."
        alert.addButton(withTitle: "Quit and Open Applications")
        alert.addButton(withTitle: "Continue Anyway")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
            if !translocated { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
            return false
        }
        return true
    }
}

/// Plan 10.4: lock screen, fast user switching, display sleep and system sleep. Reports the
/// current reason Fasty must not act, or nil when the user is back.
@MainActor
final class SystemEventsObserver {
    private enum Reason: Int, CaseIterable {
        case locked, switchedOut, displaysAsleep, sleeping
        var text: String {
            switch self {
            case .locked: "the screen is locked"
            case .switchedOut: "another user is using this Mac"
            case .displaysAsleep: "the displays are asleep"
            case .sleeping: "the Mac is going to sleep"
            }
        }
    }

    private var active: Set<Reason> = []
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    var onChange: (String?) -> Void = { _ in }

    var currentReason: String? { Reason.allCases.first { active.contains($0) }?.text }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.sessionDidResignActiveNotification) { $0.insert(.switchedOut) }
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { $0.remove(.switchedOut) }
        observe(ws, NSWorkspace.screensDidSleepNotification) { $0.insert(.displaysAsleep) }
        observe(ws, NSWorkspace.screensDidWakeNotification) { $0.remove(.displaysAsleep) }
        observe(ws, NSWorkspace.willSleepNotification) { $0.insert(.sleeping) }
        observe(ws, NSWorkspace.didWakeNotification) { $0.remove(.sleeping) }
        let dist = DistributedNotificationCenter.default()
        observe(dist, Notification.Name("com.apple.screenIsLocked")) { $0.insert(.locked) }
        observe(dist, Notification.Name("com.apple.screenIsUnlocked")) { $0.remove(.locked) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ change: @escaping @MainActor (inout Set<Reason>) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let before = self.currentReason
                change(&self.active)
                if self.currentReason != before { self.onChange(self.currentReason) }
            }
        }
        tokens.append((center, token))
    }
}

/// A flag set from another task, read on the main thread while it waits with a deadline.
final class DoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func set() { lock.withLock { done = true } }
    var isSet: Bool { lock.withLock { done } }
}
