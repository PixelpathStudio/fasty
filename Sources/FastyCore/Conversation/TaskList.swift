import CryptoKit
import FastyPlatform
import Foundation

/// The state of a task (final plan 5.1). `running` is shown as "working"; `paused` is a wait
/// with its reason (stopped, interrupted, permissions).
public enum TaskStatus: String, Sendable, Codable, Equatable {
    case queued, running, paused, waiting, done, incomplete, failed, cancelled

    /// Nothing more will happen to it by itself. An incomplete or failed task can be retried.
    public var isFinal: Bool { [.done, .incomplete, .failed, .cancelled].contains(self) }

    /// The one table of state moves (final plan 5.1). A move that is not in it is refused.
    public static let moves: [TaskStatus: Set<TaskStatus>] = [
        .queued: [.running, .waiting, .paused, .cancelled, .failed],
        .running: [.queued, .waiting, .paused, .done, .incomplete, .failed, .cancelled],
        .paused: [.running, .queued, .waiting, .cancelled],
        .waiting: [.running, .queued, .paused, .cancelled, .failed],
        .done: [],
        .incomplete: [.queued, .running, .cancelled],
        .failed: [.queued, .running, .cancelled],
        .cancelled: [],
    ]

    public func canMove(to next: TaskStatus) -> Bool {
        self == next || Self.moves[self]?.contains(next) == true
    }
}

/// Why a task is paused.
public enum PauseKind: String, Sendable, Codable, Equatable {
    /// "Stop": resumable with "continue" for 60 s.
    case stopped
    /// "No", "wait": paused to hear what to change.
    case halted
    /// Fasty quit or crashed while it ran; may be partly done.
    case interrupted
    /// The permissions Fasty needs went away.
    case degraded
}

/// What a waiting task is waiting for.
public enum QuestionKind: String, Sendable, Codable, Equatable {
    /// A model asked because it could not tell what was meant (`ask`, or the thinker's
    /// question). The task waits for the answer; the question is set aside while an
    /// independent task runs (W4/M1).
    case model
    /// Fasty was not making progress.
    case stuck
    /// A confirmation card went unanswered.
    case needsOK
    /// "Which task?" when cancelling by description.
    case which
    /// Tasks held after "stop", or unfinished after a relaunch: continue or clear.
    case held

    /// A list saved by an older Fasty may hold a kind that is no longer asked (a limit, text
    /// on screen that looked like instructions): such a question is read as one about being
    /// stuck, which "continue" answers.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QuestionKind(rawValue: raw) ?? .stuck
    }
}

public struct OpenQuestion: Sendable, Codable, Equatable {
    public var text: String
    public var options: [String]
    public var kind: QuestionKind
    public var askedAt: Date
    /// Set aside so other tasks could run (an independent request while it was open, or
    /// unfinished work after a relaunch); asked again when nothing else can run.
    public var parked: Bool
    /// When it was set aside while open (the `question.park` trace); nil after a relaunch.
    public var parkedAt: Date?

    public init(text: String, options: [String] = [], kind: QuestionKind, askedAt: Date = Date(), parked: Bool = false) {
        self.text = text
        self.options = options
        self.kind = kind
        self.askedAt = askedAt
        self.parked = parked
    }
}

public struct Amendment: Sendable, Codable, Equatable {
    public var text: String
    public var authority: Authority
    public var at: Date
    /// The words left the task: its own model said they are separate work (`queue`), and they
    /// became a task of their own. They keep their place, so the additions keep their numbers.
    public var movedOut: Bool?
    /// How the words relate to the work in flight (THIRD_RUN_PLAN B, D, G, J).
    public enum Kind: String, Sendable, Codable {
        /// They add to the task: delivered at the next command boundary. They end no wait, no
        /// reading and no hold for the plan.
        case adds
        /// They correct the task: the step on its way is not posted, and every wait ends at once.
        case corrects
        /// A better transcript of words the task already has (a second transcript). It stops
        /// nothing and is no addition of the user's; like any words the hands have not read, a
        /// step that needs the whole turn is not taken over it.
        case revises
    }
    public var kind: Kind
    /// Which of the owner's words these are (`TaskRequest.piece`). Of this run of the app only:
    /// it is not saved.
    public var piece: UtteranceID?
    /// They asked for more than the task did (`TaskItem.forceCards`).
    public var widens: Bool?
    public init(text: String, authority: Authority, kind: Kind = .adds, piece: UtteranceID? = nil, at: Date = Date()) {
        self.piece = piece
        self.text = text
        self.authority = authority
        self.kind = kind
        self.at = at
    }

    private enum CodingKeys: String, CodingKey { case text, authority, at, movedOut, kind, widens }

    /// Lists saved before words had a kind read as additions.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        authority = try c.decode(Authority.self, forKey: .authority)
        at = try c.decode(Date.self, forKey: .at)
        movedOut = try c.decodeIfPresent(Bool.self, forKey: .movedOut)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .adds
        widens = try c.decodeIfPresent(Bool.self, forKey: .widens)
    }
}

/// One removable piece of a task's request: the words it began with, or words that went on with
/// its turn after a pause (`Session.continueTurn`). The judge's reading of them may come after
/// they were taken; a piece it reads as no part of the request leaves again (`Session.judged`).
public struct TurnPart: Sendable, Codable, Equatable {
    public var words: String
    /// The words left the request again.
    public var movedOut: Bool?
    /// Which of the owner's words these are (`TaskRequest.piece`); not saved.
    public var piece: UtteranceID?
    /// How surely these words were the owner's, said to Fasty. Nil in lists saved before each
    /// piece carried its own: the task's rights as they were saved count for it.
    public var authority: Authority?
    /// They asked for more than the task did (`TaskItem.forceCards`).
    public var widens: Bool?
    public init(words: String, piece: UtteranceID? = nil, authority: Authority? = nil) {
        self.words = words
        self.piece = piece
        self.authority = authority
    }

    private enum CodingKeys: String, CodingKey { case words, movedOut, authority, widens }
}

/// What the owner answered to a question of the task's, and which of their words it was
/// (`TaskRequest.piece`; not saved). Saved as its words alone when it limits nothing.
public struct Answer: Sendable, Codable, Equatable {
    public var words: String
    public var piece: UtteranceID?
    /// The answer was not surely the owner's and asks for more than the question offered: the
    /// task's rights are limited while it stands.
    public var limits = false

    public init(words: String, piece: UtteranceID? = nil, limits: Bool = false) {
        self.words = words
        self.piece = piece
        self.limits = limits
    }

    private enum CodingKeys: String, CodingKey { case words, limits }

