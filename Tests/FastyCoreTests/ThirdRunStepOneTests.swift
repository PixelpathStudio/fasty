import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyPlatform

// THIRD_RUN_PLAN section 3, build step 1: waits split by who can end them (D), the owner's
// window arrangement (E), the look's display from the window's own frame (F), the plan hold and
// the first row (G), reading (J) and the budgets' trace facts (K).

/// A Mac whose only display is far from where the Fixture's window says it is.
struct OffDisplayScene: SceneSource {
    func scene() async -> Scene {
        let window = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: "dev.fasty.Fixture", title: "Fixture",
                                bounds: CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0)
        return Scene(windows: [window], displays: [DisplayInfo(id: 1, frame: CGRect(x: 5000, y: 5000, width: 1440, height: 900), scale: 2, isMain: true)],
                     frontmostPID: 4242, frontmostBundleID: "dev.fasty.Fixture", frontmostName: "Fixture", displayGeneration: 0, spaceGeneration: 0)
    }
    func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { nil }
    func frontWindowIsFullScreen() async -> Bool { false }
}

@Suite("Third run, step 1: the pieces")
struct ThirdRunPiecesTests {
    @Test("An amendment says whether it adds to the task or corrects it; one saved before the kind existed adds")
    func amendmentKind() throws {
        #expect(Amendment(text: "more", authority: .strong).kind == .adds)
        #expect(Amendment(text: "no", authority: .strong, kind: .corrects).kind == .corrects)
        let data = try JSONEncoder().encode(Amendment(text: "no", authority: .strong, kind: .corrects))
        #expect(try JSONDecoder().decode(Amendment.self, from: data).kind == .corrects)
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["kind"] = nil
        let saved = try JSONSerialization.data(withJSONObject: old)
        #expect(try JSONDecoder().decode(Amendment.self, from: saved).kind == .adds)
    }

    @Test("What a step did to a window is classed: full screen and minimising are named before the move they cause")
    func arrangementChange() {
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        let plain = WindowFlags(fullScreen: false, minimised: 0)
        let before = WindowArrangement(pid: 4242, number: 7, frame: frame, flags: plain)
        #expect(WindowArrangement.change(before: before, after: plain, now: frame) == nil)
        #expect(WindowArrangement.change(before: before, after: plain, now: frame.offsetBy(dx: 1, dy: -2)) == nil, "within an app's rounding")
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(WindowArrangement.change(before: before, after: WindowFlags(fullScreen: true, minimised: 0), now: display) == .fullScreen)
        let full = WindowArrangement(pid: 4242, number: 7, frame: display, flags: WindowFlags(fullScreen: true, minimised: 0))
        #expect(WindowArrangement.change(before: full, after: plain, now: frame) == .leftFullScreen)
        #expect(WindowArrangement.change(before: before, after: WindowFlags(fullScreen: false, minimised: 1), now: nil) == .minimised)
        let away = WindowArrangement(pid: 4242, number: nil, frame: nil, flags: WindowFlags(fullScreen: false, minimised: 1))
        #expect(WindowArrangement.change(before: away, after: plain, now: nil) == .restored)
        #expect(WindowArrangement.change(before: before, after: plain, now: frame.offsetBy(dx: 60, dy: 0)) == .moved)
        #expect(WindowArrangement.change(before: before, after: plain, now: CGRect(x: 100, y: 100, width: 500, height: 600)) == .resized)
        // A window that closed, and an app that does not answer, changed no arrangement.
        #expect(WindowArrangement.change(before: before, after: plain, now: nil) == nil)
        #expect(WindowArrangement.change(before: before, after: nil, now: frame) == nil)
        for c in WindowArrangement.Change.allCases {
            #expect(!c.told.isEmpty)
            #expect(WindowArrangement.told(c, .failed).contains("`window "), "how to put it back is named")
        }
    }

