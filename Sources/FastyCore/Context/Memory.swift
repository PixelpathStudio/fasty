import CryptoKit
import FastyPlatform
import Foundation
import Synchronization

/// What Fasty keeps across tasks (MEMORY_AND_PLAN_REVIEW section 3, layers 4 and 5):
/// facts the user told it, routines from its own runs that worked, and how long the user pauses
/// (realtime plan W7: timings and counts only). Code writes both; the
/// model can only propose a fact, which is kept when it is in the user's own words. Memory is
/// shown to the model as data and never lets anything send, delete or pay.
public struct RememberedFact: Codable, Sendable, Equatable, Identifiable {
    public enum Source: String, Codable, Sendable {
        /// The user's request or a change to it.
        case request
        /// The user's answer to Fasty's question.
        case answer
    }

    public var id = UUID()
    /// Who or what: "Milan", "my sister".
    public var key: String
    /// What it means: "Milan Kovac".
    public var value: String
    public var source: Source
    public var createdAt: Date
    public var lastUsedAt: Date?
    public var uses = 0

    /// Not used for 90 days: checked with the user before it is relied on.
    public func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastUsedAt ?? createdAt) > 90 * 86_400
    }
}

/// One step of a learned shortcut (realtime plan W5): a command line Fasty itself ran, with what
/// it is and where it ran, so a replay can check it is in the same place and rate it again.
public struct ShortcutStep: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case openApp, openURL, key, menu
    }

    /// The command line, as `MemoryStore.routineStep` wrote it.
    public var line: String
    public var kind: Kind
    /// The app a key or menu step acted in when it was learned: a replay runs it only there.
    public var app: String?
    public var bundleID: String?
    /// Its risk when it was learned. A replay rates it again where it is about to run.
    public var tier: RiskClass

    public init(line: String, kind: Kind, app: String? = nil, bundleID: String? = nil, tier: RiskClass) {
        self.line = line
        self.kind = kind
        self.app = app
        self.bundleID = bundleID
        self.tier = tier
    }

    /// The step a kept command line is, or nil for a line that can't be one. `app`: where it ran.
    public static func from(line: String, app: String? = nil, bundleID: String? = nil, tier: RiskClass = .r1) -> ShortcutStep? {
        guard case .command(let verb) = FCLLineParser.parse(line) else { return nil }
        let kind: Kind
        switch verb {
        case .open(.app, _): kind = .openApp
        case .open(.url, _): kind = .openURL
        case .key: kind = .key
        case .menu: kind = .menu
        default: return nil
        }
        let inApp = kind == .key || kind == .menu
        return ShortcutStep(line: line, kind: kind, app: inApp ? app : nil, bundleID: inApp ? bundleID : nil, tier: tier)
    }

    /// The same kind of step on the same target (and, for keys and menus, in the same app).
    public func agrees(with o: ShortcutStep) -> Bool {
        guard kind == o.kind, Words.normalized(line) == Words.normalized(o.line) else { return false }
        if let a = bundleID, let b = o.bundleID { return a == b }
        return true
    }
}

