import FastyPlatform
import Foundation

public struct SessionLimits: Sendable, Equatable {
    /// Commands executed per task.
    public var maxSteps = 250
    public var maxDuration: Duration = .seconds(20 * 60)
    public init() {}
}

/// When Fasty stops to ask before a consequential step (sending, deleting, paying…).
public enum ConfirmationPolicy: String, Sendable, Codable, CaseIterable {
    /// Plan 9.4: sends, deletes, payments and similar wait for the user's click.
    case ask
    /// The user's spoken or typed instruction is the authorisation: Fasty does it without a card.
    /// Forbidden actions (CAPTCHAs, password changes, warning bypasses, blocked apps and sites) stay
    /// refused, and a suspected prompt injection still stops and asks.
    case never
}

public struct SessionConfig: Sendable {
    public var limits = SessionLimits()
    public var confirmations: ConfirmationPolicy = .never
    /// Execute each command as soon as its line is complete (plan 6.1). Off: wait for the whole call.
    public var streamedExecution = true
    public var maxBatchCommands = 12
    /// The most commands in one script once it has drawn on a surface (SMART_DESIGN_PLAN 5.6): a
    /// diagram is many small strokes with nothing new to read between them. To be set by
    /// measurement.
    public var maxDrawingBatchCommands = 40
    /// The longest the harness waits, after an `open`, for a window of the opened app (final
    /// plan 5.3).
    public var openWaitSeconds = 3.0
    /// The longest the harness waits for a page a step of its own navigated to (SECOND_RUN_PLAN
    /// A2). It ends the moment the page has arrived.
    public var navigationWaitSeconds = 6.0
    /// The longest a look or a `readpage` waits for a page that is still arriving.
    public var lookPageWaitSeconds = 3.0
    public var useJudge = true
    public var confirmCountdownSeconds = 6.0
    /// Decision D12: an R2 countdown that runs out declines unless this is on.
    public var approveOnTimeout = false
    /// Seconds of user idleness before Fasty resumes after a takeover (plan 8.3).
    public var resumeAfterIdleSeconds = 2.0
    /// How long the owner has left the mouse and the keys alone when the tabs of a finished
    /// reading are closed (SPEED_PLAN 3.5).
    public var tidyQuietSeconds = 2.0
    /// A screen lock longer than this renews the running task from its record when it resumes.
    public var longLockSeconds = 600.0
    /// Keep facts the user tells Fasty and use them (memory layer 4).
    public var rememberFacts = true
    /// "Learn from what I do" (realtime plan 4.5): learned shortcuts (memory layer 5) are kept,
    /// shown to the model and replayed (W5). Pause timing follows the same setting in the
    /// listening pipeline (W7).
    public var learnFromUse = true
    public var actReasoningEffort = "none"
    /// Every model call of a task uses the priority tier: steady, fast steps, and one tier keeps
    /// the prompt cache warm across steps (speed review; was the first call only, decision D4).
    public var priorityEveryStep = true
    /// Accepted speech text is written to local traces (decision D6); off leaves it out.
    public var speechInTraces = true
    /// An unanswered confirmation card is withdrawn after this long; the task waits for the user's OK.
    public var unansweredCardSeconds = 120.0
    /// The thinker's thinking level (SMART_DESIGN_PLAN decision D2). The hands use `actReasoningEffort`.
    public var thinkReasoningEffort = "high"
    /// The longest a step waits for something Fasty can route around (another task has the
    /// hands or the app; a full-screen window that is not the task's own is in front) before
    /// its result names the blocker (THIRD_RUN_PLAN D, D14). A wait only the owner can end
    /// (he is typing or clicking) has no bound: it stays in the harness, with its reason on
    /// the task's row, and costs no model call.
    public var routableWaitSeconds = 8.0
    /// The thinking level of the planner's first reply for a task, the brief and the first row
    /// (THIRD_RUN_PLAN G): lower, and on the fast tier, so the hands have a row to start on
    /// within the hold. The rows after it are written at `thinkReasoningEffort`.
    public var firstPlanReasoningEffort = "low"
    /// The planner's calls that someone waits for beside the first plan: the final check of a
    /// `done` (THIRD_RUN_PLAN H), which the owner waits for before he hears the answer, and
    /// the judgement of a finished section of a lesson, which the hands are held for. Each
    /// compares one picture with one test, so it is asked at this effort on the fast tier
    /// (the first real run's check at full effort on the standard tier took 12 s).
    public var checkReasoningEffort = "medium"
    /// The rooms of the hands' memory (SECOND_RUN_PLAN 3.B).
    public var memory = MemoryPolicy()
    public var blockedBundleIDs: Set<String> = SessionConfig.defaultBlocklist
    /// Sites Fasty never acts on (plan 9.6). Matches the host and its subdomains.
    public var blockedHosts: Set<String> = SessionConfig.defaultBlockedHosts
    public var speed: ActuationSpeed = .balanced
    /// Per-verb deadline for one platform action (plan 8.1).
    public var actionTimeoutSeconds = 8.0
    /// The service tier the link asks for ("priority" when the fast tier is on), to show downgrades.
    public var requestedServiceTier: String?

// KEPT, safety table: apps Fasty never reads or acts in (password managers, banks).
    public static let defaultBlocklist: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
        "com.dashlane.Dashlane", "com.apple.keychainaccess", "com.apple.Passwords", "org.keepassxc.keepassxc",
        // Banking apps (plan 9.6).
        "com.chase.sig.Chase", "com.bankofamerica.BofAMobileBanking", "com.wellsfargo.WellsFargoMobile",
        "com.revolut.revolut", "com.monzo.monzo", "de.number26.n26", "com.paypal.PPClient",
    ]

    /// Banking and system-security sites (plan 9.6). The user can edit the list in Settings.