    @Test("A window's display is the one that shows most of it; a frame on no display has none, and never the main one")
    func displayOfAFrame() {
        let main = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
        let left = DisplayInfo(id: 2, frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), scale: 1, isMain: false)
        let scene = Scene(windows: [], displays: [main, left], frontmostPID: nil, frontmostBundleID: nil, frontmostName: nil,
                          displayGeneration: 0, spaceGeneration: 0)
        #expect(scene.display(showing: CGRect(x: 100, y: 100, width: 800, height: 600))?.id == 1)
        #expect(scene.display(showing: CGRect(x: -1000, y: 100, width: 800, height: 600))?.id == 2)
        #expect(scene.display(showing: CGRect(x: -700, y: 100, width: 800, height: 600))?.id == 2, "most of it is on the left display")
        #expect(scene.display(showing: CGRect(x: 6000, y: 6000, width: 800, height: 600)) == nil)
        #expect(scene.display(showing: CGRect(x: 100, y: -4000, width: 800, height: 600)) == nil)
    }

    @Test("A look with no display holds no point")
    func noDisplayNoPoints() {
        let none = ObservationSpace.none
        #expect(!none.isPictured)
        for p in [CGPoint.zero, CGPoint(x: 10, y: 10), CGPoint(x: 700, y: 400)] { #expect(!none.containsModelPoint(p)) }
        #expect(ObservationSpace(displayID: 1, displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)).isPictured)
    }

    @Test("A window on no display is reported as one that cannot be pictured: no display, no elements, no points, no picture")
    func aWindowThatCannotBePictured() async {
        let b = ObservationBuilder(scene: OffDisplayScene(), ax: FakeAX(), screen: nil, user: FakeUser(), hints: PerAppHints(url: nil),
                                   ownPID: 1, blockedBundleIDs: [])
        let obs = await b.build()
        #expect(obs.text.contains("display=none"))
        #expect(obs.text.contains("cannot be pictured"))
        #expect(obs.elements.isEmpty && obs.image == nil)
        #expect(!obs.space.isPictured && !obs.space.containsModelPoint(CGPoint(x: 300, y: 300)))
        // The same window on a display is looked at as ever.
        let seen = await ObservationBuilder(scene: FakeScene(), ax: FakeAX(), screen: nil, user: FakeUser(), hints: PerAppHints(url: nil),
                                            ownPID: 1, blockedBundleIDs: []).build()
        #expect(seen.text.contains("display=1") && !seen.elements.isEmpty && seen.space.isPictured)
    }

    @Test("One page gives a reading at most its budget, cut at a line end, and says it was longer")
    func pageBudget() {
        let short = "A short page.\nTwo lines."
        #expect(PageRead.budgeted(short).text == short && PageRead.budgeted(short).cutFrom == nil)
        let line = "A line of a very long page that goes on and on.\n"
        let long = String(repeating: line, count: 6000)
        let cut = PageRead.budgeted(long)
        #expect(cut.cutFrom == long.count)
        #expect(cut.text.count <= PageRead.maxCharacters && cut.text.count > PageRead.maxCharacters * 9 / 10)
        #expect(cut.text.hasSuffix("on and on."), "cut at a line end")
        #expect(long.hasPrefix(cut.text))
        var page = PageRead(title: "Long", url: nil, host: nil, app: "Browser", pieces: PageRead.pieces(of: cut.text), cutFrom: cut.cutFrom)
        #expect(page.pieces.count <= PageRead.maxCharacters / PageRead.pieceCharacters + 1)
        #expect(Session.readSize(page).contains("the page is longer"))
        page.cutFrom = nil
        #expect(!Session.readSize(page).contains("the page is longer"))
    }

    @Test("`tick N` closes the row with every step still open under it")
    func tickClosesTheSteps() {
        var t = TaskItem(id: UUID(), number: 1, text: "Do the thing", authority: .strong, source: .typed, createdAt: Date())
        var row = ChecklistItem(number: 1, text: "First row", origin: .request)
        row.steps = [RowStep(text: "one", status: .done), RowStep(text: "two"), RowStep(text: "three")]
        var next = ChecklistItem(number: 2, text: "Second row", origin: .request)
        next.steps = [RowStep(text: "four")]
        t.checklist = [row, next]
        #expect(t.tick(1) == nil)
        #expect(t.checklist?[0].status == .done)
        #expect(t.checklist?[0].steps?.allSatisfy { $0.status == .done } == true)
        #expect(t.checklist?[1].steps?.first?.status == .open, "another row's steps are its own")
    }

    @Test("The planner's first reply says whether rows follow its first; the schema asks for it on every reply")
    func moreRows() throws {
        let with = try #require(ThinkerReply.parse(#"{"brief":{"goal":"g","role":"r","deliverable":"d","done_test":"t"},"rows":[],"withdraw":[],"order":[],"findings":[],"verdict":"none","missing":"","say":"","question":"","more_rows":true}"#))
        #expect(with.moreRows)
        let without = try #require(ThinkerReply.parse(thought(brief: aBrief)))
        #expect(!without.moreRows)
        #expect(ThinkerPrompt.schema["properties"]?["more_rows"]?["type"]?.stringValue == "boolean")
        #expect(ThinkerPrompt.schema["required"]?.arrayValue?.contains(.string("more_rows")) == true)
        #expect(ThinkerJobKind.rest.rawValue == "rest")
        #expect(Thinker.holdSeconds == 6 && SessionConfig().routableWaitSeconds == 8)
        #expect(SessionConfig().firstPlanReasoningEffort == "low")
    }

    @Test("The prompts state the behaviour: the window arrangement is the user's, the first plan is one row, a step that could not have the pointer or an app is `busy` and takes another route")
    func thePrompts() {
        let hands = Prompts.developer
        #expect(hands.contains("The user's window arrangement is theirs"))
        #expect(hands.contains("`tick N` closes the row with every step still open under it"))
        #expect(hands.contains("its result is `busy` and names what is in the way"))
        #expect(hands.contains("Nothing was refused and the goal stays"))
        #expect(!hands.contains("Fasty places the task's windows side by side"))
        let planner = ThinkerPrompt.text
        #expect(planner.contains("`more_rows`") && planner.contains("`rest`"))
        #expect(planner.contains("The arrangement of the user's windows is theirs"))
    }
}

