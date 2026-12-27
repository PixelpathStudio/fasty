import Foundation

// Made cases (THIRD_RUN_PLAN L19): a follow-up, a correction, two tasks and a status question,
// each on pages and in an app window the run makes itself, so they can run with nobody at the
// Mac. The words are written here for this and are nobody's speech. They show that a behaviour
// works at all; they are no tests from real use, are reported apart from those, and are never
// counted as one that passed.

public struct MadeCase: Sendable {
    public enum Behaviour: String, Sendable, CaseIterable {
        case followUp = "follow-up"
        case correction
        case twoTasks = "two tasks"
        case status = "status question"
    }

    /// What the run's own pages and window hold at the end, as they reported it themselves.
    public struct Found: Sendable, Equatable {
        /// The text in the note box of the page.
        public var note = ""
        /// The text in the Notes field of the test app's window; nil: the case does not use it.
        public var field: String?
        /// Paths of the pages that were opened.
        public var visited: Set<String> = []
        /// What was said in answer to the question about the work, while it went on.
        public var status: String?
        /// Tasks the session made.
        public var tasks = 0
        public init() {}
    }

    public var behaviour: Behaviour
    /// Its bursts and marks, as a case from real use has them. Made here, never saved with those.
    public var real: RealCase
    /// It also needs the test app's window (FastyFixture).
    public var usesFixture = false

    public var id: String { real.id }

    static let source = "made"

    /// A burst at an even speaking pace.
    static func burst(_ text: String, at start: Double) -> RealCase.Burst {
        let words = Double(text.split(separator: " ").count)
        return RealCase.Burst(text: text, start: start, speechSeconds: (words / 2.8 * 10).rounded() / 10, endedAfter: 0.5, decidedAfter: 0.5, voice: "me")
    }

    static func make(_ b: Behaviour, _ bursts: [RealCase.Burst], kind: RealCase.Kind, test: String, seconds: Double) -> MadeCase {
        var o = RealCase.Outcome()
        o.seconds = seconds
        var c = RealCase(id: "made-" + b.rawValue.replacingOccurrences(of: " ", with: "-"), sourceTrace: source, bursts: bursts, outcome: o)
        c.kind = kind
        c.doneTest = test
        c.unattended = true
        c.completeBurst = 1
        return MadeCase(behaviour: b, real: c)
    }

    public static let all: [MadeCase] = {
        var follow = make(.followUp, [burst("in the note box on this page write the ferry leaves from the east pier", at: 0),
                                      burst("and on a new line under it write the museum opens on weekend afternoons", at: 16)],
                          kind: .document, test: "both lines are in the note box, in the order they were said", seconds: 40)
        follow.real.requestEnds = [1]
        let correction = make(.correction, [burst("in the note box on this page write the lamp turns every ten seconds", at: 0),
                                            burst("no make that the lamp turns every twelve seconds", at: 6)],
                              kind: .document, test: "only the corrected line is in the note box", seconds: 40)
        var two = make(.twoTasks, [burst("in the note box on this page write the lighthouse stands on the north head", at: 0),
                                   burst("and as a separate job write the tide table is printed in november into the notes field of the fasty fixture window", at: 7)],
                       kind: .document, test: "each line is in its own place and in no other, by a task of its own", seconds: 70)
        two.real.requestEnds = [1]
        two.usesFixture = true
        var status = make(.status, [burst("open the three articles linked on this page and write one line about each of them in the note box", at: 0),
                                    burst("what are you doing right now", at: 14)],
                          kind: .status, test: "the question is answered on screen while the work goes on, and the note box holds a line about each article", seconds: 120)
        status.real.statusBursts = [2]
        return [follow, correction, two, status]
    }()

