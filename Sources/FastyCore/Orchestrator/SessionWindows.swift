import CoreGraphics
import FastyPlatform
import Foundation

/// The hands, the task's windows and looking at them.
extension Session {
    // MARK: The task's windows, all on screen (VISIBLE_MULTITASK_PLAN 9)

    /// What a task's run does before its first model turn (`takeFirstLook`).
    struct FirstLook {
        var task: TaskItem
        var fresh: Bool
        var note: String?
        var userText: String?
    }

    /// `lease` (realtime plan 4.4): a grant, pre-emption or release of the hands or of an app, by
    /// resource and owner kind.
    func traceLease(_ c: Leases.Change?) {
        guard let c, let trace = deps.trace else { return }
        let fields = c.traceFields
        Task { await trace.write("lease", .object(fields)) }
    }

    /// The window a step acts in comes to the front for that step (VISIBLE_MULTITASK_PLAN 9): only
    /// with the hands' grant (you are not typing or clicking, and no full-screen window is in
    /// front), waiting as long as that takes, in the task's own run. It is the task's target from
    /// then on, so keys and typing go there. Anything but `.go`: nothing may be posted (the task
    /// was stopped, cancelled, interrupted or corrected while it waited, or something Fasty can
    /// route around stood in the way: `WaitEnd`).
    func bringForward(_ run: TaskRun, _ pid: pid_t, why: String) async -> WaitEnd {
        if unseen { return .stopped }
        // The app is this task's first (another task may be working in it), then the hands.
        let app = await claimApp(run, pid)
        guard app == .go else { return app }
        if run.runningID != nil {
            let hands = await takeHands(run)
            guard hands == .go else { return hands }
        }
        if run.interrupt != nil { return .stopped }
        await run.builder.setTarget(pid: pid)
        await bringUp(run, pid)
        // Act only once it is really in front (21 Dec bench: a click 120 ms after asking found the
        // element still covered); its windows are ordered a moment after it becomes active.
        // A stop, "no" or your own input ends the wait at once: the task's row must not go on
        // saying it works for as long as an app takes to come forward.
        let started = MonoInstant.now
        while seconds(from: started, to: .now) < 1.5, run.interrupt == nil, await screenView(run).frontmostPID != pid {
            try? await Task.sleep(for: .milliseconds(30))
        }
        if run.interrupt != nil { return .stopped }
        try? await Task.sleep(for: .milliseconds(80))
        await noteFront()
        await noteScreenApps(run)
        await trace("front", ["why": .string(why)])
        return .go
    }

    /// A task's app comes in front now if the hands lease grants it (realtime X3); else its first
    /// step that acts brings it forward once you pause (`bringForward`). Never a wait here, so
    /// `handle` and the Listener behind it are never held by your typing.
    func bringForwardIfFree(_ run: TaskRun, _ pid: pid_t, task id: UUID) async {
        await run.builder.setTarget(pid: pid)
        if unseen { return }
        await activateIfFree(pid, for: .task(id))
    }

    /// Brings an app in front now if the hands are free for `owner`, holding them for just
    /// that: no other task's step is in the middle of a click and its typing. False: not now.
    @discardableResult
    func activateIfFree(_ pid: pid_t, for owner: Leases.Owner) async -> Bool {
        guard await handsGranted(to: owner) else { return false }
        let had = leases.holder == owner
        guard leases.acquire(owner) else { return false }
        if case .task(let id) = owner, let run = runs[id] { await bringUp(run, pid) } else { _ = await deps.input?.perform(.activate(pid: pid)) }
        if !had { leases.release(owner) }
        return true
    }

    /// The rest of a script acts with `pid`'s window as its target and the app in front now:
    /// its freshness is measured from here, not from the look the script was planned on
    /// (VERIFIED_7 P2). Your input before now is counted in: every caller has just waited for the
    /// hands or watched the screen settle, so it is behind us.
    func rebase(_ run: TaskRun, _ baseline: inout FreshnessFingerprint?, on pid: pid_t) async {
        baseline?.physicalInputCount = await deps.user.physicalInputCount()
        let scene = await screenView(run)
        // Another app's window was never looked at: no point of the look is in it, and there is
        // no frame or scroll position of it to compare. The same app keeps the look's.
        if baseline?.targetPID != pid {
            baseline?.windowFrame = nil
            baseline?.scrollElement = nil
            baseline?.scrollPosition = nil
        }
        baseline?.targetPID = pid
        baseline?.targetWindowNumber = scene.windows(of: pid).first?.number
        baseline?.childWindows = scene.windows(of: pid).first.map { ObservationBuilder.childWindows(of: $0, in: scene) }
        baseline?.frontPID = scene.frontmostPID
    }

    /// The one focus rule (realtime 4.3, X3): whether `owner` may bring an app in front now, by
    /// the hands lease, with the window in front read for full screen.
    func handsGranted(to owner: Leases.Owner) async -> Bool {
        if owner == .user { return true }
        return leases.mayActivate(for: owner, frontFullScreen: await foreignFullScreen(for: owner) != nil)
    }

    /// The full-screen window in front, when it is not one of `owner`'s own apps (THIRD_RUN_PLAN
    /// D): bringing anything in front of it would take the user out of what they are watching.
    /// A task's own window in full screen never holds that task back (25 Dec: a task waited
    /// 162 s on a window it had itself put in full screen). Returns the app's name; nil: no
    /// full-screen window in front, or it is the task's own.
    func foreignFullScreen(for owner: Leases.Owner) async -> String? {
        guard await deps.scene.frontWindowIsFullScreen() else { return nil }
        var scene = await deps.scene.scene()
        if case .task(let id) = owner, let run = runs[id] { scene = await screenView(run) }
        let name = scene.frontmostName ?? "another app"
        guard case .task(let id) = owner, let front = scene.frontmostPID else { return name }
        if leases.apps(of: id).contains(front) { return nil }
        if let run = runs[id] {
            if run.taskApps.contains(front) { return nil }
            if await run.builder.targetPID == front { return nil }
        }
        return name
    }

    // MARK: A window for each task (STAGE_PLAN 8.1)