    public init(from decoder: any Decoder) throws {
        if let plain = try? decoder.singleValueContainer().decode(String.self) {
            words = plain
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decode(String.self, forKey: .words)
            limits = try c.decode(Bool.self, forKey: .limits)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        guard limits else {
            var c = encoder.singleValueContainer()
            return try c.encode(words)
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(words, forKey: .words)
        try c.encode(limits, forKey: .limits)
    }
}

/// What a finished task leaves for the tasks after it (plan 4.5, results carry forward).
///
/// Only the line for the user is kept here. What the task learned stays in its one findings
/// store (`TaskItem.found`) and what it did in its one step record (`TaskItem.executedSteps`):
/// a later task reads both from the task itself (SECOND_RUN_PLAN 3.C).
public struct TaskResult: Sendable, Codable, Equatable {
    public var summary: String
    /// How the task said it ended, and how the checks left it (THIRD_RUN_PLAN H). Nil in lists
    /// saved before `done` declared a state.
    public var state: DoneState?
    /// What is missing or was left out: a gap the hands stated, a step that was skipped, what
    /// a check found short. Nil: nothing.
    public var gap: String?
    /// Where the task's work was when it ended (the app, the window, the page): what a later
    /// request means by "that document" or "that page".
    public var produced: [String]?
    public init(summary: String, state: DoneState? = nil, gap: String? = nil, produced: [String]? = nil) {
        self.summary = summary
        self.state = state
        self.gap = gap
        self.produced = produced
    }
}

/// A step that reaches someone else (a send, a post, a payment, a delete): what it was to do is
/// saved before it is posted and how it went after it (final plan 5.3), so a crash or a retry
/// never repeats it blindly.
public struct OutwardStep: Sendable, Codable, Equatable {
    public enum State: String, Sendable, Codable {
        /// Saved before the post; no outcome yet. After a relaunch: it may have gone out.
        case intended
        case done
        /// Posted, or partly posted, with no clear outcome.
        case unknown
        /// Not posted.
        case notDone
    }
    public var line: String
    /// What it acted on ("click · Send"), without an element id: ids change between runs.
    public var what: String
    public var app: String
    public var state: State
    /// The task's run that made it (`TaskItem.attempt`).
    public var attempt: Int
    public init(line: String, what: String, app: String, state: State = .intended, attempt: Int = 0) {
        self.line = line
        self.what = what
        self.app = app
        self.state = state
        self.attempt = attempt
    }
}

/// One row of a task's to-do list (final plan 5.1; SECOND_RUN_PLAN 3.C). It has a stable id and
/// a number that never changes: a re-plan keeps both, and a row that is no longer wanted is
/// marked withdrawn, never renumbered. One owner each: the thinker writes what the rows and
/// their steps are; the hands report a row's state (done, with the findings that show it, or
/// not doable, with the reason). The user's words change the goal, and the thinker turns
/// that into rows.
public struct ChecklistItem: Sendable, Codable, Equatable, Identifiable {
    public enum Status: String, Sendable, Codable {
        case open, working, done, skipped, failed

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            // Lists saved before the rows were numbered across tasks said "dropped".
            self = raw == "dropped" ? .skipped : Status(rawValue: raw) ?? .open
        }
    }
    public enum Origin: String, Sendable, Codable {
        /// A row of a list saved by an older Fasty, when rows were also written from the
        /// request's words. The thinker never changes its words.
        case request
        /// Written by the thinker (SMART_DESIGN_PLAN 5.2). Never the user's words: it gives no
        /// permission for anything.
        case thinker

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Origin(rawValue: raw) ?? .request
        }
    }
    public var id: UUID
    /// Fixed, and counted across every task: the row's number in the panel.
    public var number: Int
    public var text: String
    /// How many times its words were changed.
    public var revision: Int
    public var status: Status = .open
    public var origin: Origin
    /// The findings that show it is done, by number (`tick N f2 f5`): a pointer into the
    /// task's one findings store, never a copy of what was found.
    public var evidence: [Int]?
    /// Why it can't be done (`drop`).
    public var reason: String?
    /// What it produced, by name: a file, a page, a note (final plan 5.6).
    public var produced: String?
    /// A re-plan no longer wants it. It keeps its number.
    public var withdrawn: Bool
    /// The small steps under it, written by the thinker (SMART_DESIGN_PLAN 5.9). Nil: none.
    public var steps: [RowStep]?
    /// The thinker will write its steps once it has read what they depend on: the hands wait
    /// for them at this row.
    public var stepsPending: Bool?
    /// How many times the thinker opened it again after it was finished.
    public var reopened: Int?
    /// A step that was left out of it on purpose, and why (a step that sends or
    /// cannot be undone, after text on screen tried to give instructions).
    public var left: String?
    /// The row is a section of a lesson: what it means, in a line or two for the user, written
    /// by the thinker (SMART_DESIGN_PLAN 5.8). It is told once the finished section was looked
    /// at and found right.
    public var lesson: String?
    /// Its line was told to the user.
    public var lessonSaid: Bool?
    /// The row is a beat of an explanation on the stage.
    public var beat: Bool?
    /// Whom and what the thinker says its work would use (a recipient, an address, a file).
    /// Never the user's words: a step that would use one the user did not name is held to
    /// their request where it acts (`Session.outsideTheRequest`).
    public var names: [String]?
    /// Which of the owner's words it was written for. When all of them leave the task, it goes
    /// with them (`TaskItem.withdrawRows(for:)`). Of this run of the app only: not saved.
    public var writtenFor: Set<UtteranceID>?

    public init(number: Int, text: String, origin: Origin, reason: String? = nil, id: UUID = UUID()) {
        self.id = id
        self.number = number
        self.text = text
        self.revision = 0
        self.origin = origin
        self.reason = reason
        self.withdrawn = false
    }

    enum CodingKeys: String, CodingKey {
        case id, number, text, revision, status, origin, evidence, reason, produced, withdrawn
        case steps, stepsPending, reopened, left, lesson, lessonSaid, beat, names
    }

