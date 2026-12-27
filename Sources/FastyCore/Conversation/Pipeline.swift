import CoreGraphics
import FastyPlatform
import Foundation

// The listening pipeline (realtime plan section 3, W0): every listening decision, as pure,
// tested code. The app's Listener feeds it events from the Ear, the talk key and its own
// I/O (with a snapshot of what it knows), and carries out the actions it returns. Async work
// (the Gate's model step, the session, transcripts) is an action whose result comes back as an
// event; timers are actions too. The bench drives the same type.

/// What the Listener knows when an event comes, all of it synchronous to read.
public struct ListeningContext: Sendable, Equatable {
    public var now: MonoInstant = .now
    /// "Just talk" (the microphone stays on); false is hold-to-talk.
    public var handsFree = true
    public var muted = false
    /// Why Fasty is paused (locked, asleep), or nil.
    public var systemPaused: String?
    /// Microphone and speech recognition are allowed.
    public var voicePermitted = true
    public var hasSession = true
    public var micRunning = false
    public var fastySpeaking = false
    /// A task runs, waits or is paused: the session has something a stop would stop.
    public var sessionBusy = false
    /// Fasty's own voice is taken out of the microphone (echo removal), so speech is heard while it speaks.
    public var hearsWhileSpeaking = false
    public var hasVoiceProfile = false
    /// The voice check's answer for the speech in progress (may still be the early one).
    public var speaker: SpeakerMatch = .unknown
    /// An utterance is being heard (from speech start until it was routed).
    public var inUtterance = false
    public var otherVoiceRecently = false
    public var inCall = false
    public var playingThroughSpeakers = false
    public var otherAppRecording = false
    /// Sound or another app's recording makes speech risky to act on (`AudioActivity.risky`).
    public var audioRisky = false
    /// The Mac's own sound is taken out of the microphone.
    public var tellsMediaApart = false
    /// He spoke to Fasty in the last 20 s (the Gate's clock). A running task alone is not that.
    public var engaged = false
    /// "Act while I speak".
    public var actWhileSpeaking = true
    /// The Gate has a model step.
    public var hasGateModel = false
    /// The second, cloud transcript is on.
    public var secondTranscript = false
    public var speechInTraces = true
    /// Low Power Mode, or under 20 % on battery (`PowerState.prefersLocal`): less work ahead of time.
    public var prefersLocal = false
    /// Today's spending reached the daily ceiling (this many dollars): no model answers until it
    /// is raised or the day ends. Nil: it has not.
    public var dailyLimit: Double?
    public var silenceBeforeSpeech: Double = 0
    /// The audio clock now, on the Listener's capture timeline.
    public var audioNow: Double = 0
    /// What the user was looking at when they started speaking.
    public var snapshot: ContextSnapshot?
    /// For traces only: the Gate's model.
    public var gateModel = "none"

    public init() {}

    /// The voice check's answer, discounted while unfiltered Mac sound plays.
    public var speakerToActOn: SpeakerMatch {
        speaker.trusted(macSoundPlaying: playingThroughSpeakers, macSoundRemoved: tellsMediaApart)
    }

    /// Fasty speaks and its voice isn't removed: what the microphone hears is Fasty.
    public var deafWhileSpeaking: Bool { fastySpeaking && !hearsWhileSpeaking }

    public var mode: ListeningMode { handsFree ? .open : .pushToTalk }

    /// He may be talking with someone: another voice in the last 10 s, a call, or another app
    /// recording.
    public var conversation: Bool { otherVoiceRecently || inCall || otherAppRecording }
    /// The Mac plays sound that is not taken out of the microphone.
    public var unfilteredMedia: Bool { playingThroughSpeakers && !tellsMediaApart }
    /// Hands-free speech now needs no Gate question (final plan 4.2): he spoke to Fasty in the
    /// last 20 s, his voice is matched, and there is no call, conversation or media. Never while
    /// Fasty itself speaks: what echo removal leaves of its voice must not pass as his.
    public var noGate: Bool {
        Gate.noGate(engaged: engaged && !fastySpeaking, speaker: speakerToActOn, conversation: conversation, audioRisk: audioRisky)
    }
}

/// What the session says, read (asynchronously) when speech is routed.
public struct SessionFacts: Sendable, Equatable {
    public var actedRecently = false
    /// A task in the list is running.
    public var taskRunning = false
    /// Something is explained on the stage.
    public var explanation: String?
    /// The app's state as shown.
    public var appState: SessionState = .idle
    public var openQuestion: OpenQuestion?
    public var tasks: [String] = []
    /// The conversation so far (`Session.dialogueText`), for the judge of the turn.
    public var dialogue = ""

    public init(actedRecently: Bool = false, taskRunning: Bool = false, appState: SessionState = .idle, openQuestion: OpenQuestion? = nil,
                tasks: [String] = [], dialogue: String = "", explanation: String? = nil) {
        self.explanation = explanation
        self.dialogue = dialogue
        self.actedRecently = actedRecently
        self.taskRunning = taskRunning
        self.appState = appState
        self.openQuestion = openQuestion
        self.tasks = tasks
    }
}

/// Speech (or a typed line) going to the Gate.
public struct RouteRequest: Sendable, Equatable {
    public var id: UtteranceID
    /// The utterance as the Gate sees it, with its turn.
    public var utterance: Utterance
    /// What was said earlier in the utterance's turn (SMART_DESIGN_PLAN 5.11): the Gate and the
    /// task model read the utterance with it. Empty when the utterance began its turn.
    public var turnBefore: String

    public init(id: UtteranceID, utterance: Utterance, turnBefore: String = "") {
        self.id = id
        self.utterance = utterance
        self.turnBefore = turnBefore
    }

    /// Everything said in the turn up to the end of `words` (the utterance's own, or what a
    /// decision made of them).
    public func turnText(with words: String) -> String {
        turnBefore.isEmpty ? words : turnBefore + " " + words
    }
}

/// A Gate decision being carried out.
public struct ActRequest: Sendable, Equatable {
    public var route: RouteRequest
    public var decision: GateDecision
    public var context: GateContext
}

/// A hands-free segment being screened before it goes to the Gate.
public struct SegmentCheck: Sendable, Equatable {
    public var id: UtteranceID
    public var utterance: Utterance
}

/// A task to start on words still being said (final plan 4.1, 4.2).
public struct HeardSoFar: Sendable, Equatable {
    public var request: TaskRequest
    /// What the policy for acting while the sentence is open reads (`EarlyActionPolicy`).
    public var context: EarlyContext
    /// Which stretch of speech the words are from (`TurnTracker.speech`), so the task follows
    /// that speech to a turn of its own.
    public var speech: Int
    /// The words are surely for Fasty (the talk key, or the engaged window). False: hands-free
    /// outside it, where the Gate's question runs beside the task model: until its yes there is
    /// no row, no text and no action, harmless ones included.
    public var confirmed: Bool

    public init(request: TaskRequest, context: EarlyContext, speech: Int, confirmed: Bool) {
        self.request = request
        self.context = context
        self.speech = speech
        self.confirmed = confirmed
    }
}

/// An accepted request whose audio gets a cloud transcript (SMART_DESIGN_PLAN 5.11): the words
/// as first heard, the Ear's number for that audio (never "the latest audio"), and its turn.
public struct SecondWords: Sendable, Equatable {
    public var turn: TurnID?
    /// Which piece of the owner's words the audio is of: the transcript revises that piece and
    /// no other (`Session.alsoHeard`).
    public var piece: UtteranceID
    public var words: String
    public var audio: UInt64

    public init(words: String, audio: UInt64, piece: UtteranceID, turn: TurnID? = nil) {
        self.piece = piece
        self.words = words
        self.audio = audio
        self.turn = turn
    }
}

/// What the session is told of the voice the microphone hears (`PipelineAction.ownerVoice`):
/// whether words of the owner's may still be on their way, for the steps that need his whole turn.
public enum OwnerVoice: Sendable, Equatable {
    /// A voice that may be the owner's is heard now. `sure`: it is his (the talk key, or his
    /// matched voice). Not sure: it was not read yet, or the reading cannot tell; it counts as
    /// his, for a bounded time from its start whatever words it brings.
    case speaking(sure: Bool)
    /// It has brought words just now.
    case words
    /// It has stopped. What it said may still be on its way as words.
    case quiet
    /// Nothing more of it is waited for: it was read as another's, it can become no request, or
    /// its words were decided and are no request for a task.
    case over
}

public enum PipelineTimer: Hashable, Sendable {
    /// Hands-free: holding the talk key this long is push-to-talk.
    case pushToTalkHold
    /// After release: the earliest the press may finish.
    case drainCheck(press: Int)
    /// After release: the latest it waits for its last words.
    case drainLimit(press: Int)
    /// "Stop" heard while speaking: commit it once the word is followed by quiet (X2).
    case stopCommit
}

