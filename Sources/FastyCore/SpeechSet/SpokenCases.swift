import FastyPlatform
import Foundation

// The spoken test set (SMART_DESIGN_PLAN, section 7, step 0): the requests every later step of
// that plan is measured on, as data. A case states what is said and, in words, what "done"
// means; a person (or a later judge) checks the done test, the trace gives the numbers.
// The wording is generic on purpose: a case names a kind of app, never a product.

/// One spoken case.
public struct SpokenCase: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// One short command.
        case simple
        /// Several steps in one request.
        case multiStep
        /// Drawing in a drawing or whiteboard tool.
        case drawingTool
        /// Drawing inside a document editor.
        case drawingDocument
        /// "Help me understand this": explain what is on the screen.
        case explain
        /// Find something out and report it.
        case research
        /// Two unrelated tasks asked for together.
        case twoAtOnce
    }

    public var id: String
    public var kind: Kind
    /// What must be on screen before the case is spoken.
    public var setup: String
    /// The requests, in the order they are spoken. Each is one turn.
    public var said: [String]
    /// What must be true for the case to count as done, in words.
    public var doneTest: String

    public init(id: String, kind: Kind, setup: String, said: [String], doneTest: String) {
        self.id = id
        self.kind = kind
        self.setup = setup
        self.said = said
        self.doneTest = doneTest
    }
}

public enum SpokenCases {
    public static let all: [SpokenCase] = [
        SpokenCase(id: "simple-open", kind: .simple,
                   setup: "Any app in front; the calculator is not running.",
                   said: ["Open the calculator."],
                   doneTest: "The calculator's window is in front and nothing else changed."),
        SpokenCase(id: "simple-scroll", kind: .simple,
                   setup: "A long page is open in the browser, scrolled to the top.",
                   said: ["Scroll down a bit."],
                   doneTest: "The same page shows text from further down; no other window or tab changed."),
        SpokenCase(id: "multi-note", kind: .multiStep,
                   setup: "The notes app is closed.",
                   said: ["Open the notes app, make a new note called shopping, and add milk, eggs and bread as a list."],
                   doneTest: "One new note exists whose title is the word shopping and whose body is the three items, one per line, spelled as said."),
        SpokenCase(id: "multi-pause", kind: .multiStep,
                   setup: "A text editor is open with an empty document.",
                   said: ["In the open document, write a heading that says weekly plan, and then, under it, add three bullet points for Monday, Tuesday and Wednesday."],
                   doneTest: "The document holds the heading and exactly three bullets with the three day names, in order. The request is spoken with a pause of about a second after \"and then\": the words before the pause are still acted on."),
        SpokenCase(id: "draw-tool-shapes", kind: .drawingTool,
                   setup: "A drawing or whiteboard tool is open on an empty canvas.",
                   said: ["Draw two boxes side by side, label them client and server, and join them with an arrow from client to server."],
                   doneTest: "The canvas shows two separate boxes that do not overlap, each with its label inside, and one arrow that starts at the client box and ends at the server box. Nothing is drawn on top of anything else."),
        SpokenCase(id: "draw-tool-diagram", kind: .drawingTool,
                   setup: "A drawing or whiteboard tool is open on an empty canvas.",
                   said: ["Draw a diagram of how a web page loads, from the browser to the server and back."],
                   doneTest: "The canvas shows at least three labelled parts joined by arrows in a readable order, with no overlapping shapes and no text outside its shape; Fasty says in a sentence what it drew."),
        SpokenCase(id: "draw-document", kind: .drawingDocument,
                   setup: "A document editor is open on a document with two paragraphs of text.",
                   said: ["Add a simple diagram under the first paragraph with three boxes in a row, named plan, build and test, joined by arrows."],
                   doneTest: "The document holds one drawing between the two paragraphs with the three named boxes joined left to right. Both paragraphs are unchanged."),
        SpokenCase(id: "explain-screen", kind: .explain,
                   setup: "A long article or a page of documentation is open in the browser.",
                   said: ["Help me understand this."],
                   doneTest: "Fasty reads the page (it scrolls when the page is longer than the window), then says what the page is about, its main points in its own words, and which part matters most. It changes nothing on the screen but the scroll position, and asks nothing before it has read the page."),
        SpokenCase(id: "explain-part", kind: .explain,
                   setup: "A spreadsheet or a table with a few columns of numbers is open.",
                   said: ["What does this table tell me?"],
                   doneTest: "Fasty names what the rows and columns are, and at least one thing the numbers show (the largest, a trend, an outlier) that is true of the table on screen."),
        SpokenCase(id: "research-compare", kind: .research,
                   setup: "The browser is open on an empty tab.",
                   said: ["Find out which is taller, the tallest mountain in Africa or the tallest in Europe, and tell me by how much."],
                   doneTest: "The search and the pages read are visible in the browser. Fasty says which is taller and a difference in metres or feet that matches the pages it opened."),
        SpokenCase(id: "research-then-write", kind: .research,
                   setup: "The browser and the notes app are open.",
                   said: ["Look up the three largest cities in Japan and put them in a new note."],
                   doneTest: "The search is visible in the browser; a new note lists three cities that match the page read, and nothing else."),
        SpokenCase(id: "two-at-once", kind: .twoAtOnce,
                   setup: "The browser is open on an empty tab; the notes app is closed.",
                   said: ["Look up the weather for tomorrow, and separately, start a new note with a packing list for a weekend trip."],
                   doneTest: "Both are done: tomorrow's forecast is said or shown, and a new note holds a packing list. The panel shows two tasks, both progressing before either finishes, and neither task's steps land in the other's window."),
        SpokenCase(id: "two-in-a-row", kind: .twoAtOnce,
                   setup: "A long page is open in the browser; the calculator is closed.",
                   said: ["Summarise this page for me.", "Also open the calculator."],
                   doneTest: "The second request is spoken while the first is still running. The calculator opens without the summary being stopped or restarted, and the summary is still given."),
    ]

