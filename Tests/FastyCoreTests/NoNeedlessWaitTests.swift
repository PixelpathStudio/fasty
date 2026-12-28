import CoreGraphics
import Foundation
import Testing
@testable import FastyCore
@testable import FastyPlatform

// 28 Dec: what made a task slower and dearer than on 22 Dec, one test for each cause.

/// The Fixture with another app's window over it, and a small one when `dialog` is set.
private struct CoveredScene: SceneSource {
    var dialog = false
    func scene() async -> Scene {
        let over = WindowInfo(number: 9, pid: 5151, ownerName: "Notes", bundleID: "com.apple.Notes", title: "Shopping",
                              bounds: dialog ? CGRect(x: 300, y: 300, width: 300, height: 160) : CGRect(x: 150, y: 120, width: 900, height: 600), layer: 0)
        let target = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: "dev.fasty.Fixture", title: "Fixture",
                                bounds: CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0)
        return Scene(windows: [over, target], displays: [DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)],
                     frontmostPID: 5151, frontmostBundleID: "com.apple.Notes", frontmostName: "Notes", displayGeneration: 0, spaceGeneration: 0)
    }
    func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { nil }
    func frontWindowIsFullScreen() async -> Bool { false }
}

private func ready(_ events: [SessionEvent]) -> [String] {
    events.compactMap { if case .answerReady(_, let t) = $0 { t } else { nil } }
}