@Suite("Third run, step 1: the trace facts")
struct ThirdRunTraceTests {
    func record(_ t: Double, _ kind: String, _ data: JSONValue) -> TraceRecord { TraceRecord(t: t, kind: kind, data: data) }

    @Test("A first call of the hands that read nothing from the cache is a fault, once a task; a warm one and a later one are not")
    func coldFirstCall() {
        var s = SelfCheck()
        _ = s.observe("instruction", ["task": "T1"])
        #expect(s.observe("turn.completed", ["task": "T1", "call": 1, "input": 9000, "cached": 5000]).isEmpty)
        #expect(s.observe("turn.completed", ["task": "T1", "call": 2, "input": 9000, "cached": 0]).isEmpty, "not the first call")
        _ = s.observe("instruction", ["task": "T2"])
        #expect(s.observe("turn.completed", ["task": "T2", "call": 1, "input": 600, "cached": 0]).isEmpty, "too short for the cache to hold")
        _ = s.observe("instruction", ["task": "T3"])
        let f = s.observe("turn.completed", ["task": "T3", "call": 1, "input": 9000, "cached": 0])
        #expect(f.first?.check == .coldFirstCall && f.first?.check.truth == .budget && f.first?.task == "T3")
    }

    @Test("A wait Fasty could route around that went on past the bound is a fault; the owner's own wait never is")
    func waits() {
        var s = SelfCheck()
        _ = s.observe("instruction", ["task": "T1"])
        #expect(s.observe("wait", ["task": "T1", "class": "routable", "for": "hands", "ms": 8100, "ended": "outcome"]).isEmpty)
        #expect(s.observe("wait", ["task": "T1", "class": "owner", "for": "hands", "ms": 162_000, "ended": "go"]).isEmpty)
        let f = s.observe("wait", ["task": "T1", "class": "routable", "for": "hands", "ms": 162_000, "ended": "corrected"])
        #expect(f.first?.check == .waitUnended && f.first?.check.truth == .waiting)
    }