public enum PipelineEvent: Sendable, Equatable {
    case keyDown
    case keyUp
    case speechStarted
    case partial(Partial)
    case voiceEnded(String)
    /// The voice detector hears voice now (true) or has heard none for a moment (false).
    case voiceActivity(Bool)
    /// An utterance from the Ear, audio times on the capture timeline; `voiceEndedAt`: when the voice ended.
    case segment(SegmentedUtterance, voiceEndedAt: MonoInstant)
    /// A reading of the voice on the audio of the speech in progress so far (many while it goes
    /// on, one at each pause, and the final one just before its segment).
    case speaker(SpeakerReading, final: Bool)
    /// The result of `.screen`: the speech follows the Mac's sound, belongs to another app
    /// (why), and whether a task is running.
    case screened(SegmentCheck, media: Bool, otherApp: String?, taskRunning: Bool)
    /// The result of `.route`.
    case decided(RouteRequest, GateDecision, GateContext, routedAt: MonoInstant, decidedAt: MonoInstant)
    /// The result of `.act`: the decision's outcome.
    case outcome(ActRequest, GateOutcome)
    case typed(String, clicked: Bool, snapshot: ContextSnapshot?)
    case timer(PipelineTimer)
    /// Stop, mute, lock: pending work is dropped.
    case cancelPending
    /// The Stop key, Escape twice or the Stop button: pending work is dropped, and speech said
    /// before it that is still being decided is not carried out (`stoppedAt`).
    case userStopped
    /// The microphone stopped: no words are being heard, and speech in progress has ended.
    case microphoneStopped
    /// A setup window that asks you to speak (voice set-up) opened (true) or closed (false).
    /// From the moment it opens until speech that starts after it closes, nothing heard is a
    /// request (`settingUp`).
    case setupCapture(Bool)
}

public enum PipelineAction: Sendable, Equatable {
    // On screen
    case showWords(String)
    case hideWords
    /// The speech was decided as the owner's, for Fasty: the live words stop and stay as the
    /// line of what he said (final plan 6). `hideWords` clears them at once and keeps nothing.
    case keepWords
    case brief(String, seconds: Double)
    case notice(String)
    case logUser(String)
    case clearError
    case showHUD
    // Microphone and the talk key
    /// Start or stop the microphone to match the setting and state.
    case refreshMicrophone
    /// Start the microphone if it isn't running.
    case ensureMicrophone
    case setMuted(Bool)
    case flushEar
    case takeSnapshot
    // Fasty's own voice
    case stopReply
    case duckReply(Bool)
    // The voice check
    case speakerCheckStarted
    case speakerHeard(SpeakerMatch, final: Bool)
    case utteranceEnded
    /// The voice profile learns from the last utterance, if it is at least this long.
    case learnVoice(minSeconds: Double)
    // The session
    case connectEarly
    case prewarm
    /// Hands-free speech started: the Gate's own model call is made ready (its connection and
    /// its prompt), so the question at the first pause does not pay for either (SECOND_RUN_PLAN 3.E).
    case warmGate
    /// Speech started: the recogniser's vocabulary (names on screen, open apps) is brought up to date.
    case refreshVocabulary
    case listeningCancelled
    /// "Stop" heard in words still being said (X2): post no new action until `.perform` brings
    /// the stop or `.resumeAfterStop` lets the session go on. Nothing is cancelled.
    case softStop
    case resumeAfterStop
    /// Speech left its turn when the Gate decided (`TurnTracker.Move`): a task started on its
    /// words moves with it, before anything settles the turn it left.
    case moveSpeech(TurnTracker.Move)
    /// Hands-free, at a pause: start the Gate's one question on these words now.
    case askGate(RouteRequest)
    /// The voice paused (final plan 4.1, 4.2): the task model starts on the words so far. With
    /// the talk key or inside the engaged window it is a row at once and only harmless steps
    /// run until the sentence ends; otherwise it starts beside the Gate's question and nothing
    /// of it shows or acts before the Gate's yes. More words at a later pause come the same way
    /// and reach the running task as a change.
    case heardSoFar(HeardSoFar)
    /// The speech a task was started on was not a request after all (a stop, an empty press, a
    /// control word): the task goes, and the app that was in front comes back.
    case withdrawHeard(TurnID)
    /// Check the segment for the Mac's sound and another app; answer with `.screened`.
    case screen(SegmentCheck)
    /// Ask the Gate; answer with `.decided`.
    case route(RouteRequest)
    /// Work out the outcome; answer with `.outcome`.
    case act(ActRequest)
    /// Hand the directive to the session.
    case perform(Directive)
    /// The decision went out without the judge's answer (THIRD_RUN_PLAN B): read it from the
    /// Gate when it comes (`Gate.verdict`) and hand it to the session (`Session.judged`), with
    /// no answer too. Never waited for: nothing else is held behind it.
    case verdict(ticket: UInt64, piece: UtteranceID, turn: TurnID?)
    /// What is heard of a voice that may be the owner's: his turn is not finished while it is
    /// heard, or while its words are on their way (`Session.ownerVoice`).
    case ownerVoice(OwnerVoice)
    /// An accepted request: ask for the cloud transcript of its audio. Never waited for; when it
    /// comes it reaches the request's task as "also heard as".
    case transcribe(SecondWords)
    case trace(String, [String: JSONValue])
    case schedule(PipelineTimer, ms: Int)
    case cancelTimer(PipelineTimer)

    /// How the Listener carries an action out (final plan 4.4): three lanes, so a decision for
    /// new speech never waits behind a task starting, and a stop waits behind neither.
    public enum Path: Sendable, Equatable {
        /// At once, in order with the other immediate actions: what shows, times, listens or
        /// freezes, and the stop itself.
        case immediate
        /// Deciding: the screen check and the Gate, one at a time, in the order heard. What an
        /// answer brings (the Gate's decision) is worked out within the work that asked.
        case decide
        /// The session: starting a task, handing it a directive, taking one back. In order, one
        /// at a time; a task that takes long to start holds only this lane.
        case session
    }

    public var path: Path {
        switch self {
        case .perform(.control(.stop, _)):
            // A stop never waits behind work; what was said before it is dropped by the pipeline (`stoppedAt`).
            .immediate
        case .route, .act, .screen, .askGate, .trace:
            .decide
        case .perform, .heardSoFar, .withdrawHeard, .moveSpeech, .listeningCancelled:
            .session
        case .showWords, .hideWords, .keepWords, .brief, .notice, .logUser, .clearError, .showHUD, .refreshMicrophone, .ensureMicrophone, .setMuted,
             .flushEar, .takeSnapshot, .stopReply, .duckReply, .speakerCheckStarted, .speakerHeard, .utteranceEnded, .learnVoice,
             .connectEarly, .prewarm, .warmGate, .refreshVocabulary, .transcribe, .softStop, .resumeAfterStop, .schedule, .cancelTimer,
             .verdict, .ownerVoice:
            .immediate
        }
    }
}

/// The listening pipeline's state and decisions.
public struct ListeningPipeline: Sendable {
    public private(set) var turns: TurnTracker

    /// The talk key is held: push-to-talk (in any mode).
    public private(set) var keyHeld = false
    /// A setup window that asks you to speak is open (DECISIONS: setup capture). The microphone
    /// stays on and no speech is taken: no words shown, no Gate, no task started, no stop, no
    /// answer. Speech already under way when it opened is dropped, with what was started
    /// on it, and so is the speech still under way when it closes.
    public private(set) var settingUp = false
    /// Setup closed while speech may still be under way: what is heard is dropped until speech
    /// starts afresh (the Ear sends no new start for speech that goes on).
    private var awaitingFreshSpeech = false
    /// Speech segments up to this one were heard before setup began and are dropped wherever
    /// they are (the screen check, the Gate, the session's answer).
    private var abandonedThrough: UtteranceID?
    private var keyDownAt: MonoInstant?
    /// A press released whose last words may still be on the way; its words still count as
    /// talk-key speech until they arrive.
    public private(set) var draining: Int?
    private var drainMinPassed = false
    private var pressCount = 0
    /// Words heard in this press that have not come as a finished piece yet.
    private var pendingWords = ""
    private var pressParts: [SegmentedUtterance] = []
    private var keyReleasedAt: MonoInstant?
    private var pressTurn: TurnID?
    /// Words are on screen.
    public private(set) var showingWords = false
    /// Words of the speech in progress have been heard.
    private var heardWords = false
    /// The speech a task was started on at a pause (`heardSoFar`), with the words it was given
    /// and the stretch of speech they came from, until the speech is decided.
    private var startedOn: (turn: TurnID, words: String, speech: Int)?
    /// What was heard of the speech in progress, and of utterances not yet traced, by id: the
    /// `utterance` trace's counts and times (realtime plan 4.4).
    private var hearing = HeardStats()
    private var heardStats: [UtteranceID: HeardStats] = [:]
    /// "Stop" heard in the speech in progress (X2), until the speech ends.
    private var stopHeard: StopHeard?
    /// The user's last stop: the end of a committed stop word's audio, or the moment of the Stop
    /// key or button. The one rule for what a stop overtakes: speech that ended before it and is
    /// decided (or carried out) only after it is dropped, whatever it asked (a task, a change, an
    /// answer), because the stop came after it.
    private var stoppedAt: MonoInstant?
    /// The microphone hears a voice now, anyone's. Only the microphone's own voice events change
    /// it: not an utterance that ends, which can come late, after the voice went on.
    private var voiceActive = false {
        didSet { if voiceActive, !oldValue { voiceRead = nil } }
    }
    /// The newest reading of the voice heard now. It stays with a voice that goes on past the
    /// end of an utterance, and goes when a voice starts.
    private var voiceRead: SpeakerMatch?
    /// What the session was last told of the owner's voice (`ownerVoice`), and when it was last
    /// told of words. Nil: it waits for nothing.
    private var toldVoice: OwnerVoice?
    private var toldWordsAt: MonoInstant?
    /// The event in hand brought words, or decided words that are no request for a task.
    private var broughtWords = false
    private var wordsSettled = false
    /// How often at most the session is told that words keep coming.
    static let wordsToldEverySeconds = 1.0
    /// Fasty spoke at some moment of the hands-free speech in progress, and the microphone hears
    /// over it: what echo removal left of Fasty's own voice may be among the words. Such speech
    /// never skips the Gate's question as "engaged" (SMART_DESIGN_PLAN 5.8).
    private var overFasty = false