@Suite("Nothing is waited for or paid for that the task does not need", .serialized)
struct NoNeedlessWaitTests {
    @Test("The answer of work that went as meant is shown before its check comes back; the task closes after it")
    func theAnswerIsNotHeldByItsCheck() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "Made it bold""#], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"met","missing":""}"# }
        c.model.doneCheckTakes.withLock { $0 = .milliseconds(1500) }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { ready($0) == ["Made it bold"] })
        #expect(answers(c.all).isEmpty, "the answer waited for the check")
        #expect(c.lastTasks().first?.status == .running)
        #expect(await c.until { answers($0) == ["Made it bold"] })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1 && ready(c.all).count == 1)
        #expect(c.lastTasks().first?.status == .done)
        await c.expectSettled()
    }

    @Test("Work the check finds short after its answer showed goes on, and ends with the right answer")
    func foundShortAfterTheAnswer() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "Made it bold""#, "on o2\nclick e2\n" + #"done "Made both bold""#], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"gaps","missing":"the footer"}"# }
        await c.session.submit("Make the title and the footer bold", source: .typed)
        #expect(await c.until { answers($0) == ["Made both bold"] })
        #expect(c.toolOutputs(request: 1).contains("the footer"))
        await c.expectSettled()
    }

    @Test("A task that did nothing, only opened something, or had a step fail shows no answer before its check")
    func theRestWaitsForItsCheck() async {
        for script in ["on o1\n", "on o1\nopen app \"Fixture\"\n", "on o1\nclick e99\n"] {
            let c = await Conversation(scripts: [script + #"done "Made it bold""#, "on o2\n" + #"done notmet "it is not there""#], configure: { $0.confirmations = .never })
            c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"not_met","missing":"no step was taken"}"# }
            await c.session.submit("Make the title bold", source: .typed)
            #expect(await c.until { !answers($0).isEmpty })
            #expect(!ready(c.all).contains("Made it bold"), "\(script)")
            await c.session.stop()
        }
    }

    @Test("Steps that worked before the user's new words do not show an answer to those words before its check")
    func newWordsStartTheCountAgain() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\nwait ~3000\nlook", "on o2\n" + #"done "Both are bold""#, "on o2\n" + #"done notmet "the footer is not""#],
                                   configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"not_met","missing":"the footer"}"# }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { _ in !c.model.allRequests.isEmpty })
        try? await Task.sleep(for: .milliseconds(600))
        await c.session.amend("and the footer", authority: .strong, source: .voice, target: nil)
        #expect(await c.until { !answers($0).isEmpty })
        #expect(c.everythingTold().contains("and the footer"))
        #expect(!ready(c.all).contains("Both are bold"), "shown on the strength of steps taken before the words")
        await c.session.stop()
    }

    @Test("A planner nobody asked for does not start for a task that ends in its second script, and does for a longer one")
    func noPlannerForAShortTask() async {
        let short = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\nclick e2\n" + #"done "bold""#], configure: { $0.confirmations = .never })
        await short.session.submit("Make the title bold", source: .typed)
        #expect(await short.until { answers($0) == ["bold"] })
        #expect(short.model.thinkingTexts.isEmpty, "a plan was asked for and thrown away")
        await short.expectSettled()
        let long = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\nclick e3\nlook", "on o3\nclick e2\nlook", "on o4\nclick e2\n" + #"done "bold""#],
                                      configure: { $0.confirmations = .never })
        await long.session.submit("Make the title bold", source: .typed)
        #expect(await long.until { answers($0) == ["bold"] })
        #expect(long.model.thinkingTexts.contains { $0.contains("harness: job plan") })
        await long.session.stop()
    }

    @Test("`wait change` ends as soon as something changes, also what changed since the look; with no change it ends at its limit, and that is no fault")
    func waitForAChange() async {
        guard case .command(let v) = FCLLineParser.parse("wait change") else { Issue.record("not read"); return }
        #expect(v == .waitForChange && v.isReadOnly && v.name == "wait")
        let screen = ScriptedScreen()
        let area = CGRect(x: 100, y: 100, width: 800, height: 600)
        let (stream, _) = AsyncStream.makeStream(of: AXEvent.self)
        let d = SettleDetector(screen: screen, axEvents: stream)
        func wait(_ since: MonoInstant, _ limit: Double) async -> (SettleDetector.WaitOutcome, Double) {
            let from = MonoInstant.now
            let r = await d.waitUntilStill(pid: 42, area: area, since: since, limitMs: limit, quietMs: SettleDetector.changeQuietMs, stillMs: .infinity) { false }
            return (r, seconds(from: from, to: .now))
        }
        let look = MonoInstant.now
        // Nothing for longer than a plain `wait` stays: it goes on waiting.
        let appears = Task { try? await Task.sleep(for: .milliseconds(1500)); screen.frame([CGRect(x: 300, y: 300, width: 120, height: 60)]) }
        let later = await wait(look, 8000)
        await appears.value
        #expect(later.0 == .changedAndStill && later.1 > 1.3 && later.1 < 4, "\(later)")
        // It changed while the script was being written.
        let before = await wait(look, 8000)
        #expect(before.0 == .changedAndStill && before.1 < 1, "\(before)")
        let none = await wait(.now, 500)
        #expect(none.0 == .alreadyStill && none.1 >= 0.5)
        #expect(await d.takeFaults().isEmpty)
    }

    @Test("Another app's ordinary window over the target is one line in the look, without its elements; a small one is listed")
    func aCoveringWindowIsNamed() async {
        func look(_ s: CoveredScene) async -> Observation {
            let b = ObservationBuilder(scene: s, ax: FakeAX(), screen: nil, user: FakeUser(), hints: PerAppHints(url: nil), ownPID: 1, blockedBundleIDs: [])
            await b.setTarget(pid: 4242)
            return await b.build()
        }
        let covered = await look(CoveredScene())
        #expect(covered.text.contains(#"! window on top from "Notes": "Shopping""#))
        #expect(!covered.text.contains("New Note") && covered.elements[ElementID(51)] == nil)
        #expect(covered.text.contains("Bold"))
        let dialog = await look(CoveredScene(dialog: true))
        #expect(dialog.text.contains("New Note") && dialog.elements[ElementID(51)] != nil)
    }

    @Test("A part shown on the screen is in the steps the check reads")
    func aMarkIsAStep() async {
        let c = await Conversation(scripts: ["on o1\nspot e3\n" + #"done "It is highlighted""#], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"met","missing":""}"# }
        await c.session.submit("Where is the Send button? Just show me", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.doneCheckInputs.withLock { $0.first }?.contains("showed the user on the screen: spot on") == true)
        await c.session.stop()
    }
}
