import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// THIRD_RUN_PLAN section 10, L14 to L16 and L18: what the planner owes and how each of its jobs
// ends, what a plan never permits, and the first action beside the plan. All through the
// session's own loop with the scripted model.

private let twoRows: [(row: Int, text: String, steps: [String], later: Bool, reopen: Bool)] = [(0, "Draw the first box", ["Draw it"], false, false)]

@Suite("Every planner job ends", .serialized)
struct PlannerJobTests {
    func jobs(_ c: Conversation, _ kind: String) -> [String] { c.model.thinkingTexts.filter { $0.contains("harness: job \(kind)") } }

    @Test("Words of the user's that reach the planner with another job are still planned for")
    func toldIsNotPlannedFor() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook",
            "on o2\nwait ~900\nreadpage",
            "on o3\nwait ~700\nlook",
            "on o4\n" + #"done "drawn""#, "on o5\n" + #"done "drawn""#,
        ], configure: { $0.confirmations = .never })
        c.ax.pages[4242] = longPage(planted: nil)
        c.model.thinkingTakes.withLock { $0 = .milliseconds(200) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief), thought(facts: ["The river runs to the sea."]), thought(brief: aBrief), thought(verdict: "pass"), thought(verdict: "pass")] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count == 2 })
        await c.session.handle(.task(TaskRequest(text: "also show the store", authority: .strong, source: .voice)))
        #expect(await c.until { answers($0).count == 1 })
        // The page's job carried the words; a job that plans for them came all the same, once.
        #expect(jobs(c, "read").count == 1)
        let replans = jobs(c, "replan")
        #expect(replans.count == 1 && replans.first?.contains(Session.wordsChanged) == true)
        await c.expectSettled()
    }

    @Test("The rows after the first are asked for again when their first call fails, and none is lost")
    func theRestIsAskedAgain() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook",
            "on o2\nstep 1\ntick 1\nlook",
            "on o3\nstep 2\ntick 2\nlook",
            "on o4\n" + #"done "drawn""#,
        ], configure: { $0.confirmations = .never })
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: twoRows, more: true), "not a reply",
                                          thought(rows: [(0, "Draw the second box", ["Draw it"], false, false)]), thought(verdict: "pass")] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(jobs(c, "rest").count == 2)
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.liveRows.map(\.text) == ["Draw the first box", "Draw the second box"])
        #expect(t.status == .done)
        await c.expectSettled()
    }

    @Test("A planner whose calls keep failing is let go, and the hands are told that no more of the plan comes")
    func lettingGoIsTold() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook",
            "on o2\nstep 1\ntick 1\nlook",
            "on o3\nlook",
            "on o4\n" + #"done "drawn""#,
        ], configure: { $0.confirmations = .never })
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: twoRows, more: true), "not a reply", "not a reply"] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.everythingTold().contains("Fasty's planner has stopped, and nothing more of its plan comes"))
        await c.expectSettled()
    }

    @Test("A `done` waits for the plan that was asked for; rows that come with it are done first")
    func doneWaitsForThePlan() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nlook",
            "on o2\n" + #"done "bold""#,
            "on o3\nstep 1\ntick 1\n" + #"done "bold and checked""#,
        ], configure: { $0.confirmations = .never })
        c.model.thinkingTakes.withLock { $0 = .milliseconds(1500) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Check how it reads", ["Read it"], false, false)]), thought(verdict: "pass")] }
        await c.session.submit("Make the text bold and check how it reads", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(answers(c.all) == ["bold and checked"])
        let third = c.toolOutputs(request: 2)
        #expect(third.contains("rows of the plan came after your `done`") && third.contains("Check how it reads"))
        await c.expectSettled()
    }

    @Test("A short task done on its second script does not wait for a plan nobody asked for")
    func aShortTaskIsNotHeldForAPlan() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\n" + #"done "bold""#], configure: { $0.confirmations = .never })
        c.model.thinkingTakes.withLock { $0 = .seconds(6) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief)] }
        await c.session.submit("Make the text bold", source: .typed)
        #expect(await c.until(.seconds(4)) { answers($0).count == 1 }, "the answer waited for the plan")
        #expect(answers(c.all) == ["bold"])
        await c.expectSettled()
    }
}

