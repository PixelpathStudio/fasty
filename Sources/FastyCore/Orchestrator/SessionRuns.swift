import CoreGraphics
import FastyPlatform
import Foundation

/// The task runs: which exist, how many work at once, the one the user spoke to last, and the
/// model lane each has.
extension Session {
    // MARK: Several at once

    /// How many tasks work at the same time (decision D6). One more waits in the queue, and its
    /// row says so.
    public static let maxTasksAtOnce = 3

    /// The runs that are starting or whose loop runs, oldest start first.
    var workingRuns: [TaskRun] {
        runs.values.filter(\.working).sorted { $0.number < $1.number }
    }

    /// A task is running or starting.
    var working: Bool { runs.values.contains(where: \.working) }

    /// A task's loop runs.
    var looping: Bool { runs.values.contains { $0.loop != nil } }

    /// One more task may start now: fewer than the limit work or are being started.
    var slotFree: Bool {
        let starting = beginning.filter { runs[$0]?.working != true }.count
        // One whose work is done and is only being told on the stage takes no place.
        return workingRuns.filter { !$0.explainedAll }.count + starting < Self.maxTasksAtOnce
    }

    /// A task starts a fresh conversation: its run is made, with a lane, a look and a grant of
    /// its own. Runs whose tasks are over leave here; nothing else in the session removes a run.
    func admit(_ t: TaskItem) -> TaskRun {
        // Its own earlier run, whose conversation cannot go on.
        if let old = runs[t.id] {
            old.loop?.cancel()
            retire(old)
        }
        for r in Array(runs.values) where !r.working {
            let over = tasks[r.id].map { $0.status.isFinal } ?? true
            if over || !r.live { retire(r) }
        }
        // The builder the session was given looks for one task at a time: the next task takes
        // it when no run has it (so a look prepared while the user spoke is this task's first
        // look), and a task that starts beside another gets one of its own.
        let first = deps.builder
        let builder = runs.values.contains { $0.builder === first } ? first.another() : first
        let run = TaskRun(id: t.id, lane: Lane.act.of(t.id), builder: builder)
        run.log = legacy.log
        run.trajectory = legacy.trajectory
        // Lines said for the next look, whichever task takes it, are taken once.
        run.interruptRecord = legacy.interruptRecord
        legacy.interruptRecord = []
        runs[t.id] = run
        // The conversation prepared while the user spoke is this run's own, warm.
        if spare.prefixReady {
            run.chain = spare
            spare = Chain()
            laneWork { await $0.move(lane: .act, to: run.lane) }
        }
        return run
    }

    /// The run leaves: what it logged, read and still had to say stays for the next conversation,
    /// its lane and connection close, and a step of it still on its way posts nothing more.
    func retire(_ run: TaskRun) {
        guard runs[run.id] === run else { return }
        runs[run.id] = nil
        // What it still had to say to its own model was about its own task: it is not said to
        // the next one. Lines that belong to no task stay (`tellNextLook`).
        let unsaid = legacy.interruptRecord
        legacy = run.legacy
        legacy.interruptRecord = unsaid
        run.live = false
        dropThinker(run)
        run.permit.revoke()
        leave(run)
        run.chain = Chain()
        let lane = run.lane
        laneWork {
            await $0.close(lane: lane)
        }
        if lastAddressed == run.id { lastAddressed = nil }
    }

    // MARK: Running

    /// `run` is a running task from now on.
    func markRunning(_ run: TaskRun) {
        run.running = true
        deps.spend.taskRunning(run.id)
    }

    /// `run` is no longer a running task: the hands, its apps and its window are free.
    func clearRunning(_ run: TaskRun) {
        guard run.running else { return }
        run.running = false
        leave(run)
        deps.spend.taskStopped(run.id)
    }

    /// The run stopped working: it holds nothing other tasks wait for.
    func leave(_ run: TaskRun) {
        traceLease(leases.leave(run.id))
        run.tookHands = false
        run.workArea = nil
        run.phase = .idle
        syncWorkAreas()
        // The windows Fasty moved for it go back where they were (THIRD_RUN_PLAN E).
        if !placedWindows.isEmpty {
            let id = run.id
            Task {
                await self.restoreWindows(leaving: id)
                await self.restoreOwed()
            }
        }
        // What the session shows follows the runs that still work.
        if (Self.busiest(runs.values.filter(\.working).map(\.phase)) ?? ownState) != state { setState(ownState, nil) }
    }

