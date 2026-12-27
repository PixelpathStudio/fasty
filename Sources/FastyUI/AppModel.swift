import FastyCore
import FastyPlatform
import Foundation
import Combine

/// How Fasty listens for spoken instructions (docs/LISTENING_REDESIGN.md 3.6).
public enum ListeningMode: String, Codable, Sendable, CaseIterable {
    /// Hold ⌥Space while speaking; release to send.
    case holdToTalk
    /// Just talk: the microphone stays on, and Fasty acts on requests in your voice and ignores
    /// everything else. No name. ⌥Space mutes; holding it is push-to-talk.
    case handsFree

    public var alwaysOn: Bool { self != .holdToTalk }

    /// Older versions saved "open" and "smart" (and a name-only "handsFree"): all are just talk now.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == "holdToTalk" ? .holdToTalk : .handsFree
    }
}

extension ListeningMode {
    /// The choices offered in Settings, the default first.
    public static let offered: [ListeningMode] = [.handsFree, .holdToTalk]

    public var title: String {
        switch self {
        case .holdToTalk: "Hold ⌥Space while speaking"
        case .handsFree: "Just talk"
        }
    }

    public var explanation: String {
        switch self {
        case .holdToTalk:
            "Hold ⌥Space, speak, and release to send. The microphone is on only while you hold the key."
        case .handsFree:
            "Talk normally, no name needed. Fasty acts on requests in your voice and ignores other voices, the Mac's own sound, and you talking with people. Speech is recognised on this Mac; the words of lines in your voice go to OpenAI to tell what you want. Tap ⌥Space to mute."
        }
    }
}

/// Where Fasty appears on screen (docs/BRAND_PLAN.md §5).
public enum IslandPlacement: String, Codable, Sendable, CaseIterable {
    /// Under the notch (or the middle of the menu bar).
    case automatic
    /// From an earlier version; the same as `automatic` now.
    case notch
    case topRight
    case bottomCenter
    /// Wherever the user drags it; snaps to six spots, remembered per display.
    case dragged

    /// The choices offered in Settings (`notch` is the same as `automatic`).
    public static let choices: [IslandPlacement] = [.automatic, .topRight, .bottomCenter, .dragged]

    public var title: String {
        switch self {
        case .automatic: "Top centre, under the notch"
        case .notch: "Top centre, under the notch"
        case .topRight: "Top right"
        case .bottomCenter: "Bottom centre"
        case .dragged: "Where I drag it"
        }
    }
}

/// User settings, stored in UserDefaults as JSON. Never contains the API key.
public struct AppSettings: Codable, Sendable, Equatable {
    public var speed: ActuationSpeed = .balanced
    public var fastTier = false
    public var useJudge = true
    public var streamedExecution = true
    public var customInstructions = ""
    public var blockedBundleIDs: [String] = SessionConfig.defaultBlocklist.sorted()
    /// Sites Fasty never acts on (plan 9.6).
    public var blockedHosts: [String] = SessionConfig.defaultBlockedHosts.sorted()
    /// Decision D12: when an R2 confirmation's countdown runs out, approve instead of declining.
    public var approveOnTimeout = false
    /// Plan 5.7: read answers and questions aloud with the system voice. Off by default.
    public var speakReplies = false
    /// The most Fasty may spend in a day (SMART_DESIGN_PLAN 5.14, decision D8): the one hard stop
    /// on spending. At it, running tasks end as incomplete and say so.
    public var dailySpendCeiling = SpendBook.defaultCeiling
    public var traceRetentionDays = 7
    public var recordFramesInTrace = false
    public var useWebSocket = true
    public var model = "gpt-6.1-terra"
    public var showOnboardingAtLaunch = true
    public var listeningMode: ListeningMode = .handsFree
    /// Whether sends, deletes and payments wait for a click (plan 9.4) or just run. Someone new
    /// to Fasty is asked, and can turn that off in setup (RELEASE_PLAN, decision B).
    public var confirmations: ConfirmationPolicy = .ask
    /// Where Fasty appears on screen.
    public var islandPlacement: IslandPlacement = .automatic
    /// Accepted speech text is kept in local traces. A first-run choice, off unless chosen
    /// (realtime plan decision 6.10); a setting saved before that choice existed keeps its value.
    public var speechInTraces = false
    /// Open apps and sites named at the start of a request while the rest is still being said.
    public var actWhileSpeaking = true
    /// Decision D4 / S7: the first model call of each task uses priority processing.
    public var priorityEveryStep = true
    /// Conversation plan 4.10: hear the user while Fasty speaks (echo cancellation). Off by default.
    public var hearWhileSpeaking = false
    /// Fasty's icon stays on screen (under the notch, or top centre) whenever Fasty is ready,
    /// not only when it has something to say.
    public var alwaysShowFasty = true
    /// Dictated words ("reply saying…") are checked against a second, cloud transcript of the
    /// same audio before they are typed (review gap G). Sends that audio to OpenAI.
    public var secondTranscript = true
    /// Facts you tell Fasty ("Milan is Milan Kovac") are kept and used in later tasks
    /// (memory layer 4).
    public var rememberFacts = true
    /// Fasty learns from what you do: the steps of requests that worked are shown to the model
    /// as a hint the next time a similar request comes. Nothing is replayed. On this Mac only.
    public var learnFromUse = true

