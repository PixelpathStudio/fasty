import AppKit
import FastyCore
import FastyPlatform
import Foundation
import SwiftUI
import Testing
@testable import FastyUI

/// Counts pixels that are not transparent, and how many are dark, in PNG data.
private func inspect(_ data: Data) -> (opaque: Int, dark: Int, width: Int) {
    guard let rep = NSBitmapImageRep(data: data) else { return (0, 0, 0) }
    var opaque = 0, dark = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            opaque += 1
            let rgb = c.usingColorSpace(.sRGB) ?? c
            if rgb.brightnessComponent < 0.3 { dark += 1 }
        }
    }
    return (opaque, dark, rep.pixelsWide)
}

@MainActor
@Suite("Fasty character")
struct CharacterTests {
    @Test("Every mood draws at every size, in light and dark", arguments: FastyMood.allCases)
    func moodDraws(_ mood: FastyMood) throws {
        for size in [96.0, 28.0, 16.0] {
            let light = try FastyGallery.png(CharacterView(mood: mood, size: size), dark: false, scale: 2)
            let dark = try FastyGallery.png(CharacterView(mood: mood, size: size), dark: true, scale: 2)
            let l = inspect(light), d = inspect(dark)
            #expect(l.width == Int(size * 2))
            #expect(l.opaque > Int(size * size * 0.02), "\(mood) at \(size) light is empty")
            #expect(d.opaque > Int(size * size * 0.02), "\(mood) at \(size) dark is empty")
            // Black Fasty on light grounds, white Fasty on dark ones.
            #expect(l.dark > d.dark, "\(mood) at \(size): the dark version should be the bright one")
        }
    }

    @Test("Moods differ from each other")
    func moodsDiffer() throws {
        let images = try FastyMood.allCases.map { try FastyGallery.png(CharacterView(mood: $0, size: 96), dark: false, scale: 1) }
        #expect(Set(images).count == FastyMood.allCases.count)
    }

    @Test("Speaking sparks and the echo add to the drawing")
    func sparksDraw() throws {
        let calm = inspect(try FastyGallery.png(CharacterView(size: 96, echo: true), dark: false, scale: 2)).opaque
        let speaking = inspect(try FastyGallery.png(CharacterView(size: 96, echo: true, sparks: [1, 1, 1, 1]), dark: false, scale: 2)).opaque
        let plain = inspect(try FastyGallery.png(CharacterView(size: 96), dark: false, scale: 2)).opaque
        #expect(calm > plain)
        #expect(speaking > calm)
    }

    @Test("Menu bar icon: template when calm, coloured dot otherwise")
    func menuBarIcon() {
        #expect(MenuBarIcon.image(dot: nil, micOff: false).isTemplate)
        #expect(MenuBarIcon.image(dot: nil, micOff: true).isTemplate)
        #expect(!MenuBarIcon.image(dot: .listening, micOff: false).isTemplate)
        #expect(MenuBarStatus.dot(for: .listening) == .listening)
        #expect(MenuBarStatus.dot(for: .working) == .working)
        #expect(MenuBarStatus.dot(for: .asking) == .needsYou)
        #expect(MenuBarStatus.dot(for: .ready) == nil)
    }
}

@MainActor
@Suite("Mood and labels from the session state")
struct MoodTests {
    func model(_ f: (AppModel) -> Void = { _ in }) -> AppModel {
        let m = AppModel(settings: AppSettings())
        for p in [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording] { m.permissions[p] = .granted }
        f(m)
        return m
    }

    @Test func states() {
        let cases: [(SessionState, FastyMood, String)] = [
            (.idle, .ready, "Ready"), (.listening, .listening, "Listening"), (.planning, .thinking, "Thinking"),
            (.acting, .working, "Working"), (.settling, .working, "Working"), (.watching, .waiting, "Waiting"),
            (.confirming, .asking, "Needs your OK"), (.paused, .driving, "You're driving"), (.degraded, .attention, "Needs attention"),
        ]
        for (state, mood, label) in cases {
            let m = model { $0.state = state }
            #expect(m.mood == mood, "\(state)")
            #expect(m.moodLabel == label, "\(state)")
        }
    }

