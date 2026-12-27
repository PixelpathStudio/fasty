import FastyPlatform
import Foundation

/// Drives a `ListeningPipeline` the way the app's Listener does, without the app: a real Gate
/// answers routes and the question asked at the pause, the world answers screening at once, timers wait on a clock
/// the caller moves, and the session's side is either only collected (unit tests, which script
/// the speaker) or carried out by a `RecordingSession` (the bench's speech-set runner, which
/// feeds the real Ear and the real voice check). One driver for both, so the bench measures the
/// same decisions the tests pin down (realtime plan W2).
public struct PipelineDriver: Sendable {
    public var pipeline: ListeningPipeline
    public var context = ListeningContext()
    public var session = SessionFacts()
    public let gate: Gate
    /// Every action, in order.
    public var actions: [PipelineAction] = []
    /// Timers scheduled and not yet fired or cancelled, and when each is due.
    public var timers: Set<PipelineTimer> = []
    public private(set) var due: [PipelineTimer: MonoInstant] = [:]
    /// What the world answers when the pipeline screens a segment.
    public var media = false
    public var otherApp: String?
    public var clock: MonoInstant
    /// The context's voice fields follow the voice check's answers (`SpeakerState`), as in the
    /// app. Off: the caller scripts them.
    public var tracksVoices = false
    public private(set) var voices = SpeakerState()
    /// Words of the speech now on screen were heard, and their `clock` record is written: as the
    /// app's Listener has it, so the words shown again at the decision are not a second draft line.
    private var wordsHeard = false
    private var wordsDrawn = false
    /// Carries out the session's side and records it; nil: session actions are only collected.
    public var recorder: RecordingSession?
    /// A real session that carries out the session's side, as the app's Listener has it (the
    /// spoken test cases: timed speech in, real tasks on a fake Mac). The driver then runs on
    /// the real clock, since the session does.
    public var live: Session?

    public init(classifier: (any GateClassifier)? = nil, handsFree: Bool = true, clock: MonoInstant = .now) {
        pipeline = ListeningPipeline()
        gate = Gate(classifier: classifier)
        self.clock = clock
        context.handsFree = handsFree
        context.hasGateModel = classifier != nil
        context.now = clock
    }

    /// Moves the clock (tests); timers are fired only by `fire` or `fireDue`.
    public mutating func advance(_ seconds: Double) {
        clock = clock.advanced(by: .milliseconds(Int(seconds * 1000)))
        context.now = clock
    }

    /// Sets the clock to a moment (the bench: now).
    public mutating func setClock(_ at: MonoInstant) {
        clock = at
        context.now = at
    }

    /// Sends one event and answers what the pipeline asks, as the Listener would.
    @discardableResult
    public mutating func send(_ e: PipelineEvent) async -> [PipelineAction] {
        if let live {
            setClock(.now)
            let state = await live.shownState
            session = SessionFacts(actedRecently: await live.actedRecently, taskRunning: await live.taskSummaries.contains { $0.status == .running },
                                   appState: state, openQuestion: await live.openQuestion, tasks: await live.taskLines,
                                   dialogue: await live.dialogueText, explanation: await live.explanationNow)
        }
        context.engaged = await gate.engaged(now: clock)
        if case .partial = e { wordsHeard = true }
        // As the app reads it: the session has something a stop would stop.
        context.sessionBusy = session.taskRunning || session.appState.isBusy && session.appState != .listening
        if tracksVoices {
            context.speaker = voices.speaker
            context.inUtterance = voices.inUtterance
            context.otherVoiceRecently = voices.otherVoice(within: 10, now: clock)
        }
        let out = pipeline.handle(e, context)
        var all = out
        actions += out
        for a in out {
            if let r = recorder {
                var rec = r
                let replies = rec.perform(a, audioNow: context.audioNow, now: clock)
                recorder = rec
                for reply in replies { all += await send(reply) }
            }
            switch a {
            case .schedule(let t, let ms):
                timers.insert(t)
                due[t] = clock.advanced(by: .milliseconds(ms))
            case .cancelTimer(let t):
                timers.remove(t)
                due[t] = nil
            case .setMuted(let m): context.muted = m
            case .speakerCheckStarted:
                if tracksVoices { voices.speechStarted() } else { context.inUtterance = true }
            case .speakerHeard(let m, let final):
                if tracksVoices { voices.heard(m, final: final, at: clock) }
            case .utteranceEnded:
                if tracksVoices { voices.utteranceEnded() } else { context.inUtterance = false }
            case .screen(let check):
                all += await send(.screened(check, media: media, otherApp: otherApp, taskRunning: session.taskRunning))
            case .askGate(let r):
                await gate.askAtPause(r.utterance, context: ListeningPipeline.gateContext(for: r, session: session, context), now: clock)
            case .route(let r):
                let g = ListeningPipeline.gateContext(for: r, session: session, context)
                let routedAt = clock
                let d = await gate.decide(r.utterance, context: g, now: clock)
                all += await send(.decided(r, d, g, routedAt: routedAt, decidedAt: clock))
            case .act(let act):
                all += await send(.outcome(act, act.decision.outcome(for: act.route.utterance)))
            default: break
            }
            if let live { all += await carryOut(a, on: live) }
        }
        return all
    }