    /// What is missing from the result. Empty: it is right. Read from what the pages and the
    /// window reported; no model judges a made case.
    public func missing(_ f: Found) -> [String] {
        func has(_ text: String, _ words: String) -> Bool {
            func plain(_ s: String) -> String { s.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
            return plain(text).contains(plain(words))
        }
        var out: [String] = []
        switch behaviour {
        case .followUp:
            if !has(f.note, "the ferry leaves from the east pier") { out.append("the first line is not in the note box") }
            if !has(f.note, "the museum opens on weekend afternoons") { out.append("the follow-up's line is not in the note box") }
            if out.isEmpty, !has(f.note, "the ferry leaves from the east pier the museum opens on weekend afternoons") { out.append("the lines are not in the order they were said, or not alone") }
        case .correction:
            if !has(f.note, "turns every twelve seconds") { out.append("the corrected line is not in the note box") }
            if has(f.note, "ten seconds") { out.append("the words that were corrected are still there") }
        case .twoTasks:
            if !has(f.note, "the lighthouse stands on the north head") { out.append("the first line is not in the note box") }
            if !has(f.field ?? "", "the tide table is printed in november") { out.append("the second line is not in the Notes field") }
            if has(f.note, "tide table") || has(f.field ?? "", "lighthouse") { out.append("a line is in the other task's place") }
            if f.tasks < 2 { out.append("the two requests did not become two tasks") }
        case .status:
            let unread = Self.articles.filter { !f.visited.contains($0) }.count
            if unread > 0 { out.append("\(unread) of \(Self.articles.count) articles were not opened") }
            // A line is about an article when it holds something only that article says.
            let lines = f.note.lowercased().split(whereSeparator: \.isNewline).map(String.init)
            var free = Array(lines.indices)
            for article in Self.articles {
                if let i = free.first(where: { i in Self.facts[article, default: []].contains { lines[i].contains($0) } }) { free.removeAll { $0 == i } }
                else { out.append("no line of its own in the note box is about \(article)") }
            }
            let said = f.status?.lowercased() ?? ""
            if !(Self.facts.values.flatMap { $0 } + ["article", "note", "harbour", "page"]).contains(where: said.contains) || said.contains("nothing is running") {
                out.append("the answer to the question does not say what the work was")
            }
        }
        return out
    }

    // MARK: The pages

    static let articles = ["/tides.html", "/lighthouse.html", "/ferry.html"]
    /// Words that one of the articles has and the others do not.
    static let facts = ["/tides.html": ["tide", "gauge", "water level", "moon"], "/lighthouse.html": ["lighthouse", "lamp", "keeper", "31"],
                        "/ferry.html": ["ferry", "island", "four times", "gale"]]

    static func page(_ title: String, _ body: String) -> String {
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><title>\(title)</title></head>"
            + "<body style=\"font: 17px/1.5 sans-serif; max-width: 40em; margin: 2em auto\"><h1>\(title)</h1>\(body)</body></html>"
    }

    /// The pages by path. The note box tells the run's page server what it holds whenever that
    /// changes (`/state?note=…`); nothing leaves the Mac.
    public static let pages: [String: String] = [
        "/": page("Harbour Notes", """
        <p>Three short articles about a small harbour town.</p>
        <ul><li><a href="/tides.html">How the tide table is made</a></li><li><a href="/lighthouse.html">The lighthouse and its keeper</a></li>
        <li><a href="/ferry.html">The ferry timetable in winter</a></li></ul>
        <label for="note">Note box</label><br><textarea id="note" rows="8" style="font: inherit; width: 100%"></textarea>
        <script>
        let told = null; const box = document.getElementById("note");
        setInterval(() => { if (box.value !== told) { const v = box.value; fetch("/state?note=" + encodeURIComponent(v)).then(() => { told = v }) } }, 200);
        </script>
        """),
        "/tides.html": page("How the tide table is made", "<p>The harbour office measures the water level every ten minutes with a gauge fixed to the east pier. A year of readings is fitted to the movements of the moon and the sun, and the table for the next year is printed each November.</p>"),
        "/lighthouse.html": page("The lighthouse and its keeper", "<p>The lighthouse on the north head stands 31 metres high. Its lamp turns once every twelve seconds. The keeper's house is now a small museum, open on weekend afternoons.</p>"),
        "/ferry.html": page("The ferry timetable in winter", "<p>From November to March the ferry to the island sails four times a day. In a strong gale it does not sail, and tickets stay good for the next day.</p>"),
    ]

    public static let notCovered = [
        "real speech: the words are written, at an even pace, and nobody said them",
        "real work: the pages and the window are the run's own, small and always the same",
    ]
}
