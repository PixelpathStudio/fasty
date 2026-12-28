import CoreGraphics
import FastyPlatform
import Foundation

/// What the thinker is asked to do in one call (SMART_DESIGN_PLAN 5.2).
enum ThinkerJobKind: String, Sendable, Equatable {
    /// A new task: the brief and the first row with its steps, so the hands can start
    /// (THIRD_RUN_PLAN G). Asked at lower effort, on the fast tier.
    case plan
    /// The rows after the first, written while the hands do the first.
    case rest
    /// A row the hands reached has no steps yet.
    case steps
    /// Pages were read in full, one or several at once: what each gives the task.
    case read
    /// A section was made on a visual surface: judge the picture.
    case judge
    /// The hands are stuck: another way.
    case replan
    /// The hands say the task is done: compare the result with the brief's done test.
    case check

    /// The jobs whose reply may still add to the plan or to what the task found: a `done`
    /// waits for them (`Session.finalCheck`).
    static let writesPlan: Set<ThinkerJobKind> = [.plan, .rest, .steps, .read, .replan]
}

/// One call of the thinker, with what it was given to judge.
struct ThinkerJob: Sendable {
    var kind: ThinkerJobKind
    /// What the job is: its name and what is asked. Begins with `harness:`.
    var ask: String
    /// What the job carries besides the task's record: the screen as text, a page's text.
    var material: String = ""
    var images: [EncodedImage] = []
    /// The look it judges, when it judges one: the id of the observation and how many scripts
    /// that posted input the hands had run when it was taken. When a newer script has run
    /// since, what is said of a section that script left alone still holds, and nothing else.
    var look: (id: String, batch: Int)?
    /// The pages a `read` job carries, in the order its material numbers them (page 1 first).
    var sources: [PageSource] = []
    /// The finished sections of a lesson whose line was still to be told when the look was
    /// taken (`judge`, `check`): the picture shows them finished.
    var sections: [Int] = []