    /// The session's side of one action, as the app's Listener carries it out.
    private mutating func carryOut(_ a: PipelineAction, on live: Session) async -> [PipelineAction] {
        switch a {
        case .perform(let directive): await live.handle(directive)
        case .heardSoFar(let h): await live.heardSoFar(h)
        case .withdrawHeard(let turn): await live.withdrawHeard(turn)
        case .moveSpeech(let m): await live.moveSpeech(m)
        case .softStop: await live.softFreeze()
        case .resumeAfterStop: await live.resumeAfterSoftStop()
        case .listeningCancelled: await live.listeningCancelled()
        case .ownerVoice(let v): await live.ownerVoice(v)
        case .verdict(let ticket, let piece, let turn):
            // Read here, in order: this driver answers everything inside `send`.
            await live.judged(piece: piece, turn: turn, await gate.verdict(ticket))
        case .trace(let kind, let fields): await live.record(kind, fields)
        case .showWords(let text):
            // The draft line "drawn": the driver has no screen, so the record only says it happened.
            if !text.isEmpty, !wordsDrawn, wordsHeard {
                wordsDrawn = true
                await live.record("clock", ["event": "wordsDrawn", "ms": 0])
            }
        case .hideWords, .keepWords:
            wordsDrawn = false
            wordsHeard = false
        case .transcribe(let words):
            // The driver has no audio: no second transcript will come, and nothing waits for one.
            await live.noTranscript(piece: words.piece)
        default: break
        }
        return []
    }

    /// With a live session: waits in real time, firing timers as they come due, until none is
    /// left or `seconds` have passed.
    @discardableResult
    public mutating func settleLive(within seconds: Double) async -> [PipelineAction] {
        var out: [PipelineAction] = []
        let deadline = MonoInstant.now.advanced(by: .milliseconds(Int(seconds * 1000)))
        while !due.isEmpty, MonoInstant.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
            setClock(.now)
            out += await fireDue()
        }
        return out
    }

    /// Fires a scheduled timer.
    @discardableResult
    public mutating func fire(_ t: PipelineTimer) async -> [PipelineAction] {
        guard timers.remove(t) != nil else { return [] }
        due[t] = nil
        return await send(.timer(t))
    }

    /// Fires every timer due by the clock, earliest first.
    @discardableResult
    public mutating func fireDue() async -> [PipelineAction] {
        var out: [PipelineAction] = []
        while let next = due.filter({ $0.value <= clock }).min(by: { $0.value < $1.value })?.key {
            out += await fire(next)
        }
        return out
    }

    /// After the audio ends: moves the clock on in 100 ms steps, firing timers as they come due,
    /// until none is left or `seconds` have passed.
    @discardableResult
    public mutating func settle(within seconds: Double) async -> [PipelineAction] {
        var out: [PipelineAction] = []
        var waited = 0.0
        while !due.isEmpty, waited < seconds {
            advance(0.1)
            waited += 0.1
            out += await fireDue()
        }
        return out
    }
}

