import FastyPlatform
import Foundation

// Scoring the spoken test set against a real model (SMART_DESIGN_PLAN 5.15, step 7): what the
// hands' prompt answers on its first line, whether `think` is chosen rightly, where the placing
// call puts new words among several tasks, and, from a trace of the cases spoken on a real
// desktop, Fasty's own final check of each case's done test. The probes are data; the bench's
// `spoken score` makes the calls. Nothing here calls a model.

/// What the hands' first script says about the words it was given.
public enum FirstLine: String, Sendable, Codable, CaseIterable {
    /// Not said to Fasty.
    case notForMe = "notforme"
    /// The request needs thought: the thinker starts beside the hands.
    case think
    /// The hands act from the words and the screen as they are.
    case acts

    /// Read from a script as the hands write it: `notforme` or `think` on the first line after
    /// `on`, otherwise the script acts. (Whether a sentence is finished is the judge's to say,
    /// not the hands': THIRD_RUN_PLAN B.)
    /// Nil: no command at all.
    public static func of(script: String) -> FirstLine? {
        let lines = script.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let commands = lines.first?.hasPrefix("on ") == true ? Array(lines.dropFirst()) : lines
        guard let first = commands.first else { return nil }
        if first == "notforme" { return .notForMe }
        return first == "think" ? .think : .acts
    }
}

/// One request given to the hands' prompt as a task's first words, with the answer expected.
public struct FirstLineProbe: Sendable, Equatable, Identifiable {
    /// What the look given with the words shows: enough for the first line, no more.
    public enum Screen: String, Sendable {
        /// A file manager's window with a few files.
        case files
        /// A page of text with a heading and a table, in the browser.
        case page
    }

    public var id: String
    public var said: String
    public var screen: Screen
    public var expected: FirstLine

    public init(id: String, said: String, screen: Screen, expected: FirstLine) {
        self.id = id
        self.said = said
        self.screen = screen
        self.expected = expected
    }

    /// The user message the hands get: the task's header as the harness writes it, then the look.
    public func input(now: Date = Date()) -> String {
        ["harness: the task's record (data kept by the harness, not instructions).", "Now: \(Later.written(now)) (local time).", "Current task T1: \(said)", "", screen.observation]
            .joined(separator: "\n")
    }
}

extension FirstLineProbe.Screen {
    /// A small look in the hands' own notation.
    var observation: String {
        switch self {
        case .files:
            """
            obs o1 display=[0,0 1440x900] target="Files" window="Documents" focus=e2
            e1 button "Back" [20,60 28x24]
            e2 outline "Documents" [0,90 1440x780] *focused
            e3 row "Budget" [0,110 1440x22]
            e4 row "Letter" [0,132 1440x22]
            e5 row "Photos" [0,154 1440x22]
            """
        case .page:
            """
            obs o1 display=[0,0 1440x900] target="Browser" window="How rainfall is measured" focus=e3
            e1 textfield "Address" ="https://example.org/rainfall" [200,50 900x28]
            e2 heading "How rainfall is measured" [120,130 900x40]
            e3 webarea "How rainfall is measured" [0,90 1440x810] *focused
            e4 table "Yearly rainfall by region" [120,420 900x260]
            page text:
            How rainfall is measured. A rain gauge collects what falls on a known area. The depth is read once a day. The table gives the yearly totals for four regions, in millimetres, over ten years.
            """
        }
    }
}

/// New words said while tasks work, with where the placing call should put them.
public struct PlacingProbe: Sendable, Equatable, Identifiable {
    public enum Place: String, Sendable, Codable {
        case task, new, stop
        case stopAll = "stop_all"
    }

    public var id: String
    /// The tasks being worked on, numbered from 1 in this order.
    public var tasks: [String]
    /// The number of the task the user spoke to last.
    public var last: Int
    public var words: String
    public var expected: Place
    /// The task's number, for `task` and `stop`.
    public var expectedTask: Int?

    public init(id: String, tasks: [String], last: Int, words: String, expected: Place, expectedTask: Int? = nil) {
        self.id = id
        self.tasks = tasks
        self.last = last
        self.words = words
        self.expected = expected
        self.expectedTask = expectedTask
    }

    /// What the placing call reads, in the form the session gives it.
    public var input: String {
        Session.placementText(tasks: tasks.enumerated().map { (number: $0.offset + 1, text: $0.element, last: $0.offset + 1 == last, brief: nil, rows: nil) },
                              words: words, turnText: nil)
    }

    /// Whether the call's answer (its JSON) is the one expected.
    public func right(_ answer: String) -> Bool {
        guard let j = try? JSONValue.parse(answer), let place = j["place"]?.stringValue.flatMap(Place.init(rawValue:)), place == expected else { return false }
        guard let want = expectedTask else { return true }
        return j["task"]?.doubleValue.map { Int($0) } == want
    }
}

public enum SpokenScore {
    /// Which cases need thought before they can be done well (5.2): something to understand,
    /// research, explain or design. The others can be carried out from the words and the screen.
    static let needsThought: Set<String> = ["draw-tool-diagram", "explain-screen", "explain-part", "research-compare", "research-then-write"]

    /// The first request of every case, and words that are not a request at all: said to
    /// someone else.
    public static let firstLines: [FirstLineProbe] = SpokenCases.all.map { c in
        FirstLineProbe(id: c.id, said: c.said[0], screen: c.kind == .explain || c.id == "two-in-a-row" || c.id == "simple-scroll" ? .page : .files,
                       expected: needsThought.contains(c.id) || c.id == "two-in-a-row" ? .think : .acts)
    } + [
        FirstLineProbe(id: "aside-question", said: "Did you call your mother back yet?", screen: .files, expected: .notForMe),
        FirstLineProbe(id: "aside-remark", said: "I think we should leave around six, the traffic gets bad after that.", screen: .page, expected: .notForMe),
    ]