    /// Rows saved by an older build have no id, revision or marks.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decode(Int.self, forKey: .number)
        text = try c.decode(String.self, forKey: .text)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .open
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin) ?? .request
        evidence = try c.decodeIfPresent([Int].self, forKey: .evidence)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        produced = try c.decodeIfPresent(String.self, forKey: .produced)
        withdrawn = try c.decodeIfPresent(Bool.self, forKey: .withdrawn) ?? false
        steps = try c.decodeIfPresent([RowStep].self, forKey: .steps)
        stepsPending = try c.decodeIfPresent(Bool.self, forKey: .stepsPending)
        reopened = try c.decodeIfPresent(Int.self, forKey: .reopened)
        left = try c.decodeIfPresent(String.self, forKey: .left)
        lesson = try c.decodeIfPresent(String.self, forKey: .lesson)
        lessonSaid = try c.decodeIfPresent(Bool.self, forKey: .lessonSaid)
        beat = try c.decodeIfPresent(Bool.self, forKey: .beat)
        names = try c.decodeIfPresent([String].self, forKey: .names)
    }

    /// Its line is still to be told: it is finished, it has one, and it was not told yet.
    public var lessonWaits: Bool { !withdrawn && status == .done && lessonSaid != true && !(lesson ?? "").isEmpty }

    /// The step in hand: the first one still open.
    public var stepInHand: RowStep? { steps?.first { $0.status == .open } }

    /// "3 of 9": the steps that are over, of all its steps. Nil without steps.
    public var stepProgress: String? {
        guard let steps, !steps.isEmpty else { return nil }
        return "\(steps.filter { $0.status != .open }.count) of \(steps.count)"
    }

    /// Open or working: still to be done.
    public var isOpen: Bool { !withdrawn && (status == .open || status == .working) }
    /// Not done, and it should have been: open, skipped or failed.
    public var isMissing: Bool { !withdrawn && status != .done }

    /// "2. [done] find three sources → shown by f1, f2", and why when it could not be done.
    /// `withSteps`: its open steps too, each on its own line (the row the hands work on).
    public func render(withSteps: Bool = false) -> String {
        var s = "\(number). [\(withdrawn ? "withdrawn" : status.rawValue)] \(text)"
        if (reopened ?? 0) > 0, isOpen { s += " (opened again: put right what its steps say)" }
        if let p = stepProgress, isOpen { s += " (steps: \(p) done)" }
        if stepsPending == true, isOpen { s += " (its steps are being written)" }
        if let left { s += " (left out: \(left))" }
        if withSteps, isOpen, let steps {
            var first = true
            for step in steps where step.status == .open {
                s += "\n     " + (first ? "step in hand: " : "then: ") + step.text
                first = false
            }
        }
        if status == .done, let e = evidence, !e.isEmpty { s += " → shown by " + e.map { "f\($0)" }.joined(separator: ", ") }
        if let p = produced, !p.isEmpty, status == .done { s += " (made: \(p))" }
        if status == .skipped || status == .failed, let why = reason { s += " → not done: " + why }
        return s
    }
}