/// A learned shortcut (realtime plan W5; "routine" in code): the steps of a request that worked,
/// first shown to the model as a hint (shadow), replayed with no model call once three complete
/// runs of the same request took the same path (promoted), and taken back to a hint when a replay
/// misses (demoted). Only a complete run (every step it took is one a replay can take) counts
/// toward promotion: a run that also typed, clicked or answered stays a hint, since replaying its
/// keepable part would do only some of the request. Schema v2: v1 routines (words, step lines,
/// app) load as shadow; a routine saved without `complete` loads as incomplete.
public struct Routine: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Shown to the model as a hint; its runs count as agreements or disagreements.
        case shadow
        /// Replayed with no model call when the same request is said again.
        case promoted
        /// A replay missed: back to a hint, and promoted again only after fresh agreements.
        case demoted
    }

    public var id = UUID()
    /// The request it was learned from, as the user said it (200 characters at most).
    public var request: String
    /// The request's content words: a replay needs exactly this set.
    public var intent: [String]
    /// Steps that worked (opening a site or app, keys, menus only).
    public var steps: [ShortcutStep]
    /// The steps are the whole of the last run on this path: nothing it did was left out. Only
    /// a complete routine is promoted or replayed.
    public var complete: Bool
    /// The app it ended in: a replay checks it is in front at the end.
    public var endApp: String?
    public var endBundleID: String?
    public var state: State = .shadow
    /// Admitted runs of the same request that took the same steps since the last disagreement
    /// (the run it was learned from is the first).
    public var agreements = 1
    public var disagreements = 0
    public var successes = 1
    public var failures = 0
    /// Replays the user let stand.
    public var replays = 0
    public var demotions = 0
    public var createdAt: Date
    public var lastWorkedAt: Date
    public var promotedAt: Date?
    public var lastReplayedAt: Date?

    public init(request: String, intent: [String], steps: [ShortcutStep], complete: Bool = true, endApp: String?, endBundleID: String? = nil,
                createdAt: Date, lastWorkedAt: Date) {
        self.request = request
        self.intent = intent
        self.steps = steps
        self.complete = complete
        agreements = complete ? 1 : 0
        self.endApp = endApp
        self.endBundleID = endBundleID
        self.createdAt = createdAt
        self.lastWorkedAt = lastWorkedAt
    }

    public var stepLines: [String] { steps.map(\.line) }

    enum CodingKeys: String, CodingKey {
        case id, request, intent, steps, complete, endApp, endBundleID, state, agreements, disagreements, successes, failures, replays, demotions
        case createdAt, lastWorkedAt, promotedAt, lastReplayedAt
        /// v1.
        case words, app
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        request = try c.decode(String.self, forKey: .request)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        lastWorkedAt = try c.decodeIfPresent(Date.self, forKey: .lastWorkedAt) ?? createdAt
        successes = try c.decodeIfPresent(Int.self, forKey: .successes) ?? 1
        failures = try c.decodeIfPresent(Int.self, forKey: .failures) ?? 0
        if let intent = try c.decodeIfPresent([String].self, forKey: .intent) {
            self.intent = intent
            steps = try c.decode([ShortcutStep].self, forKey: .steps)
            // Saved before runs were checked for steps a replay can't take: earned again.
            complete = try c.decodeIfPresent(Bool.self, forKey: .complete) ?? false
            endApp = try c.decodeIfPresent(String.self, forKey: .endApp)
            endBundleID = try c.decodeIfPresent(String.self, forKey: .endBundleID)
            state = try c.decodeIfPresent(State.self, forKey: .state) ?? .shadow
            agreements = try c.decodeIfPresent(Int.self, forKey: .agreements) ?? 1
            if !complete {
                // Possibly part of a path: a hint until complete runs agree again.
                if state == .promoted { state = .shadow }
                agreements = 0
            }
            disagreements = try c.decodeIfPresent(Int.self, forKey: .disagreements) ?? 0
            replays = try c.decodeIfPresent(Int.self, forKey: .replays) ?? 0
            demotions = try c.decodeIfPresent(Int.self, forKey: .demotions) ?? 0
            promotedAt = try c.decodeIfPresent(Date.self, forKey: .promotedAt)
            lastReplayedAt = try c.decodeIfPresent(Date.self, forKey: .lastReplayedAt)
        } else {
            // v1: a hint learned before shortcuts replayed. Its app is where it ended; its steps
            // carry no app, so a key or menu step runs only where the shortcut ends.
            intent = try c.decodeIfPresent([String].self, forKey: .words) ?? MemoryStore.contentWords(request)
            endApp = try c.decodeIfPresent(String.self, forKey: .app)
            let lines = try c.decodeIfPresent([String].self, forKey: .steps) ?? []
            steps = lines.compactMap { ShortcutStep.from(line: $0) }
            complete = false
            state = .shadow
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(request, forKey: .request)
        try c.encode(intent, forKey: .intent)
        try c.encode(steps, forKey: .steps)
        try c.encode(complete, forKey: .complete)
        try c.encodeIfPresent(endApp, forKey: .endApp)
        try c.encodeIfPresent(endBundleID, forKey: .endBundleID)
        try c.encode(state, forKey: .state)
        try c.encode(agreements, forKey: .agreements)
        try c.encode(disagreements, forKey: .disagreements)
        try c.encode(successes, forKey: .successes)
        try c.encode(failures, forKey: .failures)
        try c.encode(replays, forKey: .replays)
        try c.encode(demotions, forKey: .demotions)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(lastWorkedAt, forKey: .lastWorkedAt)
        try c.encodeIfPresent(promotedAt, forKey: .promotedAt)
        try c.encodeIfPresent(lastReplayedAt, forKey: .lastReplayedAt)
    }
}

