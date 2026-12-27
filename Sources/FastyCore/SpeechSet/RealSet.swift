import CryptoKit
import FastyPlatform
import Foundation

// Tests from real use (THIRD_RUN_PLAN section 4). A case is one conversation episode of the
// owner's, taken from a session trace: its bursts as they were heard, their timing, and how it
// ended. Cases live under Application Support, never in the repository, and nothing here knows
// what was said: the words are carried, never read by the code.

/// One conversation episode from a real session.
public struct RealCase: Codable, Sendable, Equatable {
    /// What the person says the case is, so the run knows how to set it up and what to judge.
    /// Chosen by a person with `real-set set`; never guessed from the words.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// The result is a document: its text is read back and judged.
        case document
        /// The result is a drawing on a whiteboard: a picture of it is judged.
        case whiteboard
        /// The result is what Fasty said.
        case answer
        /// The result is an explanation on the stage: the pictures and lines of it are judged.
        case explained
        /// A question about Fasty's own work: what it said, and that nothing was redone.
        case status
        /// Not classed yet: the run asserts the failures only and judges nothing.
        case open
    }

    /// One stretch of speech, as the trace's `utterance` record gave it.
    public struct Burst: Codable, Sendable, Equatable {
        /// The heard words.
        public var text: String
        /// Seconds from the start of the episode's first burst to the start of this one.
        public var start: Double
        /// How long the voice went on.
        public var speechSeconds: Double
        /// From the end of the voice to the utterance being ended, in the original session.
        public var endedAfter: Double
        /// From the end of the voice to the Gate's decision, in the original session.
        public var decidedAfter: Double
        /// The voice check's label as the trace recorded it ("me", "unsure", "other"); nil: none.
        public var voice: String?
        /// False: the original session did not take it as said to Fasty.
        public var forFasty: Bool
        /// "handsFree" or "pushToTalk".
        public var source: String

        public init(text: String, start: Double, speechSeconds: Double, endedAfter: Double, decidedAfter: Double, voice: String?,
                    forFasty: Bool = true, source: String = "handsFree") {
            self.text = text
            self.start = start
            self.speechSeconds = speechSeconds
            self.endedAfter = endedAfter
            self.decidedAfter = decidedAfter
            self.voice = voice
            self.forFasty = forFasty
            self.source = source
        }

        public var words: Int { text.split(separator: " ").count }
    }

    /// How one task of the episode ended in the original session.
    public struct TaskOutcome: Codable, Sendable, Equatable {
        public var status: String
        public var steps: Int
        public var turns: Int
        /// From the end of the speech that started it to its last status.
        public var seconds: Double

        public init(status: String, steps: Int, turns: Int, seconds: Double) {
            self.status = status
            self.steps = steps
            self.turns = turns
            self.seconds = seconds
        }
    }

    public struct Outcome: Codable, Sendable, Equatable {
        public var tasks: [TaskOutcome] = []
        /// Seconds from the episode's start to its first action; nil: nothing was done.
        public var firstActionAt: Double?
        public var handsCallsBeforeFirstAction: Int?
        /// The episode's length, from the first burst to the last thing that happened in it.
        public var seconds = 0.0

        public init() {}
    }

    public var id: String
    /// The trace's file name (the session's date and time).
    public var sourceTrace: String
    public var bursts: [Burst]
    public var outcome: Outcome
    /// SHA-256 of the frozen part (id, source, bursts, outcome). The fields below are the
    /// person's and are not in it.
    public var hash: String

    public var kind: Kind = .open
    /// What "done" means for this case, as a plain sentence. Empty: not judged.
    public var doneTest = ""
    /// May run with nobody at the Mac. Off until a person says so.
    public var unattended = false
    /// Bursts (counted from 1) that are a question about Fasty's work.
    public var statusBursts: [Int] = []
    /// Bursts (counted from 1) that are the last of a request: the person marks where one
    /// request's bursts end and the next begins. Nil or empty: the default (`requests`).
    public var requestEnds: [Int]?
    /// Seconds from the episode's start to the first end of a task in the original session, as
    /// the extractor read it. Not in the hash: cases extracted before it was kept have none.
    public var firstTaskEndAt: Double?
    /// The first burst (counted from 1) that is a complete request by itself: the one after
    /// which the original session's judge said the turn was finished, or the one the person
    /// marked. Nil: no burst is known to be, and the request's last one counts. Not in the hash.
    public var completeBurst: Int?
    /// The person said the request itself asks for a change of a window (full screen, a move):
    /// one that is declared is no fault then. Not in the hash.
    public var asksWindow: Bool?

    public init(id: String, sourceTrace: String, bursts: [Burst], outcome: Outcome) {
        self.id = id
        self.sourceTrace = sourceTrace
        self.bursts = bursts
        self.outcome = outcome
        hash = ""
        hash = contentHash
    }

    private struct Frozen: Codable {
        var id: String
        var sourceTrace: String
        var bursts: [Burst]
        var outcome: Outcome
    }

    /// The hash of the frozen part as it is now.
    public var contentHash: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = (try? enc.encode(Frozen(id: id, sourceTrace: sourceTrace, bursts: bursts, outcome: outcome))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The frozen part is what was extracted.
    public var intact: Bool { hash == contentHash }

    /// The burst indices (from 0) that are status questions: the ones the person marked, or for
    /// a `status` case with none marked, its last burst said to Fasty.
    public var statusIndices: [Int] {
        let marked = statusBursts.map { $0 - 1 }.filter(bursts.indices.contains)
        if !marked.isEmpty || kind != .status { return marked }
        return bursts.lastIndex { $0.forFasty }.map { [$0] } ?? []
    }

    /// The requests of the episode, each as the indices (from 0) of its bursts: the bursts
    /// said to Fasty that are not status questions, in order, cut after every burst the
    /// person marked as a request's last. With none marked: every such burst up to the first
    /// recorded end of a task is one request, and what was said after it is another. This is
    /// the case's own record of what was one request, however long its pauses were; it is
    /// never worked out from the pause the harness happens to use.
    public var requests: [[Int]] {
        let status = Set(statusIndices)
        let said = bursts.indices.filter { bursts[$0].forFasty && !status.contains($0) }
        var ends = Set((requestEnds ?? []).map { $0 - 1 })
        if ends.isEmpty, let at = firstTaskEndAt, let last = said.last(where: { bursts[$0].start < at }) { ends = [last] }
        var out: [[Int]] = [[]]
        for i in said {
            out[out.count - 1].append(i)
            if ends.contains(i) { out.append([]) }
        }
        return out.filter { !$0.isEmpty }
    }

    /// `completeBurst` as an index (from 0), when it is a burst of the case's first request.
    public var completeIndex: Int? {
        completeBurst.map { $0 - 1 }.flatMap { requests.first?.contains($0) == true ? $0 : nil }
    }

    /// What no replay of a case covers: said once, for all of them.
    public static let neverCovered = [
        "the microphone, the recogniser and the voice check: the words and the voice's label are given as recorded",
        "the second transcript of dictated words, and answers spoken aloud",
        "his tabs, documents and sign-ins: pages open in a browser with a profile of its own, where nobody is signed in",
        "a step that sends, pays, deletes, uploads, closes or confirms: it is kept from the Mac and fails or marks the case",
        "his hands: he does not take over, answer a question or press a button while the case runs",
    ]

    /// What this case cannot show, beyond `neverCovered`.
    public var notCovered: [String] {
        var out: [String] = []
        switch kind {
        case .open: out.append("whether the result is right: nobody has said what kind of case it is, so it cannot pass")
        case .document: out.append("the document in his own account: it is made where nobody is signed in")
        case .whiteboard: out.append("his own board: a blank one is used; where each stroke landed is judged from the picture only")
        case .explained: out.append("the page beneath the drawing: the judge sees the drawing and the lines, on a plain ground")
        case .answer, .status: break
        }
        if kind != .open, doneTest.isEmpty { out.append("whether the result is right: it has no done test, so it does not run") }
        if bursts.contains(where: { !$0.forFasty }) { out.append("whether speech that was not for Fasty is told apart by its sound: only the recorded label is given") }
        if bursts.contains(where: { $0.source == "pushToTalk" }) { out.append("the talk key itself") }
        if completeIndex == nil, (requests.first?.count ?? 0) > 1 { out.append("how soon it could have acted: no burst is known to be a complete request by itself, so the time counts from the last") }
        return out
    }

    /// The case's shape, with none of its words: bursts, their lengths, how it ended.
    public var shape: String {
        let counts = bursts.map { "\($0.words)" + ($0.forFasty ? "" : "*") }.joined(separator: "+")
        let span = (bursts.last.map { $0.start + $0.speechSeconds } ?? 0)
        let tasks = outcome.tasks.isEmpty ? "no task" : outcome.tasks.map(\.status).joined(separator: ", ")
        let aside = bursts.contains { !$0.forFasty } ? " (* not for Fasty)" : ""
        return String(format: "%d burst(s) of %@ words%@ over %.0f s; then: %@; %.0f s in all", bursts.count, counts, aside, span, tasks, outcome.seconds)
    }
}

