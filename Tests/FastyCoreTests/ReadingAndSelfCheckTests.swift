import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyPlatform

// SECOND_RUN_PLAN 3.D and 3.G: reading as one operation over a list, the checks Fasty keeps on
// its own signals, and the health report of a trace.

@Suite("Reading as one operation")
struct ReadingManyTests {
    func verb(_ line: String) -> Verb? {
        if case .command(let v) = FCLLineParser.parse(line) { return v }
        return nil
    }

    @Test("readpage names links, addresses, or a piece of a page that was read")
    func theGrammar() {
        if case .readPage(let t)? = verb(#"readpage e12 e15 "https://example.org/a""#) {
            #expect(t == [.link(ElementID(12)), .link(ElementID(15)), .address("https://example.org/a")])
        } else {
            Issue.record("several targets")
        }
        if case .readPage(let t)? = verb("readpage https://example.org/b") { #expect(t == [.address("https://example.org/b")]) } else { Issue.record("a bare address") }
        if case .readPiece(page: 2, piece: 3)? = verb("readpage p2 3") {} else { Issue.record("a piece of page 2") }
        #expect(verb("readpage p0 1") == nil && verb("readpage 0") == nil && verb("readpage somewhere") == nil)
        let many = (1...(FCLLineParser.maxReadTargets + 1)).map { "e\($0)" }.joined(separator: " ")
        #expect(verb("readpage " + many) == nil, "more targets than one reading takes")
        #expect(Verb.readPage([.link(ElementID(7)), .address("https://example.org")]).elementTargets == [ElementID(7)])
    }

    @Test("Only web addresses are opened; the same page is known by its address")
    func addresses() {
        #expect(Session.webAddress("example.org/a") == "https://example.org/a")
        #expect(Session.webAddress("http://127.0.0.1:8000/x.html") == "http://127.0.0.1:8000/x.html")
        for no in ["", "file:///etc/hosts", "mailto:a@example.org", "javascript:alert(1)", "two words"] { #expect(Session.webAddress(no) == nil, "\(no)") }
        #expect(Session.samePage("https://Example.org/a/", "https://example.org/a#part"))
        #expect(!Session.samePage("https://example.org/a", "https://example.org/b"))
        #expect(!Session.samePage(nil, nil))
    }

    func attempt(_ name: String, _ text: String?) -> Session.PageAttempt {
        var a = Session.PageAttempt(asked: name, address: "https://example.org/" + name)
        if let text {
            a.page = PageRead(title: name, url: a.address, host: "example.org", app: "Browser", pieces: PageRead.pieces(of: text))
        } else {
            a.failed("still loading", "still loading: it has no text to read yet")
        }
        return a
    }

    @Test("The pages go to the planner together, each under its number; one job's room is shared, and a page not read is listed with why")
    func material() {
        let long = String(repeating: "A long line of the first page. ", count: 800)
        let m = Session.readMaterial([attempt("one", long), attempt("two", "A short second page."), attempt("three", nil)], room: 6000)
        #expect(m.contains("=== page 1 of 3") && m.contains("=== page 2 of 3") && m.contains("=== page 3 of 3"))
        #expect(m.contains("A short second page."))
        #expect(m.contains("not read: still loading"))
        #expect(m.contains("the rest of this page is not shown") || m.count < 7500)
        #expect(m.count < 8000, "the reading holds to the room of one job")
        let list = Session.readList([attempt("one", "Text."), attempt("three", nil)])
        #expect(list.contains("page 1") && list.contains("read,") && list.contains("page 2") && list.contains("not read: still loading"))
    }

    @Test("The planner's findings name the page each came from")
    func findingsByPage() throws {
        let reply = #"{"brief":{"goal":"","role":"","deliverable":"","done_test":""},"rows":[],"withdraw":[],"order":[],"# +
            #""findings":[{"page":1,"facts":["The first says one thing."],"quotes":[]},{"page":3,"facts":["The third says another."],"quotes":["its words"]},"# +
            #"{"page":2,"facts":[],"quotes":[]}],"verdict":"none","missing":"","say":"","question":""}"#
        let r = try #require(ThinkerReply.parse(reply))
        #expect(r.findings.map(\.page) == [1, 3], "a page with nothing found is not a finding")
        #expect(r.findings[1].quotes == ["its words"])
    }

    /// A browser for the fakes: an opened address comes to the front as a new tab, and the
    /// "previous tab" key goes one tab back.
    final class Tabs: Sendable {
        let state = Mutex((tabs: ["https://example.org/results"], front: 0))
        let texts: [String: String]
        init(_ texts: [String: String]) { self.texts = texts }
        var front: String { state.withLock { $0.tabs[$0.front] } }
        var count: Int { state.withLock { $0.tabs.count } }
        func act(_ a: PlatformAction) {
            switch a {
            case .open(.url, let address, _), .openURL(let address, _, _):
                state.withLock { $0.tabs.append(address); $0.front = $0.tabs.count - 1 }
            case .key(let chords):
                for c in chords where c.key == "tab" && c.modifiers.contains(.control) && c.modifiers.contains(.shift) {
                    state.withLock { $0.front = max(0, $0.front - 1) }
                }
            default: break
            }
        }
        func page() -> PageState? {
            let address = front
            guard let text = texts[address] else { return PageState(url: address, title: address, loading: true, characters: 0, nodes: 2, digest: 0) }
            return PageState(url: address, title: address, loading: false, characters: text.count, nodes: 20, digest: text.hashValue)
        }
    }

    @Test("Several pages are read in tabs of the task's window in one command, one that will not load is said for itself, and the window comes back to where it started")
    func severalPages() async throws {
        let trace = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "reading-\(UUID())")
        let c = await Conversation(scripts: ["on o1\n" + #"readpage e2 "https://example.org/b" "https://example.org/slow""#, "on o2\n" + #"done "read them""#],
                                   configure: { $0.confirmations = .never }, trace: trace)
        let tabs = Tabs(["https://example.org/results": "Results: two links.", "https://example.org/a": "The first article says the tide is high at noon.",
                         "https://example.org/b": "The second article says the ferry sails at seven."])
        c.ax.url = "https://example.org/results"
        c.ax.links[ElementID(2)] = "https://example.org/a"
        let ax = c.ax
        ax.pages[4242] = tabs.texts[tabs.front]
        ax.onPageState = { _ in tabs.page() }
        await c.input.setOnPerform { a in
            tabs.act(a)
            ax.url = tabs.front
            ax.pages[4242] = tabs.texts[tabs.front] ?? ""
        }
        await c.session.submit("Read the two results and the slow one", source: .typed)
        #expect(await c.until(.seconds(30)) { answers($0) == ["read them"] })
        let out = c.toolOutputs(request: 1)
        #expect(out.contains("page 1") && out.contains("page 2") && out.contains("page 3"))
        #expect(out.contains("still loading"), "the page that did not load is reported for itself")
        #expect(out.contains("back on the page it started from"))
        #expect(tabs.count == 4 && tabs.front == "https://example.org/results", "three tabs opened, left open, and the first one is in front")
        let opened = await c.input.actions.filter { if case .openURL = $0 { return true } else if case .open(.url, _, _) = $0 { return true } else { return false } }
        #expect(opened.count == 3)
        let run = try #require(await c.session.runs.values.first)
        #expect(run.pagesRead.count == 3 && run.pagesRead[0] != nil && run.pagesRead[1] != nil && run.pagesRead[2] == nil)
        await c.session.shutdown()
        let records = (try? TraceReader.read(await trace.fileURL)) ?? []
        let many = try #require(records.first { $0.kind == "read.many" })
        #expect(many.data["asked"]?.intValue == 3 && many.data["read"]?.intValue == 2 && many.data["returned"]?.boolValue == true)
        #expect(many.data["perPage"]?.arrayValue?.count == 3)
        #expect(many.data["perPage"]?.arrayValue?.last?["why"]?.stringValue == "still loading")
        #expect(records.last?.kind == "session.end", "a session that ended in order says so last")
    }
}

@Suite("The checks Fasty keeps on its own signals")
struct SelfCheckTests {
    @Test("Each of the four things Fasty must know has a check")
    func everyTruthIsChecked() {
        for t in SelfCheck.Truth.allCases { #expect(SelfCheck.Check.allCases.contains { $0.truth == t }, "\(t)") }
    }

    @Test("A fault is recorded once for each cause in each task, with what locates it")
    func oncePerCause() throws {
        var s = SelfCheck()
        _ = s.observe("instruction", ["task": "T1"])
        let miss: JSONValue = ["met": false, "why": "still loading", "what": "open url", "ms": 6000]
        let first = s.observe("nav.wait", miss)
        #expect(first.count == 1 && first[0].check == .navigation && first[0].task == "T1")
        #expect(first[0].record["truth"]?.stringValue == "screen" && first[0].record["ms"]?.doubleValue == 6000)
        #expect(s.observe("nav.wait", miss).isEmpty, "the same cause again in the same task")
        _ = s.observe("instruction", ["task": "T2"])
        #expect(s.observe("nav.wait", miss).count == 1, "another task")
        #expect(s.observe("nav.wait", ["met": false, "why": "interrupted", "what": "open url"]).isEmpty, "a wait the user ended is not a fault")
        #expect(s.observe("nav.wait", ["met": true, "what": "open url"]).isEmpty)
        #expect(s.count == 2)
    }

    @Test("The same target refused twice, by the click's check or by any other, is a fault")
    func refusedAgain() {
        var s = SelfCheck()
        #expect(s.observe("refused.point", ["task": "T1", "n": 1, "at": "300,200", "reason": "moved"]).isEmpty)
        let f = s.observe("refused.point", ["task": "T1", "n": 2, "at": "300,200", "reason": "moved"])
        #expect(f.first?.check == .refusedAgain && f.first?.record["at"]?.stringValue == "300,200")
        let stale: JSONValue = ["task": "T1", "line": "press e9", "verb": "press", "outcome": "stale: the window changed"]
        #expect(s.observe("command", stale).isEmpty)
        #expect(s.observe("command", stale).first?.check == .refusedAgain)
        #expect(s.observe("command", ["task": "T1", "line": "press e3", "verb": "press", "outcome": "ok"]).isEmpty)
    }

    @Test("A call that fails more than twice in a row is a fault; a success between starts the count again")
    func callsFailing() {
        var s = SelfCheck()
        let no: JSONValue = ["ms": 900, "got": false, "why": "timed out"]
        #expect(s.observe("transcript.asked", no).isEmpty && s.observe("transcript.asked", no).isEmpty)
        #expect(s.observe("transcript.asked", ["ms": 300, "got": true]).isEmpty)
        #expect(s.observe("transcript.asked", no).isEmpty && s.observe("transcript.asked", no).isEmpty)
        let f = s.observe("transcript.asked", no)
        #expect(f.first?.check == .transcriptCall && f.first?.record["reason"]?.stringValue == "timed out" && f.first?.check.truth == .hearing)
        #expect(s.observe("transcript.asked", ["got": false, "why": "not asked"]).isEmpty, "a call that was not made did not fail")
        for kind in [("gate.model", SelfCheck.Check.gateCall), ("error", .handsCall), ("thinker.failed", .plannerCall)] {
            var found: [SelfCheck.Fault] = []
            for _ in 0...SelfCheck.failuresInARow { found += s.observe(kind.0, ["line": "no answer", "message": "no answer", "error": "no answer"]) }
            #expect(found.map(\.check) == [kind.1], "\(kind.0)")
        }
    }

    @Test("A status for a row that is not in the list is a fault, from the hands or from the planner")
    func ledgerRows() {
        var s = SelfCheck()
        let f = s.observe("row.missing", ["task": "T1", "row": 7, "by": "hands", "verb": "tick", "rows": 3])
        #expect(f.first?.check == .ledgerRow && f.first?.check.truth == .task && f.first?.record["row"]?.intValue == 7)
        #expect(s.observe("row.missing", ["task": "T1", "row": 7, "by": "planner", "rows": 3]).count == 1)
        #expect(s.observe("row.missing", ["task": "T1", "row": 7, "by": "hands", "verb": "tick", "rows": 3]).isEmpty)
    }

    @Test("A detector's own line is one cause whatever numbers it carries")
    func signalLines() {
        var s = SelfCheck()
        #expect(s.raiseSignal("wait ran to its limit of 2500 ms with 14 events")?.check == .screenSignal)
        #expect(s.raiseSignal("wait ran to its limit of 2500 ms with 31 events") == nil)
        #expect(s.raise(.memoryRenewals, cause: "renewed twice", task: "T1", what: "renewed twice") != nil)
        #expect(s.raise(.memoryRenewals, cause: "renewed twice", task: "T1", what: "renewed twice") == nil)
    }

    @Test("A status for a row that is not there reaches the trace as a fault, and the command still fails with its reason")
    func aMissingRowInASession() async throws {
        let trace = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "selfcheck-\(UUID())")
        let c = await Conversation(scripts: ["on o1\ntick 9 \"done\"", "on o2\n" + #"done "ok""#], configure: { $0.confirmations = .never }, trace: trace)
        await c.session.submit("Press the Bold button", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        await c.session.shutdown()
        let records = (try? TraceReader.read(await trace.fileURL)) ?? []
        #expect(records.contains { $0.kind == "row.missing" && $0.data["row"]?.intValue == 9 })
        let faults = records.filter { $0.kind == "signal.fault" && $0.data["check"]?.stringValue == SelfCheck.Check.ledgerRow.rawValue }
        #expect(faults.count == 1)
    }
}

@Suite("The health report of a trace")
struct HealthReportTests {
    func record(_ t: Double, _ kind: String, _ data: JSONValue) -> TraceRecord { TraceRecord(t: t, kind: kind, data: data) }

    var healthy: [TraceRecord] {
        [
            record(1, "instruction", ["task": "T1", "source": "typed", "text": "private words of the request"]),
            record(2, "turn.completed", ["task": "T1", "input": 1000, "cached": 800, "output": 50]),
            record(2.5, "command", ["task": "T1", "verb": "click", "line": "click e2", "outcome": "ok", "posted": true, "ms": 400, "startedAt": .number(2.2)]),
            record(3, "nav.wait", ["task": "T1", "met": true, "ms": 700, "what": "open url"]),
            record(4, "read.many", ["task": "T1", "asked": 2, "read": 2, "ms": 3000, "tabs": true, "returned": true,
                                    "perPage": [["ms": 1400, "chars": 5000], ["ms": 1600, "chars": 7000]]]),
            record(5, "task", ["task": "T1", "event": "done", "status": "done"]),
            record(6, "session.end", ["tasks": 1, "faults": 0]),
        ]
    }

    @Test("A clean run is healthy, and the report holds times and counts, never words that were said or read")
    func clean() {
        let h = HealthReport(healthy)
        #expect(h.problems.isEmpty && h.endedInOrder)
        #expect(h.tasks.count == 1 && h.tasks[0].status == "done" && h.tasks[0].handsCalls == 1)
        #expect(abs((h.tasks[0].firstActionSeconds ?? 0) - 1.2) < 0.001)
        #expect(h.readings.first?.pages.count == 2 && h.navWaits == [700])
        let text = h.lines.joined(separator: "\n")
        #expect(text.contains("HEALTHY") && text.contains("80 %"))
        #expect(!text.contains("private words") && !h.json.canonicalString().contains("private words"))
    }

    @Test("An abrupt end, a fault, a task that did not end done, time lost in wait and a page that never loaded each fail the run")
    func notClean() {
        var t = healthy
        t.removeLast()
        t[5] = record(5, "task", ["task": "T1", "event": "incomplete", "status": "incomplete"])
        t.append(record(5.2, "signal.fault", ["check": "screen.navigation", "what": "a page did not become ready"]))
        t.append(record(5.4, "command", ["task": "T1", "verb": "wait", "line": "wait", "outcome": "ok", "posted": false, "ms": 2500]))
        t.append(record(5.6, "nav.wait", ["task": "T1", "met": false, "why": "still loading", "ms": 6000]))
        t.append(record(5.8, "audio.thread", ["stream": "mic", "stackBytes": 524288, "deepestBytes": 400000, "dropped": 2, "threads": 1]))
        let h = HealthReport(t)
        #expect(!h.endedInOrder)
        for part in ["ended abruptly", "1 fault(s)", "did not end done", "of command time", "did not become ready", "dropped 2", "of its stack"] {
            #expect(h.problems.contains { $0.contains(part) }, "\(part)")
        }
        #expect(h.lines.last { $0.hasPrefix("NOT HEALTHY") } != nil)
    }
}