    // Smart listening (docs/VOICE_PLAN.md).
    /// The judge's model (D3).
    public var judgeModel = "gpt-realtime-2.1-mini"
    /// Use the headset's microphone even when it only plays (it degrades its sound) (plan 5.1).
    public var useHeadsetMic = false
    /// Tell speech from media playing on this Mac using the system audio (needs System Audio Recording).
    public var tellMediaApart = true
    /// Look once a day whether a newer version is published. GitHub is asked for the project's
    /// latest release; nothing about you or this Mac is sent.
    public var tellNewVersions = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case speed, fastTier, useJudge, streamedExecution, customInstructions, blockedBundleIDs, blockedHosts
        case approveOnTimeout, speakReplies, dailySpendCeiling, traceRetentionDays, recordFramesInTrace, useWebSocket
        case model, showOnboardingAtLaunch, listeningMode, confirmations, islandPlacement
        case speechInTraces, actWhileSpeaking, priorityEveryStep, hearWhileSpeaking, alwaysShowFasty
        case judgeModel, useHeadsetMic
        case tellMediaApart, secondTranscript, rememberFacts
        case learnFromUse, tellNewVersions
    }

    /// Settings saved by an older version lack newer keys; each missing key keeps its default
    /// instead of discarding everything the user set.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func load<T: Decodable>(_ key: CodingKeys, _ into: inout T) {
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { into = v }
        }
        load(.speed, &speed)
        load(.fastTier, &fastTier)
        load(.useJudge, &useJudge)
        load(.streamedExecution, &streamedExecution)
        load(.customInstructions, &customInstructions)
        load(.blockedBundleIDs, &blockedBundleIDs)
        load(.blockedHosts, &blockedHosts)
        load(.approveOnTimeout, &approveOnTimeout)
        load(.speakReplies, &speakReplies)
        load(.dailySpendCeiling, &dailySpendCeiling)
        load(.traceRetentionDays, &traceRetentionDays)
        load(.recordFramesInTrace, &recordFramesInTrace)
        load(.useWebSocket, &useWebSocket)
        load(.model, &model)
        load(.showOnboardingAtLaunch, &showOnboardingAtLaunch)
        load(.listeningMode, &listeningMode)
        load(.confirmations, &confirmations)
        load(.islandPlacement, &islandPlacement)
        // Saved before the first-run choice: those settings kept speech in traces (the old default).
        speechInTraces = (try? c.decodeIfPresent(Bool.self, forKey: .speechInTraces)) ?? true
        load(.actWhileSpeaking, &actWhileSpeaking)
        load(.priorityEveryStep, &priorityEveryStep)
        load(.hearWhileSpeaking, &hearWhileSpeaking)
        load(.alwaysShowFasty, &alwaysShowFasty)
        load(.secondTranscript, &secondTranscript)
        load(.rememberFacts, &rememberFacts)
        load(.learnFromUse, &learnFromUse)
        load(.judgeModel, &judgeModel)
        load(.useHeadsetMic, &useHeadsetMic)
        load(.tellMediaApart, &tellMediaApart)
        load(.tellNewVersions, &tellNewVersions)
        if islandPlacement == .notch { islandPlacement = .automatic }
    }

    /// The `realtime.*` switches an older build kept in the user defaults are gone (D48): nothing
    /// reads them, so they are removed once.
    static func removeRealtimeFlags(_ defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("realtime.") {
            defaults.removeObject(forKey: key)
        }
    }

    static let key = "dev.fasty.settings.v1"

    /// Set once Fasty stopped asking for permission (the user decided this on 2026-12-19).
    static let neverAsksKey = "noPermissionQuestionsV1"
    /// Set once the Mac's own sound is taken out of the microphone by default (review of 22 Dec:
    /// with it off, a video on the speakers could start tasks).
    static let mediaApartKey = "mediaApartV1"

    /// The settings the app runs with, read and nothing written: what a saved file from before
    /// one of the one-time changes says there is changed as the app changes it. The bench reads
    /// the owner's settings this way.
    public static func saved(in defaults: UserDefaults) -> AppSettings {
        // Nothing saved: someone new, with the defaults as they are now.
        guard var s = defaults.data(forKey: key).flatMap({ try? JSONDecoder().decode(AppSettings.self, from: $0) }) else { return AppSettings() }
        if !defaults.bool(forKey: neverAsksKey) { s.confirmations = .never }
        if !defaults.bool(forKey: mediaApartKey) { s.tellMediaApart = true }
        return s
    }

    /// The app's own load at launch: the one-time changes are marked as made.
    public static func load(_ defaults: UserDefaults = .standard) -> AppSettings {
        let s = saved(in: defaults)
        defaults.set(true, forKey: neverAsksKey)
        defaults.set(true, forKey: mediaApartKey)
        removeRealtimeFlags(defaults)
        return s
    }

    public func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    public func sessionConfig() -> SessionConfig {
        var c = SessionConfig()
        c.speed = speed
        c.useJudge = useJudge
        c.streamedExecution = streamedExecution
        c.blockedBundleIDs = Set(blockedBundleIDs)
        c.blockedHosts = Set(blockedHosts.map { $0.lowercased() })
        c.approveOnTimeout = approveOnTimeout
        // So the HUD can show a downgrade from the tier asked for (plan 4.2, 11).
        c.requestedServiceTier = fastTier ? "fast" : nil
        c.confirmations = confirmations
        c.priorityEveryStep = priorityEveryStep
        c.rememberFacts = rememberFacts
        c.learnFromUse = learnFromUse
        c.speechInTraces = speechInTraces
        return c
    }
}

/// A question from Fasty, with answers the user can pick.
public struct PendingQuestion: Equatable, Sendable {
    public var text: String
    public var options: [String]
    public init(text: String, options: [String]) { self.text = text; self.options = options }
}

/// A long answer shown in the reading panel.
public struct OpenAnswer: Equatable, Sendable {
    public var task: UUID
    /// What was asked for: the panel's title.
    public var title: String
    public var text: String
    public init(task: UUID, title: String, text: String) {
        self.task = task
        self.title = title
        self.text = text
    }
}

/// One line in the HUD's activity list.
/// The line in the island's bubble.
public struct IslandLine: Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        /// What you are saying (live) or just said.
        case user
        /// What Fasty is doing.
        case thought
        /// A question for you, with answers to click.
        case question
        /// Fasty's answer.
        case reply
        /// Something is explained on the stage; clicking closes it.
        case stage
        case done
        case notice
        case problem
        /// Something in Fasty's setup needs you (permissions); clicking opens setup.
        case setup
        /// Just talk is on with no voice profile; clicking opens voice setup.
        case voiceSetup
        /// What happened on screen, as a chip: "Safari ready", "Switched to Chrome" (realtime X1).
        case outcome(OutcomeLine.Tone)
    }
    public var kind: Kind
    public var text: String
    public var options: [String]

    public init(_ kind: Kind, _ text: String, options: [String] = []) {
        self.kind = kind
        self.text = text
        self.options = options
    }
}