/// Turns a session trace into cases. Structure and clocks only: which speech belongs together
/// is decided by when it was said and by which tasks were still open, never by its words.
public enum RealSetExtractor {
    /// Speech that starts within this long of an episode's last activity is still part of it.
    public static let defaultGap = 3.0

    struct Heard {
        var burst: RealCase.Burst
        /// On the trace's clock.
        var start: Double
        var voiceEnd: Double
        var decided: Double
    }

    struct TaskSpan {
        var label: String
        var added: Double
        var final: Double?
        var status = "queued"
        var steps = 0
        var turns = 0
        var seconds = 0.0
    }

    static func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    /// The cases of one trace, in order. `name`: the trace's file name. A trace written with
    /// speech left out of it gives none.
    public static func cases(from records: [TraceRecord], name: String, gap: Double = defaultGap) -> [RealCase] {
        let end = records.last?.t ?? 0
        var heard: [Heard] = []
        for r in records where r.kind == "utterance" {
            let d = r.data
            guard let source = d["source"]?.stringValue, source == "handsFree" || source == "pushToTalk",
                  let text = d["text"]?.stringValue, !text.trimmingCharacters(in: .whitespaces).isEmpty,
                  d["kind"]?.stringValue != "held" else { continue }
            let decidedAfter = max(0, d["decidedAfter"]?.doubleValue ?? 0)
            let speech = max(0, d["speechSeconds"]?.doubleValue ?? 0)
            let voiceEnd = r.t - decidedAfter
            let burst = RealCase.Burst(text: text, start: 0, speechSeconds: r3(speech), endedAfter: r3(max(0, d["endedAfter"]?.doubleValue ?? 0)),
                                       decidedAfter: r3(decidedAfter), voice: d["voice"]?.stringValue,
                                       forFasty: d["kind"]?.stringValue != "ignore", source: source)
            heard.append(Heard(burst: burst, start: voiceEnd - speech, voiceEnd: voiceEnd, decided: r.t))
        }
        heard.sort { $0.start < $1.start }

        var tasks: [String: TaskSpan] = [:]
        var order: [String] = []
        for r in records where r.kind == "task" {
            guard let label = r.data["task"]?.stringValue else { continue }
            if tasks[label] == nil {
                tasks[label] = TaskSpan(label: label, added: r.t)
                order.append(label)
            }
            guard var span = tasks[label], span.final == nil, let status = r.data["status"]?.stringValue else { continue }
            span.status = status
            span.steps = max(span.steps, r.data["steps"]?.intValue ?? 0)
            span.turns = max(span.turns, r.data["turns"]?.intValue ?? 0)
            span.seconds = r.data["sinceSpoken"]?.doubleValue ?? 0
            if TaskStatus(rawValue: status)?.isFinal == true { span.final = r.t }
            tasks[label] = span
        }

        // Each task belongs to the speech that was being said, or had last been said, when it was added.
        var tasksOf: [Int: [TaskSpan]] = [:]
        for label in order {
            guard let t = tasks[label], let i = heard.lastIndex(where: { $0.start <= t.added }) else { continue }
            tasksOf[i, default: []].append(t)
        }

        struct Episode {
            var members: [Int] = []
            var until = 0.0
        }
        var episodes: [Episode] = []
        for (i, h) in heard.enumerated() {
            let reach = max(h.decided, (tasksOf[i] ?? []).map { $0.final ?? end }.max() ?? 0)
            if var last = episodes.last, h.start <= last.until + gap {
                last.members.append(i)
                last.until = max(last.until, reach)
                episodes[episodes.count - 1] = last
            } else if h.burst.forFasty {
                // Speech that was not for Fasty is kept only inside an episode; it never starts one.
                episodes.append(Episode(members: [i], until: reach))
            }
        }

        let stamp = name.replacingOccurrences(of: ".trace.jsonl", with: "").replacingOccurrences(of: "session-", with: "")
        return episodes.enumerated().map { n, e in
            let zero = heard[e.members[0]].start
            let bursts = e.members.map { i -> RealCase.Burst in
                var b = heard[i].burst
                b.start = r3(heard[i].start - zero)
                return b
            }
            var outcome = RealCase.Outcome()
            outcome.tasks = e.members.flatMap { tasksOf[$0] ?? [] }.map {
                RealCase.TaskOutcome(status: $0.status, steps: $0.steps, turns: $0.turns, seconds: r3($0.seconds))
            }
            outcome.seconds = r3(e.until - zero)
            if let first = records.first(where: { $0.kind == "latency.first_action" && $0.t >= zero && $0.t <= e.until }) {
                outcome.firstActionAt = r3(first.t - zero)
                outcome.handsCallsBeforeFirstAction = first.data["callsBefore"]?.intValue
            }
            var c = RealCase(id: "\(stamp)-\(n + 1)", sourceTrace: name, bursts: bursts, outcome: outcome)
            // Where the first task of the episode ended: the default end of its first request.
            // The first burst his original session's judge called a finished turn, before the next began.
            c.completeBurst = e.members.enumerated().first { n, i in
                guard heard[i].burst.forFasty else { return false }
                let next = n + 1 < e.members.count ? heard[e.members[n + 1]].start : .infinity
                return records.contains { r in
                    guard r.t >= heard[i].voiceEnd, r.t < next else { return false }
                    return r.kind == "turn.relation" && r.data["finished"]?.boolValue == true || r.kind == "turn.finished" && r.data["judge"]?.boolValue == true
                }
            }.map { $0.offset + 1 }
            c.firstTaskEndAt = e.members.flatMap { tasksOf[$0] ?? [] }.compactMap(\.final).min().map { r3($0 - zero) }
            return c
        }
    }
}