public struct TaskItem: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    /// Shown as t1, t2… to the model and in the menu.
    public var number: Int
    public var text: String
    public var amendments: [Amendment] = []
    /// What the user answered to this task's questions, in order.
    public var answers: [Answer] = []
    /// Questions the model asked in this task (at most one is shown, listening redesign 3.4).
    public var asks = 0
    /// How surely its first words were the owner's (in an older list: its rights when it was
    /// saved). It counts for every piece that carries none of its own. What the task may do is
    /// `rights`, never this.
    public private(set) var authority: Authority
    /// The task's rights, worked out from the words it holds now and stored nowhere, so they
    /// follow the words both ways: a piece that leaves takes its limit along, and sure words
    /// that ask for the same thing lift it. Limited when no words were surely the owner's, when
    /// words that were not ask for more than the sure ones do, or when such an answer stands.
    public var rights: Authority {
        let said = heldWords
        let sure = said.filter { $0.authority == .strong }.map(\.words)
        guard !sure.isEmpty else { return .weak }
        let asked = sure.joined(separator: " ")
        if said.contains(where: { $0.authority == .weak && Session.widens($0.words, beyond: asked) }) { return .weak }
        return answers.contains(where: \.limits) ? .weak : .strong
    }
    /// Why the rights are limited, when `rights` is weak. Optional so saved lists still load.
    public var limitedBecause: RightsLimit?
    public var source: InstructionSource
    public var status: TaskStatus = .queued
    public var snapshot: ContextSnapshot?
    public var dependsOn: UUID?
    /// Every task this one comes after, by id (final plan 5.1). Nil in lists saved before this:
    /// then `dependsOn` is the one parent.
    public var parentIDs: [UUID]?
    public var parents: [UUID] { parentIDs ?? dependsOn.map { [$0] } ?? [] }
    /// Runs before older tasks: one the user asked to have done first.
    public var cutIn: Bool?
    public var result: TaskResult?
    /// The one record of what the task did (SECOND_RUN_PLAN 3.B, 3.C): every step that acts,
    /// in the order it was tried, with how it went when it did not simply work (failed,
    /// refused, stale, stopped part-way). A resumed or renewed task is told these, so it never
    /// repeats a send and knows what it already tried; the thinker reads them too.
    public var executedSteps: [String] = []
    public var createdAt: Date
    public var startedAt: Date?
    public var endedAt: Date?
    /// Why it failed, was cancelled or paused.
    public var reason: String?
    public var question: OpenQuestion?
    public var pause: PauseKind?
    public var pausedAt: Date?
    /// Words it holds widened it (recipient, destination, destructive step): every risky step
    /// gets a card (plan section 6, rule 5). Words that left it take that with them.
    public var forceCards: Bool {
        additions.contains { $0.widens == true } || (turnParts ?? []).contains { $0.movedOut != true && $0.widens == true }
    }

    /// The words of `piece` asked for more than the task did.
    public mutating func widened(by piece: UtteranceID) {
        if let n = amendments.lastIndex(where: { $0.piece == piece }) { amendments[n].widens = true }
        else if let n = turnParts?.lastIndex(where: { $0.piece == piece }) { turnParts![n].widens = true }
    }
    public var audioStart: Double?
    public var audioEnd: Double?
    /// The other version of the spoken words (voice plan 6.3).
    public var heardAs: String?
    /// Everything said in the task's turn, when the task is a part said after a pause
    /// (SMART_DESIGN_PLAN 5.11). Optional so saved lists still load.
    public var turnText: String?
    /// The words the request began with. Nil in lists saved before pieces had an identity, and
    /// then `text` is the opening (`began`).
    public var opening: TurnPart?
    /// The pieces of the request said after a pause in its turn, in order. `text` is the opening
    /// and these, without the ones that left (`takeBack`). Optional so saved lists still load.
    public var turnParts: [TurnPart]?
    /// The words that were part of the request and left it. Optional so saved lists still load.
    public var leftWords: [String]?
    /// The task's parts (plan phase 1). Nil until the model writes a plan or the user makes a
    /// change; optional so saved lists still load.
    public var checklist: [ChecklistItem]?
    /// The last thing it did that shows, and when (realtime X1): "Opened youtube.com". Written
    /// by the harness from what it did. Optional so saved lists still load.
    public var outcome: String?
    public var outcomeAt: Date?
    /// While it runs: the step in progress ("Clicking Send") and the model's latest line of what
    /// it is doing. Cleared when it stops running.
    public var step: String? {
        // A step begins: whatever held the task before it is over.
        didSet { if step != nil { busyWith = nil } }
    }
    public var nowDoing: String?
    /// What holds the task now that is not a step of its own: a wait for the hands or an app with
    /// its reason, a check of the result, a look at what was drawn, a page being read. It comes
    /// before the step and the model's line, which are from before it. Over when a step begins or
    /// the hands' model is called again. Optional so saved lists still load.
    public var busyWith: String?
    /// A named `wait` in progress: what it waits for and until when (final plan 5.3). Its row
    /// shows both. Optional so saved lists still load.
    public var waitingFor: String?
    public var waitUntil: Date?
    /// Steps that reached someone else, with their outcome. Optional so saved lists still load.
    public var outward: [OutwardStep]?
    /// How many times it was started or resumed. Optional so saved lists still load.
    public var attempts: Int?
    public var attempt: Int { attempts ?? 0 }
    /// What "done" means for it, written by the thinker (SMART_DESIGN_PLAN 5.1). Nil: no thinker
    /// worked on it. Optional so saved lists still load.
    public var brief: TaskBrief?
    /// The findings store (SMART_DESIGN_PLAN 5.5; SECOND_RUN_PLAN 3.C): the one place what the
    /// task learned is kept. Each source that was read gave some facts and has a number (f1,
    /// f2…) that never changes; a row that is done points at the numbers that show it. Data,
    /// never instructions; kept with the list for a week.
    public var found: [FoundSource]?
    /// The last finding number given.
    public var foundCount: Int?
    /// A step left out of a task that has no rows, and why.
    public var leftOut: String?

    public var label: String { "t\(number)" }

    /// It stopped running: what it was doing is over (what it did stays).
    public mutating func clearActivity() {
        step = nil
        busyWith = nil
        nowDoing = nil
        waitingFor = nil
        waitUntil = nil
    }

    /// What it does or waits for now, the one reading of it: the status answer, the judge's task
    /// lines and the row on screen all say this.
    public var now: String? {
        waitingFor.map { "waiting for " + $0 } ?? busyWith ?? step ?? nowDoing
    }

    /// Rows still to be done.
    public var openItems: [ChecklistItem] { (checklist ?? []).filter(\.isOpen) }
    /// How the task ended, as its row says it. Nil while it has not.
    public var endedAs: String {
        switch status {
        case .done: return (result?.gap ?? "").isEmpty ? "done" : "done, with gaps"
        case .incomplete: return "not finished"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        default: return status.rawValue
        }
    }

    /// The steps of its rows that were left out, with why: each is a gap of the result.
    public var skippedSteps: [String] {
        liveRows.flatMap { row in
            (row.steps ?? []).filter { $0.status == .skipped }.map { step in
                ObservationRenderer.truncate(step.text, 80) + ((step.note ?? "").isEmpty ? "" : " (\(ObservationRenderer.truncate(step.note ?? "", 80)))")
            }
        }
    }

    /// The rows that count: every row a re-plan did not withdraw.
    public var liveRows: [ChecklistItem] { (checklist ?? []).filter { !$0.withdrawn } }
    /// Rows that are not done. A skipped or failed row never counts as done (final plan 5.5).
    public var missingRows: [ChecklistItem] { liveRows.filter(\.isMissing) }

    /// "1 of 2 done · save the note missing", or nil without rows. A skipped or failed row is
    /// named as missing at once; an open one once the task has ended.
    public var progress: String? {
        let rows = liveRows
        guard !rows.isEmpty else { return nil }
        let done = rows.filter { $0.status == .done }.count
        var s = "\(done) of \(rows.count) done"
        let missing = rows.filter { $0.status == .skipped || $0.status == .failed || (status.isFinal && $0.isOpen) }
        if let m = missing.first {
            let words = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            s += " · " + (words.count > 28 ? String(words.prefix(27)) + "…" : words) + " missing"
            if missing.count > 1 { s += " (+\(missing.count - 1))" }
        }
        return s
    }

    /// The to-do list as a model reads it: the rows the thinker has not withdrawn, in the
    /// order to do them. The row in hand lists its open steps.
    public func checklistText() -> String? {
        let list = liveRows
        guard !list.isEmpty else { return nil }
        let inHand = rowInHand?.id
        return list.map { $0.render(withSteps: $0.id == inHand) }.joined(separator: "\n")
    }

    /// What is in hand now, in one line: the first open row and its step in hand. Told with
    /// the result of a `tick`, `step`, `drop` or `skipstep`, so the list is never written again.
    public var inHandLine: String {
        guard let row = rowInHand else { return liveRows.isEmpty ? "" : "every row is closed: `done` when the task's result is there" }
        var s = "in hand now: row \(row.number) \"\(row.text)\""
        if let step = row.stepInHand { s += ", step: " + step.text }
        else if row.stepsPending == true { s += " (its steps are being written)" }
        return s
    }

    /// The task's steps record takes one more line. It holds the newest `maxStepsKept`.
    public mutating func didStep(_ line: String) {
        executedSteps.append(line)
        if executedSteps.count > Self.maxStepsKept { executedSteps.removeFirst(executedSteps.count - Self.maxStepsKept) }
    }

    public static let maxStepsKept = 200

    /// How a line explained on the stage stands in the steps record.
    static func told(_ line: String) -> String { toldMark + ObservationRenderer.truncate(line, 180) }
    static let toldMark = "told on the stage: "

    /// A line that was written for the stage was taken back before it was told.
    mutating func untold(_ line: String) {
        if let i = executedSteps.lastIndex(where: { $0.hasPrefix(Self.told(line)) }) { executedSteps.remove(at: i) }
    }

    /// The steps as the check of the result reads them: the newest `count`, and with them every
    /// line told on the stage. Those are the result itself, and a long explanation has many.
    func stepsToCheck(_ count: Int) -> [String] {
        let from = executedSteps.count - count
        return executedSteps.enumerated().filter { $0.offset >= from || $0.element.hasPrefix(Self.toldMark) }.map(\.element)
    }

    /// The user's additions that are still part of this task.
    public var additions: [Amendment] { amendments.filter { $0.movedOut != true } }

    /// The two versions of the words disagree on a name, number or address: every risky step
    /// gets a card that shows both, even with confirmations off (voice plan 6.3, 10).
    public var heardMismatch: Bool { heardAs.map { HeardCheck.differs(opening?.words ?? text, $0) } ?? false || laterHeardMismatch }
    /// A change or answer to this task was heard two ways that disagree on a name or number.
    public var laterHeardMismatch = false

    /// The request is `words` now, said as `piece`: a sentence still being said has grown, or
    /// was decided. Only while nothing went on with it.
    /// `authority`: whose words they surely are, when that is decided now; else as before.
    public mutating func begins(with words: String, piece: UtteranceID?, authority: Authority? = nil) {
        text = words
        opening = TurnPart(words: words, piece: piece ?? opening?.piece, authority: authority ?? opening?.authority)
        if let authority { self.authority = authority }
    }

    /// The owner went on with the turn after a pause: the request grows by `words`, as a piece
    /// that can leave again. `whole`: everything said in the turn so far.
    public mutating func continueTurn(_ words: String, piece: UtteranceID?, whole: String, authority: Authority) {
        if opening == nil { opening = TurnPart(words: text) }
        turnParts = (turnParts ?? []) + [TurnPart(words: words, piece: piece, authority: authority)]
        text += " " + words
        turnText = whole
    }

    /// The words that are still part of the request, in order, each with its piece and how
    /// surely it was the owner's: its own, then the additions.
    private var heldWords: [(words: String, piece: UtteranceID?, authority: Authority)] {
        ([opening ?? TurnPart(words: text)] + (turnParts ?? [])).filter { $0.movedOut != true }.map { ($0.words, $0.piece, $0.authority ?? self.authority) }
            + additions.map { ($0.text, $0.piece, $0.authority) }
    }

    /// The pieces that are still part of the request.
    public var livePieces: [UtteranceID?] { heldWords.map(\.piece) }

    /// Whether `piece` is all that is left of what was asked.
    public func isAll(_ piece: UtteranceID) -> Bool { livePieces == [piece] }

    /// Whether `piece` is the whole request as it began, with nothing said after it in its turn.
    public func began(with piece: UtteranceID) -> Bool {
        opening?.piece == piece && !(turnParts ?? []).contains { $0.movedOut != true }
    }

    /// Piece `piece` is no part of this request: it leaves, and only it. Returns its words; nil
    /// when the task does not hold it, it already left, or nothing else was asked (then the
    /// task itself goes, `isAll`).
    public mutating func takeBack(piece: UtteranceID) -> String? {
        guard !isAll(piece) else { return nil }
        if let n = amendments.firstIndex(where: { $0.piece == piece && $0.movedOut != true }) {
            moveOut(amendment: n)
            return amendments[n].text
        }
        let words: String
        if let o = opening, o.piece == piece, o.movedOut != true {
            words = o.words
            opening?.movedOut = true
            // The second transcript was of those words.
            heardAs = nil
        } else if let n = turnParts?.firstIndex(where: { $0.piece == piece && $0.movedOut != true }) {
            words = turnParts![n].words
            turnParts![n].movedOut = true
        } else {
            return nil
        }
        leftWords = (leftWords ?? []) + [words]
        // Its rows go with it, however the text is put together again below.
        defer { withdrawRowsWithoutWords() }
        // What was said in the turn before this request began stays with it as context.
        let before = turnText.flatMap { $0.hasSuffix(text) ? String($0.dropLast(text.count)).trimmingCharacters(in: .whitespaces) : nil } ?? ""
        let left = ([opening].compactMap { $0 } + (turnParts ?? [])).filter { $0.movedOut != true }
        if left.isEmpty, let n = amendments.firstIndex(where: { $0.movedOut != true }) {
            // Only additions are left: the first of them is the request now.
            amendments[n].movedOut = true
            opening = TurnPart(words: amendments[n].text, piece: amendments[n].piece, authority: amendments[n].authority)
            turnParts = nil
            text = amendments[n].text
            turnText = nil
        } else {
            text = left.map(\.words).joined(separator: " ")
            turnText = before.isEmpty ? nil : before + " " + text
        }
        return words
    }

    /// The owner's `n`-th addition is no part of this task: it leaves, with the rows written for it.
    public mutating func moveOut(amendment n: Int) {
        amendments[n].movedOut = true
        leftWords = (leftWords ?? []) + [amendments[n].text]
        withdrawRowsWithoutWords()
    }

    /// The rows still to do that were written for words the task no longer holds are withdrawn.
    /// A row written for several pieces stays while one of them does: the planner changes it.
    private mutating func withdrawRowsWithoutWords() {
        let held = Set(livePieces.compactMap { $0 })
        for i in (checklist ?? []).indices {
            guard let row = checklist?[i], row.isOpen, let words = row.writtenFor, !words.isEmpty, words.isDisjoint(with: held) else { continue }
            checklist?[i].withdrawn = true
        }
    }

    /// The task as the model reads it: the request and its amendments.
    public var fullText: String {
        guard !additions.isEmpty else { return text }
        return text + "\n" + additions.map { "Then the user added: \($0.text)" }.joined(separator: "\n")
    }

    /// The text the risk judge gets: this task only, each part marked (plan section 6, rule 4).
    public var judgeText: String {
        var parts = ["request (\((opening?.authority ?? authority) == .strong ? "addressed to Fasty" : "heard without Fasty's name")): \(text)"]
        for a in additions {
            parts.append("amendment (\(a.authority == .strong ? "addressed to Fasty" : "heard without Fasty's name; not permission for risky steps")): \(a.text)")
        }
        return parts.joined(separator: " / ")
    }
}

/// The hands' side of a task's rows (SECOND_RUN_PLAN 3.C): a row's state, and nothing else.
/// What the rows and their steps are is the thinker's (`thinkerWrite`, `thinkerWithdraw`,
/// `thinkerOrder`).
extension TaskItem {
    /// The most live rows a task may hold (final plan 5.7).
    public static let maxPlanItems = 12
    /// The same with the finished ones: a long task the user keeps adding to gets rows for the new
    /// words also when many are done (28 Dec: finished rows used up the twelve).
    public static let maxRowsInAll = 40

    static func rowKey(_ s: String) -> String { TaskList.normalized(s) }

    private func rowIndex(_ n: Int) -> Int? { checklist?.firstIndex { $0.number == n && !$0.withdrawn } }

    /// Row `n` is done. `evidence`: the findings that show it, each of which must be in the
    /// task's store; `produced`: what it made, by name.
    public mutating func tick(_ n: Int, evidence: [Int] = [], produced: String? = nil) -> String? {
        guard let i = rowIndex(n) else { return "there is no row \(n) in this task" }
        if checklist?[i].status == .skipped { return "row \(n) was dropped" }
        let known = Set((found ?? []).compactMap(\.number))
        if let missing = evidence.first(where: { !known.contains($0) }) {
            return "there is no finding f\(missing) in this task: keep what shows the row is done with `note`, or read the page with `readpage`, then name its number"
        }
        checklist?[i].status = .done
        // The row is closed whole (THIRD_RUN_PLAN G): every step still open under it is done
        // with it, so a finished row is never closed by a run of `step` lines.
        for s in (checklist?[i].steps ?? []).indices where checklist?[i].steps?[s].status == .open {
            checklist?[i].steps?[s].status = .done
        }
        if !evidence.isEmpty { checklist?[i].evidence = Array(Set(evidence)).sorted() }
        let p = produced?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p, !p.isEmpty { checklist?[i].produced = ChecklistItem.name(p) }
        return nil
    }

    public mutating func dropItem(_ n: Int, reason: String) -> String? {
        guard let i = rowIndex(n) else { return "there is no row \(n) in this task" }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !why.isEmpty else { return "say why row \(n) can't be done" }
        checklist?[i].status = .skipped
        checklist?[i].reason = why
        return nil
    }
}

extension ChecklistItem {
    /// What a row made is a name (a file, a page, a note), never what was found: one line of
    /// at most this many characters.
    public static let maxNameCharacters = 120

    static func name(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return t.count > maxNameCharacters ? String(t.prefix(maxNameCharacters - 1)) + "…" : t
    }
}

/// One line per task for the UI (the bubble's "+N", the menu bar list).
public struct TaskSummary: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var label: String
    public var text: String
    public var status: TaskStatus
    public var detail: String?
    /// The request alone, for the capsule's one line (`text` has the changes too).
    public var title: String
    /// "2 of 4 parts done", with a checklist.
    public var progress: String?
    /// The checklist, one line per part, for the capsule's card.
    public var parts: [ChecklistItem]
    public var endedAt: Date?
    /// The last thing it did that shows, and when (realtime X1).
    public var outcome: String?
    public var outcomeAt: Date?
    /// While it runs: the step in progress (or what holds it in place of one, `busyWith`) and the
    /// model's latest line.
    public var step: String?
    public var nowDoing: String?
    /// What holds it now that is not a step: a wait with its reason, a check, a reading.
    public var busyWith: String?
    /// The question it waits on the user for, when it is the one asked now (not set aside).
    public var asks: OpenQuestion?
    /// Why it is paused, when it is.
    public var pause: PauseKind?
    /// A wait in progress: what for, and until when.
    public var waitingFor: String?
    public var waitUntil: Date?
    /// The task's own number: its row's number while it has no list.
    public var number = 0
    /// The numbers of the tasks it comes after ("After 2 and 3").
    public var after: [Int] = []
    /// Why it cannot run: what it comes after did not finish, or is gone.
    public var blocked: String?
    /// The full result, for a click on the row.
    public var result: String?
    public var createdAt = Date.distantPast
    /// The titles of the task's findings, by number: what a done row's `evidence` points at.
    public var sources: [Int: String] = [:]
    /// Not a task: the request that did not fit ("List full").
    public var listFull = false
    /// What "done" means for it: the heading of its box.
    public var brief: TaskBrief?
    /// A step left out of a task with no rows, and why.
    public var leftOut: String?
    /// A finished task's gap: what is missing or was left out. Its row says "done, with gaps".
    public var gap: String?
    /// Several tasks work at once and this one has the pointer and keyboard now.
    public var hasHands = false
    /// It is ready and waits for a free place: this many tasks work already.
    public var waitsForPlace: Int?
    public init(id: UUID, label: String, text: String, status: TaskStatus, detail: String?, title: String? = nil,
                progress: String? = nil, parts: [ChecklistItem] = [], endedAt: Date? = nil, outcome: String? = nil,
                outcomeAt: Date? = nil, step: String? = nil, nowDoing: String? = nil, pause: PauseKind? = nil) {
        self.id = id
        self.label = label
        self.text = text
        self.status = status
        self.detail = detail
        self.title = title ?? text
        self.progress = progress
        self.parts = parts
        self.endedAt = endedAt
        self.outcome = outcome
        self.outcomeAt = outcomeAt
        self.step = step
        self.nowDoing = nowDoing
        self.pause = pause
    }
}

