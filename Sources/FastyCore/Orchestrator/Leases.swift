import FastyPlatform
import Foundation

/// The one registry of who may act where (realtime plan 4.3; SMART_DESIGN_PLAN 5.10).
///
/// - **The hands**: the pointer, the keyboard, the clipboard and the front app. There is one
///   pair. They are lent to one task for a whole unit of work (a click,
///   the focus check and the typing or paste that follow) and are never handed over inside it.
///   Tasks that want them wait in line, first come first served. The user always wins: keyboard
///   or click input in the last 2 s makes the user the owner, and input in a task's window
///   pre-empts that task.
/// - **The places**: several tasks run at once, each in its own window. A task has a place in an
///   app from when it opens it or acts in it for as long as it works. Alone in the app, the app
///   is whole its own. Two tasks are in one app only when each has windows of its own there
///   (`share`, STAGE_PLAN 8.1); otherwise the second waits, in the order they first asked.
///
/// Owned by the session actor; pure and deterministic.
public struct Leases: Sendable {
    public enum Owner: Sendable, Equatable {
        case user
        /// A task (it may hold the hands).
        case task(UUID)

        /// The owner's kind for traces (never an id).
        public var kind: String {
            switch self {
            case .user: "user"
            case .task: "task"
            }
        }
    }

    /// Input this recent makes the user the owner.
    public static let userRecency: Double = 2

    /// The task holding the hands now.
    public private(set) var holder: Owner?
    /// The tasks waiting for the hands, in the order they asked.
    public private(set) var line: [UUID] = []
    /// The last keyboard or click input from the user (the talk key never reaches here).
    public private(set) var lastUserInput: MonoInstant?
    /// What one task has of one app.
    public struct Place: Sendable, Equatable {
        public var pid: pid_t
        public var task: UUID
        /// When it became the task's.
        public var since: MonoInstant
        /// The task's own windows, by number, while the app is shared; empty: the whole app.
        public var windows: Set<Int> = []
        /// It works there: it opened the app or acted in it. False: it only looks at it, or asked
        /// for it, and the app is free once it works in another (`worksIn`).
        public var works = true
    }

    /// Who works where.
    public private(set) var places: [Place] = []
    /// The app each task is waiting for, while another task has it.
    public private(set) var appWaits: [UUID: pid_t] = [:]
    /// When each task first asked for an app it does not have: the order they are served in.
    private var asked: [UUID: [pid_t: MonoInstant]] = [:]
    /// The windows of a shared app that were there when it was shared, or were given out since:
    /// any other one is new.
    private var known: [pid_t: Set<Int>] = [:]
    /// The app a window is being made in for a task that has no place there yet.
    public var making: pid_t?
    /// A window that opens this long after a task's step in the app may still be that step's.
    static let stepOpensWithin = 5.0

    public init() {}

    // MARK: The hands

    /// Keys, clicks, drags and scrolls are the user acting; moving the pointer or pressing a
    /// modifier alone is not.
    static func isAction(_ kind: PhysicalInputKind) -> Bool {
        [.keyDown, .mouseDown, .mouseDrag, .scroll].contains(kind)
    }

    /// The current owner of the hands: the user while their input is recent, else the holder.
    public func owner(now: MonoInstant = .now) -> Owner? {
        if userActive(now: now) { return .user }
        return holder
    }

    /// The task holding the hands now, if a task does.
    public var handsTask: UUID? {
        if case .task(let id)? = holder { return id }
        return nil
    }

    /// The user typed or clicked in the last 2 s.
    public func userActive(now: MonoInstant = .now) -> Bool {
        lastUserInput.map { seconds(from: $0, to: now) < Self.userRecency } ?? false
    }