    @Test("The health report counts first actions against 3 s for 9 in 10, cold first calls, step waits, holds and window changes")
    func health() {
        var t: [TraceRecord] = [record(0.5, "instruction", ["task": "T1", "source": "voice"])]
        for i in 0..<10 {
            t.append(record(1 + Double(i), "latency.first_action", ["task": "T1", "seconds": .number(i < 8 ? 2.0 : 7.5), "systemSeconds": .number(i < 8 ? 1.5 : 7.0)]))
        }
        t.append(record(12, "budget.slowFirstAction", ["task": "T1", "systemSeconds": .number(7.0), "callsBefore": 9]))
        t.append(record(13, "turn.completed", ["task": "T1", "call": 1, "input": 9000, "cached": 0, "output": 10]))
        t.append(record(14, "wait", ["task": "T1", "class": "routable", "for": "hands", "ms": 8000, "ended": "outcome"]))
        t.append(record(15, "wait", ["task": "T1", "class": "owner", "for": "hands", "ms": 40_000, "ended": "go"]))
        t.append(record(16, "thinker.waited", ["task": "T1", "for": "plan", "ms": 6000, "came": false, "ended": "timeout"]))
        t.append(record(17, "window.changed", ["task": "T1", "class": "fullScreen", "verb": "key"]))
        t.append(record(18, "task", ["task": "T1", "event": "done", "status": "done"]))
        t.append(record(19, "session.end", ["tasks": 1, "faults": 0]))
        let h = HealthReport(t)
        #expect(h.firstActions.count == 10 && h.firstActionsWithin == 8)
        #expect(h.problems.contains { $0.contains("8 of 10 first action(s)") })
        #expect(h.coldFirstCalls == 1 && h.problems.contains { $0.contains("read nothing from the cache") })
        #expect(h.stepWaits == ["routable": 1, "owner": 1] && h.longestRoutableWaitMs == 8000)
        #expect(!h.problems.contains { $0.contains("could route around") }, "8 s with an outcome is the design")
        #expect(h.holds == 1 && h.holdsUnmet == 1 && h.windowChanges == ["fullScreen": 1])
        let text = h.lines.joined(separator: "\n")
        for part in ["First action within 3.0 s: 8 of 10", "cold first calls of the hands: 1 of 1", "9 call(s) before it",
                     "Holds of the hands for the planner: 1", "Steps that changed the window arrangement: 1 (fullScreen 1)"] {
            #expect(text.contains(part), "\(part)")
        }
        #expect(h.json["firstActionsWithinBudget"]?.intValue == 8 && h.json["coldFirstCalls"]?.intValue == 1)
        // Nine in ten within the budget is healthy on that count.
        t[9] = record(9, "latency.first_action", ["task": "T1", "seconds": .number(2.0), "systemSeconds": .number(1.5)])
        #expect(!HealthReport(t).problems.contains { $0.contains("first action(s)") })
        // A wait Fasty could have routed around, left for minutes, is not.
        t.append(record(18.5, "wait", ["task": "T1", "class": "routable", "for": "hands", "ms": 162_000, "ended": "corrected"]))
        #expect(HealthReport(t).problems.contains { $0.contains("could route around") })
    }
}

@Suite("Third run, step 1: in a session", .serialized)
struct ThirdRunSessionTests {
    /// A task that is running, with a run of its own.
    func aRun(_ h: Harness, apps: [pid_t] = []) async -> TaskRun {
        await h.session.inside { s in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Tidy the page")), let t = s.tasks[id] else { fatalError("not added") }
            let run = s.admit(t)
            s.setStatus(id, .running)
            s.markRunning(run)
            run.taskApps = apps
            return run
        }
    }

    func traced(_ w: TraceWriter) async -> [TraceRecord] { (try? TraceReader.read(await w.fileURL)) ?? [] }

