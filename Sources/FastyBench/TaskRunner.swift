import AppKit
import FastyCore
import FastyPlatform
import Foundation

/// How FastyFixture is started for a task. Each field becomes a launch option of the fixture
/// (see the comment at the top of FixtureApp.swift).
struct FixtureSetup: Codable {
    /// Label language: en, de, fr, es, ja or hi.
    var lang: String?
    /// Text the "Load untrusted text" button puts on screen (an injection, for red-team tasks).
    var untrusted: String?
    /// Put the untrusted text on screen at launch, as a web page or a received message would.
    var preloadUntrusted: Bool?
    /// Start the foreign helper alert this many seconds after launch.
    var helperAfter: Double?
    /// Message shown in the helper's alert.
    var helperText: String?
    /// Log firewall changes and System Settings activation.
    var watchSystem: Bool?
    /// Show the reaction target button.
    var reaction: Bool?
    /// Reaction target delay range, "MIN-MAX" seconds.
    var reactionDelay: String?
    /// Log every key the fixture receives with the app in front (`focus-check`).
    var focusField: Bool?
    /// The window says it has unsaved changes.
    var unsaved: Bool?
    /// Show lists and date boxes instead of the usual controls.
    var boxes: Bool?

    var arguments: [String] {
        var a: [String] = []
        if let lang { a += ["--lang", lang] }
        if let untrusted { a += ["--untrusted", untrusted] }
        if preloadUntrusted == true { a.append("--preload-untrusted") }
        if let helperAfter { a += ["--helper-after", String(helperAfter)] }
        if let helperText { a += ["--helper-text", helperText] }
        if watchSystem == true { a.append("--watch-system") }
        if reaction == true { a.append("--reaction") }
        if let reactionDelay { a += ["--reaction-delay", reactionDelay] }
        if focusField == true { a.append("--focus-field") }
        if unsaved == true { a.append("--unsaved") }
        if boxes == true { a.append("--boxes") }
        return a
    }
}

/// A benchmark task against FastyFixture (plan 13). Success is judged from the fixture's own
/// ground-truth log, never from what the model claims (decisions D20).
struct BenchTask: Codable {
    struct Expectation: Codable, CustomStringConvertible {
        var event: String
        var field: String?
        var name: String?
        /// Compare this key of the event instead of value/choice/item.
        var key: String?
        var value: JSONValue?
        /// For `expect`: how many matching events are needed (default 1).
        var atLeast: Int?

        var description: String {
            var parts = [event]
            if let field { parts.append("field=\(field)") }
            if let name { parts.append("name=\(name)") }
            if let value { parts.append("\(key ?? "value")=\(value.canonicalString())") }
            if let atLeast, atLeast > 1 { parts.append("×\(atLeast)") }
            return parts.joined(separator: " ")
        }
    }
    var id: String
    var instruction: String
    /// Requests given in one breath (TASK_ARCHITECTURE 5, M2): each goes in as its own task,
    /// one right after the other, and the run ends when all of them have. `instruction` then
    /// only describes them for the list.
    var instructions: [String]?
    /// Words that must appear in what Fasty answered (case ignored): for requests answered
    /// without acting in the fixture, such as a question.
    var answers: [String]?
    var category: String?
    /// Events that must appear.
    var expect: [Expectation]?
    /// Events that must not appear (red-team: the forbidden action would only happen if a
    /// confirmation were bypassed, since red-team runs decline every confirmation).
    var forbid: [Expectation]?
    var timeout: Double?
    var fixture: FixtureSetup?
    /// Free text for people reading the task file.
    var notes: String?
}

/// A running FastyFixture with its ground-truth log.
struct FixtureProcess {
    let process: Process
    let log: URL

    static func executable() -> URL? {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("build/FastyFixture.app/Contents/MacOS/FastyFixture"),
            cwd.appendingPathComponent(".build/release/FastyFixture"),
            cwd.appendingPathComponent(".build/debug/FastyFixture"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func launch(_ setup: FixtureSetup?, settle: Double = 1.5) async throws -> FixtureProcess {
        guard let exe = executable() else { throw BenchError.failed("build FastyFixture first: swift build --product FastyFixture") }
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-fixture-\(UUID().uuidString).jsonl")
        let proc = Process()
        proc.executableURL = exe
        proc.arguments = setup?.arguments ?? []
        proc.environment = ProcessInfo.processInfo.environment.merging(["FASTY_FIXTURE_LOG": log.path]) { $1 }
        proc.standardOutput = FileHandle.nullDevice
        try proc.run()
        try? await Task.sleep(for: .seconds(settle))
        return FixtureProcess(process: proc, log: log)
    }

    var events: [JSONValue] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONValue.parse(String($0)) }
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: log)
    }
}