// KEPT, safety table: sites Fasty never reads or acts on.
    public static let defaultBlockedHosts: Set<String> = [
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "usbank.com", "capitalone.com",
        "hsbc.com", "barclays.co.uk", "lloydsbank.com", "natwest.com", "santander.com", "revolut.com",
        "monzo.com", "n26.com", "schwab.com", "fidelity.com", "vanguard.com", "paypal.com",
        "appleid.apple.com", "account.apple.com", "myaccount.google.com", "account.microsoft.com",
    ]

    public init() {}
}

/// Detects loops that make no progress (plan 9.6).
public struct StuckDetector: Sendable {
    /// `stuck`: progress stopped, and why. What follows is the session's: the thinker plans
    /// another way; nothing is asked of the user (SMART_DESIGN_PLAN 5.13).
    public enum Level: Sendable, Equatable { case ok, stuck(String) }

    private var noEffectCounts: [String: Int] = [:]
    private var lastHash: Int?
    private var unchangedBatches = 0
    /// Scripts in a row in which nothing ran because every command was planned against an old screen.
    private var staleBatches = 0
    /// Scripts in a row that only looked, at a screen that was the same each time.
    private var idleLooks = 0
    /// How often each target of a pointer command was refused in this task, and the line of one
    /// refused again since the last record (SECOND_RUN_PLAN A4).
    private var refusals: [String: Int] = [:]
    private var refusedAgain: String?

    public init() {}

    public mutating func reset() {
        noEffectCounts = [:]
        lastHash = nil
        unchangedBatches = 0
        staleBatches = 0
        idleLooks = 0
        refusals = [:]
        refusedAgain = nil
    }

    /// A pointer command at `target` was refused. Returns how many times that target has been
    /// refused in this task; from the second time on, the next `record` says the task is stuck,
    /// so the same refusal is never simply given again.
    public mutating func noteRefusal(of target: String, line: String) -> Int {
        let n = refusals[target, default: 0] + 1
        refusals[target] = n
        if n >= 2 { refusedAgain = line }
        return n
    }