    func writer() throws -> TraceWriter {
        try TraceWriter(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fasty-third-\(UUID().uuidString)", isDirectory: true))
    }

    @Test("A full-screen window that is not the task's own: the wait for the hands ends with the blocker named, not with a silent wait")
    func aForeignFullScreenWindowIsRoutedAround() async {
        let h = await Harness(scripts: [], scene: TwoAppScene(fullScreen: true), configure: { $0.routableWaitSeconds = 0.4 })
        let run = await aRun(h, apps: [4242])
        let from = ContinuousClock.now
        let end = await h.session.takeHands(run)
        guard case .busy(let why) = end else { Issue.record("the wait ended \(end)"); return }
        #expect(why.contains("full-screen window of Notes") && why.contains("another route"))
        #expect(ContinuousClock.now - from < .seconds(5))
        #expect(await h.input.activations.isEmpty)
        #expect(await h.session.routableWaits.isEmpty)
        await h.session.stop()
    }

    @Test("The task's own window in full screen never holds the task back")
    func theTasksOwnFullScreenWindow() async {
        let scene = MovableScene()
        scene.fullScreen.withLock { $0 = true }
        let h = await Harness(scripts: [], scene: scene, configure: { $0.routableWaitSeconds = 0.4 })
        let run = await aRun(h, apps: [4242])
        #expect(await h.session.foreignFullScreen(for: .task(run.id)) == nil)
        #expect(await h.session.takeHands(run) == .go)
        // Another app's full-screen window in front is not its own.
        scene.front.withLock { $0 = 77 }
        #expect(await h.session.foreignFullScreen(for: .task(run.id)) == "Safari")
        await h.session.stop()
    }

    @Test("Words that correct the task end a wait at once; words that add to it do not")
    func correctionsEndAWait() async {
        let h = await Harness(scripts: [], scene: TwoAppScene(fullScreen: true), configure: { $0.routableWaitSeconds = 0.6 })
        let run = await aRun(h, apps: [4242])
        run.pendingAmendments = [Amendment(text: "harness: and one more thing", authority: .strong)]
        guard case .busy = await h.session.takeHands(run) else { Issue.record("words that add ended the wait"); return }
        // The blocker a step ended on is waited out when met again; these are first meetings.
        run.blockers = [:]
        run.pendingAmendments = [Amendment(text: "harness: not that one", authority: .strong, kind: .corrects)]
        let from = ContinuousClock.now
        #expect(await h.session.takeHands(run) == .corrected)
        #expect(ContinuousClock.now - from < .milliseconds(400))
        // The harness's own steps back to a reading's start tab run through a correction.
        run.puttingBack = true
        run.blockers = [:]
        guard case .busy = await h.session.takeHands(run) else { Issue.record("putting back was cut short"); return }
        await h.session.stop()
    }

    @Test("A window Fasty moved goes back only while it still sits where Fasty left it")
    func windowsGoBack() async {
        let h = await Harness(scripts: [])
        let id = UUID()
        let was = CGRect(x: 40, y: 60, width: 700, height: 500)
        // The Fixture's window (number 7) is at 100,100 800x600: where Fasty is said to have put it.
        await h.session.inside { s in
            s.placedWindows[7] = PlacedWindow(pid: 4242, task: id, was: was, put: CGRect(x: 100, y: 100, width: 800, height: 600))
        }
        await h.session.restoreWindows(leaving: id)
        let placed = await h.input.placed
        #expect(placed.count == 1 && placed.first?.pid == 4242 && placed.first?.to == was)
        #expect(await h.session.placedWindows.isEmpty)
        // One the user moved since is theirs: it stays.
        await h.session.inside { s in
            s.placedWindows[7] = PlacedWindow(pid: 4242, task: id, was: was, put: CGRect(x: 720, y: 0, width: 720, height: 900))
        }
        await h.session.restoreWindows(leaving: id)
        #expect(await h.input.placed.count == 1)
        #expect(await h.session.placedWindows.isEmpty)
        await h.session.stop()
    }

    @Test("Held for the plan, the hands' model is not called; words that add do not end the hold, a correction does")
    func theHoldSurvivesWordsThatAdd() async throws {
        let w = try writer()
        let c = await Conversation(scripts: ["on o1\nthink\nclick e2\nlook", "on o2\nlook", "on o3\nlook"], configure: { $0.confirmations = .never }, trace: w)
        c.model.thinkingTakes.withLock { $0 = .seconds(30) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Make the text bold", ["Press the Bold button"], false, false)])] }
        await c.session.submit("Make the text bold and check how it reads", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count == 1 })
        try await Task.sleep(for: .milliseconds(700))
        await c.session.inside { s in s.workingRuns.first?.pendingAmendments.append(Amendment(text: "harness: and one more thing", authority: .strong)) }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(c.model.allRequests.count == 1, "the hands were called while held for the plan")
        await c.session.inside { s in s.workingRuns.first?.pendingAmendments.append(Amendment(text: "harness: not that", authority: .strong, kind: .corrects)) }
        #expect(await c.until(.seconds(3)) { _ in c.model.allRequests.count >= 2 })
        await c.session.stop()
        let waited = await traced(w).first { $0.kind == "thinker.waited" && $0.data["for"]?.stringValue == "plan" }
        #expect(waited?.data["ended"]?.stringValue == "corrected")
    }

    @Test("A plan that is not there after the hold: the hands are told to go on from the request, once, and are not held again")
    func theHoldEnds() async throws {
        let w = try writer()
        let c = await Conversation(scripts: ["on o1\nthink\nclick e2\nlook", "on o2\nlook", "on o3\nlook"], configure: { $0.confirmations = .never }, trace: w)
        c.model.thinkingTakes.withLock { $0 = .seconds(30) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Make the text bold", ["Press the Bold button"], false, false)])] }
        let from = ContinuousClock.now
        await c.session.submit("Make the text bold and check how it reads", source: .typed)
        #expect(await c.until(.seconds(12)) { _ in c.model.allRequests.count >= 2 })
        #expect(ContinuousClock.now - from >= .seconds(5), "the hands were called before the hold ran out")
        let second = c.toolOutputs(request: 1)
        #expect(second.contains("held: Fasty's plan is not here yet"))
        #expect(second.contains("nothing is held for it any more"))
        await c.session.stop()
        let waited = await traced(w).first { $0.kind == "thinker.waited" && $0.data["for"]?.stringValue == "plan" }
        #expect(waited?.data["ended"]?.stringValue == "timeout" && waited?.data["came"] == .bool(false))
    }
}