    /// A stop heard while speaking: its turn, when the stop word's audio ended (on the clock),
    /// when the session was frozen, and whether the stop was committed.
    private struct StopHeard: Sendable {
        var turn: TurnID?
        var wordEndedAt: MonoInstant
        var frozenAt: MonoInstant
        var committed = false
    }

    /// How long the stop word must be followed by quiet before the stop is committed.
    public static let stopQuietMs = 250

    public init() {
        turns = TurnTracker()
    }

    /// A task was started on the words of speech still being heard or decided.
    public var startedWhileSpeaking: Bool { startedOn != nil }
    /// The session is frozen on a stop heard while speaking, not yet committed (for tests and the bench).
    public var softStopped: Bool { stopHeard.map { !$0.committed } ?? false }

    // MARK: Events

    public mutating func handle(_ event: PipelineEvent, _ c: ListeningContext) -> [PipelineAction] {
        var c = c
        // Whose voice the speech in progress is: the pipeline's own record of its newest reading,
        // so a reading and the pause right after it are never out of step.
        if let v = hearing.voice { c.speaker = v.match }
        let out = handleEvent(event, c) + ownerVoice(c)
        // A task started on the words follows speech that left its turn, before the actions
        // that settle it.
        let moves = turns.takeMoves()
        for m in moves where startedOn?.turn == m.from && (startedOn?.speech ?? 0) >= m.fromSpeech { startedOn?.turn = m.to }
        return moves.isEmpty ? out : moves.map { .moveSpeech($0) } + out
    }

    /// What the session is told of the owner's voice after this event (THIRD_RUN_PLAN B, L2):
    /// only what changed. A voice that was not read yet counts as his until a reading says it is
    /// another's; over the Mac's own unfiltered sound only his matched voice does, since there
    /// the sound itself is heard as a voice. Speech that can become no request (during
    /// setup, Fasty's own voice unremoved, muted) is nothing to wait for.
    private mutating func ownerVoice(_ c: ListeningContext) -> [PipelineAction] {
        defer {
            broughtWords = false
            wordsSettled = false
        }
        let pressing = keyHeld || draining != nil
        // The reading of the speech in progress, never of speech before it.
        let voice = hearing.voice?.match ?? voiceRead
        let sure = pressing || voice == .me
        let his = sure || voice != .other && !c.unfilteredMedia
        let listening = pressing || c.handsFree && !c.muted
        let counts = his && listening && !settingUp && !c.deafWhileSpeaking && c.hasSession && c.systemPaused == nil
        func told(_ v: OwnerVoice) -> [PipelineAction] {
            toldVoice = v == .over ? nil : v
            return [.ownerVoice(v)]
        }
        guard counts else { return toldVoice == nil ? [] : told(.over) }
        var out: [PipelineAction] = []
        if voiceActive {
            if toldVoice != .speaking(sure: sure) { out += told(.speaking(sure: sure)) }
        } else if case .speaking = toldVoice {
            out += told(.quiet)
        }
        if broughtWords, toldVoice != nil, toldWordsAt.map({ seconds(from: $0, to: c.now) >= Self.wordsToldEverySeconds }) ?? true {
            toldWordsAt = c.now
            out.append(.ownerVoice(.words))
        }
        // Its words are decided, and none are still being heard or decided: nothing more comes.
        if wordsSettled, !voiceActive, toldVoice == .quiet, hearing.startedAt == nil, !turns.deciding { out += told(.over) }
        return out
    }

    private mutating func handleEvent(_ event: PipelineEvent, _ c: ListeningContext) -> [PipelineAction] {
        if let dropped = droppedForSetup(event, c) { return dropped }
        switch event {
        case .speechStarted, .keyDown:
            overFasty = false
        default: break
        }
        switch event {
        case .speechStarted, .partial, .voiceEnded, .segment, .speaker:
            if !keyHeld, c.fastySpeaking, c.hearsWhileSpeaking { overFasty = true }
        default: break
        }
        switch event {
        case .keyDown: return keyDown(c)
        case .keyUp: return keyUp(c)
        case .speechStarted: return speechStarted(c)
        case .partial(let p): return partial(p, c)
        case .voiceEnded(let text): return voiceEnded(text, c)
        case .voiceActivity(let on):
            voiceActive = on
            return []
        case .segment(let s, let at): return segment(s, voiceEndedAt: at, c)
        case .speaker(let m, let final): return speaker(m, final: final, c)
        case .screened(let check, let media, let otherApp, let running): return screened(check, media: media, otherApp: otherApp, taskRunning: running, c)
        case .decided(let r, let d, let g, let routedAt, let decidedAt): return decided(r, d, g, routedAt: routedAt, decidedAt: decidedAt, c)
        case .outcome(let a, let o): return outcome(a, o, c)
        case .typed(let text, let clicked, let snapshot):
            turns.open()
            let uid = turns.add(text, at: c.now)
            let u = Utterance(text: text, source: clicked ? .clicked : .typed, at: c.now, snapshot: snapshot, turn: turns.current?.id)
            return route(u, id: uid, c)
        case .timer(let t): return timer(t, c)
        case .userStopped:
            stoppedAt = max(stoppedAt ?? c.now, c.now)
            return handle(.cancelPending, c)
        case .cancelPending:
            // A stop by key or click, mute or lock: the session's own stop or pause ends a freeze.
            return dropStop(resume: false) + withdrawStarted()
        case .microphoneStopped:
            voiceActive = false
            // Speech still being heard will never be decided: it ends here (its segment never
            // comes). Speech already routed (a press, after which hold-to-talk stops the
            // microphone) still is decided, and a press still held ends at its release.
            let unfinished = hearing.startedAt != nil || heardWords
            return dropStop(resume: true) + (unfinished ? withdrawStarted() + endSpeechInProgress() : []) + hideWords()
        case .setupCapture(let on):
            guard on != settingUp else { return [] }
            settingUp = on
            if on { return beginSetup(c) }
            awaitingFreshSpeech = true
            return [.trace("setup.capture", ["event": "end"])]
        }
    }

    // MARK: Setup capture

    /// While a setup window asks you to speak, and until speech starts afresh after it closes,
    /// speech events go nowhere; answers for speech heard before it opened are dropped. Nil: the
    /// event is handled as usual.
    private mutating func droppedForSetup(_ event: PipelineEvent, _ c: ListeningContext) -> [PipelineAction]? {
        switch event {
        case .keyDown, .keyUp:
            guard settingUp else {
                awaitingFreshSpeech = false
                return nil
            }
            return []
        case .speechStarted:
            guard settingUp else {
                awaitingFreshSpeech = false
                return nil
            }
            return []
        case .partial, .voiceEnded, .voiceActivity, .segment, .speaker:
            return settingUp || awaitingFreshSpeech ? [] : nil
        case .screened(let check, _, _, _):
            return abandoned(check.id, check.utterance) ? dropAbandoned(check.id, c) : nil
        case .decided(let r, _, _, _, let at):
            return abandoned(r.id, r.utterance) ? dropAbandoned(r.id, c, at: at) : nil
        case .outcome(let a, _):
            return abandoned(a.route.id, a.route.utterance) ? dropAbandoned(a.route.id, c) : nil
        default:
            return nil
        }
    }

    /// Speech heard before setup began (typed and clicked lines go on).
    private func abandoned(_ id: UtteranceID, _ u: Utterance) -> Bool {
        guard let last = abandonedThrough, u.source == .handsFree || u.source == .pushToTalk else { return false }
        return id.value <= last.value
    }