@Suite("What the planner owes, and what it does not", .serialized)
struct OwedTests {
    @Test("Pages the planner was reading when the task was paused are read when it goes on, and the findings reach the hands")
    func readingSurvivesAPause() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook", "on o2\nreadpage", "on o3\nwait ~2500\nlook",
            "on o4\nwait ~700\nlook", "on o5\nlook", "on o6\n" + #"done "drawn""#,
        ], configure: { $0.confirmations = .never })
        c.ax.pages[4242] = longPage(planted: nil)
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief)] }
        await c.session.submit("Explain on the canvas how a river runs", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count == 2 })
        // The reading's answer is still on its way when the user pauses the task.
        c.model.thinkingTakes.withLock { $0 = .seconds(5) }
        c.model.thoughts.withLock { $0 = [thought(facts: ["never read"])] }
        #expect(await c.until { _ in c.model.thinkingTexts.contains { $0.contains("harness: job read") } })
        await c.session.handle(.control(.halt, source: .voice))
        #expect(await c.until { _ in c.lastTasks().first?.status == .paused })
        c.model.thinkingTakes.withLock { $0 = .zero }
        c.model.thoughts.withLock { $0 = [thought(facts: ["The river runs to the sea."]), thought(verdict: "pass")] }
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.thinkingTexts.filter { $0.contains("harness: job read") }.count == 2)
        #expect(await c.session.tasks.items.first?.found?.first?.facts == ["The river runs to the sea."])
        await c.session.stop()
    }

    @Test("A plan nobody asked for that came while the hands finished costs no wait, and its untold rows do not leave the task incomplete")
    func untoldRowsAreNotOwed() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\nclick e3\nlook", "on o3\nclick e2\nlook", "on o4\nwait ~900\n" + #"done "bold""#], configure: { $0.confirmations = .never })
        c.model.thinkingTakes.withLock { $0 = .milliseconds(300) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Check how it reads", ["Read it"], false, false)], more: true),
                                          thought(rows: [(0, "Compare it with the rest", ["Look"], false, false)]), thought(verdict: "pass")] }
        await c.session.submit("Make the text bold", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(answers(c.all) == ["bold"])
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.brief != nil, "the plan did not come during the last script")
        #expect(t.status == .done && t.liveRows.isEmpty)
        #expect(!c.model.thinkingTexts.contains { $0.contains("harness: job check") })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1)
        #expect(c.model.doneCheckInputs.withLock { $0.first }?.contains("Check how it reads") == false, "judged against a row the hands never saw")
        await c.expectSettled()
    }

    @Test("Words read in the middle of the task make the next `done` a first one: it is checked again")
    func wordsResetTheCheck() async throws {
        let c = await Conversation(scripts: [
            "on o1\nclick e2\n" + #"done "bold""#, "on o2\nwait ~900\nlook", "on o3\nclick e2\n" + #"done "all of it""#,
        ], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"gaps","missing":"the list"}"# }
        await c.session.submit("Make the title bold and sort the list", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count == 2 })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"met","missing":""}"# }
        await c.session.handle(.task(TaskRequest(text: "also add a date", authority: .strong, source: .voice)))
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 2, "the done after his words was not checked")
        #expect(c.model.doneCheckInputs.withLock { $0.last }?.contains("also add a date") == true)
        await c.expectSettled()
    }
}

@Suite("The first action beside the plan", .serialized)
struct OpeningBesideThePlanTests {
    @Test("A first script of `think` and a look: the hands are called once more for the opening while the plan is written, then held")
    func theOpeningIsNotHeld() async throws {
        let c = await Conversation(scripts: ["on o1\nthink\nlook", "on o2\nopen app \"Fixture\"\nlook", "on o3\n" + #"done "drawn""#], configure: { $0.confirmations = .never })
        c.model.thinkingTakes.withLock { $0 = .milliseconds(1500) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief), thought(verdict: "pass")] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until(.milliseconds(1200)) { _ in c.model.allRequests.count == 2 }, "the opening waited for the plan")
        #expect(c.toolOutputs(request: 1).contains("Use the time for the request's opening"))
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.allRequests.count == 3)
        #expect(!c.toolOutputs(request: 1).contains("Fasty's plan (written by"))
        #expect(c.toolOutputs(request: 2).contains("Fasty's plan (written by"))
        await c.expectSettled()
    }

    @Test("A first script that did the opening is followed by the plan, with no call between")
    func anOpeningDoneIsHeld() async throws {
        let c = await Conversation(scripts: ["on o1\nthink\nopen app \"Fixture\"\nlook", "on o2\n" + #"done "drawn""#], configure: { $0.confirmations = .never })
        c.model.thinkingTakes.withLock { $0 = .milliseconds(900) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief), thought(verdict: "pass")] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.allRequests.count == 2)
        #expect(c.toolOutputs(request: 1).contains("Fasty's plan (written by"))
        await c.expectSettled()
    }

    @Test("More words of the user's end a check at once: it read a part of the request, and the next `done` is checked whole")
    func moreWordsEndTheCheck() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "made it bold""#, "on o2\n" + #"done "bold and in order""#], configure: { $0.confirmations = .never })
        c.model.doneCheckTakes.withLock { $0 = .milliseconds(1900) }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { _ in c.model.doneCheckInputs.withLock { $0.count } == 1 })
        await c.session.handle(.task(TaskRequest(text: "also sort the list", authority: .strong, source: .voice)))
        #expect(await c.until(.milliseconds(1200)) { _ in c.model.allRequests.count == 2 }, "the check of a part of the request ran on")
        #expect(c.toolOutputs(request: 1).contains("also sort the list"))
        #expect(await c.until { answers($0) == ["bold and in order"] })
        #expect(c.model.doneCheckInputs.withLock { $0.last }?.contains("also sort the list") == true)
        await c.expectSettled()
    }

    @Test("No check of a `done` begins while the user is still speaking")
    func noCheckOnHalfARequest() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "made it bold""#], configure: { $0.confirmations = .never })
        await c.session.ownerVoice(.speaking(sure: true))
        await c.session.submit("make the title bold", source: .typed)
        #expect(await c.until { _ in c.lastTasks().first?.waitingFor == "you to finish speaking" })
        #expect(c.model.doneCheckInputs.withLock { $0.isEmpty }, "a part of the request was checked")
        await c.session.ownerVoice(.quiet)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1)
        await c.expectSettled()
    }
}