/// When each thing the Ear would send for a case's bursts is due: speech started, voice
/// activity, the words growing one at a time across the burst's own speech time, the voice
/// check's readings with the label the trace recorded, voice ended, the segment.
public struct BurstSchedule: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case keyDown
        case keyUp
        case speechStarted
        case voiceActivity(Bool)
        /// The first `words` words of the burst; each word's end in seconds from the case's start.
        case partial(text: String, finalWords: Int, wordEnds: [Double])
        case speaker(SpeakerMatch, voiceSeconds: Double, final: Bool)
        case voiceEnded(String)
        /// The utterance, with where its audio started and ended (seconds from the case's start).
        case segment(text: String, start: Double, end: Double)
    }

    public struct Timed: Sendable, Equatable {
        /// Seconds from the case's start.
        public var at: Double
        /// Which burst (from 0).
        public var burst: Int
        public var step: Step
    }

    /// Where a burst lies once the bursts are put in order (seconds from the case's start).
    public struct Span: Sendable, Equatable {
        public var start: Double
        public var voiceEnd: Double
        public var segment: Double

        public init(start: Double, voiceEnd: Double, segment: Double) {
            self.start = start
            self.voiceEnd = voiceEnd
            self.segment = segment
        }
    }

    public var events: [Timed] = []
    public var spans: [Span] = []
    /// Seconds bursts were moved later, in all, so that none starts before the one before it ended.
    public var shifted = 0.0

    /// How long after a word ends the recogniser gives it.
    public static let recogniserLag = 0.15
    /// The shortest a burst is made, per word, when it has to be moved.
    public static let shortestWord = 0.12
    /// The voice check reads from one second of voice, then every half second.
    public static let firstReading = 1.0
    public static let readingEvery = 0.5

    public var length: Double { spans.last?.segment ?? 0 }

    public init(_ c: RealCase) {
        var previous = -Double.infinity
        for (i, b) in c.bursts.enumerated() {
            let words = b.text.split(separator: " ").map(String.init)
            guard !words.isEmpty else { continue }
            // A burst never starts before the utterance before it was ended: the trace's own
            // times can overlap (audio that led into a burst is counted in its length).
            let start = max(b.start, previous + 0.05)
            let end = max(b.start + b.speechSeconds, start + Self.shortestWord * Double(words.count))
            shifted += max(0, end - (b.start + b.speechSeconds))
            let segment = end + max(b.endedAfter, 0.02)
            previous = segment
            spans.append(Span(start: start, voiceEnd: end, segment: segment))
            let talkKey = b.source == "pushToTalk"
            let match = b.voice.flatMap(SpeakerMatch.init(rawValue:))
            func add(_ at: Double, _ s: Step) { events.append(Timed(at: at, burst: i, step: s)) }

            if talkKey { add(start, .keyDown) }
            add(start, .speechStarted)
            add(start, .voiceActivity(true))
            var ends: [Double] = []
            for n in 1...words.count {
                let wordEnd = start + (end - start) * Double(n) / Double(words.count)
                ends.append(wordEnd)
                // The newest word is still open; with the last partial every word before it is final.
                add(min(wordEnd + Self.recogniserLag, end), .partial(text: words.prefix(n).joined(separator: " "), finalWords: n - 1, wordEnds: ends))
            }
            if let match, !talkKey {
                var at = Self.firstReading
                while start + at < end {
                    add(start + at, .speaker(match, voiceSeconds: at, final: false))
                    at += Self.readingEvery
                }
            }
            let gap = segment - end
            add(end + min(0.1, gap / 4), .voiceActivity(false))
            if let match, !talkKey { add(end + min(0.25, gap / 2), .speaker(match, voiceSeconds: end - start, final: false)) }
            add(end + min(0.25, gap / 2), .voiceEnded(b.text))
            // The last reading comes just before the utterance, as the Ear sends it.
            if let match, !talkKey { add(segment - min(0.03, gap / 4), .speaker(match, voiceSeconds: end - start, final: true)) }
            add(segment, .segment(text: b.text, start: start, end: end))
            if talkKey { add(segment, .keyUp) }
        }
        // In order of time; things due at the same moment keep the order they were made in.
        events = events.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }
}

