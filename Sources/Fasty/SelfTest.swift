import AppKit
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import FastyUI
import Foundation

/// Onboarding's quick test (plan 10.2). Runs only when the user starts it, and acts only on the
/// practice card in setup's own window: it ticks the box, types into the field, takes one look at
/// the screen and makes one small model call. A permission that macOS reports as on but that does
/// not work is caught here. Each line of the card is one result.
extension AppController {
    func selfTest() async {
        guard !model.selfTestRunning else { return }
        model.selfTestRunning = true
        model.selfTest = []
        model.practice = Practice()
        defer { model.selfTestRunning = false }
        model.selfTest.append(await permissionsCheck())

        let spots = model.practiceSpots
        NSApp.activate()
        spots.window?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(400))
        model.selfTest.append(await boxCheck())
        let keysBefore = arbiter.ownKeysHeard
        model.selfTest.append(await typingCheck())
        model.selfTest.append(noticeCheck(heard: arbiter.ownKeysHeard - keysBefore))
        model.selfTest.append(await screenCheck())
        model.selfTest.append(await openAICheck())
    }

    /// As macOS reports them, and whether they work: with accessibility, the Finder's menu bar
    /// can be read.
    private func permissionsCheck() async -> SelfTestResult {
        let h = await health.status()
        let off = PermissionKind.allCases.filter { p in
            // Clicking and typing come with Accessibility: one switch, one name.
            p == .accessibility ? !h.has(p) || !h.has(.postEvents) : p != .postEvents && !h.has(p)
        }
        guard off.isEmpty else {
            return SelfTestResult(.permissions, false, "Still off: \(off.map(\.displayName).joined(separator: ", ")). Go back to Permissions to switch them on.")
        }
        await verifyGrants()
        guard model.grantMismatches.isEmpty else {
            return SelfTestResult(.permissions, false, "On, but not working: \(model.grantMismatches.map(\.displayName).joined(separator: ", ")). \(AppModel.signatureMismatchHint)")
        }
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
           (try? await ax.snapshot(of: .menuBar(pid: finder), maxElements: 40))?.elements.isEmpty != false {
            return SelfTestResult(.permissions, false, "Accessibility is on, but Fasty can't read other apps. \(AppModel.signatureMismatchHint)")
        }
        return SelfTestResult(.permissions, true, "All on, and they work.")
    }

    private static let covered = "Setup was covered or not in front. Leave the mouse and keyboard alone, and test again."

    /// A real click, only while setup is in front and nothing lies over the control.
    private func click(_ spot: PracticeSpots.Spot) async -> Bool {
        let spots = model.practiceSpots
        guard NSApp.isActive, let p = spots.centre(spot), spots.isClear(p) else { return false }
        let outcome = await actuator.perform(.click(.point(p), button: .left, count: 1))
        try? await Task.sleep(for: .milliseconds(500))
        return outcome.isOK
    }

    private func boxCheck() async -> SelfTestResult {
        guard await click(.box) else { return SelfTestResult(.box, false, Self.covered) }
        return model.practice.ticked ? SelfTestResult(.box, true, "A real click, in this window.")
            : SelfTestResult(.box, false, "Fasty clicked, but the box stayed empty. Check that Accessibility is on.")
    }

    private func typingCheck() async -> SelfTestResult {
        let window = model.practiceSpots.window
        guard await click(.field), NSApp.isActive, window?.isKeyWindow == true, window?.firstResponder is NSText else {
            return SelfTestResult(.typing, false, Self.covered)
        }
        defer { window?.makeFirstResponder(nil) }
        let text = "Hello from Fasty"
        let outcome = await actuator.perform(.type(text, sensitive: false))
        try? await Task.sleep(for: .milliseconds(400))
        if case .failed(let why) = outcome { return SelfTestResult(.typing, false, why) }
        return model.practice.text == text ? SelfTestResult(.typing, true, "Real key presses, in this window.")
            : SelfTestResult(.typing, false, "Fasty typed, but other words arrived. Leave the keyboard alone, and test again.")
    }

    /// What lets Fasty stop when you take over: its monitor hears key presses. Fasty's own typing
    /// passes the same monitor, so you need not press anything.
    private func noticeCheck(heard: Int) -> SelfTestResult {
        if heard > 0 { return SelfTestResult(.notice, true, "Fasty heard its own typing, so it hears yours and stops when you take over.") }
        if !arbiter.listenTapHealthy { return SelfTestResult(.notice, false, "Input Monitoring is off or not working, so Fasty can't tell when you take over.") }
        return SelfTestResult(.notice, false, model.practice.text.isEmpty ? "Not checked, because nothing was typed."
            : "No key press reached Fasty. Switch Input Monitoring off and on for Fasty, then test again.")
    }

    private func screenCheck() async -> SelfTestResult {
        guard Permissions.state(.screenRecording) == .granted else {
            return SelfTestResult(.screen, false, "Screen Recording is off. Fasty still works in apps that describe what they show.")
        }
        if !capture.isRunning { try? await capture.start(displayID: nil) }
        guard capture.isRunning else { return SelfTestResult(.screen, false, "Screen Recording is on, but doesn't start. \(AppModel.signatureMismatchHint)") }
        do {
            let img = try await capture.encodeLatest(region: nil, fit: CGSize(width: 1440, height: 900), format: .jpeg)
            return SelfTestResult(.screen, true, "One look, \(img.width) × \(img.height). It was not kept.")
        } catch {
            return SelfTestResult(.screen, false, error.localizedDescription)
        }
    }

    private func openAICheck() async -> SelfTestResult {
        guard let link else { return SelfTestResult(.openAI, false, "There is no OpenAI key yet. Go back one step to add it.") }
        let t0 = Date()
        do {
            _ = try await link.oneShot(instructions: "Reply with the single word: ready", input: [.user("ping")], jsonSchema: nil,
                                       options: TurnOptions(reasoningEffort: "none", allowTools: false))
            return SelfTestResult(.openAI, true, String(format: "It answered in %.1f s.", Date().timeIntervalSince(t0)))
        } catch {
            return SelfTestResult(.openAI, false, error.localizedDescription)
        }
    }
}
