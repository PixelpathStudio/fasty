import CryptoKit
import Foundation

/// How often a request repeats one made before (realtime plan W2, decision 6.11): the share of
/// tasks whose words are the same request as an earlier task's, by the session's own test
/// (`Session.sameRequest`). Learned shortcuts (W5) are built only if this is at least 10%.
/// Counts only: the requests are compared in memory and never printed.
public enum RepeatRate {
    public struct Report: Sendable, Equatable {
        public var tasks = 0
        /// Tasks that repeat an earlier one.
        public var repeats = 0
        /// Distinct requests made two or more times, and the most times any one was made.
        public var repeatedRequests = 0
        public var mostRepeats = 0
        /// The same, for spoken tasks only.
        public var spokenTasks = 0
        public var spokenRepeats = 0

        public var rate: Double? { tasks > 0 ? Double(repeats) / Double(tasks) : nil }
        public var spokenRate: Double? { spokenTasks > 0 ? Double(spokenRepeats) / Double(spokenTasks) : nil }
        /// W5 is worth building (decision 6.11).
        public var justifiesShortcuts: Bool { (rate ?? 0) >= 0.10 }

        public func render(days: Int) -> String {
            func pct(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a" }
            return """
            Tasks in the sealed list (last \(days) days): \(tasks); spoken: \(spokenTasks)
            Repeat rate: \(pct(rate)) (\(repeats) repeats); spoken: \(pct(spokenRate)) (\(spokenRepeats))
            Requests made twice or more: \(repeatedRequests); most times one request was made: \(mostRepeats)
            Learned shortcuts (W5): \(justifiesShortcuts ? "justified (≥ 10%)" : "not justified (< 10%)")
            """
        }
    }

    /// Requests in the order they were made, with whether each was spoken.
    public static func compute(_ requests: [(text: String, spoken: Bool)]) -> Report {
        var r = Report()
        // Each group: the first request's words and how many times it was made.
        var groups: [(text: String, count: Int)] = []
        for q in requests {
            r.tasks += 1
            if q.spoken { r.spokenTasks += 1 }
            if let i = groups.firstIndex(where: { Session.sameRequest($0.text, q.text) }) {
                groups[i].count += 1
                r.repeats += 1
                if q.spoken { r.spokenRepeats += 1 }
            } else {
                groups.append((q.text, 1))
            }
        }
        r.repeatedRequests = groups.filter { $0.count >= 2 }.count
        r.mostRepeats = groups.map(\.count).max() ?? 0
        return r
    }

    /// The sealed task list (Fasty keeps it a week), opened with the storage key.
    public static func compute(taskList url: URL, key: SymmetricKey?) -> Report? {
        guard let list = TaskList.load(from: url, key: key) else { return nil }
        let items = list.items.sorted { $0.createdAt < $1.createdAt }
        return compute(items.map { ($0.text, $0.source == .voice) })
    }
}
