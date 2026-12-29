import AppKit
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

/// Records actions instead of performing them (`--dry-run`).
actor DryRunSink: InputSink {
    private(set) var actions: [PlatformAction] = []
    func perform(_ action: PlatformAction, refusingInputAfter since: MonoInstant?) async -> ActionOutcome {
        actions.append(action)
        print("  [dry-run] \(action)")
        if case .readValue = action { return .failed("dry run: reading needs the real actuator") }
        return .ok(detail: "ax:dry-run")
    }
    func releaseAll() async {}
    func heldModifiers() async -> Set<Modifier> { [] }
    func setSpeed(_ speed: ActuationSpeed) async {}
}

/// Confirmation in the terminal: the person types y and Return. Declines when not interactive.
struct TerminalApprovals: ApprovalPresenter {
    let autoDecline: Bool

    func present(_ r: ApprovalRequest) async -> ApprovalDecision {
        print("\n  ┌ CONFIRM (\(r.risk)) \(r.title)")
        if !r.detail.isEmpty { print("  │ \(r.detail)") }
        print("  │ why: \(r.reasons.joined(separator: "; "))")
        guard !autoDecline, isatty(STDIN_FILENO) != 0 else {
            print("  └ declined (not interactive)")
            return .declined
        }
        print("  └ allow? [y/N] ", terminator: "")
        fflush(stdout)
        let answer = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            Thread.detachNewThread { c.resume(returning: readLine()) }
        }
        return answer?.lowercased().hasPrefix("y") == true ? .approved : .declined
    }

    func dismissAll() async {}
}

/// The platform objects, built the same way the app builds them.
struct Platform {
    let arbiter = InputArbiter()
    let ax = AXReader()
    let capture = ScreenCapturer()
    let scene = SceneMonitor()
    let hints: PerAppHints
    let health: HealthMonitor

    init() {
        hints = PerAppHints(url: nil)
        health = HealthMonitor(arbiter: arbiter, capture: capture)
    }