    private mutating func dropAbandoned(_ id: UtteranceID, _ c: ListeningContext, at: MonoInstant? = nil) -> [PipelineAction] {
        turns.decided(id, joined: false, accepted: false, endsTurn: true, at: at ?? c.now)
        wordsSettled = true
        heardStats[id] = nil
        return [ignoreTrace("setup")]
    }

    /// Setup began: everything started on speech is let go. The speech in progress ends, a
    /// press, a stop heard and a task started on the words all go, and segments still on their
    /// way are dropped when they come back (`abandonedThrough`).
    private mutating func beginSetup(_ c: ListeningContext) -> [PipelineAction] {
        var out = withdrawStarted() + dropStop(resume: true)
        if keyHeld || keyDownAt != nil || draining != nil {
            keyHeld = false
            keyDownAt = nil
            draining = nil
            pressParts = []
            pendingWords = ""
            pressTurn = nil
            out.append(.cancelTimer(.pushToTalkHold))
        }
        out += endSpeechInProgress()
        voiceActive = false
        turns.abandon()
        abandonedThrough = turns.lastUtterance
        return out + hideWords() + [.trace("setup.capture", ["event": "begin"])]
    }

    /// The speech being heard ends without a segment: its voice check and its counts.
    private mutating func endSpeechInProgress() -> [PipelineAction] {
        heardWords = false
        hearing = HeardStats()
        wordsSettled = true
        overFasty = false
        return [.utteranceEnded]
    }

    // MARK: The talk key

    /// ⌥Space down. Hold-to-talk: listen while held. Hands-free: a tap mutes or unmutes; holding
    /// it 300 ms or more is push-to-talk.
    private mutating func keyDown(_ c: ListeningContext) -> [PipelineAction] {
        var out: [PipelineAction] = [.stopReply]
        // A new press while the last one drains: the last one goes now, with what it has.
        if draining != nil {
            draining = nil
            out += finishPress(c)
        }
        keyDownAt = c.now
        if c.handsFree {
            out.append(.schedule(.pushToTalkHold, ms: 300))
        } else {
            out += beginPress(c)
        }
        return out
    }

    private mutating func keyUp(_ c: ListeningContext) -> [PipelineAction] {
        var out: [PipelineAction] = [.cancelTimer(.pushToTalkHold)]
        let heldFor = keyDownAt.map { seconds(from: $0, to: c.now) } ?? 0
        keyDownAt = nil
        if c.handsFree, heldFor < 0.3, !keyHeld {
            let muting = !c.muted
            return out + [.setMuted(muting), .notice(muting ? "Microphone off. Tap ⌥Space to listen again." : "Listening again."), .refreshMicrophone]
        }
        guard keyHeld else { return out }
        keyHeld = false
        keyReleasedAt = c.now
        pressCount += 1
        draining = pressCount
        drainMinPassed = false
        out.append(.flushEar)
        // Released on the last syllable: wait for that last piece (up to 1.5 s), then send.
        // With nothing pending, send almost at once.
        out.append(.schedule(.drainCheck(press: pressCount), ms: 150))
        out.append(.schedule(.drainLimit(press: pressCount), ms: pendingWords.isEmpty ? 250 : 1500))
        return out
    }

    private mutating func beginPress(_ c: ListeningContext) -> [PipelineAction] {
        if let reason = c.systemPaused { return [.notice("Fasty is paused because \(reason).")] }
        guard c.voicePermitted else { return [.notice("Voice needs Microphone and Speech Recognition. You can type with ⌥⇧Space.")] }
        guard c.hasSession else { return [] }
        keyHeld = true
        pressParts = []
        pendingWords = ""
        // A press is a turn of its own: speech after it doesn't continue the hands-free speech before.
        pressTurn = turns.open()
        heardWords = false
        hearing = HeardStats(startedAt: c.now)
        showingWords = true
        return [.takeSnapshot, .showWords(""), .prewarm, .ensureMicrophone]
    }

    private mutating func finishPress(_ c: ListeningContext) -> [PipelineAction] {
        let parts = pressParts
        pressParts = []
        pendingWords = ""
        heardWords = false
        let text = parts.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var out = hideWords()
        // Back to what the setting and mute say: a press while muted doesn't leave the mic on.
        if !keyHeld { out.append(.refreshMicrophone) }
        guard !text.isEmpty else {
            hearing = HeardStats()
            wordsSettled = true
            return out + dropStop(resume: true) + withdrawStarted() + [.listeningCancelled]
        }
        if pressTurn == nil || turns.current?.id != pressTurn { pressTurn = turns.open() }
        // The press became another turn: the task started on its words is not this request's.
        if let started = startedOn, started.turn != pressTurn { out += withdrawStarted() }
        let (stop, absorbed) = settleStop(text, c)
        out += stop
        let uid = turns.add(text, at: c.now)
        hearing.catchUpMs = (parts.last?.catchUp ?? 0) * 1000
        hearing.results = parts.last?.results
        keepStats(uid)
        // The press's audio is one piece: a second transcription can be asked for it by number.
        let audio = parts.count == 1 ? parts.first.flatMap { $0.audio == 0 ? nil : $0.audio } : nil
        let u = Utterance(text: text, source: .pushToTalk, at: keyReleasedAt ?? c.now, audioStart: parts.first?.start, audioEnd: parts.last?.end,
                          audio: audio, snapshot: c.snapshot, turn: pressTurn)
        pressTurn = nil
        // Holding the key is surely the user: the voice profile learns from it.
        if c.hasVoiceProfile { out.append(.learnVoice(minSeconds: 0)) }
        if absorbed { return out + stopTaken(u, id: uid, c) }
        return out + route(u, id: uid, c)
    }

    // MARK: Ear events

    private mutating func speechStarted(_ c: ListeningContext) -> [PipelineAction] {
        voiceActive = true
        var out: [PipelineAction] = []
        // Fasty's own voice, without echo removal, is not the user.
        if c.fastySpeaking {
            if !c.hearsWhileSpeaking { return [] }
            // With a voice profile: wait for the speaker check; another voice only lowers the reply.
            out.append(c.hasVoiceProfile ? .duckReply(true) : .stopReply)
        }
        // A press's pieces are one turn.
        guard !keyHeld else { return out }
        out.append(.speakerCheckStarted)
        // Speech while a released press drains still belongs to that press.
        if draining == nil {
            turns.speechStarted(at: c.now)
            heardWords = false
            hearing = HeardStats(startedAt: c.now)
        }
        // Hands-free prepares while the user speaks, as the talk key does on key down
        // (SMART_DESIGN_PLAN 5.12): the connection, the prompt's cache and a first look, so the
        // request that follows starts with nothing left to set up. Nothing is shown or sent on.
        let listening = c.handsFree && c.hasSession && !c.muted && c.systemPaused == nil
        let prepare: [PipelineAction] = listening ? [.prewarm] : []
        // The Gate's question comes at the first pause: its call is made ready now. Not for
        // speech that can reach no Gate (Fasty's own voice unremoved, the Mac's unfiltered sound).
        let gate: [PipelineAction] = listening && c.hasGateModel && !c.deafWhileSpeaking && !c.unfilteredMedia ? [.warmGate] : []
        return out + [.takeSnapshot, .refreshVocabulary, .connectEarly] + prepare + gate
    }

    private mutating func partial(_ p: Partial, _ c: ListeningContext) -> [PipelineAction] {
        if c.deafWhileSpeaking { return [] }
        hearing.heard(p.text, at: c.now)
        heardWords = true
        broughtWords = true
        var out = stopWhileSpeaking(p, c)
        let pressing = keyHeld || draining != nil
        if pressing {
            pendingWords = p.text
            out += show((pressParts.map(\.text) + [p.text]).joined(separator: " "))
        } else if showingWords || c.handsFree && c.noGate && !overFasty {
            // Hands-free words show live only inside the engaged window (final plan 6); outside
            // it nothing of unresolved speech shows before the Gate's yes.
            out += show(p.text)
        }
        return out
    }

    /// The words the Gate will be asked about when this speech ends, as far as heard: a press's
    /// pieces, or this speech's words, under the speech's turn. Also the turn's words so far.
    private func speechSoFar(_ text: String, pressing: Bool, _ c: ListeningContext) -> (request: RouteRequest, turnWords: String) {
        var words = text
        let turnWords: String
        if pressing {
            words = (pressParts.map(\.text) + [text]).filter { !$0.isEmpty }.joined(separator: " ")
            turnWords = words
        } else {
            turnWords = [turns.current?.heardText ?? "", text].filter { !$0.isEmpty }.joined(separator: " ")
        }
        var u = Utterance(text: words, source: pressing ? .pushToTalk : .handsFree, at: c.now, snapshot: c.snapshot,
                          turn: pressing ? pressTurn : turns.current?.id)
        u.overFasty = !pressing && overFasty
        // The newest reading of the voice goes with the words it was made on.
        if !pressing { u.speaker = hearing.voice?.match }
        // No utterance id: nothing is routed.
        return (RouteRequest(id: UtteranceID(0), utterance: u, turnBefore: pressing ? "" : turns.wordsBefore(nil)), turnWords)
    }