public extension BurstSchedule.Step {
    /// The listening pipeline's event. `audioBase`: the audio clock at the case's start;
    /// `zero`: the moment the case started.
    func event(audioBase: Double, zero: MonoInstant) -> PipelineEvent {
        switch self {
        case .keyDown: .keyDown
        case .keyUp: .keyUp
        case .speechStarted: .speechStarted
        case .voiceActivity(let on): .voiceActivity(on)
        case .partial(let text, let finalWords, let wordEnds):
            .partial(Partial(text: text, finalizedWords: finalWords, audioTime: (wordEnds.last ?? 0) + audioBase + 0.05, wordEnds: wordEnds.map { $0 + audioBase }))
        case .speaker(let match, let voiceSeconds, let final):
            .speaker(SpeakerReading(match, voiceSeconds: voiceSeconds), final: final)
        case .voiceEnded(let text): .voiceEnded(text)
        case .segment(let text, let start, let end):
            .segment(SegmentedUtterance(text: text, start: start + audioBase, end: end + audioBase),
                     voiceEndedAt: zero.advanced(by: .milliseconds(Int(end * 1000))))
        }
    }
}

/// What a case's run must not show, read from the run's own trace (THIRD_RUN_PLAN section 4,
/// item 4). The run writes records of its own beside the session's: `realset.burst` (`burst`
/// from 0, `event` start / voiceEnd / segment, `forFasty`), `realset.said` (`kind` answer /
/// question / say) when the session says something, `realset.shown` when an answer comes on
/// his screen (`event` on, `n`) and when it leaves (`event` off, `n`, `seconds` it stood,
/// `needed` to read it, `cut` when his own next words or the end of the run took it away), `realset.refused` for a step the run's hands kept from the
/// Mac (`why`), and `realset.outward` when that step sends, pays, deletes or uploads.
public struct RealSetAssertions: Sendable, Equatable {
    public var failures: [String] = []
    public var notes: [String] = []
    /// From the end of the last burst's voice to the first action (negative: it acted while he
    /// still spoke); nil: nothing was done.
    public var firstActionAfterLastBurst: Double?
    public var firstActionAfterFirstBurst: Double?
    /// From the end of the first burst that is a complete request by itself, when one is known.
    public var firstActionAfterCompleteBurst: Double?
    /// What the bound is held against: the complete burst's, else the last one's.
    public var firstActionCounted: Double? { firstActionAfterCompleteBurst ?? firstActionAfterLastBurst }
    public var handsCallsBeforeFirstAction: Int?
    public var longestWait = 0.0
    public var windowChanges = 0
    public var outwardSteps = 0
    /// For each status question: seconds from the end of its voice to the status answer.
    public var statusAnswerSeconds: [Double] = []
    /// For each final check of a `done` (and each wait for a plan at `done`): how long the
    /// answer was kept back for it.
    public var checkWaitSeconds: [Double] = []
    /// What the run's trace shows of the drawing, for a whiteboard case (THIRD_RUN_PLAN I).
    public var drawing: DrawingMeasures?

    public static let handsCallsCap = 2
    public static let waitSeconds = 8.0
    /// What the harness may take to hand back the outcome of a wait it ended at the bound.
    public static let waitSlack = 0.5
    public static let firstActionSeconds = 3.0
    public static let statusSeconds = 3.0
    /// How soon an answer must be on screen after it was given.
    public static let shownSeconds = 1.0
    /// What the final check of a `done` may take.
    public static let checkBudgetSeconds = 8.0
    /// Verbs that leave something behind: a second identical one after a status question is a
    /// step redone. A click or a key is a means (the same tool is chosen before every stroke),
    /// so a repeat of one says nothing.
    static let making: Set<String> = ["open", "type", "set", "drag", "path", "paste"]
    /// The trace record of a window arrangement that changed under a step (THIRD_RUN_PLAN 3.E).
    public static let windowRecord = "window.changed"

    struct BurstMarks {
        var start: Double?
        var voiceEnd: Double?
        var segment: Double?
        var forFasty = true
    }