    /// Whether `owner` may take the hands and bring an app to the front now: the user hasn't
    /// typed or clicked in 2 s, no full-screen window that is not the owner's own is in front
    /// (`frontFullScreen`; a task's own full-screen window never holds it back: THIRD_RUN_PLAN
    /// D), no one else holds the hands, and no other task asked for them first.
    public func mayActivate(for owner: Owner, frontFullScreen: Bool, now: MonoInstant = .now) -> Bool {
        if owner == .user { return true }
        guard !userActive(now: now), !frontFullScreen else { return false }
        if holder == owner { return true }
        guard holder == nil else { return false }
        if case .task(let id) = owner, let first = line.first { return first == id }
        return true
    }

    /// Who has the hands while `owner` cannot take them: the holder, else the task ahead in the line.
    /// Nobody is ahead of the one that holds them: a holder that asks again in the same unit of
    /// work (a click, then its typing) never waits behind a task that is waiting for the holder.
    public func ahead(of owner: Owner) -> Owner? {
        if let h = holder { return h == owner ? nil : h }
        if case .task(let id) = owner, let first = line.first, first != id { return .task(first) }
        return nil
    }

    /// Another task is in the line for the hands.
    public func othersWait(than task: UUID) -> Bool { line.contains { $0 != task } }

    /// A task wants the hands: it takes its place in the line (once).
    public mutating func queue(_ task: UUID) {
        if !line.contains(task) { line.append(task) }
    }

    /// The task no longer waits for the hands (it has them, or gave up).
    public mutating func leaveLine(_ task: UUID) {
        line.removeAll { $0 == task }
    }

    /// A change of hands, for the `lease` trace (realtime plan 4.4): who, never what they do or
    /// which app.
    public struct Change: Sendable, Equatable {
        public enum Event: String, Sendable { case grant, preempt, release }
        public var event: Event
        public var owner: Owner

        public init(event: Event, owner: Owner) {
            self.event = event
            self.owner = owner
        }

        public var traceFields: [String: JSONValue] {
            ["resource": .string("hands"), "event": .string(event.rawValue), "owner": .string(owner.kind)]
        }
    }

    /// Takes the hands for a task. False when someone else holds them.
    @discardableResult
    public mutating func acquire(_ owner: Owner) -> Bool {
        acquiring(owner).granted
    }

    /// `acquire`, with the grant it made when the hands were not already this owner's.
    public mutating func acquiring(_ owner: Owner) -> (granted: Bool, change: Change?) {
        if owner == .user { return (false, nil) }
        if let h = holder, h != owner { return (false, nil) }
        let fresh = holder == nil
        holder = owner
        if case .task(let id) = owner { leaveLine(id) }
        return (true, fresh ? Change(event: .grant, owner: owner) : nil)
    }

    /// Gives the hands back. Returns the release, or nil when `owner` did not hold them. A
    /// task's apps stay its own: it goes on working in them.
    @discardableResult
    public mutating func release(_ owner: Owner) -> Change? {
        guard holder == owner else { return nil }
        holder = nil
        return Change(event: .release, owner: owner)
    }

    /// Physical input from the user. Returns the task it pre-empts.
    ///
    /// A key goes to the app in front (`frontPID`): in an app a task works in, it takes that
    /// task over; in any other app it is the user's own business while the tasks' windows show
    /// beside it, and the tasks' steps wait for the hands (VISIBLE_MULTITASK_PLAN 9). Pointer
    /// input reaches here only inside a window a task works in (InputArbiter's work areas):
    /// `pointerTask` is the task whose window it is in, when that is known. With neither known,
    /// it takes over whoever holds the hands. `mouseGrace`: a pointer move Fasty itself caused.
    public mutating func userInput(_ kind: PhysicalInputKind, at: MonoInstant, frontPID: pid_t?, frontWindow: Int? = nil,
                                   pointerTask: UUID? = nil, mouseGrace: Bool = false) -> Owner? {
        if Self.isAction(kind) { lastUserInput = max(lastUserInput ?? at, at) }
        if kind == .mouseMove, mouseGrace { return nil }
        if kind == .keyDown {
            if let front = frontPID, !places.isEmpty { return task(in: front, window: frontWindow).map { .task($0) } }
            return holder
        }
        if let pointerTask { return .task(pointerTask) }
        return holder
    }