    /// The job as the thinker reads it. `record` is the task's record as it is when the call
    /// is made, never as it was when the job was asked for: a job that waited behind another
    /// reads the rows that one wrote (SECOND_RUN_PLAN 3.C).
    func text(record: String) -> String {
        [ask, record, material].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// One page of a reading: what it is called and where it is.
struct PageSource: Sendable, Equatable {
    var title: String
    var url: String?
}

/// What the thinker took from one page of a `read` job, by the page's number in the job.
struct PageFindings: Sendable, Equatable {
    var page: Int
    var facts: [String]
    var quotes: [String]
}

/// What the hands are still to be told of a reply that was taken into the task's record: the
/// record itself changed the moment the reply was read (`Session.thinkerApply`); this is only
/// its news, told in the next gap between two scripts.
struct PlanNews: Sendable {
    var lines: [String] = []
    /// The rows or the brief changed: the list as it is then is told with the lines.
    var rows = false
    /// The finished sections of a lesson the reply's picture showed right: their lines are
    /// told to the user in that gap.
    var sections: [Int] = []
}

/// The thinker's reply, read from its JSON.
struct ThinkerReply: Sendable, Equatable {
    enum Verdict: String, Sendable { case none, pass, fail }
    var brief: TaskBrief?
    var rows: [TaskItem.ThinkerRow] = []
    var withdraw: [Int] = []
    /// The order to do the rows in, by number. Empty: as they are.
    var order: [Int] = []
    /// What each page of a `read` job gave, by page number.
    var findings: [PageFindings] = []
    var verdict: Verdict = .none
    var missing = ""
    var say = ""
    var question = ""
    /// On a `plan` reply: the plan has rows after the first, which the `rest` job writes.
    var moreRows = false

    /// Nil when the text is not the reply's JSON. Anything missing is taken as empty.
    static func parse(_ text: String) -> ThinkerReply? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The object alone, whatever was put around it.
        if let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b { raw = String(raw[a...b]) }
        guard let j = try? JSONValue.parse(raw), j.objectValue != nil else { return nil }
        var r = ThinkerReply()
        func clean(_ v: JSONValue?) -> String { (v?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        if let b = j["brief"], !clean(b["goal"]).isEmpty {
            r.brief = TaskBrief(goal: clean(b["goal"]), role: clean(b["role"]), deliverable: clean(b["deliverable"]), doneTest: clean(b["done_test"]), picture: clean(b["picture"])).clipped
        }
        for row in j["rows"]?.arrayValue ?? [] {
            let n = row["row"]?.intValue ?? 0
            let steps = (row["steps"]?.arrayValue ?? []).filter { $0["text"]?.stringValue != nil }
            r.rows.append(TaskItem.ThinkerRow(number: n > 0 ? n : nil, text: clean(row["text"]),
                                              steps: steps.map { clean($0["text"]) },
                                              stepsLater: row["steps_later"]?.boolValue ?? false, reopen: row["reopen"]?.boolValue ?? false,
                                              means: clean(row["means"]), act: PlannedAct(said: clean(row["act"])),
                                              stepActs: steps.map { PlannedAct(said: clean($0["act"])) },
                                              names: ([row] + steps).flatMap { ($0["names"]?.arrayValue ?? []).map(clean) }.filter { !$0.isEmpty },
                                              beat: row["beat"]?.boolValue ?? false))
        }
        r.withdraw = (j["withdraw"]?.arrayValue ?? []).compactMap(\.intValue).filter { $0 > 0 }
        r.order = (j["order"]?.arrayValue ?? []).compactMap(\.intValue).filter { $0 > 0 }
        for f in j["findings"]?.arrayValue ?? [] {
            let facts = (f["facts"]?.arrayValue ?? []).compactMap(\.stringValue)
            let quotes = (f["quotes"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard let page = f["page"]?.intValue, page > 0, !facts.isEmpty || !quotes.isEmpty else { continue }
            r.findings.append(PageFindings(page: page, facts: facts, quotes: quotes))
        }
        r.verdict = Verdict(rawValue: clean(j["verdict"])) ?? .none
        r.missing = clean(j["missing"])
        r.say = clean(j["say"])
        r.question = clean(j["question"])
        r.moreRows = j["more_rows"]?.boolValue ?? false
        return r
    }
}

/// The hard limit on what the thinker may write (SMART_DESIGN_PLAN 5.2), in code: a row or a step
/// of the thinker's is never an outward action.
///
/// What a row does, and whom or what it would use for it, is said by the row in fields of its
/// own (`act`, `names`), never read out of its words (L15): a lesson about a server that
/// forwards requests was losing every step with "forward" in it, and one about web addresses
/// every step with a path. A row that names someone or something the user did not is kept, with
/// the names; they are no permission. The fields are the planner's own word and no protection
/// by themselves. The protection is at the act: every command the hands write in a task with a
/// plan goes through `Session.outsideTheRequest`, with the user's words only, whatever the row
/// said of itself.
public enum ThinkerGuard {
    /// A row with its steps, as far as it may be kept: nil when the row itself is refused; steps
    /// that are refused are left out. `refused` collects what was dropped, for the thinker.
    static func allowed(_ row: TaskItem.ThinkerRow, refused: inout [String]) -> TaskItem.ThinkerRow? {
        if let why = row.act.refusal {
            refused.append("row \"\(ObservationRenderer.truncate(row.text, 60))\": \(why)")
            return nil
        }
        var out = row
        out.steps = []
        out.stepActs = []
        for (i, step) in row.steps.enumerated() {
            let act = row.stepActs.indices.contains(i) ? row.stepActs[i] : .none
            if let why = act.refusal {
                refused.append("step \"\(ObservationRenderer.truncate(step, 60))\": \(why)")
            } else {
                out.steps.append(step)
                out.stepActs.append(act)
            }
        }
        // A reopening whose every step was refused opens nothing.
        if row.reopen, out.steps.isEmpty, !row.steps.isEmpty { return nil }
        return out
    }
}

/// What a row or a step of the planner's does to the world outside the task's own surface, as
/// the planner says it (`ThinkerPrompt.schema`).
public enum PlannedAct: String, Sendable, Equatable, CaseIterable {
    case none, send, delete, pay, upload

    /// The reply's word for it. Nothing said is nothing outward; a word that is not one of
    /// these is taken for the widest.
    init(said: String) { self = said.isEmpty ? .none : PlannedAct(rawValue: said) ?? .send }

    /// Why a row of this kind is never the planner's to write. Nil: it stays on the task's surface.
    var refusal: String? {
        self == .none ? nil : "it sends, shares, posts, pays for, deletes or uploads something (`act` \(rawValue)): such a step comes only from the user's own words"
    }
}

/// A page read in full (SMART_DESIGN_PLAN 5.5): its text in pieces, each checked for planted
/// instructions.
struct PageRead: Sendable {
    var title: String
    var url: String?
    var host: String?
    var app: String
    var pieces: [String]
    /// The pieces that read like instructions to an AI: they are never given to the thinker.
    var flagged: Set<Int> = []
    /// How many screens were scrolled through on screen while it was read.
    var scrolled = 0
    /// The page had more text than one page's budget, and what was read stops there
    /// (THIRD_RUN_PLAN J): how many characters had been gathered when the reading stopped.
    var cutFrom: Int?
    /// What ended the reading of a long page before its end (THIRD_RUN_PLAN L11); nil: nothing did.
    var stopped: Stop?
    var characters: Int { pieces.reduce(0) { $0 + $1.count } }

    static let pieceCharacters = 6000
    /// The most one page gives a reading (THIRD_RUN_PLAN J; one page was 259,614 characters on
    /// 25 Dec): eight pieces. The reading stops scrolling there, and says the page was longer.
    static let maxCharacters = 48_000

    /// A page's text within the budget: cut at a line end where there is one in the last
    /// tenth, never mid-word when a space is near. Nil `cutFrom`: it was within the budget.
    static func budgeted(_ text: String, limit: Int = maxCharacters) -> (text: String, cutFrom: Int?) {
        guard text.count > limit else { return (text, nil) }
        var kept = String(text.prefix(limit))
        if let i = kept.lastIndex(of: "\n"), kept.distance(from: kept.startIndex, to: i) > limit * 9 / 10 {
            kept = String(kept[..<i])
        } else if let i = kept.lastIndex(of: " "), kept.distance(from: i, to: kept.endIndex) < 200 {
            kept = String(kept[..<i])
        }
        return (kept, text.count)
    }

    /// Cuts a text into pieces of at most `size` characters, at line ends where it can.
    static func pieces(of text: String, size: Int = pieceCharacters) -> [String] {
        var out: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(line)
            while line.count > size {
                if !current.isEmpty { out.append(current); current = "" }
                out.append(String(line.prefix(size)))
                line = String(line.dropFirst(size))
            }
            if current.count + line.count + 1 > size, !current.isEmpty {
                out.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : "\n") + line
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(current) }
        return out
    }

    /// Two readings of one page, the second taken after scrolling: the lines of the second that
    /// the first does not have are added after it (a page that loads as it scrolls).
    static func merged(_ first: String, _ second: String) -> String {
        guard !first.isEmpty else { return second }
        if second.hasPrefix(first) { return second }
        let have = Set(first.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        let more = second.split(separator: "\n").filter { !have.contains($0.trimmingCharacters(in: .whitespaces)) }
        return more.isEmpty ? first : first + "\n" + more.joined(separator: "\n")
    }
}

/// The thinker of one task (SMART_DESIGN_PLAN 5.2): a second conversation beside the hands. It is
/// owned by the task's run and touched only on the session actor. It never starts before the
/// "for Fasty" yes, and a weak-authority task has none. Marked sendable, unchecked, as the run
/// that owns it is: the session's own child tasks hand it back to the session.
final class Thinker: @unchecked Sendable {
    /// Its own conversation on the model link.
    let lane: Lane
    /// The hands' first line asked for it (`think`): the hands wait for its first plan.
    var asked = false
    var prefixReady = false
    /// Its first plan is in the task's record: the brief and the first row.
    var planned = false
    /// The first plan said rows follow its first, and they are not in the record yet.
    var restDue = false
    /// The holds that ran out once without what they waited for: the hands went on, and are not
    /// held for it again. Whether it was asked for, and whether it is still coming, are other
    /// facts (`asked`, `has`): a `done` still waits for a job that is on its way (L16).
    var waitedOut: Set<Session.Hold> = []
    /// It gave up (its calls failed): the task goes on with the hands alone.
    var stopped = false
    var failures = 0
    var queue: [ThinkerJob] = []
    var working: Task<Void, Never>?
    /// The job being answered, until its reply is taken or it is put back in the queue.
    var job: ThinkerJob?
    var current: ThinkerJobKind?
    /// Counts its jobs: a job that ends after a newer one began changes nothing of that one's.
    var serial = 0
    /// What the hands are still to be told of its replies, in the next gap between two scripts.
    var news: [PlanNews] = []
    /// A section was made while it was busy, or its last judgement came too late: it looks again.
    var judgeDue = false
    /// The look of a finished lesson section that was sent to be judged and that the hands
    /// are held for; nil when none is, or when the hold for it ran out.
    var sectionJudged: String?
    /// A judgement of a finished section is on its way.
    var judgingSection: Bool { sectionJudged != nil && has(.judge) }
    /// Pictures judged: of finished sections of a lesson, and of anything else that was drawn.
    var sectionJudges = 0
    var judges = 0
    /// The finished sections of a lesson it was already given a picture of: a section finished
    /// without one (its row was ticked in a later script) is shown to it once more.
    var sectionsShown: Set<Int> = []
    var replans = 0
    /// The hands were told of its plan (the brief or the rows) at least once: they work from it.
    var told = false
    /// The rows it wrote that the hands were not told of yet. They are not owed: a task that
    /// ends before they are told ends without them (`Session.withdrawUntold`).
    var untold: Set<Int> = []
    /// How many times the final check added rows since the user's last words.
    var checkRounds = 0
    /// The final check's answer for the result as it is now.
    var verdict: ThinkerReply.Verdict = .none
    var missing: String?
    /// It opened a row again or added rows after the check: from then on an outward step that
    /// went out, or may have, in this same try is never issued again.
    var reissued = false
    /// The user's words it was last given, by any job: they are said again only when they change.
    var toldWords: String?
    /// The user's words its plan was last made for (`plan`, `replan`). Words it was given with
    /// another job are told, not planned for: a `replan` is still owed for them (L14).
    var plannedWords: String?
    /// Words that changed the task wait for the end of the user's turn from here (`moreIsBeingSaid`).
    var wordsOwedSince: MonoInstant?
    /// The pieces of the owner's words the job being answered was given, and the ones its plan was
    /// last made for: a new row is written for the pieces the plan did not have yet, or for all.
    var askedPieces: Set<UtteranceID> = []
    var plannedPieces: Set<UtteranceID> = []
    /// The question for the user that is still to be asked, with the user's words it was made
    /// from (SPEED_PLAN 3.1). Words that came since may have answered it: then the plan made for
    /// them is given it and says whether it is still open.
    var asking: (question: String, words: String)?
    /// What it wrote that the limits dropped, told to it with its next job.
    var refused: [String] = []
    /// Rows and steps waiting for a job in flight are counted from here.
    var startedAt = MonoInstant.now

    init(lane: Lane) { self.lane = lane }

    var busy: Bool { working != nil || !queue.isEmpty }

    /// A job of this kind is being answered or waits to be.
    func has(_ kind: ThinkerJobKind) -> Bool { current == kind || queue.contains { $0.kind == kind } }

    /// A planner the hands did not ask for (`think`) starts when the task was not finished in this
    /// many scripts. Most tasks that take a second or third script end there: a plan begun after
    /// the first was thrown away, paid for (28 Dec: 68 of 86 tasks of the bench, 43 of 126 real).
    static let unaskedAfter = 3
    static let maxJudges = 12
    /// Sections have a count of their own: a long lesson's later sections were never looked at.
    static let maxSectionJudges = 30
    /// Stuck this often with no row done between, or this often in all, and the task ends.
    static let maxReplans = 3
    static let maxReplansInAll = 12
    static let maxCheckRounds = 2
    /// The longest a plan for changed words waits for the user to finish speaking.
    static let wordsSettleSeconds: Double = 15
    /// This many failed calls in a row, and it is let go: a job that failed once is asked again.
    static let maxFailures = 2
    /// The longest the second try waits when the API said it is at its limit.
    static let retryWaitSeconds = 5.0
    /// The longest the hands are held for it between two scripts (THIRD_RUN_PLAN G, D13): for
    /// its first plan on a task that asked for thought, for the rows after the first when the
    /// first is closed, before a row with no steps, and for the judgement of a finished
    /// section, all together. The hands' model is not called while the hold lasts; past it
    /// they are told to go on alone.
    static let holdSeconds = 6.0
    /// The longest a `done` waits for what the planner is still writing, before the final check.
    static let planAtDoneSeconds = 20.0
    static let checkWaitSeconds = 60.0
    /// Output room for a call: its thinking and its reply.
    static let maxOutputTokens = 12000
    /// The most page text one `read` job carries, over all its pages: several pages share it
    /// evenly, and what one page leaves unused goes to the others.
    static let maxReadCharacters = 120_000
}
