import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyPlatform

// SPEED_PLAN section 5: the tabs Fasty opens, pages that load together, the question that follows
// the newest words, and the pointer.

/// A browser window that tells its tabs apart. A tab behind has no control that closes it, as
/// in a window with many.
private final class TabWindow: Sendable {
    struct Tab { var id: ElementID; var address: String; var title: String; var readyAt: MonoInstant }
    struct State {
        var tabs: [Tab] = []
        var front = 0
        var next: UInt64 = 1000
        var opened: [String] = []
        var closed: [String] = []
        var loading = 0
    }
    let state = Mutex(State())
    /// How long each page takes, in seconds, by its address; all others are there at once.
    let takes: [String: Double]
    let all: Double

    init(_ addresses: [String], takes: [String: Double] = [:], all: Double = 0) {
        self.takes = takes
        self.all = all
        for a in addresses { add(a, load: false) }
        state.withLock { $0.front = 0; $0.opened = [] }
    }

    @discardableResult
    func add(_ address: String, title: String? = nil, load: Bool = true) -> ElementID {
        state.withLock { s in
            let id = ElementID(Int(s.next))
            s.next += 1
            let wait = load ? takes[address] ?? all : 0
            s.tabs.append(Tab(id: id, address: address, title: title ?? "Page " + address, readyAt: MonoInstant.now.advanced(by: .milliseconds(Int(wait * 1000)))))
            s.front = s.tabs.count - 1
            s.opened.append(address)
            return id
        }
    }

    var addresses: [String] { state.withLock { $0.tabs.map(\.address) } }
    var front: Tab { state.withLock { $0.tabs[$0.front] } }
    var opened: [String] { state.withLock { $0.opened } }

    func remove(_ s: inout State, _ i: Int) {
        s.closed.append(s.tabs[i].address)
        s.tabs.remove(at: i)
        if s.front > i || s.front >= s.tabs.count { s.front = max(0, s.front - 1) }
    }

    func act(_ a: PlatformAction) {
        switch a {
        case .open(.url, let u, _), .openURL(let u, _, _): add(u)
        case .click(.element(let id, _), _, _):
            state.withLock { s in
                if let i = s.tabs.firstIndex(where: { $0.id == id }) { s.front = i }
                if let i = s.tabs.firstIndex(where: { Self.close($0.id) == id }) { remove(&s, i) }
            }
        case .key(let chords):
            for c in chords where c.key == "tab" && c.modifiers.contains(.control) {
                state.withLock { s in s.front = (s.front + (c.modifiers.contains(.shift) ? -1 : 1) + s.tabs.count) % s.tabs.count }
            }
        default: break
        }
    }

    static func close(_ id: ElementID) -> ElementID { ElementID(Int(id.raw) + 100_000) }
    func controls() -> [TabControl] { state.withLock { s in s.tabs.enumerated().map { TabControl(id: $1.id, title: $1.title, front: $0 == s.front) } } }
    func closeControl(_ id: ElementID) -> ElementID? { front.id == id ? Self.close(id) : nil }
    func page() -> PageState? {
        let t = front
        if t.readyAt > .now { return PageState(url: t.address.isEmpty ? nil : t.address, title: t.title, loading: true, characters: 0, nodes: 2, digest: 0) }
        return PageState(url: t.address.isEmpty ? nil : t.address, title: t.title, loading: false, characters: 40, nodes: 20, digest: t.address.hashValue)
    }
    func text() -> String { front.readyAt > .now ? "" : "The words of \(front.address)." }
}

@Suite("Fasty's own tabs", .serialized)
struct OwnTabsTests {
    private func browser(_ scripts: [String], _ w: TabWindow, trace: TraceWriter? = nil, configure: (inout SessionConfig) -> Void = { _ in }) async -> Harness {
        let h = await Harness(scripts: scripts, trace: trace, configure: {
            $0.confirmations = .never
            $0.navigationWaitSeconds = 2
            $0.lookPageWaitSeconds = 0.5
            $0.resumeAfterIdleSeconds = 0.3
            $0.tidyQuietSeconds = 0.2
            configure(&$0)
        })
        let ax = h.ax
        ax.onTabs = { _ in w.controls() }
        ax.onCloseControl = { w.closeControl($0) }
        ax.onFrontTab = { _ in w.controls().enumerated().first { $1.front }.map { WindowTab(id: $1.id, index: $0) } }
        ax.onPageState = { _ in
            ax.url = w.front.address
            ax.pages[4242] = w.text()
            return w.page()
        }
        ax.url = w.front.address
        ax.pages[4242] = w.text()
        await h.input.setRunning("browser", 4242)
        await h.input.setRunning("dev.fasty.Fixture", 4242)
        await h.input.setOnPerform { a in
            w.act(a)
            ax.url = w.front.address
            ax.pages[4242] = w.text()
        }
        return h
    }