    /// The windows the working tasks are in: your mouse outside all of them is yours.
    func syncWorkAreas() {
        let areas = runs.values.filter(\.working).compactMap(\.workArea)
        let user = deps.user, before = workAreaChain
        workAreaChain = Task {
            await before?.value
            await user.setWorkAreas(areas)
        }
    }

    /// The judge sees the run's own task only, each part marked (plan section 6, rule 4).
    func judgeText(_ run: TaskRun) -> String {
        run.runningID.flatMap { tasks[$0]?.judgeText } ?? run.log.latestRequest
    }

    // MARK: The task the user spoke to last

    /// The user's words, a click or an answer named this task: words that name none are about it.
    func address(_ id: UUID?) {
        if let id { lastAddressed = id }
    }

    /// The working task the user most recently spoke to, started or changed; with none, the one
    /// that started last. Stop, "wait" and "cancel that" with no task named mean this one.
    var addressedRun: TaskRun? {
        if let id = lastAddressed, let r = runs[id], r.working { return r }
        return workingRuns.last
    }

    /// The same, as a task of the list: the addressed working task, else the oldest running one.
    var addressedTask: TaskItem? {
        if let r = addressedRun, let t = tasks[r.id] { return t }
        return tasks.running
    }

    // MARK: Logs and lines with no run of their own

    /// A log line that belongs to no one run (a control, a question that ran out): it goes to
    /// the task's run when it has one, else to every run, else to what the next run starts from.
    func logEvent(_ text: String, task: UUID? = nil) {
        if let id = task, let r = runs[id] { return r.log.event(text) }
        if runs.isEmpty { return legacy.log.event(text) }
        for r in runs.values { r.log.event(text) }
    }

    /// A line about the Mac for the model's next unasked look (the mode changed, the lock
    /// screen): every task that is working now is told, else the next one to start. A run whose
    /// task is over never takes it (its lines would be left behind with it).
    func tellNextLook(_ text: String) {
        let takers = runs.values.filter { r in r.working || (r.live && tasks[r.id].map { !$0.status.isFinal } == true) }
        if takers.isEmpty { return legacy.interruptRecord.append(text) }
        for r in takers { r.interruptRecord.append(text) }
    }

    // MARK: The model lanes

    /// The link's own lane changes (a move, a close), in order. `lanesSettled` waits for them
    /// before a lane is used.
    func laneWork(_ work: @escaping @Sendable (any ModelLink) async -> Void) {
        let model = deps.model, before = laneMoves
        laneMoves = Task {
            await before?.value
            await work(model)
        }
    }

    func lanesSettled() async {
        await laneMoves?.value
    }

    // MARK: What the session shows

    /// What one task is doing, or (`run` nil) what the session itself is: idle, listening or
    /// degraded. The session shows the busiest of its working runs, and its own state when none
    /// is busy.
    func setState(_ s: SessionState, _ message: String?, run: TaskRun? = nil) {
        if let run, Self.phases.contains(s) {
            run.phase = s
            // A task is at work again: the pause to hear a change is over.
            if ownState == .paused { ownState = .idle }
        } else {
            run?.phase = .idle
            ownState = s
        }
        let shown = Self.busiest(runs.values.filter(\.working).map(\.phase)) ?? ownState
        if shown != state && !state.canMove(to: shown) {
            Task { await self.trace("state.unexpected", ["from": .string(self.state.rawValue), "to": .string(shown.rawValue)]) }
        }
        let changed = shown != state
        state = shown
        // A task unseen beside the Gate's question shows no state; the Gate's yes shows it.
        if (changed || message != nil), !unseen { showState(shown, message) }
    }

    /// The states a task can be in while it works.
    static let phases: [SessionState] = [.confirming, .acting, .settling, .watching, .planning, .paused]

    /// The one the session shows when several tasks work: a card waiting for the user first,
    /// then a task acting, and a paused one only when nothing else moves.
    static func busiest(_ phases: [SessionState]) -> SessionState? {
        Self.phases.first { phases.contains($0) }
    }

    /// A card of some task is up.
    var confirming: Bool { runs.values.contains { $0.phase == .confirming } }
}
