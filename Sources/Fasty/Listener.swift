import AppKit
import ApplicationServices
import FastyCore
import FastyEar
import FastyGateModel
import FastyMac
import FastyOpenAI
import FastyPlatform
import FastyUI
import Foundation

/// Listening, end to end: the Ear turns audio into utterances, the `ListeningPipeline` (FastyCore)
/// makes every listening decision, the Gate decides which speech is for Fasty, and the session
/// gets a directive. This type is wiring only (realtime plan W0): it turns Ear events, the talk
/// key and typed lines into pipeline events with a snapshot of what it knows, and carries out the
/// actions the pipeline returns (the screen, the microphone, the session, the Gate, timers).
@MainActor
final class Listener {
    private let model: AppModel
    private let speaker: ReplySpeaker
    private let ax: AXReader
    private let ear = Ear()
    let gate = Gate()
    private var session: () -> Session?
    private var link: () -> ResponsesLink?
    /// Where every paid call is counted (the transcript here; the Gate's call through its classifier).
    private var spend: () -> SpendBook?
    private var showHUD: () -> Void

    private var pipeline: ListeningPipeline
    private var timers: [PipelineTimer: Task<Void, Never>] = [:]
    /// The pipeline's immediate actions, in order (`PipelineAction.Path.immediate`).
    private var immediate: Task<Void, Never>?
    /// Deciding, in order, one at a time (`PipelineAction.Path.decide`): the screen check and
    /// the Gate. The Ear's events never wait for it.
    private var deciding: Task<Void, Never>?
    /// The session's lane (`PipelineAction.Path.session`): starting a task and handing it
    /// directives, in order. Split from deciding (final plan 4.4), so a decision for new speech
    /// never waits behind a task starting.
    private var sessionWork: Task<Void, Never>?

    /// The Ear's starts and stops in order, and whether its events still flow.
    private lazy var microphone: MicrophoneLane<EarEvent> = {
        let ear = self.ear
        return MicrophoneLane(close: { await ear.stop() })
    }()
    private var running: Bool { microphone.running }
    /// When the microphone last started: a stream that ends at once is not restarted at once.
    private var startedAt = MonoInstant.now
    private var audioPoll: Task<Void, Never>?
    private(set) var audio = AudioActivity()
    /// Low Power Mode or a low battery (`PowerState.prefersLocal`), read with the audio each second.
    private var prefersLocal = PowerState.current().prefersLocal
    /// Hands-free is muted with ⌥Space (or "stop listening").
    var muted = false
    /// Snapshot taken when the user started speaking: "close that" means what they were looking at.
    private var snapshot: ContextSnapshot?
    private var classifierKind = "none"

    // Whose voice it is (docs/LISTENING_REDESIGN.md 3.1)
    let smart: VoiceListening
    let sampleTap = SampleTap()
    private(set) lazy var enrolment = EnrolmentHost(smart: smart, ear: ear, tap: sampleTap, model: model)

    init(model: AppModel, speaker: ReplySpeaker, ax: AXReader, session: @escaping () -> Session?,
         link: @escaping () -> ResponsesLink?, spend: @escaping () -> SpendBook?, showHUD: @escaping () -> Void) {
        self.spend = spend
        self.model = model
        self.speaker = speaker
        self.ax = ax
        self.session = session
        self.link = link
        self.showHUD = showHUD
        pipeline = ListeningPipeline()
        smart = VoiceListening(model: model, ear: ear)
        smart.onChange = { [weak self] in self?.updateNote() }
        smart.onTrace = { [weak self] kind, fields in
            guard let self else { return }
            Task { await self.session()?.record(kind, fields) }
        }
        let tap = sampleTap
        let ear = self.ear
        sampleTap.capture = { [weak self] on in
            guard let self else { return }
            // Samples reach the main thread only while a setup window is open.
            ear.onSamples16k = on ? { @Sendable s in Task { @MainActor in tap.sink?(s) } } : nil
            self.dispatchNow(.setupCapture(on))
            self.update()
        }
    }

    // MARK: Modes

    var setting: FastyUI.ListeningMode { model.settings.listeningMode }