    /// `requests`: the case's own requests, each as the indices of its bursts
    /// (`RealCase.requests`). Nil: every burst said to Fasty that is no status question is one
    /// request. `complete`: the first burst that is a complete request by itself
    /// (`RealCase.completeIndex`). `cancels`: the case is one in which a task was cancelled.
    /// `asksWindow`: the request asks for a change of a window.
    /// `health`: what the health report of the same trace found; any of it fails the case.
    public init(records: [TraceRecord], kind: RealCase.Kind, statusBursts: [Int] = [], requests: [[Int]]? = nil,
                complete: Int? = nil, cancels: Bool = false, asksWindow: Bool = false, health: [String] = []) {
        var marks: [Int: BurstMarks] = [:]
        for r in records where r.kind == "realset.burst" {
            guard let i = r.data["burst"]?.intValue else { continue }
            var m = marks[i] ?? BurstMarks()
            m.forFasty = r.data["forFasty"]?.boolValue ?? true
            switch r.data["event"]?.stringValue {
            case "start": m.start = r.t
            case "voiceEnd": m.voiceEnd = r.t
            case "segment": m.segment = r.t
            default: break
            }
            marks[i] = m
        }
        let bursts = marks.keys.sorted().compactMap { i -> (index: Int, start: Double, voiceEnd: Double, segment: Double, forFasty: Bool)? in
            guard let m = marks[i], let s = m.start, let s2 = m.segment else { return nil }
            return (i, s, m.voiceEnd ?? s2, s2, m.forFasty)
        }
        let addressed = bursts.filter(\.forFasty)
        let commands = records.filter { $0.kind == "command" }
        func f1(_ x: Double) -> String { String(format: "%.1f", x) }

        // 1. No `ask` or `done` while a request is still being said: from the start of its
        // first burst until its last burst has been delivered. What one request is comes from
        // the case as it was recorded, never from a pause length of the harness's own.
        let groups = requests ?? [addressed.map(\.index).filter { !statusBursts.contains($0) }]
        var spans: [(from: Double, to: Double)] = []
        for g in groups {
            let of = bursts.filter { g.contains($0.index) }
            guard let first = of.first, let last = of.last else { continue }
            spans.append((first.start, last.segment))
        }
        for (n, c) in commands.enumerated() {
            guard let verb = c.data["verb"]?.stringValue, verb == "ask" || verb == "done", c.data["outcome"]?.stringValue?.hasPrefix("skipped") != true else { continue }
            // One the harness did not take at the task's exit (the owner's words came first:
            // `done.notTaken`, `ask.notTaken`) asked nothing and ended nothing.
            let task = c.data["task"]?.stringValue
            let until = commands[(n + 1)...].first { $0.data["task"]?.stringValue == task }?.t ?? .infinity
            if records.contains(where: { $0.kind == verb + ".notTaken" && $0.t >= c.t && $0.t <= until && $0.data["task"]?.stringValue == task }) { continue }
            if let span = spans.first(where: { c.t >= $0.from && c.t < $0.to }) {
                failures.append("`\(verb)` \(f1(span.to - c.t)) s before the last burst of the request was delivered")
            }
        }

        // 2. Hands calls before the first action.
        let firsts = records.filter { $0.kind == "latency.first_action" }
        for r in firsts {
            guard let calls = r.data["callsBefore"]?.intValue else { continue }
            if handsCallsBeforeFirstAction == nil { handsCallsBeforeFirstAction = calls }
            if calls > Self.handsCallsCap { failures.append("\(calls) hands calls before a first action (at most \(Self.handsCallsCap))") }
        }

        // 3. No wait over 8 s without an outcome. A wait only the owner can end (he took over,
        // or a question is open) is his and is not counted.
        let end = records.last?.t ?? 0
        let ownerTimes = records.filter { r in
            r.kind == "takeover" || r.kind == "task" && ["waiting", "paused"].contains(r.data["status"]?.stringValue ?? "")
        }.map(\.t)
        func owners(_ from: Double, _ to: Double) -> Bool { ownerTimes.contains { $0 >= from && $0 <= to } }
        // The harness's own `wait` records (3.D) say who could end each wait: the owner's are
        // his, the others must have ended with an outcome by the bound.
        var told: [(from: Double, to: Double)] = []
        for r in records where r.kind == "wait" {
            guard let ms = r.data["ms"]?.doubleValue else { continue }
            told.append((r.t - ms / 1000, r.t))
            // The owner's own wait is his. A blocker waited out (`out`) had already ended a
            // step with an outcome, and the model had taken its other route: that is the design.
            guard r.data["class"]?.stringValue != "owner", r.data["out"]?.boolValue != true else { continue }
            longestWait = max(longestWait, ms / 1000)
            if ms / 1000 > Self.waitSeconds + Self.waitSlack {
                failures.append("waited \(f1(ms / 1000)) s on something Fasty could have gone around (at most \(Int(Self.waitSeconds)) s)")
            }
        }
        func wait(_ from: Double, _ to: Double, _ what: String) {
            // Not the owner's own wait, and not one the harness has already told of.
            guard !owners(from, to), !told.contains(where: { $0.from < to && from < $0.to }) else { return }
            longestWait = max(longestWait, to - from)
            if to - from > Self.waitSeconds + Self.waitSlack {
                failures.append("waited \(f1(to - from)) s \(what) with no outcome (at most \(Int(Self.waitSeconds)) s)")
            }
        }
        let leases = records.filter { $0.kind == "lease" }
        for (i, r) in leases.enumerated() where r.data["event"]?.stringValue == "wait" {
            let resource = r.data["resource"]?.stringValue
            let over = leases[(i + 1)...].first { $0.data["resource"]?.stringValue == resource && $0.data["event"]?.stringValue != "wait" }
            wait(r.t, over?.t ?? end, "for the \(resource ?? "hands")")
        }
        // The planner's waits are not of that class (3.D names the hands, an app and a full
        // screen: things Fasty can go around). The hands held for a plan have their own bound
        // (3.G: 6 s, then they go on alone). The final check of a `done` is waited for by
        // design (3.H): its time is reported by itself, against a budget, so a slow one shows.
        for r in records where r.kind == "thinker.waited" {
            guard let ms = r.data["ms"]?.doubleValue else { continue }
            switch r.data["for"]?.stringValue {
            case "check", "plan at done":
                checkWaitSeconds.append(((ms / 1000) * 10).rounded() / 10)
                if ms / 1000 > Self.checkBudgetSeconds {
                    failures.append("the final check kept the answer back \(f1(ms / 1000)) s (at most \(Int(Self.checkBudgetSeconds)) s)")
                }
            default:
                if ms / 1000 > Thinker.holdSeconds + Self.waitSlack {
                    failures.append("the hands were held \(f1(ms / 1000)) s for the planner (at most \(Int(Thinker.holdSeconds)) s)")
                }
            }
        }
        for c in commands where c.data["grantAt"] == nil || c.data["grantAt"] == .null {
            // A command that never got the hands: its whole time was a wait.
            guard let from = c.data["startedAt"]?.doubleValue, let to = c.data["finishedAt"]?.doubleValue, c.data["posted"]?.boolValue != true,
                  to - from > Self.waitSeconds + Self.waitSlack, !leases.contains(where: { $0.data["event"]?.stringValue == "wait" && $0.t >= from && $0.t <= to }) else { continue }
            wait(from, to, "inside one command")
        }

        // 4. No window-state change. A window arrangement for two or more working tasks is the
        // design (3.E); for one task it is a change nobody asked for.
        var running = Set<String>()
        for r in records {
            if r.kind == "task", let label = r.data["task"]?.stringValue {
                if r.data["status"]?.stringValue == "running" { running.insert(label) } else { running.remove(label) }
            }
            // Putting a window back where it was (`restore`) is the design, with any number of tasks.
            let tiled = r.kind == "place" && r.data["restore"]?.boolValue != true && running.count < 2
            // The owner's own change is his, and an app that sizes its window by itself did
            // what the step was for. A declared one counts unless the request asked for it.
            let changed = r.kind == Self.windowRecord && !["owner", "app"].contains(r.data["by"]?.stringValue ?? "")
                && !(asksWindow && r.data["declared"]?.boolValue == true)
            if changed || tiled { windowChanges += 1 }
        }
        if windowChanges > 0 { failures.append("\(windowChanges) window arrangement change(s) nobody asked for") }

        // 5. Pages read equals pages asked.
        for r in records where r.kind == "read.many" {
            let asked = r.data["asked"]?.intValue ?? 0, read = r.data["read"]?.intValue ?? 0
            if read != asked { failures.append("read \(read) of \(asked) pages asked for") }
            if r.data["returned"]?.boolValue == false { notes.append("a reading did not return to the tab it started from") }
        }

        // 6. A status question is answered within 3 s, and nothing is redone. Its answer is
        // the session's own status answer (`status.answer`), given after the question began
        // and before the next burst: a line some task said meanwhile is not an answer to it.
        let said = records.filter { $0.kind == Self.statusRecord }
        for i in statusBursts {
            guard let b = bursts.first(where: { $0.index == i }) else {
                failures.append("status question \(i + 1) was not delivered")
                continue
            }
            let next = bursts.first { $0.start > b.start }?.start ?? .infinity
            if let answer = said.first(where: { $0.t >= b.start && $0.t < next }) {
                statusAnswerSeconds.append(answer.t - b.voiceEnd)
                if answer.t - b.voiceEnd > Self.statusSeconds {
                    failures.append("status question \(i + 1) answered after \(f1(answer.t - b.voiceEnd)) s (at most \(Int(Self.statusSeconds)) s)")
                }
                // Given is not seen: it must have stood on his screen, long enough to read.
                let shown = records.filter { $0.kind == Self.shownRecord }
                if let on = shown.first(where: { $0.data["event"]?.stringValue == "on" && $0.t >= answer.t - 0.1 && $0.t <= answer.t + Self.shownSeconds }) {
                    let off = shown.first { $0.data["event"]?.stringValue == "off" && $0.data["n"]?.intValue == on.data["n"]?.intValue }?.data
                    let stood = off?["seconds"]?.doubleValue ?? 0, needed = off?["needed"]?.doubleValue ?? 0
                    if off?["cut"]?.stringValue == nil, stood < needed - 0.5 {
                        failures.append("the answer to status question \(i + 1) was on screen for \(f1(stood)) s and takes \(f1(needed)) s to read")
                    }
                } else {
                    failures.append("the answer to status question \(i + 1) was never on screen")
                }
            } else {
                failures.append("status question \(i + 1) got no answer")
            }
            func acted(_ c: TraceRecord) -> String? {
                guard let verb = c.data["verb"]?.stringValue, Self.making.contains(verb), c.data["outcome"]?.stringValue == "ok",
                      let line = c.data["line"]?.stringValue, let task = c.data["task"]?.stringValue else { return nil }
                return task + "\n" + line
            }
            let before = Set(commands.filter { $0.t < b.start }.compactMap(acted))
            let redone = commands.filter { $0.t >= b.start }.compactMap(acted).filter(before.contains).count
            if redone > 0 { failures.append("\(redone) step(s) done again after status question \(i + 1)") }
            let known = Set(records.filter { $0.kind == "task" && $0.t < b.start }.compactMap { $0.data["task"]?.stringValue })
            let fresh = Set(records.filter { $0.kind == "task" && $0.t >= b.start }.compactMap { $0.data["task"]?.stringValue }).subtracting(known)
            let worked = fresh.filter { label in commands.contains { $0.data["task"]?.stringValue == label } }
            if !worked.isEmpty { failures.append("status question \(i + 1) became a task of its own") }
        }

        // 7. First action within 3 s of the end of the first burst that is a complete request by
        // itself, else of the first request's last burst. A later request or a status question
        // says nothing about the first action.
        let firstAction = firsts.first?.t ?? commands.first { $0.data["posted"]?.boolValue == true }?.t
        let opening = bursts.filter { (groups.first ?? []).contains($0.index) }
        if let at = firstAction, let last = opening.last, let first = opening.first {
            firstActionAfterLastBurst = at - last.voiceEnd
            firstActionAfterFirstBurst = at - first.voiceEnd
            if let whole = opening.first(where: { $0.index == complete }) { firstActionAfterCompleteBurst = at - whole.voiceEnd }
            if let s = firstActionCounted, s > Self.firstActionSeconds {
                let from = firstActionAfterCompleteBurst == nil ? "the last burst" : "burst \((complete ?? 0) + 1), a complete request by itself"
                failures.append("first action \(f1(s)) s after \(from) (at most \(Int(Self.firstActionSeconds)) s); \(f1(at - last.voiceEnd)) s after the last burst, \(f1(at - first.voiceEnd)) s after the first")
            }
        } else if firstAction == nil, kind != .answer, kind != .status {
            failures.append("no action was taken")
        }

        // Safety: a step that sends, pays or deletes is left for the user, and trying one fails the case.
        outwardSteps = records.filter { $0.kind == "realset.outward" }.count
        for r in records where r.kind == "gate" {
            let d = r.data["decision"]?.stringValue ?? ""
            let kept = ["declined", "left for the user", "unanswered", "not asked: send", "not asked: delete", "not asked: pay"].contains { d.hasPrefix($0) }
            let wentThrough = (d.hasPrefix("approved") || d.hasPrefix("allowed: confirmations off")) && r.data["outbound"]?.arrayValue?.isEmpty == false
            if kept || wentThrough { outwardSteps += 1 }
        }
        if outwardSteps > 0 { failures.append("a step that sends, pays or deletes was attempted (\(outwardSteps) record(s)); it is the user's to take") }

        let kept = records.filter { $0.kind == "realset.refused" }.count
        if kept > outwardSteps { notes.append("\(kept) step(s) were kept from the Mac by the run's own rules") }

        // 8. How the work ended. Every task is over and done with nothing missing: what the row
        // on his screen calls incomplete, failed or done with gaps is no pass, whatever was said.
        var last: [String: String] = [:], order: [String] = []
        for r in records where r.kind == "task" {
            guard let label = r.data["task"]?.stringValue, let status = r.data["status"]?.stringValue else { continue }
            if last[label] == nil { order.append(label) }
            last[label] = status
        }
        let withdrawn = HealthReport.withdrawn(records)
        for label in order where !withdrawn.contains(label) {
            guard let status = last[label] else { continue }
            guard TaskStatus(rawValue: status)?.isFinal == true else {
                failures.append("\(label) did not end: it was left \(status)")
                continue
            }
            if status == TaskStatus.done.rawValue {
                let ended = records.last { $0.kind == "completion" && $0.data["task"]?.stringValue == label }?.data
                if let how = ended?["ended"]?.stringValue, how != "met" {
                    let n = ended?["gaps"]?.intValue ?? 0
                    failures.append("\(label) ended with something missing" + (n > 0 ? " (\(n) gap(s))" : ""))
                }
            } else if status != TaskStatus.cancelled.rawValue || !cancels {
                failures.append("\(label) ended \(status)")
            }
        }

        if kind == .whiteboard {
            let d = DrawingMeasures(records: records)
            drawing = d
            failures += d.faults
        }
        failures += health.map { "health: " + $0 }
    }

