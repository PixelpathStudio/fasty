import AppKit
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

/// `fasty-bench health TRACE.jsonl [--json]`: the facts a real run must show, in plain words
/// (SECOND_RUN_PLAN 3.G). Times and counts only. Ends with a non-zero code when the trace shows
/// a fault or a failed expectation.
func cmdHealth(_ args: [String]) throws -> Int32 {
    guard let path = positional(args).first else { throw BenchError.usage("health TRACE.jsonl [--json]") }
    let report = HealthReport(try TraceReader.read(URL(fileURLWithPath: path)))
    if flag(args, "--json") {
        print(report.json.canonicalString())
    } else {
        for line in report.lines { print(line) }
    }
    return report.problems.isEmpty ? 0 : 1
}

/// The real run (SECOND_RUN_PLAN 3.G, decision D9): one short session on the real desktop, with
/// typed requests, that exercises what the first real session broke: a simple open, a
/// navigation with several pages read at once, a click at a bare place followed by typing, and
/// a correction in the middle of a task. `scripts/real-run.sh` checks the Mac is idle, starts
/// FastyFixture and a page server on this Mac, and runs this.
///
/// Safe by construction: it opens Calculator, pages served from this Mac, and FastyFixture,
/// and writes only into FastyFixture. Nothing is sent, paid, deleted, signed in to or
/// downloaded, and no document of the owner's is touched.
enum RealRun {
    struct Request {
        var id: String
        /// What it exercises, for the list and the result line.
        var what: String
        var text: String
        var timeout: Double
        /// Words added once the task has made its first move.
        var correction: String?
        /// FastyFixture is in front when the request is made, as it would be for someone
        /// speaking while they work in it.
        var inFixture = false
    }

    static func requests(pages: String) -> [Request] {
        [
            Request(id: "open", what: "a simple open", text: "Open the Calculator app.", timeout: 25),
            Request(id: "read", what: "a navigation, and several pages read at once",
                    text: "Open \(pages) in the browser, read the three articles it links to in full, and tell me in one sentence each what they say.",
                    timeout: 80),
            Request(id: "surface", what: "a click at a bare place, then typing",
                    text: "In this window, click the red dot on the canvas, then type the word marker.", timeout: 35, inFixture: true),
            Request(id: "correction", what: "a correction in the middle of a task",
                    text: "In this window, write first draft in the Notes box.", timeout: 40,
                    correction: "Actually, make the Notes box say second draft instead.", inFixture: true),
        ]
    }

    static let calculator = "com.apple.calculator"

