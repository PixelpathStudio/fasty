import CryptoKit
import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization

public struct SessionDependencies: Sendable {
    public var model: any ModelLink
    public var builder: ObservationBuilder
    public var settle: SettleDetector
    public var scene: any SceneSource
    public var ax: any AXSource
    public var screen: (any ScreenSource)?
    /// Nil when Fasty may not act (guide-only mode).
    public var input: (any InputSink)?
    public var user: any UserInputMonitor
    public var health: any SystemHealth
    public var approvals: any ApprovalPresenter
    public var judge: (any RiskJudge)?
    public var trace: TraceWriter?
    public var hints: PerAppHints
    public var facts: @Sendable () async -> MachineFacts
    /// Where the task list is saved (conversation plan 4.5). Nil: not saved.
    public var taskListURL: URL?
    /// Seals the task list on disk (the memory's Keychain key). Nil: plain JSON.
    public var taskListKey: SymmetricKey?
    /// Facts the user told Fasty and routines that worked (memory plan, layers 4–5). Nil: off.
    public var memory: MemoryStore?
    /// Text recognition on the screen image (COMPETITOR_REVIEW phase 5). Nil: none.
    public var textReader: (any TextReader)?
    /// Every paid call is counted here, and the daily ceiling is checked before each (SMART_DESIGN_PLAN
    /// 5.14). The app shares one book with the "for Fasty" call, the safety checks and the transcript.
    public var spend = SpendBook()

    public init(model: any ModelLink, builder: ObservationBuilder, settle: SettleDetector, scene: any SceneSource,
                ax: any AXSource, screen: (any ScreenSource)?, input: (any InputSink)?, user: any UserInputMonitor,
                health: any SystemHealth, approvals: any ApprovalPresenter, judge: (any RiskJudge)?, trace: TraceWriter?,
                hints: PerAppHints, facts: @escaping @Sendable () async -> MachineFacts) {
        self.model = model
        self.builder = builder
        self.settle = settle
        self.scene = scene
        self.ax = ax
        self.screen = screen
        self.input = input
        self.user = user
        self.health = health
        self.approvals = approvals
        self.judge = judge
        self.trace = trace
        self.hints = hints
        self.facts = facts
    }
}