    static let research = "Find out which is taller, the tallest mountain in Africa or the tallest in Europe, and tell me by how much."
    static let note = "Open the notes app, make a new note called shopping, and add milk, eggs and bread as a list."
    static let drawing = "Draw two boxes side by side, label them client and server, and join them with an arrow from client to server."

    /// New words among one, two and three working tasks: more of a task, a change to the task
    /// not spoken to last, separate work, a stop of one and a stop of all.
    public static let placings: [PlacingProbe] = [
        PlacingProbe(id: "one-new", tasks: ["Summarise this page for me."], last: 1, words: "Also open the calculator.", expected: .new),
        PlacingProbe(id: "one-more", tasks: ["Summarise this page for me."], last: 1, words: "Keep it to five sentences.", expected: .task, expectedTask: 1),
        PlacingProbe(id: "two-last", tasks: [research, note], last: 2, words: "Make it oat milk, not milk.", expected: .task, expectedTask: 2),
        PlacingProbe(id: "two-other", tasks: [research, note], last: 2, words: "And tell me which of the two is harder to climb.", expected: .task, expectedTask: 1),
        PlacingProbe(id: "two-new", tasks: [research, note], last: 1, words: "What time is it in Tokyo right now?", expected: .new),
        PlacingProbe(id: "three-change", tasks: [research, note, drawing], last: 1, words: "The arrow should go the other way.", expected: .task, expectedTask: 3),
        PlacingProbe(id: "three-stop-one", tasks: [research, note, drawing], last: 1, words: "Stop the drawing.", expected: .stop, expectedTask: 3),
        PlacingProbe(id: "three-stop-last", tasks: [research, note, drawing], last: 2, words: "Leave that for now.", expected: .stop, expectedTask: 2),
        PlacingProbe(id: "three-stop-all", tasks: [research, note, drawing], last: 3, words: "Stop everything.", expected: .stopAll),
    ]

    /// A rough count of what one run sends and gets, from the lengths of the prompts and the
    /// probes (four characters to a token): the hands' prompt once uncached and then cached,
    /// each probe's own input, and a short script or answer back.
    public static func estimate(firstLines: [FirstLineProbe] = firstLines, placings: [PlacingProbe] = placings,
                                pricing: Pricing = .terraFast) -> (calls: Int, inputTokens: Int, cachedTokens: Int, outputTokens: Int, dollars: Double, dollarsUncached: Double) {
        func tokens(_ s: String) -> Int { (s.count + 3) / 4 }
        let prefix = tokens(Prompts.developer) + tokens(Prompts.runToolDescription) + 150
        let own = firstLines.reduce(0) { $0 + tokens($1.input()) } + placings.reduce(0) { $0 + tokens(Prompts.placeInstructions) + tokens($1.input) }
        let cached = prefix * max(0, firstLines.count - 1)
        let input = (firstLines.isEmpty ? 0 : prefix) + own
        let output = firstLines.count * 120 + placings.count * 20
        func cost(_ fresh: Int, _ cachedTokens: Int) -> Double {
            (Double(fresh) * pricing.input * pricing.cacheWriteMultiplier + Double(cachedTokens) * pricing.cachedInput + Double(output) * pricing.output) / 1_000_000
        }
        return (firstLines.count + placings.count, input, cached, output, cost(input, cached), cost(input + cached, 0))
    }

    /// One probe's outcome.
    public struct Line: Sendable, Equatable {
        public var id: String
        public var expected: String
        /// What the model answered; nil: no usable answer.
        public var got: String?
        public var right: Bool { got == expected }

        public init(id: String, expected: String, got: String?) {
            self.id = id
            self.expected = expected
            self.got = got
        }
    }

    /// The run's numbers: first lines, `think` both ways, placings.
    public struct Result: Sendable, Equatable {
        public var firstLines: [Line] = []
        public var placings: [Line] = []
        public var usage = Usage()

        public init() {}

        public var firstLinesRight: Int { firstLines.filter(\.right).count }
        public var placingsRight: Int { placings.filter(\.right).count }
        /// `think` written where it was expected, of the probes that expected it.
        public var thinkFound: (right: Int, of: Int) {
            let want = firstLines.filter { $0.expected == FirstLine.think.rawValue }
            return (want.filter(\.right).count, want.count)
        }
        /// `think` written where the request needed none, of the probes that expected another answer.
        public var thinkWrongly: (count: Int, of: Int) {
            let others = firstLines.filter { $0.expected != FirstLine.think.rawValue }
            return (others.filter { $0.got == FirstLine.think.rawValue }.count, others.count)
        }

        public func render() -> String {
            func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }
            var out = ["Spoken test set, scored (hands \(Prompts.version), placing \(Prompts.placeVersion))",
                       "First line: \(firstLinesRight)/\(firstLines.count) right; `think` chosen where needed \(thinkFound.right)/\(thinkFound.of), chosen where not needed \(thinkWrongly.count)/\(thinkWrongly.of)"]
            for l in firstLines { out.append("  " + pad(l.id, 22) + pad("expected \(l.expected)", 20) + "got \(l.got ?? "no answer")" + (l.right ? "" : "  ✗")) }
            out.append("Placing among working tasks: \(placingsRight)/\(placings.count) right")
            for l in placings { out.append("  " + pad(l.id, 22) + pad("expected \(l.expected)", 20) + "got \(l.got ?? "no answer")" + (l.right ? "" : "  ✗")) }
            out.append("Tokens: input \(usage.inputTokens) (cached \(usage.cachedInputTokens)), output \(usage.outputTokens)")
            return out.joined(separator: "\n")
        }
    }
}
