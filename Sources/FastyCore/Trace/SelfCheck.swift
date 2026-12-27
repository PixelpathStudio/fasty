import FastyPlatform
import Foundation

/// Fasty's checks on its own signals, defined in one place (SECOND_RUN_PLAN 2 and 3.G).
///
/// The first real session showed one flaw in four places: Fasty acted on signals it never
/// checked. Each of the four things it must know for certain has a check here. A check reads
/// what the session records anyway (every record passes through `observe` on its way to the
/// trace), so no part of the work calls it, waits for it or can be slowed by it. What a check
/// finds is written as one `signal.fault` record, once for each cause in each task, with enough
/// data to find it. A fault never stops or changes the work: it is there to be read after a
/// run (`fasty-bench health`).
public struct SelfCheck: Sendable {
    /// What Fasty must know for certain (SECOND_RUN_PLAN section 2).
    public enum Truth: String, Sendable, CaseIterable {
        /// What the screen is doing.
        case screen
        /// What it has done and learned.
        case memory
        /// What the task is.
        case task
        /// What was said.
        case hearing
        /// What it is waiting for, and who can end that (THIRD_RUN_PLAN D).
        case waiting
        /// What a request costs in time and in calls (THIRD_RUN_PLAN K).
        case budget
    }

    public enum Check: String, Sendable, CaseIterable {
        /// The change signal disagrees with itself: a wait that ran to its limit, events with
        /// no change in the picture, the system's rectangles against the pictures.
        case screenSignal = "screen.signal"
        /// A page Fasty itself navigated to never became ready within the bound.
        case navigation = "screen.navigation"
        /// A check (the click's binding, freshness, the safety gate) refused the same target a
        /// second time: the refusal did not end in another route.
        case refusedAgain = "screen.refusedAgain"
        /// The conversation was renewed twice close together: one call is larger than its room.
        case memoryRenewals = "memory.renewals"
        /// The hands' model call failed several times in a row.
        case handsCall = "memory.handsCall"
        /// A status arrived for a row that is not in the ledger.
        case ledgerRow = "task.ledgerRow"
        /// The planner's call failed several times in a row.
        case plannerCall = "task.plannerCall"
        /// The second transcript failed several times in a row.
        case transcriptCall = "hearing.transcript"
        /// The "for Fasty" check failed several times in a row.
        case gateCall = "hearing.gate"
        /// A wait Fasty could route around (another task has the hands or the app, a
        /// full-screen window that is not the task's own) went on past the bound with no
        /// result naming the blocker.
        case waitUnended = "waiting.unended"
        /// A task's first call of the hands read nothing from the cache: the prompt was not
        /// warm when the request came.
        case coldFirstCall = "budget.coldFirstCall"

        public var truth: Truth {
            switch self {
            case .screenSignal, .navigation, .refusedAgain: .screen
            case .memoryRenewals, .handsCall: .memory
            case .ledgerRow, .plannerCall: .task
            case .transcriptCall, .gateCall: .hearing
            case .waitUnended: .waiting
            case .coldFirstCall: .budget
            }
        }
    }

    /// One fault, as it is written to the trace.
    public struct Fault: Sendable, Equatable {
        public var check: Check
        public var cause: String
        public var task: String?
        /// One plain sentence: what was found.
        public var what: String
        public var data: [String: JSONValue]

        public var record: JSONValue {
            var f = data
            f["what"] = .string(what)
            f["check"] = .string(check.rawValue)
            f["truth"] = .string(check.truth.rawValue)
            f["cause"] = .string(cause)
            if let task { f["task"] = .string(task) }
            return .object(f)
        }
    }

    /// A wait Fasty can route around ends with an outcome long before this (`SessionConfig.routableWaitSeconds`).
    public static let routableWaitFaultMs = 30_000.0
    /// A blocker that is waited out, the owner told, is watched too: past this it does not let go.
    public static let waitedOutFaultMs = 300_000.0
    /// The first action of a request comes within this long of its end (THIRD_RUN_PLAN K).
    public static let firstActionBudgetSeconds = 3.0
    /// A call with less input than this is too short for the prompt cache to hold: it is never cold.
    public static let cacheableTokens = 1024

    /// A call that failed more than this many times in a row, each with its reason recorded, is
    /// a fault of the call, not of one request.
    public static let failuresInARow = 2

    private var seen: Set<String> = []
    /// The task whose records were seen last: a record without a task belongs to it.
    private var lastTask: String?
    private var failures: [Check: Int] = [:]
    private var lastReason: [Check: String] = [:]
    /// How often each line of a script was refused, by task.
    private var refusedLines: [String: Int] = [:]
    public private(set) var count = 0

    public init() {}

    /// A fault found where it happens (the detectors' own lines, the memory's renewals).
    /// Returns it when this cause has not been recorded for the task yet.
    public mutating func raise(_ check: Check, cause: String, task: String? = nil, what: String, data: [String: JSONValue] = [:]) -> Fault? {
        let owner = task ?? lastTask
        guard seen.insert("\(owner ?? "-")|\(check.rawValue)|\(cause)").inserted else { return nil }
        count += 1
        return Fault(check: check, cause: cause, task: owner, what: what, data: data)
    }

    /// A line a detector wrote about its own signal: the same finding with other numbers in it
    /// is the same cause.
    public mutating func raiseSignal(_ line: String) -> Fault? {
        raise(.screenSignal, cause: Self.withoutNumbers(line), what: line)
    }

    static func withoutNumbers(_ s: String) -> String {
        String(s.map { $0.isNumber ? "#" : $0 }).replacingOccurrences(of: "#+", with: "#", options: .regularExpression)
    }