public struct ActivityLine: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable { case user, say, answer, question, notice, error, lastTask }
    public let id = UUID()
    public var kind: Kind
    public var text: String
}

/// A prominent message at the top of the HUD (plan 10.3, 11).

/// Shared UI state, updated from session events on the main actor.
@MainActor
public final class AppModel: ObservableObject {
    @Published public var state: SessionState = .idle
    @Published public var stateMessage: String?
    @Published public var mode: OperatingMode = .unavailable
    @Published public var spend: Double = 0
    /// Everything spent today, every kind of call, against the daily ceiling.
    @Published public var spentToday: Double = 0
    /// A newer published version, once GitHub named one.
    @Published public var newVersion: NewVersion?
    /// Tier reported with the latest spend update.
    @Published public var tier: String?
    /// Tier requested and tier the API actually used (plan 11: a downgrade is shown).
    @Published public var requestedTier: String?
    @Published public var usedTier: String?
    /// Progress of the running task: steps and elapsed seconds, with the time it was reported
    /// so the HUD can keep the clock running between updates.
    @Published public var steps: Int?
    @Published public var elapsedSeconds: Double?
    @Published public var progressReportedAt: Date?
    @Published public var transcript = "" {
        didSet {
            guard transcript != oldValue, !transcript.isEmpty else { return }
            userSpokeAt = Date()
            if oldValue.isEmpty, !listening { wordsBeganAt = Date() }
            // You are speaking again: the words kept from last time give way.
            said = nil
            saidTimer.cancel()
        }
    }
    /// What you last said to Fasty, kept beside Fasty's line until you speak again or 20 s pass
    /// (final plan 6, R8). Only your own decided words: other people's and media speech is
    /// cleared at once and never kept.
    @Published public private(set) var said: String?
    public static let saidStaysFor: Double = 20
    /// No network: the panel's status line says so.
    @Published public var offline = false
    @Published public var listening = false {
        didSet {
            guard listening, !oldValue else { return }
            userSpokeAt = Date()
            wordsBeganAt = Date()
        }
    }
    /// When the words being heard now (or heard last) began.
    private var wordsBeganAt = Date.distantPast
    /// The one line under the icon shows whichever is newer: your live words, or what Fasty says.
    var userSpokeAt = Date.distantPast
    var fastySaidAt = Date.distantPast
    /// Hands-free mode is on and the microphone is not muted.
    @Published public var handsFreeOn = false
    @Published public var activity: [ActivityLine] = []
    @Published public var settings: AppSettings
    @Published public var apiKeyDescription: String?
    @Published public var permissions: [PermissionKind: PermissionState] = [:]
    /// Health problems besides missing permissions (input monitor not running, secure input).
    @Published public var healthIssues: [String] = []
    /// Permissions macOS reports as granted but that fail when used (plan 10.3, signature change).
    @Published public var grantMismatches: [PermissionKind] = []
    /// Set while the screen is locked, the user switched accounts or the Mac sleeps (plan 10.4).
    @Published public var systemPauseReason: String?
    /// A health event worth showing until it clears, e.g. the screen capture stream stopping.
    @Published public var healthNotice: String?
    /// The most recent error from the session; cleared when a new task starts.
    @Published public var lastError: String? {
        didSet { if let e = lastError, e != oldValue { remember(.problem, e) } }
    }
    /// Something is explained on the stage now.
    @Published public private(set) var stageShown = false
    @Published public var hotkeyFailures: [Hotkey] = []
    /// What the quick test found so far, one result a line of its card.
    @Published public var selfTest: [SelfTestResult] = []
    @Published public var selfTestRunning = false
    /// The quick test's practice card, and where its controls are.
    @Published public var practice = Practice()
    public let practiceSpots = PracticeSpots()
    /// A question from Fasty waiting for the user's answer (shown as a card in the HUD).
    @Published public var pendingQuestion: PendingQuestion? {
        didSet {
            if let q = pendingQuestion, q != oldValue {
                remember(.question, q.text)
                fastySaidAt = Date()
            }
        }
    }
    @Published public var traceMessage: String?
    /// What Fasty is about to do ("click · Send"); the bubble says "Clicking Send" when Fasty has no thought to show.
    @Published public var currentStep: String?
    /// A task just finished well: Fasty shows its done mood for a few seconds.
    @Published public var justFinished = false
    private var doneReset: Task<Void, Never>?
    /// Fasty's speaking sparks, fed by the reply speaker.
    public var speech = SpeechActivity()
    /// Fasty's latest thought while it works (its `say` lines): shown in the island's bubble.
    @Published public var thought: String?
    /// Fasty's answer, shown in the bubble long enough to read it.
    @Published public var reply: String? {
        didSet {
            if reply == nil { replyTimer.cancel() } else if reply != oldValue {
                fastySaidAt = Date()
                repliedAt = Date()
            }
            holdClocks()
        }
    }
    private var repliedAt = Date.distantPast
    /// A short line for a moment: "Next: …", "Got it: cc Ana", "Done: …", "Didn't catch that".
    @Published public var brief: String? {
        didSet { if brief != nil, brief != oldValue { fastySaidAt = Date() } }
    }
    /// When the line showing is what happened on screen ("Safari ready"), its kind: the island
    /// shows it as a chip. Nil for an ordinary line.
    @Published public private(set) var briefOutcome: OutcomeLine?
    /// A line kept until the session clears it.
    @Published public var heldBrief: String?
    /// The long answer open in the reading panel beside the task list (SMART_DESIGN_PLAN 5.8),
    /// or nil. It stays until it is dismissed or its task's row is cleared.
    @Published public private(set) var openAnswer: OpenAnswer?
    /// The task list, newest last (conversation plan 4.5).
    @Published public var taskList: [TaskSummary] = [] {
        // An answer whose task's row was cleared goes with it.
        didSet { if let a = openAnswer, !taskList.contains(where: { $0.id == a.task }) { openAnswer = nil } }
    }
    /// What Fasty remembers, for Settings.
    @Published public var memoryFacts: [RememberedFact] = []
    @Published public var memoryRoutines: [Routine] = []
    /// How Fasty listens right now, when it differs from the setting ("Name only: in a call").
    @Published public var listeningNote: String?
    /// Which of local recognition, the Gate and the second transcription are live (the panel's
    /// diagnostics line).
    @Published public var hearing = TaskPanel.Hearing()
    /// The listening state the icon shows (voice plan 4.2).
    @Published public var voiceState: VoiceState = .listening
    /// Whether a voice profile exists, and for which microphones (voice plan 5.3).
    @Published public var voiceProfiles: [String] = []
    /// Just talk is on and there's no voice profile this speaker model can use (plan review #A).
    @Published public var voiceSetupNeeded = false
    public static let voiceSetupText = "Set up your voice so only you can start things"
    /// Opens the voice enrolment window (set by the app).
    public var openEnrolment: () -> Void = {}
    /// The voice enrolment itself, for onboarding's voice step to run in place (set by the app).
    public var voiceEnroller: (() -> VoiceEnrolling)?

