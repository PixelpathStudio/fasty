import FastyPlatform
import Foundation

/// One segment of speech, from its start to its end (realtime plan section 3).
public struct UtteranceID: Hashable, Sendable, Comparable, CustomStringConvertible {
    // It is also the identity of a piece of the owner's words wherever they go: the
    // conversation record, the task they became a part of, the judge's answer and the second
    // transcript that follow them all name the words by it, never by their text.
    public let value: UInt64
    public init(_ value: UInt64) { self.value = value }
    public static func < (a: UtteranceID, b: UtteranceID) -> Bool { a.value < b.value }
    public var description: String { "u\(value)" }
}

/// What the Gate decides as one request (realtime plan 4.2): segments joined as a continuation,
/// a held sentence and its rest, or one press of the talk key. The task and the traces are keyed
/// by it.
public struct TurnID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let value: UInt64
    public init(_ value: UInt64) { self.value = value }
    public static func < (a: TurnID, b: TurnID) -> Bool { a.value < b.value }
    public var description: String { "t\(value)" }
}

public struct Turn: Sendable, Equatable {
    public let id: TurnID
    public var utterances: [UtteranceID]
    /// What the recogniser gave, segments joined with a space.
    public var heardText: String

    public init(id: TurnID, utterances: [UtteranceID] = [], heardText: String = "") {
        self.id = id
        self.utterances = utterances
        self.heardText = heardText
    }
}

/// Which turn speech belongs to (realtime plan section 3). A turn opens provisionally when speech
/// starts: the last accepted turn if the speech starts within the continuation window after it,
/// otherwise a new turn. The Gate's decision then confirms the join or splits the segment into a
/// turn of its own.
/// Pure and deterministic: times come in with every call.
public struct TurnTracker: Sendable {
    /// Speech starting this soon after an accepted turn may continue it (Gate.continuationSeconds).
    public static let continuationSeconds: Double = Gate.continuationSeconds

    /// The turn of the speech in progress, or of the last one routed.
    public private(set) var current: Turn?
    /// The last accepted turn and when it was accepted.
    public private(set) var lastAccepted: (id: TurnID, at: MonoInstant)?
    private var nextTurn: UInt64 = 1
    private var nextUtterance: UInt64 = 1
    typealias Segment = (id: UtteranceID, text: String)
    /// The current turn's segments, for splitting one off again.
    private var segments: [Segment] = []
    /// Segments added and not yet decided: the turn each was heard in, and when. The Gate decides
    /// off the path the speech takes (B3), so speech can start while an earlier segment is still
    /// being decided.
    private var undecided: [UtteranceID: (turn: TurnID, at: MonoInstant)] = [:]
    /// How long a segment still being decided holds speech that starts in its turn: longer than
    /// the Gate takes, short enough that a decision that never came holds nothing.
    public static let undecidedHoldSeconds: Double = 10
    /// Each stretch of speech (hands-free speech start to its segment, or a press) is numbered, so
    /// a task started on its words can follow it when the Gate gives it a turn of its own.
    public private(set) var speech = 0
    private var speechOf: [UtteranceID: Int] = [:]
    /// Speech that left its turn when the Gate decided: entries made by speech `fromSpeech` or
    /// later move from `from` to `to`. Read with `takeMoves()`.
    public struct Move: Sendable, Equatable {
        public var from: TurnID
        public var to: TurnID
        public var fromSpeech: Int
    }
    private var moves: [Move] = []

    public init() {}

    /// Hands-free speech started: the turn it provisionally belongs to.
    @discardableResult
    public mutating func speechStarted(at now: MonoInstant) -> TurnID {
        speech += 1
        // A segment of this turn is still being decided: the speech belongs to it until the
        // Gate's decision splits it off.
        if let c = current, undecided.values.contains(where: { $0.turn == c.id && seconds(from: $0.at, to: now) <= Self.undecidedHoldSeconds }) {
            return c.id
        }
        if let c = current {
            if let a = lastAccepted, a.id == c.id, seconds(from: a.at, to: now) <= Self.continuationSeconds { return c.id }
            // The turn an ignored segment left open for what came after it, and nothing came.
            if c.utterances.isEmpty, lastAccepted?.id != c.id { return c.id }
        }
        return open()
    }

    /// A segment waits for the Gate's decision.
    public var deciding: Bool { !undecided.isEmpty }

    /// The last segment added, or nil before any.
    public var lastUtterance: UtteranceID? { nextUtterance > 1 ? UtteranceID(nextUtterance - 1) : nil }