    /// The screen as `run` sees it: the one place where other tasks' windows are left out.
    /// Everything a task asks of "the app's window" or "the app in front" goes through here.
    func screenView(_ run: TaskRun) async -> Scene {
        let s = await deps.scene.scene()
        noteWindows(s)
        lastDisplays = s.displays
        return seen(s, by: run)
    }

    private func noteWindows(_ s: Scene) {
        leases.note(s, acted: workingRuns.reduce(into: [:]) { $0[$1.id] = $1.lastActionAt })
    }

    func seen(_ s: Scene, by run: TaskRun) -> Scene {
        s.seen(without: leases.othersWindows(than: run.id), mine: leases.ownWindows(of: run.id))
    }

    /// The window on top at a point, as `run` sees it: one that is not its own, of an app it
    /// shares with another task, is no window of that app's for it.
    func topmost(_ run: TaskRun, at p: CGPoint) async -> WindowInfo? {
        guard var w = await deps.scene.topmostWindow(at: p) else { return nil }
        if w.isOrdinary, let own = leases.ownWindows(of: run.id)[w.pid], !own.contains(w.number) { w.pid = Scene.anotherTasksWindow }
        return w
    }

    /// The app and the window in front, for the owner's next key (`Leases.userInput`).
    func noteFront() async {
        let s = await deps.scene.scene()
        frontPID = s.frontmostPID
        frontWindow = s.frontmostPID.flatMap { s.windows(of: $0).first?.number }
    }

    /// The task's own window of an app it shares with another task; nil: the app is not shared.
    func ownWindow(_ run: TaskRun, of pid: pid_t) async -> WindowInfo? {
        guard leases.ownWindows(of: run.id)[pid] != nil else { return nil }
        return await screenView(run).windows(of: pid).first
    }

    /// The task's window of `pid` comes to the front: that very window where the app shows
    /// windows of other tasks too, else the app.
    func bringUp(_ run: TaskRun, _ pid: pid_t) async {
        if let own = await ownWindow(run, of: pid) { _ = await deps.input?.perform(.raise(own)) }
        else { _ = await deps.input?.perform(.activate(pid: pid)) }
    }

    /// A window of its own for `run` in an app another task works in. Only in an app that opens
    /// web addresses: there each window stands for itself. One Fasty made for an earlier task
    /// and that nobody has now, else a new one. Made with the hands, so that nothing another
    /// task is typing lands in it. Nil: this app gives none, and the task waits for the app.
    func makeOwnWindow(_ run: TaskRun, in pid: pid_t) async -> WaitEnd? {
        guard let input = deps.input, !unseen, await input.opensAddresses(pid: pid) else { return nil }
        let hands = await takeHands(run)
        guard hands == .go else { return hands }
        let before = await deps.scene.scene().windows(of: pid)
        let numbers = Set(before.map(\.number))
        // The window the task that has the app works in: known, or this one waits.
        guard let owner = leases.appOwner(pid) else { return nil }
        let its = runs[owner]?.lastTargetWindow.flatMap { numbers.contains($0) ? $0 : nil } ?? before.first?.number
        guard let its else { return nil }
        // All it worked in there stay its own.
        let theirs = (runs[owner]?.usedWindows ?? []).intersection(numbers).union([its])
        let taken = leases.places.filter { $0.pid == pid }.reduce(into: theirs) { $0.formUnion($1.windows) }
        var mine = before.first { madeWindows.contains($0.number) && !taken.contains($0.number) }?.number
        let made = mine == nil
        // Until it is given to this task, no look of another one takes it for its own.
        leases.making = pid
        defer { leases.making = nil }
        if made {
            guard await input.perform(.newWindow(pid: pid)).isOK else { return nil }
            let from = MonoInstant.now
            while mine == nil, seconds(from: from, to: .now) < config.openWaitSeconds, run.interrupt == nil {
                mine = await deps.scene.scene().windows(of: pid).first { !numbers.contains($0.number) }?.number
                if mine == nil { try? await Task.sleep(for: .milliseconds(30)) }
            }
        }
        guard let mine else { return run.interrupt == nil ? nil : .stopped }
        madeWindows.insert(mine)
        if leases.place(of: run.id, in: pid) != nil {
            leases.replaceWindow(pid, of: run.id, with: mine)
        } else {
            leases.share(pid, with: run.id, window: mine, first: theirs, present: numbers)
        }
        await trace("window.own", .object(correlation(run.id).merging(["made": .bool(made)]) { a, _ in a }))
        await noteScreenApps(run)
        return .go
    }

    // MARK: Waits, by who can end them (THIRD_RUN_PLAN D)

    /// How a wait of the harness for the hands or for an app ended.
    enum WaitEnd: Equatable {
        /// What was waited for is the task's: the step goes on.
        case go
        /// The task was stopped, cancelled or interrupted, by the owner or by their input, and by
        /// nothing else: nothing is posted, and the step is told as the owner's doing.
        case stopped
        /// Words that correct the task came: the step is not done, and the hands read them.
        case corrected
        /// Something Fasty can route around stood in the way for `SessionConfig.routableWaitSeconds`: the
        /// step is not done, and its result (`Outcome.busy`) names the blocker, so the model
        /// or the planner takes another route.
        case busy(String)
        /// Two tasks each wait for an app of the other's, for the second time: no wait can
        /// end that, so the step is refused (`Outcome.blocked`) and the goal is left.
        case refused(String)
    }

    /// What a row says after it, while a step waits out a blocker that already ended a step of
    /// the task with an outcome: no other route is asked for a second time.
    public static let waitingItOut = " · waiting for it to end"

    /// A wait on something other than the owner's input, while it goes on.
    struct RoutableWait {
        var since: MonoInstant
        /// `hands` or `app`.
        var what: String
        /// The blocker is waited out (`waitsOut`): the task goes on by itself when it goes.
        var out = false
    }

    /// Whether the blocker `key` is waited out. The first time a blocker stands in the way of a
    /// run for the bound, the step (or the look) ends `busy` and the model takes another route.
    /// When the model has been told of it and a later step of the same run meets it again, no
    /// model can do more: the task waits for that one thing, with the reason on its row and one
    /// line of Fasty's that says how it ends (`sayWaitsFor`), until the blocker goes or changes.
    /// A stop and a correction still end it. So `busy` never loops with model calls, and a
    /// blocker the model has not heard of yet is never waited out.
    func waitsOut(_ run: TaskRun, _ key: String) -> Bool { run.blockers.values.contains { $0.key == key && $0.told } }

