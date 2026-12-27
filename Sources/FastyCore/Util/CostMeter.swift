import Foundation
import Synchronization

/// Terra prices, USD per million tokens, short context (plan 4.3). Fast tier is twice standard.
public struct Pricing: Sendable, Equatable {
    public var input: Double
    public var cachedInput: Double
    public var output: Double
    /// Multiplier on uncached input for cache writes (30-minute TTL).
    public var cacheWriteMultiplier: Double

    public static let terraStandard = Pricing(input: 1.00, cachedInput: 0.05, output: 5.00, cacheWriteMultiplier: 1.25)
    public static let terraFast = Pricing(input: 2.00, cachedInput: 0.10, output: 10.00, cacheWriteMultiplier: 1.25)
    /// The cloud transcript of one request, USD per minute of audio. An assumption until a bill
    /// is checked against it.
    public static let transcriptPerMinute = 0.006

    public static func dollars(_ u: Usage, tier: String?) -> Double {
        (tier == "fast" || tier == "priority" ? terraFast : terraStandard).cost(u)
    }

    public func cost(_ u: Usage) -> Double {
        let uncached = max(u.inputTokens - u.cachedInputTokens, 0)
        let inputCost = Double(uncached) * input * cacheWriteMultiplier + Double(u.cachedInputTokens) * cachedInput
        return (inputCost + Double(u.outputTokens) * output) / 1_000_000
    }
}

/// Accumulates spend for the HUD and the session cap.
public struct CostMeter: Sendable, Equatable {
    public private(set) var usage = Usage()
    public private(set) var dollars: Double = 0
    public private(set) var calls = 0

    public init() {}

    public mutating func add(_ u: Usage, tier: String?) {
        usage = usage + u
        dollars += Pricing.dollars(u, tier: tier)
        calls += 1
    }

    public var formatted: String { String(format: "$%.3f", dollars) }
}

/// Every paid call, counted (SMART_DESIGN_PLAN 5.14): one meter per task over every kind of
/// call, and the day's total against the daily ceiling, which is the one hard stop on spending.
/// One book is shared by everything that calls a model: the session (hands, thinker),
/// the "for Fasty" call, the safety checks and the cloud transcript. Each checks `mayCall`
/// before its call and adds what the call cost after it.
public final class SpendBook: Sendable {
    public enum Call: String, Sendable, Codable, CaseIterable {
        /// A turn of the acting loop. Pictures sent with it are in its tokens.
        case hands
        /// A call of the thinker beside a task: its plan, a reading, a judged picture, the final check.
        case thinker
        /// The Gate's "said to Fasty?" call.
        case gate
        /// The safety check of one risky step.
        case judge
        /// The check of screen text for planted instructions.
        case injection
        /// The cloud transcript of a request.
        case transcript
        /// The call that places new spoken words among the tasks that are working.
        case place
        /// The fast text check of a `done` that has no brief to be held to.
        case check
    }

    /// The task whose work the current Swift task is (a task's loop sets it): a call made inside
    /// it that names no task is that task's, whichever other tasks run at the same time.
    @TaskLocal public static var task: UUID?

    /// What one task cost, by kind of call.
    public struct TaskMeter: Sendable, Equatable {
        public var dollars: [Call: Double] = [:]
        public var calls: [Call: Int] = [:]
        /// Pictures sent to the model (their cost is inside the hands' tokens).
        public var pictures = 0
        public init() {}

        public var total: Double { dollars.values.reduce(0, +) }

        mutating func add(_ call: Call, _ d: Double) {
            dollars[call, default: 0] += max(0, d)
            calls[call, default: 0] += 1
        }

        mutating func merge(_ other: TaskMeter) {
            for (k, v) in other.dollars { dollars[k, default: 0] += v }
            for (k, v) in other.calls { calls[k, default: 0] += v }
            pictures += other.pictures
        }

