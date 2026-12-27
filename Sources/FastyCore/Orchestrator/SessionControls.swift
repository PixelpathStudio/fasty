import CoreGraphics
import FastyPlatform
import Foundation

/// Controls and events from outside: answers, continue, cancel, stop, requests for later, warm-up, the lock screen, the user's input, the scene, health.
extension Session {
    /// What to do with the one the user picks.
    enum WhichAction {
        case cancel
        case amend(text: String, authority: Authority, source: InstructionSource, heardMismatch: Bool)
    }

    /// Two fit, or the one named is finished: asked once (final plan 5.2).
    func askWhich(_ found: [TaskItem], _ action: WhichAction, _ text: String) {
        pendingWhich = action
        let q = OpenQuestion(text: text, options: found.map(\.text), kind: .which)
        if let anchor = found.first(where: { $0.status == .queued }) {
            setStatus(anchor.id, .waiting)
            tasks.update(anchor.id) { $0.question = q }
        }
        emit(.question(q.text, options: q.options))
        emitTasks()
    }

    /// The answer to "which one?": the action waits for no second answer.
    func picked(_ text: String) async {
        let action = pendingWhich ?? .cancel
        pendingWhich = nil
        let n = Words.normalized(text)
        guard let target = tasks.unfinished.first(where: { Words.normalized($0.text) == n }) ?? tasks.matching(text).first else {
            return emit(.brief("I couldn't tell which one."))
        }
        switch action {
        case .cancel: await cancel(target.id, reason: "cancelled by the user")
        case .amend(let words, let authority, let source, let mismatch):
            await amend(words, authority: authority, source: source, target: target.id, heardMismatch: mismatch)
        }
    }

    /// `id`: the task whose question it answers, when that is known; else whatever Fasty asks now.
    /// Returns where words that answered no question went.
    @discardableResult
    func answer(_ text: String, authority: Authority, source: InstructionSource, to id: UUID? = nil,
                piece: UtteranceID? = nil, turn: TurnID? = nil) async -> Routing? {
        if pendingWhich != nil, tasks.openQuestion?.question?.kind != .which {
            await picked(text)
            return nil
        }
        guard let t = id.flatMap({ tasks[$0] }) ?? answerTarget, let q = t.question else {
            if let p = tasks.paused, p.pause == .halted {
                return await amend(text, authority: authority, source: source, target: p.id, piece: piece, turn: turn)
            }
            return await addTask(TaskRequest(text: text, authority: authority, source: source, turn: turn, piece: piece))
        }
        let n = Words.normalized(text)
        switch q.kind {
        case .held:
            // Only the question's own two options, or a plain yes or no, answer it; anything
            // else asks again (review P0.8): a reply to someone else never restarts held work.
            let chosen = Words.normalized(q.options.first { Words.normalized($0) == n } ?? "")
            let clears = chosen == "clear" || Words.noWords.contains(n)
            let continues = chosen == "continue" || Words.yesWords.contains(n) || source == .typed && !clears
            if !clears, !continues {
                emit(.brief("Say continue or clear for the waiting tasks."))
                return nil
            }
            if clears {
                setStatus(t.id, .cancelled, reason: "cleared")
                let count = tasks.clearQueued()
                for p in tasks.items where p.status == .paused || p.status == .waiting && p.question?.kind == .held {
                    setStatus(p.id, .cancelled, reason: "cleared")
                }
                emit(.brief(count + 1 == 1 ? "Cleared." : "Cleared \(count + 1) tasks."))
                emitTasks()
                persist()
                // Every end or removal runs the scheduler again (final plan 5.5).
                await startNext()
                return nil
            }
            // The question counted every task that waits, stopped ones too ("3 tasks are still
            // waiting. Continue them?"): all of them go on, not only the one the question sat on.
            let stopped = tasks.items.filter { $0.id != t.id && $0.status == .paused && $0.pause != .halted }.map(\.id)
            setStatus(t.id, t.executedSteps.isEmpty && t.startedAt == nil ? .queued : .paused)
            tasks.update(t.id) { $0.question = nil }
            tasks.releaseHeld()
            if let p = tasks[t.id], p.status == .paused {
                emit(.brief("Continuing: \(ObservationRenderer.truncate(p.text, 60))"))
                await resumeTask(p.id, note: Self.continueNote)
            }
            // The other stopped ones go on beside it (one that finds no place free goes on when
            // a working task ends), and what was queued starts while a place is free.
            for id in stopped where tasks[id]?.status == .paused { await resumeTask(id, note: Self.continueNote) }
            await startNext()
            return nil
        case .which:
            setStatus(t.id, .queued)
            tasks.update(t.id) { $0.question = nil }
            await picked(text)
            await startNext()
            return nil
        case .needsOK, .stuck:
            // The connection is back: the list held for it may move again (review P1.8). Tasks
            // held by your own Stop stay held.
            if q.kind == .stuck { tasks.held = false }
            await resumeTask(t.id, note: "harness: the user is back and said: \(text)", userText: text)
            await startNext()
        case .model:
            // Picking one of the offered answers, or saying yes, keeps the task's authority (19 Dec:
            // "Which Martha?" → the answer demoted the send). Free text lowers it only when it asks
            // for more than the task did.
            let limits = authority == .weak && Self.answerLowersAuthority(n, options: q.options, original: t.text)
            tasks.update(t.id) { $0.answers.append(Answer(words: text, piece: piece, limits: limits)) }
            await trace("answer", ["task": .string(t.label), "authority": .string(authority.rawValue)])
            let note = runs[t.id]?.live == true ? nil : "harness: you asked the user: \(q.text) They answered: \(text)"
            await resumeTask(t.id, note: note, userText: text, piece: piece)
            // The question no longer holds the list: what waited behind it starts beside the
            // task that asked, while a place is free.
            await startNext()
        }
        return nil
    }