    // MARK: The places

    /// The task that has this app, if one does: the first to come, when several have windows there.
    public func appOwner(_ pid: pid_t) -> UUID? { places.first { $0.pid == pid }?.task }

    public func place(of task: UUID, in pid: pid_t) -> Place? { places.first { $0.pid == pid && $0.task == task } }

    /// The task whose window `window` of the app is (nil: not known which window).
    public func task(in pid: pid_t, window: Int?) -> UUID? {
        let here = places.filter { $0.pid == pid }
        if here.count < 2 { return here.first?.task }
        return window.flatMap { n in here.first { $0.windows.contains(n) }?.task }
    }

    /// The apps a task has a place in.
    public func apps(of task: UUID) -> Set<pid_t> { Set(places.filter { $0.task == task }.map(\.pid)) }

    /// Every app a task has a place in.
    public var claimedApps: Set<pid_t> { Set(places.map(\.pid)) }

    /// The windows of other tasks in apps `task` has a place in.
    public func othersWindows(than task: UUID) -> Set<Int> {
        let mine = apps(of: task)
        return places.filter { $0.task != task && mine.contains($0.pid) }.reduce(into: []) { $0.formUnion($1.windows) }
    }

    /// The task's own windows in the apps it shares.
    public func ownWindows(of task: UUID) -> [pid_t: Set<Int>] {
        places.filter { $0.task == task && !$0.windows.isEmpty }.reduce(into: [:]) { $0[$1.pid] = $1.windows }
    }

    /// What a task that wants an app is told.
    public enum AppAnswer: Sendable, Equatable {
        /// It has a place there now.
        case yours
        /// Another task has it, or asked for it first: wait.
        case wait(UUID)
        /// Another task has it and is itself waiting for an app of this task: waiting would
        /// never end.
        case never(UUID)
    }

    /// A task wants an app. Its own already, or free with nobody ahead in the line: it has it.
    /// Another task's: it waits, and the registry remembers what for, so two tasks waiting for
    /// each other are found out.
    public mutating func claim(_ pid: pid_t, for task: UUID, looking: Bool = false, now: MonoInstant = .now) -> AppAnswer {
        if let i = places.firstIndex(where: { $0.pid == pid && $0.task == task }) {
            if !looking { places[i].works = true }
            appWaits[task] = nil
            asked[task]?[pid] = nil
            return .yours
        }
        let since = asked[task]?[pid] ?? now
        guard let owner = appOwner(pid) else {
            // Free: the one that asked first has it, of those that wait for it now.
            let ahead = appWaits.filter { $0.key != task && $0.value == pid }
                .compactMap { id, _ in asked[id]?[pid].map { (id, $0) } }.filter { $0.1 < since }.min { $0.1 < $1.1 }
            if let ahead {
                asked[task, default: [:]][pid] = since
                appWaits[task] = pid
                return .wait(ahead.0)
            }
            places.append(Place(pid: pid, task: task, since: now, works: !looking))
            appWaits[task] = nil
            asked[task]?[pid] = nil
            return .yours
        }
        asked[task, default: [:]][pid] = since
        // Follow who waits for whom from the task that has it.
        var seen: Set<UUID> = [task]
        var next: UUID? = owner
        while let n = next, !seen.contains(n) {
            seen.insert(n)
            next = appWaits[n].flatMap { appOwner($0) }
        }
        if next == task {
            appWaits[task] = nil
            return .never(owner)
        }
        appWaits[task] = pid
        return .wait(owner)
    }

    /// `task` comes into an app other tasks work in, with a window of its own there. `present`:
    /// the app's windows on screen now; `first`: the windows of the one task that had the app
    /// whole until now.
    public mutating func share(_ pid: pid_t, with task: UUID, window: Int, first: Set<Int>, present: Set<Int>, now: MonoInstant = .now) {
        if let i = places.firstIndex(where: { $0.pid == pid && $0.windows.isEmpty }) { places[i].windows = first }
        places.append(Place(pid: pid, task: task, since: now, windows: [window], works: false))
        known[pid, default: []].formUnion(present.union([window]))
        appWaits[task] = nil
        asked[task]?[pid] = nil
    }

