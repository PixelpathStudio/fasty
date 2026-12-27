import FastyPlatform
import Foundation
import Synchronization

/// Whose model call this is, for sharing one API key (realtime plan M2). Highest first:
/// the listening path, then the task on screen (the hands), then the thinker.
public enum CallPriority: Int, Sendable, Comparable, CaseIterable {
    /// The thinker beside a task (SMART_DESIGN_PLAN 5.2): its calls are long and nobody waits on
    /// one to act, so when a hands' call and a thinker's call both wait, the hands' goes first.
    case think = 0
    /// The task on screen: its actor turns, planner, checks and screen questions.
    case screen = 1
    /// The listening path: the Gate's decision and the second transcript, which the person is
    /// waiting on while they speak.
    case voice = 2

    public static func < (a: CallPriority, b: CallPriority) -> Bool { a.rawValue < b.rawValue }
}

/// Admits model calls on the shared key by priority (realtime plan M2), so the task's calls never
/// starve the listening path:
///
/// - The listening path is admitted at once, always: it is small, hedged and timed.
/// - The task on screen and the thinker wait only when `capacity` calls of theirs are already
///   in flight; of the two, the hands' call goes first, and the thinker leaves one place free
///   for the hands.
///
/// Waiting calls go in priority order. Within one priority the places are shared between the
/// tasks that work at once (SMART_DESIGN_PLAN 5.10): the call of the task with the fewest calls
/// in flight goes first, then first come first served, so one task with many calls never
/// keeps another waiting behind all of them.
public final class CallScheduler: Sendable {
    public struct Limits: Sendable, Equatable {
        /// Screen and thinker calls in flight at once.
        public var capacity: Int

        public init(capacity: Int = 6) {
            self.capacity = max(1, capacity)
        }
    }

    /// A call that was admitted; give it back with `done` when the call ends.
    public struct Ticket: Sendable, Equatable {
        let id: UInt64
        public let priority: CallPriority
        /// The task the call is for, when it is one's.
        public let task: UUID?
    }

    private struct Waiter {
        let id: UInt64
        let priority: CallPriority
        let task: UUID?
        let resume: CheckedContinuation<Void, Error>
    }

    private struct State {
        var limits: Limits
        var running: [CallPriority: Int] = [:]
        /// Calls in flight by task, of every priority.
        var byTask: [UUID: Int] = [:]
        var waiting: [Waiter] = []
        var nextID: UInt64 = 0
    }

    private let state: Mutex<State>

    public init(limits: Limits = Limits()) {
        state = Mutex(State(limits: limits))
    }

    /// Calls in flight by priority (tests and traces).
    public var inFlight: [CallPriority: Int] { state.withLock { $0.running.filter { $0.value > 0 } } }
    /// Calls waiting by priority.
    public var waitingCount: [CallPriority: Int] {
        state.withLock { Dictionary(grouping: $0.waiting, by: \.priority).mapValues(\.count) }
    }

    /// Waits until a call of this priority may go. Throws `CancellationError` if the calling task
    /// is cancelled while it waits.
    /// `task`: the task the call is for, so the tasks that work at once share the places fairly.
    public func admit(_ priority: CallPriority, task: UUID? = nil, now: MonoInstant = .now) async throws -> Ticket {
        let id = state.withLock { s -> UInt64 in s.nextID += 1; return s.nextID }
        if let t = state.withLock({ s -> Ticket? in
            // Never ahead of a waiting call of the same or a higher priority.
            guard !s.waiting.contains(where: { $0.priority >= priority }), Self.mayGo(priority, s, now: now) else { return nil }
            s.running[priority, default: 0] += 1
            if let task { s.byTask[task, default: 0] += 1 }
            return Ticket(id: id, priority: priority, task: task)
        }) {
            return t
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let cancelled = state.withLock { s -> Bool in
                    if Task.isCancelled { return true }
                    s.waiting.append(Waiter(id: id, priority: priority, task: task, resume: c))
                    return false
                }
                if cancelled { c.resume(throwing: CancellationError()) }
                self.wakeUp()
            }
        } onCancel: {
            let w = state.withLock { s -> Waiter? in
                guard let i = s.waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return s.waiting.remove(at: i)
            }
            w?.resume.resume(throwing: CancellationError())
        }
        return Ticket(id: id, priority: priority, task: task)
    }

    /// The call ended (answered, failed or cancelled): its place goes to the next waiting call.
    public func done(_ ticket: Ticket) {
        state.withLock { s in
            s.running[ticket.priority] = max(0, (s.running[ticket.priority] ?? 0) - 1)
            if let task = ticket.task {
                let left = (s.byTask[task] ?? 0) - 1
                s.byTask[task] = left > 0 ? left : nil
            }
        }
        wakeUp()
    }

    /// Whether a call of `p` may go now, ignoring the queue.
    private static func mayGo(_ p: CallPriority, _ s: State, now: MonoInstant) -> Bool {
        switch p {
        case .voice: return true
        case .screen: return (s.running[.screen] ?? 0) + (s.running[.think] ?? 0) < s.limits.capacity
        // The thinker never takes the last place: one is always left for the hands.
        case .think: return (s.running[.screen] ?? 0) + (s.running[.think] ?? 0) < max(1, s.limits.capacity - 1)
        }
    }

    /// Lets waiting calls go: highest priority first; within one, the call of the task with the
    /// fewest calls in flight, then first come first served.
    private func wakeUp(now: MonoInstant = .now) {
        let go = state.withLock { s -> [Waiter] in
            var out: [Waiter] = []
            while true {
                func inFlight(_ i: Int) -> Int { s.waiting[i].task.map { s.byTask[$0] ?? 0 } ?? 0 }
                let order = s.waiting.indices.sorted { a, b in
                    if s.waiting[a].priority != s.waiting[b].priority { return s.waiting[a].priority > s.waiting[b].priority }
                    let x = inFlight(a), y = inFlight(b)
                    return x != y ? x < y : a < b
                }
                guard let i = order.first, Self.mayGo(s.waiting[i].priority, s, now: now) else { break }
                let w = s.waiting.remove(at: i)
                s.running[w.priority, default: 0] += 1
                if let task = w.task { s.byTask[task, default: 0] += 1 }
                out.append(w)
            }
            return out
        }
        for w in go { w.resume.resume() }
    }
}