    /// A line for the trace about the listening machinery itself (never speech).
    private func traceNote(_ kind: String, _ line: String) {
        Task { await session()?.record(kind, ["line": .string(line)]) }
    }

    /// Picks the model for the Gate's one question (final plan 4.2): the fast cloud model on the
    /// pre-warmed connection when there is an OpenAI key, else Apple's on-device model. Only
    /// lines the local speaker check takes as yours reach it.
    func refreshClassifier() async {
        if let link = link() {
            await gate.setClassifier(CloudGateClassifier(link: link, spend: spend(), onFailure: { [weak self] why in
                Task { @MainActor in self?.traceNote("gate.model", why) }
            }, onAnswer: { [weak self] seconds, hedged, timing in
                // Where the call's time went (waiting, connecting, the first byte), so a slow
                // answer can be explained from the trace (SECOND_RUN_PLAN 3.E).
                Task { @MainActor in
                    let fields: [String: JSONValue] = ["seconds": .number((seconds * 1000).rounded() / 1000), "hedged": .bool(hedged)]
                    await self?.session()?.record("gate.answer", fields.merging(timing?.fields ?? [:]) { a, _ in a })
                }
            }, onWarm: { [weak self] seconds, timing in
                Task { @MainActor in
                    let fields: [String: JSONValue] = ["seconds": .number((seconds * 1000).rounded() / 1000)]
                    await self?.session()?.record("gate.warm", fields.merging(timing?.fields ?? [:]) { a, _ in a })
                }
            }))
            classifierKind = "cloud"
        } else if let c = OnDeviceGateClassifier.make() {
            await gate.setClassifier(c)
            classifierKind = "on-device"
        } else {
            await gate.setClassifier(nil)
            classifierKind = "none"
        }
        updateNote()
    }