    // Actions provided by the app.
    public var submit: (String) -> Void = { _ in }
    /// A clicked answer chip.
    public var answer: (String) -> Void = { _ in }
    /// HUD microphone button: turn hands-free listening on, or mute and unmute it.
    public var toggleMicrophone: () -> Void = {}
    /// Hands-free is selected but muted.
    @Published public var microphoneMuted = false
    /// The live microphone, for the meter in Settings (its own object: it changes ten times a second).
    public let mic = MicMeter()
    public var stop: () -> Void = {}
    public var requestPermission: (PermissionKind) -> Void = { _ in }
    /// The permissions macOS was asked for once: it shows its question only the first time.
    @Published public var askedPermissions: Set<PermissionKind> = []
    public var openPermissionSettings: (PermissionKind) -> Void = { _ in }
    public var saveAPIKey: (String) -> Bool = { _ in false }
    public var deleteAPIKey: () -> Void = {}
    public var settingsChanged: (AppSettings) -> Void = { _ in }
    public var runSelfTest: () -> Void = {}
    public var resetMemory: () -> Void = {}
    public var deleteMemoryItem: (UUID) -> Void = { _ in }
    public var refreshMemory: () -> Void = {}
    public var openTraces: () -> Void = {}
    public var deleteAllTraces: () -> Void = {}
    public var closeStage: () -> Void = {}
    public var continueTask: () -> Void = {}
    /// Called when the typed-input field opens, so the app can warm the connection (plan 4.1).
    public var inputOpened: () -> Void = {}
    /// Opens permissions and setup (from the island's "Open setup").
    public var openSetup: () -> Void = {}

    public init(settings: AppSettings) {
        self.settings = settings
    }

    // MARK: Session events

    /// What a session event changes on screen. The one mapping: the app and the bench both draw
    /// from it, so what the bench finds on screen is what the owner would see. Sounds, windows and
    /// speech are the app's (`AppController.apply`).
    public func apply(_ e: SessionEvent) {
        switch e {
        case .state(let s, let msg):
            let previous = state
            state = s
            stateMessage = msg
            // A new instruction (spoken, typed or a clicked answer) answers a question no task
            // waits on; one that a task asks is over when that task says so (`update(tasks:)`):
            // another task's work does not answer it.
            if s == .planning || s == .listening, askingTask == nil { pendingQuestion = nil }
            if s == .planning, previous == .idle || previous == .listening || previous == .degraded {
                // A new task: clear the last task's error and start its clock.
                lastError = nil
                startTask()
                steps = 0
                elapsedSeconds = 0
                progressReportedAt = Date()
            }
            if s == .idle { currentStep = nil }
            if s == .degraded { log(.error, "Degraded: \(msg ?? "Fasty stopped acting.")") }
        case .progress(let n, let elapsed):
            steps = n
            elapsedSeconds = elapsed
            progressReportedAt = Date()
        case .serviceTier(let requested, let used):
            let wasDowngraded = tierDowngraded
            requestedTier = requested
            usedTier = used
            if tierDowngraded, !wasDowngraded {
                log(.notice, "Asked for the \(requested ?? "?") tier; the API used \(used ?? "?").")
            }
        case .say(let t):
            log(.say, t)
            thought = t
        case .answer(let t):
            // Shown already while the owner was speaking: it stays as it is.
            guard answerShown != t else { return answerShown = nil }
            answerShown = nil
            log(.answer, t)
            showReply(t)
        case .answerReady(let task, let text):
            apply(LongAnswer.isLong(text) ? .explanation(task: task, text: text) : .answer(text))
            answerShown = text
        case .question(let t, let options):
            log(.question, t)
            answeredQuestion = nil
            pendingQuestion = PendingQuestion(text: t, options: options)
        case .willAct(_, let verb, _): currentStep = verb
        case .spend(let d, let tier):
            spend = d
            self.tier = tier
        case .notice(let t): log(.notice, t)
        case .error(let t):
            log(.error, t)
            lastError = t
        case .modeChanged(let m): mode = m
        case .transcript(let t, _): transcript = t
        case .tasks(let list): update(tasks: list)
        case .brief(let b):
            // The answer itself says the task is done: "All done" after it says nothing.
            if b.hasPrefix(Self.allDone), replyIsAResult { return }
            showBrief(b)
        case .outcome(let o): showOutcome(o)
        case .softStop(let on): softStop(on)
        case .heldBrief(let b): heldBrief = b
        case .explanation(let task, let text):
            // Longer than the capsule holds: the whole answer opens in the reading panel beside
            // the task list, and the capsule keeps one line of it.
            guard answerShown != text else { return answerShown = nil }
            answerShown = nil
            let line = LongAnswer.summary(text)
            log(.answer, text)
            showReply(line)
            let t = taskList.first { $0.id == task }
            showAnswer(task: task, title: t?.brief?.goal ?? t?.title ?? line, text: text)
        case .stage(let v):
            guard stageShown != (v != nil) else { break }
            stageShown = v != nil
            // What it was collecting for has begun.
            if stageShown { thought = nil }
        case .stageLine(let l): log(.say, l)
        case .taskSummary, .memoryChanged: break
        }
    }