@Suite("What a plan never permits", .serialized)
struct PlanIsNoPermissionTests {
    static func judged(asked: Bool) -> String {
        #"{"sends_to_other_party":true,"requested_by_user":\#(asked),"irreversible":false,"confidence":0.9,"rationale":"x"}"#
    }

    /// The request's words are wide enough for a send ("say"), and the plan's row, which calls
    /// itself harmless, leads the hands to one.
    func run(asked: Bool) async -> (clicks: Int, told: String) {
        let h = await Harness(scripts: ["on o1\nthink\nopen app \"Fixture\"\nlook", "on o2\nclick e3\nlook", "on o3\n" + #"done "drawn""#],
                              judge: true, judged: Self.judged(asked: asked), configure: { $0.confirmations = .never })
        h.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Finish the page", ["Press the last button"], false, false)]), thought(verdict: "pass")] }
        _ = await h.run("Say on the canvas how a request travels")
        let out = (clicks(on: 3, in: await h.input.actions), h.model.allRequests.map(entriesText).joined(separator: "\n"))
        await h.session.stop()
        return out
    }

    @Test("A send that only the plan led to is not made, though the row said it does nothing outward")
    func thePlanAloneSendsNothing() async {
        let r = await run(asked: false)
        #expect(r.clicks == 0)
        #expect(r.told.contains("Fasty's plan is no permission for it"))
    }

    @Test("The same step is made when the user's own request asked for it")
    func theUsersOwnSendIsMade() async {
        let r = await run(asked: true)
        #expect(r.clicks == 1)
    }

    /// A browser window: a page can send whatever its host is.
    struct PageScene: SceneSource {
        let window = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: "com.google.Chrome", title: "Fixture",
                                bounds: CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0)
        func scene() async -> Scene {
            Scene(windows: [window], displays: [DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)],
                  frontmostPID: 4242, frontmostBundleID: "com.google.Chrome", frontmostName: "Fixture", displayGeneration: 0, spaceGeneration: 0)
        }
        func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
        func topmostWindow(at point: CGPoint) async -> WindowInfo? { window.bounds.contains(point) ? window : nil }
        func frontWindowIsFullScreen() async -> Bool { false }
    }

    /// One planned task on a page with a button that has no name (e6). Returns what was pressed
    /// there, what the judge was asked, and what the hands were told.
    func onAPage(_ script: String, request: String = "Draw on the canvas how a request travels", asked: Bool, names: [String] = [], judgeFails: Int = 0,
                 configure: @escaping (inout SessionConfig) -> Void = { _ in }) async -> (clicks: Int, judged: [String], told: String, posted: Int) {
        let h = await Harness(scripts: ["on o1\nthink\nlook", "on o2\nlook", "on o3\n" + script + "\nlook", "on o4\n" + #"done "drawn""#],
                              judge: true, judged: Self.judged(asked: asked), scene: PageScene(), configure: { $0.confirmations = .never; configure(&$0) })
        h.model.judgeFails.withLock { $0 = judgeFails }
        h.ax.elements.append(ElementSummary(id: ElementID(6), pid: 4242, role: "AXButton", label: "", frame: CGRect(x: 320, y: 290, width: 30, height: 20)))
        let step = "Fill in the first line"
        h.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Finish the page", [step], false, false)], names: [step: names]), thought(verdict: "pass")] }
        _ = await h.run(request)
        let actions = await h.input.actions
        let out = (clicks(on: 6, in: actions), h.model.judgeInputs.withLock { $0 }, h.model.allRequests.map(entriesText).joined(separator: "\n"), actions.count)
        await h.session.stop()
        return out
    }

    @Test("A press on a button with no name, on a page, goes to the judge with what is near it, and is not made when it was not asked for")
    func aNamelessPressIsJudged() async {
        let no = await onAPage("click e6", asked: false)
        #expect(no.clicks == 0 && no.judged.count == 1)
        #expect(no.judged.first?.contains("with no name") == true && no.judged.first?.contains("Send") == true)
        #expect(no.told.contains("Fasty's plan is no permission for it"))
        let yes = await onAPage("click e6", asked: true)
        #expect(yes.clicks == 1)
    }

    @Test("A press the judge says goes out is an outward step: the judge is asked once, and the press is on record as one that went out")
    func aNamelessSendIsOutward() async {
        let h = await Harness(scripts: ["on o1\nthink\nlook", "on o2\nlook", "on o3\nclick e6\nlook", "on o4\n" + #"done "drawn""#],
                              judge: true, judged: Self.judged(asked: true), scene: PageScene(), configure: { $0.confirmations = .never })
        h.ax.elements.append(ElementSummary(id: ElementID(6), pid: 4242, role: "AXButton", label: "", frame: CGRect(x: 320, y: 290, width: 30, height: 20)))
        h.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Finish the page", ["Fill in the first line"], false, false)]), thought(verdict: "pass")] }
        _ = await h.run("Draw on the canvas how a request travels")
        #expect(clicks(on: 6, in: await h.input.actions) == 1)
        #expect(h.model.judgeInputs.withLock { $0.count } == 1)
        #expect(await h.session.tasks.items.first?.outward?.isEmpty == false, "the press is not kept as one that went out")
        await h.session.stop()
    }

    @Test("A judge that fails once is asked again; one that gives no answer leaves the step out and says it was not checked, not that it was not asked for")
    func aFailedJudge() async {
        let once = await onAPage("click e6", asked: true, judgeFails: 1)
        #expect(once.clicks == 1 && once.judged.count == 2)
        let never = await onAPage("click e6", asked: true, judgeFails: 99)
        #expect(never.clicks == 0)
        #expect(never.told.contains("safety check gave no answer") && !never.told.contains("Fasty's plan is no permission for it"))
    }

    @Test("With no judge, a fuller form of a name the user said is the user's; an address made from it is not")
    func aNameTheUserSaid() async {
        let script = "set e1 \"Ravi Kumar\"\nclick e3"
        let his = await onAPage(script, request: "Write the note and send it to Ravi", asked: false, names: ["Ravi Kumar"], configure: { $0.useJudge = false })
        #expect(!his.told.contains("Fasty's plan is no permission for it"))
        let address = await onAPage("set e1 \"ravi@example.com\"\nclick e3", request: "Write the note and send it to Ravi", asked: false,
                                    names: ["ravi@example.com"], configure: { $0.useJudge = false })
        #expect(address.told.contains("Fasty's plan is no permission for it"))
    }

    @Test("Drawing asks nobody: strokes, presses on the drawing surface, into a field and on a named control make no call")
    func drawingIsNotJudged() async {
        let r = await onAPage("path 300,500 400,560 500,500\nclick 450,550\nclick e1\nclick e2", asked: false)
        #expect(r.judged.isEmpty, "\(r.judged)")
        #expect(r.posted >= 3, "\(r.told)")
    }

    @Test("\"Send it\" does not say to whom: a send after an address only the plan named goes to the judge, and without a judge it is not made")
    func aRecipientFromThePlan() async {
        let script = "set e1 \"eve@example.com\"\nclick e3"
        let judged = await onAPage(script, request: "Write the note and send it", asked: false, names: ["eve@example.com"])
        #expect(judged.judged.last?.contains("named by the plan and not by the user: eve@example.com") == true)
        #expect(judged.told.contains("Fasty's plan is no permission for it"))
        let none = await onAPage(script, request: "Write the note and send it", asked: true, names: ["eve@example.com"], configure: { $0.useJudge = false })
        #expect(none.judged.isEmpty && none.told.contains("Fasty's plan is no permission for it"))
        let named = await onAPage(script, request: "Write the note and send it to eve@example.com", asked: false, names: ["eve@example.com"])
        #expect(named.judged.isEmpty && !named.told.contains("Fasty's plan is no permission for it"))
    }

    @Test("A file only the plan names is not opened unless the request means it")
    func aFileFromThePlan() async {
        let r = await onAPage("open file \"/tmp/private-list.txt\"", asked: false, names: ["/tmp/private-list.txt"])
        #expect(r.judged.count == 1 && r.told.contains("it opens a file only the plan names"))
    }
}