    @Test func moments() {
        #expect(model { $0.pendingQuestion = PendingQuestion(text: "Which?", options: []) }.mood == .asking)
        #expect(model { $0.justFinished = true }.mood == .done)
        #expect(model { $0.settings.listeningMode = .handsFree; $0.microphoneMuted = true }.mood == .sleeping)
        #expect(model { $0.settings.listeningMode = .holdToTalk; $0.microphoneMuted = true }.mood == .ready)
        #expect(model { $0.permissions[.screenRecording] = .denied }.mood == .attention)
        #expect(model { $0.lastError = "x" }.moodLabel == "Problem")
        #expect(model { $0.systemPauseReason = "the screen is locked" }.moodLabel == "Paused")
    }

    @Test func progress() {
        let m = model {
            $0.state = .acting
            $0.steps = 3
            $0.elapsedSeconds = 72
            $0.progressReportedAt = Date(timeIntervalSince1970: 1000)
        }
        #expect(m.progressText(now: Date(timeIntervalSince1970: 1005)) == "Step 3 · 1:17")
        #expect(model { $0.state = .idle; $0.steps = 3 }.progressText() == nil)
    }
}

@MainActor
@Suite("Island")
struct IslandTests {
    @Test("Settings saved before the island setting existed keep their values")
    func olderSettings() throws {
        let old = #"{"speed":"fast","speakReplies":true,"listeningMode":"handsFree"}"#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(s.islandPlacement == .automatic)
        #expect(s.speakReplies)
        #expect(s.listeningMode == .handsFree)
        var t = s
        t.islandPlacement = .dragged
        let back = try JSONDecoder().decode(AppSettings.self, from: try JSONEncoder().encode(t))
        #expect(back.islandPlacement == .dragged)
    }

    @Test("Six snap spots")
    func spots() {
        let vf = CGRect(x: 0, y: 0, width: 1500, height: 900)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 10, y: 890), in: vf) == 0)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 750, y: 800), in: vf) == 1)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 1490, y: 600), in: vf) == 2)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 10, y: 10), in: vf) == 3)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 760, y: 100), in: vf) == 4)
        #expect(IslandController.nearestSpot(to: NSPoint(x: 1400, y: 300), in: vf) == 5)
        let size = CGSize(width: 240, height: 40)
        for spot in 0..<6 {
            let o = IslandController.origin(spot: spot, size: size, in: vf, margin: 12)
            let r = CGRect(origin: o, size: size)
            // Only the transparent room for shadows may tuck under the menu bar.
            #expect(vf.contains(r.insetBy(dx: islandShadowRoom, dy: islandShadowRoom)), "spot \(spot) leaves the screen")
            #expect(IslandController.nearestSpot(to: NSPoint(x: r.midX, y: r.midY), in: vf) == spot)
        }
    }

    @Test("Every island state renders, in light and dark", arguments: IslandSample.allCases)
    func states(_ s: IslandSample) throws {
        for dark in [false, true] {
            let info = inspect(try FastyGallery.png(IslandSample.view(s), dark: dark, scale: 1))
            #expect(info.opaque > 500)
            // Small: never wider than the bubble's limit plus the shadow room, except the card.
            if s != .confirming { #expect(info.width <= Int(IslandBubble.maxWidth + 2 * islandShadowRoom) + 1, "\(s) is too wide") }
        }
    }

    @Test("Nothing to say: no bubble, so the island leaves the screen")
    func idleHides() {
        let m = AppModel(settings: AppSettings())
        for p in [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording] { m.permissions[p] = .granted }
        #expect(m.islandLine == nil)
        m.state = .acting
        #expect(m.islandLine?.kind == .thought)
        m.state = .idle
        #expect(m.islandLine == nil)
    }

    @Test("The old notch setting reads as top centre")
    func oldNotchSetting() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"islandPlacement":"notch"}"#.utf8))
        #expect(s.islandPlacement == .automatic)
        #expect(!IslandPlacement.choices.contains(.notch))
    }
}

@MainActor
@Suite("The island's one line")
struct IslandLineTests {
    func model(_ f: (AppModel) -> Void = { _ in }) -> AppModel {
        let m = AppModel(settings: AppSettings())
        for p in [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording] { m.permissions[p] = .granted }
        f(m)
        return m
    }