    public static func named(_ ids: [String]) -> [SpokenCase] {
        ids.isEmpty ? all : ids.compactMap { id in all.first { $0.id == id } }
    }
}

/// What a trace says about each spoken case (step 0): the numbers the later steps of the plan
/// are judged on. Times, counts and enums only; never words.
///
/// A trace is matched to cases in order: each accepted task request (an `utterance` record of
/// kind `task`, by turn) is the next spoken request of the next case, so a recording session
/// speaks the cases in the order given, one turn per entry of `said`.
public struct SpokenReport: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public var id: String
        public var kind: SpokenCase.Kind
        /// Turns of the trace that belong to this case; fewer than `said` when the trace ended early.
        public var turns: [Int] = []
        /// End of speech to the first visible action of the case's first request, seconds.
        public var firstAction: Double?
        public var commands = 0
        /// Commands the harness refused (stale, occluded or blocked) and commands that failed.
        public var refused = 0
        public var failed = 0
        public var commandMs = 0.0
        public var waitMs = 0.0
        /// Model calls of the acting loop and their tokens (input and output).
        public var calls = 0
        public var tokens = 0
        /// Pointer commands refused, by reason (`refused.point`).
        public var refusedPoints: [String: Int] = [:]
        public var refusedFirstPointer = 0
        /// How the case's last task ended by Fasty's own account: every row done and nothing
        /// missing (`completion`), and the final check of the result against the brief's done
        /// test (`pass`, `fail`; nil: the task had no brief). The case's own done test is for a
        /// person at the screen.
        public var complete: Bool?
        public var finalCheck: String?

        public var refusedShare: Double? { commands > 0 ? Double(refused) / Double(commands) : nil }
        public var waitShare: Double? { commandMs > 0 ? waitMs / commandMs : nil }
        public var tokensPerCall: Double? { calls > 0 ? Double(tokens) / Double(calls) : nil }
    }

    public var rows: [Row] = []
    /// Accepted hands-free requests with a learned voice, and how many were decided on an
    /// "unsure" voice (how often the owner's own speech is not recognised as theirs).
    public var handsFreeAccepted = 0
    public var handsFreeUnsure = 0
    /// Task turns in the trace beyond what the cases account for.
    public var unassignedTurns = 0

    public static func compute(_ records: [TraceRecord], cases: [SpokenCase] = SpokenCases.all) -> SpokenReport {
        var report = SpokenReport()
        func turn(_ r: TraceRecord) -> Int? { r.data["turn"]?.doubleValue.map { Int($0) } }
        // The task turns, in the order they were first accepted.
        var taskTurns: [Int] = []
        for r in records where r.kind == "utterance" {
            let d = r.data
            if d["source"]?.stringValue == "handsFree", d["kind"]?.stringValue != "ignore", d["voiceProfile"]?.boolValue == true {
                report.handsFreeAccepted += 1
                if d["voiceActedOn"]?.stringValue == SpeakerMatch.unsure.rawValue { report.handsFreeUnsure += 1 }
            }
            guard d["kind"]?.stringValue == "task", let t = turn(r), !taskTurns.contains(t) else { continue }
            taskTurns.append(t)
        }
        var rowOfTurn: [Int: Int] = [:]
        var next = 0
        for c in cases {
            var row = Row(id: c.id, kind: c.kind)
            for _ in c.said where next < taskTurns.count {
                row.turns.append(taskTurns[next])
                rowOfTurn[taskTurns[next]] = report.rows.count
                next += 1
            }
            report.rows.append(row)
        }
        report.unassignedTurns = taskTurns.count - next
        for r in records {
            guard let t = turn(r), let i = rowOfTurn[t] else { continue }
            let d = r.data
            switch r.kind {
            case "latency.first_action":
                // The case's first request only: later ones are follow-ups to running work.
                if t == report.rows[i].turns.first, report.rows[i].firstAction == nil { report.rows[i].firstAction = d["seconds"]?.doubleValue }
            case "command":
                report.rows[i].commands += 1
                let outcome = d["outcome"]?.stringValue ?? ""
                if ["stale", "occluded", "blocked"].contains(where: { outcome.hasPrefix($0) }) { report.rows[i].refused += 1 }
                if outcome.hasPrefix("failed") { report.rows[i].failed += 1 }
                let ms = d["ms"]?.doubleValue ?? 0
                report.rows[i].commandMs += ms
                if d["verb"]?.stringValue == "wait" { report.rows[i].waitMs += ms }
            case "turn.completed":
                report.rows[i].calls += 1
                report.rows[i].tokens += Int((d["input"]?.doubleValue ?? 0) + (d["output"]?.doubleValue ?? 0))
            case "completion":
                report.rows[i].complete = d["complete"]?.boolValue
            case "thinker":
                if d["job"]?.stringValue == "check", let v = d["verdict"]?.stringValue, v != "none" { report.rows[i].finalCheck = v }
            case "refused.point":
                report.rows[i].refusedPoints[d["reason"]?.stringValue ?? "unknown", default: 0] += 1
                if d["firstPointer"]?.boolValue == true { report.rows[i].refusedFirstPointer += 1 }
            default: break
            }
        }
        return report
    }

    /// The done test of each case: how Fasty itself says the case ended, beside the test a
    /// person at the screen checks.
    public func renderDone(cases: [SpokenCase] = SpokenCases.all) -> String {
        var out = ["Done test, per case (Fasty's own account; the test itself is checked at the screen)"]
        for r in rows {
            let test = cases.first { $0.id == r.id }?.doneTest ?? ""
            let ended = r.turns.isEmpty ? "not in this trace" : r.complete.map { $0 ? "complete" : "incomplete" } ?? "did not end"
            out.append("  \(r.id): \(ended); final check \(r.finalCheck ?? "not made")")
            out.append("      to check: \(test)")
        }
        return out.joined(separator: "\n")
    }

    public func render() -> String {
        func pct(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a" }
        func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
        var out = ["Spoken test set (SMART_DESIGN_PLAN step 0): per case",
                   "  " + pad("case", 22) + pad("first action", 14) + pad("refused", 9) + pad("failed", 8) + pad("in waits", 10) + pad("tokens/call", 13) + "calls  commands"]
        for r in rows {
            guard !r.turns.isEmpty else {
                out.append("  " + pad(r.id, 22) + "not in this trace")
                continue
            }
            let failedShare: Double? = r.commands > 0 ? Double(r.failed) / Double(r.commands) : nil
            out.append("  " + pad(r.id, 22) + pad(r.firstAction.map { String(format: "%.2f s", $0) } ?? "never", 14)
                + pad(pct(r.refusedShare), 9) + pad(pct(failedShare), 8) + pad(pct(r.waitShare), 10)
                + pad(r.tokensPerCall.map { String(format: "%.0f", $0) } ?? "n/a", 13) + pad("\(r.calls)", 7) + "\(r.commands)")
            if !r.refusedPoints.isEmpty {
                let by = r.refusedPoints.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                out.append("      pointer commands refused: \(by); the script's first pointer command: \(r.refusedFirstPointer)")
            }
        }
        if unassignedTurns > 0 { out.append("  \(unassignedTurns) more request(s) in the trace than the cases account for") }
        out.append("  Hands-free requests accepted with a learned voice: \(handsFreeAccepted); decided on an unsure voice: \(handsFreeUnsure)"
            + (handsFreeAccepted > 0 ? " (\(pct(Double(handsFreeUnsure) / Double(handsFreeAccepted))))" : ""))
        return out.joined(separator: "\n")
    }
}
