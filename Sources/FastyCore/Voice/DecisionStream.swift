import Foundation

/// Reads the judge's `decide` arguments as they stream (plan 6.2): `for_fasty` is acted on the
/// moment it arrives; the rest is validated when the arguments are complete. Strict schemas are
/// not documented for the Realtime API, so validation happens here: anything malformed is "no".
public struct DecisionStreamParser: Sendable {
    private var buffer = ""
    public private(set) var firstField: ForFasty?
    public private(set) var transcriptOK: Bool?

    public init() {}

    /// Feeds one `response.function_call_arguments.delta`. Returns `for_fasty` the first time it is complete.
    public mutating func feed(_ delta: String) -> ForFasty? {
        buffer += delta
        if transcriptOK == nil, let v = Self.match(buffer, #""transcript_ok"\s*:\s*(true|false)"#) { transcriptOK = v == "true" }
        guard firstField == nil, let v = Self.match(buffer, #""for_fasty"\s*:\s*"(yes|likely|no)""#), let f = ForFasty(rawValue: v) else { return nil }
        firstField = f
        return f
    }

    /// What streamed before the answer was cut off (the output limit): the fields that are
    /// complete, no request. The Gate then uses the Mac's transcript. Nil when `for_fasty` never
    /// arrived.
    public func partial() -> JudgeDecision? {
        guard let f = firstField else { return nil }
        var d = JudgeDecision(forFasty: f, complete: false)
        d.kind = Self.match(buffer, #""kind"\s*:\s*"([a-z_]+)""#).flatMap(JudgeKind.init(rawValue:))
        if let t = Self.match(buffer, #""target_task"\s*:\s*(\d+)"#).flatMap(Int.init), t >= 1, t <= 20 { d.targetTask = t }
        d.transcriptOK = transcriptOK
        if let fr = Self.match(buffer, #""front"\s*:\s*(true|false)"#) { d.front = fr == "true" }
        if f != .no, d.kind == nil { return nil }
        return d
    }

    /// The complete arguments (from `response.function_call_arguments.done`, or the buffer).
    public func finish(_ arguments: String? = nil) -> JudgeDecision {
        Self.validate(arguments ?? buffer)
    }

    public static func validate(_ json: String) -> JudgeDecision {
        guard let data = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ff = (o["for_fasty"] as? String).flatMap(ForFasty.init(rawValue:)),
              let k = (o["kind"] as? String).flatMap(JudgeKind.init(rawValue:)) else { return .malformed }
        var d = JudgeDecision(forFasty: ff, kind: k, complete: true)
        if let t = o["target_task"] as? Int { d.targetTask = t >= 1 && t <= 20 ? t : nil }
        if let t = o["transcript_ok"] as? Bool { d.transcriptOK = t }
        if let f = o["front"] as? Bool { d.front = f }
        if let c = o["cue"] as? String { d.cue = JudgeCue(rawValue: c) ?? JudgeCue.none }
        if let r = o["request"] as? String {
            let clean = r.trimmingCharacters(in: .whitespacesAndNewlines)
            // An empty request for a "yes" is malformed: there is nothing to do.
            if ff != .no, k != .chat, clean.isEmpty { return .malformed }
            d.request = String(clean.prefix(400))
        } else if ff != .no, k != .chat {
            return .malformed
        }
        return d
    }

    private static func match(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}

/// When to commit audio (plan 5.2): the first chunk at 1.2 s of voice, then at each pause, and
/// the rest at the end of the utterance. The Mac's voice detector decides; the server's is off.
public struct CommitPlanner: Sendable {
    public static let firstChunkVoice: Double = 1.2
    public private(set) var voiceSeconds: Double = 0
    public private(set) var chunks = 0
    private var uncommitted: Double = 0
    private var inVoice = false

    public init() {}

    /// Audio was appended. `voiced`: the voice detector says speech. Returns true when a chunk
    /// should be committed now (the first chunk).
    public mutating func appended(seconds: Double, voiced: Bool) -> Bool {
        uncommitted += seconds
        if voiced { voiceSeconds += seconds }
        inVoice = voiced
        if chunks == 0, voiceSeconds >= Self.firstChunkVoice {
            chunks = 1
            uncommitted = 0
            return true
        }
        return false
    }

    /// A pause inside the utterance: commit what is pending if a first chunk exists.
    public mutating func paused() -> Bool {
        guard chunks > 0, uncommitted > 0.2 else { return false }
        chunks += 1
        uncommitted = 0
        return true
    }

    /// The utterance ended: commit the rest (if any audio is pending, or nothing was committed).
    public mutating func ended() -> Bool {
        guard uncommitted > 0 || chunks == 0 else { return false }
        chunks += 1
        uncommitted = 0
        return true
    }
}

/// Utterance → judge items, and when each must be deleted (plan 5.4, 12). Every utterance ends
/// with its items deleted; anything left 10 s after its decision is deleted by the timer.
public struct JudgeItemLedger: Sendable {
    public struct Entry: Sendable, Equatable {
        public var items: [String] = []
        public var decidedAt: Double?
        public var startedAt: Double
    }
    public private(set) var entries: [UUID: Entry] = [:]

    public init() {}

    public mutating func begin(_ id: UUID, at t: Double) { entries[id] = Entry(startedAt: t) }
    public mutating func committed(_ id: UUID, item: String) { entries[id]?.items.append(item) }
    public func items(_ id: UUID) -> [String] { entries[id]?.items ?? [] }
    public mutating func decided(_ id: UUID, at t: Double) { entries[id]?.decidedAt = t }

    /// Removes and returns the items of an utterance (to delete on the server now).
    public mutating func close(_ id: UUID) -> [String] {
        entries.removeValue(forKey: id)?.items ?? []
    }

    /// Items of utterances decided more than 10 s ago, or started more than 60 s ago and never
    /// decided: the timer deletes these.
    public mutating func expired(now: Double) -> [String] {
        var out: [String] = []
        for (id, e) in entries where (e.decidedAt.map { now - $0 > 10 } ?? false) || now - e.startedAt > 60 {
            out += e.items
            entries.removeValue(forKey: id)
        }
        return out
    }
}

/// The daily spending cap for the judge (plan 9, D4). Today's cost resets at local midnight.
public struct SpendLedger: Sendable, Codable, Equatable {
    public var day: String
    public var dollars: Double
    public var cap: Double

    public init(day: String = SpendLedger.today(), dollars: Double = 0, cap: Double = 3) {
        self.day = day
        self.dollars = dollars
        self.cap = cap
    }

    public static func today(_ date: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Adds a cost; a new day starts from zero.
    public mutating func add(_ d: Double, today: String = SpendLedger.today()) {
        if day != today {
            day = today
            dollars = 0
        }
        dollars += max(0, d)
    }

    public func capped(today: String = SpendLedger.today()) -> Bool { day == today && dollars >= cap }
    public func spentToday(_ today: String = SpendLedger.today()) -> Double { day == today ? dollars : 0 }
}

/// Realtime prices per 1M tokens (plan 2, D3), and the cost of one response's `usage`.
public struct RealtimePrices: Sendable, Equatable {
    public var audioIn: Double
    public var audioInCached: Double
    public var textIn: Double
    public var textInCached: Double
    public var textOut: Double

    public static let mini = RealtimePrices(audioIn: 10, audioInCached: 0.30, textIn: 0.60, textInCached: 0.06, textOut: 2.40)
    /// gpt-realtime-2.1: audio in is $32 (published); the text and cached prices here are
    /// assumptions until spike S1 measures a real bill.
    public static let full = RealtimePrices(audioIn: 32, audioInCached: 0.40, textIn: 4, textInCached: 0.40, textOut: 16)

    public static func forModel(_ m: String) -> RealtimePrices { m.contains("mini") ? .mini : .full }

    /// `usage` from `response.done`: input_token_details.{audio_tokens,text_tokens,cached_tokens_details}.
    public func cost(audioIn: Int, audioCached: Int, textIn: Int, textCached: Int, textOut: Int) -> Double {
        (Double(max(0, audioIn - audioCached)) * self.audioIn + Double(audioCached) * audioInCached
            + Double(max(0, textIn - textCached)) * self.textIn + Double(textCached) * textInCached
            + Double(textOut) * self.textOut) / 1_000_000
    }
}