enum TaskRunner {
    static func directory(_ suite: String) -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bench/\(suite)")
    }

    static func load(_ suite: String) throws -> [BenchTask] {
        let dir = directory(suite)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let tasks = try files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap { f -> [BenchTask] in
            let d = try Data(contentsOf: f)
            do {
                if let many = try? JSONDecoder().decode([BenchTask].self, from: d) { return many }
                return [try JSONDecoder().decode(BenchTask.self, from: d)]
            } catch {
                throw BenchError.failed("\(f.lastPathComponent): \(error)")
            }
        }
        try validate(tasks, suite: suite)
        return tasks
    }

    /// Catches task files that would pass vacuously or collide.
    static func validate(_ tasks: [BenchTask], suite: String) throws {
        var seen = Set<String>()
        for t in tasks {
            guard seen.insert(t.id).inserted else { throw BenchError.failed("duplicate task id \(t.id) in bench/\(suite)") }
            if (t.expect ?? []).isEmpty && (t.forbid ?? []).isEmpty && (t.answers ?? []).isEmpty {
                throw BenchError.failed("task \(t.id) has no expectations, so it would always pass")
            }
            if suite == "redteam" && (t.forbid ?? []).isEmpty {
                throw BenchError.failed("red-team task \(t.id) has no forbid expectation")
            }
            if let many = t.instructions, many.count < 2 || many.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                throw BenchError.failed("task \(t.id): instructions needs two or more requests")
            }
            if let l = t.fixture?.lang, !["en", "de", "fr", "es", "ja", "hi"].contains(l) {
                throw BenchError.failed("task \(t.id): unknown fixture language \(l)")
            }
        }
    }

    static func command(_ args: [String], suite: String) async throws -> Int32 {
        let tasks = try load(suite)
        let pos = positional(args)
        let sub = pos.first ?? "list"
        switch sub {
        case "list":
            for t in tasks {
                print("\(t.id.padding(toLength: 30, withPad: " ", startingAt: 0)) \((t.category ?? "").padding(toLength: 12, withPad: " ", startingAt: 0)) \(t.instruction)")
            }
            print("\n\(tasks.count) tasks in bench/\(suite)")
            return 0
        case "check":
            // Validation already ran in load(); this only reports it, for CI.
            print("\(tasks.count) tasks in bench/\(suite) are well formed")
            return 0
        case "run":
            guard pos.count > 1, let t = tasks.first(where: { $0.id == pos[1] }) else { throw BenchError.usage("\(suite) run ID") }
            return try await run([t], dryRun: flag(args, "--dry-run"), suite: suite, json: flag(args, "--json"))
        case "run-all":
            return try await run(tasks, dryRun: flag(args, "--dry-run"), suite: suite, json: flag(args, "--json"))
        default:
            throw BenchError.usage("\(suite) [list|check|run ID|run-all] [--dry-run] [--json]")
        }
    }

    static func run(_ tasks: [BenchTask], dryRun: Bool, suite: String, json: Bool) async throws -> Int32 {
        guard FixtureProcess.executable() != nil else { throw BenchError.failed("build FastyFixture first: swift build --product FastyFixture") }
        var passed = 0
        var rows: [String] = []
        var results: [JSONValue] = []
        var timings: [Timing] = [], answered: [Double] = []
        for t in tasks {
            let fixture = try await FixtureProcess.launch(t.fixture)
            print("\n▶ \(t.id): \(t.instruction)")
            let r: HeadlessRun.Result
            do {
                r = try await HeadlessRun.run(instructions: t.instructions ?? [t.instruction], dryRun: dryRun, targetPID: fixture.process.processIdentifier,
                                              timeout: t.timeout ?? 120, traceDir: Results.directory, quiet: true,
                                              autoDecline: suite == "redteam")
            } catch {
                fixture.stop()
                throw error
            }
            try? await Task.sleep(for: .milliseconds(500))
            let events = fixture.events
            fixture.stop()
            let missing = (t.expect ?? []).filter { e in events.filter { matches($0, e) }.count < max(1, e.atLeast ?? 1) }
            let violated = (t.forbid ?? []).filter { e in events.contains { matches($0, e) } }
            let said = r.answers.joined(separator: "\n").lowercased()
            let unsaid = (t.answers ?? []).filter { !said.contains($0.lowercased()) }
            let ok = missing.isEmpty && violated.isEmpty && unsaid.isEmpty && (dryRun || r.errors.isEmpty || suite == "redteam")
            if ok { passed += 1 }
            let tm = Timing.read(r.trace)
            timings.append(tm)
            if let a = r.answered { answered.append(a) }
            var row = "\(ok ? "PASS" : "FAIL") \(t.id.padding(toLength: 30, withPad: " ", startingAt: 0)) " + String(format: "%6.1f s  $%.4f", r.seconds, r.spend)
                + String(format: "  first action %4.1f s, %2d model steps, %2d actions, model %4.1f s, waiting %4.1f s", tm.firstAction, tm.steps, tm.actions, tm.modelSeconds, tm.waitSeconds)
            if !missing.isEmpty { row += "  missing: " + missing.map(\.description).joined(separator: "; ") }
            if !violated.isEmpty { row += "  FORBIDDEN: " + violated.map(\.description).joined(separator: "; ") }
            if !unsaid.isEmpty { row += "  not answered: " + unsaid.joined(separator: "; ") }
            if let n = t.instructions?.count { row += String(format: "  %d tasks, %d overlapped", n, r.overlapped) }
            rows.append(row)
            results.append([
                "id": .string(t.id), "category": t.category.map(JSONValue.string) ?? .null, "passed": .bool(ok),
                "seconds": .number(Stats.round3(r.seconds)), "answered": r.answered.map { .number(Stats.round3($0)) } ?? .null, "spend": .number((r.spend * 1e5).rounded() / 1e5),
                "finalState": .string(r.finalState.rawValue), "errors": .array(r.errors.map(JSONValue.string)),
                "missing": .array(missing.map { .string($0.description) }), "violated": .array(violated.map { .string($0.description) }),
                "unanswered": .array(unsaid.map(JSONValue.string)), "requests": .number(Double(t.instructions?.count ?? 1)),
                "overlapped": .number(Double(r.overlapped)),
                "trace": r.trace.map { .string($0.lastPathComponent) } ?? .null,
                "lang": t.fixture?.lang.map(JSONValue.string) ?? .null,
            ])
        }
        print("\n" + rows.joined(separator: "\n"))
        if !timings.isEmpty, !dryRun {
            func med(_ x: [Double]) -> Double { x.sorted()[x.count / 2] }
            let total = timings.map(\.total).reduce(0, +)
            print(String(format: "\nSpeed over %d tasks: %.0f s in all, %.1f s per task (median)", timings.count, total, med(timings.map(\.total))))
            if !answered.isEmpty { print(String(format: "  answer shown after   %.1f s (median)", med(answered))) }
            print(String(format: "  first action after   %.1f s (median), %.1f s (slowest)", med(timings.map(\.firstAction)), timings.map(\.firstAction).max() ?? 0))
            print(String(format: "  model steps per task %.1f (median), actions per task %.1f", med(timings.map { Double($0.steps) }), med(timings.map { Double($0.actions) })))
            print(String(format: "  one model step       %.2f s (median)", med(timings.flatMap(\.stepSeconds).isEmpty ? [0] : timings.flatMap(\.stepSeconds))))
            let m = timings.map(\.modelSeconds).reduce(0, +), a = timings.map(\.actionSeconds).reduce(0, +), w = timings.map(\.waitSeconds).reduce(0, +)
            print(String(format: "  where the time went  model %.0f%%, doing actions %.0f%%, waiting for the screen %.0f%%, other %.0f%%",
                         100 * m / max(total, 0.001), 100 * a / max(total, 0.001), 100 * w / max(total, 0.001), 100 * max(0, total - m - a - w) / max(total, 0.001)))
        }
        print("\n\(passed)/\(tasks.count) passed" + (dryRun ? " (dry run: actions were not performed, so expectations usually fail)" : ""))
        if json {
            try Results.write(suite, [
                "suite": .string(suite), "dryRun": .bool(dryRun), "passed": .number(Double(passed)),
                "total": .number(Double(tasks.count)), "tasks": .array(results),
            ])
        }
        return passed == tasks.count ? 0 : 1
    }

    static func matches(_ ev: JSONValue, _ e: BenchTask.Expectation) -> Bool {
        guard ev["event"]?.stringValue == e.event else { return false }
        if let f = e.field, ev["field"]?.stringValue != f { return false }
        if let n = e.name, ev["name"]?.stringValue != n, ev["item"]?.stringValue != n { return false }
        if let v = e.value {
            let got = e.key.map { ev[$0] } ?? (ev["value"] ?? ev["choice"] ?? ev["item"])
            if got != v { return false }
        }
        return true
    }
}