    /// The task whose question shows, and a question that was just answered with a click (its
    /// task still lists it until the answer reaches it).
    private var askingTask: UUID?
    private var answeredQuestion: String?
    /// The answer that was shown before its task ended (`answerReady`).
    private var answerShown: String?
    /// What ended since tasks last began to work: something done, something short of it.
    private var ended = (done: false, short: false)

    /// The answer showing is what a finished task of the list came to.
    private var replyIsAResult: Bool {
        (pendingReplies.last?.text ?? reply).map(isAResult) ?? false
    }

    /// The answer is what a finished task of the list came to, not a reply to what was just asked.
    private func isAResult(_ r: String) -> Bool {
        taskList.contains { t in
            t.status.isFinal && (t.result.map { $0 == r || LongAnswer.summary($0) == r } ?? false)
        }
    }

    /// The task list changed: the rows, the question a task waits on, and how work ended.
    func update(tasks list: [TaskSummary]) {
        let open = Set(taskList.filter { !$0.status.isFinal }.map(\.id))
        taskList = list
        // The question on screen is the one a task waits on now.
        if let t = list.first(where: { $0.asks != nil }), let q = t.asks {
            if q.text != answeredQuestion, pendingQuestion == nil || askingTask != nil && askingTask != t.id {
                pendingQuestion = PendingQuestion(text: q.text, options: q.options)
            }
            askingTask = t.id
        } else if askingTask != nil {
            askingTask = nil
            answeredQuestion = nil
            pendingQuestion = nil
        }
        // The done mood is for work that ended with nothing missing, all of it: a result with a
        // gap, one that was not met and a failure never look like "Done".
        let over = list.filter { open.contains($0.id) && $0.status.isFinal }
        for t in over where t.status != .cancelled {
            if t.status == .done, (t.gap ?? "").isEmpty { ended.done = true } else { ended.short = true }
        }
        if !over.isEmpty, !list.contains(where: { $0.status == .running }) {
            if ended.done, !ended.short, lastError == nil { markDone() } else { justFinished = false }
            ended = (false, false)
        }
    }

    /// An answer to the question on screen was clicked.
    func answerQuestion(_ a: String) {
        answeredQuestion = taskList.first { $0.id == askingTask }?.asks?.text
        pendingQuestion = nil
        newInstruction()
        answer(a)
    }