    /// `planning`: another way is being planned, and the hands were told to look until it is there.
    public mutating func record(results: [CommandResult], contentHash: Int, planning: Bool = false) -> Level {
        var reason: String?
        // A look changes nothing, so it never counts as a step without effect: without this a
        // model that only looks at a still screen goes round until the time limit.
        let onlyLooked = !results.isEmpty && results.allSatisfy { r in
            guard r.outcome == .ok, case .command(.look) = FCLLineParser.parse(r.line) else { return false }
            return true
        }
        idleLooks = onlyLooked && contentHash == lastHash && !planning ? idleLooks + 1 : 0
        if idleLooks >= 4 { reason = "four looks in a row showed the same screen: another look shows nothing new" }
        for r in results where r.outcome == .noEffect {
            noEffectCounts[r.line, default: 0] += 1
            if noEffectCounts[r.line, default: 0] >= 2 { reason = "`\(r.line)` had no effect twice" }
        }
        let acted = results.contains { r in
            guard case .command(let v) = FCLLineParser.parse(r.line) else { return false }
            return !v.isReadOnly && r.outcome == .ok
        }
        if acted || results.contains(where: { $0.outcome == .noEffect }) {
            if contentHash == lastHash { unchangedBatches += 1 } else { unchangedBatches = 0 }
        }
        lastHash = contentHash
        if unchangedBatches >= 3 { reason = "three batches without any change on screen" }
        // Stale scripts run nothing, so they never count as steps: without this a model that
        // keeps planning against an old screen goes round until the time limit. The lines
        // dropped after a refusal did not run either: a script of one refusal and the lines
        // skipped behind it is a stale script.
        let ran = results.contains { r in
            switch r.outcome {
            case .stale, .skipped: false
            default: true
            }
        }
        staleBatches = results.isEmpty || ran ? 0 : staleBatches + 1
        if staleBatches >= 4 { reason = "four scripts in a row were planned against a screen that had already changed" }
        if let line = refusedAgain {
            reason = "`\(line)` points at a place that was refused before: what is there is not what the look showed"
            refusedAgain = nil
        }
        guard let reason else { return .ok }
        noEffectCounts = [:]
        unchangedBatches = 0
        staleBatches = 0
        idleLooks = 0
        return .stuck(reason)
    }
}

/// Why a running turn was stopped.
enum InterruptReason: Sendable, Equatable {
    case userInput
    /// "Stop": the task pauses (resumable for 60 s) and the list holds.
    case stop(String)
    /// "No", "wait": the task pauses to hear what to change; the list holds.
    case halt
    /// "Cancel that", "skip": the running task is cancelled and the list moves on.
    case cancelTask(String)
    /// A confirmation card went unanswered: the task waits for the user's OK; the list holds.
    case waitForOK(String)
    case degraded(String)
    /// The owner ended the explanation, and the task had nothing else to do: it is done.
    case explained
}

/// The outcome of consuming one model turn.
enum TurnOutcome: Sendable {
    case completed(TurnSummary, BatchRecord)
    case interrupted(InterruptReason, BatchRecord)
    case ended(String, BatchRecord, Usage?)
    case failed(Error, BatchRecord)
}

struct BatchRecord: Sendable {
    var callID: String?
    var callName: String?
    var results: [CommandResult] = []
    var terminal: Verb?
    var text = ""
    var receivedEvents = false

    var executedLines: [String] {
        results.filter { r in
            if case .skipped = r.outcome { return false }
            return true
        }.map { "\($0.line) → \($0.outcome)" }
    }
}

extension ActuationSpeed {
    /// How long the overlay shows the target before acting.
    var previewMilliseconds: Int {
        switch self {
        case .deliberate: 250
        case .balanced: 0
        case .fast: 0
        }
    }
}