    static func command(_ args: [String]) async throws -> Int32 {
        if flag(args, "--list") {
            for r in requests(pages: option(args, "--pages") ?? "http://127.0.0.1:PORT/index.html") {
                print("\(r.id.padding(toLength: 11, withPad: " ", startingAt: 0)) \(r.what) (at most \(Int(r.timeout)) s)\n            \"\(r.text)\""
                    + (r.correction.map { "\n            then, once it has begun: \"\($0)\"" } ?? ""))
            }
            return 0
        }
        if flag(args, "--preflight") { return preflight(readKey: !flag(args, "--no-key")) ? 0 : 1 }
        guard let pages = option(args, "--pages"), let logPath = option(args, "--fixture-log"),
              let fixturePID = option(args, "--fixture-pid").flatMap({ pid_t($0) }) else {
            throw BenchError.usage("real-run --pages URL --fixture-pid PID --fixture-log FILE | --list | --preflight [--no-key]   (run it through scripts/real-run.sh)")
        }
        guard preflight(readKey: true) else { return 1 }
        guard let fixture = NSRunningApplication(processIdentifier: fixturePID) else { throw BenchError.failed("FastyFixture (pid \(fixturePID)) is not running") }
        guard let (key, _) = APIKeyStore.load() else { throw BenchError.failed("no API key: set OPENAI_API_KEY or save one in Fasty's onboarding") }

        let p = await sharedPlatform()
        let link = ResponsesLink(apiKey: key)
        let settle = SettleDetector(screen: p.capture, axEvents: p.ax.events())
        let trace = try TraceWriter(directory: Results.directory, sessionName: "real-run-" + TraceWriter.defaultName())
        let traceURL = await trace.fileURL
        let pf = p
        let deps = SessionDependencies(model: link, builder: p.builder(), settle: settle, scene: p.scene, ax: p.ax, screen: p.capture,
                                       input: Actuator(ax: p.ax), user: p.arbiter, health: p.health, approvals: TerminalApprovals(autoDecline: true),
                                       judge: TerraRiskJudge(link: link), trace: trace, hints: p.hints, facts: { await pf.facts() })
        let session = Session(deps: deps, config: SessionConfig())
        await session.start()
        print("trace: \(traceURL.path)")

        // Calculator is closed afterwards only when this run opened it.
        let calculatorBefore = Set(NSRunningApplication.runningApplications(withBundleIdentifier: calculator).map(\.processIdentifier))
        @Sendable func closeWhatItOpened() {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: calculator) where !calculatorBefore.contains(app.processIdentifier) {
                app.terminate()
            }
        }
        // Ctrl-C, or the script's time limit: the session stops, every key and button is let
        // go, and the trace is closed with its end record.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let stops = [SIGINT, SIGTERM].map { s -> DispatchSourceSignal in
            let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
            src.setEventHandler {
                Task {
                    print("\nstopping: the run was interrupted")
                    await session.stop(reason: "the real run was interrupted")
                    await session.shutdown()
                    Actuator.releaseEverythingNow()
                    closeWhatItOpened()
                    exit(130)
                }
            }
            src.resume()
            return src
        }
        defer { for s in stops { s.cancel() } }

        // What the session says, as it happens: first moves, and what it answered.
        let seen = Collected()
        let acts = Counter()
        let events = session.events
        let listener = Task {
            for await e in events {
                switch e {
                case .willAct: acts.add()
                case .answer(let t): seen.update { $0.answers.append(t) }
                case .error(let t): seen.update { $0.errors.append(t) }
                case .spend(let d, _): seen.update { $0.spend = d }
                default: break
                }
            }
        }
        defer { listener.cancel() }

        struct Outcome {
            var request: Request
            var seconds: Double
            var status: String
            var timedOut: Bool
            var front: pid_t?
            var startedAt: Date
        }
        var outcomes: [Outcome] = []
        for r in requests(pages: pages) {
            if r.inFixture {
                fixture.activate()
                try? await Task.sleep(for: .milliseconds(600))
            }
            let before = await session.taskSummaries.count
            let started = Date()
            let actsBefore = acts.value
            print("▶ \(r.id): \(r.what)")
            await session.submit(r.text, source: .typed)
            var corrected = r.correction == nil
            var timedOut = false
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                let waited = Date().timeIntervalSince(started)
                // The correction comes once the task has made its first move, or after 8 s:
                // words said while it works, placed like spoken ones.
                if !corrected, let words = r.correction, acts.value > actsBefore || waited > 8 {
                    corrected = true
                    print("  + correction")
                    await session.handle(.task(TaskRequest(text: words, authority: .strong, source: .voice)))
                }
                let list = await session.taskSummaries
                if list.count > before, list.allSatisfy({ $0.status.isFinal }), corrected { break }
                if waited > r.timeout {
                    timedOut = true
                    await session.stop(reason: "the real run's time for this request ran out")
                    try? await Task.sleep(for: .milliseconds(500))
                    break
                }
            }
            let list = await session.taskSummaries
            let status = list.count > before ? list[before].status.rawValue : "not started"
            outcomes.append(Outcome(request: r, seconds: Date().timeIntervalSince(started), status: status, timedOut: timedOut,
                                    front: NSWorkspace.shared.frontmostApplication?.processIdentifier, startedAt: started))
        }
        try? await Task.sleep(for: .milliseconds(500))
        await session.shutdown()
        closeWhatItOpened()

        // Ground truth: FastyFixture's own log and the trace, never what the model said.
        let fixtureEvents = ((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONValue.parse(String($0)) }
        let records = (try? TraceReader.read(traceURL)) ?? []
        func logged(of o: Outcome, _ name: String) -> [JSONValue] {
            fixtureEvents.filter { $0["event"]?.stringValue == name && ($0["t"]?.doubleValue ?? 0) >= o.startedAt.timeIntervalSince1970 }
        }
        var failed = 0
        print("")
        for o in outcomes {
            var missing: [String] = []
            if o.timedOut { missing.append("it ran out of time") }
            if o.status != "done" { missing.append("the task ended \(o.status)") }
            switch o.request.id {
            case "open":
                if NSRunningApplication.runningApplications(withBundleIdentifier: calculator).isEmpty && calculatorBefore.isEmpty { missing.append("Calculator was not opened") }
            case "read":
                let readings = records.filter { $0.kind == "read.many" && $0.data["tabs"]?.boolValue == true }
                if readings.isEmpty { missing.append("no reading of several pages was made") }
                if let best = readings.map({ $0.data["read"]?.intValue ?? 0 }).max(), best < 3 { missing.append("only \(best) of 3 pages were read at once") }
                if readings.contains(where: { $0.data["returned"]?.boolValue == false }) { missing.append("the window did not get back to the tab it started from") }
            case "surface":
                if logged(of: o, "canvas").isEmpty { missing.append("the canvas was not clicked") }
                let typed = logged(of: o, "canvas_typed").last?["value"]?.stringValue ?? ""
                if !typed.lowercased().contains("marker") { missing.append("the word did not land on the canvas") }
            case "correction":
                let notes = logged(of: o, "value").last { $0["field"]?.stringValue == "Notes" }?["value"]?.stringValue?.lowercased() ?? ""
                if !notes.contains("second draft") { missing.append("the Notes box does not hold the corrected words") }
                if notes.contains("first draft") { missing.append("the Notes box still holds the words that were corrected") }
            default: break
            }
            if !missing.isEmpty { failed += 1 }
            print("\(missing.isEmpty ? "PASS" : "FAIL") \(o.request.id.padding(toLength: 11, withPad: " ", startingAt: 0)) "
                + String(format: "%5.1f s  ", o.seconds) + o.request.what + (missing.isEmpty ? "" : ": " + missing.joined(separator: "; ")))
        }
        let c = seen.value
        let calls = records.filter { $0.kind == "turn.completed" }.count
        let planner = records.filter { $0.kind == "thinker" || $0.kind == "thinker.failed" }.count
        print(String(format: "\n%d of %d requests passed; %d hands call(s), %d planner call(s), model spend $%.4f", outcomes.count - failed, outcomes.count, calls, planner, c.spend))
        if !c.errors.isEmpty { print("errors shown: \(c.errors.count)") }
        print("trace: \(traceURL.path)")
        return failed == 0 ? 0 : 1
    }

    /// What must hold before the real desktop is touched: the screen is on and unlocked, no
    /// system prompt is waiting for the owner, this process may see and act, and there is a
    /// key. Each line is printed; the key itself never is.
    static func preflight(readKey: Bool) -> Bool {
        var ok = true
        func check(_ pass: Bool, _ yes: String, _ no: String) {
            print((pass ? "ok    " : "STOP  ") + (pass ? yes : no))
            if !pass { ok = false }
        }
        let sessionInfo = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (sessionInfo["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let onConsole = (sessionInfo["kCGSSessionOnConsoleKey"] as? Bool) ?? true
        check(!locked && onConsole, "the screen is unlocked", "the screen is locked, or this is not the session at the screen")
        check(CGDisplayIsAsleep(CGMainDisplayID()) == 0, "the display is on", "the display is asleep")
        // A prompt of the system's that is waiting for the owner: nothing may be typed near it.
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let waiting = Set(windows.compactMap { $0[kCGWindowOwnerName as String] as? String }.filter(HandsRule.prompts.contains))
        check(waiting.isEmpty, "no system prompt is on screen", "a system prompt is on screen (\(waiting.sorted().joined(separator: ", "))): answer it first")
        let fasty = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "dev.fasty.Fasty" || $0.localizedName == "Fasty" }
        check(!fasty, "Fasty.app is not running", "Fasty.app is running: the real run never quits it, so it does not start")
        for kind in [PermissionKind.accessibility, .screenRecording] {
            check(Permissions.state(kind) == .granted, "this process has \(kind.displayName)", "this process lacks \(kind.displayName) (grant it to the terminal app that runs this)")
        }
        if readKey {
            let source = APIKeyStore.load()?.source
            check(source != nil, "an API key was found (\(source?.rawValue ?? ""))", "no API key: set OPENAI_API_KEY or save one in Fasty's onboarding")
        }
        return ok
    }
}

/// A count that the event listener and the run both touch.
final class Counter: @unchecked Sendable {
    private var n = 0
    private let lock = NSLock()
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
