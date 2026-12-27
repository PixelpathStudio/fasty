import FastyCore
import Combine
import Foundation
import Testing
@testable import FastyUI

// Smart listening's UI (docs/VOICE_PLAN.md §4, §6.4, §9, §10).

@MainActor
@Suite("Message queue")
struct MessageQueueTests {
    @Test("Lines queue in order instead of replacing each other")
    func ordering() {
        let m = AppModel(settings: AppSettings())
        m.showBrief("Next: add lunch with Rao")
        m.showBrief("Got it: and cc Ana")
        m.showBrief("All done")
        #expect(m.brief == "Next: add lunch with Rao")
        #expect(m.pendingBriefs.map(\.text) == ["Got it: and cc Ana", "All done"])
        m.advanceBrief()
        #expect(m.brief == "Got it: and cc Ana")
        m.advanceBrief()
        #expect(m.brief == "All done")
        m.advanceBrief()
        #expect(m.brief == nil)
    }

    @Test("The same line twice in a row shows once; the queue is bounded")
    func dedupeAndBound() {
        let m = AppModel(settings: AppSettings())
        m.showBrief("A")
        m.showBrief("A")
        m.showBrief("B")
        m.showBrief("B")
        #expect(m.pendingBriefs.map(\.text) == ["B"])
        for i in 0..<10 { m.showBrief("line \(i)") }
        #expect(m.pendingBriefs.count == AppModel.maxPendingBriefs)
        #expect(m.pendingBriefs.last?.text == "line 9")
    }

    @Test("Each line gets its reading time")
    func durations() {
        let m = AppModel(settings: AppSettings())
        m.showBrief("One")
        m.showBrief("A much longer line that takes a while to read through")
        let left = m.briefTimeLeft ?? 0
        #expect(abs(left - AppModel.readingTime("One", base: 8, max: 20)) < 0.5)
        #expect(m.pendingBriefs.first?.duration == AppModel.readingTime("A much longer line that takes a while to read through", base: 8, max: 20))
        #expect(m.briefClockRunning)
    }

    /// Waits up to 10 s of wall time for `condition` (the main actor may be busy with renders).
    func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test("When a line's time is up the next shows, then nothing")
    func timing() async throws {
        let m = AppModel(settings: AppSettings())
        m.messageTimeScale = 0.005
        // Every value the line takes is recorded, so a busy test run cannot miss a short one.
        var seen: [String?] = []
        let watch = m.$brief.sink { seen.append($0) }
        defer { watch.cancel() }
        m.showBrief("One")
        m.showBrief("Two")
        #expect(m.brief == "One")
        #expect(try await eventually { m.brief == nil && seen.contains("Two") })
        #expect(seen.compactMap { $0 } == ["One", "Two"])
    }

    @Test("Hovering holds the line; leaving gives it at least 2 s more")
    func hoverPause() async throws {
        let m = AppModel(settings: AppSettings())
        m.showBrief("Hold me")
        m.showReply("Sent.")
        m.pauseMessages()
        #expect(m.messagesPaused)
        #expect(!m.briefClockRunning && !m.replyClockRunning)
        let held = m.briefTimeLeft ?? 0
        try await Task.sleep(for: .milliseconds(100))
        #expect(m.briefTimeLeft == held)
        #expect(m.brief == "Hold me" && m.reply == "Sent.")
        // A line arriving while paused waits its turn.
        m.showBrief("Later")
        #expect(m.brief == "Hold me")
        m.resumeMessages()
        #expect(!m.messagesPaused)
        // The brief stands behind the answer, so its time begins when that is gone.
        #expect(!m.briefClockRunning && m.replyClockRunning)
        m.reply = nil
        #expect(m.briefClockRunning)
        #expect((m.briefTimeLeft ?? 0) >= 2 - 0.1)
    }

    @Test("Leaving after a long hover still runs the clocks out")
    func hoverThenExpire() async throws {
        let m = AppModel(settings: AppSettings())
        m.messageTimeScale = 0.005
        m.showBrief("Hold me")
        m.pauseMessages()
        try await Task.sleep(for: .milliseconds(150))
        #expect(m.brief == "Hold me")
        m.resumeMessages()
        #expect(try await eventually { m.brief == nil })
    }

    @Test("History keeps the last ten lines")
    func history() {
        let m = AppModel(settings: AppSettings())
        for i in 1...12 { m.remember(.notice, "line \(i)") }
        m.remember(.notice, "line 12")
        #expect(m.recentLines.map(\.text) == (3...12).map { "line \($0)" })
        m.showReply("Sent.")
        #expect(m.recentLines.last?.text == "Sent.")
        #expect(m.recentLines.last?.kind == .reply)
    }
}

