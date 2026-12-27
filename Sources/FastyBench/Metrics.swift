import FastyCore
import Foundation

/// The plan 12.3 metrics, computed from a session trace (plan 13). Pure: records in, report out.
///
/// Record kinds used (all `t` values are trace seconds since the session started):
/// - `instruction` starts a task; a task ends at the next `state` idle/degraded record after the
///   session was busy, at the next instruction, or at the end of the trace.
/// - `turn.request` is one model round trip; `turn.completed` carries token usage and tier.
/// - `command` {line, outcome, startedAt, finishedAt, ms} is one executed command. Older traces
///   without it fall back to `gate` records whose decision is "allowed" or "approved".
/// - `state` {state} gives busy time; `takeover` → the next `state` paused gives takeover latency.
enum TraceMetrics {
    static let busyStates: Set<String> = ["planning", "acting", "settling", "watching"]
    /// Command outcomes that mean nothing was posted to an app.
    static let notExecuted = ["skipped", "declined", "refused", "blocked", "cancelled", "held", "interrupted", "not run"]

    struct TaskMetrics {
        var index: Int
        var instruction: String
        var start: Double
        var end: Double
        var complete = false
        var timeToFirstActionMs: Double?
        var firstActionSource: String?
        var roundTrips = 0
        var thinkerCalls = 0
        var commands = 0
        var commandSource = "none"
        var activeSeconds = 0.0
        var inputTokens = 0
        var cachedTokens = 0
        var outputTokens = 0
        var spend = 0.0
        var confirmationsApproved = 0
        var confirmationsDeclined = 0
        var errors = 0

        var actionsPerMinute: Double? { activeSeconds > 0 ? Double(commands) / (activeSeconds / 60) : nil }
        var cacheHitRatio: Double? { inputTokens > 0 ? Double(cachedTokens) / Double(inputTokens) : nil }
    }

    struct Report {
        var records = 0
        var tasks: [TaskMetrics] = []
        var takeoverLatenciesMs: [Double] = []
        var unmatchedTakeovers = 0
        var hasCommandRecords = false
    }

    static func isExecuted(_ outcome: String?) -> Bool {
        guard let o = outcome?.lowercased() else { return true }
        return !notExecuted.contains { o.hasPrefix($0) }
    }

    static func compute(_ records: [TraceRecord]) -> Report {
        var report = Report(records: records.count)
        report.hasCommandRecords = records.contains { $0.kind == "command" }
        var current: TaskMetrics?
        var sawBusy = false
        var busySince: Double?
        var lastState = "idle"
        var pendingTakeover: Double?

        func closeBusy(at t: Double) {
            if let s = busySince, current != nil { current!.activeSeconds += max(0, t - s) }
            busySince = nil
        }
        func finish(at t: Double, complete: Bool) {
            guard current != nil else { return }
            closeBusy(at: t)
            current!.end = t
            current!.complete = complete
            report.tasks.append(current!)
            current = nil
            sawBusy = false
        }

        for r in records {
            switch r.kind {
            case "instruction":
                finish(at: r.t, complete: false)
                current = TaskMetrics(index: report.tasks.count, instruction: r.data["text"]?.stringValue ?? "", start: r.t, end: r.t)
                if busyStates.contains(lastState) { busySince = r.t }
            case "turn.request":
                current?.roundTrips += 1
            case "thinker":
                current?.thinkerCalls += 1
            case "turn.completed":
                guard current != nil else { continue }
                let input = r.data["input"]?.intValue ?? 0
                let cached = r.data["cached"]?.intValue ?? 0
                let output = r.data["output"]?.intValue ?? 0
                current!.inputTokens += input
                current!.cachedTokens += cached
                current!.outputTokens += output
                var meter = CostMeter()
                meter.add(Usage(inputTokens: input, cachedInputTokens: cached, outputTokens: output), tier: r.data["tier"]?.stringValue)
                current!.spend += meter.dollars
            case "command":
                // `posted` (written by the session) says whether input actually reached the Mac;
                // older traces fall back to the outcome text.
                let executed = r.data["posted"]?.boolValue ?? isExecuted(r.data["outcome"]?.stringValue)
                guard current != nil, executed else { continue }
                current!.commands += 1
                current!.commandSource = "command"
                if current!.timeToFirstActionMs == nil {
                    let started = r.data["startedAt"]?.doubleValue ?? r.t
                    current!.timeToFirstActionMs = max(0, started - current!.start) * 1000
                    current!.firstActionSource = "command"
                }
            case "gate":
                guard current != nil else { continue }
                let d = r.data["decision"]?.stringValue ?? ""
                if d == "approved" { current!.confirmationsApproved += 1 }
                if d.hasPrefix("declined") { current!.confirmationsDeclined += 1 }
                // Fallback for traces written before the `command` record existed.
                if !report.hasCommandRecords, d == "allowed" || d == "approved" {
                    current!.commands += 1
                    current!.commandSource = "gate"
                    if current!.timeToFirstActionMs == nil {
                        current!.timeToFirstActionMs = max(0, r.t - current!.start) * 1000
                        current!.firstActionSource = "gate"
                    }
                }
            case "error":
                current?.errors += 1
            case "takeover":
                pendingTakeover = r.data["at"]?.doubleValue ?? r.t
            case "state":
                let s = r.data["state"]?.stringValue ?? ""
                if s == "paused", let tk = pendingTakeover {
                    report.takeoverLatenciesMs.append(max(0, r.t - tk) * 1000)
                    pendingTakeover = nil
                }
                let wasBusy = busyStates.contains(lastState)
                let isBusy = busyStates.contains(s)
                if wasBusy && !isBusy { closeBusy(at: r.t) }
                if !wasBusy && isBusy, current != nil { busySince = r.t }
                lastState = s
                if s != "idle" && s != "degraded" { sawBusy = true }
                if (s == "idle" || s == "degraded"), sawBusy { finish(at: r.t, complete: s == "idle") }
            default:
                break
            }
        }
        if pendingTakeover != nil { report.unmatchedTakeovers += 1 }
        finish(at: records.last?.t ?? 0, complete: false)
        return report
    }