    @Test func priorities() {
        // Your words win over everything while you speak.
        let speaking = model { $0.state = .acting; $0.thought = "Opening Mail"; $0.listening = true; $0.transcript = "also cc Ana" }
        #expect(speaking.islandLine == IslandLine(.user, "also cc Ana"))
        #expect(model { $0.listening = true }.islandLine == IslandLine(.user, "Listening…"))
        // Questions, then problems, then what Fasty is doing.
        let q = model { $0.state = .watching; $0.pendingQuestion = PendingQuestion(text: "Which Martha?", options: ["Shah", "Rao"]) }
        #expect(q.islandLine == IslandLine(.question, "Which Martha?", options: ["Shah", "Rao"]))
        #expect(model { $0.state = .degraded; $0.stateMessage = "No answer" }.islandLine == IslandLine(.problem, "No answer"))
        #expect(model { $0.state = .acting; $0.thought = "Opening Mail" }.islandLine == IslandLine(.thought, "Opening Mail"))
        // The step in hand is on its row in the panel (final plan 6); the capsule says only that Fasty works.
        #expect(model { $0.state = .acting; $0.currentStep = "click · Send" }.islandLine == IslandLine(.thought, "Working…"))
        #expect(model { $0.state = .planning }.islandLine == IslandLine(.thought, "Thinking…"))
        // After the task: the answer, else Done.
        #expect(model { $0.reply = "Sent."; $0.justFinished = true }.islandLine == IslandLine(.reply, "Sent."))
        #expect(model { $0.justFinished = true }.islandLine == IslandLine(.done, "Done"))
        // Setup needs you, named the way System Settings names it.
        let setup = model { $0.permissions[.screenRecording] = .denied }
        #expect(setup.islandLine == IslandLine(.setup, "Fasty needs Screen Recording to work."))
    }

    /// The last answer stays for the time it takes to read it: a task that waited its turn
    /// starts right after the one that answered.
    @Test func newTaskClearsTheLastOne() {
        let m = model { $0.thought = "Old"; $0.reply = "Old answer"; $0.justFinished = true; $0.currentStep = "click · X" }
        m.startTask()
        #expect(m.thought == nil && m.reply == "Old answer" && !m.justFinished && m.currentStep == nil)
    }

    @Test func stepPhrases() {
        #expect(OutcomeLine.stepPhrase("click · Send") == "Clicking Send")
        #expect(OutcomeLine.stepPhrase("type") == "Typing")
        #expect(OutcomeLine.stepPhrase("type · Subject") == "Typing")
        #expect(OutcomeLine.stepPhrase("open · Mail") == "Opening Mail")
        #expect(OutcomeLine.stepPhrase("wait · Mail") == "Waiting for Mail")
        #expect(OutcomeLine.stepPhrase("mystery") == "mystery")
    }
}

@MainActor
@Suite("Speaking sparks")
struct SpeechActivityTests {
    @Test("Sparks rise with the voice, ripple, and fade after the last word")
    func envelope() {
        let a = SpeechActivity()
        #expect(a.sparks == [0, 0, 0, 0])
        for _ in 0..<3 { a.update(level: 1) }
        #expect(a.speaking)
        // The first spark leads; the others follow a beat later.
        #expect(a.sparks[0] > 0.5)
        #expect(a.sparks[3] < a.sparks[0])
        for _ in 0..<10 { a.update(level: 1) }
        #expect(a.sparks.allSatisfy { $0 > 0.5 })
        // About 0.4 s after the last word (12 ticks at 30 per second) they are gone.
        for _ in 0..<40 { a.update(level: nil) }
        #expect(!a.speaking)
        #expect(a.sparks.allSatisfy { $0 < 0.02 })
    }

    @Test("Quiet moments shrink the sparks")
    func pauses() {
        let a = SpeechActivity()
        for _ in 0..<12 { a.update(level: 1) }
        let loud = a.sparks[0]
        for _ in 0..<6 { a.update(level: 0.05) }
        #expect(a.sparks[0] < loud * 0.6)
    }
}

@Suite struct MessageTimingTests {
    @Test func shortLinesStayLongEnoughToRead() {
        #expect(AppModel.readingTime("Done", base: 4, max: 15) >= 4)
        #expect(AppModel.readingTime("Opened the Q3 deck", base: 8, max: 30) >= 9)
    }

    @Test func longLinesGetMoreTimeButAreCapped() {
        let long = String(repeating: "word ", count: 100)
        #expect(AppModel.readingTime(long, base: 8, max: 30) == 30)
        #expect(AppModel.readingTime(long, base: 4, max: 15) == 15)
    }

    @Test func alwaysShowFastyIsOnByDefaultAndSaved() throws {
        var s = AppSettings()
        #expect(s.alwaysShowFasty)
        s.alwaysShowFasty = false
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(!back.alwaysShowFasty)
    }
}