    /// A task ended without a problem: show the done mood, then go back to ready.
    public func markDone() {
        justFinished = true
        react(.done)
        doneReset?.cancel()
        doneReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.justFinished = false }
        }
    }

    /// Show Fasty's answer in the bubble, then let it go after time to read it (8 s plus about
    /// 12 characters a second, at most 30 s). Clicking the bubble dismisses it sooner; hovering
    /// the island pauses the clock.
    /// An answer never takes the place of one still being read (a question about the work is
    /// answered, and then the work ends): it waits its turn, as the short lines do. The one
    /// exception is a reply to what the owner just asked while an older result shows: the owner
    /// is waiting for it, so it comes first and the result comes back after it.
    public func showReply(_ text: String) {
        remember(.reply, text)
        if let r = reply, r != text, isAResult(r), !isAResult(text) {
            pendingReplies.insert((r, repliedAt), at: 0)
            displayReply(text, said: Date())
            return
        }
        if let r = reply, r != text {
            if pendingReplies.last?.text != text { pendingReplies.append((text, Date())) }
            if pendingReplies.count > Self.maxPendingBriefs { pendingReplies.removeFirst() }
            return
        }
        displayReply(text, said: Date())
    }

    /// Answers waiting for the one on screen to be read, with when each was said.
    public private(set) var pendingReplies: [(text: String, at: Date)] = []

    private func displayReply(_ text: String, said: Date) {
        reply = text
        // When it was said, not when its turn came; the same words said again are a new answer.
        repliedAt = said
        replyTimer.start(Self.readingTime(text, base: 8, max: 30), scale: messageTimeScale) { [weak self] in
            self?.dismissReply()
        }
    }

    /// The answer on screen was read, or clicked away: the next one comes up, or nothing.
    public func dismissReply() {
        replyTimer.cancel()
        guard !pendingReplies.isEmpty else {
            reply = nil
            return
        }
        let n = pendingReplies.removeFirst()
        displayReply(n.text, said: n.at)
    }

    /// The speech was decided as yours and for Fasty: the live words stop, and stay as the line
    /// of what you said.
    public func keepWords() {
        // An answer said before these words began is read, or no longer what is asked.
        pendingReplies.removeAll { $0.at < wordsBeganAt }
        if repliedAt < wordsBeganAt { dismissReply() }
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        listening = false
        transcript = ""
        guard !words.isEmpty else { return }
        said = words
        saidTimer.start(Self.saidStaysFor, scale: messageTimeScale) { [weak self] in self?.said = nil }
    }

    /// A line of yours that was typed or clicked: what Fasty said before it gives way.
    public func newInstruction() {
        pendingReplies = []
        reply = nil
    }

    /// The speech was not yours, or not for Fasty: its words go at once and are not kept.
    public func dropWords() {
        listening = false
        transcript = ""
    }

    /// How long a line stays: `base` seconds plus about 12 characters a second (a relaxed
    /// reading pace), capped at `max`.
    public nonisolated static func readingTime(_ text: String, base: Double, max cap: Double) -> Double {
        min(cap, base + Double(text.count) / 12)
    }

    /// A short line for a while (8 s at least; longer text gets reading time, up to 20 s).
    /// Lines queue instead of replacing each other (voice plan 4.1): each shows for its own
    /// reading time, then the next. The same line twice in a row is shown once.
    public func showBrief(_ text: String, seconds: Double? = nil) {
        // Every line of Fasty's stays at least 8 s (final plan 6).
        enqueueBrief(text, duration: seconds.map { max(Self.lineStaysAtLeast, $0 * 1.5) } ?? Self.readingTime(text, base: Self.lineStaysAtLeast, max: 20))
    }


    /// A long answer opens in the reading panel. `task`: the task it is the result of.
    public func showAnswer(task: UUID, title: String, text: String) {
        openAnswer = OpenAnswer(task: task, title: title, text: text)
    }

    /// The reading panel is closed. The answer stays on its task's row.
    public func dismissAnswer() { openAnswer = nil }

    /// The answer of a task in the list is opened again from its row.
    public func reopenAnswer(_ task: UUID) {
        guard let t = taskList.first(where: { $0.id == task }), let text = t.result else { return }
        showAnswer(task: task, title: t.brief?.goal ?? t.title, text: text)
    }

    /// What happened on screen (realtime X1): a chip in the island, in the same queue as the
    /// short lines, for a few seconds.
    public func showOutcome(_ o: OutcomeLine) {
        enqueueBrief(o.text, duration: Self.lineStaysAtLeast, outcome: o)
    }

    /// Fasty's lines stay at least this long; answers 8 to 30 s.
    public static let lineStaysAtLeast: Double = 8

    /// Lines waiting their turn after `brief`, with how long each stays.
    public private(set) var pendingBriefs: [(text: String, duration: Double, outcome: OutcomeLine?)] = []
    /// At most this many lines wait; older ones are dropped (they are in the history).
    static let maxPendingBriefs = 4

    func enqueueBrief(_ text: String, duration: Double, next: Bool = false, outcome: OutcomeLine? = nil) {
        if text == brief || pendingBriefs.last?.text == text { return }
        remember(outcome.map { .outcome($0.tone) } ?? .notice, text)
        if brief == nil {
            displayBrief(text, duration: duration, outcome: outcome)
            return
        }
        if next { pendingBriefs.insert((text, duration, outcome), at: 0) } else { pendingBriefs.append((text, duration, outcome)) }
        if pendingBriefs.count > Self.maxPendingBriefs { pendingBriefs.removeFirst(pendingBriefs.count - Self.maxPendingBriefs) }
    }

    private func displayBrief(_ text: String, duration: Double, outcome: OutcomeLine?) {
        briefOutcome = outcome
        brief = text
        // Fasty reacts as the chip shows, not when it was queued.
        if let r = outcome.flatMap({ FastyReaction(tone: $0.tone) }) { react(r) }
        briefTimer.start(duration, scale: messageTimeScale) { [weak self] in self?.advanceBrief() }
    }

    /// The current line's time is up: show the next one, or nothing.
    func advanceBrief() {
        briefTimer.cancel()
        if pendingBriefs.isEmpty {
            brief = nil
            briefOutcome = nil
        } else {
            let n = pendingBriefs.removeFirst()
            displayBrief(n.text, duration: n.duration, outcome: n.outcome)
        }
    }

    /// Dismiss the line showing now (a click); the next one comes up.
    public func dismissBrief() { advanceBrief() }

    /// Hovering the island holds every line where it is; leaving gives at least 2 s more.
    public func pauseMessages() {
        messagesPaused = true
        holdClocks()
    }
    public func resumeMessages() {
        messagesPaused = false
        holdClocks()
    }

    /// Whether the message clocks are held (the pointer is on the island).
    public private(set) var messagesPaused = false

    /// Each line's clock runs only while the line can be read: none under the pointer, and a
    /// short line's not while an answer stands in its place.
    private func holdClocks() {
        for t in [replyTimer, saidTimer] { if messagesPaused { t.pause() } else { t.resume(atLeast: 2) } }
        if messagesPaused || reply != nil { briefTimer.pause() } else { briefTimer.resume(atLeast: 2) }
    }
    /// Seconds the current line has left (message time), for tests.
    var briefTimeLeft: Double? { briefTimer.timeLeft }
    var briefClockRunning: Bool { briefTimer.running }
    var replyClockRunning: Bool { replyTimer.running }

    /// Multiplies every message time; tests make it small.
    var messageTimeScale: Double = 1
    private let briefTimer = LineTimer()
    private let replyTimer = LineTimer()
    private let saidTimer = LineTimer()
    /// Seconds your kept words have left (message time), for tests.
    var saidTimeLeft: Double? { saidTimer.timeLeft }

    // MARK: Motion (realtime X5)

    /// Fasty's reaction in progress, if any; cleared when it is over, so nothing redraws after.
    @Published public private(set) var reaction: ReactionBeat?
    private var reactionEnd: Task<Void, Never>?

    /// Fasty reacts: a dart for something ready, a glance back for a change, a hop when done.
    public func react(_ r: FastyReaction, at t: Date = Date()) {
        reaction = ReactionBeat(r, at: t)
        reactionEnd?.cancel()
        reactionEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(r.duration))
            guard !Task.isCancelled, let self, self.reaction?.at == t else { return }
            self.reaction = nil
        }
    }

    /// "Stop" was heard and Fasty is holding (realtime X2's soft freeze), not yet committed.
    @Published public private(set) var stopPending = false
    /// The working ring's clock, shared by the puck and the capsules.
    @Published public private(set) var ringClock = RingClock()

    /// The session's soft freeze (`SessionEvent.softStop`), its one source: on, Fasty and its rings
    /// hold still; off, the words went on, the stop was committed or the freeze ran out.
    public func softStop(_ on: Bool, at t: Date = Date()) {
        guard on != stopPending else { return }
        if on { ringClock.freeze(at: t) } else { ringClock.thaw(at: t) }
        stopPending = on
    }

    // MARK: The last lines (clicking the idle icon shows them, voice plan 4.1)

    public struct RecentLine: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var kind: IslandLine.Kind
        public var text: String
        public var time: Date
    }

    /// The last ten lines the capsule showed, oldest first (a click shows them).
    @Published public private(set) var recentLines: [RecentLine] = []

    /// Keep a line for the history under the icon. The app adds questions, problems and what
    /// you said; briefs and answers are added here.
    public func remember(_ kind: IslandLine.Kind, _ text: String, at time: Date = Date()) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, recentLines.last?.text != t else { return }
        recentLines.append(RecentLine(kind: kind, text: t, time: time))
        if recentLines.count > Self.recentLinesKept { recentLines.removeFirst(recentLines.count - Self.recentLinesKept) }
    }

    public static let recentLinesKept = 10

    // MARK: Voice enrolment

    /// What the microphone hears while you read the set-up passage (set by the app).
    @Published public var enrolment = EnrolmentMeter()
    /// The set-up card is open: the always-visible icon waits until it is done.
    @Published public var setupShowing = false

    // MARK: The icon's listening state (voice plan 4.2)

    /// What the always-visible icon shows: the app's `voiceState`, with the session's own
    /// states on top (working, muted, paused). Ignoring looks exactly like listening.
    public var iconState: VoiceState {
        if systemPauseReason != nil || settings.listeningMode.alwaysOn && microphoneMuted { return .notListening }
        if state.isBusy && state != .listening { return .working }
        if listening || state == .listening { return .hearingYou }
        switch voiceState {
        case .ignoring: return .listening
        default: return voiceState
        }
    }

    /// The icon's VoiceOver label.
    public static func iconLabel(_ s: VoiceState) -> String {
        switch s {
        case .listening, .ignoring: "Fasty, listening"
        case .hearingYou: "Fasty, hearing you"
        case .working: "Fasty, working"
        case .notListening: "Fasty, microphone off"
        case .shadow: "Fasty, learning"
        }
    }

    /// The icon's label now: the listening state, or what Fasty needs from you.
    public var iconAccessibilityLabel: String {
        switch mood {
        case .asking, .attention, .driving: "Fasty, \(moodLabel.lowercased())"
        default: Self.iconLabel(iconState)
        }
    }

    /// A task starts: the last one's thought and result go. An answer stays for the time it takes
    /// to read it: a task that waited its turn starts right after the one that answered.
    public func startTask() {
        thought = nil
        currentStep = nil
        justFinished = false
        pendingBriefs.removeAll { $0.text.hasPrefix(Self.allDone) }
        if brief?.hasPrefix(Self.allDone) == true { advanceBrief() }
    }
    static let allDone = "All done"

    /// The one line the island shows under Fasty, or nil when there is nothing to say (then the
    /// island is hidden and only the menu bar icon shows). Most important first.
    public var islandLine: IslandLine? {
        if listening || !transcript.isEmpty {
            // Your live words and Fasty's lines share the one line: the newer shows. If Fasty
            // says something while you speak, it is shown; your next words take the line back.
            let fastyNewer = fastySaidAt > userSpokeAt && (pendingQuestion != nil || brief != nil || reply != nil)
            if !fastyNewer { return IslandLine(.user, transcript.isEmpty ? "Listening…" : transcript) }
        }
        return fastyLine ?? said.map { IslandLine(.user, $0) }
    }

    /// What you said: your live words while you speak, then the kept words for up to 20 s.
    public var userLine: IslandLine? {
        if listening || !transcript.isEmpty { return IslandLine(.user, transcript.isEmpty ? "Listening…" : transcript) }
        return said.map { IslandLine(.user, $0) }
    }

    /// The capsule's lines, shown together (final plan 6, R8): what you said, and what Fasty
    /// says. Either may be missing. An answer that a question or a problem comes before keeps
    /// its own line above it: neither hides the other. Step-by-step status is on the panel's
    /// rows, not here.
    public var capsuleLines: [IslandLine] {
        let says = fastyLine
        let answer = says?.kind == .reply ? nil : reply.map { IslandLine(.reply, $0) }
        return [userLine, answer, says].compactMap { $0 }
    }

    /// What Fasty says, most important first, or nil.
    public var fastyLine: IslandLine? {
        if let q = pendingQuestion { return IslandLine(.question, q.text, options: q.options) }
        if state == .degraded { return IslandLine(.problem, stateMessage ?? lastError ?? "Fasty stopped acting.") }
        if let e = lastError { return IslandLine(.problem, e) }
        if let r = systemPauseReason { return IslandLine(.notice, "Paused: \(r)") }
        if state == .confirming { return IslandLine(.thought, "Needs your OK to continue.") }
        // An answer comes before what Fasty is doing: it may be to a question asked while a task
        // works, and then nothing else says it.
        if let r = reply { return IslandLine(.reply, r) }
        if let b = brief { return IslandLine(briefOutcome.map { .outcome($0.tone) } ?? .notice, b) }
        if let b = heldBrief { return IslandLine(.notice, b) }
        if stageShown { return IslandLine(.stage, "Explaining. Click here or press Esc to close it.") }
        switch state {
        case .paused: return IslandLine(.notice, stateMessage ?? "You're driving. Say or type what's next.")
        case .planning: return IslandLine(.thought, thought ?? "Thinking…")
        case .acting, .settling, .watching:
            // The step in hand is on its row in the panel; here only what Fasty says.
            return IslandLine(.thought, thought ?? "Working…")
        default: break
        }
        if justFinished { return IslandLine(.done, "Done") }
        if !missingPermissions.isEmpty {
            var names: [String] = []
            for p in missingPermissions where !names.contains(p.shortName) { names.append(p.shortName) }
            return IslandLine(.setup, "Fasty needs \(ListFormatter.localizedString(byJoining: names)) to work.")
        }
        if !grantMismatches.isEmpty { return IslandLine(.setup, "Fasty's permissions need turning on again.") }
        if let n = healthNotice { return IslandLine(.setup, n) }
        if voiceSetupNeeded, settings.listeningMode.alwaysOn, !microphoneMuted {
            return IslandLine(.voiceSetup, Self.voiceSetupText)
        }
        return nil
    }

    /// Fasty's mood for the current state (docs/BRAND_PLAN.md §3).
    public var mood: FastyMood {
        if state == .degraded || lastError != nil || !missingPermissions.isEmpty || !grantMismatches.isEmpty { return .attention }
        if pendingQuestion != nil || state == .confirming { return .asking }
        switch state {
        case .paused: return .driving
        case .listening: return .listening
        case .planning: return .thinking
        case .acting, .settling: return .working
        case .watching: return .waiting
        default: break
        }
        if listening { return .listening }
        if systemPauseReason != nil { return .sleeping }
        if justFinished { return .done }
        if settings.listeningMode.alwaysOn && microphoneMuted { return .sleeping }
        return .ready
    }

    /// The word for Fasty's mood, shown next to it (colour and shape are never the only signal).
    public var moodLabel: String {
        switch mood {
        case .attention: state == .degraded ? "Needs attention" : (lastError != nil ? "Problem" : "Needs setup")
        case .asking: state == .confirming ? "Needs your OK" : "Question"
        case .driving: "You're driving"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .working: "Working"
        case .waiting: "Waiting"
        case .sleeping: systemPauseReason != nil ? "Paused" : "Mic off"
        case .done: "Done"
        case .ready: "Ready"
        }
    }

    /// Short progress for the island's left wing: "Step 3 · 0:12".
    public func progressText(now: Date = Date()) -> String? {
        guard let steps = steps, state.isBusy, state != .listening else { return nil }
        var secs = elapsedSeconds ?? 0
        if let at = progressReportedAt { secs += max(0, now.timeIntervalSince(at)) }
        let s = Int(secs.rounded(.down))
        return "Step \(max(1, steps)) · " + String(format: "%d:%02d", s / 60, s % 60)
    }

    public func log(_ kind: ActivityLine.Kind, _ text: String) {
        activity.append(ActivityLine(kind: kind, text: text))
        if activity.count > 60 { activity.removeFirst(activity.count - 60) }
    }

    /// The permissions Fasty needs to act that are not granted (plan 8.5: name them in the HUD).
    public var missingPermissions: [PermissionKind] {
        [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording].filter {
            permissions[$0] != nil && permissions[$0] != .granted
        }
    }

    /// Tier to show: the one the API reported using, else the latest reported, else the requested one.
    public var tierLabel: String? { usedTier ?? tier ?? requestedTier }

    /// The API used a different tier from the one requested (e.g. priority downgraded).
    public var tierDowngraded: Bool {
        guard let r = requestedTier, let u = usedTier else { return false }
        return r.lowercased() != u.lowercased()
    }

    public var stateLabel: String {
        switch state {
        case .idle: "Ready"
        case .listening: "Listening…"
        case .planning: "Thinking…"
        case .acting: "Working…"
        case .settling: "Working…"
        case .watching: "Waiting…"
        case .confirming: "Needs your OK"
        case .paused: "Paused — you're in control"
        case .degraded: "Needs attention"
        }
    }

    public static let signatureMismatchHint =
        "macOS lists Fasty as allowed but it is not working — remove Fasty from the list in System Settings and add it again (this happens after an update changes the app's signature)."
}