    /// Start or stop the microphone to match the setting, mute and system state.
    func update() {
        let plan = pipeline.microphone(knownNow())
        // Muted, locked or asleep: speech that has not been decided yet starts nothing.
        if plan.forget { cancelPendingWork() }
        model.handsFreeOn = plan.handsFreeOn
        model.microphoneMuted = muted
        smart.configure()
        if plan.start { start() } else if plan.stop { stop() }
        updateVoiceState()
        if audioPoll == nil {
            audioPoll = Task { [weak self] in
                while !Task.isCancelled {
                    self?.pollAudio()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        updateNote()
    }

    /// Names on screen, recent requests and app names, refreshed every 15 s so the recogniser
    /// hears "Martha" rather than "Marja" (FINAL_IMPROVEMENT_LIST 8).
    private var hintsAt = Date.distantPast
    private static let appNames: [String] = {
        let dirs = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        return dirs.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
            .filter { $0.count <= 20 && !$0.contains("Uninstall") }
    }()

    /// The recogniser's vocabulary: every 15 s while listening, and when speech starts
    /// (SMART_DESIGN_PLAN 5.11) unless it was refreshed in the last 2 s.
    private func refreshHints(atLeast seconds: Double = 15) {
        guard Date().timeIntervalSince(hintsAt) > seconds, let session = session() else { return }
        hintsAt = Date()
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        let ear = self.ear
        Task {
            let screen = await session.hintWords()
            // Screen names first (most likely spoken next), then open apps, then installed apps.
            ear.setHints(screen + running + Self.appNames)
        }
    }

    /// What was last written of each audio stream's callback thread, and for which session.
    private var audioThreadsTraced: [String: (deepest: Int, threads: Int, dropped: UInt64, records: Int)] = [:]
    private var audioThreadsSession: ObjectIdentifier?

    /// `audio.thread` (SECOND_RUN_PLAN 3.F): each audio callback thread's stack size and the
    /// deepest use seen at the callback, once per stream and session, and again only when the
    /// stack went 4 KB deeper, the callback moved to another thread, or pieces were dropped. So
    /// a stack that runs out is named in the trace before it does. Numbers only.
    private func traceAudioThreads() {
        guard let session = session() else { return }
        if audioThreadsSession != ObjectIdentifier(session) {
            audioThreadsSession = ObjectIdentifier(session)
            audioThreadsTraced = [:]
        }
        var streams: [(name: String, gauge: AudioHandoff.Gauge, more: [String: JSONValue])] = []
        if let m = ear.audioThread {
            streams.append(("microphone", m.gauge, ["conversionFailures": .number(Double(m.conversionFailures))]))
        }
        if let t = smart.tapThread {
            // Reference samples the microphone side asked for before they had arrived: whether
            // the echo reference keeps up through the hand-off.
            streams.append(("systemAudio", t.gauge, ["referenceAsked": .number(Double(t.echo.asked)), "referenceLate": .number(Double(t.echo.late)),
                                                      "conversionFailures": .number(Double(t.echo.failures))]))
        }
        for s in streams where s.gauge.callbacks > 0 {
            let g = s.gauge
            let last = audioThreadsTraced[s.name]
            if let last {
                guard last.records < 30, g.deepestStack >= last.deepest + 4096 || g.threads != last.threads || g.dropped != last.dropped else { continue }
            }
            audioThreadsTraced[s.name] = (g.deepestStack, g.threads, g.dropped, (last?.records ?? 0) + 1)
            let fields: [String: JSONValue] = ["stream": .string(s.name), "stackBytes": .number(Double(g.stackSize)),
                                               "deepestBytes": .number(Double(g.deepestStack)), "callbacks": .number(Double(g.callbacks)),
                                               "dropped": .number(Double(g.dropped)), "threads": .number(Double(g.threads))]
            Task { await session.record("audio.thread", fields.merging(s.more) { a, _ in a }) }
        }
    }

    private func pollAudio() {
        refreshHints()
        traceAudioThreads()
        smart.refreshConditions()
        prefersLocal = PowerState.current().prefersLocal
        let a = AudioActivity.current()
        // Every second, not only on a change: a tap that stopped by itself is started again.
        smart.updateTap(playingThroughSpeakers: a.playingThroughSpeakers)
        guard a != audio else { return }
        audio = a
        updateNote()
    }

    private func updateNote() {
        defer { updateVoiceState() }
        // The panel's diagnostics line (final plan 6): which parts of hearing are live.
        let hearing = TaskPanel.Hearing(recognition: running, gate: classifierKind == "none" ? nil : classifierKind,
                                        secondTranscript: model.settings.secondTranscript && link() != nil)
        if model.hearing != hearing { model.hearing = hearing }
        model.listeningNote = pipeline.settingUp ? "Setting up your voice · not taking requests"
            : muted && setting.alwaysOn ? "Mic off"
            : setting.alwaysOn && audio.otherAppRecording ? "Another app is using the mic · hold ⌥Space to talk" : nil
    }

    /// Audio times restart at 0 with every microphone start; this base keeps them apart across
    /// starts, so a new request never looks like the same speech as an old one (review P1.2).
    private var captureBase = 0.0

    private func start() {
        captureBase += ear.audioNow + 60
        startedAt = .now
        // Echo cancellation follows the setting (forcing it on for Smart listening is not yet measured: spike S6).
        let echo = setting.alwaysOn && model.settings.hearWhileSpeaking
        let ear = self.ear
        microphone.start({ try await ear.start(.microphone(echoCancellation: echo)) },
                         onOpened: { [weak self] in
                             guard let self else { return }
                             self.speaker.useEngine(self.ear.playbackEngine)
                         },
                         onEvent: { [weak self] e in await self?.handle(e) },
                         onFailure: { [weak self] error in
                             guard let self else { return }
                             self.model.log(.error, "Listening: \(error.localizedDescription)")
                             self.model.mic.stopped(problem: error.localizedDescription)
                         },
                         onEnded: { [weak self] in self?.microphoneEnded() })
    }

    private func stop() {
        microphone.stop()
        speaker.useEngine(nil)
        model.mic.stopped()
        dispatchNow(.microphoneStopped)
    }

    /// The Ear's events stopped without a stop: the audio source is gone. Speech in progress ends
    /// there, and the microphone starts again if it is wanted (at once, or after a second when it
    /// had only just started).
    private func microphoneEnded() {
        speaker.useEngine(nil)
        model.mic.stopped()
        dispatchNow(.microphoneStopped)
        traceNote("listening", "The microphone's events stopped; starting it again.")
        guard seconds(from: startedAt, to: .now) < 1 else {
            update()
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.update()
        }
    }

    /// The mode or echo cancellation changed: reopen the microphone with the new setup.
    func shutdownMicrophoneForRestart() {
        if running { stop() }
    }

    func shutdown() {
        audioPoll?.cancel()
        smart.shutdown()
        stop()
    }

    private func updateVoiceState() {
        let v = pipeline.voiceState(knownNow())
        if model.voiceState != v { model.voiceState = v }
    }

    // MARK: What the pipeline is told

    /// What is known synchronously; the Gate's engagement and model are added by `known()`.
    private func knownNow() -> ListeningContext {
        var c = ListeningContext()
        c.now = .now
        c.handsFree = setting.alwaysOn
        c.muted = muted
        c.systemPaused = model.systemPauseReason
        c.voicePermitted = Permissions.state(.microphone) == .granted && Permissions.state(.speechRecognition) == .granted
        c.hasSession = session() != nil
        c.micRunning = running
        c.fastySpeaking = speaker.isSpeaking
        c.sessionBusy = model.state.isBusy && model.state != .listening
        c.hearsWhileSpeaking = ear.playbackEngine != nil
        c.hasVoiceProfile = smart.checker.hasProfile
        c.speaker = smart.speaker
        c.inUtterance = smart.inUtterance
        c.otherVoiceRecently = smart.otherVoice(within: 10)
        c.inCall = smart.inCall
        c.playingThroughSpeakers = audio.playingThroughSpeakers
        c.otherAppRecording = audio.otherAppRecording
        c.audioRisky = audio.risky
        c.tellsMediaApart = smart.tellsMediaApart
        c.actWhileSpeaking = model.settings.actWhileSpeaking
        c.secondTranscript = model.settings.secondTranscript
        c.speechInTraces = model.settings.speechInTraces
        c.prefersLocal = prefersLocal
        c.dailyLimit = spend().flatMap { $0.mayCall ? nil : $0.ceiling }
        c.silenceBeforeSpeech = ear.silenceBeforeSpeech
        c.audioNow = ear.audioNow + captureBase
        c.snapshot = snapshot
        c.gateModel = classifierKind
        return c
    }

    private func known() async -> ListeningContext {
        let engaged = await gate.engaged()
        let hasModel = await gate.hasClassifier
        var c = knownNow()
        c.engaged = engaged
        c.hasGateModel = hasModel
        return c
    }

    private func sessionFacts(_ s: Session) async -> SessionFacts {
        SessionFacts(actedRecently: await s.actedRecently, taskRunning: await taskRunning(s), appState: model.state,
                     openQuestion: await s.openQuestion, tasks: await s.taskLines, dialogue: await s.dialogueText, explanation: await s.explanationNow)
    }

    private func taskRunning(_ s: Session) async -> Bool {
        await s.taskSummaries.contains { $0.status == .running }
    }

    /// One event through the pipeline (the Ear's, a timer's, an answer that came back on its
    /// own): decided at once, never behind the Gate or the session (B3). Its actions go to
    /// their paths (`PipelineAction.path`) and are carried out there.
    private func dispatch(_ e: PipelineEvent) async {
        carryOut(pipeline.handle(e, await known()))
    }

    /// The same for an event that can't wait for the Gate's engagement (the talk key, a stop).
    private func dispatchNow(_ e: PipelineEvent) {
        carryOut(pipeline.handle(e, knownNow()))
    }

    /// Inside deciding: the answer it asked for (the screen check, the Gate's decision). What it
    /// decides goes on within the same work, before any later speech is decided; what it hands
    /// to the session goes to the session's lane, in order, and is not waited for.
    private func dispatchWithin(_ e: PipelineEvent) async {
        let actions = pipeline.handle(e, await known())
        carryOut(actions.filter { $0.path != .decide })
        for a in actions where a.path == .decide { await perform(a) }
        updateVoiceState()
    }

    /// Each action on its lane, in order within it.
    private func carryOut(_ actions: [PipelineAction]) {
        func enqueue(_ lane: PipelineAction.Path, after previous: Task<Void, Never>?) -> Task<Void, Never>? {
            let mine = actions.filter { $0.path == lane }
            guard !mine.isEmpty else { return previous }
            return Task { [weak self] in
                await previous?.value
                for a in mine { await self?.perform(a) }
                self?.updateVoiceState()
            }
        }
        immediate = enqueue(.immediate, after: immediate)
        deciding = enqueue(.decide, after: deciding)
        sessionWork = enqueue(.session, after: sessionWork)
        updateVoiceState()
    }

    // MARK: The talk key

    /// ⌥Space down. Hold-to-talk: listen while held. Hands-free: a tap mutes or unmutes; holding
    /// it 300 ms or more is push-to-talk (plan 4.2).
    func keyDown() { dispatchNow(.keyDown) }

    func keyUp() { dispatchNow(.keyUp) }

    // MARK: Ear events

    private func handle(_ e: EarEvent) async {
        if let p = e.pipelineEvent(captureBase: captureBase, audioNow: ear.audioNow) {
            if case .partial = p, firstWordsHeardAt == nil { firstWordsHeardAt = .now }
            await dispatch(p)
            return
        }
        switch e {
        case .speechStarted, .partial, .utterance, .voice, .voiceEnded, .speaker, .voiceAudio:
            break
        case .level(let l):
            if model.mic.device.isEmpty || !model.mic.running { model.mic.device = ear.micKind }
            model.mic.heard(l)
        case .notice(let t):
            model.log(.notice, t)
        case .deviceChanged:
            // A headset was plugged in or the input changed: reopen the microphone (situation 49).
            guard running else { return }
            stop()
            update()
        }
    }

    // MARK: Routing

    /// Stop, mute, lock: anything the Listener was about to hand to the session is dropped.
    func cancelPendingWork() { dispatchNow(.cancelPending) }

    /// The Stop key, Escape twice or the Stop button: pending work goes, and speech said before
    /// it that is still being decided is not carried out.
    func userStopped() { dispatchNow(.userStopped) }

    /// Typed lines and clicked answers go through the same Gate (always strong).
    func typed(_ text: String, clicked: Bool) async {
        await dispatch(.typed(text, clicked: clicked, snapshot: currentSnapshot()))
        await deciding?.value
        await sessionWork?.value
    }

    // MARK: Carrying out the pipeline's actions

    private func perform(_ a: PipelineAction) async {
        switch a {
        case .showWords(let text):
            model.listening = true
            model.transcript = text
            // First word heard to the draft line set (final plan 9), once per stretch of words.
            if !text.isEmpty, !wordsDrawnTraced, let heard = firstWordsHeardAt {
                wordsDrawnTraced = true
                await session()?.record("clock", ["event": "wordsDrawn", "ms": .number((seconds(from: heard, to: .now) * 1000).rounded())])
            }
            if text.isEmpty { showHUD() }
        case .hideWords:
            endLiveWords()
        case .keepWords:
            endLiveWords(keep: true)
        case .brief(let text, let seconds):
            model.showBrief(text, seconds: seconds)
        case .notice(let text):
            model.log(.notice, text)
        case .logUser(let text):
            model.log(.user, text)
        case .clearError:
            model.lastError = nil
        case .showHUD:
            showHUD()
        case .refreshMicrophone:
            update()
        case .ensureMicrophone:
            if !running { start() }
        case .setMuted(let m):
            muted = m
        case .flushEar:
            ear.flush()
        case .takeSnapshot:
            takeSnapshot()
        case .stopReply:
            speaker.stop()
        case .duckReply(let on):
            speaker.duck(on)
        case .speakerCheckStarted:
            smart.speechStarted()
        case .speakerHeard(let m, let final):
            smart.speakerHeard(m, final: final)
        case .utteranceEnded:
            smart.utteranceEnded()
        case .learnVoice(let minSeconds):
            learnVoice(minSeconds: minSeconds)
        case .connectEarly:
            Task { await session()?.connectEarly() }
        case .prewarm:
            Task { await session()?.prewarm(prepare: true) }
        case .warmGate:
            let gate = self.gate
            Task { await gate.warm() }
        case .listeningCancelled:
            await session()?.listeningCancelled()
        case .softStop:
            await session()?.softFreeze()
        case .resumeAfterStop:
            await session()?.resumeAfterSoftStop()
        case .moveSpeech(let m):
            await session()?.moveSpeech(m)
        case .askGate(let r):
            guard let s = session() else { return }
            let g = ListeningPipeline.gateContext(for: r, session: await sessionFacts(s), await known())
            await gate.askAtPause(r.utterance, context: g)
        case .heardSoFar(let h):
            await session()?.heardSoFar(h)
        case .withdrawHeard(let turn):
            await session()?.withdrawHeard(turn)
        case .screen(let check):
            guard let s = session() else { return }
            let media = smart.soundsLikeMedia()
            let otherApp = media ? nil : await belongsToAnotherApp(check.utterance)
            await dispatchWithin(.screened(check, media: media, otherApp: otherApp, taskRunning: await taskRunning(s)))
        case .route(let r):
            guard let s = session() else { return }
            let g = ListeningPipeline.gateContext(for: r, session: await sessionFacts(s), await known())
            let routedAt = MonoInstant.now
            let d = await gate.decide(r.utterance, context: g)
            await dispatchWithin(.decided(r, d, g, routedAt: routedAt, decidedAt: .now))
        case .act(let act):
            await dispatchWithin(.outcome(act, act.decision.outcome(for: act.route.utterance)))
        case .perform(let directive):
            await session()?.handle(directive)
        case .ownerVoice(let v):
            // His turn is not finished while his voice is heard or its words are on their way.
            await session()?.ownerVoice(v)
        case .verdict(let ticket, let piece, let turn):
            // The judge's answer is read beside everything else and never waited for
            // (THIRD_RUN_PLAN B). It reaches the session on the session's lane: after the
            // directive it belongs to, and never in the middle of the next one.
            let gate = self.gate, session = self.session()
            Task { [weak self] in
                let answer = await gate.verdict(ticket)
                self?.onSessionLane { await session?.judged(piece: piece, turn: turn, answer) }
            }
        case .transcribe(let words):
            transcribe(words)
        case .refreshVocabulary:
            refreshHints(atLeast: 2)
        case .trace(let kind, let fields):
            await session()?.record(kind, fields)
        case .schedule(let t, let ms):
            timers[t]?.cancel()
            timers[t] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(ms))
                guard !Task.isCancelled, let self else { return }
                self.timers[t] = nil
                await self.dispatch(.timer(t))
            }
        case .cancelTimer(let t):
            timers.removeValue(forKey: t)?.cancel()
        }
    }

    // MARK: Microphone and the voice profile

    /// When the first words of the speech now on screen were heard, and whether its `clock`
    /// record is written.
    private var firstWordsHeardAt: MonoInstant?
    private var wordsDrawnTraced = false

    /// The live words end. `keep`: they were yours and for Fasty, so they stay as the line of
    /// what you said; otherwise they go at once and are never kept.
    private func endLiveWords(keep: Bool = false) {
        firstWordsHeardAt = nil
        wordsDrawnTraced = false
        guard model.listening else { return }
        if keep { model.keepWords() } else { model.dropWords() }
    }

    /// The voice profile learns from the last utterance (the talk key, or hands-free speech that
    /// is surely the user's, at least `minSeconds` long): the voice in this room and on this mic
    /// drifts from the set-up recording.
    private func learnVoice(minSeconds: Double) {
        guard smart.checker.hasProfile else { return }
        let samples = ear.lastUtteranceSamples()
        guard Double(samples.count) >= 16000 * minSeconds else { return }
        let kind = ear.micKind, checker = smart.checker
        Task.detached(priority: .utility) { _ = checker.adapt(samples: samples, micKind: kind) }
    }

    // MARK: Transcripts

    /// The cloud transcript of an accepted request's own audio (SMART_DESIGN_PLAN 5.11): asked
    /// for by the utterance's own number, never as "the latest audio", and never waited for. The
    /// request has already gone to its task; the transcript reaches it when it comes, as "also
    /// heard as". Counted on the spend meter; not asked for at the daily ceiling.
    private func transcribe(_ words: SecondWords) {
        let session = self.session(), book = spend()
        // Not asked at all: that is written down too.
        let notAsked = link() == nil ? "no model link" : book?.mayCall == false ? "daily limit" : nil
        guard let link = link(), notAsked == nil, let samples = ear.samples(ofUtterance: words.audio) else {
            onSessionLane {
                await session?.record("transcript.asked", ["got": .bool(false), "why": .string(notAsked ?? "the audio is no longer kept")])
                // Nothing waits for a transcript that will not come.
                await session?.noTranscript(piece: words.piece)
            }
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let started = MonoInstant.now
            let result = await link.transcribe(samples16k: samples, prompt: "")
            let heard = result.text
            if heard != nil { book?.add(.transcript, dollars: Double(samples.count) / 16000 / 60 * Pricing.transcriptPerMinute) }
            // Why there is no transcript is written down (a status or an error code), never
            // only that there is none.
            await session?.record("transcript.asked", ["ms": .number((seconds(from: started, to: .now) * 1000).rounded()), "got": .bool(heard != nil),
                                                         "why": result.why.map(JSONValue.string) ?? .null,
                                                         "audioSeconds": .number((Double(samples.count) / 160).rounded() / 100)])
            await self?.onSessionLane {
                if let heard { await session?.alsoHeard(heard, of: words) } else { await session?.noTranscript(piece: words.piece) }
            }
        }
    }

    /// Work for the session that follows a request it was handed: on the session's lane, so it
    /// never overtakes the request (`PipelineAction.Path.session`).
    private func onSessionLane(_ work: @escaping @Sendable () async -> Void) {
        let before = sessionWork
        sessionWork = Task {
            await before?.value
            await work()
        }
    }

    // MARK: Snapshots and other apps

    private func takeSnapshot() {
        snapshot = currentSnapshot()
        fieldAtStart = nil
        if let pid = snapshot?.pid {
            let ax = self.ax
            Task { [weak self] in
                let focused = await ax.focusedElement(pid: pid)
                guard let self, self.snapshot?.pid == pid, let f = focused else { return }
                self.snapshot?.focused = [f.role, f.label].filter { !$0.isEmpty }.joined(separator: " ")
                // The text of another app's focused field as you start speaking, to tell later
                // whether your words were dictated into it.
                if pid != ProcessInfo.processInfo.processIdentifier, !f.isSecure, Self.isTextRole(f.role) || f.valueSettable {
                    self.fieldAtStart = (pid, f.value ?? "")
                }
            }
        }
    }

    /// Another app's focused text field and its text when the speech started.
    private var fieldAtStart: (pid: pid_t, text: String)?

    static func isTextRole(_ role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea"].contains(role)
    }

    /// Why this speech belongs to another app, or nil: it was dictated into the app in front, or
    /// another app (a call, an app's own voice input) has the microphone. ⌥Space always reaches Fasty.
    private func belongsToAnotherApp(_ u: Utterance) async -> String? {
        // The app in front has the microphone open: you are using its own voice input.
        if let front = u.snapshot?.bundleID, audio.recordingApps.contains(where: { front.hasPrefix($0) || $0.hasPrefix(front) }) {
            return "talking to \(u.snapshot?.app ?? "the app in front")"
        }
        guard let start = fieldAtStart, let now = await ax.focusedElement(pid: start.pid) else { return nil }
        if DictationCheck.wentIntoField(before: start.text, after: now.value, heard: u.text) {
            return "dictated into \(u.snapshot?.app ?? "another app")"
        }
        return nil
    }

    private func currentSnapshot() -> ContextSnapshot {
        let app = NSWorkspace.shared.frontmostApplication
        let pid = app?.processIdentifier
        var title: String?
        if let pid {
            let el = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(el, 0.1)
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &win) == .success, let w = win,
               CFGetTypeID(w) == AXUIElementGetTypeID() {
                var t: CFTypeRef?
                if AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success { title = t as? String }
            }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let m = NSEvent.mouseLocation
        return ContextSnapshot(pid: pid, app: app?.localizedName, bundleID: app?.bundleIdentifier, windowTitle: title,
                               pointer: CGPoint(x: m.x, y: primaryHeight - m.y))
    }
}