@MainActor
@Suite("Listening states on the icon")
struct VoiceStateUITests {
    func model(_ f: (AppModel) -> Void) -> AppModel {
        var s = AppSettings()
        s.listeningMode = .handsFree
        let m = AppModel(settings: s)
        f(m)
        return m
    }

    @Test func labels() {
        #expect(AppModel.iconLabel(.listening) == "Fasty, listening")
        #expect(AppModel.iconLabel(.ignoring) == "Fasty, listening")
        #expect(AppModel.iconLabel(.hearingYou) == "Fasty, hearing you")
        #expect(AppModel.iconLabel(.working) == "Fasty, working")
        #expect(AppModel.iconLabel(.notListening) == "Fasty, microphone off")
        #expect(AppModel.iconLabel(.shadow) == "Fasty, learning")
    }

    @Test("Ignoring looks exactly like listening")
    func ignoringNeverFlashes() {
        let m = model { $0.voiceState = .ignoring }
        #expect(m.iconState == .listening)
        #expect(m.iconAccessibilityLabel == "Fasty, listening")
        #expect(MenuBarStatus.dot(mood: m.mood, icon: m.iconState) == nil)
    }

    @Test("The session's states come first")
    func precedence() {
        #expect(model { $0.voiceState = .hearingYou; $0.state = .acting }.iconState == .working)
        #expect(model { $0.microphoneMuted = true; $0.voiceState = .hearingYou }.iconState == .notListening)
        #expect(model { $0.systemPauseReason = "screen locked" }.iconState == .notListening)
        #expect(model { $0.listening = true }.iconState == .hearingYou)
        #expect(model { $0.voiceState = .shadow }.iconState == .shadow)
        #expect(model { $0.voiceState = .shadow }.iconAccessibilityLabel == "Fasty, learning")
        // A question says so instead.
        #expect(model { $0.pendingQuestion = PendingQuestion(text: "Which?", options: []) }.iconAccessibilityLabel == "Fasty, question")
    }

    @Test("The menu bar mirrors the icon")
    func menuBar() {
        #expect(MenuBarStatus.dot(mood: .ready, icon: .hearingYou) == .listening)
        #expect(MenuBarStatus.dot(mood: .ready, icon: .shadow) == nil)
        #expect(MenuBarStatus.dot(mood: .working, icon: .working) == .working)
        #expect(MenuBarStatus.dot(mood: .asking, icon: .listening) == .needsYou)
    }

    @Test("Launch hint: just talk, never the name")
    func launchHint() {
        #expect(IslandBubble.hint(model { _ in }).text == "Just talk · tap ⌥Space to mute")
        #expect(IslandBubble.hint(model { $0.settings.listeningMode = .holdToTalk }).text.hasPrefix("Hold ⌥Space"))
        #expect(IslandBubble.hint(model { $0.microphoneMuted = true }).text.hasPrefix("Mic off"))
    }

    @Test("Just talk without a usable voice profile asks for voice setup, and a tap opens it")
    func voiceSetupLine() {
        var opened = false
        let m = model { $0.voiceSetupNeeded = true }
        m.openEnrolment = { opened = true }
        #expect(m.islandLine == IslandLine(.voiceSetup, AppModel.voiceSetupText))
        m.openEnrolment()
        #expect(opened)
        // Not while muted, and not in hold to talk.
        #expect(model { $0.voiceSetupNeeded = true; $0.microphoneMuted = true }.islandLine?.kind != .voiceSetup)
        #expect(model { $0.voiceSetupNeeded = true; $0.settings.listeningMode = .holdToTalk }.islandLine?.kind != .voiceSetup)
        // Something running comes first.
        #expect(model { $0.voiceSetupNeeded = true; $0.state = .acting }.islandLine?.kind != .voiceSetup)
    }

    @Test("Full-screen video: a player or browser whose window covers its screen")
    func fullScreenVideo() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(IslandController.isFullScreenVideo(bundleID: "com.apple.QuickTimePlayerX", window: screen, screens: [screen]))
        #expect(IslandController.isFullScreenVideo(bundleID: "com.google.Chrome", window: screen, screens: [screen]))
        // A maximised window below the menu bar is not full screen.
        #expect(!IslandController.isFullScreenVideo(bundleID: "com.google.Chrome", window: CGRect(x: 0, y: 33, width: 1512, height: 949), screens: [screen]))
        #expect(!IslandController.isFullScreenVideo(bundleID: "com.apple.mail", window: screen, screens: [screen]))
        #expect(!IslandController.isFullScreenVideo(bundleID: nil, window: screen, screens: [screen]))
    }
}

