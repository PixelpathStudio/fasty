import FastyPlatform
import Foundation

/// Whose voice the speech in progress is, and whether another voice spoke lately
/// (docs/LISTENING_REDESIGN.md 3.1): the voice check's answers for one utterance, kept from its
/// start until it is routed. The app's voice listening and the bench's speech-set runner keep
/// it the same way. Never words or audio.
public struct SpeakerState: Sendable, Equatable {
    /// An utterance is being heard (from speech start until it is routed).
    public private(set) var inUtterance = false
    /// The voice check's latest answer for it (`.unknown` until the first).
    public private(set) var speaker: SpeakerMatch = .unknown
    /// Who spoke in the last turns.
    public private(set) var turns: [SpeakerMatch] = []
    /// When another voice last finished an utterance.
    public private(set) var lastOtherVoice: MonoInstant?

    public init() {}

    public mutating func speechStarted() {
        inUtterance = true
        speaker = .unknown
    }

    /// An answer of the voice check for the utterance being heard; `final` comes just before it ends.
    public mutating func heard(_ m: SpeakerMatch, final: Bool, at now: MonoInstant = .now) {
        guard inUtterance else { return }
        speaker = m
        guard final else { return }
        turns.append(m)
        if turns.count > 4 { turns.removeFirst(turns.count - 4) }
        if m == .other { lastOtherVoice = now }
    }

    /// The utterance was routed.
    public mutating func utteranceEnded() { inUtterance = false }

    /// Another voice spoke in the last `seconds`.
    public func otherVoice(within seconds: Double, now: MonoInstant = .now) -> Bool {
        lastOtherVoice.map { FastyPlatform.seconds(from: $0, to: now) < seconds } ?? false
    }
}