    /// One record on its way to the trace. Returns the faults it completes.
    public mutating func observe(_ kind: String, _ data: JSONValue) -> [Fault] {
        if let t = data["task"]?.stringValue { lastTask = t }
        var out: [Fault] = []
        func add(_ f: Fault?) { if let f { out.append(f) } }
        switch kind {
        case "refused.point":
            // The same thing under the pointer refused again.
            guard let n = data["n"]?.intValue, n >= 2 else { break }
            let at = data["at"]?.stringValue ?? "?"
            add(raise(.refusedAgain, cause: "point \(at)", what: "a click at \(at) was refused \(n) times: the refusal did not lead to another route",
                      data: pick(data, ["n", "reason", "verb", "at", "batch"])))
        case "command":
            // The same line refused again by a check. Pointer lines are counted by their
            // target above, whatever the line.
            guard let line = data["line"]?.stringValue, let outcome = data["outcome"]?.stringValue,
                  let refusal = ["stale", "occluded", "blocked"].first(where: { outcome.hasPrefix($0) }) else { break }
            if case .command(let verb) = FCLLineParser.parse(line), !verb.pointerPoints.isEmpty { break }
            let key = "\(lastTask ?? "-")|\(line)"
            refusedLines[key, default: 0] += 1
            guard let n = refusedLines[key], n >= 2 else { break }
            add(raise(.refusedAgain, cause: "line " + ObservationRenderer.truncate(line, 80), what: "the same command was refused \(n) times (\(refusal)): the refusal did not lead to another route",
                      data: ["n": .number(Double(n)), "refusal": .string(refusal), "verb": data["verb"] ?? .null, "line": .string(line)]))
        case "nav.wait":
            guard data["met"]?.boolValue == false, let why = data["why"]?.stringValue, why != "interrupted", why != "the address did not change" else { break }
            let what = data["what"]?.stringValue ?? "?"
            add(raise(.navigation, cause: "\(what): \(why)",
                      what: "a page did not become ready within \(Int(data["ms"]?.doubleValue ?? 0)) ms after `\(what)`: \(why)",
                      data: pick(data, ["ms", "why", "what", "content"])))
        case "row.missing":
            let row = data["row"]?.intValue ?? 0
            let by = data["by"]?.stringValue ?? "?"
            add(raise(.ledgerRow, cause: "row \(row) by \(by)", what: "the \(by) gave a status for row \(row), which is not in the task's list",
                      data: pick(data, ["row", "by", "verb", "rows"])))
        case "transcript.asked":
            // Only a call that was made counts: "not asked" is not a failed call.
            guard data["ms"] != nil else { break }
            add(call(.transcriptCall, failed: data["got"]?.boolValue == false, why: data["why"]?.stringValue, name: "the second transcript"))
        case "gate.model":
            add(call(.gateCall, failed: true, why: data["line"]?.stringValue, name: "the \"for Fasty\" check"))
        case "gate.answer":
            add(call(.gateCall, failed: false, why: nil, name: ""))
        case "error":
            add(call(.handsCall, failed: true, why: data["message"]?.stringValue, name: "the hands' model call"))
        case "turn.completed":
            add(call(.handsCall, failed: false, why: nil, name: ""))
            // The first call of a task's run that read nothing from the cache.
            if data["call"]?.intValue == 1, let input = data["input"]?.intValue, input >= Self.cacheableTokens, data["cached"]?.intValue == 0 {
                add(raise(.coldFirstCall, cause: "first call", task: data["task"]?.stringValue,
                          what: "the first call of the hands read nothing from the cache (\(input) tokens of input, 0 cached): the prompt was cold when the request came",
                          data: pick(data, ["input", "cached", "ttfe", "tier"])))
            }
        case "wait":
            // Written when a wait of a step ends. One Fasty could route around must have
            // ended with the blocker named long before the bound.
            // A blocker waited out had been named to the model and said to the owner: its
            // bound is longer.
            let out = data["out"]?.boolValue == true
            guard data["class"]?.stringValue == "routable", let ms = data["ms"]?.doubleValue,
                  ms > (out ? Self.waitedOutFaultMs : Self.routableWaitFaultMs) else { break }
            let what = data["for"]?.stringValue ?? "?"
            if out {
                add(raise(.waitUnended, cause: what + ", waited out", what: "a task waited \(Int(ms / 1000)) s for one blocker (\(what)) before it went (\(data["ended"]?.stringValue ?? "?"))",
                          data: pick(data, ["ms", "for", "ended", "out"])))
                break
            }
            add(raise(.waitUnended, cause: what, what: "a wait Fasty could route around (\(what)) went on for \(Int(ms / 1000)) s before it ended (\(data["ended"]?.stringValue ?? "?")): no step waits that long without a result naming the blocker",
                      data: pick(data, ["ms", "for", "ended"])))
        case "thinker.failed":
            add(call(.plannerCall, failed: true, why: data["error"]?.stringValue, name: "the planner's call"))
        case "thinker":
            add(call(.plannerCall, failed: false, why: nil, name: ""))
        default:
            break
        }
        return out
    }

    /// Counts a call's failures in a row; a success starts the count again.
    private mutating func call(_ check: Check, failed: Bool, why: String?, name: String) -> Fault? {
        guard failed else {
            failures[check] = 0
            return nil
        }
        failures[check, default: 0] += 1
        if let why { lastReason[check] = why }
        guard let n = failures[check], n > Self.failuresInARow else { return nil }
        let reason = ObservationRenderer.truncate(lastReason[check] ?? "no reason was recorded", 200)
        return raise(check, cause: "failing", what: "\(name) failed \(n) times in a row; the last reason: \(reason)",
                     data: ["n": .number(Double(n)), "reason": .string(reason)])
    }

    private func pick(_ data: JSONValue, _ keys: [String]) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for k in keys { if let v = data[k] { out[k] = v } }
        return out
    }
}
