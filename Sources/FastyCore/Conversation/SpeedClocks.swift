import FastyPlatform
import Foundation

/// The speed benchmark's clocks (final plan, section 9), from one or more traces: each as its
/// typical value (median) and its 9-in-10 value, with how many requests it was measured on.
/// Reads times, counts and enums only; never words.
///
/// Where each clock comes from:
/// - `clock` records: `wordsDrawn` (the app: first words heard to the draft line set),
///   `rowDrawn` and `rowUpdated` (the session: a row added or changed to the panel drawing it).
/// - `utterance` (the Listener): the mode and the turn of each request.
/// - `latency.first_action` (the session): end of speech to the first visible action, by turn.
/// - `task` with `event: done`: end of speech to the checked end.
/// - `utterance` with `voiceActedOn` and `voiceProfile`: how often accepted hands-free speech
///   was decided on a voice Fasty was unsure of.
/// - `command`: outcome, time, and when it posted; `stop`: when the user stopped.
public struct SpeedClocks: Sendable, Equatable {
    /// One row of the benchmark.
    public struct Row: Sendable, Equatable {
        public var name: String
        public var target: String
        /// Seconds, or a share from 0 to 1 when `isShare`.
        public var values: [Double]
        public var isShare = false
        /// A single figure worked out over everything (a share of commands or of time).
        public var figure: Double?
        /// Why it has no value, when it can't be measured yet.
        public var note: String?

        public var median: Double? { SpeedClocks.percentile(values, 0.5) }
        public var nineInTen: Double? { SpeedClocks.percentile(values, 0.9) }
    }

    public var rows: [Row] = []
    /// Spoken requests seen (an `utterance` that became a task), and how many never acted.
    public var requests = 0
    public var neverActed = 0