/// The app's Listener without the app (THIRD_RUN_PLAN section 4): the same `ListeningPipeline`,
/// the same three lanes (`PipelineAction.Path`) and real timers, carried out on a real `Session`
/// in real time. `PipelineDriver` above answers the Gate inside `send`, so words that come while
/// the Gate decides wait for it; here, as in the app, an event never waits behind the Gate or
/// the session. The caller sends what the Ear would: speech started, voice activity, partials,
/// the voice check's readings, voice ended, the segment.
///
/// What it has no part of the app for is only counted or written down: the screen (words,
/// notices), the microphone, Fasty's own voice, the voice profile, the second transcript.
public actor SpokenTurnDriver {
    public struct Setup: Sendable {
        public var handsFree = true
        public var hasVoiceProfile = true
        public var actWhileSpeaking = true
        public var speechInTraces = true
        /// For traces only: the Gate's model.
        public var gateModel = "none"
        public init() {}
    }

    private var pipeline = ListeningPipeline()
    public let gate: Gate
    private let session: Session
    private let setup: Setup
    /// What is in front now (the app, its window, the pointer), read when speech starts.
    private let front: @Sendable () async -> ContextSnapshot?
    /// The spending ceiling once it is reached, as the app's `SpendBook` gives it.
    private let dailyLimit: @Sendable () -> Double?
    private var timers: [PipelineTimer: Task<Void, Never>] = [:]
    private var immediate: Task<Void, Never>?
    private var deciding: Task<Void, Never>?
    private var sessionWork: Task<Void, Never>?
    private var voices = SpeakerState()
    private var muted = false
    private var snapshot: ContextSnapshot?
    private var firstWordsHeardAt: MonoInstant?
    private var wordsDrawnTraced = false
    private let audioZero = MonoInstant.now
    /// Actions that need a part of the app this driver does not have, by name: how often each came.
    public private(set) var notCarriedOut: [String: Int] = [:]

    public init(session: Session, gate: Gate, setup: Setup = Setup(), dailyLimit: @escaping @Sendable () -> Double? = { nil },
                front: @escaping @Sendable () async -> ContextSnapshot? = { nil }) {
        self.session = session
        self.gate = gate
        self.setup = setup
        self.dailyLimit = dailyLimit
        self.front = front
    }

    /// The audio clock now: seconds since this driver was made.
    public var audioNow: Double { seconds(from: audioZero, to: .now) }

    private func known() async -> ListeningContext {
        let state = await session.shownState
        let engaged = await gate.engaged()
        let hasModel = await gate.hasClassifier
        var c = ListeningContext()
        c.handsFree = setup.handsFree
        c.muted = muted
        c.micRunning = true
        c.sessionBusy = state.isBusy && state != .listening
        c.hasVoiceProfile = setup.hasVoiceProfile
        c.speaker = voices.speaker
        c.inUtterance = voices.inUtterance
        c.otherVoiceRecently = voices.otherVoice(within: 10)
        c.actWhileSpeaking = setup.actWhileSpeaking
        c.speechInTraces = setup.speechInTraces
        c.dailyLimit = dailyLimit()
        c.audioNow = audioNow
        c.snapshot = snapshot
        c.gateModel = setup.gateModel
        c.engaged = engaged
        c.hasGateModel = hasModel
        c.now = .now
        return c
    }

    private func sessionFacts() async -> SessionFacts {
        SessionFacts(actedRecently: await session.actedRecently, taskRunning: await session.taskSummaries.contains { $0.status == .running },
                     appState: await session.shownState, openQuestion: await session.openQuestion, tasks: await session.taskLines,
                     dialogue: await session.dialogueText, explanation: await session.explanationNow)
    }

    /// One event through the pipeline, decided at once; its actions go to their lanes.
    public func send(_ e: PipelineEvent) async {
        if case .partial = e, firstWordsHeardAt == nil { firstWordsHeardAt = .now }
        carryOut(pipeline.handle(e, await known()))
    }

    /// Inside deciding: the answer it asked for. What it decides goes on within the same work;
    /// what it hands to the session goes to the session's lane and is not waited for.
    private func sendWithin(_ e: PipelineEvent) async {
        let actions = pipeline.handle(e, await known())
        carryOut(actions.filter { $0.path != .decide })
        for a in actions where a.path == .decide { await perform(a) }
    }

    private func carryOut(_ actions: [PipelineAction]) {
        func enqueue(_ lane: PipelineAction.Path, after previous: Task<Void, Never>?) -> Task<Void, Never>? {
            let mine = actions.filter { $0.path == lane }
            guard !mine.isEmpty else { return previous }
            return Task { [weak self] in
                await previous?.value
                for a in mine { await self?.perform(a) }
            }
        }
        immediate = enqueue(.immediate, after: immediate)
        deciding = enqueue(.decide, after: deciding)
        sessionWork = enqueue(.session, after: sessionWork)
    }

    /// Waits until everything decided so far has been decided and handed to the session.
    public func quiesce() async {
        await immediate?.value
        await deciding?.value
        await sessionWork?.value
    }

    /// Timers that have not fired are dropped.
    public func shutdown() {
        for t in timers.values { t.cancel() }
        timers = [:]
    }

    private func perform(_ a: PipelineAction) async {
        switch a {
        case .showWords(let text):
            // The draft line "drawn": there is no screen, so the record only says when.
            if !text.isEmpty, !wordsDrawnTraced, let heard = firstWordsHeardAt {
                wordsDrawnTraced = true
                await session.record("clock", ["event": "wordsDrawn", "ms": .number((seconds(from: heard, to: .now) * 1000).rounded())])
            }
        case .hideWords, .keepWords:
            firstWordsHeardAt = nil
            wordsDrawnTraced = false
        case .setMuted(let m):
            muted = m
        case .takeSnapshot:
            snapshot = await front()
        case .speakerCheckStarted:
            voices.speechStarted()
        case .speakerHeard(let m, let final):
            voices.heard(m, final: final)
        case .utteranceEnded:
            voices.utteranceEnded()
        case .connectEarly:
            let session = self.session
            Task { await session.connectEarly() }
        case .prewarm:
            let session = self.session
            Task { await session.prewarm(prepare: true) }
        case .warmGate:
            let gate = self.gate
            Task { await gate.warm() }
        case .listeningCancelled:
            await session.listeningCancelled()
        case .softStop:
            await session.softFreeze()
        case .resumeAfterStop:
            await session.resumeAfterSoftStop()
        case .moveSpeech(let m):
            await session.moveSpeech(m)
        case .askGate(let r):
            let g = ListeningPipeline.gateContext(for: r, session: await sessionFacts(), await known())
            await gate.askAtPause(r.utterance, context: g)
        case .heardSoFar(let h):
            await session.heardSoFar(h)
        case .withdrawHeard(let turn):
            await session.withdrawHeard(turn)
        case .screen(let check):
            // No microphone: nothing of the Mac's sound is in the words, and nothing was dictated.
            let running = await session.taskSummaries.contains { $0.status == .running }
            await sendWithin(.screened(check, media: false, otherApp: nil, taskRunning: running))
        case .route(let r):
            let g = ListeningPipeline.gateContext(for: r, session: await sessionFacts(), await known())
            let routedAt = MonoInstant.now
            let d = await gate.decide(r.utterance, context: g)
            await sendWithin(.decided(r, d, g, routedAt: routedAt, decidedAt: .now))
        case .act(let act):
            await sendWithin(.outcome(act, act.decision.outcome(for: act.route.utterance)))
        case .perform(let directive):
            await session.handle(directive)
        case .ownerVoice(let v):
            await session.ownerVoice(v)
        case .verdict(let ticket, let piece, let turn):
            // Beside everything else, as in the app: the judge's answer is never waited for.
            // It reaches the session on the session's lane: after the directive it belongs to,
            // and never in the middle of the next one.
            let gate = self.gate, session = self.session
            Task {
                let answer = await gate.verdict(ticket)
                self.onSessionLane { await session.judged(piece: piece, turn: turn, answer) }
            }
        case .transcribe(let words):
            // There is no audio to transcribe: written down as the app writes a transcript it did not ask for.
            // On the session's lane, as every word about a request: after the request itself.
            let session = self.session
            onSessionLane {
                await session.record("transcript.asked", ["got": .bool(false), "why": "the words were given as text"])
                await session.noTranscript(piece: words.piece)
            }
        case .trace(let kind, let fields):
            await session.record(kind, fields)
        case .schedule(let t, let ms):
            timers[t]?.cancel()
            timers[t] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(ms))
                guard !Task.isCancelled else { return }
                await self?.fire(t)
            }
        case .cancelTimer(let t):
            timers.removeValue(forKey: t)?.cancel()
        case .brief, .notice, .logUser, .clearError, .showHUD:
            notCarriedOut["screen", default: 0] += 1
        case .refreshMicrophone, .ensureMicrophone, .flushEar, .refreshVocabulary:
            notCarriedOut["microphone", default: 0] += 1
        case .stopReply, .duckReply:
            notCarriedOut["voice", default: 0] += 1
        case .learnVoice:
            notCarriedOut["voice profile", default: 0] += 1
        }
    }

    private func onSessionLane(_ work: @escaping @Sendable () async -> Void) {
        let before = sessionWork
        sessionWork = Task {
            await before?.value
            await work()
        }
    }

    private func fire(_ t: PipelineTimer) async {
        timers[t] = nil
        await send(.timer(t))
    }
}