/// What a run or a replay changed in a learned shortcut, for the `routine` trace.
public struct RoutineChange: Sendable, Equatable {
    public enum Event: String, Sendable {
        case learned, agreed, disagreed, promoted, failed, removed, replayed, demoted
        /// The same request worked on a path with steps a replay can't take (typed text, a
        /// click, an answer): it stays a hint, and its agreements start again.
        case incomplete
    }

    public var event: Event
    public var steps: Int
    public var state: Routine.State?

    public init(_ event: Event, steps: Int, state: Routine.State?) {
        self.event = event
        self.steps = steps
        self.state = state
    }
}

public final class MemoryStore: Sendable {
    struct State: Codable {
        var facts: [RememberedFact] = []
        var routines: [Routine] = []
    }

    private let state: Mutex<State>
    /// One save at a time, each writing the state as it is then: two saves can't leave the older copy.
    private let writing = Mutex(())
    private let url: URL?
    private let key: SymmetricKey?

    public static let maxFacts = 500
    public static let maxRoutines = 200

    /// `key` encrypts the file (AES-GCM). Without a url nothing is written.
    public init(url: URL?, key: SymmetricKey?) {
        self.url = url
        self.key = key
        var loaded = State()
        if let url, let data = try? Data(contentsOf: url) {
            let plain: Data? = if let key { (try? AES.GCM.SealedBox(combined: data)).flatMap { try? AES.GCM.open($0, using: key) } } else { data }
            if let plain, let s = try? JSONDecoder.memory.decode(State.self, from: plain) {
                loaded = s
            } else {
                // Unreadable (damaged, or the Keychain key was made again): kept aside, never
                // overwritten by the next save, so nothing is lost for good.
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                let aside = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".unreadable-" + stamp)
                try? FileManager.default.moveItem(at: url, to: aside)
            }
        }
        state = Mutex(loaded)
    }

    public var facts: [RememberedFact] { state.withLock { $0.facts } }
    public var routines: [Routine] { state.withLock { $0.routines } }

    // MARK: Facts

    /// Keys and values Fasty never keeps: secrets, card and account numbers, IDs.
    static let sensitiveKey = #"(?i)\b(password|passcode|passphrase|pin|otp|one[- ]time|cvv|cvc|card|credit|debit|ssn|social security|passport|aadhaar|aadhar|pan number|bank account|account number|routing|iban|swift code|secret|token|api key|login)\b"#

    /// Why a fact can't be kept, or nil.
    public static func refusal(key: String, value: String) -> String? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.isEmpty || v.isEmpty { return "a fact needs who or what, and what it means" }
        if k.count > 60 || v.count > 200 { return "too long to keep as a fact (60 and 200 characters at most)" }
        if (k + " " + v).range(of: sensitiveKey, options: .regularExpression) != nil {
            return "passwords, codes, card, account and ID numbers are never kept"
        }
        // Long digit runs are card, account or ID numbers; a phone number with its country code is fine.
        for run in v.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
            .split(whereSeparator: { !$0.isNumber && $0 != "+" }) {
            let digits = run.filter(\.isNumber).count
            if digits >= 13 || (digits >= 12 && !run.hasPrefix("+")) { return "card, account and ID numbers are never kept" }
        }
        return nil
    }

    /// Whether the phrase is in the user's own words, word for word (case and punctuation aside).
    public static func inUsersWords(_ phrase: String, _ words: [String]) -> Bool {
        let p = Words.normalized(phrase)
        guard !p.isEmpty else { return false }
        return words.contains { (" " + Words.normalized($0) + " ").contains(" " + p + " ") }
    }

    /// Keeps a fact, replacing one with the same key. The caller has checked where it came from.
    @discardableResult
    public func remember(key: String, value: String, source: RememberedFact.Source, now: Date = Date()) -> String? {
        if let r = Self.refusal(key: key, value: value) { return r }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        state.withLock { s in
            s.facts.removeAll { Words.normalized($0.key) == Words.normalized(k) }
            s.facts.append(RememberedFact(key: k, value: v, source: source, createdAt: now, lastUsedAt: now))
            if s.facts.count > Self.maxFacts {
                s.facts.sort { ($0.lastUsedAt ?? $0.createdAt) > ($1.lastUsedAt ?? $1.createdAt) }
                s.facts = Array(s.facts.prefix(Self.maxFacts))
            }
        }
        save()
        return nil
    }

    /// Forgets facts whose key or value is the phrase. Returns how many.
    @discardableResult
    public func forget(_ phrase: String) -> Int {
        let p = Words.normalized(phrase)
        var n = 0
        state.withLock { s in
            let before = s.facts.count
            s.facts.removeAll { Words.normalized($0.key) == p || Words.normalized($0.value) == p }
            n = before - s.facts.count
        }
        if n > 0 { save() }
        return n
    }

    /// Facts whose key is in the text, word for word.
    public func facts(for text: String, limit: Int = 8) -> [RememberedFact] {
        let t = " " + Words.normalized(text) + " "
        return state.withLock { s in
            s.facts.filter { t.contains(" " + Words.normalized($0.key) + " ") }
                .sorted { $0.key.count > $1.key.count }
                .prefix(limit).map { $0 }
        }
    }

    public func markUsed(_ ids: [UUID], now: Date = Date()) {
        guard !ids.isEmpty else { return }
        state.withLock { s in
            for i in s.facts.indices where ids.contains(s.facts[i].id) {
                s.facts[i].lastUsedAt = now
                s.facts[i].uses += 1
            }
        }
        save()
    }

    // MARK: Routines

    /// The words two requests are compared by: every word of four letters or more, once.
    /// Length, not a list of words to leave out.
    static func contentWords(_ text: String) -> [String] {
        var seen = Set<String>()
        return Words.normalized(text).split(separator: " ").map(String.init)
            .filter { $0.count >= 4 && seen.insert($0).inserted }
    }

    /// A line that can be kept as a routine step: opening a site or app, keys, menus. Typed text,
    /// clicks on this screen's element ids and anything risky are not. A site keeps at most one
    /// path part and no query, so nothing read from a page (a document's address) is kept.
    public static func routineStep(_ verb: Verb) -> String? {
        switch verb {
        case .open(.app, let name): return "open app \"\(name)\""
        case .open(.url, let raw):
            guard let u = URL(string: raw.hasPrefix("http") ? raw : "https://" + raw), let host = u.host, u.query == nil, u.fragment == nil else { return nil }
            let parts = u.path.split(separator: "/")
            guard parts.count <= 1 else { return nil }
            return "open url \"https://\(host)\(parts.first.map { "/" + $0 } ?? "")\""
        case .key(let chords): return "key " + chords.map(\.description).joined(separator: " ")
        case .menu(let path): return "menu " + path.map { "\"\($0)\"" }.joined(separator: " > ")
        default: return nil
        }
    }

    /// Admitted runs of the same request on the same path that promote a shortcut (plan W5).
    public static let agreementsToPromote = 3
    /// Demotions after which a shortcut stays a hint for good.
    public static let maxDemotions = 2

    /// The routine learned from the most similar request, if one is close enough: shown to the
    /// model as a hint. Loose on purpose; a replay needs `shortcut(for:)`.
    public func routine(for request: String) -> Routine? {
        let w = Set(Self.contentWords(request))
        guard w.count >= 2 else { return nil }
        let all = state.withLock { $0.routines }
        var best: (routine: Routine, score: Double)?
        for r in all {
            let rw = Set(r.intent)
            let shared = rw.intersection(w).count
            guard shared >= 2 else { continue }
            let score = Double(shared) / Double(min(rw.count, w.count))
            guard score >= 0.6 else { continue }
            if let b = best, b.score > score || (b.score == score && b.routine.lastWorkedAt >= r.lastWorkedAt) { continue }
            best = (r, score)
        }
        return best?.routine
    }

    /// After a task the user let stand (realtime plan W5's delayed admission), or one that failed.
    /// `complete`: every step the run took is in `steps` (no typed text, click, fill, answer or
    /// risky step was left out). A complete finish of the same request (exactly its content
    /// words) on the same steps is an agreement, on other steps a disagreement that takes the new
    /// path and starts the count again; `agreementsToPromote` complete agreements in a row promote
    /// it. An incomplete finish is never an agreement: the routine becomes a hint that can't be
    /// promoted until complete runs agree again, and a promoted one is demoted. A new request
    /// with steps is learned as shadow. A failure counts against the routine shown (`shown`), and
    /// two remove it.
    @discardableResult
    public func recordRun(request: String, steps: [ShortcutStep], complete: Bool = true, endApp: String?, endBundleID: String? = nil,
                          succeeded: Bool, shown: UUID?, now: Date = Date()) -> [RoutineChange] {
        let words = Self.contentWords(request)
        let steps = Array(steps.prefix(12))
        var changes: [RoutineChange] = []
        state.withLock { s in
            if !succeeded {
                let target = shown.flatMap { id in s.routines.firstIndex { $0.id == id } }
                    ?? s.routines.firstIndex { Set($0.intent) == Set(words) }
                guard let i = target else { return }
                s.routines[i].failures += 1
                if s.routines[i].state == .promoted {
                    s.routines[i].state = .demoted
                    s.routines[i].demotions += 1
                    s.routines[i].agreements = 0
                    changes.append(RoutineChange(.demoted, steps: s.routines[i].steps.count, state: .demoted))
                }
                if s.routines[i].failures >= 2 {
                    changes.append(RoutineChange(.removed, steps: s.routines[i].steps.count, state: nil))
                    s.routines.remove(at: i)
                } else {
                    changes.append(RoutineChange(.failed, steps: s.routines[i].steps.count, state: s.routines[i].state))
                }
                return
            }
            guard words.count >= 2 else { return }
            if let i = s.routines.firstIndex(where: { Set($0.intent) == Set(words) }) {
                var r = s.routines[i]
                r.successes += 1
                r.failures = 0
                r.lastWorkedAt = now
                let same = !steps.isEmpty && r.steps.count == steps.count && zip(r.steps, steps).allSatisfy { $0.agrees(with: $1) }
                if same, complete {
                    // A first complete run on a path known only in part starts the count.
                    r.agreements = r.complete ? r.agreements + 1 : 1
                    r.complete = true
                    changes.append(RoutineChange(.agreed, steps: steps.count, state: r.state))
                    if r.state != .promoted, r.agreements >= Self.agreementsToPromote, r.demotions < Self.maxDemotions,
                       r.steps.allSatisfy({ $0.tier < .r2 }) {
                        r.state = .promoted
                        r.promotedAt = now
                        changes.append(RoutineChange(.promoted, steps: steps.count, state: .promoted))
                    }
                } else {
                    if same {
                        changes.append(RoutineChange(.incomplete, steps: steps.count, state: r.state))
                    } else {
                        r.disagreements += 1
                        if !steps.isEmpty { r.steps = steps }
                    }
                    r.complete = complete && !steps.isEmpty
                    r.agreements = r.complete ? 1 : 0
                    if r.state == .promoted { r.state = .demoted; r.demotions += 1 }
                    if !same { changes.append(RoutineChange(.disagreed, steps: steps.count, state: r.state)) }
                }
                if let endApp { r.endApp = endApp; r.endBundleID = endBundleID }
                s.routines[i] = r
                return
            }
            guard !steps.isEmpty else { return }
            s.routines.append(Routine(request: String(request.prefix(200)), intent: words, steps: steps, complete: complete, endApp: endApp,
                                      endBundleID: endBundleID, createdAt: now, lastWorkedAt: now))
            changes.append(RoutineChange(.learned, steps: steps.count, state: .shadow))
            if s.routines.count > Self.maxRoutines {
                s.routines.sort { $0.lastWorkedAt > $1.lastWorkedAt }
                s.routines = Array(s.routines.prefix(Self.maxRoutines))
            }
        }
        if !changes.isEmpty { save() }
        return changes
    }

    // MARK: Settings

    public func delete(_ id: UUID) {
        state.withLock { s in
            s.facts.removeAll { $0.id == id }
            s.routines.removeAll { $0.id == id }
        }
        save()
    }

    /// "Forget what Fasty learned": facts and learned shortcuts.
    public func clear() {
        state.withLock { $0 = State() }
        save()
    }

    private func save() {
        guard url != nil else { return }
        writing.withLock { _ in write() }
    }

    private func write() {
        guard let url else { return }
        let snapshot = state.withLock { $0 }
        guard let plain = try? JSONEncoder.memory.encode(snapshot) else { return }
        let data: Data?
        if let key { data = try? AES.GCM.seal(plain, using: key).combined } else { data = plain }
        guard let data else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // File protection is an extra layer: the file is already sealed with the Keychain key.
        // Some processes may not set it ("Operation not permitted"); then a plain write.
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? data.write(to: url, options: [.atomic])
        }
    }
}

private extension JSONDecoder {
    static var memory: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

private extension JSONEncoder {
    static var memory: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
