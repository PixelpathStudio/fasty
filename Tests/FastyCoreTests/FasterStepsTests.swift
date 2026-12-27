import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

final class TimeBox: Sendable {
    let m = Mutex<[String: ContinuousClock.Instant]>([:])
}

/// Final plan 5.3 (step 2): the harness waits for what it opened, a named wait shows on its
/// row, only three things refuse a step, saving happens when a row closes and around an outward
/// step, and the to-do list reaches the model once, with its changes after that.
@Suite("Faster task steps", .serialized)
struct FasterStepsTests {
    @Test("After an open the harness waits for the opened app's window before the next command")
    func theHarnessWaitsForTheOpenedWindow() async {
        let scene = SideScene()
        let h = await Harness(scripts: ["on o1\nopen app \"Notes\"\nkey cmd+n\ndone \"made a note\""], scene: scene,
                              configure: { $0.confirmations = .never; $0.openWaitSeconds = 3 })
        await h.input.setLaunches("Notes", 5151)
        let times = TimeBox()
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, let name, _) where name.lowercased() == "notes":
                // The process is up at once; its window comes 300 ms later.
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    times.m.withLock { $0["window"] = .now }
                    scene.openNotes(front: true)
                }
            case .key: times.m.withLock { $0["key"] = .now }
            default: break
            }
        }
        let events = await h.run("Open Notes and make a note")
        #expect(answers(events) == ["made a note"])
        let t = times.m.withLock { $0 }
        let window = t["window"], key = t["key"]
        #expect(window != nil && key != nil)
        if let window, let key { #expect(key >= window, "the key was posted before the opened app had a window") }
    }

    @Test("The wait for an opened window is bounded: with no window the script goes on")
    func theOpenWaitIsBounded() async {
        let h = await Harness(scripts: ["on o1\nopen app \"Notes\"\ndone \"opened\""], configure: { $0.confirmations = .never; $0.openWaitSeconds = 0.3 })
        await h.input.setLaunches("Notes", 5151)
        let start = ContinuousClock.now
        let events = await h.run("Open Notes")
        #expect(answers(events) == ["opened"])
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test("A script written against an older look is run on the latest one, not refused")
    func aScriptOnAnOlderLookRuns() async {
        let h = await Harness(scripts: ["on o7\nclick e2\ndone \"ok\""], configure: { $0.confirmations = .never })
        let events = await h.run("Click bold")
        #expect(answers(events) == ["ok"])
        let actions = await h.input.actions
        #expect(actions.contains { if case .click = $0 { return true } else { return false } })
        #expect(h.model.allRequests.count == 1)
    }

    @Test("A wait shows on its row while it lasts, and the commands after it run")
    func aWaitShowsOnItsRow() async {
        let c = await Conversation(scripts: ["on o1\nwait ~500\nclick e2\ndone \"clicked\""],
                                   configure: { $0.confirmations = .never })
        await c.session.submit("Wait for the export", source: .typed)
        #expect(await c.until { answers($0) == ["clicked"] })
        let shown = c.all.compactMap { e -> TaskSummary? in
            if case .tasks(let t) = e { return t.first { $0.waitingFor != nil } }
            return nil
        }
        #expect(shown.first?.waitingFor == "the window to settle")
        #expect(shown.first?.waitUntil != nil)
        // The row is clear again once the wait is over.
        #expect(c.lastTasks().allSatisfy { $0.waitingFor == nil })
        // A wait never fails a script: the click after it ran, in the same model call.
        let clicks = await c.input.actions.filter { if case .click = $0 { return true } else { return false } }
        #expect(clicks.count == 1)
        #expect(c.model.allRequests.count == 1)
        await c.expectSettled()
    }

    @Test("A wait never outlasts the task's time limit")
    func aWaitEndsWithTheTimeLimit() async {
        let c = await Conversation(scripts: ["on o1\nwait ~60000\nlook", "on o2\ndone \"x\""],
                                   configure: { $0.confirmations = .never; $0.limits.maxDuration = .seconds(1) })
        let start = ContinuousClock.now
        await c.session.submit("Wait for it", source: .typed)
        #expect(await c.until { !questions($0).isEmpty || !answers($0).isEmpty })
        #expect(ContinuousClock.now - start < .seconds(8))
    }

    @Test("The prompt no longer orders a wait after every open; a named wait is for a change the model needs")
    func thePromptHasNoOrderedWait() {
        // The old order ("After a command that opens … `wait` for it") is gone, and nothing
        // else says to wait for a thing by name: a step that could not have the pointer or an
        // app comes back `busy` with another route (THIRD_RUN_PLAN D).
        #expect(!Prompts.developer.contains("`wait` for it"))
        #expect(Prompts.developer.contains("its result is `busy` and names what is in the way"))
        #expect(Prompts.developer.contains("the harness waits for the app to respond"))
    }

    @Test("The to-do list is never written again with every result: a result says only which row is in hand next")
    func theToDoListIsNotRestated() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\ntick 1\nlook",
            "on o3\nclick e2\ntick 2\n" + #"done "both""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find the name and make it bold", source: .typed)
        await c.plan(["find the name", "make it bold"])
        #expect(await c.until { answers($0) == ["both"] })
        let read = c.toolOutputs(request: 2)
        #expect(!read.contains("to-do list of t1"))
        #expect(!read.contains("[open] make it bold"))
        #expect(read.contains("in hand now: row 2 \"make it bold\""))
        // The outcomes come first and the look last: what stays is before what goes stale.
        let outcome = read.range(of: "tick 1 → ok"), screen = read.range(of: "obs o", options: .backwards)
        if let outcome, let screen { #expect(outcome.lowerBound < screen.lowerBound) } else { Issue.record("no outcome or no look: \(read)") }
        await c.expectSettled()
    }

    @Test("Before an outward step its intent is saved, after it its outcome; `done` is never refused")
    func anOutwardStepIsSavedAroundItsPost() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"sent\""], configure: { $0.confirmations = .never })
        await c.session.submit("Send the message", source: .typed)
        #expect(await c.until { answers($0) == ["sent"] })
        await c.expectSettled()
        let saved = try #require(TaskList.load(from: c.url))
        let steps = saved.items.first?.outward ?? []
        #expect(steps.count == 1)
        #expect(steps.first?.state == .done)
        #expect(steps.first?.what.contains("Send") == true)
    }

    @Test("An outward step saved with no outcome is marked unknown when the list is loaded again")
    func anIntentWithNoOutcomeIsReconciledOnLoad() throws {
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: "send the message")) else { return }
        l.update(id) { $0.outward = [OutwardStep(line: "click e3", what: "click · Send", app: "Mail")] }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("outward-\(UUID()).json")
        l.save(to: url)
        let back = try #require(TaskList.load(from: url))
        #expect(back.items.first?.outward?.first?.state == .unknown)
    }

    @Test("A second question in a task is shown, not answered for the user")
    func aSecondQuestionIsShown() async {
        let c = await Conversation(scripts: ["on o1\nask \"Which Martha?\" \"Martha A\" \"Martha B\"",
                                             "on o3\nask \"Which account?\" \"Work\" \"Home\"", "on o4\ndone \"emailed Martha B from work\""],
                                   configure: { _ in })
        await c.session.submit("Email Martha", source: .typed)
        #expect(await c.until { questions($0) == ["Which Martha?"] })
        await c.session.handle(.answer(text: "Martha B", authority: .strong, source: .voice))
        #expect(await c.until { questions($0) == ["Which Martha?", "Which account?"] })
        await c.session.handle(.answer(text: "Work", authority: .strong, source: .voice))
        #expect(await c.until { answers($0) == ["emailed Martha B from work"] })
        await c.expectSettled()
    }
}