    /// The blocker `key` ended a step of `run` and the model has not been called since: it
    /// stands for the next step or look at once, without its bound over again.
    func busyUntold(_ run: TaskRun, _ key: String) -> Bool { run.blockers.values.contains { $0.key == key && !$0.told } }

    /// A step of `run` ended `busy` on the blocker `key`, in its wait for `what`.
    func endedBusy(_ run: TaskRun, _ what: TaskRun.WaitsFor, _ key: String) {
        run.blockers[what] = TaskRun.Blocker(key: key, times: (run.blockers[what].map { $0.key == key ? $0.times : 0 } ?? 0) + 1)
    }

    /// The task waits for one thing now, its other work done or not possible: said once, with
    /// what ends it. `what` ends the wait; the task goes on by itself then.
    func sayWaitsFor(_ run: TaskRun, _ what: String, kind: String, blocker: String) async {
        let who = tasks[run.id].map { "Task \($0.number)" } ?? "The task"
        emit(.brief("\(who) is waiting for \(what). It goes on by itself then."))
        await trace("wait.out", .object(correlation(run.id).merging(["for": .string(kind), "blocker": .string(blocker)]) { a, _ in a }))
    }

    // MARK: Dialogs of macOS

    /// A permission, password or security dialog of macOS that stands in this task's way
    /// (THIRD_RUN_PLAN L12): one that came since the task began, or one on top of its window (of
    /// the main display, for a task with no window yet). One that was there before, elsewhere,
    /// holds nothing.
    func ownersDialog(_ run: TaskRun) async -> WindowInfo? {
        let scene = await deps.scene.scene()
        let dialogs = scene.windows.enumerated().filter { _, w in
            RiskClassifier.permissionDialogOwners.contains(w.ownerName) && w.alpha > 0.01 && w.bounds.width >= 40 && w.bounds.height >= 30
        }
        let before = run.dialogsBefore ?? Set(dialogs.map(\.element.number))
        run.dialogsBefore = before
        guard !dialogs.isEmpty else { return nil }
        let pid = await run.builder.targetPID
        let target = pid.flatMap { p in scene.windows.firstIndex { $0.pid == p && $0.isOrdinary } }
        return dialogs.first { i, w in
            if !before.contains(w.number) { return true }
            if let target { return i < target && w.bounds.intersects(scene.windows[target].bounds) }
            return scene.displays.first { $0.isMain }?.frame.intersects(w.bounds) ?? true
        }?.element
    }