/// The list Fasty keeps in code, not in the model's memory (plan 4.5).
public struct TaskList: Sendable, Codable, Equatable {
    public private(set) var items: [TaskItem] = []
    /// Held after "stop" or "no": queued tasks wait for "continue".
    public var held = false
    /// Tasks held one by one: a new request after Stop runs at once, but these keep waiting for
    /// "continue" (review P0.7). Optional so lists saved before this still load.
    private var heldSet: Set<UUID>?
    public var heldIDs: Set<UUID> { heldSet ?? [] }
    private var counter = 0
    /// The shape this list was saved in. Nil: before rows were numbered across tasks.
    private var version: Int?
    /// Requests for a set time, oldest due first. Optional so lists saved before this still load.
    private var laterSet: [LaterRequest]?
    public var later: [LaterRequest] { laterSet ?? [] }

    public mutating func addLater(_ r: LaterRequest) {
        laterSet = (later + [r]).sorted { $0.due < $1.due }
    }

    @discardableResult
    public mutating func removeLater(_ id: UUID) -> LaterRequest? {
        guard let r = later.first(where: { $0.id == id }) else { return nil }
        laterSet = later.filter { $0.id != id }
        return r
    }

    /// A new task runs ahead of the held ones: the list may move, but each held task stays held.
    public mutating func holdAside() {
        if held { heldSet = heldIDs.union(items.filter { $0.status == .queued || $0.status == .paused }.map(\.id)) }
        held = false
    }