    /// Setup began (the pipeline's setup capture): the speech heard so far is let go. No turn is
    /// current or continued, so the next speech after setup is a turn of its own. Segments
    /// still being decided keep their turns, for their drop.
    public mutating func abandon() {
        current = nil
        segments = []
        lastAccepted = nil
    }

    /// The talk key went down, or a typed line came: always a new turn.
    @discardableResult
    public mutating func open() -> TurnID {
        speech += 1
        let id = TurnID(nextTurn)
        nextTurn += 1
        current = Turn(id: id)
        segments = []
        return id
    }

    /// A segment of speech (or a typed line) for the current turn. Returns its id.
    @discardableResult
    public mutating func add(_ text: String, at now: MonoInstant = .now) -> UtteranceID {
        if current == nil { open() }
        let uid = UtteranceID(nextUtterance)
        nextUtterance += 1
        undecided = undecided.filter { seconds(from: $0.value.at, to: now) <= 60 }
        undecided[uid] = (current!.id, now)
        speechOf = speechOf.filter { undecided[$0.key] != nil }
        speechOf[uid] = speech
        current!.utterances.append(uid)
        current!.heardText = current!.heardText.isEmpty ? text : current!.heardText + " " + text
        segments.append((uid, text))
        return uid
    }

    /// The words of the current turn said before segment `uid` (before everything still being
    /// said, when `uid` is nil): the turn is the unit of hearing (SMART_DESIGN_PLAN 5.11), so the
    /// Gate and the task model read a new part with what came before it. Empty when it began the turn.
    public func wordsBefore(_ uid: UtteranceID?) -> String {
        guard let uid else { return current?.heardText ?? "" }
        guard let i = segments.firstIndex(where: { $0.id == uid }) else { return "" }
        return segments[..<i].map(\.text).joined(separator: " ")
    }

    /// Where segment `uid` is in the current turn (0: it began the turn), or nil.
    public func segmentIndex(_ uid: UtteranceID) -> Int? {
        segments.firstIndex { $0.id == uid }
    }

    /// The Gate decided on segment `uid`. `joined`: it continues the turn (an amend, the rest of a
    /// held sentence). A segment that came after others and is not joined becomes its own turn.
    /// `accepted`: the turn was taken (not ignored). `endsTurn`: the segment is not a request
    /// (ignored, the Mac's sound, another app's speech), so speech after it in its turn is a turn
    /// of its own. Returns the segment's turn. Speech that leaves its turn here is listed in
    /// `takeMoves()`, so a task started on its words follows it.
    @discardableResult
    public mutating func decided(_ uid: UtteranceID, joined: Bool, accepted: Bool, endsTurn: Bool = false, at now: MonoInstant) -> TurnID? {
        let heardIn = undecided.removeValue(forKey: uid)?.turn
        let said = speechOf.removeValue(forKey: uid)
        // Another turn began while it was decided (a press, a typed line): it keeps the turn it
        // was heard in.
        guard let old = current?.id, let i = segments.firstIndex(where: { $0.id == uid }) else { return heardIn }
        if i > 0, !joined {
            // A split: the earlier segments keep their turn; this one,
            // and any speech after it, becomes a turn of its own.
            let id = newTurn(from: Array(segments[i...]))
            if let said { moves.append(Move(from: old, to: id, fromSpeech: said)) }
            if accepted { lastAccepted = (id, now) }
            return id
        }
        if endsTurn {
            // Not a request: nothing said after it is part of it, whether it was segmented
            // already, is still being spoken, or comes later. Speech that went on with no pause
            // the Ear could end on yet (the recogniser lagging) has no speech start of its own,
            // so the turn ends here, not at the next speech start: a start planned ahead on that
            // speech belongs to the new turn, never to the one just ignored.
            let rest = Array(segments[(i + 1)...])
            _ = newTurn(from: rest)
            if let said, segments.count > i + 1 || speech > said { moves.append(Move(from: old, to: current!.id, fromSpeech: said + 1)) }
            return old
        }
        if accepted, let id = current?.id { lastAccepted = (id, now) }
        return current?.id
    }

    /// The given segments (maybe none: speech still in progress) become the current turn.
    private mutating func newTurn(from rest: [Segment]) -> TurnID {
        let id = TurnID(nextTurn)
        nextTurn += 1
        segments = rest
        current = Turn(id: id, utterances: rest.map(\.id), heardText: rest.map(\.text).joined(separator: " "))
        for s in rest where undecided[s.id] != nil { undecided[s.id]?.turn = id }
        return id
    }

    /// Speech that moved to a turn of its own since the last call.
    public mutating func takeMoves() -> [Move] {
        defer { moves = [] }
        return moves
    }
}
