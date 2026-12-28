import Foundation

/// What "done" means for a task (SMART_DESIGN_PLAN 5.1): written by the thinker, shown as the
/// heading of the task's box, told to the hands once when it is written or changed, and what the
/// final check compares the result with. Under 100 words in all.
public struct TaskBrief: Sendable, Codable, Equatable {
    /// The goal in one line.
    public var goal: String
    /// The part Fasty plays for this task, in a word or two.
    public var role: String
    /// What is there when the task is over.
    public var deliverable: String
    /// How to tell it is done, by looking at the result.
    public var doneTest: String
    /// For an idea that is explained: the kind of picture that shows it, and why that one.
    public var picture: String?

    public init(goal: String, role: String, deliverable: String, doneTest: String, picture: String? = nil) {
        self.picture = picture
        self.goal = goal
        self.role = role
        self.deliverable = deliverable
        self.doneTest = doneTest
    }

    /// The most words of each part: 99 in all.
    static let wordLimits = (goal: 30, role: 4, deliverable: 30, doneTest: 35)

    static func clip(_ s: String, words n: Int) -> String {
        let w = s.split(whereSeparator: \.isWhitespace)
        return w.count <= n ? w.joined(separator: " ") : w.prefix(n).joined(separator: " ") + "…"
    }

    /// The brief held to its size, whatever the thinker wrote.
    public var clipped: TaskBrief {
        TaskBrief(goal: Self.clip(goal, words: Self.wordLimits.goal), role: Self.clip(role, words: Self.wordLimits.role),
                  deliverable: Self.clip(deliverable, words: Self.wordLimits.deliverable), doneTest: Self.clip(doneTest, words: Self.wordLimits.doneTest),
                  picture: picture.flatMap { $0.isEmpty ? nil : Self.clip($0, words: 20) })
    }

    public var wordCount: Int {
        [goal, role, deliverable, doneTest].reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
    }

    public var isEmpty: Bool { goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// As the hands and the final check read it.
    public func render() -> String {
        "goal: \(goal)\nrole: \(role)\ndeliverable: \(deliverable)\ndone when: \(doneTest)" + (picture.map { "\npicture: \($0)" } ?? "")
    }
}

/// One small step under a row (SMART_DESIGN_PLAN 5.9): the thinker's piece of the row's work (a
/// box, an arrow, a group of labels). Steps have no number of their own and are not rows: they
/// never fill the list. The row shows how many are done and the one in hand.
public struct RowStep: Sendable, Codable, Equatable, Identifiable {
    public enum Status: String, Sendable, Codable { case open, done, skipped }
    public var id: UUID
    public var text: String
    public var status: Status
    /// Why it could not be done (`skipstep`).
    public var note: String?

    public init(text: String, status: Status = .open, note: String? = nil, id: UUID = UUID()) {
        self.id = id
        self.text = text
        self.status = status
        self.note = note
    }
}

/// One finding of a task (SMART_DESIGN_PLAN 5.5; SECOND_RUN_PLAN 3.C): what one source gave it.
/// Where it was read, the facts taken from it and short quotes, under a number (f1, f2…) the
/// task gives it once. The thinker writes one from a page read in full; the hands add what
/// they saw on a screen with `note`. It is data, never instructions: it is shown to a model
/// only inside a block marked as data, and nothing in it is ever the user's words.
public struct FoundSource: Sendable, Codable, Equatable {
    /// Its number in the task: f3 is 3. Nil only in a list saved before findings were numbered.
    public var number: Int?
    public var title: String
    public var url: String?
    public var facts: [String]
    public var quotes: [String]
    public var at: Date

    public init(title: String, url: String?, facts: [String], quotes: [String], at: Date = Date(), number: Int? = nil) {
        self.number = number
        self.title = title
        self.url = url
        self.facts = facts
        self.quotes = quotes
        self.at = at
    }

    /// "f3", as rows and models name it.
    public var label: String { number.map { "f\($0)" } ?? "f?" }

    public static let maxFacts = 12
    public static let maxFactCharacters = 300
    public static let maxQuotes = 4
    public static let maxQuoteCharacters = 200

    static func cut(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n - 1)) + "…" : t
    }

    /// Held to its size: a source never grows past a few facts and short quotes.
    public var clipped: FoundSource {
        FoundSource(title: Self.cut(title, 120), url: url.map { Self.cut($0, 300) },
                    facts: facts.map { Self.cut($0, Self.maxFactCharacters) }.filter { !$0.isEmpty }.prefix(Self.maxFacts).map { $0 },
                    quotes: quotes.map { Self.cut($0, Self.maxQuoteCharacters) }.filter { !$0.isEmpty }.prefix(Self.maxQuotes).map { $0 }, at: at,
                    number: number)
    }

    public func render() -> String {
        var lines = ["\(label) source: \(title)" + (url.map { " (\($0))" } ?? "")]
        lines += facts.map { "  fact: " + $0 }
        lines += quotes.map { "  quote: \"" + $0 + "\"" }
        return lines.joined(separator: "\n")
    }
}