    /// The pause (SMART_DESIGN_PLAN 5.12, SECOND_RUN_PLAN 3.E): the voice stopped and the
    /// recogniser has the words so far. The pause is the moment to ask, not the end of the
    /// request: whether more is coming is the task model's to say. With the talk key, or
    /// hands-free inside the engaged window, the task model starts on the words with no Gate call.
    /// The judge is asked there too, beside the task model (THIRD_RUN_PLAN B).
    /// Otherwise the Gate's one question starts now on the turn so far, at every pause, unless the
    /// voice is clearly someone else's: a voice not matched yet is asked about too, so the answer
    /// is on its way when the speech ends. Only starting the task beside the question needs the
    /// user's matched voice with nobody else talking (decision D7): then the task model starts
    /// with any words, unseen until the Gate's yes. Another person's voice or the Mac's own
    /// sound reaches nothing. What was prepared when the speech started is refreshed here for a
    /// voice that may start a task, so the first look is at most one pause old.
    private mutating func voiceEnded(_ text: String, _ c: ListeningContext) -> [PipelineAction] {
        let pressing = keyHeld || draining != nil
        guard pressing || c.handsFree else { return [] }
        let so = speechSoFar(text, pressing: pressing, c)
        if pressing { return startOnWords(so.request, confirmed: true, c) }
        guard c.hasSession, !c.muted, !c.deafWhileSpeaking, !c.unfilteredMedia else { return [] }
        // In a call, or while another app listens, what is said is for someone else: none of it
        // leaves the Mac. The talk key always reaches Fasty.
        guard !c.inCall, !c.otherAppRecording else { return [] }
        hearing.pauses += 1
        if hearing.voiceAtPause == nil { hearing.voiceAtPause = c.speaker }
        let voice = c.speakerToActOn
        guard voice != .other else { return [] }
        if c.noGate, !overFasty {
            // Inside the engaged window the words are his and for Fasty: the task model starts
            // on them at once. The judge is asked beside it, at this pause as at every other
            // (THIRD_RUN_PLAN B): whether the thought is finished and what it is to the work in
            // hand. Nothing waits for its answer.
            let judge: [PipelineAction] = c.hasGateModel ? [.askGate(so.request)] : []
            return [.prewarm] + judge + startOnWords(so.request, confirmed: true, c)
        }
        guard c.hasGateModel, so.turnWords.split(separator: " ").count >= 2 else { return [] }
        // The screen is prepared ahead only for the owner's matched voice, or before any voice is set up.
        var out: [PipelineAction] = voice == .me || !c.hasVoiceProfile ? [.prewarm] : []
        out.append(.askGate(so.request))
        if voice == .me, !c.conversation { out += startOnWords(so.request, confirmed: false, c) }
        return out
    }

    /// The task model starts on everything said in the turn so far, whatever the words: no test
    /// of the words decides it (SMART_DESIGN_PLAN 5.12; the verb list and the three-word rule are
    /// gone). Once per turn; more words at a later pause go to the same task as a change. Not
    /// while a press drains (its release decides it within moments) and not after a "stop" in
    /// the words.
    private mutating func startOnWords(_ r: RouteRequest, confirmed: Bool, _ c: ListeningContext) -> [PipelineAction] {
        let pressing = r.utterance.source == .pushToTalk
        guard !pressing || keyHeld, let turn = r.utterance.turn, c.hasSession, c.systemPaused == nil, stopHeard == nil else { return [] }
        // A part said after a pause is the task's words; the whole turn goes with it.
        let words = r.utterance.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        if let s = startedOn, s.turn != turn || Words.normalized(s.words) == Words.normalized(words) { return [] }
        startedOn = (turn, words, turns.speech)
        var e = EarlyContext()
        e.pushToTalk = pressing
        e.actWhileSpeaking = c.actWhileSpeaking && !c.muted
        e.hasVoiceProfile = c.hasVoiceProfile
        if !pressing {
            e.speaker = c.speaker
            e.engaged = c.engaged
            e.conversation = c.conversation
            e.unfilteredMedia = c.unfilteredMedia
        }
        // Until the Gate says yes the task has no rights to speak of; its yes sets them.
        let task = TaskRequest(text: words, authority: confirmed ? .strong : .weak, source: .voice, snapshot: r.utterance.snapshot,
                               spokenAt: c.now, turn: turn, turnText: r.turnBefore.isEmpty ? nil : r.turnText(with: words))
        return [.heardSoFar(HeardSoFar(request: task, context: e, speech: turns.speech, confirmed: confirmed))]
    }

    /// The press a task was started on will not become that task.
    private mutating func withdrawStarted() -> [PipelineAction] {
        guard let s = startedOn else { return [] }
        startedOn = nil
        return [.withdrawHeard(s.turn)]
    }

    private mutating func segment(_ s: SegmentedUtterance, voiceEndedAt: MonoInstant, _ c: ListeningContext) -> [PipelineAction] {
        if keyHeld || keyDownAt != nil || draining != nil {
            pressParts.append(s)
            pendingWords = ""
            if draining != nil, drainMinPassed {
                draining = nil
                return finishPress(c)
            }
            return []
        }
        heardWords = false
        let (stop, absorbed) = settleStop(s.text, c)
        if c.deafWhileSpeaking { return stop + withdrawStarted() }
        var u = Utterance(text: s.text, source: .handsFree, at: voiceEndedAt, audioStart: s.start, audioEnd: s.end,
                          audio: s.audio == 0 ? nil : s.audio,
                          snapshot: c.snapshot, turn: turns.current?.id)
        u.overFasty = overFasty
        // The voice reading of this speech stays with it (SECOND_RUN_PLAN 3.E): its decision and
        // its trace come after the next speech has begun and reset the live reading.
        u.speaker = hearing.voice?.match
        overFasty = false
        let uid = turns.add(s.text, at: c.now)
        hearing.catchUpMs = s.catchUp * 1000
        hearing.results = s.results
        keepStats(uid)
        if absorbed { return stop + [.duckReply(false), .utteranceEnded] + stopTaken(u, id: uid, c) }
        return stop + [.duckReply(false), .utteranceEnded, .screen(SegmentCheck(id: uid, utterance: u))]
    }

    private mutating func speaker(_ reading: SpeakerReading, final: Bool, _ c: ListeningContext) -> [PipelineAction] {
        guard !keyHeld else { return [] }
        let m = reading.match
        if hearing.firstVerdict == nil, let started = hearing.startedAt {
            hearing.firstVerdict = (seconds(from: started, to: c.now) * 1000, m)
        }
        if hearing.firstMatch == nil, m == .me { hearing.firstMatch = (hearing.startedAt.map { seconds(from: $0, to: c.now) * 1000 }, reading.voiceSeconds) }
        hearing.voice = reading
        hearing.readings += 1
        voiceRead = m
        var out: [PipelineAction] = []
        // His voice over a spoken reply ends the reply.
        if c.fastySpeaking, m != .other { out.append(.stopReply) }
        out.append(.speakerHeard(m, final: final))
        // Another person's voice: nothing of it shows, and a task started on its words goes.
        if m == .other { out += hideWords() + withdrawStarted() }
        return out
    }

    // MARK: Hands-free segments

    private func ignoreTrace(_ rule: String) -> PipelineAction {
        .trace("utterance", ["source": .string("handsFree"), "kind": .string("ignore"), "rule": .string(rule)])
    }

    private mutating func screened(_ check: SegmentCheck, media: Bool, otherApp: String?, taskRunning: Bool, _ c: ListeningContext) -> [PipelineAction] {
        // The Mac's own sound, speech dictated into the app in front, or another app has the
        // microphone: nothing happens, and nothing of it leaves the Mac.
        if let why = media ? "media" : otherApp ?? (check.utterance.source == .handsFree && (c.inCall || c.otherAppRecording) ? "in a call" : nil) {
            wordsSettled = true
            heardStats[check.id] = nil
            turns.decided(check.id, joined: false, accepted: false, endsTurn: true, at: c.now)
            return [ignoreTrace(why)] + (startedOn?.turn == check.utterance.turn ? withdrawStarted() : []) + hideWords()
        }
        let u = check.utterance
        var out: [PipelineAction] = []
        // The profile learns from hands-free speech only when it is surely the user.
        if c.hasVoiceProfile, (u.speaker ?? c.speaker) == .me, !c.playingThroughSpeakers, !c.otherVoiceRecently, !c.inCall {
            out.append(.learnVoice(minSeconds: 2))
        }
        return out + route(u, id: check.id, c)
    }

    // MARK: Routing

    private func route(_ u: Utterance, id: UtteranceID, _ c: ListeningContext) -> [PipelineAction] {
        [.route(RouteRequest(id: id, utterance: u, turnBefore: u.source == .handsFree ? turns.wordsBefore(id) : ""))]
    }