    /// Holds the task while such a dialog is in front. Only the owner can end this, and Fasty
    /// never presses it: the wait shows on the row, is said once for each dialog, has no bound,
    /// and ends by itself when the dialog is gone. Only a stop ends it before that; words that
    /// come meanwhile are read with the call that follows. Returns whether it held.
    func waitForOwnersDialog(_ run: TaskRun) async -> Bool {
        guard await ownersDialog(run) != nil else { return false }
        let id = run.id
        let from = MonoInstant.now
        let why = "you to answer the macOS dialog"
        run.beginWait()
        run.awaitsDialog = true
        defer {
            run.awaitsDialog = false
            run.endWait()
            if tasks[id]?.waitingFor == why {
                tasks.update(id) { $0.waitingFor = nil }
                emitTasks()
            }
        }
        var ended = WaitEnd.go
        while true {
            if run.interrupt != nil || run.stopRequested || Task.isCancelled { ended = .stopped; break }
            guard let dialog = await ownersDialog(run) else { break }
            // A task still unseen has no row, and nothing is said for it before the yes.
            if unseenID != id {
                if tasks[id]?.waitingFor != why {
                    tasks.update(id) { $0.waitingFor = why }
                    emitTasks()
                }
                if dialogsSaid.insert(dialog.number).inserted {
                    let who = tasks[id].map { "Task \($0.number)" } ?? "The task"
                    emit(.brief("macOS is asking something only you can answer. \(who) goes on by itself when you have."))
                }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        // The owner's last key or click answered it. The hands go on once they have let go, so
        // that input does not make their first step wait and be looked at again.
        let gone = MonoInstant.now
        while ended == .go, run.interrupt == nil, !Task.isCancelled, userActing(since: from), seconds(from: gone, to: .now) < 3 {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let held = seconds(from: from, to: .now)
        if firstActions[id] != nil { firstActions[id]?.held += held }
        await traceWait(run, for: "dialog", owner: true, routable: false, from: from, ended: ended)
        return true
    }

    /// A wait Fasty can route around that is still going on after this long, with no outcome,
    /// is a fault of the harness (`SelfCheck.Check.waitUnended`).
    static let routableWaitFaultSeconds = SelfCheck.routableWaitFaultMs / 1000
    /// The same for a blocker that is waited out: the owner has been told, and it may
    /// rightly take minutes, but not for ever.
    static let waitedOutFaultSeconds = SelfCheck.waitedOutFaultMs / 1000

    /// The `wait` record: one for every wait of a step that showed on the task's row, written
    /// when it ends. `class`: who can end it (`owner`, `routable`, or `mixed` when both stood
    /// in the way in turn). `ended`: `go`, `outcome` (the blocker was named to the model),
    /// `corrected` or `stopped`. `out`: the blocker had already ended a step of this task with
    /// an outcome, and this wait waited it out (`waitsOut`), which has its own, longer bound.
    func traceWait(_ run: TaskRun, for what: String, owner: Bool, routable: Bool, from: MonoInstant, ended: WaitEnd, out: Bool = false) async {
        routableWaits[run.id] = nil
        let how: String
        switch ended {
        case .go: how = "go"
        case .stopped: how = "stopped"
        case .corrected: how = "corrected"
        case .busy, .refused: how = "outcome"
        }
        await trace("wait", .object(correlation(run.id).merging([
            "for": .string(what), "class": .string(owner && routable ? "mixed" : routable ? "routable" : "owner"),
            "ms": .number((seconds(from: from, to: .now) * 1000).rounded()), "ended": .string(how), "out": .bool(out),
        ]) { a, _ in a }))
    }

    /// A wait Fasty can route around that has gone on past its fault bound with no outcome
    /// (THIRD_RUN_PLAN D's self-check). Looked at with every look of any task, so a wait that
    /// never returns is still found.
    func recordUnendedWaits() async {
        for (id, w) in routableWaits where seconds(from: w.since, to: .now) > (w.out ? Self.waitedOutFaultSeconds : Self.routableWaitFaultSeconds) {
            let s = Int(seconds(from: w.since, to: .now))
            await selfFault(.waitUnended, cause: w.out ? w.what + ", waited out" : w.what, task: tasks[id]?.label,
                            what: w.out ? "a task has waited \(s) s for one blocker (\(w.what)) that did not go: what holds it does not let go"
                                : "a wait Fasty could route around (\(w.what)) is \(s) s old with no outcome: no step waits that long without a result naming the blocker",
                            data: ["seconds": .number(Double(s)), "for": .string(w.what), "out": .bool(w.out)])
        }
    }

    /// What a row says while its step waits for the owner (final plan 5.4).
    public static let waitingTyping = "Waiting · you're typing"

    public static let waitingFullScreen = "Waiting · full screen"

    /// What a row says while its step waits for the hands another task has.
    public static func waitingHands(task number: Int?) -> String {
        number.map { "Waiting · task \($0) has the pointer and keyboard" } ?? "Waiting · the pointer and keyboard are busy"
    }

    /// What a row says while another task works in the app its step needs.
    public static func waitingApp(_ app: String, task number: Int?) -> String {
        "Waiting · \(app) is in use" + (number.map { " by task \($0)" } ?? "")
    }

    /// Takes the hands for `run` (SMART_DESIGN_PLAN 5.10): the pointer, the keyboard, the
    /// clipboard and the front app are lent to one task for a whole unit of work, from its
    /// first step that needs them to the end of the script or its next wait (`giveBackHands`),
    /// and never handed over in between. Tasks wait in line, first come first served. Nothing
    /// comes in front without them.
    ///
    /// The wait is split by who can end it (THIRD_RUN_PLAN D):
    /// - The owner's typing and clicking always win, and only he can end that: the wait says
    ///   why on the task's row from its first moment, costs no model call, has no bound, and
    ///   ends about 2 s after he stops (`Leases.userRecency`).
    /// - Another task has the hands, or a full-screen window that is not this task's own is in
    ///   front: Fasty can route around that. After `SessionConfig.routableWaitSeconds` the wait ends with
    ///   `.busy` and the blocker's name, and the step's result carries it to the model. The
    ///   same blocker met again by a later step is waited out with no model call (`waitsOut`).
    /// - Words that correct the task end the wait at once, as a stop and a takeover do.
    ///
    /// The task's time limit does not run meanwhile (`TaskRun.beginWait`), so it ends no wait.
    ///
    /// `inFrontSince`: the step acts in the app already in front, so nothing comes forward and a
    /// full-screen window doesn't matter: of the owner, it waits only while his input since
    /// then is recent.
    func takeHands(_ run: TaskRun, inFrontSince: MonoInstant? = nil) async -> WaitEnd {
        let id = run.id
        let owner = Leases.Owner.task(id)
        // The step the capsule showed before the wait comes back after it.
        let before = tasks[id]?.busyWith
        var shown: String?
        let began = MonoInstant.now
        /// Since when something Fasty can route around has stood in the way, without a break.
        var routableSince: MonoInstant?
        var sawOwner = false, sawRoutable = false
        /// The blocker being waited out (`waitsOut`), once that is traced.
        var waitingOut: String?
        run.beginWait()
        defer {
            run.endWait()
            leases.leaveLine(id)
            routableWaits[id] = nil
            if let s = shown, tasks[id]?.busyWith == s {
                tasks.update(id) { $0.busyWith = before }
                emitTasks()
            }
        }
        func end(_ e: WaitEnd) async -> WaitEnd {
            if shown != nil { await traceWait(run, for: "hands", owner: sawOwner, routable: sawRoutable, from: began, ended: e, out: waitingOut != nil) }
            return e
        }
        while true {
            let fullScreen = inFrontSince == nil ? await foreignFullScreen(for: owner) : nil
            // A stop, "wait" or a takeover ends the wait at once: the task's run handles it, and
            // nothing is posted (a "wait" here used to take effect only once the hands came).
            if Task.isCancelled || run.stopRequested || run.interrupt != nil { return await end(.stopped) }
            // So do words that correct the task: the step they replace is not waited for.
            if run.corrected, !run.puttingBack { return await end(.corrected) }
            let ahead = leases.ahead(of: owner)
            var free = ahead == nil
            if free {
                if let since = inFrontSince { free = !userActing(since: since) }
                else { free = leases.mayActivate(for: owner, frontFullScreen: fullScreen != nil) }
            }
            if free {
                // Checked and taken with no wait between: no other task can take them here.
                let r = leases.acquiring(owner)
                if r.granted {
                    traceLease(r.change)
                    if !run.tookHands {
                        run.tookHands = true
                        if workingRuns.count > 1 { emitTasks() }
                    }
                    // The hands came: what stood in the way of them is over. What the task
                    // waits for in an app is not (STAGE_PLAN 8.2).
                    run.blockers[.hands] = nil
                    return await end(.go)
                }
            }
            // What really stands in the way, and who can end it, in the order in which it would
            // stop anyone: the owner's own input holds back every task, the ones ahead in the
            // line too, and only he ends it. Then a full-screen window that is not this task's.
            // Then the task that has the hands. A task that only waits in the line ahead has
            // nothing: what it waits for is what this one waits for.
            let typing = leases.userActive() || inFrontSince.map { userActing(since: $0) } == true
            if fullScreen != nil, !typing {
                // Its way is not free whoever else has the hands: it keeps nobody waiting behind
                // it, and lets go of the hands it has.
                leases.leaveLine(id)
                giveBackHands(run)
            } else {
                leases.queue(id)
            }
            var why = Self.waitingTyping
            var blocker: String?
            var key = ""
            /// What ends the wait, as the owner is told it.
            var until = ""
            if typing {
                // `why` as it is: his to end.
            } else if let app = fullScreen {
                why = Self.waitingFullScreen
                blocker = "a full-screen window of \(app), which is not this task's, is in front, and nothing may come in front of it"
                key = "fullscreen:\(app)"
                until = "you to leave the full-screen window of \(app)"
            } else if case .task(let other)? = ahead {
                why = Self.waitingHands(task: tasks[other]?.number)
                blocker = "task \(tasks[other]?.number.description ?? "") of Fasty's has the pointer and keyboard"
                key = "hands:task"
                until = "task \(tasks[other]?.number.description ?? "") to finish with the pointer and keyboard"
            } else if ahead != nil {
                why = Self.waitingHands(task: nil)
                blocker = "the pointer and keyboard are busy"
                key = "hands:busy"
                until = "the pointer and keyboard to be free"
            }
            if let blocker, waitsOut(run, key) {
                // The same blocker again, after the model already took its other route: it is
                // waited out here, with no model call, and the row says why.
                sawRoutable = true
                routableSince = nil
                why += Self.waitingItOut
                if routableWaits[id]?.out != true { routableWaits[id] = RoutableWait(since: .now, what: "hands", out: true) }
                if waitingOut != key {
                    waitingOut = key
                    await sayWaitsFor(run, until, kind: "hands", blocker: blocker)
                }
            } else if let blocker {
                sawRoutable = true
                let since = routableSince ?? .now
                routableSince = since
                routableWaits[id] = RoutableWait(since: since, what: "hands")
                if busyUntold(run, key) || seconds(from: since, to: .now) >= config.routableWaitSeconds {
                    endedBusy(run, .hands, key)
                    return await end(.busy("\(blocker), and has been for \(Int(config.routableWaitSeconds)) s, so this step was not done yet. Nothing was refused: the goal stays. Take another route now: a step that needs neither the pointer nor the keyboard and brings nothing forward (`click eN` or `set eN` in a window of this task that shows, `read`), or another row, and come back to this step after it. When nothing else is left, write this step again: Fasty then waits for the way to be free, without asking you again"))
                }
            } else {
                sawOwner = true
                routableSince = nil
                routableWaits[id] = nil
            }
            if shown != why {
                if shown == nil { await trace("lease", ["resource": "hands", "event": "wait", "owner": .string(owner.kind)]) }
                shown = why
                tasks.update(id) { $0.busyWith = why }
                emitTasks()
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The unit of work is over (the script ended, a wait began, a card is up, the task stopped):
    /// the hands go to the task that waited longest.
    func giveBackHands(_ run: TaskRun) {
        guard run.tookHands || leases.handsTask == run.id else { return }
        run.tookHands = false
        traceLease(leases.release(.task(run.id)))
        // Windows that were to go back while a script had the hands go back now.
        if !restoresOwed.isEmpty { Task { await self.restoreOwed() } }
        if workingRuns.count > 1 { emitTasks() }
    }

    /// `pid` becomes one of `run`'s apps (SMART_DESIGN_PLAN 5.10): two tasks never use the same
    /// app at once. While another task works in it this waits, without the hands, and the row
    /// says why. Fasty can route around that (THIRD_RUN_PLAN D): the wait ends when that task
    /// finishes, stops or waits on the user, and otherwise after `SessionConfig.routableWaitSeconds` with
    /// `.busy` and the blocker's name; the same blocker met again is waited out with no model
    /// call (`waitsOut`). It ends at once, `.busy`, when the other task is itself waiting for
    /// an app of this one (neither could ever go on), and `.refused` when that happens a
    /// second time; `.stopped` when this
    /// task was stopped or interrupted first; `.corrected` when words that correct the task
    /// came. The task's time limit does not run while it waits.
    func claimApp(_ run: TaskRun, _ pid: pid_t) async -> WaitEnd {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return .go }
        let id = run.id
        let before = tasks[id]?.busyWith
        var shown: String?
        let began = MonoInstant.now
        var name = "that app"
        var waitingOut = false
        /// A window of its own was tried for.
        var madeOwn = false
        run.beginWait()
        defer {
            run.endWait()
            leases.stopWaitingForApp(id)
            routableWaits[id] = nil
            if let s = shown, tasks[id]?.busyWith == s {
                tasks.update(id) { $0.busyWith = before }
                emitTasks()
            }
        }
        func end(_ e: WaitEnd) async -> WaitEnd {
            if shown != nil { await traceWait(run, for: "app", owner: false, routable: true, from: began, ended: e, out: waitingOut) }
            return e
        }
        while true {
            // Asked for, by a step or a look: it works there once a step did something there
            // (`noteTaskApp`).
            switch leases.claim(pid, for: id, looking: true) {
            case .yours:
                // Its windows there may all have been closed while another task works in the app.
                if let windows = leases.place(of: id, in: pid)?.windows, !windows.isEmpty, !madeOwn,
                   await screenView(run).windows(of: pid).isEmpty {
                    madeOwn = true
                    if let r = await makeOwnWindow(run, in: pid), r != .go { return await end(r) }
                }
                run.blockers[.app(pid)] = nil
                return await end(.go)
            case .never(let other):
                // A window of its own ends the circle where the app gives one.
                if !madeOwn {
                    madeOwn = true
                    if let r = await makeOwnWindow(run, in: pid) { return await end(r) }
                    giveBackHands(run)
                    continue
                }
                await trace("lease", ["resource": "app", "event": "cycle", "owner": "task"])
                // No wait can end this one: each task waits for the other's app. The first
                // time the step ends `busy` and the model takes another row; the same cycle
                // again is refused, and that goal is left.
                let key = "cycle:\(pid):\(other.uuidString)"
                let what = "task \(tasks[other]?.number.description ?? "") of Fasty's is working in that app and is itself waiting for an app of this task, so neither can have the other's"
                if waitsOut(run, key) {
                    return await end(.refused("\(what), for the second time. This step is not done and will not be: leave it, finish what else you can, and say in `done` what is left"))
                }
                endedBusy(run, .app(pid), key)
                return await end(.busy("\(what). This step was not done. Go on with a row that does not need that app, and come back to this one after it"))
            case .wait(let other):
                // Its task is over or no longer working: the app is free.
                guard let its = runs[other], its.working else {
                    leases.releaseApp(pid, of: other)
                    leases.stopWaitingForApp(other)
                    continue
                }
                if Task.isCancelled || run.stopRequested || run.interrupt != nil { return await end(.stopped) }
                if run.corrected, !run.puttingBack { return await end(.corrected) }
                // Where each window stands for itself, this task gets one of its own and works
                // beside the other one (STAGE_PLAN 8.1). Anywhere else it waits.
                if !madeOwn {
                    madeOwn = true
                    if let r = await makeOwnWindow(run, in: pid) { return await end(r) }
                    continue
                }
                // Never with the hands: the task that has the app may need them to finish.
                giveBackHands(run)
                if shown == nil {
                    await trace("lease", ["resource": "app", "event": "wait", "owner": "task"])
                    name = await deps.scene.scene().windows(of: pid).first?.ownerName ?? "that app"
                    let why = Self.waitingApp(name, task: tasks[other]?.number)
                    shown = why
                    routableWaits[id] = RoutableWait(since: began, what: "app")
                    tasks.update(id) { $0.busyWith = why }
                    emitTasks()
                }
                let key = "app:\(pid)"
                if waitsOut(run, key) {
                    // The same app in the same task's use again: waited out, with no model call.
                    if !waitingOut {
                        waitingOut = true
                        routableWaits[id] = RoutableWait(since: .now, what: "app", out: true)
                        let why = Self.waitingApp(name, task: tasks[other]?.number) + Self.waitingItOut
                        shown = why
                        tasks.update(id) { $0.busyWith = why }
                        emitTasks()
                        let number = tasks[other]?.number.description ?? ""
                        await sayWaitsFor(run, "task \(number) to finish with \(name)", kind: "app", blocker: "\(name) in use by task \(number)")
                    }
                } else if busyUntold(run, key) || seconds(from: began, to: .now) >= config.routableWaitSeconds {
                    endedBusy(run, .app(pid), key)
                    return await end(.busy("\(name) has been in use by task \(tasks[other]?.number.description ?? "") of Fasty's for \(Int(config.routableWaitSeconds)) s, and two tasks never work in one app at once, so this step was not done yet. Nothing was refused: the goal stays. Go on with a row that does not need \(name) and come back to this one after it. When nothing else is left, write this step again: Fasty then waits for \(name) to be free, without asking you again"))
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    /// The window a step would act in when it is another working task's: an element's own app,
    /// or the window on top at a point. Nil: not another task's.
    func anotherTasksWindow(_ run: TaskRun, _ v: Verb, obs: Observation) async -> UUID? {
        guard workingRuns.count > 1 else { return nil }
        switch v.primaryTarget {
        case .element(let eid)?:
            var pid = obs.elements[eid]?.pid
            if pid == nil { pid = await deps.ax.resolve(eid)?.pid }
            return appOfAnotherTask(pid, than: run)
        case .point(let p, _)?:
            guard obs.space.containsModelPoint(p), let top = await deps.scene.topmostWindow(at: obs.space.toGlobal(p)),
                  let other = leases.task(in: top.pid, window: top.number), other != run.id, runs[other]?.working == true else { return nil }
            // Over this task's own window: its window comes forward for the step.
            return leases.place(of: run.id, in: top.pid) == nil ? other : nil
        case nil:
            return nil
        }
    }

    /// Stops the action being posted when it is `run`'s: the one action in progress belongs to
    /// the task that has the hands (a step through accessibility posts nothing to stop).
    func abortAction(of run: TaskRun) {
        if leases.handsTask == nil || leases.handsTask == run.id { deps.input?.abortCurrentAction() }
    }

    /// Lets go of the keys and buttons `run` may hold: never another task's, mid-chord.
    func releaseInput(of run: TaskRun) async {
        if leases.handsTask == nil || leases.handsTask == run.id { await deps.input?.releaseAll() }
    }

    /// The app is another working task's now, and this one has no window of its own there.
    func appOfAnotherTask(_ pid: pid_t?, than run: TaskRun) -> UUID? {
        guard let pid else { return nil }
        if pid == Scene.anotherTasksWindow {
            let mine = leases.apps(of: run.id)
            return workingRuns.first { $0.id != run.id && !leases.apps(of: $0.id).isDisjoint(with: mine) }?.id
        }
        guard leases.place(of: run.id, in: pid) == nil, let other = leases.appOwner(pid), runs[other]?.working == true else { return nil }
        return other
    }

    /// Your key, click, drag or scroll after `since`, still within the 2 s recency.
    func userActing(since: MonoInstant) -> Bool {
        guard let last = leases.lastUserInput else { return false }
        return last > since && leases.userActive()
    }

    /// Steps that post input (keys, typing, the pointer, a value set, a menu), as opposed to
    /// opening, reading, activating or quitting.
    static func postsInput(_ a: PlatformAction) -> Bool {
        switch a {
        case .click, .type, .key, .scroll, .scrollToVisible, .drag, .stroke, .clicks, .setValue, .menu, .arrange: true
        case .open, .openURL, .readValue, .activate, .raise, .newWindow: false
        }
    }

    func noteTaskApp(_ run: TaskRun, _ pid: pid_t?) async {
        guard let pid, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        // Another task works in it: it is not this task's (a step that needs it waits, `claimApp`).
        guard leases.claim(pid, for: run.id) == .yours else { return leases.stopWaitingForApp(run.id) }
        leases.worksIn(pid, run.id)
        if run.taskApps.last == pid { return }
        run.taskApps.removeAll { $0 == pid }
        run.taskApps.append(pid)
        let name = await deps.scene.scene().windows(of: pid).first?.ownerName
        await trace("task.app", .object(correlation(run.id).merging(["app": .string(name ?? "pid \(pid)")]) { a, _ in a }))
        if run.taskApps.count > WindowLayout.maxWindows { run.taskApps.removeFirst(run.taskApps.count - WindowLayout.maxWindows) }
        await run.builder.setTaskApps(run.taskApps)
    }

    /// Places the windows of the working tasks side by side (VISIBLE_MULTITASK_PLAN 9;
    /// SMART_DESIGN_PLAN 5.10), and only when two or more tasks work at once and each has a
    /// window (THIRD_RUN_PLAN E): halves for two windows, a grid for three or four. Each
    /// task's window shows beside the others', so a step through accessibility acts in its
    /// window where it is. A window stays on the display it is on (L9): only a display that
    /// holds windows of two tasks needs its windows side by side, within the part of it where
    /// windows may sit. One task alone moves nothing, however many apps it works in: the
    /// owner's window arrangement is theirs. Only the tasks' own windows move (the apps they
    /// opened or acted in), never the user's other windows, and none that is in full screen.
    /// Done again only when the set of windows changes, so a window the user moves stays where
    /// they put it. The frame a window had and the frame it really took are kept: the window
    /// goes back when its task stops working or fewer than two tasks are left
    /// (`restoreWindows`). Moving a window neither raises it nor takes focus, but a script that
    /// has the hands works by points of the screen: windows move only under the hands
    /// (`handsToMove`), and when another task has them, at a later look. Returns whether a window moved.
    @discardableResult
    func placeTaskWindows(_ run: TaskRun) async -> Bool {
        guard deps.input != nil, run.runningID != nil, !shuttingDown else { return false }
        let scene = await deps.scene.scene()
        noteWindows(scene)
        // The working tasks' windows, oldest task first: every task works out the same places
        // for the same windows. Whose each is, by its number.
        var windows: [WindowInfo] = []
        var owners: [Int: UUID] = [:]
        for r in workingRuns where r.runningID != nil {
            let its = seen(scene, by: r)
            for pid in r.taskApps {
                // What lies on the task's window (a dialog, a bubble) goes along with it.
                guard let w = its.windows(of: pid).max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }),
                      owners[w.number] == nil else { continue }
                windows.append(w)
                owners[w.number] = r.id
            }
        }
        let numbers = Set(windows.map(\.number))
        let beside = workingRuns.filter { owners.values.contains($0.id) }
        guard owners.values.contains(run.id), beside.count >= 2, numbers != run.placedWindows else { return false }
        guard let mine = handsToMove(for: run.id) else { return false }
        defer { handsMoved(for: run.id, mine) }
        for r in beside { r.placedWindows = numbers }
        func owner(_ w: WindowInfo) -> UUID? { owners[w.number] }
        var moved = false
        for display in scene.displays {
            var here: [WindowInfo] = []
            for w in windows where scene.display(showing: w.bounds)?.id == display.id {
                if await deps.scene.windowFlags(pid: w.pid, frame: w.bounds)?.fullScreen == true { continue }
                here.append(w)
            }
            here = Array(here.prefix(WindowLayout.maxWindows))
            guard Set(here.compactMap(owner)).count >= 2 else { continue }
            let frames = WindowLayout.frames(count: here.count, in: display.usable)
            for (w, f) in zip(here, frames) where !WindowLayout.sits(w.bounds, at: f) {
                guard !shuttingDown else { return moved }
                // The frame it had before Fasty first moved it is the one it goes back to,
                // unless the owner has moved it since.
                let before = placedWindows[w.number]
                let was = before.flatMap { WindowLayout.sits(w.bounds, at: $0.put) ? $0.was : nil } ?? w.bounds
                let took = await place(w.number, pid: w.pid, from: w.bounds, to: f)
                if let took {
                    moved = true
                    placedWindows[w.number] = PlacedWindow(pid: w.pid, task: owner(w) ?? run.id, was: was, put: took)
                }
                await trace("place", ["from": Self.box(w.bounds), "to": Self.box(f), "took": took.map(Self.box) ?? .null, "ok": .bool(took != nil),
                                      "display": .number(Double(display.id)), "windows": .number(Double(here.count))])
            }
        }
        return moved
    }

    /// The apps the task works in, for the lease registry: early opens and other tasks keep out
    /// of them, and your input in one of them takes this task over (in any other app it is your
    /// own). An app another task has is left to it.
    func noteScreenApps(_ run: TaskRun) async {
        guard run.working else { return }
        let target = await run.builder.targetPID
        for pid in Set(run.taskApps + [target].compactMap { $0 }) where leases.appOwner(pid) == nil {
            if leases.claim(pid, for: run.id, looking: !run.taskApps.contains(pid)) != .yours { leases.stopWaitingForApp(run.id) }
        }
        // Its look never takes another task's app for its own, nor its windows for a surprise.
        await run.builder.setOtherTaskApps(leases.claimedApps.subtracting(leases.apps(of: run.id)))
        _ = await screenView(run)
        await run.builder.setWindows(others: leases.othersWindows(than: run.id), mine: leases.ownWindows(of: run.id))
    }

    /// The app in front when it is the task's: one of its windows, or an app that came to the
    /// front since the script's look with no input from you since the task began (its own step
    /// brought it up). Nil for your app, or Fasty's.
    func taskFront(_ run: TaskRun, baseline: FreshnessFingerprint?) async -> pid_t? {
        guard let front = await screenView(run).frontmostPID, front != ProcessInfo.processInfo.processIdentifier else { return nil }
        let target = await run.builder.targetPID
        if run.taskApps.contains(front) || front == target { return front }
        // Another task's window in front is that task's, not something this one brought up.
        if appOfAnotherTask(front, than: run) != nil { return nil }
        if let was = baseline?.frontPID, was != front, !userActing(since: run.runStartedAt ?? .now) { return front }
        return nil
    }

    /// The task window a step acts in: an element's own; for a point, the task window there, else
    /// the task's app; keys, typing and menus go to the task's app (an `open` earlier in the
    /// script may have moved it). Nil for a window that isn't the task's (an alert of another
    /// app on top): the step acts there as it is.
    func windowOfStep(_ run: TaskRun, _ v: Verb, obs: Observation) async -> pid_t? {
        guard let target = await run.builder.targetPID ?? obs.targetPID else { return nil }
        let mine = Set(run.taskApps + [target])
        var pid = target
        switch v.primaryTarget {
        case .element(let eid)?:
            if let e = obs.elements[eid] { pid = e.pid } else if let live = await deps.ax.resolve(eid) { pid = live.pid }
        case .point(let p, _)?:
            if obs.space.containsModelPoint(p), let top = await topmost(run, at: obs.space.toGlobal(p)), mine.contains(top.pid) { pid = top.pid }
        case nil:
            break
        }
        return mine.contains(pid) && pid != ProcessInfo.processInfo.processIdentifier ? pid : nil
    }

    /// Whether a step acts in `pid`'s window where it is: it works through accessibility, and the
    /// element shows, no other window over its centre (a task window side by side shows).
    func showsInPlace(_ run: TaskRun, _ v: Verb, pid: pid_t) async -> Bool {
        guard Self.actsInPlace(v), case .element(let eid)? = v.primaryTarget, let live = await deps.ax.resolve(eid), live.pid == pid else { return false }
        // A list opens over its window and a date box takes keys: both need theirs in front.
        if case .set = v, live.isList || live.isDateBox { return false }
        return await topmost(run, at: live.frame.center)?.pid == pid
    }

    /// Steps that act through accessibility alone, so they can act in a task window that shows on
    /// screen where it is, without bringing it forward.
    static func actsInPlace(_ v: Verb) -> Bool {
        switch v {
        case .click(.element), .set: true
        default: false
        }
    }

    /// An observation of the task's app, its windows placed side by side first
    /// (VISIBLE_MULTITASK_PLAN 9), so the look shows them where steps will find them. An app seen
    /// through screenshots whose window another covers comes forward first: a screenshot of a
    /// covered window shows the window over it (21 Dec bench: a canvas behind the terminal).
    func observe(_ run: TaskRun, scope: LookScope, preferDiff: Bool) async -> Observation {
        let began = MonoInstant.now
        await placeTaskWindows(run)
        await noteScreenApps(run)
        await noteFront()
        let placed = MonoInstant.now
        // A page that is still arriving is waited for, so the look is of the loaded page
        // (SECOND_RUN_PLAN A2).
        await settlePage(run, what: "look")
        await recordSignalFaults()
        await recordUnendedWaits()
        let arrived = MonoInstant.now
        let built = await run.builder.build(scope: scope, preferDiff: preferDiff)
        var obs = await foregroundIfSeenByPixels(run, built, scope: scope)
        await noteLook(run, obs)
        obs.partsMs["place"] = seconds(from: began, to: placed) * 1000
        obs.partsMs["page"] = seconds(from: placed, to: arrived) * 1000
        obs.partsMs["whole"] = seconds(from: began, to: .now) * 1000
        return obs
    }

    func foregroundIfSeenByPixels(_ run: TaskRun, _ obs: Observation, scope: LookScope) async -> Observation {
        guard obs.mode == .pixels || scope == .pixels || obs.image != nil, let pid = obs.targetPID,
              appOfAnotherTask(pid, than: run) == nil else { return obs }
        let scene = await screenView(run)
        guard scene.frontmostPID != pid, let w = scene.windows(of: pid).first,
              await topmost(run, at: w.bounds.center)?.pid != pid else { return obs }
        switch await bringForward(run, pid, why: "the app is seen through screenshots and another window covers it") {
        case .go: return await run.builder.build(scope: scope, preferDiff: false)
        // The loop sees the stop, or the words, before it acts on this.
        case .stopped, .corrected: return obs
        // What stood in the way reaches the model with the look it spoiled, as a step's result
        // does (THIRD_RUN_PLAN L8): the picture may show the window that covers this one.
        case .busy(let why): return obs.adding("harness: busy: this look could not bring \(obs.targetApp) in front, so its picture may show another window over it. \(why)")
        case .refused(let why): return obs.adding("harness: blocked: this look could not bring \(obs.targetApp) in front, so its picture may show another window over it. \(why)")
        }
    }

    /// Where a wait starts counting changes: the previous step of this task, when there was one,
    /// so a change that step already caused counts; else a moment before the wait, so a window
    /// that is still when the wait arrives ends it at once.
    func waitCountsFrom(_ run: TaskRun, _ cmd: Command) -> MonoInstant {
        guard waitFollowsOwnStep(run), let acted = run.lastActionAt else { return cmd.receivedAt.advanced(by: .milliseconds(-Int(SettleDetector.waitStillMs))) }
        return min(acted, cmd.receivedAt)
    }

    /// Where a `wait change` starts counting: the look the hands planned from, or their own last
    /// step after it. What came up while they were writing the script counts, so it is not
    /// waited past.
    func changeCountsFrom(_ run: TaskRun, _ obs: Observation) -> MonoInstant {
        guard let acted = run.lastActionAt, acted > obs.capturedAt else { return obs.capturedAt }
        return acted
    }

    func waitFollowsOwnStep(_ run: TaskRun) -> Bool {
        guard let acted = run.lastActionAt, let started = run.runStartedAt, acted >= started else { return false }
        return seconds(from: acted, to: .now) < 10
    }

    /// The step again once its window came forward: before, another window covered the element,
    /// so it had no clickable point (21 Dec bench: "another window covers the element" right
    /// after the app came to the front).
    func actionInFront(_ run: TaskRun, _ cmd: Command, obs: Observation, element: ElementSummary?, global: CGPoint?,
                               sensitive: Bool) async -> PlatformAction? {
        var center: CGPoint?
        if let e = element {
            let c = e.frame.center
            if let top = await topmost(run, at: c), top.pid == e.pid || obs.visiblePIDs.contains(top.pid) { center = c }
        }
        return platformAction(cmd.verb, obs: obs, element: element, center: center, global: global, sensitive: sensitive)
    }

    func preparedOrNewObservation(_ run: TaskRun, preferDiff: Bool) async -> Observation {
        // A window placed just now moved what an earlier look saw.
        let moved = await placeTaskWindows(run)
        if moved { prepared = nil }
        if let p = prepared, seconds(from: p.at, to: .now) < 2, await deps.user.physicalInputCount() == p.inputCount,
           let last = await run.builder.last, last.id == p.obs.id {
            prepared = nil
            return await foregroundIfSeenByPixels(run, p.obs, scope: .normal)
        }
        prepared = nil
        if !preferDiff, !moved, let reused = await run.builder.reusableLast() {
            await trace("observation.reused", ["id": .string(reused.id.description)])
            return await foregroundIfSeenByPixels(run, reused, scope: .normal)
        }
        let obs = await run.builder.build(scope: .normal, preferDiff: preferDiff)
        return await foregroundIfSeenByPixels(run, obs, scope: .normal)
    }
}