    /// "Continue" for the held tasks: all of them may run again.
    public mutating func releaseHeld() {
        held = false
        heldSet = nil
    }

    public static let maxQueued = 8
    /// Kept a week (MEMORY 3): a long task paused for the weekend keeps its checklist and findings.
    public static let keepFor: TimeInterval = 7 * 24 * 3600

    public init() { version = Self.currentVersion }

    public enum AddResult: Sendable, Equatable {
        case added(UUID)
        /// The same request was already waiting, or the recogniser repeated itself.
        case merged(UUID)
        case full
    }

    public subscript(id: UUID) -> TaskItem? {
        items.first { $0.id == id }
    }

    public var queued: [TaskItem] { items.filter { $0.status == .queued } }
    /// The oldest running task. Several can run at once (`runningAll`).
    public var running: TaskItem? { items.first { $0.status == .running } }
    public var runningAll: [TaskItem] { items.filter { $0.status == .running } }
    public var unfinished: [TaskItem] { items.filter { !$0.status.isFinal } }

    /// The question the user should be answering now: the oldest waiting task whose question is not parked.
    public var openQuestion: TaskItem? {
        items.filter { $0.status == .waiting && $0.question?.parked == false }.min { ($0.question?.askedAt ?? .distantPast) < ($1.question?.askedAt ?? .distantPast) }
    }

    public var parkedQuestions: [TaskItem] {
        items.filter { $0.status == .waiting && $0.question?.parked == true }
    }

    /// Every task that waits for the answer to a question of its hands, the longest waiting
    /// first. A question set aside while another task works waits like any other: its task can
    /// be answered, and can take words, all the while.
    public var asking: [TaskItem] {
        items.filter { $0.status == .waiting && $0.question?.kind == .model }
            .sorted { ($0.question?.askedAt ?? .distantPast) < ($1.question?.askedAt ?? .distantPast) }
    }

    public var paused: TaskItem? {
        items.filter { $0.status == .paused }.max { ($0.pausedAt ?? .distantPast) < ($1.pausedAt ?? .distantPast) }
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }

    /// The request that did not fit when the list was full: shown as a row, "List full"
    /// (final plan 5.1). It goes when a request is added or the finished rows are cleared.
    public var fullNotice: String?

    public mutating func add(_ r: TaskRequest, dependsOn: UUID? = nil, parents: [UUID] = [], now: Date = Date()) -> AddResult {
        // Only the same audio heard twice is merged (the recogniser repeating itself). The same
        // short command said twice is two rows (final plan 5.2).
        if let s = r.audioStart, let overlap = items.last(where: { t in
            guard t.status != .cancelled, t.status != .failed, let a = t.audioStart, let b = t.audioEnd else { return false }
            // The same speech heard twice also has mostly the same words (review P1.2).
            let x = Set(Self.normalized(t.text).split(separator: " ")), y = Set(Self.normalized(r.text).split(separator: " "))
            let shared = Double(x.intersection(y).count) / Double(max(1, min(x.count, y.count)))
            return s < b - 0.05 && (r.audioEnd ?? s) > a && shared >= 0.5
        }) {
            return .merged(overlap.id)
        }
        guard queued.count < Self.maxQueued else {
            fullNotice = r.text
            return .full
        }
        fullNotice = nil
        counter += 1
        let after = (dependsOn.map { [$0] } ?? []) + parents.filter { $0 != dependsOn }
        var t = TaskItem(id: UUID(), number: counter, text: r.text, authority: r.authority, source: r.source,
                         snapshot: r.snapshot, dependsOn: after.first, createdAt: now)
        t.parentIDs = after.isEmpty ? nil : after
        t.audioStart = r.audioStart
        t.audioEnd = r.audioEnd
        t.heardAs = r.heardAs
        t.opening = TurnPart(words: r.text, piece: r.piece, authority: r.authority)
        t.turnText = r.turnText
        t.limitedBecause = r.authority == .weak ? r.limitedBecause : nil
        items.append(t)
        return .added(t.id)
    }