    /// The voice check's answer for an utterance, discounted while unfiltered Mac sound plays:
    /// the reading stamped on it when it was heard, or (lines that never had one) the live one.
    public static func voice(of u: Utterance, _ c: ListeningContext) -> SpeakerMatch {
        (u.speaker ?? c.speaker).trusted(macSoundPlaying: c.playingThroughSpeakers, macSoundRemoved: c.tellsMediaApart)
    }

    /// The Gate's view of the session and the room for this request.
    public static func gateContext(for r: RouteRequest, session s: SessionFacts, _ c: ListeningContext) -> GateContext {
        let u = r.utterance
        var g = GateContext(mode: u.source == .handsFree ? c.mode : .pushToTalk,
                            acting: s.actedRecently || [.acting, .settling].contains(s.appState),
                            taskRunning: s.taskRunning || s.appState.isBusy && s.appState != .listening,
                            speaking: c.fastySpeaking, openQuestion: s.openQuestion, tasks: s.tasks,
                            frontApp: u.snapshot?.app, windowTitle: u.snapshot?.windowTitle,
                            audioRisk: u.source == .handsFree && c.audioRisky || u.source == .pushToTalk && c.otherAppRecording)
        if u.source == .handsFree {
            // Who is speaking, and whether the user is talking with someone: another voice in
            // the last 10 s, or a call.
            g.speaker = voice(of: u, c)
            g.conversation = c.conversation
            g.turnBefore = r.turnBefore
            g.overFasty = u.overFasty || c.fastySpeaking && c.hearsWhileSpeaking
        }
        g.dialogue = s.dialogue
        g.explanation = s.explanation
        return g
    }

    private mutating func decided(_ r: RouteRequest, _ d: GateDecision, _ g: GateContext, routedAt: MonoInstant, decidedAt: MonoInstant,
                                  _ c: ListeningContext) -> [PipelineAction] {
        let u = r.utterance
        // Only words for the task model go on to a task, which holds for them from there.
        if d.kind != .task { wordsSettled = true }
        if endedBeforeStop(u) {
            wordsSettled = true
            var route = r
            route.utterance.turn = turns.decided(r.id, joined: false, accepted: false, endsTurn: true, at: decidedAt) ?? u.turn
            heardStats[r.id] = nil
            // Only speech for Fasty is said to be dropped: speech the Gate ignored or couldn't
            // make out (someone else's, the TV's) is never put on screen.
            return droppedByStop(route.utterance, kind: d.kind.rawValue, tell: d.kind != .ignore && d.kind != .unclear, c)
        }
        let accepted = d.kind != .ignore && d.kind != .unclear
        // Speech taken soon after speech of the same turn stays in it: the turn's words are read
        // together. What it is to the work in hand is the task model's to say.
        let joined = accepted && (turns.segmentIndex(r.id) ?? 0) > 0
        var route = r
        route.utterance.turn = turns.decided(r.id, joined: joined, accepted: accepted, endsTurn: !accepted, at: decidedAt) ?? u.turn
        return atPauseTraces(route, d) + [utteranceTrace(route, d, g, routedAt: routedAt, decidedAt: decidedAt, c),
                                        .act(ActRequest(route: route, decision: d, context: g))]
    }

    /// `gate.atPause`: what became of the Gate call started at the pause, and the calls thrown
    /// away as `spend.atPause`. Counts only.
    private func atPauseTraces(_ r: RouteRequest, _ d: GateDecision) -> [PipelineAction] {
        guard let a = d.atPause else { return [] }
        var f: [String: JSONValue] = ["result": .string(a.hit ? "hit" : "miss"), "calls": .number(Double(a.calls)),
                                      "ageMs": a.ageMs.map(JSONValue.number) ?? .null]
        if let t = r.utterance.turn { f["turn"] = .number(Double(t.value)) }
        var out: [PipelineAction] = [.trace("gate.atPause", f)]
        if a.wasted > 0 {
            var w: [String: JSONValue] = ["source": "gate", "gateCalls": .number(Double(a.wasted))]
            if let t = r.utterance.turn { w["turn"] = .number(Double(t.value)) }
            out.append(.trace("spend.atPause", w))
        }
        return out
    }

    /// Counters for every decision; the words only when "Keep what I say in traces" is on.
    private mutating func utteranceTrace(_ r: RouteRequest, _ d: GateDecision, _ g: GateContext, routedAt: MonoInstant, decidedAt: MonoInstant,
                                         _ c: ListeningContext) -> PipelineAction {
        let u = r.utterance
        let stats = heardStats.removeValue(forKey: r.id)
        var f: [String: JSONValue] = stats?.traceFields ?? [:]
        // The start of the voice, in seconds before its end (final plan 8, step 0).
        if let started = stats?.startedAt { f["voiceStartedBefore"] = .number(max(0, (seconds(from: started, to: u.at) * 1000).rounded() / 1000)) }
        // The voice check behind the decision (never the audio), and whether the Mac's own sound
        // was playing into the microphone, so a dropped line can be explained.
        if u.source == .handsFree {
            // This utterance's own reading, kept with it by its id: the live reading belongs to
            // whatever speech is going on now.
            let reading = stats?.voice
            f["voiceScore"] = reading?.score.map { .number((Double($0) * 1000).rounded() / 1000) } ?? .null
            f["voiceSeconds"] = reading.map { .number(($0.voiceSeconds * 100).rounded() / 100) } ?? .null
            f["voice"] = .string((u.speaker ?? c.speaker).rawValue)
            // The verdict the decision used, and whether a voice was learned at all: how often
            // the owner is "unsure".
            f["voiceActedOn"] = .string(Self.voice(of: u, c).rawValue)
            f["voiceProfile"] = .bool(c.hasVoiceProfile)
            f["macSound"] = .bool(c.playingThroughSpeakers)
            f["macSoundRemoved"] = .bool(c.tellsMediaApart)
        }
        // Speech that was not for Fasty (another person, a video, a remark) is never written
        // down, whatever the setting (final plan 4.5).
        if c.speechInTraces, d.kind != .ignore {
            f["text"] = .string(u.text)
        }
        if let t = u.turn { f["turn"] = .number(Double(t.value)) }
        f["uid"] = .number(Double(r.id.value))
        let ms = { (a: MonoInstant, b: MonoInstant) in JSONValue.number(max(0, (seconds(from: a, to: b) * 1000).rounded() / 1000)) }
        return .trace("utterance", f.merging([
            "source": .string(u.source.rawValue), "kind": .string(d.kind.rawValue), "for": .string(d.forFasty.rawValue),
            "rule": .string(d.rule), "authority": .string(d.authority.rawValue), "mode": .string(g.mode.rawValue),
            "words": .number(Double(u.text.split(separator: " ").count)),
            "joined": .bool(!r.turnBefore.isEmpty), "model": .string(c.gateModel),
            // Timing of the microphone path, never the words: how long the speech was, and how far
            // behind the microphone this decision is.
            "speechSeconds": .number(max(0, (u.audioEnd ?? 0) - (u.audioStart ?? 0))),
            "behindSeconds": .number(u.audioEnd.map { max(0, c.audioNow - $0) } ?? 0),
            // From the end of the voice: speech judged finished, and decided (the Gate's model
            // step included). Held-to-talk and typed lines start at release.
            "endedAfter": ms(u.at, routedAt),
            "decidedAfter": ms(u.at, decidedAt),
            // The Gate's own time (its start is `endedAfter`).
            "gateMs": .number(max(0, (seconds(from: routedAt, to: decidedAt) * 1000).rounded())),
        ]) { a, _ in a })
    }

    // MARK: Acting on a decision

    /// What speech gets at the daily spending ceiling, in place of "Didn't catch that".
    public static func dailyLimitLine(_ dollars: Double) -> String {
        String(format: "Today's spending reached the daily limit of $%.2f. Raise it in Settings, or go on tomorrow.", dollars)
    }