    private func told(_ h: Harness, _ i: Int) -> String {
        let r = h.model.allRequests
        guard r.indices.contains(i) else { return "" }
        return r[i].compactMap { if case .toolOutput(_, let t, _) = $0 { t } else { nil } }.joined(separator: "\n")
    }

    private func until(_ ok: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<300 {
            if await ok() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await ok()
    }

    /// Fasty opens these as tabs, noted as its own.
    private func own(_ h: Harness, _ w: TabWindow, _ addresses: [String], reading: Bool = false) async {
        for a in addresses {
            let id = w.add(a, load: false), title = w.controls().last?.title ?? ""
            await h.session.inside { $0.ownTabs.append(OwnTab(id: id, pid: 4242, addresses: [a], title: title, task: nil, reading: reading)) }
        }
    }

    @Test("A hundred tabs of its own are closed together, and not one of the owner's between them, the same address included")
    func aHundred() async {
        let w = TabWindow(["https://example.org/theirs"])
        let h = await browser(["on o1\nclosetabs\n" + #"done "closed""#], w)
        await own(h, w, (0..<50).map { "https://example.org/p\($0)" })
        w.add("https://example.org/p7", load: false)
        w.add("https://example.org/mine", load: false)
        await own(h, w, (50..<100).map { "https://example.org/p\($0)" })
        let from = MonoInstant.now
        #expect(answers(await h.run("Close these tabs", timeout: .seconds(30))) == ["closed"])
        #expect(w.addresses == ["https://example.org/theirs", "https://example.org/p7", "https://example.org/mine"])
        #expect(seconds(from: from, to: .now) < 10)
        #expect(await h.input.actions.allSatisfy { if case .key = $0 { false } else { true } }, "keys were pressed")
        #expect(await h.session.ownTabs.isEmpty)
        await h.session.shutdown()
    }

    @Test("What the owner used, what shows another page now, and the last tab of the window stay, and it is said how many")
    func whatStays() async {
        let w = TabWindow([])
        w.add("https://example.org/a", load: false)
        let h = await browser(["on o1\nclosetabs", "on o2\n" + #"done "ok""#], w)
        w.state.withLock { $0.tabs = []; $0.front = 0 }
        await own(h, w, ["https://example.org/a", "https://example.org/b", "https://example.org/c", "https://example.org/d"])
        await h.session.inside { $0.ownTabs[1].owners = true }
        // c went on to another page by itself.
        w.state.withLock { $0.tabs[2].address = "https://example.org/elsewhere"; $0.tabs[2].title = "Another" }
        // The last one tells no address.
        w.add("", title: "Untold", load: false)
        await h.session.inside { [id = w.front.id] in $0.ownTabs.append(OwnTab(id: id, pid: 4242, addresses: ["https://example.org/e"], title: "Page e", task: nil, reading: false)) }
        _ = await h.run("Close these tabs", timeout: .seconds(20))
        #expect(w.addresses == ["https://example.org/b", "https://example.org/elsewhere", ""])
        #expect(told(h, 1).contains("closed 2 tab(s)") && told(h, 1).contains(Session.ownersTab) && told(h, 1).contains(Session.doubtfulTab))
        await h.session.shutdown()

        let one = TabWindow(["https://example.org/x"])
        let g = await browser(["on o1\nclosetabs", "on o2\n" + #"done "ok""#], one)
        one.state.withLock { $0.tabs = [] }
        await own(g, one, ["https://example.org/a", "https://example.org/b"])
        _ = await g.run("Close these tabs", timeout: .seconds(20))
        #expect(one.addresses.count == 1 && told(g, 1).contains(Session.lastTab))
        await g.session.shutdown()
    }

    @Test("A click in a page of its own makes the tab the owner's; one on the row of tabs does not")
    func theOwnersUse() async {
        let w = TabWindow(["https://example.org/theirs"])
        let h = await browser([], w)
        await own(h, w, ["https://example.org/a"])
        h.ax.elements.append(ElementSummary(id: w.front.id, pid: 4242, role: "AXRadioButton", label: "a", frame: CGRect(x: 110, y: 105, width: 80, height: 30)))
        await h.session.inside { $0.frontPID = 4242 }
        await h.session.noteOwnersUse(PhysicalInputEvent(kind: .mouseDown, location: CGPoint(x: 300, y: 120)))
        #expect(await h.session.ownTabs[0].owners == false)
        await h.session.noteOwnersUse(PhysicalInputEvent(kind: .mouseDown, location: CGPoint(x: 300, y: 400)))
        #expect(await h.session.ownTabs[0].owners)
        #expect(await h.session.ownTabsLine() == nil, "a tab of the owner's is offered for closing")
        await h.session.shutdown()
    }

    @Test("Named tabs and other tasks' tabs stay; a name that fits none closes nothing")
    func allBut() async {
        let w = TabWindow(["https://example.org/theirs"])
        let h = await browser(["on o1\nclosetabs except \"https://example.org/nowhere\"", "on o2\nclosetabs except \"https://example.org/b\"", "on o3\n" + #"done "ok""#], w)
        await own(h, w, ["https://example.org/a", "https://example.org/b", "https://example.org/c"])
        _ = await h.run("Close them but for b", timeout: .seconds(20))
        #expect(told(h, 1).contains("nothing was closed"))
        #expect(w.addresses == ["https://example.org/theirs", "https://example.org/b"])
        await h.session.shutdown()
        func verb(_ l: String) -> Verb? { if case .command(let v) = FCLLineParser.parse(l) { v } else { nil } }
        #expect(verb("closetabs") == .closeTabs(task: nil, except: []) && verb(#"closetabs t3 except "a b""#) == .closeTabs(task: 3, except: ["a b"]))
        #expect(verb("closetabs e4") == nil && verb("closetabs except") == nil)
    }

    @Test("A stop ends the closing")
    func aStop() async {
        let w = TabWindow(["https://example.org/theirs"])
        let h = await browser(["on o1\nclosetabs\n" + #"done "closed""#], w)
        await own(h, w, (0..<40).map { "https://example.org/p\($0)" })
        let session = h.session, ax = h.ax
        await h.input.setOnPerform { a in
            w.act(a)
            ax.url = w.front.address
            if w.state.withLock({ $0.closed.count }) == 3 { Task { await session.stop() } }
        }
        _ = await h.run("Close these tabs", timeout: .seconds(20))
        try? await Task.sleep(for: .milliseconds(300))
        let after = w.addresses.count
        #expect(after > 5)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(w.addresses.count == after)
        await h.session.shutdown()
    }

    @Test("Six pages of a second each load together and are read in much less than six; the window comes back, and the tabs go when the task is done")
    func together() async {
        let pages = (1...6).map { "https://example.org/r\($0)" }
        let w = TabWindow(["https://example.org/start", "https://example.org/theirs"], all: 1)
        let h = await browser(["on o1\nreadpage " + pages.map { "\"\($0)\"" }.joined(separator: " "), "on o2\n" + #"done "read""#], w)
        let from = MonoInstant.now
        let back = Task { await until { h.model.allRequests.count > 1 }; return seconds(from: from, to: .now) }
        #expect(answers(await h.run("Read these", timeout: .seconds(30))) == ["read"])
        #expect(await back.value < 5)
        #expect(told(h, 1).contains("read 6 of 6 page(s)") && told(h, 1).contains("back on the page it started from"))
        #expect(w.opened.count == 6)
        #expect(await until { w.addresses == ["https://example.org/start", "https://example.org/theirs"] }, "\(w.addresses)")
        #expect(w.front.address == "https://example.org/start")
        await h.session.shutdown()
    }

    @Test("A look at a page that still loads is no fault: only a page that never came is recorded")
    func glances() async throws {
        let trace = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "tabs-\(UUID())")
        let file = await trace.fileURL
        defer { try? FileManager.default.removeItem(at: file) }
        let pages = (1...3).map { "https://example.org/r\($0)" }
        let w = TabWindow(["https://example.org/start"], all: 1)
        let h = await browser(["on o1\nreadpage " + pages.map { "\"\($0)\"" }.joined(separator: " "), "on o2\n" + #"done "read""#], w, trace: trace)
        #expect(answers(await h.run("Read these", timeout: .seconds(30))) == ["read"])
        await h.session.shutdown()
        await trace.close()
        let waits = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { $0.contains("\"nav.wait\"") && $0.contains("readpage") }
        #expect(!waits.isEmpty && !waits.contains { $0.contains("\"met\":false") })
    }

    @Test("A page that never loads holds none of the others, and is said for itself")
    func oneNeverLoads() async {
        let w = TabWindow(["https://example.org/start"], takes: ["https://example.org/never": 1000])
        let h = await browser([#"on o1"# + "\n" + #"readpage "https://example.org/never" "https://example.org/a" "https://example.org/b" "https://example.org/c" "https://example.org/d""#,
                               "on o2\n" + #"done "read""#], w)
        _ = await h.run("Read these", timeout: .seconds(30))
        #expect(told(h, 1).contains("read 4 of 5 page(s)") && told(h, 1).contains("still loading"))
        #expect(told(h, 1).contains("back on the page it started from"))
        await h.session.shutdown()
    }

    @Test("A page open in a tab of its own is read there, and stays when the hands opened it; the owner's tab with the address is not used")
    func usedAgain() async {
        let w = TabWindow(["https://example.org/start", "https://example.org/b"])
        let h = await browser(["on o1\n" + #"open url "https://example.org/a""# + "\nlook",
                               "on o2\n" + #"readpage "https://example.org/a" "https://example.org/b""#, "on o3\n" + #"done "read""#], w)
        _ = await h.run("Read a and b", timeout: .seconds(30))
        #expect(w.opened == ["https://example.org/a", "https://example.org/b"], "\(w.opened)")
        #expect(told(h, 2).contains("read 2 of 2 page(s)"), "\(told(h, 2))")
        #expect(await until { w.addresses == ["https://example.org/start", "https://example.org/b", "https://example.org/a"] }, "\(w.addresses)")
        await h.session.shutdown()
    }

    @Test("While the owner works the tabs of a reading stay; after a stop too")
    func notWhileTheOwnerWorks() async {
        let w = TabWindow(["https://example.org/start"])
        let h = await browser(["on o1\n" + #"readpage "https://example.org/a" "https://example.org/b""#, "on o2\n" + #"done "read""#], w, configure: { $0.tidyQuietSeconds = 1 })
        let typing = Task { while !Task.isCancelled { h.user.touch(.scroll, at: CGPoint(x: 1300, y: 800)); try? await Task.sleep(for: .milliseconds(100)) } }
        _ = await h.run("Read these", timeout: .seconds(30))
        try? await Task.sleep(for: .milliseconds(1500))
        #expect(w.addresses.count == 3)
        typing.cancel()
        #expect(await until { w.addresses.count == 1 })
        await h.session.shutdown()

        let v = TabWindow(["https://example.org/start"])
        let g = await browser(["on o1\n" + #"readpage "https://example.org/a" "https://example.org/b""#, "on o2\n" + #"done "read""#], v, configure: { $0.tidyQuietSeconds = 1 })
        g.user.touch(.scroll, at: CGPoint(x: 1300, y: 800))
        _ = await g.run("Read these", timeout: .seconds(30))
        await g.session.stop()
        try? await Task.sleep(for: .milliseconds(1800))
        #expect(v.addresses.count == 3)
        await g.session.shutdown()
    }

    @Test("A site's own page before the one asked for is known by the address it carries")
    func steppedIn() {
        #expect(Session.steppedIn(asked: "https://example.org/find?q=x", shown: "https://check.example.org/ask?next=https%3A%2F%2Fexample.org%2Ffind%3Fq%3Dx"))
        #expect(!Session.steppedIn(asked: "https://example.org/a", shown: "https://example.org/a?from=mail"))
        #expect(!Session.steppedIn(asked: "https://example.org/a", shown: "https://example.org/b"))
    }

    @Test("A move of the pointer while Fasty thinks neither stops it nor makes its step stale; a click does both")
    func thePointer() async {
        for (kind, takes) in [(PhysicalInputKind.mouseMove, false), (.mouseDown, true)] {
            let h = await Harness(scripts: ["on o1\nwait ~600\nclick e2\n" + #"done "bold""#, "on o2\n" + #"done "again""#], configure: { $0.confirmations = .never; $0.resumeAfterIdleSeconds = 0.3 })
            h.ax.busy(700)
            let running = Task { await h.run("Make it bold", timeout: .seconds(20)) }
            #expect(await until { await h.session.runs.values.first?.phase.userInputPauses == true })
            h.user.simulateUser(kind)
            let events = await running.value
            let paused = events.contains { if case .state(.paused, _) = $0 { true } else { false } }
            #expect(paused == takes, "\(kind)")
            #expect(answers(events) == [takes ? "again" : "bold"], "\(kind)")
            await h.session.shutdown()
        }
    }

    @Test("A step that needs the pointer waits until the owner's is still; a move while the step uses it takes over")
    func thePointerIsStill() async {
        let h = await Harness(scripts: ["on o1\nclick 240,272\n" + #"done "bold""#], configure: { $0.confirmations = .never })
        let session = h.session
        let moving = Task {
            for _ in 0..<12 {
                h.user.simulateUser(.mouseMove)
                try? await Task.sleep(for: .milliseconds(100))
            }
            return MonoInstant.now
        }
        let posted = Mutex<MonoInstant?>(nil)
        await h.input.setOnPerform { a in if case .click = a { posted.withLock { $0 = .now } } }
        _ = await h.run("Make it bold", timeout: .seconds(20))
        let still = await moving.value
        if let p = posted.withLock({ $0 }) { #expect(p > still.advanced(by: .milliseconds(250))) } else { Issue.record("the step was not done") }
        await session.shutdown()

        #expect(Session.usesPointer(.click(.point(.zero), button: .left, count: 1)) && !Session.usesPointer(.click(.element(ElementID(1), center: nil), button: .left, count: 1)))
        #expect(!Session.usesPointer(.key([])))
        let g = await Harness(scripts: ["on o1\nclick 240,272\n" + #"done "bold""#, "on o2\n" + #"done "again""#], configure: { $0.confirmations = .never; $0.resumeAfterIdleSeconds = 0.3 })
        await g.input.holdAtDispatch { if case .click = $0 { true } else { false } }
        let running = Task { await g.run("Make it bold", timeout: .seconds(20)) }
        #expect(await until { await g.input.holding })
        g.user.simulateUser(.mouseMove)
        #expect(await until { await g.session.runs.values.first?.interrupt != nil })
        await g.input.releaseHeld()
        _ = await running.value
        await g.session.shutdown()
    }
}

@Suite("A question follows the newest words", .serialized)
struct NewestWordsTests {
    private func planned(_ h: Harness) async -> TaskRun {
        await h.session.inside { s in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Draw the diagram")), let t = s.tasks[id] else { fatalError("not added") }
            let run = s.admit(t)
            s.setStatus(id, .running)
            s.markRunning(run)
            let th = Thinker(lane: Lane.plan.of(id))
            th.planned = true
            th.plannedWords = Session.ownerWords(t)
            run.thinker = th
            return run
        }
    }

    @Test("Made before newer words it waits for the plan made for them: settled there it is dropped, still open it is asked, and with no plan to come it is asked")
    func theNewestWords() async {
        for (again, want) in [("", nil), ("Which one?", "Which one?")] as [(String, String?)] {
            let h = await Harness(scripts: [])
            let run = await planned(h)
            let old = await h.session.inside { s in Session.ownerWords(s.tasks[run.id]!) }
            await h.session.inside { s in s.tasks.update(run.id) { $0.amendments.append(Amendment(text: "the blue one", authority: .strong, kind: .adds)) } }
            await h.session.take(run, .read, question: "Which colour?", words: old)
            #expect(await h.session.deliverPlan(run).question == nil, "a question the words may have answered is asked")
            // The plan for the newer words comes.
            await h.session.inside { s in run.thinker?.plannedWords = Session.ownerWords(s.tasks[run.id]!) }
            await h.session.take(run, .replan, question: again)
            #expect(await h.session.deliverPlan(run).question == want)
            #expect(run.thinker?.asking == nil)
            await h.session.shutdown()
        }
        let h = await Harness(scripts: [])
        let run = await planned(h)
        let old = await h.session.inside { s in Session.ownerWords(s.tasks[run.id]!) }
        await h.session.inside { s in s.tasks.update(run.id) { $0.amendments.append(Amendment(text: "the blue one", authority: .strong, kind: .adds)) } }
        await h.session.take(run, .read, question: "Which colour?", words: old)
        run.thinker?.stopped = true
        #expect(await h.session.deliverPlan(run).question == "Which colour?", "with no plan to come it is lost")
        await h.session.shutdown()
    }

    @Test("The judge's yes on both parts of one speech counts for the first; a no does not")
    func oneSpeech() async {
        let ctx = GateContext(mode: .open, speaker: .me)
        func heard(_ t: String) -> Utterance { Utterance(text: t, source: .handsFree) }
        let yes = CountingModel(.yes)
        var gate = Gate(classifier: yes)
        await gate.askAtPause(heard("find the quarterly numbers and put them in a table"), context: ctx)
        let d = await gate.decide(heard("find the quarterly numbers"), context: ctx)
        #expect(d.kind == .task && d.atPause?.hit == true)
        let no = CountingModel(.no)
        gate = Gate(classifier: no)
        await gate.askAtPause(heard("I think the quarterly numbers should go in a table"), context: ctx)
        _ = await gate.decide(heard("I think the quarterly numbers"), context: ctx)
        #expect(no.calls.withLock { $0 } == 2)
    }
}