@Suite("Listening settings")
struct ListeningSettingsTests {
    @Test("Older settings all become just talk, except hold to talk")
    func migration() throws {
        for (raw, want) in [("open", ListeningMode.handsFree), ("smart", .handsFree), ("handsFree", .handsFree), ("holdToTalk", .holdToTalk)] {
            let json = Data("{\"listeningMode\": \"\(raw)\"}".utf8)
            #expect(try JSONDecoder().decode(AppSettings.self, from: json).listeningMode == want, "\(raw)")
        }
        #expect(AppSettings().listeningMode == .handsFree)
        #expect(ListeningMode.offered == [.handsFree, .holdToTalk])
        #expect(!ListeningMode.handsFree.explanation.contains("Fasty,"))
    }

    @Test("Keeping speech in traces is a first-run choice, off; saved settings keep theirs (decision 6.10)")
    func speechInTracesChoice() throws {
        #expect(AppSettings().speechInTraces == false)
        // Saved before the choice existed: speech was kept, and stays kept.
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{\"listeningMode\": \"handsFree\"}".utf8)).speechInTraces)
        // A value someone chose is theirs.
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{\"speechInTraces\": false}".utf8)).speechInTraces == false)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{\"speechInTraces\": true}".utf8)).speechInTraces)
        // And it survives a save.
        var on = AppSettings()
        on.speechInTraces = true
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(on)).speechInTraces)
    }

    @Test("First run has a voice step after the setup, and only for just talk (X4 part 1)")
    func voiceStepInFirstRun() {
        let steps = OnboardingStep.allCases
        #expect(steps.firstIndex(of: .voice) == steps.firstIndex(of: .setup).map { $0 + 1 })
        #expect(steps.last == .done)
        #expect(OnboardingStep.voice.title == "Your voice")
        #expect(OnboardingStep.setup.moved(by: 1, justTalk: true) == .voice)
        #expect(OnboardingStep.setup.moved(by: 1, justTalk: false) == .breath)
        #expect(OnboardingStep.breath.moved(by: -1, justTalk: false) == .setup)
        #expect(OnboardingStep.done.moved(by: 1, justTalk: true) == nil)
    }
}

@Suite("Test set A")
struct TestSetATests {
    @Test("400 prompts in the plan's composition")
    func composition() {
        let a = TestPrompt.setA()
        #expect(a.count == 400)
        #expect(Set(a.map(\.id)) == Set(1...400))
        func count(_ c: String) -> Int { a.filter { $0.category == c }.count }
        #expect(count(TestPrompt.Category.toFasty) == 120)
        #expect(count(TestPrompt.Category.toPerson) == 120)
        #expect(count(TestPrompt.Category.shortCommand) == 40)
        #expect(count(TestPrompt.Category.midTask) == 60)
        #expect(count(TestPrompt.Category.hard) == 60)
        let toFasty = a.filter { $0.category == TestPrompt.Category.toFasty }
        #expect(toFasty.filter { !$0.text.contains("Fasty") }.count == 60)
        // Many lines to people use the same words as requests to Fasty.
        let requests = Set(TestPrompt.requests)
        let samewords = a.filter { p in p.category == TestPrompt.Category.toPerson && requests.contains { p.text.lowercased().contains($0.lowercased()) } }
        #expect(samewords.count >= 60)
        #expect(a.allSatisfy { !$0.text.isEmpty && !$0.instruction.isEmpty })
    }
}

@MainActor
@Suite("The one line under the icon")
struct OneLineTests {
    @Test("Your live words show; what Fasty says while you speak replaces them; your next words take the line back")
    func newestWins() {
        let m = AppModel(settings: AppSettings())
        m.listening = true
        m.transcript = "open whatsapp and"
        #expect(m.islandLine?.kind == .user)
        m.fastySaidAt = Date().addingTimeInterval(1)
        m.brief = "Next: reply to Martha"
        m.fastySaidAt = Date().addingTimeInterval(1)
        #expect(m.islandLine?.kind == .notice)
        m.userSpokeAt = Date().addingTimeInterval(2)
        #expect(m.islandLine?.kind == .user)
        // When you stop, the line goes away and Fasty's line shows.
        m.listening = false
        m.transcript = ""
        #expect(m.islandLine?.kind == .notice)
    }
}