    public static func percentile(_ xs: [Double], _ p: Double) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    /// The clocks of one or more traces. Turn ids start again in every trace, so each trace is
    /// matched on its own and the values are pooled.
    public static func compute(_ traces: [[TraceRecord]]) -> SpeedClocks {
        var wordsDrawn: [Double] = [], rowUpdated: [Double] = [], rowsAfterSpeech: [Double] = []
        var first: [String: [Double]] = [:]
        var finished: [Double] = []
        var commands = 0, failed = 0
        var waitMs = 0.0, commandMs = 0.0
        var postsAfterStop: [Double] = []
        var requests = 0, acted = 0, early = 0
        var handsFreeAccepted = 0, handsFreeUnsure = 0
        for records in traces {
            var modeOfTurn: [Int: String] = [:]
            var taskTurns = Set<Int>()
            var actedTurns = Set<Int>()
            for r in records where r.kind == "utterance" {
                guard let turn = r.data["turn"]?.doubleValue.map({ Int($0) }), let source = r.data["source"]?.stringValue else { continue }
                modeOfTurn[turn] = source
                if source == "handsFree", r.data["kind"]?.stringValue != "ignore", r.data["voiceProfile"]?.boolValue == true {
                    handsFreeAccepted += 1
                    if r.data["voiceActedOn"]?.stringValue == SpeakerMatch.unsure.rawValue { handsFreeUnsure += 1 }
                }
                if r.data["kind"]?.stringValue == "task" { taskTurns.insert(turn) }
            }
            var stops: [Double] = []
            var nextRun: [Double] = []
            for r in records {
                let d = r.data
                switch r.kind {
                case "clock":
                    guard let ms = d["ms"]?.doubleValue else { continue }
                    switch d["event"]?.stringValue {
                    case "wordsDrawn": wordsDrawn.append(ms / 1000)
                    case "rowUpdated": rowUpdated.append(ms / 1000)
                    case "rowDrawn":
                        rowUpdated.append(ms / 1000)
                        if let s = d["sinceSpoken"]?.doubleValue { rowsAfterSpeech.append(s) }
                    default: break
                    }
                case "latency.first_action":
                    guard let s = d["seconds"]?.doubleValue else { continue }
                    let turn = d["turn"]?.doubleValue.map { Int($0) }
                    if let turn { actedTurns.insert(turn) }
                    let mode = turn.flatMap { modeOfTurn[$0] } ?? "unknown"
                    first[mode, default: []].append(s)
                    let warm = d["warm"]?.boolValue.map { $0 ? "warm" : "cold" } ?? "unknown"
                    first["\(mode), \(warm)", default: []].append(s)
                    if d["typing"]?.boolValue == true { first["\(mode), typing", default: []].append(s) }
                    if s < 0 { early += 1 }
                case "task":
                    if d["event"]?.stringValue == "running" { nextRun.append(r.t) }
                    if d["event"]?.stringValue == "done", let s = d["sinceSpoken"]?.doubleValue { finished.append(s) }
                case "command":
                    commands += 1
                    let outcome = d["outcome"]?.stringValue ?? ""
                    if outcome.hasPrefix("failed") || outcome.hasPrefix("stale") { failed += 1 }
                    let ms = d["ms"]?.doubleValue ?? 0
                    commandMs += ms
                    let verb = d["verb"]?.stringValue ?? String((d["line"]?.stringValue ?? "").prefix { $0 != " " })
                    if verb == "wait" { waitMs += ms }
                case "stop":
                    if d["resumed"]?.boolValue != true { stops.append(r.t) }
                default: break
                }
            }
            // Posts after a stop and before the next start of a task: there must be none.
            for stop in stops {
                let until = nextRun.first { $0 > stop } ?? .infinity
                let late = records.filter { $0.kind == "command" && $0.data["posted"]?.boolValue == true }
                    .compactMap { $0.data["postedAt"]?.doubleValue }.filter { $0 > stop && $0 < until }
                postsAfterStop.append(Double(late.count))
            }
            requests += taskTurns.count
            acted += taskTurns.intersection(actedTurns).count
        }
        var c = SpeedClocks()
        c.requests = requests
        c.neverActed = requests - acted
        c.rows.append(Row(name: "First word → draft line drawn", target: "within 0.1 s", values: wordsDrawn))
        c.rows.append(Row(name: "A correction or decision → row updated", target: "within 0.1 s", values: rowUpdated))
        c.rows.append(Row(name: "End of speech → first action, push-to-talk", target: "1.25 s typical; 2.5 s for 9 in 10", values: first["pushToTalk"] ?? []))
        c.rows.append(Row(name: "End of speech → first action, hands-free", target: "2 s typical; 3 s for 9 in 10", values: first["handsFree"] ?? []))
        for key in first.keys.sorted() where key.contains(",") {
            c.rows.append(Row(name: "  first action: \(key)", target: "", values: first[key] ?? []))
        }
        let firsts = first.filter { !$0.key.contains(",") }.values.reduce(0) { $0 + $1.count }
        c.rows.append(Row(name: "Share of first requests started before the sentence ends", target: "reported", values: [], isShare: true,
                          figure: firsts > 0 ? Double(early) / Double(firsts) : nil))
        c.rows.append(Row(name: "To-do rows appear, from the end of speech", target: "within 1 s of the pause", values: rowsAfterSpeech))
        c.rows.append(Row(name: "A task finishes, from the end of speech", target: "5 s typical", values: finished))
        c.rows.append(Row(name: "Failed or stale commands", target: "under 3%", values: [], isShare: true,
                          figure: commands > 0 ? Double(failed) / Double(commands) : nil))
        c.rows.append(Row(name: "Time in `wait` commands", target: "under 20% of command time", values: [], isShare: true,
                          figure: commandMs > 0 ? waitMs / commandMs : nil))
        c.rows.append(Row(name: "Accepted hands-free speech decided on an unsure voice", target: "reported", values: [], isShare: true,
                          figure: handsFreeAccepted > 0 ? Double(handsFreeUnsure) / Double(handsFreeAccepted) : nil))
        c.rows.append(Row(name: "Posts after a stop", target: "zero", values: postsAfterStop))
        c.rows.append(Row(name: "Work not progressing → reason visible", target: "within 1 s", values: [], note: "not measured before step 6"))
        c.rows.append(Row(name: "Screen idle while work exists", target: "never over 2 s without a reason", values: [], note: "not measured before step 6"))
        return c
    }

    public func render() -> String {
        func seconds(_ x: Double?) -> String { x.map { String(format: "%.2f s", $0) } ?? "n/a" }
        var out = ["Speed benchmark (final plan, section 9): typical · 9 in 10 · count · target"]
        for r in rows {
            let value: String
            if let note = r.note {
                value = note
            } else if r.isShare {
                value = r.figure.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a"
            } else if r.name == "Posts after a stop" {
                value = r.values.isEmpty ? "n/a" : "\(Int(r.values.reduce(0, +))) after \(r.values.count) stop(s)"
            } else {
                value = "\(seconds(r.median)) · \(seconds(r.nineInTen)) · \(r.values.count)"
            }
            out.append("  " + r.name.padding(toLength: 58, withPad: " ", startingAt: 0) + value + (r.target.isEmpty ? "" : "   [\(r.target)]"))
        }
        out.append("  Spoken requests: \(requests); never acted: \(neverActed)")
        return out.joined(separator: "\n")
    }
}