/// Mutable state of one batch while its script streams in.
/// What must still hold for a script to go on after one of its strokes failed: the surface the
/// stroke was on, and the app in front and the keyboard focus as they were then.
struct StrokeContinuation: Sendable, Equatable {
    var surface: CGRect
    var front: pid_t?
    var focus: ElementID?
}

struct BatchCursor {
    let batchNo: Int
    let latest: Observation?
    var baseline: FreshnessFingerprint?
    var batch = BatchRecord()
    var header: ObservationID?
    var executing = true
    /// The user amended the task: the rest of the batch is skipped.
    var amended = false
    /// It was a `done` or an `ask` written before words that add to the task were read: only
    /// that line was not taken; nothing else was skipped for the words.
    var unread = false
    var commandIndex = 0
    /// The complete arguments have arrived (`function_call_arguments.done`). Until then only
    /// commands below R2 run as they stream (plan 6.1's mitigation).
    var argumentsComplete = false
    /// Lines waiting for the complete script because one of them needs R2 or more.
    var deferred: [ParsedItem] = []
    /// Scene epoch when the batch started: an app quitting or sleep since then makes commands stale.
    var sceneEpoch = 0
    /// The script has drawn on a surface: it may run to the drawing limit.
    var drawing = false
    /// A stroke failed: from here on only strokes on the same surface run (SMART_DESIGN_PLAN 5.6).
    var strokesOnly: StrokeContinuation?

    init(batchNo: Int, latest: Observation?, baseline: FreshnessFingerprint?) {
        self.batchNo = batchNo
        self.latest = latest
        self.baseline = baseline
    }
}

/// The stages of a spoken task's first visible action (realtime plan W2, 4.4), kept from the
/// moment the request is added until that action: one clock per task, across resumes.
struct FirstActionClock: Sendable, Equatable {
    /// When the voice ended.
    var spoken: MonoInstant
    /// When the request reached the task list.
    var added: MonoInstant
    /// The task's first start (a resume never moves it).
    var firstStarted: MonoInstant?
    /// The model connection was open when it first started (nil: the link can't say).
    var warm: Bool?
    /// Seconds a question waited on the user, and since when one is waiting now.
    var userWait: Double = 0
    var waitingSince: MonoInstant?
    /// Seconds a planned-ahead start held its first command for the Gate's yes.
    var held: Double = 0
    /// Model requests before the first action.
    var calls = 0
    /// What it queued behind when it was added: a working task, a confirmation card, or a
    /// question (W4/M1 target: none behind a question). Nil: it started at once.
    var queuedBehind: String?
    /// The spoken turn, to match the Listener's `utterance` record (its mode, its Gate times).
    var turn: TurnID?
    /// The user was typing or clicking when the request came.
    var typing = false

    /// The `latency.first_action` fields. `seconds` and every stage count from the end of the
    /// voice; `systemSeconds` is `seconds` without the user's own time.
    func fields(posted: MonoInstant, command: MonoInstant?, path: String, kind: String) -> [String: JSONValue] {
        func ms(_ to: MonoInstant?) -> JSONValue { to.map { .number((seconds(from: spoken, to: $0) * 1000).rounded() / 1000) } ?? .null }
        func millis(_ s: Double) -> JSONValue { .number((s * 1000).rounded()) }
        let total = seconds(from: spoken, to: posted)
        return [
            "seconds": ms(posted), "path": .string(path), "firstKind": .string(kind),
            "toTask": ms(firstStarted), "toCommand": ms(command),
            "queuedMs": firstStarted.map { millis(max(0, seconds(from: added, to: $0))) } ?? .null,
            "heldMs": millis(held), "userWaitMs": millis(userWait), "callsBefore": .number(Double(calls)),
            "warm": warm.map(JSONValue.bool) ?? .null, "queuedBehind": queuedBehind.map(JSONValue.string) ?? .null,
            "turn": turn.map { .number(Double($0.value)) } ?? .null, "typing": .bool(typing),
            "systemSeconds": .number(((total - userWait) * 1000).rounded() / 1000),
        ]
    }
}