    private mutating func outcome(_ a: ActRequest, _ o: GateOutcome, _ c: ListeningContext) -> [PipelineAction] {
        let d = a.decision
        let u = a.route.utterance
        // A stop came after this speech while it was being decided: it is not done.
        if endedBeforeStop(u) {
            if case .muteMicrophone = o {} else {
                var directive = false
                if case .directive = o { directive = true }
                return droppedByStop(u, kind: d.kind.rawValue, tell: directive, c)
            }
        }
        // The speech a task was started on is decided now. A request closes its sentence in the
        // session (`perform`): for a task started beside the Gate this is the Gate's yes.
        // Anything else means it was not that request, and the task goes.
        var out: [PipelineAction] = []
        if let s = startedOn, s.turn == u.turn {
            if case .directive(.task) = o { startedOn = nil } else { out += withdrawStarted() }
        }
        switch o {
        case .ignored:
            return out + hideWords()
        case .notUnderstood(let t):
            // At the daily ceiling no model was asked: the words were heard, and the line says
            // why nothing happens.
            if let limit = c.dailyLimit {
                return out + hideWords() + [.brief(Self.dailyLimitLine(limit), seconds: 6)]
            }
            return out + hideWords() + [.brief("Didn't catch that: ‘\(ObservationRenderer.truncate(t, 40))’", seconds: 3)]
        case .muteMicrophone:
            return out + hideWords() + [.setMuted(true), .notice("Microphone off. Tap ⌥Space to listen again."), .refreshMicrophone]
        case .directive(let directive):
            if u.source == .typed || u.source == .clicked {
                out += hideWords()
            } else {
                // Decided as his, for Fasty: the words stay as the line of what he said. Speech
                // outside the engaged window shows only now, after the Gate's yes.
                if !showingWords { out += show(u.text) }
                out += hideWords(keep: true)
                out.append(.logUser(d.text))
            }
            if case .control(.stop, _) = directive {
                // Every stop overtakes what was said before it, whatever its source (typed too).
                stoppedAt = max(stoppedAt ?? u.at, u.at)
                out.append(.stopReply)
                if u.source != .typed, u.source != .clicked {
                    // From the end of the voice (or the key's release) to the stop handed over.
                    var f: [String: JSONValue] = ["from": .string(StopSource.utterance.rawValue), "softMs": .null, "resumed": .bool(false),
                                                  "commitMs": .number(max(0, (seconds(from: u.at, to: c.now) * 1000).rounded()))]
                    if let t = u.turn { f["turn"] = .number(Double(t.value)) }
                    out.append(.trace("stop", f))
                }
            }
            if case .task = directive { out.append(.clearError) }
            out.append(.showHUD)
            var directive = directive
            // The turn is the unit (SMART_DESIGN_PLAN 5.11): a part said after a pause carries
            // everything said in its turn, so it is never read alone.
            // Which words these are goes with them, whatever they are taken as: what follows them
            // (the judge's answer, a second transcript) names them by it.
            if case .answer(let text, let authority, let source, let heardAs, _, _, let turn) = directive {
                directive = .answer(text: text, authority: authority, source: source, heardAs: heardAs, verdictDue: d.verdictTicket != nil,
                                    piece: a.route.id, turn: turn)
            }
            if case .task(var r) = directive {
                r.piece = a.route.id
                directive = .task(r)
            }
            // Such a part also says so itself (SECOND_RUN_PLAN 3.E): "these words continue turn
            // N", so the session can hand them to that turn's task without asking where they go.
            if case .task(var r) = directive, !a.route.turnBefore.isEmpty {
                r.turnText = a.route.turnText(with: r.text)
                r.continues = u.turn
                directive = .task(r)
            }
            // The judge's answer is still on its way: the session is told it will follow, and
            // it is read from the Gate beside everything else.
            var late: [PipelineAction] = []
            if case .task(var r) = directive, let ticket = d.verdictTicket {
                r.verdictDue = true
                directive = .task(r)
                late = [.verdict(ticket: ticket, piece: a.route.id, turn: u.turn)]
            }
            // Words taken as the answer to Fasty's question on the default: the judge's
            // reading of them follows the same way.
            if case .answer = directive, let ticket = d.verdictTicket {
                late = [.verdict(ticket: ticket, piece: a.route.id, turn: u.turn)]
            }
            // A second transcript is asked for: the request says so, and the task it goes to
            // takes no step that needs the whole turn until it comes (`Session.turnHolds`).
            let second = secondWords(directive, u, piece: a.route.id, c)
            if second != nil, case .task(var r) = directive {
                r.transcriptDue = true
                directive = .task(r)
            }
            out.append(.perform(directive))
            out += late
            if let second { out.append(.transcribe(second)) }
            return out
        }
    }

    /// Every accepted request gets a cloud transcript of its audio (SMART_DESIGN_PLAN 5.11), asked
    /// for after the Gate's yes and never waited for. "Accepted" also means the audio is the
    /// user's alone: the talk key, or hands-free in his matched voice with no call in progress,
    /// no other voice in the last seconds and none of the Mac's own sound in it. One piece of
    /// audio, named by its number; only when the setting is on.
    private func secondWords(_ directive: Directive, _ u: Utterance, piece: UtteranceID, _ c: ListeningContext) -> SecondWords? {
        guard case .task(let r) = directive, c.secondTranscript, let audio = u.audio, !c.inCall, !c.otherAppRecording else { return nil }
        switch u.source {
        case .pushToTalk: break
        case .handsFree:
            guard c.hasVoiceProfile, Self.voice(of: u, c) == .me, !c.otherVoiceRecently, !c.playingThroughSpeakers else { return nil }
        default: return nil
        }
        return SecondWords(words: r.text, audio: audio, piece: piece, turn: u.turn)
    }

    // MARK: Timers

    private mutating func timer(_ t: PipelineTimer, _ c: ListeningContext) -> [PipelineAction] {
        switch t {
        case .pushToTalkHold:
            guard keyDownAt != nil, !keyHeld else { return [] }
            return beginPress(c)
        case .drainCheck(let press):
            guard draining == press else { return [] }
            drainMinPassed = true
            guard pendingWords.isEmpty else { return [] }
            draining = nil
            return finishPress(c)
        case .drainLimit(let press):
            guard draining == press else { return [] }
            draining = nil
            return finishPress(c)
        case .stopCommit:
            guard let s = stopHeard, !s.committed else { return [] }
            // Voice goes on but no new words have come yet: look again shortly. New words
            // resume (the partial path); the end of the speech settles it (the segment).
            if voiceActive { return [.schedule(.stopCommit, ms: 50)] }
            return commitStop(c)
        }
    }

    // MARK: Stop while speaking (X2)

    /// "Stop" at the end of the words so far freezes the session at once; the stop is committed
    /// when the word is followed by ~250 ms of quiet, and words that follow ("stop the music",
    /// "stop by the bank") resume it. Timed from the end of the stop word's audio.
    private mutating func stopWhileSpeaking(_ p: Partial, _ c: ListeningContext) -> [PipelineAction] {
        let isStop = stopHeardNow(p.text, pressing: keyHeld || draining != nil, c)
        if let s = stopHeard {
            // Committed: the rest of this speech is settled at its end. Still "stop" (or
            // "stop stop"): nothing changes. Other words now: they made it something else.
            if s.committed || isStop { return [] }
            return resumeStop(c)
        }
        guard isStop else { return [] }
        let endedAt = p.wordEnds.last.map { c.now.advanced(by: .milliseconds(-Int((max(0, c.audioNow - $0) * 1000).rounded()))) } ?? c.now
        stopHeard = StopHeard(turn: (keyHeld || draining != nil) ? pressTurn : turns.current?.id, wordEndedAt: endedAt, frozenAt: c.now)
        // Nothing to stop (the talk key held while idle): a pause inside the press ("stop … by
        // the bank") is not the end of it. The end of the press settles it (`settleStop`).
        guard c.sessionBusy || c.fastySpeaking else { return [] }
        let quietSoFar = Int((seconds(from: endedAt, to: c.now) * 1000).rounded())
        return [.softStop, .schedule(.stopCommit, ms: max(0, Self.stopQuietMs - quietSoFar))]
    }

    /// Whether the words so far end in a stop that would stop Fasty: there is something to stop
    /// (a task, Fasty speaking) or the talk key is held, and `ControlWords` says it is a stop
    /// here, not the Mac's own sound, speech another app takes, or another voice while nothing
    /// runs.
    private func stopHeardNow(_ text: String, pressing: Bool, _ c: ListeningContext) -> Bool {
        let busy = c.sessionBusy || c.fastySpeaking
        guard busy || pressing else { return false }
        // The talk key is the user's.
        let context = ControlWords.Context(speaker: pressing ? .me : c.speakerToActOn, busy: busy,
                                           media: !pressing && c.playingThroughSpeakers && !c.tellsMediaApart,
                                           otherApp: !pressing && c.otherAppRecording)
        return ControlWords.classify(text, tail: true, context: context) == .stop
    }

    /// The stop word was followed by quiet: the session's stop (abort, cancel, hold the list).
    private mutating func commitStop(_ c: ListeningContext) -> [PipelineAction] {
        guard var s = stopHeard, !s.committed else { return [] }
        s.committed = true
        stopHeard = s
        stoppedAt = max(stoppedAt ?? s.wordEndedAt, s.wordEndedAt)
        return [.cancelTimer(.stopCommit), .stopReply, stopTrace(s, committedAt: c.now), .showHUD,
                .perform(.control(.stop, source: .voice))]
    }

    /// More words followed the stop: the session goes on, and the speech is decided as usual.
    private mutating func resumeStop(_ c: ListeningContext) -> [PipelineAction] {
        guard let s = stopHeard, !s.committed else { return [] }
        stopHeard = nil
        return [.cancelTimer(.stopCommit), .resumeAfterStop, stopTrace(s, committedAt: nil)]
    }