    public mutating func update(_ id: UUID, _ change: (inout TaskItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    /// Removes a task as if it was never added (a start on a sentence that was not a request).
    public mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    /// Edits a task's rows. The closure gets the list's row counter: new rows take numbers from it.
    public mutating func editRows(_ id: UUID, _ change: (inout TaskItem, inout Int) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i], &counter)
    }

    /// Moves a task to `status`, if the table of moves allows it (final plan 5.1). False: the
    /// move was refused and nothing changed.
    @discardableResult
    public mutating func setStatus(_ id: UUID, _ status: TaskStatus, reason: String? = nil, now: Date = Date()) -> Bool {
        guard let from = self[id]?.status, from.canMove(to: status) else { return false }
        update(id) { t in
            t.status = status
            if let reason { t.reason = reason }
            switch status {
            case .running:
                if t.startedAt == nil { t.startedAt = now }
                t.pause = nil
                t.pausedAt = nil
                t.question = nil
            case .done, .incomplete, .failed, .cancelled:
                t.endedAt = now
                t.question = nil
                t.clearActivity()
            case .queued, .paused, .waiting:
                t.clearActivity()
            }
        }
        return true
    }

    /// Why a queued task cannot run, or nil (final plan 5.5): a child runs only when every
    /// parent is done and its outcome exists. A parent that failed, was cancelled, ended
    /// incomplete or is gone blocks it; it is never run on a missing result.
    public func blockedReason(_ t: TaskItem) -> String? {
        for p in t.parents {
            guard let parent = self[p] else { return "What it comes after is gone" }
            switch parent.status {
            case .failed: return "\(parent.number) failed"
            case .cancelled: return "\(parent.number) was cancelled"
            case .incomplete: return "\(parent.number) is incomplete"
            case .done where parent.result == nil: return "\(parent.number) left no result"
            default: continue
            }
        }
        return nil
    }

    /// Every parent is done and left its outcome.
    public func isReady(_ t: TaskItem) -> Bool {
        t.status == .queued && !heldIDs.contains(t.id) && t.parents.allSatisfy { self[$0]?.status == .done && self[$0]?.result != nil }
    }

    /// The next task to run, or nil: the oldest ready one (final plan 5.2). A quick task that
    /// cut in, or one asked for first, goes ahead of it.
    public func next() -> TaskItem? { ready.first }

    /// Every task that can start now, in the order they start: one asked for first, then the oldest.
    public var ready: [TaskItem] {
        let all = items.filter(isReady)
        return all.filter { $0.cutIn == true } + all.filter { $0.cutIn != true }
    }

    /// What a number on the panel names: a task, or one row of a task's to-do list, with the
    /// row's revision as it is now (final plan 5.2). Resolved once; `stillFits` checks it again
    /// before it is acted on.
    public struct Target: Sendable, Equatable {
        public var task: UUID
        public var row: Int?
        public var revision: Int
        public var finished: Bool
    }

    public func target(number n: Int) -> Target? {
        for t in items {
            if let r = t.checklist?.first(where: { $0.number == n && !$0.withdrawn }) {
                let whole = t.liveRows.count <= 1 || r.number == t.number && t.checklist == nil
                return Target(task: t.id, row: whole ? nil : r.number, revision: r.revision,
                              finished: t.status.isFinal || !r.isOpen && !whole)
            }
            if t.number == n { return Target(task: t.id, row: nil, revision: t.amendments.count, finished: t.status.isFinal) }
        }
        return nil
    }

    /// The target is as it was when it was resolved: not finished since, its words not changed.
    public func stillFits(_ target: Target) -> Bool {
        guard let t = self[target.task], !t.status.isFinal else { return false }
        if let n = target.row {
            guard let r = t.checklist?.first(where: { $0.number == n && !$0.withdrawn }) else { return false }
            return r.isOpen && r.revision == target.revision
        }
        return target.finished == false
    }

    /// What "that" and "the last one" can mean, against the list as it is: the task being
    /// worked on (`current`: with several at work, the one the user spoke to last), and the
    /// newest one that is not finished. One: it is the target. Two: ask once.
    public func fitting(current: UUID? = nil) -> [TaskItem] {
        var fits: [TaskItem] = []
        if let r = current.flatMap({ self[$0] }).flatMap({ $0.status == .running ? $0 : nil }) ?? running { fits.append(r) }
        if let newest = unfinished.max(by: { $0.number < $1.number }), !fits.contains(where: { $0.id == newest.id }) { fits.append(newest) }
        return fits
    }

    /// The last task that finished, for "undo that" and "send it to Ana too".
    public var lastFinished: TaskItem? {
        items.filter { $0.status == .done }.max { ($0.endedAt ?? .distantPast) < ($1.endedAt ?? .distantPast) }
    }

    /// Unfinished tasks whose text shares words with `description` ("the calendar one"). Only
    /// words of four letters or more are compared (length, not a list of words to leave out, as
    /// `MemoryStore.contentWords`): a shared "the" or "to" names no task, and an answer that
    /// names none must pick none.
    public func matching(_ description: String) -> [TaskItem] {
        let words = Set(Self.normalized(description).split(separator: " ").map(String.init).filter { $0.count >= 4 })
        guard !words.isEmpty else { return [] }
        let scored = unfinished.map { t -> (TaskItem, Int) in
            let tw = Set(Self.normalized(t.fullText).split(separator: " ").map { String($0) })
            let hits = words.filter { w in tw.contains { $0 == w || $0.hasPrefix(w) || w.hasPrefix($0) && $0.count >= 4 } }.count
            return (t, hits)
        }.filter { $0.1 > 0 }
        guard let best = scored.map(\.1).max() else { return [] }
        return scored.filter { $0.1 == best }.map(\.0)
    }

    /// Cancels every queued task; returns how many.
    @discardableResult
    public mutating func clearQueued(now: Date = Date()) -> Int {
        let ids = queued.map(\.id)
        // Cleared tasks are removed outright: the user's words are not kept in the saved list
        // (plan section 6, rule 7).
        items.removeAll { ids.contains($0.id) }
        held = false
        heldSet = nil
        return ids.count
    }

    /// "Clear finished": tasks that are over leave the list. One that an unfinished task comes
    /// after stays: its outcome is still needed (final plan 5.5). Returns how many left.
    @discardableResult
    public mutating func clearFinished() -> Int {
        let needed = Set(unfinished.flatMap(\.parents))
        let before = items.count
        items.removeAll { $0.status.isFinal && !needed.contains($0.id) }
        fullNotice = nil
        return before - items.count
    }