    /// Another window for a task whose windows in a shared app are all gone.
    public mutating func replaceWindow(_ pid: pid_t, of task: UUID, with window: Int) {
        guard let i = places.firstIndex(where: { $0.pid == pid && $0.task == task }) else { return }
        places[i].windows = [window]
        known[pid, default: []].insert(window)
    }

    /// Reads the windows of the shared apps as they are now. One that is new is the task's that
    /// has the hands, when it has a place there, else of the one whose step (`acted`: when each
    /// last did one) was the last there and just now. No task's step opened any other: it is the
    /// owner's, and no task works in it. An app that only one task is left in is whole its own again once its own
    /// window is the one in front of the app's.
    public mutating func note(_ scene: Scene, acted: [UUID: MonoInstant], now: MonoInstant = .now) {
        for pid in Set(places.filter { !$0.windows.isEmpty }.map(\.pid)) {
            let present = scene.windows(of: pid).map(\.number)
            let here = places.indices.filter { places[$0].pid == pid }
            // Closed, or in front of the app's others: alone in the app, the app is whole its own.
            if here.count == 1, present.first.map(places[here[0]].windows.contains) ?? true || places[here[0]].windows.isDisjoint(with: present) {
                places[here[0]].windows = []
                known[pid] = nil
                continue
            }
            let new = Set(present).subtracting(known[pid] ?? [])
            guard !new.isEmpty, making != pid else { continue }
            func when(_ i: Int) -> MonoInstant? { acted[places[i].task].flatMap { seconds(from: $0, to: now) < Self.stepOpensWithin ? $0 : nil } }
            let last = here.filter { when($0) != nil }.max { when($0)! < when($1)! }
            if let i = here.first(where: { places[$0].task == handsTask }) ?? last { places[i].windows.formUnion(new) }
            known[pid, default: []].formUnion(new)
        }
    }

    /// The task stopped waiting for an app. It keeps its turn: it may come back to it.
    public mutating func stopWaitingForApp(_ task: UUID) {
        appWaits[task] = nil
    }

    /// One app is no longer the task's.
    public mutating func releaseApp(_ pid: pid_t, of task: UUID) {
        places.removeAll { $0.pid == pid && $0.task == task }
        forgetEmpty()
    }

    /// The task works in `pid`: the apps it only looked at are free.
    public mutating func worksIn(_ pid: pid_t, _ task: UUID) {
        places.removeAll { $0.task == task && !$0.works && $0.pid != pid }
        forgetEmpty()
    }

    /// The task's work is done: all its apps are free but `kept`.
    public mutating func releaseApps(of task: UUID, keeping kept: Set<pid_t>) {
        places.removeAll { $0.task == task && !kept.contains($0.pid) }
        forgetEmpty()
    }

    /// The app quit: it is nobody's.
    public mutating func appQuit(_ pid: pid_t) {
        places.removeAll { $0.pid == pid }
        forgetEmpty()
    }

    /// Words left the task: the apps it took up only after they came are free. It takes one
    /// again at its next step there, when what is left of it needs it.
    public mutating func releaseApps(of task: UUID, takenSince since: MonoInstant) {
        places.removeAll { $0.task == task && $0.since >= since }
        forgetEmpty()
    }

    /// The task stopped working: its places are free, it waits for nothing and holds nothing.
    /// Returns the release of the hands when it held them.
    @discardableResult
    public mutating func leave(_ task: UUID) -> Change? {
        places.removeAll { $0.task == task }
        appWaits[task] = nil
        asked[task] = nil
        forgetEmpty()
        leaveLine(task)
        return release(.task(task))
    }

    private mutating func forgetEmpty() {
        let apps = claimedApps
        known = known.filter { apps.contains($0.key) }
    }
}
