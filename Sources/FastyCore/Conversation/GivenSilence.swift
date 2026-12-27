import Foundation

/// The silence a recogniser is given at a pause (START_PLAN 3.1), and the way back from its
/// clock to the microphone's.
///
/// The recogniser reads audio in steps of about a second and gives the words of a step when the
/// step is full, so the last words of a request came up to a second after they were said. When the
/// voice stops it is given the rest of a step as silence, all at once: it hears the pause a
/// little longer than it was, and gives its words now. Its clock then runs ahead of the
/// microphone's by what it was given; `real` takes every time it reports back.
public struct GivenSilence: Sendable, Equatable {
    /// One step of the recogniser: this much silence always completes one.
    public static let step = 0.96

    /// Each silence given: where on the microphone's clock, and how long.
    private var given: [(at: Double, seconds: Double)] = []
    /// What was given before those: too long ago for any result still to come.
    private var earlier = 0.0

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.earlier == b.earlier && a.given.elementsEqual(b.given) { $0.at == $1.at && $0.seconds == $1.seconds }
    }

    /// `seconds` of silence went to the recogniser after `at` seconds of the microphone's audio.
    public mutating func give(_ seconds: Double = Self.step, at: Double) {
        given.append((at, seconds))
        // A result is about the last stretch of speech: more pauses than this never lie in one.
        while given.count > 64 { earlier += given.removeFirst().seconds }
    }

    /// The microphone's time of a time the recogniser reports. One inside a given silence is
    /// where that silence was put in.
    public func real(_ t: Double) -> Double {
        var ahead = earlier
        for g in given {
            let start = g.at + ahead
            if t <= start { break }
            if t < start + g.seconds { return g.at }
            ahead += g.seconds
        }
        return t - ahead
    }

    /// The last pause a result that reaches to `t` has heard out: where its silence was put in.
    /// Nil: it reaches into none.
    public func pauseHeardOut(_ t: Double) -> Double? {
        var ahead = earlier, last: Double?
        for g in given {
            guard t >= g.at + ahead + g.seconds / 2 else { break }
            last = g.at
            ahead += g.seconds
        }
        return last
    }
}