    /// Drop finished tasks older than a week and keep the list short. An unfinished task is
    /// never removed by age, and neither is one an unfinished task comes after: its outcome is
    /// still needed (final plan 5.5).
    public mutating func prune(now: Date = Date()) {
        let needed = Set(unfinished.flatMap(\.parents))
        items.removeAll { t in
            guard t.status.isFinal, !needed.contains(t.id) else { return false }
            return now.timeIntervalSince(t.endedAt ?? t.createdAt) > Self.keepFor
        }
        let finished = items.filter { $0.status.isFinal && !needed.contains($0.id) }
        if finished.count > 60 {
            let drop = Set(finished.prefix(finished.count - 60).map(\.id))
            items.removeAll { drop.contains($0.id) }
        }
    }

    /// Every task, in the order it was made: the panel shows the list as it is.
    public func summaries() -> [TaskSummary] {
        var all = taskSummaries()
        if let words = fullNotice {
            var s = TaskSummary(id: Self.fullNoticeID, label: "full", text: words, status: .cancelled, detail: "Finish or clear some first", title: words)
            s.number = counter + 1
            s.listFull = true
            all.append(s)
        }
        return all
    }

    /// The id of the "List full" row: it is no task.
    public static let fullNoticeID = UUID(uuidString: "00000000-0000-0000-0000-00000000F011")!

    private func taskSummaries() -> [TaskSummary] {
        items.map { t in
            var detail = t.reason
            if t.status == .waiting { detail = t.question?.text }
            if t.status == .done || t.status == .incomplete { detail = t.result?.summary ?? t.reason }
            // What it is doing shows only while it runs (it may have been paused in a step).
            let running = t.status == .running
            let nowDoing = running ? t.nowDoing : nil
            var s = TaskSummary(id: t.id, label: t.label, text: t.fullText, status: t.status, detail: detail, title: t.text,
                                progress: t.progress, parts: t.checklist ?? [], endedAt: t.endedAt, outcome: t.outcome,
                                outcomeAt: t.outcomeAt, step: running ? t.busyWith ?? t.step : nil, nowDoing: nowDoing,
                                pause: t.status == .paused ? t.pause : nil)
            if t.status == .waiting, t.question?.parked != true { s.asks = t.question }
            if running {
                s.busyWith = t.busyWith
                s.waitingFor = t.waitingFor
                s.waitUntil = t.waitUntil
                // The row being worked on: the first one still open.
                if let i = s.parts.firstIndex(where: \.isOpen) { s.parts[i].status = .working }
            }
            s.number = t.number
            s.createdAt = t.createdAt
            s.result = t.result?.summary
            s.after = t.parents.compactMap { self[$0]?.number }
            if t.status == .queued { s.blocked = blockedReason(t) }
            for f in t.found ?? [] { if let n = f.number { s.sources[n] = f.title } }
            s.brief = t.brief
            s.leftOut = t.leftOut
            if t.status == .done, let g = t.result?.gap, !g.isEmpty { s.gap = g }
            return s
        }
    }

    // MARK: Persistence (plan 4.5): the user's own words and what the tasks found, in Fasty's
    // support folder, kept a week, sealed with the same Keychain key as the memory (AES-GCM).

    /// The saved list's shape. 2: rows are numbered across tasks and have ids.
    static let currentVersion = 2

    /// A list saved by an older build becomes the current shape (final plan 5.1): its rows were
    /// numbered 1, 2, 3 inside each task; now the first takes the task's number and the others
    /// new numbers after every number given so far.
    mutating func migrate() {
        guard (version ?? 1) < Self.currentVersion else { return }
        for i in items.indices {
            guard var rows = items[i].checklist, !rows.isEmpty else { continue }
            for r in rows.indices {
                if r == 0 {
                    rows[r].number = items[i].number
                } else {
                    counter += 1
                    rows[r].number = counter
                }
            }
            items[i].checklist = rows
        }
        version = Self.currentVersion
    }

    public func save(to url: URL, key: SymmetricKey? = nil) {
        guard let plain = try? JSONEncoder().encode(self) else { return }
        let data = key.map { k in (try? AES.GCM.seal(plain, using: k).combined) ?? nil } ?? plain
        guard let data else { return }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? data.write(to: url, options: [.atomic])
        }
    }

    /// Loads the list. A task that was running is now paused as interrupted: it may be partly done.
    /// A list saved before sealing (plain JSON) is read too, and sealed at the next save.
    public static func load(from url: URL, key: SymmetricKey? = nil, now: Date = Date()) -> TaskList? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let opened = key.flatMap { k in (try? AES.GCM.SealedBox(combined: data)).flatMap { try? AES.GCM.open($0, using: k) } }
        guard var list = try? JSONDecoder().decode(TaskList.self, from: opened ?? data) else { return nil }
        list.migrate()
        list.prune(now: now)
        // Audio times count from when the microphone opened, so they mean nothing after a
        // relaunch: kept, a new request at the same second would be taken for a repeat of an
        // old task and never run.
        for t in list.items where t.audioStart != nil || t.audioEnd != nil {
            list.update(t.id) {
                $0.audioStart = nil
                $0.audioEnd = nil
            }
        }
        for t in list.items where t.now != nil {
            list.update(t.id) { $0.clearActivity() }
        }
        // An outward step saved as intended with no outcome may have gone out (final plan 5.5):
        // it is reconciled before anything repeats it.
        for t in list.items where t.outward?.contains(where: { $0.state == .intended }) == true {
            list.update(t.id) { t in
                t.outward = t.outward?.map { o in
                    var o = o
                    if o.state == .intended { o.state = .unknown }
                    return o
                }
            }
        }
        for t in list.items where t.status == .running {
            list.update(t.id) {
                $0.status = .paused
                $0.pause = .interrupted
                $0.pausedAt = now
                $0.reason = "Fasty quit while this ran; it may be partly done"
            }
        }
        return list
    }
}

/// Compares two versions of spoken words on what matters for a send: capitalised names,
/// numbers and email addresses (voice plan 6.3).
public enum HeardCheck {
    public static func keyTokens(_ s: String) -> Set<String> {
        var out = Set<String>()
        for raw in s.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let w = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".!?\"'()"))
            guard !w.isEmpty else { continue }
            if w.contains("@") || w.contains(where: \.isNumber) { out.insert(w.lowercased()); continue }
            if let f = w.first, f.isUppercase, w.count > 1 { out.insert(w.lowercased()) }
        }
        return out
    }

    /// A first word that only differs by its capital ("Send" vs "send") is ignored; a first word
    /// that differs ("Ravi" vs "Robbie") counts.
    public static func differs(_ a: String, _ b: String) -> Bool {
        let first: (String) -> String = { $0.split(separator: " ").first.map { String($0).lowercased() } ?? "" }
        var ka = keyTokens(a), kb = keyTokens(b)
        if first(a) == first(b) {
            ka.remove(first(a)); kb.remove(first(b))
        } else {
            // Different first words: compare them too, whatever their case.
            ka.insert(first(a)); kb.insert(first(b))
        }
        return ka != kb && !(ka.isEmpty && kb.isEmpty)
    }
}