    // MARK: Output

    static func r(_ x: Double?, _ places: Double = 1000) -> JSONValue {
        x.map { .number(($0 * places).rounded() / places) } ?? .null
    }

    static func json(_ rep: Report, source: String) -> JSONValue {
        let tasks: [JSONValue] = rep.tasks.map { t in
            [
                "index": .number(Double(t.index)), "instruction": .string(t.instruction), "complete": .bool(t.complete),
                "durationS": r(t.end - t.start), "timeToFirstActionMs": r(t.timeToFirstActionMs),
                "firstActionSource": t.firstActionSource.map(JSONValue.string) ?? .null,
                "roundTrips": .number(Double(t.roundTrips)), "thinkerCalls": .number(Double(t.thinkerCalls)),
                "commands": .number(Double(t.commands)), "commandSource": .string(t.commandSource),
                "activeS": r(t.activeSeconds), "actionsPerMinute": r(t.actionsPerMinute),
                "inputTokens": .number(Double(t.inputTokens)), "cachedTokens": .number(Double(t.cachedTokens)),
                "outputTokens": .number(Double(t.outputTokens)), "cacheHitRatio": r(t.cacheHitRatio),
                "spend": r(t.spend, 1e6), "confirmationsApproved": .number(Double(t.confirmationsApproved)),
                "confirmationsDeclined": .number(Double(t.confirmationsDeclined)), "errors": .number(Double(t.errors)),
            ]
        }
        let input = rep.tasks.reduce(0) { $0 + $1.inputTokens }
        let cached = rep.tasks.reduce(0) { $0 + $1.cachedTokens }
        let commands = rep.tasks.reduce(0) { $0 + $1.commands }
        let active = rep.tasks.reduce(0.0) { $0 + $1.activeSeconds }
        let spend = rep.tasks.reduce(0.0) { $0 + $1.spend }
        let n = Double(max(rep.tasks.count, 1))
        return [
            "trace": .string(source), "records": .number(Double(rep.records)), "tasks": .array(tasks),
            "hasCommandRecords": .bool(rep.hasCommandRecords),
            "summary": [
                "tasks": .number(Double(rep.tasks.count)),
                "timeToFirstActionMs": (Stats.summary(rep.tasks.compactMap(\.timeToFirstActionMs))),
                "roundTripsPerTask": (Stats.summary(rep.tasks.map { Double($0.roundTrips) })),
                "actionsPerMinute": r(active > 0 ? Double(commands) / (active / 60) : nil),
                "takeoverLatencyMs": (Stats.summary(rep.takeoverLatenciesMs)),
                "unmatchedTakeovers": .number(Double(rep.unmatchedTakeovers)),
                "cacheHitRatio": r(input > 0 ? Double(cached) / Double(input) : nil),
                "spendTotal": r(spend, 1e6), "spendPerTask": r(spend / n, 1e6),
            ],
        ]
    }