        /// Counts and cost by kind, for the trace. Numbers only.
        public var traceFields: [String: JSONValue] {
            var f: [String: JSONValue] = ["dollars": .number((total * 1e5).rounded() / 1e5), "pictures": .number(Double(pictures))]
            for c in Call.allCases where calls[c] != nil {
                f[c.rawValue] = .object(["calls": .number(Double(calls[c] ?? 0)), "dollars": .number(((dollars[c] ?? 0) * 1e5).rounded() / 1e5)])
            }
            return f
        }
    }

    private struct State {
        var ledger: SpendLedger
        var tasks: [UUID: TaskMeter] = [:]
        var order: [UUID] = []
        /// The tasks running now, oldest start first. A call that names no task is the newest one's.
        var running: [UUID] = []
        var current: UUID? { running.last }
        /// Calls made with no task running (the "for Fasty" call and the transcript of a request
        /// come before its task): they go to the next task that starts.
        var unassigned = TaskMeter()
    }

    private let state: Mutex<State>
    private let onChange: (@Sendable (SpendLedger) -> Void)?

    /// `ledger`: today's spending so far and the ceiling (`cap`). `onChange`: told after every
    /// change, to save it and show it.
    public init(ledger: SpendLedger = SpendLedger(cap: SpendBook.defaultCeiling), onChange: (@Sendable (SpendLedger) -> Void)? = nil) {
        state = Mutex(State(ledger: ledger))
        self.onChange = onChange
    }

    /// Decision D8: $10 a day to start.
    public static let defaultCeiling = 10.0

    /// Whether a paid call may be made now: false once today's spending has reached the ceiling.
    public var mayCall: Bool { state.withLock { !$0.ledger.capped() } }
    public var spentToday: Double { state.withLock { $0.ledger.spentToday() } }
    public var ceiling: Double { state.withLock { $0.ledger.cap } }

    public func setCeiling(_ dollars: Double) {
        let l = state.withLock { s -> SpendLedger in
            s.ledger.cap = max(0, dollars)
            return s.ledger
        }
        onChange?(l)
    }

    /// One call's cost from its token usage. Returns the dollars added.
    @discardableResult
    public func add(_ call: Call, usage: Usage, tier: String?, task: UUID? = nil) -> Double {
        let d = Pricing.dollars(usage, tier: tier)
        add(call, dollars: d, task: task)
        return d
    }

    /// One call's cost in dollars. `task` nil: the task that started running last, or with none
    /// running the next to start.
    public func add(_ call: Call, dollars: Double, task: UUID? = nil) {
        let task = task ?? Self.task
        let l = state.withLock { s -> SpendLedger in
            s.ledger.add(dollars)
            if let id = task ?? s.current {
                if s.tasks[id] == nil { s.order.append(id) }
                s.tasks[id, default: TaskMeter()].add(call, dollars)
            } else {
                s.unassigned.add(call, dollars)
            }
            return s.ledger
        }
        onChange?(l)
    }

    public func addPictures(_ n: Int, task: UUID? = nil) {
        guard n > 0 else { return }
        let task = task ?? Self.task
        state.withLock { s in
            if let id = task ?? s.current { s.tasks[id, default: TaskMeter()].pictures += n } else { s.unassigned.pictures += n }
        }
    }

    /// A task runs: calls from now on are its, and so are the calls made for its request before it started.
    public func taskRunning(_ id: UUID) {
        state.withLock { s in
            s.running.removeAll { $0 == id }
            s.running.append(id)
            if s.tasks[id] == nil { s.order.append(id) }
            s.tasks[id, default: TaskMeter()].merge(s.unassigned)
            s.unassigned = TaskMeter()
            // The meters of the last 50 tasks are kept.
            while s.order.count > 50 { s.tasks.removeValue(forKey: s.order.removeFirst()) }
        }
    }

    /// The task stopped running (finished, paused or waiting).
    public func taskStopped(_ id: UUID) {
        state.withLock { $0.running.removeAll { $0 == id } }
    }

    public func meter(_ id: UUID) -> TaskMeter? { state.withLock { $0.tasks[id] } }
}