extension PermissionKind {
    /// The permission's name as people know it from System Settings.
    var shortName: String {
        switch self {
        case .postEvents: "Accessibility"
        default: displayName
        }
    }
}

/// A message clock that can be held while the pointer rests on the island.
@MainActor
final class LineTimer {
    private var task: Task<Void, Never>?
    private var fire: (@MainActor () -> Void)?
    /// Real seconds left.
    private var remaining: Double = 0
    private var startedAt: Date?
    private var scale: Double = 1
    private(set) var paused = false
    /// A clock is counting down (not paused, not done).
    var running: Bool { task != nil }
    /// Seconds left, in message time (before scaling).
    var timeLeft: Double? {
        guard fire != nil else { return nil }
        let real = remaining - (startedAt.map { Date().timeIntervalSince($0) } ?? 0)
        return max(0, real) / scale
    }

    /// Calls `fire` after `seconds` × `scale` (later, if paused meanwhile). Replaces any earlier clock.
    func start(_ seconds: Double, scale: Double, _ fire: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = nil
        self.scale = scale
        self.fire = fire
        remaining = seconds * scale
        startedAt = nil
        if !paused { run() }
    }

    func cancel() {
        task?.cancel()
        task = nil
        fire = nil
        startedAt = nil
    }

    func pause() {
        guard !paused else { return }
        paused = true
        if let s = startedAt { remaining -= Date().timeIntervalSince(s) }
        startedAt = nil
        task?.cancel()
        task = nil
    }

    /// Runs on, with at least `atLeast` seconds (× scale) left.
    func resume(atLeast: Double) {
        guard paused else { return }
        paused = false
        guard fire != nil else { return }
        remaining = max(remaining, atLeast * scale)
        run()
    }

    private func run() {
        startedAt = Date()
        let wait = max(0, remaining)
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.startedAt = nil
            let f = self.fire
            self.fire = nil
            f?()
        }
    }
}

/// What the microphone is doing right now: shown in Settings so you can see Fasty hears you.
@MainActor
public final class MicMeter: ObservableObject {
    /// The microphone is open and sound is arriving.
    @Published public var running = false
    /// Loudness now, 0…1.
    @Published public var level: Double = 0
    /// "built-in", "headset", …
    @Published public var device = ""
    /// Why it is not running, when it should be.
    @Published public var problem: String?
    /// When sound last arrived: a microphone that is open but silent shows as such.
    public var lastSoundAt = Date.distantPast
    public init() {}

    public func heard(_ level: Double) {
        if !running { running = true }
        problem = nil
        self.level = level
        lastSoundAt = Date()
    }

    public func stopped(problem: String? = nil) {
        running = false
        level = 0
        self.problem = problem
    }
}