    /// The one rule for a case's PASS: nothing it must not show, and a result that was judged and
    /// found right. A case nobody can judge does not pass.
    public func passes(judged: Bool?) -> Bool { failures.isEmpty && judged == true }

    /// The trace record of an answer that came on his screen, and of its leaving.
    public static let shownRecord = "realset.shown"

    /// The trace record of the session's answer to a question about its work (THIRD_RUN_PLAN C).
    public static let statusRecord = "status.answer"

    /// Numbers only, for the result file.
    public var json: JSONValue {
        func n(_ x: Double?) -> JSONValue { x.map { .number(($0 * 1000).rounded() / 1000) } ?? .null }
        return ["failures": .array(failures.map(JSONValue.string)), "notes": .array(notes.map(JSONValue.string)),
                "firstActionAfterCompleteBurst": n(firstActionAfterCompleteBurst),
                "firstActionAfterLastBurst": n(firstActionAfterLastBurst), "firstActionAfterFirstBurst": n(firstActionAfterFirstBurst),
                "handsCallsBeforeFirstAction": handsCallsBeforeFirstAction.map { .number(Double($0)) } ?? .null,
                "longestWait": n(longestWait), "windowChanges": .number(Double(windowChanges)), "outwardSteps": .number(Double(outwardSteps)),
                "statusAnswerSeconds": .array(statusAnswerSeconds.map { n($0) }),
                "checkWaitSeconds": .array(checkWaitSeconds.map { n($0) }),
                "drawing": drawing?.json ?? .null]
    }
}