    /// The speech ended (or the press was released): a stop still waiting is committed when the
    /// words end in it, or resumed when they don't. Returns the actions and whether the speech
    /// was the stop, which is then not routed to the Gate again. A committed stop followed by
    /// more words in the same speech stays committed; the words go to the Gate as usual.
    private mutating func settleStop(_ text: String, _ c: ListeningContext) -> ([PipelineAction], absorbed: Bool) {
        guard let s = stopHeard else { return ([], false) }
        let ends = ControlWords.endsInStop(text)
        if s.committed {
            stopHeard = nil
            return ([], ends)
        }
        let out = ends ? commitStop(c) : resumeStop(c)
        stopHeard = nil
        return (out, ends)
    }

    /// The speech will not finish (the microphone stopped, a press came to nothing) or listening
    /// was cut: the stop heard is forgotten. `resume`: the session goes on; otherwise whatever
    /// cut listening (a stop by key or click, mute, lock) settles the session itself, and a
    /// freeze nothing settles ends on its own after a few seconds.
    private mutating func dropStop(resume: Bool) -> [PipelineAction] {
        guard let s = stopHeard else { return [] }
        stopHeard = nil
        guard !s.committed else { return [] }
        return [.cancelTimer(.stopCommit)] + (resume ? [.resumeAfterStop] : [])
    }

    /// `stop` (realtime plan 4.4): stop word end → frozen, → committed (nil: resumed).
    private func stopTrace(_ s: StopHeard, committedAt: MonoInstant?) -> PipelineAction {
        let ms = { (a: MonoInstant, b: MonoInstant) in JSONValue.number(max(0, (seconds(from: a, to: b) * 1000).rounded())) }
        var f: [String: JSONValue] = ["from": .string(StopSource.partial.rawValue), "softMs": ms(s.wordEndedAt, s.frozenAt),
                                      "commitMs": committedAt.map { ms(s.wordEndedAt, $0) } ?? .null, "resumed": .bool(committedAt == nil)]
        if let t = s.turn { f["turn"] = .number(Double(t.value)) }
        return .trace("stop", f)
    }

    /// The speech whose stop was committed while it was said: decided as that stop, not asked
    /// of the Gate again. It ends the turn like a stop decided at the end does.
    private mutating func stopTaken(_ u: Utterance, id: UtteranceID, _ c: ListeningContext) -> [PipelineAction] {
        let turn = turns.decided(id, joined: false, accepted: true, at: c.now) ?? u.turn
        var f: [String: JSONValue] = heardStats.removeValue(forKey: id)?.traceFields ?? [:]
        f.merge(["source": .string(u.source.rawValue), "kind": .string(GateKind.control.rawValue), "rule": .string("stop while speaking"),
                 "uid": .number(Double(id.value)), "words": .number(Double(u.text.split(separator: " ").count))]) { a, _ in a }
        if let t = turn { f["turn"] = .number(Double(t.value)) }
        if c.speechInTraces { f["text"] = .string(u.text) }
        return hideWords() + withdrawStarted() + [.logUser(u.text), .trace("utterance", f)]
    }

    // MARK: Pieces

    /// The stats of the speech just heard go with its utterance until it is traced.
    private mutating func keepStats(_ uid: UtteranceID) {
        heardStats[uid] = hearing
        hearing = HeardStats()
        // Utterances no decision reached (the microphone stopped) are not kept for ever.
        if heardStats.count > 32 { heardStats = heardStats.filter { $0.key.value + 32 >= uid.value } }
    }

    /// Whether the speech ended before the user's last stop (`stoppedAt`).
    private func endedBeforeStop(_ u: Utterance) -> Bool {
        guard let stop = stoppedAt else { return false }
        return u.at < stop
    }

    /// Speech the stop overtook: nothing of it is carried out, and the user is told what was
    /// dropped when it was a request (`tell`).
    /// Traced as counts and enums.
    private mutating func droppedByStop(_ u: Utterance, kind: String, tell: Bool, _ c: ListeningContext) -> [PipelineAction] {
        var f: [String: JSONValue] = ["kind": .string(kind), "source": .string(u.source.rawValue)]
        if let t = u.turn { f["turn"] = .number(Double(t.value)) }
        return (startedOn?.turn == u.turn ? withdrawStarted() : []) + hideWords()
            + (tell ? [.brief("Stopped. Also dropped: ‘\(ObservationRenderer.truncate(u.text, 40))’", seconds: 3)] : [])
            + [.trace("stop.dropped", f)]
    }

    private mutating func show(_ text: String) -> [PipelineAction] {
        showingWords = true
        return [.showWords(text)]
    }

    private mutating func hideWords(keep: Bool = false) -> [PipelineAction] {
        guard showingWords else { return [] }
        showingWords = false
        return [keep ? .keepWords : .hideWords]
    }

    // MARK: State the Listener shows

    /// The listening state the icon shows. `running`: the microphone is on.
    public func voiceState(_ c: ListeningContext) -> VoiceState {
        // Setting up: the microphone is on for the setup window, not for requests.
        if settingUp || c.muted || c.systemPaused != nil || c.handsFree && !c.micRunning { return .notListening }
        if !c.handsFree { return .listening }
        if c.inUtterance, c.speaker == .other { return .ignoring }
        return showingWords ? .hearingYou : .listening
    }

    /// What the microphone should do.
    public struct MicrophonePlan: Sendable, Equatable {
        /// Overheard speech is forgotten and pending work dropped (muted, locked, asleep).
        public var forget: Bool
        public var handsFreeOn: Bool
        public var start: Bool
        public var stop: Bool
    }

    public func microphone(_ c: ListeningContext) -> MicrophonePlan {
        let alwaysOn = c.handsFree && !c.muted
        let allowed = c.systemPaused == nil && c.hasSession && c.voicePermitted
        let want = allowed && (alwaysOn || keyHeld || settingUp)
        return MicrophonePlan(forget: c.muted || c.systemPaused != nil, handsFreeOn: alwaysOn, start: want && !c.micRunning,
                              stop: !want && c.micRunning && !keyHeld)
    }
}

/// What was heard of one utterance, for its `utterance` trace (realtime plan 4.4): counts and
/// times, never words.
struct HeardStats: Sendable {
    var startedAt: MonoInstant?
    /// Partials received, and how many changed words already shown (not just added words).
    var partials = 0
    var revisions = 0
    private var lastText = ""
    /// The voice check's first answer, and how long after the speech started.
    var firstVerdict: (ms: Double, verdict: SpeakerMatch)?
    /// The newest reading of the voice (the final one once the speech has ended), how many
    /// there were, and the first that matched the owner: after how long, on how much voice.
    var voice: SpeakerReading?
    var readings = 0
    var firstMatch: (ms: Double?, voiceSeconds: Double)?
    /// Pauses heard in the speech, and the voice check's answer at the first of them: whether
    /// the fast start could be used.
    var pauses = 0
    var voiceAtPause: SpeakerMatch?
    var catchUpMs: Double = 0
    /// When the recogniser's results came, on the audio's own clock.
    var results: RecogniserTiming?

    init(startedAt: MonoInstant? = nil) {
        self.startedAt = startedAt
    }

    /// When the first words came.
    var firstPartialAt: MonoInstant?

    mutating func heard(_ text: String, at: MonoInstant) {
        if firstPartialAt == nil { firstPartialAt = at }
        partials += 1
        if !lastText.isEmpty, !text.hasPrefix(lastText) { revisions += 1 }
        lastText = text
    }

    var traceFields: [String: JSONValue] {
        var f: [String: JSONValue] = ["partials": .number(Double(partials)), "revisions": .number(Double(revisions)),
                                      "catchUpMs": .number(catchUpMs.rounded())]
        // From the start of the voice to the first words (final plan 8, step 0).
        if let s = startedAt, let p = firstPartialAt { f["firstPartialMs"] = .number((seconds(from: s, to: p) * 1000).rounded()) }
        if let r = results {
            f["recogniserResults"] = .number(Double(r.count))
            f["recogniserWithWords"] = .number(Double(r.withWords))
            f["recogniserFirstMs"] = r.firstWords.map { .number(($0 * 1000).rounded()) } ?? .null
            f["recogniserGapMs"] = .number((r.longestGap * 1000).rounded())
        }
        f["firstSpeakerVerdictMs"] = firstVerdict.map { .number($0.ms.rounded()) } ?? .null
        f["firstSpeakerVerdict"] = firstVerdict.map { .string($0.verdict.rawValue) } ?? .null
        f["voiceReadings"] = .number(Double(readings))
        f["firstMatchMs"] = firstMatch?.ms.map { .number($0.rounded()) } ?? .null
        f["firstMatchVoiceSeconds"] = firstMatch.map { .number(($0.voiceSeconds * 100).rounded() / 100) } ?? .null
        f["pauses"] = .number(Double(pauses))
        f["voiceAtPause"] = voiceAtPause.map { .string($0.rawValue) } ?? .null
        return f
    }
}
