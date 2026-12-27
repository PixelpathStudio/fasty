import Foundation

/// The actor's first-event hedge (realtime plan W4): a turn of the task on screen whose request
/// has shown no output by the time nearly every recent turn had (a stalled connection or a slow
/// server, not a slow model) is asked again on a second path, and the first path to show output
/// is the turn. Nothing of the other is used: it never shows an event, so no command it would
/// have written runs, and it is never added to the chain. One hedge per turn at most.
public enum FirstEventHedge {
    /// Never sooner: the bench traces of 21–22 Dec put the first event's p99 at 2.4 s.
    public static let floor: Duration = .seconds(3)
    /// Never later: past this a hedge would save little.
    public static let cap: Duration = .seconds(8)
    /// Turns measured before the link's own first-event times set the delay.
    public static let minimumSamples = 30
    /// Recent first-event times kept.
    public static let window = 200

    /// The wait before a hedge: 1.25 × the p99 of the recent first-event times (seconds), within
    /// `floor`…`cap`; the floor until `minimumSamples` turns are measured.
    public static func delay(after samples: [Double]) -> Duration {
        guard samples.count >= minimumSamples else { return floor }
        let sorted = samples.sorted()
        let p99 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.99).rounded(.down)))]
        let ms = Int((p99 * 1.25 * 1000).rounded())
        return min(cap, max(floor, .milliseconds(ms)))
    }

    /// Whether a turn may be hedged: the live actor loop of the task on screen.
    public static func applies(lane: Lane, options: TurnOptions) -> Bool {
        lane.role == .act && options.caller == .screen
    }
}