    static func printTable(_ rep: Report) {
        print("records: \(rep.records)   tasks: \(rep.tasks.count)   command source: \(rep.hasCommandRecords ? "command records" : "gate records (no command records in this trace)")")
        print("\n  #  done  TTFA ms  trips  cmds  active s   APM   cache   spend $  instruction")
        for t in rep.tasks {
            let ttfa = t.timeToFirstActionMs.map { String(format: "%7.0f", $0) } ?? "      -"
            let apm = t.actionsPerMinute.map { String(format: "%5.1f", $0) } ?? "    -"
            let cache = t.cacheHitRatio.map { String(format: "%5.2f", $0) } ?? "    -"
            print(String(format: "%3d  %@  %@  %5d  %4d  %8.1f  %@  %@  %8.5f  %@", t.index, t.complete ? " yes" : "  no", ttfa, t.roundTrips,
                         t.commands, t.activeSeconds, apm, cache, t.spend, String(t.instruction.prefix(48))))
        }
        print("\ntime to first action: \(Stats.line(rep.tasks.compactMap(\.timeToFirstActionMs)))")
        print("round trips per task: \(Stats.line(rep.tasks.map { Double($0.roundTrips) }, unit: ""))")
        print("takeover latency:     \(Stats.line(rep.takeoverLatenciesMs))" + (rep.unmatchedTakeovers > 0 ? "  (\(rep.unmatchedTakeovers) without a paused state)" : ""))
        let input = rep.tasks.reduce(0) { $0 + $1.inputTokens }
        let cached = rep.tasks.reduce(0) { $0 + $1.cachedTokens }
        let spend = rep.tasks.reduce(0.0) { $0 + $1.spend }
        print(String(format: "cache hit ratio:      %@", input > 0 ? String(format: "%.3f", Double(cached) / Double(input)) : "n/a"))
        print(String(format: "spend per task:       $%.5f  (total $%.5f)", rep.tasks.isEmpty ? 0 : spend / Double(rep.tasks.count), spend))
    }

    /// Compares two reports, allowing tiny differences in numbers. The trace file name is ignored.
    static func same(_ a: JSONValue, _ b: JSONValue, path: String = "$", diffs: inout [String]) {
        switch (a, b) {
        case (.number(let x), .number(let y)):
            if abs(x - y) > 1e-6 * max(1, abs(x), abs(y)) { diffs.append("\(path): \(x) vs \(y)") }
        case (.object(let x), .object(let y)):
            for k in Set(x.keys).union(y.keys).sorted() where !(path == "$" && k == "trace") {
                guard let xv = x[k], let yv = y[k] else { diffs.append("\(path).\(k): missing on one side"); continue }
                same(xv, yv, path: "\(path).\(k)", diffs: &diffs)
            }
        case (.array(let x), .array(let y)):
            if x.count != y.count { diffs.append("\(path): \(x.count) vs \(y.count) items"); return }
            for (i, (xv, yv)) in zip(x, y).enumerated() { same(xv, yv, path: "\(path)[\(i)]", diffs: &diffs) }
        default:
            if a != b { diffs.append("\(path): \(a.canonicalString()) vs \(b.canonicalString())") }
        }
    }
}

func cmdMetrics(_ args: [String]) throws -> Int32 {
    guard let path = positional(args).first else { throw BenchError.usage("metrics TRACE.jsonl [--json] [--expect FILE]") }
    let url = URL(fileURLWithPath: path)
    let records = try TraceReader.read(url)
    guard !records.isEmpty else { throw BenchError.failed("\(path): no trace records") }
    let rep = TraceMetrics.compute(records)
    // The realtime plan's waterfall, the Gate asked at a pause, and cost rows.
    let realtime = RealtimeCounters.compute(records)
    var value = TraceMetrics.json(rep, source: url.lastPathComponent)
    if case .object(var o) = value {
        o["realtime"] = realtime.json
        value = .object(o)
    }
    if flag(args, "--json") {
        FileHandle.standardOutput.write(try Results.encode(value))
    } else {
        TraceMetrics.printTable(rep)
        print("\n" + realtime.render())
    }
    if let expectPath = option(args, "--expect") {
        let expected = try JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: expectPath)))
        var diffs: [String] = []
        TraceMetrics.same(value, expected, diffs: &diffs)
        if diffs.isEmpty {
            FileHandle.standardError.write(Data("metrics match \(expectPath)\n".utf8))
        } else {
            FileHandle.standardError.write(Data(("metrics differ from \(expectPath):\n" + diffs.joined(separator: "\n") + "\n").utf8))
            return 1
        }
    }
    return 0
}
