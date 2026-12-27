import AppKit
import FastyPlatform
@testable import FastyUI
import SwiftUI
import Testing

/// Setup's permission rows: one button that always leads somewhere.
@Suite("Setup")
@MainActor
struct SetupTests {
    @Test("A permission is asked for before its list is opened: an app that never asked is not in the list")
    func asksFirst() {
        for p in [PermissionKind.accessibility, .inputMonitoring, .screenRecording] {
            #expect(PermissionRow.next(p, state: .denied, asked: false) == .ask)
            #expect(PermissionRow.next(p, state: .denied, asked: true) == .openSettings)
        }
        for p in [PermissionKind.microphone, .speechRecognition] {
            #expect(PermissionRow.next(p, state: .notDetermined, asked: true) == .ask)
            #expect(PermissionRow.next(p, state: .denied, asked: false) == .openSettings)
        }
    }

    @Test("Accessibility is one row, and on only when Fasty can click and type as well")
    func oneAccessibilityRow() {
        #expect(!PermissionRow.kinds.contains(.postEvents) && Set(PermissionRow.kinds).count == 5)
        #expect(PermissionRow.state(of: .accessibility, in: [.accessibility: .granted, .postEvents: .denied]) == .denied)
        #expect(PermissionRow.state(of: .accessibility, in: [.accessibility: .granted, .postEvents: .granted]) == .granted)
        #expect(PermissionRow.state(of: .accessibility, in: [.accessibility: .denied, .postEvents: .granted]) == .denied)
    }

    @Test("A step that is not done can be left for later, and says so")
    func skippable() {
        let m = AppModel(settings: AppSettings())
        for s in [OnboardingStep.permissions, .key, .selfTest, .voice] { #expect(!OnboardingView(model: m, step: s).stepDone) }
        m.apiKeyDescription = "sk-…"
        #expect(OnboardingView(model: m, step: .key).stepDone)
        #expect(OnboardingView(model: m, step: .hello).stepDone)
    }

    /// Real mouse and key events, sent to the card's window only: where Fasty would click is where
    /// the controls are, and what it types lands in the field.
    @Test("The practice card takes a click on its box and typing in its field, at the points it reports")
    func practiceCard() async throws {
        let m = AppModel(settings: AppSettings())
        m.selfTestRunning = true
        let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 520, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PracticeCard(model: m).frame(width: 520, height: 320))
        w.layoutIfNeeded()
        // Clicks need a window on the screen: this one is invisible, behind everything.
        w.alphaValue = 0
        w.orderBack(nil)
        defer { w.close() }
        try await Task.sleep(for: .milliseconds(200))
        let top = try #require(NSScreen.screens.first).frame.maxY
        func click(_ spot: PracticeSpots.Spot) async throws {
            let p = try #require(m.practiceSpots.centre(spot))
            let inWindow = w.convertPoint(fromScreen: NSPoint(x: p.x, y: top - p.y))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                w.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        try await click(.box)
        #expect(m.practice.ticked)
        // Not a click: a text field waits in its own loop for the real mouse to let go.
        let p = try #require(m.practiceSpots.centre(.field))
        let content = try #require(w.contentView), frame = try #require(content.superview)
        let inFrame = frame.convert(w.convertPoint(fromScreen: NSPoint(x: p.x, y: top - p.y)), from: nil)
        // With the cursor already in the field, its editor lies over it.
        let hit = sequence(first: content.hitTest(inFrame), next: { $0?.superview }).lazy.compactMap { $0 as? NSTextField }.first
        let field = try #require(hit, "a click there reaches the field")
        #expect(w.makeFirstResponder(field))
        let editor = try #require(w.firstResponder as? NSTextView, "the cursor is in the field")
        editor.insertText("Hello from Fasty", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        #expect(m.practice.text == "Hello from Fasty")
    }

    @Test("What the quick test counts is what its card shows: a line for each, no more")
    func testCount() {
        let m = AppModel(settings: AppSettings())
        #expect(!OnboardingView(model: m, step: .selfTest).testPassed, "nothing tested is not a pass")
        m.selfTest = SelfTestStep.allCases.map { SelfTestResult($0, true, "") }
        #expect(OnboardingView(model: m, step: .selfTest).testPassed)
        m.selfTest[3].passed = false
        #expect(!OnboardingView(model: m, step: .selfTest).testPassed)
    }

    @Test("Setup says in plain words that the sound of a request goes to OpenAI")
    func soundIsSaid() {
        #expect(SettingsText.soundShort.contains("sound of a request also goes to OpenAI") && SettingsText.soundShort.contains("no sound leaves this Mac"))
    }
}