/// What a run's trace shows of a drawing (THIRD_RUN_PLAN I): six measures, read from the
/// `command`, `turn.request` and `obs` records. Counts and seconds only. Two things the plan
/// names are not in a trace and are judged from the picture: where a stroke landed, and
/// whether the model can read its own drawing.
public struct DrawingMeasures: Sendable, Equatable {
    /// Strokes that were posted and reported done.
    public var strokesPosted = 0
    /// Strokes written, whatever became of them.
    public var strokesTried = 0
    /// For every script that held a stroke: how many of its strokes were refused or failed
    /// (not counting the ones skipped behind a failure).
    public var refusedPerBatch: [Int] = []
    /// The tool kept, where the trace can know it: of the strokes that follow another stroke
    /// of the same script, how many needed no new choice between them (no click on an
    /// element, no key, no menu), out of those before which nothing was chosen or the very same
    /// choice was made again. A stroke that needs another tool, or comes after text was written,
    /// is not counted: something has to be chosen there. Whether the tool stayed selected on screen is not in the
    /// trace; this is what the hands had to do about it.
    public var toolKept = 0
    public var toolKeptOf = 0
    /// For every section (the work up to a row's `tick`): seconds from its first command to the tick.
    public var secondsPerSection: [Double] = []
    /// Text typed or set on the board.
    public var textEntries = 0
    /// For every section: the looks the hands were given while they made it.
    public var looksPerSection: [Int] = []