    /// A task that goes on when a place is free (`resumesDue`): what it is told then, each with
    /// the owner's words it came with, and what it was before, for when those words leave.
    struct DueResume {
        struct Told {
            var note: String?
            var userText: String?
            var piece: UtteranceID?
        }
        var id: UUID
        var told: [Told] = []
        var status: TaskStatus
        var reason: String?
        var question: OpenQuestion?
        var pause: PauseKind?

        var note: String? { Self.joined(told.map(\.note)) }
        var userText: String? { Self.joined(told.map(\.userText)) }
        private static func joined(_ parts: [String?]) -> String? {
            let p = parts.compactMap { $0 }
            return p.isEmpty ? nil : p.joined(separator: "\n")
        }
    }

    /// Continues a paused or waiting task: in its own conversation if that is still live, otherwise
    /// in a fresh one with the steps it already ran.
    func resumeTask(_ id: UUID, note: String?, userText: String? = nil, piece: UtteranceID? = nil) async {
        guard let t = tasks[id] else { return }
        address(id)
        // Its own loop runs already.
        if runs[id]?.working == true { return }
        // No place is free: it goes on when a working task ends (`startNext`).
        guard slotFree else { return resumeWhenFree(id, .init(note: note, userText: userText, piece: piece)) }
        resumesDue.removeAll { $0.id == id }
        if runs[id]?.live == true {
            var resumed = t
            resumed.question = nil
            await begin(resumed, note: note, userText: userText)
        } else {
            await begin(t, note: [note, userText.map { "The user said: \($0)" }].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    /// What a paused row says while it waits for a place among the working tasks.
    public static let waitingForPlace = "Continues when a working task ends"

    /// A task the user continued while `maxTasksAtOnce` others work: it is kept, with what it
    /// was to be told, and goes on as soon as one of them ends. Its row says so. Words that come
    /// for it meanwhile are told with those before them.
    func resumeWhenFree(_ id: UUID, _ told: DueResume.Told) {
        guard let t = tasks[id] else { return }
        if let i = resumesDue.firstIndex(where: { $0.id == id }) {
            resumesDue[i].told.append(told)
        } else {
            resumesDue.append(DueResume(id: id, told: [told], status: t.status, reason: t.reason, question: t.question, pause: t.pause))
        }
        if tasks[id]?.status == .waiting {
            setStatus(id, .paused, reason: Self.waitingForPlace)
            tasks.update(id) {
                $0.question = nil
                $0.pause = nil
            }
        } else {
            tasks.update(id) { $0.reason = Self.waitingForPlace }
        }
        emitTasks()
        persist()
    }

    /// Words a task waits to go on with are no part of it after all (`judged`): it is not told
    /// them. When they were all it was to go on for, it is what it was before them again, its
    /// question open. False: it does not wait with these words.
    func takeFromResume(_ id: UUID, piece: UtteranceID) -> Bool {
        guard let i = resumesDue.firstIndex(where: { $0.id == id }), resumesDue[i].told.contains(where: { $0.piece == piece }) else { return false }
        resumesDue[i].told.removeAll { $0.piece == piece }
        if resumesDue[i].told.isEmpty {
            let was = resumesDue.remove(at: i)
            setStatus(id, was.status, reason: was.reason)
            tasks.update(id) {
                $0.question = was.question
                $0.pause = was.pause
                // Other work has every place: it is asked again when that ends (`askAgain`).
                if was.question != nil {
                    $0.question?.parked = true
                    $0.question?.parkedAt = Date()
                }
            }
        }
        emitTasks()
        persist()
        return true
    }

    func control(_ c: Control, source: InstructionSource) async {
        await trace("control", ["kind": .string("\(c)"), "source": .string(source.rawValue)])
        // What is being explained is what these words are about.
        if await stageControl(c) { return }
        switch c {
        case .stop:
            // Said aloud while several tasks work, with no task named: the one the user spoke to
            // last stops and the others go on (SMART_DESIGN_PLAN 5.10); words that stop a named
            // task, or everything, come through the placing call. Escape, the Stop key, a typed
            // stop and a click on Fasty stop everything.
            if source == .voice, workingRuns.count > 1, let run = stage.shown.flatMap({ runs[$0.task] }).flatMap({ $0.working ? $0 : nil }) ?? addressedRun {
                return await stopTask(run.id)
            }
            // Spoken: traced by the pipeline. Typed or clicked in Fasty's window: traced here.
            await stop(from: source == .voice ? nil : source == .typed ? .typed : .click)
        case .halt:
            // "No, wait" is about the task the user spoke to last.
            guard let run = addressedRun else { return }
            run.interrupt = .halt
            run.permit.revoke()
            if run.loop == nil { return }
            run.currentTurn?.cancel()
            abortAction(of: run)
            await releaseInput(of: run)
            if run.phase == .confirming { await deps.approvals.dismissAll() }
        case .declineCard:
            if confirming { await deps.approvals.dismissAll() }
        case .resume:
            await resume(source: source)
        case .next, .back, .again:
            break
        case .cancelLast:
            // "Cancel that" right after a request for later: that request.
            if let l = lastLater, seconds(from: l.at, to: .now) < 60, tasks.unfinished.last.map({ $0.createdAt < l.added }) ?? true {
                lastLater = nil
                if let r = tasks.removeLater(l.id) {
                    persist()
                    await trace("later.cancelled", ["text": .string(config.speechInTraces ? r.text : "(left out)")])
                    return emit(.brief("Cancelled: \(ObservationRenderer.truncate(r.text, 60))"))
                }
            }
            // "That" is what was said last: the newest words added to the running task, else
            // the task being worked on or the newest one. Two that fit: ask once.
            if let r = addressedTask, r.status == .running, let i = r.amendments.lastIndex(where: { $0.movedOut != true }) {
                return await takeBack(addition: i, of: r.id)
            }
            let fits = tasks.fitting(current: addressedRun?.id)
            guard let t = fits.first else { return emit(.brief("Nothing to cancel.")) }
            if fits.count > 1 { return askWhich(fits, .cancel, "Which one should I cancel?") }
            await cancel(t.id, reason: "cancelled by the user")
        case .skip:
            if let r = addressedTask, r.status == .running { await cancel(r.id, reason: "skipped") }
        case .cancelTask(let id):
            if let t = tasks[id], !t.status.isFinal { await cancel(id, reason: "stopped by the user") }
        case .undo:
            guard let last = tasks.lastFinished else { return emit(.brief("Nothing to undo.")) }
            let steps = last.executedSteps.suffix(10).joined(separator: "; ")
            let text = "Undo the last task (\(last.label): \(last.text)). What it did (data): \(steps). \(last.result?.summary ?? "") Reverse it if you can; if a step cannot be undone (sent, deleted, paid), say so with done."
            await addTask(TaskRequest(text: text, authority: source == .voice ? .weak : .strong, source: source), own: true)
        case .cancelRow(let id, let n):
            guard let t = tasks[id], !t.status.isFinal else { return }
            // The task's only row is the task.
            guard let row = t.liveRows.first(where: { $0.number == n }), t.liveRows.count > 1 else {
                return await cancel(id, reason: "cancelled by the user")
            }
            tasks.update(id) { _ = $0.dropItem(n, reason: "cancelled by the user") }
            rowChanged[id] = ("rowUpdated", .now, nil)
            if let run = runs[id], run.running {
                run.pendingAmendments.append(Amendment(text: "harness: the user cancelled row \(n) (\(row.text)): do not do it.", authority: .strong, kind: .corrects))
                run.permit.revoke()
            }
            persist()
            emitTasks()
        case .retry(let id):
            guard let t = tasks[id], t.status == .failed || t.status == .incomplete else { return }
            // It resumes at the rows that are not done; what already went out is never repeated.
            tasks.update(id) { t in
                t.checklist = t.checklist?.map { r in
                    var r = r
                    if !r.withdrawn, r.status == .skipped || r.status == .failed {
                        r.status = .open
                        r.reason = nil
                    }
                    return r
                }
                t.reason = nil
                t.endedAt = nil
                t.attempts = t.attempt + 1
            }
            setStatus(id, .queued)
            runs[id]?.live = false
            await traceTask(id, "retry")
            rowChanged[id] = ("rowUpdated", .now, nil)
            persist()
            emitTasks()
            await startNext()
        case .clearFinished:
            tasks.clearFinished()
            emitTasks()
            persist()
            // Every end or removal runs the scheduler again (final plan 5.5).
            await startNext()
        case .clear:
            let n = tasks.clearQueued()
            emit(.brief(n == 0 ? "The list is empty." : "Cleared \(n) task\(n == 1 ? "" : "s")."))
            emitTasks()
            persist()
            await startNext()
        }
    }

    /// "Continue" resolves the single blocker shown to the user (plan 4.5).
    func resume(source: InstructionSource) async {
        // A takeover pause in the running loop: resume now instead of waiting for idle.
        let tookOver = runs.values.filter { $0.loop != nil && $0.phase == .paused }
        if !tookOver.isEmpty {
            for run in tookOver { run.resumeRequested = true }
            return
        }
        if let t = tasks.openQuestion, let q = t.question {
            if q.kind == .model { return emit(.brief("Fasty asked: \(q.text)")) }
            await answer("Continue", authority: .strong, source: source)
            return
        }
        if let p = tasks.paused {
            // A stopped task waits for Continue however long it takes: nothing runs out.
            tasks.releaseHeld()
            if p.pause == .halted { await trace("halt.resumed", ["changed": .bool(!(tasks[p.id]?.amendments.isEmpty ?? true))]) }
            emit(.brief("Continuing: \(ObservationRenderer.truncate(p.text, 60))"))
            await resumeTask(p.id, note: Self.continueNote)
            await startNext()
            return
        }
        if tasks.held || !tasks.queued.isEmpty {
            tasks.releaseHeld()
            if let n = tasks.next() { emit(.brief("Continuing: \(ObservationRenderer.truncate(n.text, 60))")) }
            await startNext()
            return
        }
        emit(.brief("Nothing to continue."))
    }

    /// "Continue" looks at the screen and at steps that may still be taking effect before it
    /// does anything (final plan 5.5).
    static let continueNote = "harness: the user said continue. Look at the screen first: your last step may or may not have taken effect, and the screen may have changed. Go on from your to-do list; do not repeat a step that already ran."

    /// The user stopped or cancelled this task: a judge's reading of words it was given, still
    /// on its way, sets nothing going (`judged`).
    func wordsStopped(of id: UUID) {
        for i in routedWords.indices where routedWords[i].routing?.task == id { routedWords[i].stopped = true }
    }

    func cancel(_ id: UUID, reason: String) async {
        wordsStopped(of: id)
        guard let t = tasks[id] else { return }
        if t.status == .running, let run = runs[id], run.loop != nil {
            run.interrupt = .cancelTask(reason)
            run.permit.revoke()
            run.currentTurn?.cancel()
            abortAction(of: run)
            await releaseInput(of: run)
            if run.phase == .confirming { await deps.approvals.dismissAll() }
            return
        }
        setStatus(id, .cancelled, reason: reason)
        await traceTask(id, "cancelled")
        runs[id]?.live = false
        resumesDue.removeAll { $0.id == id }
        emit(.brief("Cancelled: \(ObservationRenderer.truncate(t.text, 60))"))
        emitTasks()
        persist()
        if state == .paused, !looping { setState(.idle, nil) }
        await startNext()
    }

    /// The user took back words they added to a working task. The words leave the task's
    /// request, the hands are told at their next command, and the planner, which reads the
    /// request as it now stands, takes back the rows that were only for them.
    func takeBack(addition i: Int, of id: UUID) async {
        guard let t = tasks[id], t.amendments.indices.contains(i) else { return }
        let words = t.amendments[i].text
        tasks.update(id) { $0.moveOut(amendment: i) }
        if let run = runs[id] {
            run.logHeader = "USER: " + (tasks[id]?.fullText ?? t.fullText)
            run.pendingAmendments.append(Amendment(text: "harness: the user took back addition \(i + 1) to this task (\"\(ObservationRenderer.truncate(words, 200))\"): it is no longer asked for. Do nothing more for it, and go on with the rest of the task.",
                                                   authority: .strong, kind: .corrects))
            run.permit.revoke()
            if run.phase == .confirming { await deps.approvals.dismissAll() }
        }
        await trace("addition.takenBack", ["task": .string(t.label), "addition": .number(Double(i + 1))])
        rowChanged[id] = ("rowUpdated", .now, nil)
        persist()
        emitTasks()
        emit(.brief("Cancelled: \(ObservationRenderer.truncate(words, 60))"))
    }

    // MARK: Requests for later

    /// `later` and `remind`, written by a task: kept with the rights of the task that wrote it.
    func laterCommand(_ verb: Verb, task id: UUID, now: Date = Date()) -> Outcome {
        guard case .later(let at, let text, let remind) = verb, let t = tasks[id] else { return .failed("not a request for later") }
        guard let due = Later.date(at) else { return .failed("the time is written \"YYYY-MM-DD HH:MM\", local and 24-hour") }
        guard due > now else { return .failed("that time has passed; it is now \(Later.written(now))") }
        guard due.timeIntervalSince(now) <= Later.longest else { return .failed("Fasty keeps a request for at most 7 days; tell the user") }
        addLater(LaterRequest(text: text, said: t.text, due: due, authority: t.rights, reminder: remind))
        return .ok
    }

    func addLater(_ r: LaterRequest) {
        tasks.addLater(r)
        lastLater = (r.id, .now, Date())
        persist()
        Task { await self.trace("later.added", ["due": .string(ISO8601DateFormatter().string(from: r.due)), "reminder": .bool(r.reminder)]) }
        let what = r.reminder ? "I'll remind you" : "I'll do that"
        emit(.brief("\(what) \(Later.describe(r.due)): \(ObservationRenderer.truncate(r.text, 60))"))
        scheduleLater()
    }

    /// Sleeps until the next request is due (at most a minute at a time, so a Mac that slept or
    /// a changed clock is caught up), then runs what is due.
    func scheduleLater() {
        laterTimer?.cancel()
        guard let next = tasks.later.first else { laterTimer = nil; return }
        laterTimer = Task { [weak self] in
            let wait = min(60, max(0, next.due.timeIntervalSinceNow))
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            guard !Task.isCancelled else { return }
            await self?.runDueLater()
        }
    }

    /// A request more than this late (the Mac was off or asleep) is not done unasked.
    static let laterGrace: TimeInterval = 30 * 60

    func runDueLater(now: Date = Date()) async {
        for r in tasks.later where r.due <= now {
            tasks.removeLater(r.id)
            let late = now.timeIntervalSince(r.due)
            await trace("later.due", ["lateSeconds": .number(late.rounded()), "reminder": .bool(r.reminder)])
            if r.reminder {
                let what = r.text
                emit(.say(late > Self.laterGrace ? "Missed reminder from \(Later.describe(r.due, now: r.due)): \(what)" : "Reminder: \(what)"))
            } else if late > Self.laterGrace {
                emit(.brief("Not done, the Mac was off or asleep when it was due: \(ObservationRenderer.truncate(r.text, 60))"))
            } else {
                // Asked by the user earlier, with the same rights as then. No snapshot: the screen
                // then says nothing about what is in front now.
                // It is no word about what runs now: a task of its own.
                await addTask(TaskRequest(text: r.text, authority: r.authority, source: .voice, snapshot: nil), own: true)
            }
        }
        persist()
        scheduleLater()
    }

    /// Warm the connection and the prompt cache when the user starts speaking or opens the field
    /// (S8). With `prepare`, also build the observation now so the task starts from it.
    /// Any speech start in hands-free: open the connection only. A full warm-up costs tokens, so
    /// it waits for the name or the talk key (S8).
    public func connectEarly() async {
        await lanesSettled()
        await deps.model.connect(lane: .act)
    }

    /// How the hands are called, and how their conversation is prepared: one place, since the
    /// prompt cache finds a prefix only under the settings it was written with (L17).
    func handsOptions(task: UUID?) -> TurnOptions {
        // Every step asks for priority processing (speed review).
        TurnOptions(reasoningEffort: config.actReasoningEffort, priority: config.priorityEveryStep, task: task)
    }

    /// The spare conversation (`Lane.act`) is no task's: preparing it touches no task that is
    /// starting or running, so it is prepared while others work too, and the next task to
    /// start takes it as its own, warm (`admit`).
    public func prewarm(prepare: Bool = false) async {
        await lanesSettled()
        // A prefix prepared a while ago and never used is prepared again: its facts have aged.
        if spare.bareSince != nil, !spare.bare { spare.prefixReady = false }
        if !spare.prefixReady {
            let facts = await deps.facts()
            // A task that took the spare meanwhile has it on its own lane before this one is made.
            await lanesSettled()
            await deps.model.reset(lane: .act, prefix: PrefixBuilder.prefix(facts: facts))
            spare = Chain()
            spare.prefixReady = true
            spare.bareSince = .now
        }
        let warmed = await deps.model.warmUp(lane: .act, options: handsOptions(task: nil))
        // The prefix was written to the prompt cache (or could not be): its cost is counted
        // like any call, and the trace says which, so a cold first call can be explained.
        if let u = warmed.cacheWritten {
            cost.add(u, tier: warmed.serviceTier)
            deps.spend.add(.hands, usage: u, tier: warmed.serviceTier)
            await trace("warm.cache", ["input": .number(Double(u.inputTokens)), "cached": .number(Double(u.cachedInputTokens)),
                                       "tier": warmed.serviceTier.map(JSONValue.string) ?? .null])
        } else if let why = warmed.cacheFailure {
            await trace("warm.cache", ["failed": .string(why)])
        }
        // The look is taken through the builder the next task takes, when no run that can
        // still go on has it; beside working tasks the new task takes its own first look.
        let first = deps.builder
        let taken = runs.values.contains { r in r.builder === first && (r.working || (r.live && tasks[r.id].map { !$0.status.isFinal } == true)) }
        if prepare, !working, !taken {
            let count = await deps.user.physicalInputCount()
            await first.setOtherTaskApps(leases.claimedApps)
            if let pid = await first.chooseTarget() { await first.setTarget(pid: pid) }
            await noteFront()
            let obs = await first.build(scope: .normal, preferDiff: false)
            prepared = (obs, .now, count)
        }
    }

    /// The screen locked, the user switched accounts or the Mac is going to sleep (plan 10.4).
    /// A running task pauses; it resumes from a fresh observation on `systemResume`.
    public func systemPause(_ reason: String) async {
        systemPaused = reason
        if systemPausedAt == nil { systemPausedAt = .now }
        let busy = runs.values.filter { $0.working && $0.interrupt == nil }
        guard state.isBusy, !busy.isEmpty else { return }
        for run in busy {
            run.interrupt = .userInput
            run.permit.revoke()
            run.currentTurn?.cancel()
        }
        deps.input?.abortCurrentAction()
        await deps.input?.releaseAll()
        await deps.approvals.dismissAll()
    }

    /// Back from the lock screen or another user: a task that was paused continues after you are
    /// idle (handleInterrupt); queued tasks that waited start now.
    public func systemResume() async {
        systemPaused = nil
        // Only a lock a task waited through counts; one with nothing running is forgotten, so a
        // later takeover hours on is not taken for "back from a long lock".
        lastLock = (working || tasks.paused != nil) ? systemPausedAt.map { seconds(from: $0, to: .now) } : nil
        systemPausedAt = nil
        // Unlocking is input: the paused task waits for you to be idle from now. Without this a
        // lock with no input before it left the task waiting for ever.
        lastPhysicalInput = .now
        await startNext()
    }

    public func listeningCancelled() {
        if state == .listening { setState(.idle, nil) }
    }

    // MARK: Soft stop (realtime plan X2)

    public static let softStopLimit: Duration = .seconds(4)

    public func softFreeze() {
        guard softStop == nil else { return }
        softStopGeneration += 1
        let generation = softStopGeneration
        softStop = (generation, .now, [])
        emit(.softStop(true))
        // What is explained leaves the screen while the words are not known.
        if stage.shown != nil { stageFadedAt = .now }
        Task { [weak self] in
            try? await Task.sleep(for: Self.softStopLimit)
            await self?.softStopExpired(generation)
        }
    }

    /// The words went on ("stop the music"): held commands run.
    public func resumeAfterSoftStop() {
        endSoftStop(go: true)
    }

    /// Whether a soft stop holds commands now (tests).
    public var softStopped: Bool { softStop != nil }

    func softStopExpired(_ generation: Int) async {
        guard let s = softStop, s.generation == generation else { return }
        await trace("stop.soft", ["event": "expired", "heldCommands": .number(Double(s.waiters.count))])
        endSoftStop(go: true)
    }

    func endSoftStop(go: Bool) {
        guard let s = softStop else { return }
        softStop = nil
        emit(.softStop(false))
        for w in s.waiters { w.resume(returning: go) }
    }

    /// Waits while a soft stop holds commands: true to go on, false when the stop was committed.
    func waitWhileSoftStopped() async -> Bool {
        guard softStop != nil else { return true }
        return await withCheckedContinuation { c in
            if softStop == nil { c.resume(returning: true) } else { softStop?.waiters.append(c) }
        }
    }

    /// Stop: Escape twice, the Stop key, clicking Fasty, or "stop" (plan 4.5). Every working task
    /// pauses (resumable with "continue") and the list holds. One task of several is stopped
    /// with `stopTask`. `from`: where the user's
    /// stop came from, for the `stop` trace (realtime plan 4.4); a spoken stop is traced by the
    /// listening pipeline, which knows when the word ended, and internal stops are not traced.
    public func stop(reason: String = "stopped by the user", from: StopSource? = nil) async {
        // Commands held by a soft stop never run: they wake to the stop below.
        endSoftStop(go: false)
        // Nor is a tab closed after it.
        tidying?.cancel()
        if let from {
            await deps.trace?.write("stop", .object(["from": .string(from.rawValue), "softMs": .null, "commitMs": .null,
                                                     "resumed": .bool(false)]))
        }
        // Nothing already on its way is posted after this (final plan 5.4).
        for run in runs.values { run.permit.revoke() }
        // A judge's reading of words said before it, still on its way, sets nothing going.
        for i in routedWords.indices { routedWords[i].stopped = true }
        // A task started on a sentence still being said goes with it.
        if let s = sentence, !s.decided {
            await withdrawSentence()
            return
        }
        // A stop ends the turn it was said in: nothing waits for more of it.
        sentence = nil
        // Still starting: the start sees this at its next step and posts nothing (review P0.5).
        let starting = runs.values.filter(\.starting)
        if !looping, !starting.isEmpty {
            for run in starting { run.interrupt = .stop(reason) }
            deps.input?.abortCurrentAction()
            return
        }
        if !looping {
            if let p = tasks.paused, p.pause == .halted {
                setStatus(p.id, .cancelled, reason: reason)
                await traceTask(p.id, "cancelled")
                emitTasks()
                persist()
            } else if let w = tasks.openQuestion, w.question?.kind == .model {
                setStatus(w.id, .cancelled, reason: reason)
                await traceTask(w.id, "cancelled")
                emitTasks()
                persist()
            }
            if state != .idle && state != .degraded { setState(.idle, reason) }
            return
        }
        // Nothing queued starts in the place the first stopped task leaves.
        if !tasks.queued.isEmpty || !resumesDue.isEmpty { tasks.held = true }
        for run in runs.values where run.working {
            run.interrupt = .stop(reason)
            run.currentTurn?.cancel()
        }
        deps.input?.abortCurrentAction()
        await deps.input?.releaseAll()
        await deps.approvals.dismissAll()
    }

    func onPhysicalInput(_ e: PhysicalInputEvent) {
        lastPhysicalInput = e.at
        guard e.at != stageEscape else { return }
        // The lease hears every input; it says whether this one takes the hands from the task.
        // A pointer move Fasty itself caused is not you.
        let grace = e.kind == .mouseMove && (mouseGraceUntil.map { MonoInstant.now < $0 } ?? false)
        // The task whose window the pointer is in; a key goes to the app in front.
        var pointerTask: UUID?
        if e.kind != .keyDown, let at = e.location {
            pointerTask = workingRuns.first { $0.workArea?.insetBy(dx: -8, dy: -8).contains(at) == true }?.id
        }
        var preempted = leases.userInput(e.kind, at: e.at, frontPID: frontPID, frontWindow: frontWindow, pointerTask: pointerTask, mouseGrace: grace)
        // Where the input went is not known (no app in front is known, no task has a window
        // yet): it takes over the task the user spoke to last, as it did with one task.
        if preempted == nil, !grace {
            var unknown = !workingRuns.contains { $0.workArea != nil } || e.location == nil
            if e.kind == .keyDown { unknown = frontPID == nil || leases.claimedApps.isEmpty }
            if unknown, let r = addressedRun { preempted = .task(r.id) }
        }
        // Your click may have put another window of the same app in front, which no event tells.
        if e.kind == .mouseDown {
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                await self.noteFront()
            }
        }
        // A move of the pointer alone takes over only from a step that uses the pointer itself
        // (SPEED_PLAN 3.7). At any other time Fasty thinks, reads or waits on: its next step that
        // needs the pointer waits until yours is still.
        if e.kind == .mouseMove {
            if !grace { lastPointerMove = e.at }
            guard case .task(let id)? = preempted, runs[id]?.usesPointer == true else { return }
        }
        // Only the task whose window you are in pauses; the others go on.
        guard case .task(let id)? = preempted, let run = runs[id], run.working, run.phase.userInputPauses, run.interrupt == nil else { return }
        // The task waits for you to answer a macOS dialog: your input is what it waits for.
        guard !run.awaitsDialog else { return }
        // It is explaining on the stage and uses nothing of yours: you may click and read on.
        guard !explaining(run) else { return }
        traceLease(Leases.Change(event: .preempt, owner: .task(id)))
        takeOver(run, kind: e.kind.rawValue, at: e.at)
    }

    /// You took over: the user always wins (plan 8.3). Stop the action in progress now and show
    /// Paused at once, not after the current command returns.
    func takeOver(_ run: TaskRun, kind: String, at: MonoInstant = .now) {
        guard run.interrupt == nil else { return }
        run.interrupt = .userInput
        run.permit.revoke()
        abortAction(of: run)
        run.currentTurn?.cancel()
        setState(.paused, "You took over. Fasty will continue when you stop.", run: run)
        Task { await self.releaseInput(of: run) }
        let t = deps.trace.map { JSONValue.number($0.time(of: at)) } ?? .null
        Task { await self.trace("takeover", ["kind": .string(kind), "at": t]) }
    }

    /// App launches and quits, sleep and wake (plan 5.3, 10.4). An app quitting or the Mac sleeping
    /// makes the rest of a running batch stale; the model replans from a fresh observation.
    func onScene(_ e: SceneEvent) async {
        await trace("scene", ["kind": .string(e.kind.rawValue), "bundle": e.bundleID.map(JSONValue.string) ?? .null])
        switch e.kind {
        case .appTerminated:
            var targets: [pid_t] = []
            for run in runs.values { if let t = await run.builder.targetPID { targets.append(t) } }
            if let pid = e.pid, targets.contains(pid) {
                sceneEpoch += 1
                sceneEpochReason = "the target app quit"
            }
            // An app that quit is nobody's.
            if let pid = e.pid { leases.appQuit(pid) }
        case .screensSlept:
            sceneEpoch += 1
            sceneEpochReason = "the displays went to sleep"
        // Pausing and going on is `SystemEventsObserver`'s alone: it knows of the lock screen too,
        // so a display that wakes behind it starts nothing.
        case .screensWoke: break
        case .displaysChanged:
            sceneEpoch += 1
            sceneEpochReason = "the display arrangement changed"
        case .appActivated:
            frontPID = e.pid
            frontWindow = nil
            if let pid = e.pid { await stageFrontChanged(to: pid) }
            Task { await self.noteFront() }
            // Keys or typing of a task are on their way and another app came to the front (a
            // pop-up, your click in another window): they would land there, so the step's grant
            // goes at once and nothing more of it is posted (SMART_DESIGN_PLAN 5.10).
            if let id = leases.handsTask, let typing = runs[id], let to = typing.keysTo, let pid = e.pid, pid != to {
                typing.frontLost = true
                typing.permit.revoke()
                abortAction(of: typing)
                await trace("front.lost", ["own": .bool(pid == ProcessInfo.processInfo.processIdentifier)])
            }
            // Fasty itself came in front during a task with no click or key from you (a Fasty
            // window brought forward): the app of the task that has the hands, else of the one
            // spoken to last, goes back in front, so its keys land there.
            if e.pid == ProcessInfo.processInfo.processIdentifier, let run = leases.handsTask.flatMap({ runs[$0] }) ?? addressedRun,
               let target = await run.builder.targetPID, target != e.pid,
               await activateIfFree(target, for: .task(run.id)) {
                await trace("front.restored", ["why": .string("Fasty came in front during a task")])
            }
        case .appLaunched, .appHidden, .spaceChanged:
            break
        }
    }

    func onHealth(_ h: HealthStatus) {
        let old = health
        health = h
        if old != nil, old?.mode != h.mode {
            emit(.modeChanged(h.mode))
            // The prefix states the mode; it is rebuilt at the next task, and a running task is told now.
            tellNextLook("harness: Fasty's operating mode changed to \(h.mode.rawValue) (\(h.issues.first ?? "permissions changed")).")
            // The prepared conversation, and every conversation no task is working in.
            spare.prefixReady = false
            for run in runs.values where !run.working { run.chain.prefixReady = false }
        } else if old == nil {
            emit(.modeChanged(h.mode))
        }
        if state.mayActuate || state == .planning || state == .watching || state == .confirming, !h.canAct, deps.input != nil {
            let issue = h.issues.first ?? "a permission was revoked"
            for run in runs.values where run.working {
                run.interrupt = .degraded(issue)
                run.currentTurn?.cancel()
            }
            let input = deps.input
            Task { await input?.releaseAll() }
        } else if state == .degraded, h.canAct || h.mode == .guideOnly {
            setState(.idle, "Permissions restored.")
        }
    }
}