    func start() async {
        arbiter.startListening()
        if Permissions.state(.screenRecording) == .granted {
            do { try await capture.start(displayID: nil) } catch { print("capture: \(error.localizedDescription)") }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    func builder(blocked: Set<String> = SessionConfig.defaultBlocklist, textReader: (any TextReader)? = nil) -> ObservationBuilder {
        ObservationBuilder(scene: scene, ax: ax, screen: Permissions.state(.screenRecording) == .granted ? capture : nil,
                           user: arbiter, hints: hints, ownPID: ProcessInfo.processInfo.processIdentifier, blockedBundleIDs: blocked,
                           textReader: textReader)
    }

    func facts(custom: String = "") async -> MachineFacts {
        MachineFacts(displays: SceneMonitor.displays(), keyboardLayout: KeyboardLayout.currentName(),
                     uiLanguage: MachineInfo.uiLanguage(), runningApps: MachineInfo.runningAppNames(),
                     customInstructions: custom, operatingMode: await health.status().mode, date: MachineInfo.today())
    }
}

enum BenchError: Error, CustomStringConvertible {
    case usage(String)
    case failed(String)
    var description: String {
        switch self {
        case .usage(let s): "usage: \(s)"
        case .failed(let s): s
        }
    }
}

/// Runs one instruction through a full session and reports what happened.
struct HeadlessRun {
    struct Result {
        var finalState: SessionState
        var answers: [String]
        var errors: [String]
        var seconds: Double
        /// When the last answer was on the screen; the task may be closed a moment later.
        var answered: Double?
        var spend: Double
        var trace: URL?
        /// With several requests: the most tasks that were running at once.
        var overlapped = 0
    }

    static func run(instruction: String, dryRun: Bool, targetPID: pid_t?, timeout: Double, traceDir: URL?,
                    quiet: Bool = false, autoDecline: Bool = false) async throws -> Result {
        try await run(instructions: [instruction], dryRun: dryRun, targetPID: targetPID, timeout: timeout, traceDir: traceDir,
                      quiet: quiet, autoDecline: autoDecline)
    }

    /// Several requests are given as in one breath: each its own task, submitted back to back.
    /// The run ends when the session has gone quiet with none of them left unfinished.
    /// `hands`: what stands between the session and the Mac, when a run keeps to places of its own.
    static func run(instructions: [String], dryRun: Bool, targetPID: pid_t?, timeout: Double, traceDir: URL?,
                    quiet: Bool = false, autoDecline: Bool = false, hands: ((any InputSink, Platform) -> any InputSink)? = nil) async throws -> Result {
        guard let (key, _) = APIKeyStore.load() else { throw BenchError.failed("no API key: set OPENAI_API_KEY or save one in Fasty's onboarding") }
        // One platform for the whole run: its input taps outlive a task.
        let p = await sharedPlatform()
        let link = ResponsesLink(apiKey: key)
        let builder = p.builder()
        // Pinned: a bench run must never observe or act on another app (e.g. the frontmost one).
        if let targetPID { await builder.setTarget(pid: targetPID, pinned: true) }
        let settle = SettleDetector(screen: p.capture, axEvents: p.ax.events())
        let trace = try traceDir.map { try TraceWriter(directory: $0) }
        let plain: any InputSink = dryRun ? DryRunSink() : Actuator(ax: p.ax)
        let input = hands?(plain, p) ?? plain
        let health = p.health
        let pf = p
        let deps = SessionDependencies(model: link, builder: builder, settle: settle, scene: p.scene, ax: p.ax, screen: p.capture,
                                       input: input, user: p.arbiter, health: health, approvals: TerminalApprovals(autoDecline: autoDecline),
                                       judge: TerraRiskJudge(link: link), trace: trace, hints: p.hints,
                                       facts: { await pf.facts() })
        var config = SessionConfig()
        if dryRun { config.useJudge = true }
        let session = Session(deps: deps, config: config)
        await session.start()
        let start = Date()
        let collected = Collected()
        let events = session.events
        for instruction in instructions { await session.submit(instruction, source: .typed) }
        let several = instructions.count > 1

        let waiter = Task { () -> Void in
            var sawBusy = false
            for await e in events {
                switch e {
                case .state(let s, let m):
                    collected.update { $0.finalState = s }
                    if !quiet { print("· \(s.rawValue)\(m.map { " — \($0)" } ?? "")") }
                    if s.isBusy { sawBusy = true }
                    // With several requests, idle between two of them is not the end.
                    if sawBusy, s == .idle || s == .degraded {
                        if !several || s == .degraded { return }
                        if await session.taskSummaries.allSatisfy({ $0.status.isFinal }) { return }
                    }
                case .tasks(let list):
                    let working = list.filter { $0.status == .running }.count
                    // Not the end yet: the list says a task is done before its answer comes, and idle
                    // comes after both (28 Dec: "Lima" was answered and counted as missing).
                    collected.update { $0.overlapped = max($0.overlapped, working) }
                case .say(let t): if !quiet { print("  say: \(t)") }
                case .answerReady(_, let t): collected.update { $0.answered = Date().timeIntervalSince(start); $0.ready = t }
                case .answer(let t):
                    collected.update {
                        // Another answer than the one shown before: that one did not stand.
                        if $0.ready != t { $0.answered = Date().timeIntervalSince(start) }
                        $0.ready = nil
                        $0.answers.append(t)
                    }
                    print("  ✓ \(t)")
                case .question(let t, _): collected.update { $0.answers.append(t) }; print("  ? \(t)")
                case .notice(let t): if !quiet { print("  i \(t)") }
                case .error(let t): collected.update { $0.errors.append(t) }; print("  ✗ \(t)")
                case .spend(let d, _): collected.update { $0.spend = d }
                case .willAct(let r, let v, _): if !quiet { print("  → \(v) at \(Int(r.x)),\(Int(r.y))") }
                default: break
                }
            }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled {
                collected.update { $0.errors.append("timed out after \(Int(timeout)) s") }
                await session.stop(reason: "benchmark timeout")
            }
        }
        await waiter.value
        timer.cancel()
        let url = await trace?.fileURL
        await session.shutdown()
        let c = collected.value
        return Result(finalState: c.finalState, answers: c.answers, errors: c.errors, seconds: Date().timeIntervalSince(start),
                      answered: c.answered, spend: c.spend, trace: url, overlapped: c.overlapped)
    }
}

/// Results gathered from the session's event stream.
final class Collected: @unchecked Sendable {
    struct Value {
        var finalState = SessionState.idle
        var answers: [String] = []
        var errors: [String] = []
        var spend = 0.0
        var overlapped = 0
        var answered: Double?
        /// The answer that was shown before its task ended.
        var ready: String?
    }
    private var v = Value()
    private let lock = NSLock()
    func update(_ f: (inout Value) -> Void) { lock.lock(); f(&v); lock.unlock() }
    var value: Value { lock.lock(); defer { lock.unlock() }; return v }
}


/// The platform the bench's tasks share (made and started once).
@MainActor private var benchPlatform: Platform?
@MainActor func sharedPlatform() async -> Platform {
    if let p = benchPlatform { return p }
    let p = Platform()
    benchPlatform = p
    await p.start()
    return p
}
