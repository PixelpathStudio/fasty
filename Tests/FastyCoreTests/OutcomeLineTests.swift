import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// Realtime X1: what happened, in a few words, for the island's chips and the task capsules.
@Suite("Outcome lines")
struct OutcomeLineTests {
    @Test func chipsSayWhatHappened() {
        #expect(OutcomeLine.opened("youtube.com").text == "Opened youtube.com")
        #expect(OutcomeLine.ready("Safari").text == "Safari ready")
        #expect(OutcomeLine.switched(to: "Chrome").text == "Switched to Chrome")
        #expect(OutcomeLine.leftOpen("Safari").text == "Safari left open")
        #expect(OutcomeLine.wentBack(to: "Notes").text == "Went back to Notes")
        #expect(OutcomeLine.learnedShortcut.text == "Learned shortcut")
        #expect(OutcomeLine.ready("Safari").tone == .ready)
        #expect(OutcomeLine.leftOpen("Safari").tone == .attention)
        #expect(OutcomeLine.switched(to: "Chrome").tone == .changed)
        #expect(OutcomeLine.learnedShortcut.tone == .learned)
    }

    @Test func labelsReadAsNames() {
        #expect(OutcomeLine.display("safari") == "Safari")
        #expect(OutcomeLine.display("youtube.com") == "youtube.com")
    }

    @Test func stepsThatChangeSomethingSayWhat() {
        let e = Target.element(ElementID(2))
        #expect(OutcomeLine.after(.click(e), label: "Send", app: "Mail") == .did("Clicked Send"))
        #expect(OutcomeLine.after(.click(e), label: "  ", app: "Mail") == .did("Clicked in Mail"))
        #expect(OutcomeLine.after(.type("hello there"), label: nil, app: "Notes") == .did("Typed in Notes"))
        #expect(OutcomeLine.after(.set(ElementID(1), "Ada"), label: "Name", app: nil) == .did("Filled Name"))
        #expect(OutcomeLine.after(.key([KeyChord(modifiers: [.command, .shift], key: "n")]), label: nil, app: nil) == .did("Pressed ⇧⌘N"))
        #expect(OutcomeLine.after(.key([KeyChord(modifiers: [], key: "return")]), label: nil, app: nil) == .did("Pressed Return"))
        #expect(OutcomeLine.after(.menu(["File", "New Window"]), label: nil, app: nil) == .did("Chose File › New Window"))
        #expect(OutcomeLine.after(.open(.app, "safari"), label: nil, app: nil) == .opened("Safari"))
        #expect(OutcomeLine.after(.open(.url, "https://www.youtube.com/results?q=lofi"), label: nil, app: nil) == .opened("youtube.com"))
        #expect(OutcomeLine.after(.open(.file, "/Users/me/Q3 deck.key"), label: nil, app: nil) == .opened("Q3 deck.key"))
        #expect(OutcomeLine.after(.scroll(e, .down, 2), label: nil, app: "Safari") == .did("Scrolled down in Safari"))
        // Never the typed words; long labels are cut.
        #expect(OutcomeLine.after(.type("my secret note"), label: nil, app: nil)?.text.contains("secret") == false)
        #expect(OutcomeLine.after(.click(e), label: String(repeating: "a", count: 50), app: nil)?.text.count == 8 + 32)
        // Steps that show nothing have no outcome.
        #expect(OutcomeLine.after(.look(.normal), label: nil, app: nil) == nil)
        #expect(OutcomeLine.after(.wait, label: nil, app: nil) == nil)
    }

    @Test func stepPhrases() {
        #expect(OutcomeLine.stepPhrase("click · Send") == "Clicking Send")
        #expect(OutcomeLine.stepPhrase("type · Subject") == "Typing")
    }
}

@Suite("Capsule outcomes from the session", .serialized)
struct SessionOutcomeTests {
    func summaries(_ events: [SessionEvent]) -> [[TaskSummary]] {
        events.compactMap { if case .tasks(let t) = $0 { t } else { nil } }
    }

    @Test func aStepThatRanIsTheCapsulesOutcome() async {
        let scene = TwoAppScene()
        let h = await Harness(scripts: ["on o1\nclick e2\ndone \"made it bold\""], scene: scene)
        let events = await h.runFromFixture("make it bold")
        let lists = summaries(events).compactMap(\.first)
        #expect(lists.contains { $0.status == .running && $0.step == "Clicking Bold" })
        #expect(lists.contains { $0.status == .running && $0.outcome == "Clicked Bold" && $0.step == nil })
        // Finished: what it did stays; what it was doing is gone.
        try? await Task.sleep(for: .milliseconds(100))
        let last = await h.session.taskSummaries.first
        #expect(last?.status == .done && last?.outcome == "Clicked Bold" && last?.nowDoing == nil)
    }

    @Test func theModelsLineIsWhatItIsDoing() async {
        let h = await Harness(scripts: ["on o1\nsay \"Looking for the playlist\"\nwait ~300\ndone \"ok\""], scene: TwoAppScene())
        let events = await h.runFromFixture("play my lo-fi playlist")
        #expect(summaries(events).compactMap(\.first).contains { $0.nowDoing == "Looking for the playlist" })
    }

}
