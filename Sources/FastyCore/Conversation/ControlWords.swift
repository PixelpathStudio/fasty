import Foundation

/// Whether speech is a stop or a pause for Fasty (SMART_DESIGN_PLAN 5.16): the one classifier
/// the Gate's rules and the stop heard while speaking use. The words themselves are the fixed
/// control vocabulary in `Words`; this adds who said them and where. They are not a control in
/// the Mac's own sound, in speech another app is taking, or from another voice, except a plain
/// "stop" while Fasty is busy. Whether "stop" inside a longer sentence is a stop is never guessed:
/// only a phrase that stands alone counts.
public enum ControlWords {
    public enum Kind: Sendable, Equatable {
        /// "Stop", "stop it", "hold on, stop".
        case stop
        /// "Wait", "hold on", "no".
        case halt
        /// Control words that are not a control here (why says which rule).
        case content(ContentReason)
        /// No control words.
        case none
    }

    public enum ContentReason: String, Sendable, Equatable {
        /// The Mac's own sound (a video saying "stop").
        case media
        /// Another app is taking this speech (dictation into it, a call).
        case otherApp
        /// Another person's voice, and Fasty is not busy (or it isn't a plain stop).
        case otherVoice
    }

    /// Who said it and where, for one classification.
    public struct Context: Sendable, Equatable {
        /// Typed, clicked or the talk key: surely the user.
        public var deliberate: Bool
        public var speaker: SpeakerMatch
        /// A task runs or Fasty speaks.
        public var busy: Bool
        public var media: Bool
        public var otherApp: Bool

        public init(deliberate: Bool = false, speaker: SpeakerMatch = .unknown, busy: Bool = false, media: Bool = false, otherApp: Bool = false) {
            self.deliberate = deliberate
            self.speaker = speaker
            self.busy = busy
            self.media = media
            self.otherApp = otherApp
        }
    }

    /// Classifies `text`. `tail` false: the whole text must be the control phrase (the end of an
    /// utterance). `tail` true: speech still in progress; only what follows its last punctuation
    /// mark is looked at, and it must be the control phrase whole ("…, stop"), never words in the
    /// middle of a sentence ("I can't stop").
    public static func classify(_ text: String, tail: Bool = false, context c: Context) -> Kind {
        let kind = tail ? tailKind(text) : wholeKind(Words.normalized(text))
        guard kind != .none else { return .none }
        if c.deliberate { return kind }
        if c.media { return .content(.media) }
        if c.otherApp { return .content(.otherApp) }
        // Another voice may only stop Fasty, and only while it is busy (Gate R1).
        if c.speaker == .other { return kind == .stop && c.busy ? .stop : .content(.otherVoice) }
        return kind
    }

    /// Whether `n` (normalized) is a stop phrase or a pause phrase.
    static func wholeKind(_ n: String) -> Kind {
        if Words.isStopPhrase(n) { return .stop }
        if Words.isPausePhrase(n) { return .halt }
        return .none
    }

    /// The control phrase at the end of speech in progress: what follows the last punctuation
    /// mark, or the whole speech when it has none.
    static func tailKind(_ text: String) -> Kind {
        let last = text.split(whereSeparator: { ",.!?;:".contains($0) }).last.map(String.init) ?? text
        return wholeKind(Words.normalized(last))
    }

    /// The words end in a stop phrase of their own ("…, stop"): how a stop heard while speaking
    /// is settled at the end of the speech, after `classify` let it freeze. Who said it and
    /// where was decided then; this only asks whether the words still end there.
    public static func endsInStop(_ text: String) -> Bool {
        tailKind(text) == .stop
    }
}
