import Foundation

/// The pauses that end an utterance (final plan 4.3): fixed, the same for everyone. After any
/// words, the short pause; at most the hard limit of silence.
public struct PauseTiming: Sendable, Equatable {
    /// The pause that ends an utterance once the recogniser has its words.
    public var pause: Double
    /// The most silence an utterance waits through, whatever the recogniser has.
    public var hardPause: Double

    public init(pause: Double, hardPause: Double) {
        self.pause = pause
        self.hardPause = hardPause
    }

    /// Act at the short pause. Whether more is coming is the task model's to say (`more`), so
    /// no kind of speech gets a longer pause.
    public static let today = PauseTiming(pause: 0.40, hardPause: 2.5)
}