/// The orchestrator (plan 3.2). The only place session state changes.
public actor Session {
    public nonisolated let events: AsyncStream<SessionEvent>
    let eventSink: AsyncStream<SessionEvent>.Continuation
    public internal(set) var state: SessionState = .idle
    let deps: SessionDependencies
    var config: SessionConfig

    // MARK: Task runs (SMART_DESIGN_PLAN 5.10)

    /// The runs, by task: each holds everything that belongs to its task while it works. Up to
    /// `maxTasksAtOnce` work at the same time. A run stays after its loop ends (its conversation
    /// may go on with "continue") until its task is over and another task starts (`admit`).
    var runs: [UUID: TaskRun] = [:]

    /// What the last retired run left, for the next conversation; before any run, what was logged
    /// and noted with no task.
    var legacy = RunLegacy()

    /// The state of `Lane.act`, the lane no run has: prepared while the user speaks, taken by
    /// the next fresh run.
    var spare = Chain()

    /// The model link's lane changes still on their way (`laneWork`).
    var laneMoves: Task<Void, Never>?

    /// Tasks picked to start whose start has not made them working yet (`startNext`): never
    /// picked twice, and counted against the limit.
    var beginning: Set<UUID> = []

    /// The task the user spoke to last (`address`).
    var lastAddressed: UUID?

    /// What the session is when no task is busy: idle, listening, degraded, or paused to hear
    /// a change.
    var ownState: SessionState = .idle

    /// Tasks the user continued while no place was free, with what each is to be told: they go
    /// on when a working task ends (`startNext`).
    var resumesDue: [DueResume] = []

    /// The task whose confirmation card is up: one card at a time.
    var cardOwner: UUID?

    /// Orders the changes of the work areas told to the input monitor.
    var workAreaChain: Task<Void, Never>?

    /// Serials shared by all runs: the runs begun, the loops started, the scripts read, the
    /// steps granted, the harness's own observation calls.
    var runSerial = 0
    var loopSerial = 0
    var batchCounter = 0
    var stepSerial = 0
    /// The checks Fasty keeps on its own signals (SECOND_RUN_PLAN 3.G).
    var selfCheck = SelfCheck()
    var synthCounter = 0

    // MARK: Shared by all tasks

    /// The session's spend, for the HUD.
    var cost = CostMeter()

    /// Each finished task's trajectory, for tasks that depend on it.
    var taskTrajectories: [UUID: TrajectoryMonitor] = [:]

    var approvalStore = ApprovalStore()
    var gate = FreshnessGate()
    var lastPhysicalInput: MonoInstant?
    var health: HealthStatus?

    /// The conversation plan's task list (4.5).
    var tasks = TaskList()

    /// The task that ran last (a dependent task keeps its Tier 2 record).
    var lastTaskID: UUID?
    /// Lines that wrote into a password field: never in a trace.
    var secretLines: Set<String> = []

    var askAboutHeldAfter = false
    var finishedInARow = 0
    /// One of the tasks finished since then ended with something missing.
    var endedShort = false

    /// Suspicious text on the screen a task finished on: the next task starts with it noted.
    var carriedInjection = false

    /// Step 0 timing (final plan 8): when each spoken task's speech ended, and rows not yet drawn.
    var spokenAt: [UUID: MonoInstant] = [:]
    var rowChanged: [UUID: (event: String, at: MonoInstant, spoken: MonoInstant?)] = [:]

    /// The app in front, from app-switch events and every read of the scene: your input pauses a
    /// task only when it is in one of the task's windows (`Leases.userInput`).
    var frontPID: pid_t?
    /// Its window in front, when known: which task a key of the owner's is for, where one app
    /// shows windows of several tasks.
    var frontWindow: Int?
    /// The windows Fasty had an app make for its tasks (`makeOwnWindow`).
    var madeWindows: Set<Int> = []

    /// Who may act where (realtime plan 4.3; SMART_DESIGN_PLAN 5.10): the hands (keyboard,
    /// pointer, clipboard and front app), lent to one task for a unit of work, and whose each
    /// app is. The user's input always wins.
    var leases = Leases()
    /// The waits on something other than the owner's input that are going on now, by task. A
    /// wait leaves here when it ends, and only then: also one that is waited out stays under
    /// the self-check's eye, each kind with its own bound (THIRD_RUN_PLAN D, L8).
    var routableWaits: [UUID: RoutableWait] = [:]
    /// The windows Fasty moved to place working tasks side by side, by window number: whose
    /// they are, the frame each had, and the frame it was put at. A window is put back when its
    /// task ends or fewer than two tasks work, and only while it still sits where Fasty left
    /// it (THIRD_RUN_PLAN E).
    var placedWindows: [Int: PlacedWindow] = [:]
    /// The windows Fasty is moving now, by number (how many moves of it are under way), and
    /// when it last moved each: a step that was on its way meanwhile did not (`movedByFasty`).
    var placing: [Int: Int] = [:]
    /// Tasks whose windows go back once the script that has the hands gives them back.
    var restoresOwed: [UUID] = []
    var fastyMovedAt: [Int: MonoInstant] = [:]
    /// The dialogs of macOS the owner was told are waited for, by window number: each is said once.
    var dialogsSaid: Set<Int> = []

    /// What Fasty shows over the screen while it explains, for all tasks (STAGE_PLAN 8.7), and
    /// the one loop that gives it time while there is any.
    var stage = Stage()
    var stageLoop: Task<Void, Never>?
    /// What of it was last told to the UI and drawn onto its task's pictures.
    var stageShown: StageView?
    var stageDrawn: UUID?
    /// "Stop" was heard over it, and what the words mean is not known yet (`stageFaded`).
    var stageFadedAt: MonoInstant?
    /// The beat whose part of the page was brought into view.
    var stageBrought: (task: UUID, beat: Int)?
    /// When what its marks are on was last seen to move.
    var stageMovedAt: MonoInstant?
    var stageSource: StageSource?
    var stageLooked: StageLooked?
    /// The app that was in front when it came, or that a task has put there since.
    var stageFront: pid_t?
    /// When the words of a mark whose element is gone were last looked for.
    var stageLookedAgain: [String: MonoInstant] = [:]
    /// When it was last asked whether something on the page lies over what is marked.
    var stageCoverLooked: MonoInstant?
    /// The Escape that closed it.
    var stageEscape: MonoInstant?
    /// The displays as last read, and when the owner last pressed, scrolled or typed.
    var lastDisplays: [DisplayInfo] = []
    var lastTouch: MonoInstant?
    /// When the owner last moved the pointer over a window Fasty works in.
    var lastPointerMove: MonoInstant?

    /// The tabs Fasty opened, so "close these tabs" means Fasty's and not the user's (21 Dec).
    var ownTabs: [OwnTab] = []
    /// When it was last looked whether the owner uses one of them.
    var ownersUseLooked: MonoInstant?
    /// Sites that put a page of their own in the way of several loading at once: one at a time.
    var oneAtATime: Set<String> = []
    /// Closes the tabs of a reading once its task is done.
    var tidying: Task<Void, Never>?

    /// Set by `shutdown`: the loop that ends now records nothing more and starts nothing.
    var shuttingDown = false

    /// Spoken tasks whose first visible action hasn't come yet, with its stages (realtime plan W2).
    /// Kept across a question and its resume, so the first start stays the first start.
    var firstActions: [UUID: FirstActionClock] = [:]

    /// When Fasty last posted an action, for any task.
    var lastActionAt: MonoInstant?

    /// The observation built while the user spoke (S8), through the builder the next task
    /// takes when no run has it.
    var prepared: (obs: Observation, at: MonoInstant, inputCount: Int)?

    var subscriptions: [Task<Void, Never>] = []

    /// Set while the screen is locked or the Mac is asleep: takeover waits do not end.
    var systemPaused: String?

    var systemPausedAt: ContinuousClock.Instant?

    /// How long the last lock lasted, for the running task's resume note.
    var lastLock: Double?

    /// Orders escape-guard changes (review finding B5).
    var escapeGuardChain: Task<Void, Never>?

    /// Bumped by scene events that invalidate pending commands (app quit, sleep) (plan 5.3).
    var sceneEpoch = 0

    var sceneEpochReason = ""

    /// Mouse movement is not a takeover until then (right after the user answered a confirmation card).
    var mouseGraceUntil: MonoInstant?

    let signposter = Signposts()


    public init(deps: SessionDependencies, config: SessionConfig) {
        self.deps = deps
        self.config = config
        let (s, c) = AsyncStream.makeStream(of: SessionEvent.self, bufferingPolicy: .bufferingNewest(1000))
        events = s
        eventSink = c
    }

    // MARK: - Lifecycle

    public func start() async {
        let user = deps.user
        let health = deps.health
        lastDisplays = await deps.scene.scene().displays
        subscriptions.append(Task { [weak self] in
            for await e in user.physicalInput() { await self?.onPhysicalInput(e) }
        })
        subscriptions.append(Task { [weak self] in
            for await e in user.touches() { await self?.touched(e) }
        })
        subscriptions.append(Task { [weak self] in
            for await h in health.changes() { await self?.onHealth(h) }
        })
        let scene = deps.scene
        subscriptions.append(Task { [weak self] in
            for await e in scene.events() { await self?.onScene(e) }
        })
        self.health = await health.status()
        if let h = self.health { emit(.modeChanged(h.mode)) }
        restore()
        await deps.input?.setSpeed(config.speed)
        await deps.trace?.write("session.start", [
            "prompts": .string(Prompts.version), "streamed": .bool(config.streamedExecution),
            "mode": .string(self.health?.mode.rawValue ?? "unknown"),
        ])
    }

    public func shutdown() async {
        for t in subscriptions { t.cancel() }
        subscriptions = []
        // A task cut short by quitting or by a settings change that restarts the session is kept
        // paused, with Continue (21 Dec: it was saved as "ended unexpectedly" and lost).
        shuttingDown = true
        stageLoop?.cancel()
        tidying?.cancel()
        for run in runs.values {
            guard let id = run.runningID, tasks[id]?.status == .running else { continue }
            setStatus(id, .paused, reason: "Fasty closed or restarted while this ran; it may be partly done")
            tasks.update(id) {
                $0.pause = .interrupted
                $0.pausedAt = Date()
            }
            await traceTask(id, "paused")
            persist()
        }
        for run in runs.values {
            run.loop?.cancel()
            run.currentTurn?.cancel()
        }
        await deps.input?.releaseAll()
        // The windows Fasty moved are the owner's: they go back before the session is over.
        await restoreEveryWindow()
        await deps.model.shutdown()
        // The last record of a session that ended in order. A trace without it ended abruptly
        // (a crash, a kill): `fasty-bench health` reads it so.
        await deps.trace?.write("session.end", ["tasks": .number(Double(tasks.items.count)), "faults": .number(Double(selfCheck.count))])
        await deps.trace?.close()
        eventSink.finish()
    }

    public func update(config newConfig: SessionConfig) async {
        config = newConfig
        await deps.input?.setSpeed(newConfig.speed)
        await deps.builder.setBlocked(newConfig.blockedBundleIDs, hosts: newConfig.blockedHosts)
        for run in runs.values { await run.builder.setBlocked(newConfig.blockedBundleIDs, hosts: newConfig.blockedHosts) }
    }

    public var spend: CostMeter { cost }

    /// "Forget what Fasty learned": notes, learned per-app hints (plan 7.4), facts, routines and
    /// pause timing (realtime plan W7).
    public func resetMemory() {
        deps.hints.reset()
        deps.memory?.clear()
        emit(.memoryChanged)
        emit(.notice("Fasty forgot what it learned."))
    }

    // MARK: - Requests, the task list and controls (conversation plan 4.4–4.7)

    /// A typed or spoken request that is plainly a new task (the bench, tests, and typed input that
    /// skipped the Gate).
    public func submit(_ text: String, source: InstructionSource) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        await handle(.task(TaskRequest(text: clean, authority: .strong, source: source)))
    }

    /// The Gate's decision about one utterance or typed line.
    public func handle(_ given: Directive) async {
        let d = named(given)
        // Words that want nothing but the explanation gone, or going on, are no task's. A
        // control has done with them, and the reading of others may still come (`judged`).
        switch d {
        case .task(let r) where r.explanation != nil:
            if await explanationReading(r.explanation) {
                heardWords(r)
                if let open = sentence, !open.decided, open.turn == r.turn { await withdrawSentence() }
                return
            }
        case .task(let r) where r.verdictDue: break
        default: _ = await explanationReading(nil)
        }
        // The decision on a sentence a task was started on (final plan 4.3) ends the sentence:
        // the whole request is that task's; an answer or a control
        // word means the speech was not that request. A stop lets it go itself.
        if let open = sentence, !open.decided {
            switch d {
            case .task(let r) where r.source == .voice && r.turn == open.turn:
                // The judge read the whole turn as no request for a task (a question about
                // Fasty's work, or nothing asked yet): the task started on its first words goes.
                if r.relation == .question || r.relation == .noRequestYet {
                    await withdrawSentence()
                } else {
                    heardWords(r)
                    expectVerdict(r, went: await closeSentence(r))
                    return
                }
            case .answer, .control(.halt, _), .control(.cancelLast, _), .control(.resume, _), .control(.next, _), .control(.back, _), .control(.again, _):
                await withdrawSentence()
            default:
                // Anything else that arrives while a task runs unseen beside the Gate's question
                // (a typed line, other speech) is not the Gate's yes for it: it goes first.
                if !open.confirmed { await withdrawSentence() }
            }
        }
        // The same words the task model already said were not for it.
        if case .task(let r) = d, let n = notForMe, r.source == .voice, n.turn == r.turn, n.words == Words.normalized(r.text) {
            notForMe = nil
            return
        }
        switch d {
        case .task(let r):
            await take(r)
        case .answer(let text, let authority, let source, let heardAs, let verdictDue, let piece, let turn):
            if let h = heardAs, HeardCheck.differs(text, h), let id = answerTarget?.id ?? tasks.paused?.id {
                tasks.update(id) { $0.laterHeardMismatch = true }
            }
            var r = TaskRequest(text: text, authority: authority, source: source, turn: turn, piece: piece)
            heardWords(r)
            // Taken as the answer on the default: the judge's reading of the words follows.
            r.verdictDue = verdictDue
            expectVerdict(r, went: await giveAnswer(r, to: askingTask))
        case .control(let c, let source): await control(c, source: source)
        }
    }

    /// Whether a held "Got it" line is on screen.
    var heldBriefShown = false

    /// First looks put off by an interrupt (your input, "wait", a stop), by task.
    var firstLooksDue: [UUID: DueFirstLook] = [:]

    var pendingWhich: WhichAction?

    /// The last request for later, so "cancel that" right after takes it back.
    var lastLater: (id: UUID, at: MonoInstant, added: Date)?

    var laterTimer: Task<Void, Never>?

    /// "Stop" heard in words still being said: no new command or action behind the screen is
    /// posted until the stop is committed (`stop`) or more words make it something else
    /// (`resumeAfterSoftStop`). The action in progress finishes; nothing is cancelled. A freeze
    /// nothing settles (the speech was lost) lets go after `softStopLimit`.
    var softStop: (generation: Int, since: MonoInstant, waiters: [CheckedContinuation<Bool, Never>])?

    var softStopGeneration = 0

    /// Routine steps that ran cleanly in each task, for learning when it finishes.
    var routineSteps: [UUID: [ShortcutStep]] = [:]

    /// Tasks that took a step a replay can't take (typed text, a click, a fill, an answer, a step
    /// at R2 or above): their runs are incomplete, so they never promote a shortcut (W5).
    var routineIncomplete: Set<UUID> = []

    /// The routine shown to each task, so its outcome counts for or against it.
    var routineShown: [UUID: UUID] = [:]

    /// The app each task last acted in.
    var routineApps: [UUID: (name: String, bundleID: String?)] = [:]

    /// Tasks whose memory use was already counted and told to the user.
    var memoryNoted: Set<UUID> = []

    /// The spoken turn of each task.
    var turnOf: [UUID: TurnID] = [:]

    func showState(_ s: SessionState, _ message: String?) {
        emit(.state(s, message))
        let user = deps.user
        let guardOn = s.needsEscapeGuard
        // Applied in order, so a quick planning → idle cannot leave the guard on (review B5).
        let previous = escapeGuardChain
        escapeGuardChain = Task {
            await previous?.value
            await user.setEscapeGuard(guardOn)
        }
        Task { await self.trace("state", ["state": .string(s.rawValue), "message": message.map(JSONValue.string) ?? .null]) }
    }

    func emit(_ e: SessionEvent) {
        // Nothing of a task still unseen beside the Gate's question reaches the screen: its
        // events wait for the Gate's yes, and go with the task on a no.
        if unseen {
            unseenEvents.append(e)
            return
        }
        eventSink.yield(e)
    }

    var sentence: OpenSentence?

    /// What it would have shown, kept for the Gate's yes.
    var unseenEvents: [SessionEvent] = []

    /// The spoken words the task model said were not for it (`notforme`): the same words decided
    /// again at the end of the sentence are not started a second time.
    var notForMe: (turn: TurnID?, words: String)?

    /// The one record of the conversation (THIRD_RUN_PLAN A): what the owner said, what Fasty
    /// said back, what each task came to. The same text of it goes to the judge of the turn,
    /// to the hands of every task and to the planner (`dialogueText`).
    var dialogue = Dialogue()

    /// A voice that may be the owner's is heard now, as the listening pipeline last said
    /// (`ownerVoice`), whether it is surely his, and since when it has been quiet.
    var ownerSpeaking = false
    var voiceSure = false
    var ownerQuietSince: MonoInstant?
    /// Since when it had been quiet before the voice heard now.
    var quietBefore: MonoInstant?
    /// When a voice last started, breaths included.
    var voiceBeganAt: MonoInstant?
    /// Since when the voice in hand has been heard, when it last brought words, and whether it
    /// may be only the tail of words already decided (`ownerVoice`, `voiceHolds`).
    var voiceSince: MonoInstant?
    var voiceWordsAt: MonoInstant?
    var voiceIsTail = false
    /// The words a second transcript was asked for that has not come, and when it was asked for
    /// (`expectTranscript`, `turnHolds`).
    var transcriptDue: [UtteranceID: MonoInstant] = [:]

    /// Which task each piece of the owner's words went to, newest last (`routed`).
    var wentTo: [(piece: UtteranceID, turn: TurnID?, task: UUID)] = []
    /// How many pieces the session named itself (`named`).
    var ownPieces: UInt64 = 0
    /// The words whose judge's answer is still to come (`judged`); the tasks they went to hold
    /// their not-undoable steps for it.
    var routedWords: [RoutedWords] = []
    /// What each working task's row shows now, and since when (`noteShown`).
    var shownSince: [UUID: (text: String, at: MonoInstant)] = [:]

    // MARK: - Helpers

    /// A look the harness sends without the model asking for one. What is said with it
    /// (`preface`: a task's record, what happened while it was paused) goes before it as an
    /// item of its own: it stays in the conversation as it is, byte for byte, while the look
    /// after it goes stale (SECOND_RUN_PLAN 3.B).
    func synthetic(_ obs: Observation, preface: String?) -> [InputEntry] {
        var out: [InputEntry] = []
        if let preface, !preface.isEmpty {
            synthCounter += 1
            out.append(.syntheticObservation(callID: "fasty_record_\(synthCounter)", text: preface, images: []))
        }
        synthCounter += 1
        out.append(.syntheticObservation(callID: "fasty_obs_\(synthCounter)", text: obs.text, images: obs.image.map { [$0] } ?? []))
        return out
    }

    static func renderResults(_ results: [CommandResult]) -> String {
        guard !results.isEmpty else { return "results: (no commands ran)" }
        var lines = ["results:"]
        for r in results {
            var l = "  \(r.line) → \(r.outcome)"
            if let d = r.detail { l += "\n    " + d.replacingOccurrences(of: "\n", with: "\n    ") }
            lines.append(l)
        }
        return lines.joined(separator: "\n")
    }

    static func kind(_ e: InputEntry) -> String {
        switch e {
        case .developer: "developer"
        case .user: "user"
        case .toolOutput: "tool_output"
        case .syntheticObservation: "synthetic_observation"
        case .material: "material"
        }
    }

    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }

    /// Every record of the session goes to the trace through here, and past the self-checks
    /// on its way (`SelfCheck`): a fault they find is written right after the record that
    /// completed it. Nothing waits for them.
    func trace(_ kind: String, _ data: JSONValue) async {
        let faults = selfCheck.observe(kind, data)
        await deps.trace?.write(kind, forTrace(data))
        for f in faults { await deps.trace?.write("signal.fault", f.record) }
    }

    /// What was typed is left out of every command a record holds: always when it is a password or
    /// looks like a card, a key or an ID number, and all of it when what you say is not kept.
    private func forTrace(_ data: JSONValue) -> JSONValue {
        guard case .object(var d) = data else { return data }
        for key in ["line", "script"] {
            guard let s = d[key]?.stringValue else { continue }
            if !config.speechInTraces || secretLines.contains(where: { s.contains($0) }) || !RiskClassifier.sensitiveTextReasons(s).isEmpty {
                d[key] = .string(Self.redactText(s))
            }
        }
        return .object(d)
    }

    /// A fault a part of the session found in its own signal, where it happened.
    func selfFault(_ check: SelfCheck.Check, cause: String, task: String? = nil, what: String, data: [String: JSONValue] = [:]) async {
        guard let f = selfCheck.raise(check, cause: cause, task: task, what: what, data: data) else { return }
        await deps.trace?.write("signal.fault", f.record)
    }

    /// An instant on the trace's clock, for a record's field.
    func stamp(_ at: MonoInstant?) -> JSONValue {
        guard let at, let clock = deps.trace else { return .null }
        return .number((clock.time(of: at) * 1000).rounded() / 1000)
    }

    func traceObservation(_ obs: Observation, _ run: TaskRun) async {
        var d: [String: JSONValue] = [
            "id": .string(obs.id.description), "text": .string(obs.text), "diff": .bool(obs.isDiff),
            "mode": .string(obs.mode.rawValue), "imageBytes": .number(Double(obs.image?.data.count ?? 0)),
            "whyFull": .string(obs.whyFull), "whyPicture": .string(obs.whyPicture),
            "parts": .object(obs.partsMs.mapValues { .number($0.rounded()) }),
        ]
        d.merge(correlation(run.id)) { a, _ in a }
        if let trace = deps.trace, trace.includeImages, let img = obs.image { d["image"] = .string(img.dataURL) }
        await trace("obs", .object(d))
    }
}

/// Resumes a continuation exactly once, whichever side finishes first.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    private var done = false

    func set(_ c: CheckedContinuation<T, Never>) {
        lock.lock(); defer { lock.unlock() }
        cont = c
    }

    /// Returns true if this call resumed the continuation.
    @discardableResult
    func resume(_ value: T) -> Bool {
        lock.lock()
        guard !done, let c = cont else { lock.unlock(); return false }
        done = true
        cont = nil
        lock.unlock()
        c.resume(returning: value)
        return true
    }
}