/// The thinker's side of a task's rows (SMART_DESIGN_PLAN 5.2, 5.9; SECOND_RUN_PLAN 3.C). One
/// owner per thing: the thinker writes the rows, the steps under any open row and their order;
/// the hands say a row or a step is done, or can't be, with the reason.
extension TaskItem {
    /// The most steps under one row.
    public static let maxStepsPerRow = 24
    /// How many times the thinker may open a finished row again.
    public static let maxThinkerReopens = 2
    /// The most sources a task keeps findings of. A long research reads dozens; with 12 the
    /// thirteenth pushed out facts the answer still needed (28 Dec).
    public static let maxFoundSources = 60
    /// How many of the findings that do not fit are named, a line each; the older ones are
    /// numbers only, so a big store never makes a call bigger than a small one by much.
    static let maxFoundNamed = 30
    /// The longest line that says what a section of a lesson means.
    public static let maxLessonCharacters = 320

    /// A section's line held to its size: one paragraph, cut at a word.
    static func lessonLine(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        guard t.count > maxLessonCharacters else { return t }
        let cut = t.prefix(maxLessonCharacters - 1)
        return String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) + "…"
    }

    /// One change the thinker makes to the rows.
    public struct ThinkerRow: Sendable, Equatable {
        /// The row it changes. Nil: a new row.
        public var number: Int?
        public var text: String
        public var steps: [String]
        /// Its steps depend on what is still to be read: the hands wait for them at this row.
        public var stepsLater: Bool
        /// A finished row is open again, with these steps as what to put right.
        public var reopen: Bool
        /// The row is a section of a lesson: what it means, for the user. Empty: no line, or
        /// the line it has stays.
        public var means: String
        /// What the row, and each of its steps in order, does outside the task's own surface
        /// (`ThinkerGuard`). Read when the reply is taken; a row that is kept has none.
        public var act: PlannedAct
        public var stepActs: [PlannedAct]
        /// Whom and what the row and its steps would use, as the thinker says it: a recipient,
        /// an address, an account, a number, a file (`Session.outsideTheRequest`).
        public var names: [String]
        /// The row is a beat of an explanation on the stage.
        public var beat: Bool
        public init(number: Int? = nil, text: String, steps: [String] = [], stepsLater: Bool = false, reopen: Bool = false, means: String = "",
                    act: PlannedAct = .none, stepActs: [PlannedAct] = [], names: [String] = [], beat: Bool = false) {
            self.beat = beat
            self.names = names
            self.act = act
            self.stepActs = stepActs
            self.number = number
            self.text = text
            self.steps = steps
            self.stepsLater = stepsLater
            self.reopen = reopen
            self.means = means
        }
    }

    private func liveIndex(_ n: Int) -> Int? { checklist?.firstIndex { $0.number == n && !$0.withdrawn } }

    /// The thinker writes a row, or changes one. Returns why it was not done, or nil.
    ///
    /// - A new row takes the task's own number when the task has no row yet, else the next
    ///   number; the list holds at most `maxPlanItems` open rows, and `maxRowsInAll` with the finished ones.
    /// - An open row gets the new steps in place of its open ones (done steps stay), and its
    ///   new words when the thinker wrote it.
    /// - A finished row is opened again only with `reopen`, at most `maxThinkerReopens` times.
    public mutating func thinkerWrite(_ r: ThinkerRow, next: inout Int) -> String? {
        let text = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let steps = r.steps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(Self.maxStepsPerRow).map { RowStep(text: $0) }
        let means = Self.lessonLine(r.means)
        guard let n = r.number else {
            guard !text.isEmpty else { return "a new row needs its words" }
            if let i = checklist?.firstIndex(where: { !$0.withdrawn && Self.rowKey($0.text) == Self.rowKey(text) }) {
                // The same words again: the row that is there, not a second one.
                return thinkerWrite(ThinkerRow(number: checklist?[i].number, text: text, steps: r.steps, stepsLater: r.stepsLater, reopen: r.reopen, means: r.means, names: r.names, beat: r.beat), next: &next)
            }
            guard openItems.count < Self.maxPlanItems, liveRows.count < Self.maxRowsInAll else { return "the list has \(openItems.count) open rows of \(liveRows.count): put small pieces under a row as its steps" }
            var list = checklist ?? []
            let number: Int
            if list.contains(where: { $0.number == self.number }) {
                next += 1
                number = next
            } else {
                number = self.number
            }
            var row = ChecklistItem(number: number, text: text, origin: .thinker)
            row.steps = steps.isEmpty ? nil : steps
            row.stepsPending = r.stepsLater && steps.isEmpty ? true : nil
            row.lesson = means.isEmpty ? nil : means
            row.names = r.names.isEmpty ? nil : r.names
            row.beat = r.beat ? true : nil
            list.append(row)
            checklist = list
            return nil
        }
        guard let i = liveIndex(n), var row = checklist?[i] else { return "there is no row \(n) in this task" }
        if !row.isOpen {
            // Only the section's line is put right: the row stays finished.
            if !r.reopen, steps.isEmpty, !means.isEmpty, row.status == .done {
                if means != row.lesson {
                    checklist?[i].lesson = means
                    checklist?[i].lessonSaid = nil
                }
                return nil
            }
            guard r.reopen else { return "row \(n) is finished: say reopen to open it again" }
            guard (row.reopened ?? 0) < Self.maxThinkerReopens else { return "row \(n) was opened again \(Self.maxThinkerReopens) times already: it stays as it is" }
            guard !steps.isEmpty else { return "opening row \(n) again needs the steps that put it right" }
            row.reopened = (row.reopened ?? 0) + 1
            row.status = .open
        }
        if row.origin == .thinker, !text.isEmpty, text != row.text {
            row.text = text
            row.revision += 1
        }
        // A new line for the section replaces the one it had; a line that changed after it was
        // told is told again when the section is next found right.
        if !means.isEmpty, means != row.lesson {
            row.lesson = means
            row.lessonSaid = nil
        }
        if !steps.isEmpty {
            row.steps = (row.steps ?? []).filter { $0.status != .open } + steps
            row.steps = Array((row.steps ?? []).suffix(Self.maxStepsPerRow))
            row.stepsPending = nil
        } else if r.stepsLater, (row.steps ?? []).allSatisfy({ $0.status != .open }) {
            row.stepsPending = true
        }
        if r.beat { row.beat = true }
        if !r.names.isEmpty { row.names = (row.names ?? []) + r.names.filter { row.names?.contains($0) != true } }
        checklist?[i] = row
        return nil
    }

    /// The thinker takes back a row that is still open (the approach changed, or the user's
    /// words no longer ask for it).
    public mutating func thinkerWithdraw(_ n: Int) -> String? {
        guard let i = liveIndex(n), let row = checklist?[i] else { return "there is no row \(n) in this task" }
        guard row.isOpen else { return "row \(n) is finished" }
        checklist?[i].withdrawn = true
        return nil
    }

    /// The thinker puts the rows in the order to do them: the rows it names, in that order,
    /// take the places those rows had; every other row stays where it is. A number that names
    /// no live row, or names one twice, is left out.
    public mutating func thinkerOrder(_ numbers: [Int]) {
        guard var list = checklist else { return }
        var seen = Set<Int>()
        let wanted = numbers.filter { n in list.contains { $0.number == n && !$0.withdrawn } && seen.insert(n).inserted }
        guard wanted.count > 1 else { return }
        let places = list.indices.filter { wanted.contains(list[$0].number) && !list[$0].withdrawn }
        let rows = wanted.compactMap { n in checklist?.first { $0.number == n && !$0.withdrawn } }
        for (place, row) in zip(places, rows) { list[place] = row }
        checklist = list
    }

    /// The hands report the step in hand of row `n` as done.
    public mutating func stepDone(_ n: Int) -> String? {
        closeStep(n, as: .done, note: nil)
    }

    /// The hands report the step in hand of row `n` as not doable, with the reason.
    public mutating func stepSkipped(_ n: Int, reason: String) -> String? {
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "say why the step can't be done" }
        return closeStep(n, as: .skipped, note: reason)
    }

    private mutating func closeStep(_ n: Int, as status: RowStep.Status, note: String?) -> String? {
        guard let i = liveIndex(n) else { return "there is no row \(n) in this task" }
        guard let s = checklist?[i].steps?.firstIndex(where: { $0.status == .open }) else { return "row \(n) has no step in hand: `tick \(n)` when the row is done" }
        checklist?[i].steps?[s].status = status
        checklist?[i].steps?[s].note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        return nil
    }

    /// The sections whose line is still to be told, in the list's order.
    public var lessonsWaiting: [Int] { (checklist ?? []).filter(\.lessonWaits).map(\.number) }

    /// The line of section `n` is told now. Returns the row, or nil when there is nothing to tell.
    public mutating func lessonTold(_ n: Int) -> ChecklistItem? {
        guard let i = liveIndex(n), let row = checklist?[i], row.lessonWaits else { return nil }
        checklist?[i].lessonSaid = true
        return row
    }

    /// Nothing is left of the task once its explanation is over: what is still open is a beat of
    /// it, or comes before one and prepares it. A task whose rows hold no beat explained in
    /// passing, and goes on.
    public var onlyExplains: Bool {
        let rows = liveRows
        guard !rows.isEmpty else { return true }
        guard let last = rows.lastIndex(where: { $0.beat == true }) else { return false }
        return !rows[(last + 1)...].contains(where: \.isOpen)
    }

    /// The task has a lesson: one of its rows is a section with a line.
    public var isLesson: Bool { liveRows.contains { !($0.lesson ?? "").isEmpty } }

    /// The first row still open: the one the hands work on.
    public var rowInHand: ChecklistItem? { (checklist ?? []).first(where: \.isOpen) }

    /// Something was left out of the task on purpose, and why: it shows on the row in hand, or
    /// on the task when it has no rows.
    public mutating func noteLeft(_ why: String) {
        if let i = checklist?.firstIndex(where: \.isOpen) {
            checklist?[i].left = why
        } else {
            leftOut = why
        }
    }

    private func foundIndex(title: String, url: String?) -> Int? {
        found?.firstIndex { $0.url != nil && $0.url == url || $0.url == nil && url == nil && $0.title == title }
    }

    private mutating func nextFoundNumber() -> Int {
        // A list saved before findings were numbered: its findings take numbers now.
        for i in (found ?? []).indices where found?[i].number == nil {
            foundCount = (foundCount ?? 0) + 1
            found?[i].number = foundCount
        }
        foundCount = (foundCount ?? 0) + 1
        return foundCount ?? 1
    }

    /// Keeps what a source gave, and returns the finding as kept (nil when it gave nothing).
    /// The same source read again replaces what it gave before, under the number it had, so a
    /// row that points at it still does.
    @discardableResult
    public mutating func keepFound(_ s: FoundSource) -> FoundSource? {
        var s = s.clipped
        guard !s.facts.isEmpty || !s.quotes.isEmpty else { return nil }
        if let i = foundIndex(title: s.title, url: s.url) {
            s.number = found?[i].number ?? nextFoundNumber()
            found?[i] = s
            return s
        }
        s.number = nextFoundNumber()
        found = (found ?? []) + [s]
        dropOldestFound()
        return s
    }

    /// The hands keep one thing they saw (`note`): a fact of the source they were looking at.
    /// A source that has findings already gets the fact added; a fact it has already is not
    /// written twice. Returns the finding.
    @discardableResult
    public mutating func keepNote(_ fact: String, title: String, url: String?) -> FoundSource? {
        let fact = FoundSource.cut(fact, FoundSource.maxFactCharacters)
        guard !fact.isEmpty else { return nil }
        if let i = foundIndex(title: FoundSource.cut(title, 120), url: url), var s = found?[i] {
            if s.number == nil { s.number = nextFoundNumber() }
            if !s.facts.contains(fact) { s.facts = Array((s.facts + [fact]).suffix(FoundSource.maxFacts)) }
            found?[i] = s
            return s
        }
        return keepFound(FoundSource(title: title, url: url, facts: [fact], quotes: []))
    }

    /// The store holds `maxFoundSources`: past that the oldest finding no row points at goes.
    private mutating func dropOldestFound() {
        while (found?.count ?? 0) > Self.maxFoundSources {
            let used = Set((checklist ?? []).flatMap { $0.evidence ?? [] })
            let i = found?.firstIndex { f in f.number.map { !used.contains($0) } ?? true } ?? 0
            found?.remove(at: i)
        }
    }

    /// The findings store as a model reads it: always inside a block marked as data.
    public var foundText: String? { foundText(budget: .max) }

    /// The newest findings that fit whole within `budget` characters.
    public func foundWhole(budget: Int) -> [FoundSource] {
        var left = budget
        var out: [FoundSource] = []
        for s in (found ?? []).reversed() {
            let size = s.render().count
            guard size <= left else { continue }
            out.insert(s, at: 0)
            left -= size
        }
        return out
    }

    /// The store within `budget` characters: the newest findings whole, the others by name only
    /// (`read fN` gives one's facts), the oldest of those by number.
    public func foundText(budget: Int) -> String? {
        guard let all = found, !all.isEmpty else { return nil }
        let whole = Set(foundWhole(budget: budget).compactMap(\.number))
        func shown(_ s: FoundSource) -> Bool { budget == .max || s.number.map(whole.contains) == true }
        let hidden = all.filter { !shown($0) }
        let unnamed = hidden.dropLast(Self.maxFoundNamed)
        var lines: [String] = []
        if !unnamed.isEmpty { lines.append("older findings, kept and not shown here: " + unnamed.map(\.label).joined(separator: " ")) }
        lines += all.filter { s in shown(s) || !unnamed.contains { $0.number == s.number } }.map { s in
            shown(s) ? s.render() : "\(s.label) source: \(s.title) (\(s.facts.count) facts kept; not shown here)"
        }
        return lines.joined(separator: "\n")
    }
}
