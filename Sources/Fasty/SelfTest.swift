import AppKit
import Carbon
import Synchronization
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import FastyUI
import Foundation

/// The self-test at the end of onboarding (plan 10.2). Runs only when the user clicks
/// "Run self-test", and acts only on Fasty's own test window (FastyFixture): it reads the window,
/// presses a checkbox there semantically, types into its Name field, asks the user to press a
/// key, takes one screenshot and makes one small model call. Each check passes or fails visibly,
/// so a grant that macOS reports but that does not work is caught here.
extension AppController {
    private struct Report {
        var lines: [String] = []
        var passed = 0
        var failed = 0
        mutating func check(_ ok: Bool, _ text: String) {
            lines.append("\(ok ? "✓" : "✗") \(text)")
            if ok { passed += 1 } else { failed += 1 }
        }
        mutating func info(_ text: String) { lines.append("· \(text)") }
    }

    func selfTest() async {
        guard !model.selfTestRunning else { return }
        model.selfTestRunning = true
        model.selfTestReport = nil
        var report = Report()
        func publish() { model.selfTestReport = report.lines.joined(separator: "\n") }
        defer {
            model.selfTestRunning = false
            model.selfTestPrompt = nil
        }

        // Permissions, as macOS reports them, and whether they work.
        let h = await health.status()
        for p in PermissionKind.allCases { report.check(h.has(p), "\(p.displayName)\(h.has(p) ? "" : " is not granted")") }
        await verifyGrants()
        for p in model.grantMismatches { report.check(false, "\(p.displayName): \(AppModel.signatureMismatchHint)") }
        report.check(h.listenTapHealthy, "input monitor running")
        publish()

        // The fixture window.
        var fixture: Fixture?
        if let url = Self.findFixture() {
            do {
                fixture = try await Fixture.open(url, ax: ax)
                report.check(true, "opened Fasty's test window")
            } catch {
                report.check(false, "could not open the test window: \(error.localizedDescription)")
            }
        } else {
            report.check(false, "Fasty's test window (FastyFixture) was not found inside Fasty. Build it with scripts/build-app.sh.")
        }
        publish()

        if let fixture {
            await fixtureChecks(fixture, into: &report)
            publish()
        }

        // A physical key press, seen by the listen tap (and not mistaken for Fasty's own input).
        if arbiter.listenTapHealthy {
            let stream = arbiter.physicalInput()
            let seen = KindLog()
            model.selfTestPrompt = "Press any letter key now (within 10 seconds)…"
            NSSound.beep()
            let secureAtStart = IsSecureEventInputEnabled()
            let sawKey = await withTaskGroup(of: Bool.self) { group -> Bool in
                group.addTask {
                    for await e in stream {
                        seen.add(e.kind)
                        if e.kind == .keyDown { return true }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(10))
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }
            model.selfTestPrompt = nil
            if sawKey {
                report.check(true, "detected your key press")
            } else {
                // Say what was seen, so "no key reached Fasty" can be told apart from "no key pressed".
                var why = "no key press detected within 10 seconds"
                let other = Self.describe(kinds: seen.kinds)
                why += other.isEmpty ? "; nothing else was seen either" : "; seen instead: \(other)"
                if secureAtStart || IsSecureEventInputEnabled() {
                    why += ". Secure input is on (a password field has focus somewhere, or Terminal's Secure Keyboard Entry), and macOS hides key presses from every app while it is"
                }
                report.check(false, why)
            }
        } else {
            report.check(false, "cannot detect key presses: the input monitor is not running (Input Monitoring)")
        }
        publish()

        // One screenshot.
        if !capture.isRunning, Permissions.state(.screenRecording) == .granted {
            try? await capture.start(displayID: nil)
        }
        if capture.isRunning {
            let t0 = Date()
            do {
                let img = try await capture.encodeLatest(region: nil, fit: CGSize(width: 1440, height: 900), format: .jpeg)
                report.check(true, String(format: "screenshot %dx%d, %d KB in %.0f ms", img.width, img.height, img.data.count / 1024, Date().timeIntervalSince(t0) * 1000))
            } catch {
                report.check(false, "screenshot failed: \(error.localizedDescription)")
            }
        } else if Permissions.state(.screenRecording) == .granted {
            report.check(false, "screen capture does not start. \(AppModel.signatureMismatchHint)")
        } else {
            report.check(false, "no screenshot: Screen Recording is not granted (Fasty can still work through accessibility)")
        }
        publish()

        // One tiny model call.
        if let link {
            let t0 = Date()
            do {
                let r = try await link.oneShot(instructions: "Reply with the single word: ready", input: [.user("ping")], jsonSchema: nil,
                                               options: TurnOptions(reasoningEffort: "none", allowTools: false))
                report.check(true, String(format: "model replied \"%@\" in %.0f ms", r.text.trimmingCharacters(in: .whitespacesAndNewlines), Date().timeIntervalSince(t0) * 1000))
            } catch {
                report.check(false, "model call failed: \(error.localizedDescription)")
            }
        } else {
            report.check(false, "no API key")
        }

        fixture?.close()
        report.info("\(report.passed) passed, \(report.failed) failed")
        publish()
    }

    /// Read the fixture's window, press its checkbox semantically, and type into its Name field.
    private func fixtureChecks(_ fixture: Fixture, into report: inout Report) async {
        let pid = fixture.pid
        let t0 = Date()
        guard let snap = try? await ax.snapshot(of: .focusedWindow(pid: pid), maxElements: 400), !snap.elements.isEmpty else {
            let hint = Permissions.state(.accessibility) == .granted ? " \(AppModel.signatureMismatchHint)" : " (Accessibility is not granted)"
            report.check(false, "could not read the test window." + hint)
            return
        }
        report.check(true, String(format: "read %d controls from the test window in %.0f ms", snap.elements.count, Date().timeIntervalSince(t0) * 1000))

        // Press: the "Subscribe to newsletter" checkbox, through the actuator with no screen
        // point, so only the accessibility press can be used and nothing outside the window is touched.
        if let box = snap.elements.first(where: { $0.role == "AXCheckBox" && $0.label.localizedCaseInsensitiveContains("subscribe") }) {
            let before = box.value
            let outcome = await actuator.perform(.click(.element(box.id, center: nil), button: .left, count: 1))
            try? await Task.sleep(for: .milliseconds(250))
            let after = await ax.resolve(box.id)?.value
            let ok = Self.succeeded(outcome) && after != before
            report.check(ok, ok ? "pressed a checkbox in the test window" : "pressing a checkbox failed (\(Self.describe(outcome)))")
            if ok { _ = await actuator.perform(.click(.element(box.id, center: nil), button: .left, count: 1)) }
        } else {
            report.check(false, "the test window's checkbox was not found")
        }

        // Type into the Name field, only while the test window is frontmost and the field is
        // under its own centre point.
        guard let field = snap.elements.first(where: { $0.role == "AXTextField" && !$0.isSecure && $0.label.lowercased() == "name" })
            ?? snap.elements.first(where: { $0.role == "AXTextField" && !$0.isSecure && $0.label.localizedCaseInsensitiveContains("name") }) else {
            report.check(false, "the test window's Name field was not found")
            return
        }
        _ = await actuator.perform(.activate(pid: pid))
        try? await Task.sleep(for: .milliseconds(400))
        let centre = CGPoint(x: field.frame.midX, y: field.frame.midY)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let hit = await ax.element(at: centre), hit.pid == pid else {
            report.check(false, "skipped typing: the test window is not in front (Fasty types only into the test window)")
            return
        }
        _ = await actuator.perform(.click(.element(field.id, center: centre), button: .left, count: 1))
        try? await Task.sleep(for: .milliseconds(200))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = await ax.focusedElement(pid: pid), focused.role == "AXTextField" else {
            report.check(false, "skipped typing: could not focus the Name field")
            return
        }
        let text = "Fasty self-test"
        let countBefore = await arbiter.physicalInputCount()
        let during = KindLog()
        let watch = Task { [stream = arbiter.physicalInput()] in
            for await e in stream { during.add(e.kind) }
        }
        let outcome = await actuator.perform(.type(text, sensitive: false))
        try? await Task.sleep(for: .milliseconds(300))
        watch.cancel()
        let value = await ax.resolve(field.id)?.value ?? ""
        let typed = Self.succeeded(outcome) && value.contains(text)
        report.check(typed, typed ? "typed into the test window's Name field" : "typing failed (\(Self.describe(outcome)); field shows \"\(value)\")")
        if typed, arbiter.listenTapHealthy {
            let extra = await arbiter.physicalInputCount() - countBefore
            let how = Self.describeOutcome(outcome)
            let kinds = Self.describe(kinds: during.kinds)
            report.check(extra == 0, extra == 0 ? "Fasty's own keystrokes were not mistaken for yours (\(how))"
                                                : "the input monitor counted \(extra) events while Fasty typed (\(how)): \(kinds.isEmpty ? "unknown" : kinds). Mouse moves mean the pointer moved; key presses would mean Fasty's own typing was mistaken for yours")
        }
    }

    /// "mouse move ×3, key press ×1"
    private static func describe(kinds: [PhysicalInputKind]) -> String {
        var counts: [(String, Int)] = []
        for k in kinds {
            let name: String
            switch k {
            case .mouseMove: name = "mouse move"
            case .mouseDown: name = "click"
            case .mouseDrag: name = "drag"
            case .scroll: name = "scroll"
            case .keyDown: name = "key press"
            case .flagsChanged: name = "modifier key"
            @unknown default: name = "other"
            }
            if let i = counts.firstIndex(where: { $0.0 == name }) { counts[i].1 += 1 } else { counts.append((name, 1)) }
        }
        return counts.map { "\($0.0) ×\($0.1)" }.joined(separator: ", ")
    }

    /// How the text went in (the actuator reports its method in the outcome's detail).
    private static func describeOutcome(_ o: ActionOutcome) -> String {
        if case .ok(let d) = o, let d, !d.isEmpty { return "method: \(d)" }
        if case .opened(_, let d) = o, let d, !d.isEmpty { return "method: \(d)" }
        return "method not reported"
    }

    private static func succeeded(_ o: ActionOutcome) -> Bool {
        if o.isOK { return true }
        if case .value = o { return true }
        return false
    }

    private static func describe(_ o: ActionOutcome) -> String {
        switch o {
        case .ok(let d), .opened(_, let d): d ?? "ok"
        case .value(let v): v
        case .failed(let m), .unsupported(let m): m
        case .yourInput: "not posted: your input"
        }
    }

    /// `FastyFixture.app` inside `Fasty.app` (scripts/build-app.sh), or the `FastyFixture`
    /// binary next to Fasty's executable (`swift build`).
    static func findFixture() -> URL? {
        var candidates = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/FastyFixture.app")]
        if let exe = Bundle.main.executableURL {
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("FastyFixture"))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// A running FastyFixture that the self-test opened.
@MainActor
struct Fixture {
    let pid: pid_t
    /// Quit at the end only if the self-test started it.
    let launchedByUs: Bool
    private let app: NSRunningApplication?

    struct OpenError: LocalizedError {
        let errorDescription: String?
    }

    static func open(_ url: URL, ax: AXReader) async throws -> Fixture {
        let bundleID = "dev.fasty.Fixture"
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate()
            return Fixture(pid: running.processIdentifier, launchedByUs: false, app: running)
        }
        let fixture: Fixture
        if url.pathExtension == "app" {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            fixture = Fixture(pid: app.processIdentifier, launchedByUs: true, app: app)
        } else {
            let p = Process()
            p.executableURL = url
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            fixture = Fixture(pid: p.processIdentifier, launchedByUs: true, app: nil)
        }
        // Wait for its window to be readable.
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if let snap = try? await ax.snapshot(of: .focusedWindow(pid: fixture.pid), maxElements: 40), !snap.elements.isEmpty {
                return fixture
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        fixture.close()
        throw OpenError(errorDescription: "its window did not appear within 8 seconds")
    }

    func close() {
        guard launchedByUs else { return }
        if let app { app.terminate() } else { kill(pid, SIGTERM) }
    }
}

/// Input events seen during a self-test check, shared with the task that collects them.
private final class KindLog: Sendable {
    private let store = Mutex<[PhysicalInputKind]>([])
    func add(_ k: PhysicalInputKind) { store.withLock { $0.append(k) } }
    var kinds: [PhysicalInputKind] { store.withLock { $0 } }
}