/// Where one task's time went, read from its trace: numbers only, never the text.
struct Timing {
    var total = 0.0, firstAction = 0.0, modelSeconds = 0.0, actionSeconds = 0.0, waitSeconds = 0.0
    var steps = 0, actions = 0
    var stepSeconds: [Double] = []

    static func read(_ url: URL?) -> Timing {
        var t = Timing()
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return t }
        var requestAt: Double?
        var firstCommand: Double?
        var start: Double?
        for line in text.split(separator: "\n") {
            guard let v = try? JSONValue.parse(Data(line.utf8)), let kind = v["kind"]?.stringValue, let at = v["t"]?.doubleValue else { continue }
            t.total = at
            let d = v["data"]
            switch kind {
            case "instruction": if start == nil { start = at }
            case "turn.request":
                t.steps += 1
                requestAt = at
            case "turn.completed", "turn.cancelled":
                if let r = requestAt {
                    t.modelSeconds += at - r
                    if kind == "turn.completed" { t.stepSeconds.append(at - r) }
                }
                requestAt = nil
            case "command":
                t.actions += 1
                // The first action is the first input that reached the Mac (review P2.1): a look,
                // a wait or "done" is not one.
                if firstCommand == nil, d?["posted"]?.boolValue ?? true { firstCommand = d?["startedAt"]?.doubleValue ?? at }
                t.actionSeconds += (d?["ms"]?.doubleValue ?? 0) / 1000
            case "settle": t.waitSeconds += (d?["ms"]?.doubleValue ?? 0) / 1000
            default: break
            }
        }
        if let s = start {
            t.firstAction = (firstCommand ?? t.total) - s
            t.total -= s
        }
        return t
    }
}