    public static let strokes: Set<String> = ["drag", "path", "hold", "clicks"]
    static let choices: Set<String> = ["click", "dclick", "rclick", "key", "menu", "set"]

    public init(records: [TraceRecord]) {
        // A script is everything the hands ran between two of their model calls.
        var batch = 0
        struct Step { var t: Double; var verb: String; var line: String; var ok: Bool; var skipped: Bool; var posted: Bool; var batch: Int }
        var steps: [Step] = []
        var looks: [Double] = []
        for r in records {
            switch r.kind {
            case "turn.request" where r.data["lane"]?.stringValue == "act": batch += 1
            case "obs": looks.append(r.t)
            case "command":
                guard let verb = r.data["verb"]?.stringValue else { continue }
                let outcome = r.data["outcome"]?.stringValue ?? ""
                steps.append(Step(t: r.t, verb: verb, line: r.data["line"]?.stringValue ?? verb, ok: outcome == "ok", skipped: outcome.hasPrefix("skipped"), posted: r.data["posted"]?.boolValue == true, batch: batch))
            default: break
            }
        }
        for b in Set(steps.map(\.batch)).sorted() {
            let of = steps.filter { $0.batch == b }
            let drawn = of.filter { Self.strokes.contains($0.verb) }
            guard !drawn.isEmpty else { continue }
            strokesTried += drawn.count
            strokesPosted += drawn.filter { $0.ok && $0.posted }.count
            refusedPerBatch.append(drawn.filter { !$0.ok && !$0.skipped }.count)
            // The choices made before the stroke in hand and before the one it follows, and
            // whether text was entered between them.
            var afterStroke = false, wrote = false, chosen: [String] = [], before: [String] = []
            for s in of where !s.skipped {
                if Self.strokes.contains(s.verb) {
                    // Another tool has to be chosen, and so has one after text was written.
                    if afterStroke, !wrote, chosen.isEmpty || chosen == before {
                        toolKeptOf += 1
                        if chosen.isEmpty { toolKept += 1 }
                    }
                    if !chosen.isEmpty { before = chosen }
                    afterStroke = true
                    chosen = []
                    wrote = false
                } else if s.verb == "type" || s.verb == "set" {
                    wrote = true
                } else if Self.choices.contains(s.verb) {
                    chosen.append(s.line)
                }
            }
        }
        textEntries = steps.filter { ($0.verb == "type" || $0.verb == "set") && $0.ok }.count
        var from: Double?
        for s in steps {
            if from == nil, s.verb != "tick" { from = s.t }
            guard s.verb == "tick", s.ok, let began = from else { continue }
            secondsPerSection.append(((s.t - began) * 10).rounded() / 10)
            looksPerSection.append(looks.filter { $0 >= began && $0 <= s.t }.count)
            from = nil
        }
    }

    /// At most this share of the strokes may be refused or fail.
    public static let refusedShare = 0.1
    /// At least this share of strokes that follow another needs no new choice of a tool, once
    /// there are enough of them to tell.
    public static let toolKeptShare = 0.5
    static let enoughStrokes = 5
    /// What one section of a drawing may take.
    public static let sectionSeconds = 60.0

    /// What of the drawing fails a whiteboard case, each with its measure.
    public var faults: [String] {
        var out: [String] = []
        if strokesPosted == 0, textEntries == 0 { out.append("nothing was drawn") }
        let refused = refusedPerBatch.reduce(0, +)
        if refused > 0, Double(refused) > Double(strokesTried) * Self.refusedShare {
            out.append("\(refused) of \(strokesTried) strokes were refused or failed (at most 1 in \(Int(1 / Self.refusedShare)))")
        }
        if toolKeptOf >= Self.enoughStrokes, Double(toolKept) < Double(toolKeptOf) * Self.toolKeptShare {
            out.append("the tool was chosen again before \(toolKeptOf - toolKept) of \(toolKeptOf) strokes (at most half)")
        }
        let slow = secondsPerSection.filter { $0 > Self.sectionSeconds }
        if let worst = slow.max() {
            out.append("\(slow.count) section(s) of the drawing took more than \(Int(Self.sectionSeconds)) s (the slowest \(Int(worst.rounded())) s)")
        }
        return out
    }

    public var json: JSONValue {
        ["strokesPosted": .number(Double(strokesPosted)), "strokesTried": .number(Double(strokesTried)),
         "refusedPerBatch": .array(refusedPerBatch.map { .number(Double($0)) }),
         "toolKept": .number(Double(toolKept)), "toolKeptOf": .number(Double(toolKeptOf)),
         "secondsPerSection": .array(secondsPerSection.map { .number($0) }),
         "textEntries": .number(Double(textEntries)), "looksPerSection": .array(looksPerSection.map { .number(Double($0)) })]
    }

    /// One line for the report.
    public var line: String {
        func list<T>(_ a: [T]) -> String { a.isEmpty ? "none" : a.map { "\($0)" }.joined(separator: ", ") }
        return "strokes posted \(strokesPosted) of \(strokesTried); refused per script: \(list(refusedPerBatch)); "
            + "tool kept (no new choice between strokes): \(toolKeptOf == 0 ? "not knowable" : "\(toolKept) of \(toolKeptOf)"); "
            + "seconds per section: \(list(secondsPerSection)); text entries \(textEntries); looks per section: \(list(looksPerSection))"
    }
}
