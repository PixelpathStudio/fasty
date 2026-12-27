import FastyPlatform
import Foundation

/// What a real run must show, read from its trace (SECOND_RUN_PLAN 3.G): whether the session
/// ended in order, every fault Fasty found in its own signals, and the facts behind the four
/// things it must know for certain. Times and counts only: nothing that was said, typed or read
/// is ever printed. `problems` lists what a healthy run does not have; any one of them makes
/// `fasty-bench health` end with a non-zero code.
public struct HealthReport: Sendable {
    public struct TaskFacts: Sendable {
        public var label: String
        public var source = ""
        public var startedAt: Double?
        public var firstActionSeconds: Double?
        /// From the end of speech, when the request was spoken.
        public var spokenFirstActionSeconds: Double?
        public var status = "unknown"
        public var handsCalls = 0
        public var plannerCalls = 0
    }

    public struct Reading: Sendable {
        public var t: Double
        public var asked: Int
        public var read: Int
        public var ms: Double
        public var tabs: Bool
        public var returned: Bool?
        public var pages: [(ms: Double, chars: Int, why: String?)]
    }

    public struct AudioThread: Sendable {
        public var stackBytes = 0.0
        public var deepestBytes = 0.0
        public var dropped = 0.0
        public var threads = 0.0
        public var callbacks = 0.0
    }

    public var records = 0
    public var seconds = 0.0
    public var endedInOrder = false
    public var faults: [(t: Double, check: String, what: String)] = []
    public var tasks: [TaskFacts] = []
    public var commandMs = 0.0
    public var waitMs = 0.0
    public var waits = 0
    public var commands = 0
    public var navWaits: [Double] = []
    public var navMisses: [String: Int] = [:]
    public var refused: [String: Int] = [:]
    public var repeatedRefusals = 0
    public var renewals = 0
    /// For each call of the hands: the share of its input that was read from the cache.
    public var cachedShares: [Double] = []
    public var inputTokens = 0
    public var cachedTokens = 0
    public var transcriptsAsked = 0
    public var transcriptsGot = 0
    public var transcriptWhy: [String: Int] = [:]
    public var voices: [String: Int] = [:]
    public var gateKinds: [String: Int] = [:]
    public var gateFailures = 0
    public var audio: [String: AudioThread] = [:]
    public var placingCalls = 0
    public var placedWithoutCall = 0
    public var plannerSeconds: [String: [Double]] = [:]
    public var plannerFailures = 0
    public var handsErrors = 0
    public var readings: [Reading] = []
    /// The time to the first action of each request that acted, without the user's own time
    /// (THIRD_RUN_PLAN K): 9 in 10 are within `SelfCheck.firstActionBudgetSeconds`.
    public var firstActions: [Double] = []
    /// The first actions over the budget, as the session itself recorded them.
    public var slowFirstActions: [(t: Double, task: String, seconds: Double, callsBefore: Int)] = []
    /// Tasks whose first call of the hands read nothing from the cache.
    public var firstCalls = 0
    public var coldFirstCalls = 0
    /// The waits of steps for the hands or an app (THIRD_RUN_PLAN D), by who could end them,
    /// and the longest one Fasty could have routed around.
    public var stepWaits: [String: Int] = [:]
    public var longestRoutableWaitMs = 0.0
    /// The longest a task waited out one blocker, the owner told (`wait` with `out`).
    public var longestWaitedOutMs = 0.0
    /// Steps that changed the user's window arrangement, by what changed (THIRD_RUN_PLAN E).
    public var windowChanges: [String: Int] = [:]
    /// The holds of the hands for the planner: how many, how many ended without it, the longest.
    public var holds = 0
    public var holdsUnmet = 0
    public var longestHoldMs = 0.0
    public var problems: [String] = []

    /// The share of first actions within the budget that a healthy run has.
    public static let firstActionShare = 0.9
    var firstActionsWithin: Int { firstActions.filter { $0 <= SelfCheck.firstActionBudgetSeconds }.count }

    /// A run whose waits take more than this share of its command time is waiting on a signal,
    /// not working (the first session: 51 s of 72 s).
    public static let maxWaitShare = 0.25
    /// The audio thread's stack must stay far from its end.
    public static let maxStackShare = 0.5

    /// Tasks that never were one: started on words that were no request, and taken back before
    /// they did anything, or while they were unseen beside the Gate's question.
    static func withdrawn(_ records: [TraceRecord]) -> Set<String> {
        Set(records.filter {
            $0.kind == "turn.takenBack" && $0.data["steps"]?.intValue == 0
                || $0.kind == "sentence" && $0.data["event"]?.stringValue == "withdrawn" && $0.data["unseen"]?.boolValue == true
        }.compactMap { $0.data["task"]?.stringValue })
    }

    public init(_ trace: [TraceRecord]) {
        records = trace.count
        seconds = trace.last?.t ?? 0
        var byLabel: [String: Int] = [:]
        func index(_ label: String) -> Int {
            if let i = byLabel[label] { return i }
            tasks.append(TaskFacts(label: label))
            byLabel[label] = tasks.count - 1
            return tasks.count - 1
        }
        let withdrawn = Self.withdrawn(trace)
        var refusedLines: [String: Int] = [:]
        var plannerAsked: [String: (t: Double, job: String)] = [:]
        for r in trace {
            let d = r.data
            let label = d["task"]?.stringValue
            switch r.kind {
            case "session.end": endedInOrder = true
            case "signal.fault":
                faults.append((r.t, d["check"]?.stringValue ?? "signal", d["what"]?.stringValue ?? ""))
            case "instruction":
                guard let label else { break }
                let i = index(label)
                if tasks[i].startedAt == nil { tasks[i].startedAt = r.t }
                tasks[i].source = d["source"]?.stringValue ?? ""
            case "task":
                guard let label else { break }
                // How it ended is the record's event when that says so (written at the end
                // itself); otherwise the state it was in.
                let event = d["event"]?.stringValue ?? ""
                tasks[index(label)].status = ["done", "incomplete"].contains(event) ? event : d["status"]?.stringValue ?? "unknown"
            case "latency.first_action":
                // Its turn is matched to a task by the command that follows; the figure itself
                // is kept with the task that has no action yet.
                if let s = d["seconds"]?.doubleValue, let i = tasks.lastIndex(where: { $0.spokenFirstActionSeconds == nil && $0.source == "voice" }) {
                    tasks[i].spokenFirstActionSeconds = s
                }
                if let s = d["systemSeconds"]?.doubleValue ?? d["seconds"]?.doubleValue { firstActions.append(s) }
            case "budget.slowFirstAction":
                slowFirstActions.append((r.t, label ?? "?", d["systemSeconds"]?.doubleValue ?? 0, d["callsBefore"]?.intValue ?? 0))
            case "wait":
                stepWaits[d["class"]?.stringValue ?? "?", default: 0] += 1
                if d["class"]?.stringValue == "routable", d["out"]?.boolValue == true {
                    longestWaitedOutMs = max(longestWaitedOutMs, d["ms"]?.doubleValue ?? 0)
                } else if d["class"]?.stringValue == "routable" { longestRoutableWaitMs = max(longestRoutableWaitMs, d["ms"]?.doubleValue ?? 0) }
            case "window.changed":
                windowChanges[d["class"]?.stringValue ?? "?", default: 0] += 1
            case "thinker.waited":
                guard ["plan", "rest", "steps"].contains(d["for"]?.stringValue ?? "") else { break }
                holds += 1
                if d["came"]?.boolValue == false { holdsUnmet += 1 }
                longestHoldMs = max(longestHoldMs, d["ms"]?.doubleValue ?? 0)
            case "command":
                commands += 1
                let ms = d["ms"]?.doubleValue ?? 0
                commandMs += ms
                if d["verb"]?.stringValue == "wait" {
                    waitMs += ms
                    waits += 1
                }
                if let label, d["posted"]?.boolValue == true {
                    let i = index(label)
                    if tasks[i].firstActionSeconds == nil, let from = tasks[i].startedAt {
                        tasks[i].firstActionSeconds = max(0, (d["startedAt"]?.doubleValue ?? r.t) - from)
                    }
                }
                let outcome = d["outcome"]?.stringValue ?? ""
                if let kind = ["stale", "occluded", "blocked", "failed", "no effect", "unsupported", "declined"].first(where: { outcome.hasPrefix($0) }) {
                    refused[kind, default: 0] += 1
                    let key = (label ?? "-") + "|" + (d["line"]?.stringValue ?? "")
                    refusedLines[key, default: 0] += 1
                    if refusedLines[key] == 2 { repeatedRefusals += 1 }
                }
            case "nav.wait":
                navWaits.append(d["ms"]?.doubleValue ?? 0)
                // A wait the owner's own words or a stop ended says nothing about the page.
                if d["met"]?.boolValue == false, d["why"]?.stringValue != "interrupted" { navMisses[d["why"]?.stringValue ?? "unknown", default: 0] += 1 }
            case "context.renewed": renewals += 1
            case "turn.completed":
                let input = d["input"]?.intValue ?? 0, cached = d["cached"]?.intValue ?? 0
                inputTokens += input
                cachedTokens += cached
                if input > 0 { cachedShares.append(Double(cached) / Double(input)) }
                if d["call"]?.intValue == 1 {
                    firstCalls += 1
                    if cached == 0, input >= SelfCheck.cacheableTokens { coldFirstCalls += 1 }
                }
                if let label { tasks[index(label)].handsCalls += 1 }
            case "error": handsErrors += 1
            case "transcript.asked":
                transcriptsAsked += 1
                if d["got"]?.boolValue == true { transcriptsGot += 1 } else { transcriptWhy[d["why"]?.stringValue ?? "no reason recorded", default: 0] += 1 }
            case "utterance":
                if let v = d["voice"]?.stringValue { voices[v, default: 0] += 1 }
                if let k = d["kind"]?.stringValue { gateKinds[k, default: 0] += 1 }
            case "gate.model": gateFailures += 1
            case "audio.thread":
                guard let name = d["stream"]?.stringValue else { break }
                var a = audio[name] ?? AudioThread()
                a.stackBytes = d["stackBytes"]?.doubleValue ?? a.stackBytes
                a.deepestBytes = max(a.deepestBytes, d["deepestBytes"]?.doubleValue ?? 0)
                a.dropped = max(a.dropped, d["dropped"]?.doubleValue ?? 0)
                a.threads = max(a.threads, d["threads"]?.doubleValue ?? 0)
                a.callbacks = max(a.callbacks, d["callbacks"]?.doubleValue ?? 0)
                audio[name] = a
            case "words.routed":
                if d["prompt"]?.stringValue != nil { placingCalls += 1 } else { placedWithoutCall += 1 }
            case "thinker.request":
                plannerAsked[label ?? "-"] = (r.t, d["job"]?.stringValue ?? "?")
            case "thinker", "thinker.failed":
                if r.kind == "thinker.failed" { plannerFailures += 1 }
                if let asked = plannerAsked.removeValue(forKey: label ?? "-") ?? (plannerAsked.count == 1 ? plannerAsked.popFirst()?.value : nil) {
                    plannerSeconds[asked.job, default: []].append(r.t - asked.t)
                }
                if r.kind == "thinker", let label { tasks[index(label)].plannerCalls += 1 }
            case "read.many":
                let pages = (d["perPage"]?.arrayValue ?? []).map { p in
                    (ms: p["ms"]?.doubleValue ?? 0, chars: p["chars"]?.intValue ?? 0, why: p["why"]?.stringValue)
                }
                readings.append(Reading(t: r.t, asked: d["asked"]?.intValue ?? 0, read: d["read"]?.intValue ?? 0, ms: d["ms"]?.doubleValue ?? 0,
                                        tabs: d["tabs"]?.boolValue ?? false, returned: d["returned"]?.boolValue, pages: pages))
            default: break
            }
        }
        // What a healthy run does not have.
        if !endedInOrder { problems.append("the session ended abruptly: the trace has no end record (a crash, or the process was killed)") }
        if !faults.isEmpty { problems.append("\(faults.count) fault(s) Fasty found in its own signals") }
        for t in tasks where t.status != "done" && !withdrawn.contains(t.label) { problems.append("task \(t.label) did not end done (\(t.status))") }
        if commandMs > 0, waitMs / commandMs > Self.maxWaitShare {
            problems.append("\(Self.percent(waitMs / commandMs)) of command time was spent in `wait` (more than \(Self.percent(Self.maxWaitShare)))")
        }
        let misses = navMisses.values.reduce(0, +)
        if misses > 0 { problems.append("\(misses) page(s) Fasty navigated to did not become ready in time") }
        if handsErrors > 0 { problems.append("\(handsErrors) call(s) of the hands failed") }
        if plannerFailures > 0 { problems.append("\(plannerFailures) call(s) of the planner failed") }
        if gateFailures > 0 { problems.append("\(gateFailures) call(s) of the \"for Fasty\" check failed") }
        if transcriptsAsked > transcriptsGot { problems.append("\(transcriptsAsked - transcriptsGot) of \(transcriptsAsked) second transcripts did not arrive") }
        for (name, a) in audio.sorted(by: { $0.key < $1.key }) {
            if a.dropped > 0 { problems.append("the \(name) audio thread dropped \(Int(a.dropped)) buffer(s)") }
            if a.stackBytes > 0, a.deepestBytes / a.stackBytes > Self.maxStackShare {
                problems.append("the \(name) audio thread used \(Self.percent(a.deepestBytes / a.stackBytes)) of its stack")
            }
        }
        for r in readings {
            if r.returned == false { problems.append("a reading of \(r.asked) page(s) did not get back to the tab it started from") }
            if r.read == 0 { problems.append("a reading of \(r.asked) page(s) read none of them") }
        }
        if renewals > 1 { problems.append("the conversation was renewed \(renewals) times") }
        if !firstActions.isEmpty, Double(firstActionsWithin) < Self.firstActionShare * Double(firstActions.count) {
            problems.append("\(firstActionsWithin) of \(firstActions.count) first action(s) came within \(Self.secs(SelfCheck.firstActionBudgetSeconds)) (fewer than 9 in 10)")
        }
        if coldFirstCalls > 0 { problems.append("\(coldFirstCalls) task(s) began with a first call of the hands that read nothing from the cache") }
        if longestRoutableWaitMs > SelfCheck.routableWaitFaultMs {
            problems.append("a step waited \(Self.secs(longestRoutableWaitMs / 1000)) for something Fasty could route around")
        }
        if longestWaitedOutMs > SelfCheck.waitedOutFaultMs {
            problems.append("a task waited \(Self.secs(longestWaitedOutMs / 1000)) for one blocker that did not let go")
        }
    }

    static func percent(_ x: Double) -> String { "\(Int((x * 100).rounded())) %" }
    static func secs(_ x: Double) -> String { String(format: "%.1f s", x) }
    static func median(_ x: [Double]) -> Double { x.isEmpty ? 0 : x.sorted()[x.count / 2] }

    /// The report in plain words.
    public var lines: [String] {
        var out: [String] = []
        out.append("Trace: \(records) records over \(Self.secs(seconds))")
        out.append("End: " + (endedInOrder ? "the session ended in order" : "ABRUPT: no end record (a crash, or the process was killed)"))
        out.append("Faults Fasty found in its own signals: \(faults.count)")
        for f in faults { out.append(String(format: "  %7.1f s  [%@] %@", f.t, f.check, f.what)) }
        out.append("Tasks: \(tasks.count)")
        for t in tasks {
            var line = "  \(t.label) (\(t.source.isEmpty ? "?" : t.source)): ended \(t.status)"
            line += ", first action " + (t.firstActionSeconds.map(Self.secs) ?? "none")
            if let s = t.spokenFirstActionSeconds { line += " (\(Self.secs(s)) after speech ended)" }
            line += ", \(t.handsCalls) hands call(s), \(t.plannerCalls) planner call(s)"
            out.append(line)
        }
        out.append("First action within \(Self.secs(SelfCheck.firstActionBudgetSeconds)): \(firstActionsWithin) of \(firstActions.count)"
            + (firstActions.isEmpty ? "" : " (slowest \(Self.secs(firstActions.max() ?? 0)))")
            + "; cold first calls of the hands: \(coldFirstCalls) of \(firstCalls)")
        for s in slowFirstActions {
            out.append(String(format: "  %7.1f s  %@: first action after %@, %d call(s) before it", s.t, s.task, Self.secs(s.seconds), s.callsBefore))
        }
        out.append("Steps that waited for the pointer, the keyboard or an app: \(stepWaits.values.reduce(0, +))"
            + (stepWaits.isEmpty ? "" : " (" + stepWaits.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "; longest Fasty could route around \(Self.secs(longestRoutableWaitMs / 1000)))"))
        out.append("Holds of the hands for the planner: \(holds), \(holdsUnmet) ended without it, longest \(Self.secs(longestHoldMs / 1000))")
        out.append("Steps that changed the window arrangement: \(windowChanges.values.reduce(0, +))"
            + (windowChanges.isEmpty ? "" : " (" + windowChanges.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")"))
        out.append("Commands: \(commands), \(Self.secs(commandMs / 1000)) in all; `wait`: \(waits), \(Self.secs(waitMs / 1000))"
            + (commandMs > 0 ? " (\(Self.percent(waitMs / commandMs)) of command time)" : ""))
        let misses = navMisses.values.reduce(0, +)
        out.append("Pages waited for: \(navWaits.count), median \(Int(Self.median(navWaits))) ms, longest \(Int(navWaits.max() ?? 0)) ms, not ready in time \(misses)"
            + (misses > 0 ? " (" + navMisses.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ") + ")" : ""))
        let refusedAll = refused.values.reduce(0, +)
        out.append("Commands that did not run as written: \(refusedAll)"
            + (refusedAll > 0 ? " (" + refused.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")" : "")
            + "; the same line refused again: \(repeatedRefusals)")
        var memory = "Memory: \(renewals) renewal(s); \(cachedShares.count) hands call(s)"
        if inputTokens > 0 {
            memory += ", \(Self.percent(Double(cachedTokens) / Double(inputTokens))) of input read from the cache (median call \(Self.percent(Self.median(cachedShares))), lowest \(Self.percent(cachedShares.min() ?? 0)), \(cachedShares.filter { $0 < 0.5 }.count) call(s) under 50 %)"
        }
        out.append(memory)
        out.append("Hands calls failed: \(handsErrors)")
        out.append("Second transcripts: asked \(transcriptsAsked), got \(transcriptsGot)"
            + (transcriptWhy.isEmpty ? "" : " (" + transcriptWhy.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ") + ")"))
        func split(_ m: [String: Int]) -> String { m.isEmpty ? "none" : m.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") }
        out.append("Voice readings: " + split(voices) + "; \"for Fasty\" decisions: " + split(gateKinds) + "; check calls failed: \(gateFailures)")
        if audio.isEmpty {
            out.append("Audio threads: no record (no microphone in this run)")
        } else {
            for (name, a) in audio.sorted(by: { $0.key < $1.key }) {
                out.append("Audio thread \(name): deepest stack \(Int(a.deepestBytes)) of \(Int(a.stackBytes)) bytes"
                    + (a.stackBytes > 0 ? " (\(Self.percent(a.deepestBytes / a.stackBytes)))" : "") + ", dropped \(Int(a.dropped)), threads \(Int(a.threads)), callbacks \(Int(a.callbacks))")
            }
        }
        out.append("Placing: \(placingCalls) call(s) made, \(placedWithoutCall) placed without a call")
        let plannerCalls = plannerSeconds.values.reduce(0) { $0 + $1.count }
        out.append("Planner: \(plannerCalls) call(s) answered or failed, \(plannerFailures) failed"
            + (plannerSeconds.isEmpty ? "" : " (" + plannerSeconds.sorted { $0.key < $1.key }.map { "\($0.key): " + $0.value.map(Self.secs).joined(separator: ", ") }.joined(separator: "; ") + ")"))
        out.append("Readings: \(readings.count)")
        for r in readings {
            let back = r.tabs ? (r.returned == true ? ", back on the start tab" : r.returned == false ? ", NOT back on the start tab" : ", no start tab") : ""
            out.append(String(format: "  %7.1f s  read %d of %d page(s) in %@%@", r.t, r.read, r.asked, Self.secs(r.ms / 1000), back))
            for (i, p) in r.pages.enumerated() {
                out.append("             page \(i + 1): \(Int(p.ms)) ms, \(p.chars) characters" + (p.why.map { ", not read: \($0)" } ?? ""))
            }
        }
        out.append(problems.isEmpty ? "HEALTHY: nothing a real run must not show" : "NOT HEALTHY: \(problems.count) thing(s) a real run must not show")
        for p in problems { out.append("  - " + p) }
        return out
    }

    public var json: JSONValue {
        func counts(_ m: [String: Int]) -> JSONValue { .object(m.mapValues { .number(Double($0)) }) }
        return [
            "records": .number(Double(records)), "seconds": .number(seconds), "endedInOrder": .bool(endedInOrder),
            "faults": .array(faults.map { ["t": .number($0.t), "check": .string($0.check), "what": .string($0.what)] }),
            "tasks": .array(tasks.map { t in
                ["task": .string(t.label), "source": .string(t.source), "status": .string(t.status),
                 "firstActionSeconds": t.firstActionSeconds.map(JSONValue.number) ?? .null,
                 "spokenFirstActionSeconds": t.spokenFirstActionSeconds.map(JSONValue.number) ?? .null,
                 "handsCalls": .number(Double(t.handsCalls)), "plannerCalls": .number(Double(t.plannerCalls))]
            }),
            "commands": .number(Double(commands)), "commandMs": .number(commandMs), "waits": .number(Double(waits)), "waitMs": .number(waitMs),
            "navWaits": .number(Double(navWaits.count)), "navMedianMs": .number(Self.median(navWaits)), "navMisses": counts(navMisses),
            "refused": counts(refused), "repeatedRefusals": .number(Double(repeatedRefusals)),
            "renewals": .number(Double(renewals)), "inputTokens": .number(Double(inputTokens)), "cachedTokens": .number(Double(cachedTokens)),
            "cachedShares": .array(cachedShares.map { .number(($0 * 1000).rounded() / 1000) }),
            "handsErrors": .number(Double(handsErrors)),
            "firstActions": .array(firstActions.map { .number($0) }), "firstActionsWithinBudget": .number(Double(firstActionsWithin)),
            "firstCalls": .number(Double(firstCalls)), "coldFirstCalls": .number(Double(coldFirstCalls)),
            "stepWaits": counts(stepWaits), "longestRoutableWaitMs": .number(longestRoutableWaitMs), "longestWaitedOutMs": .number(longestWaitedOutMs),
            "holds": .number(Double(holds)), "holdsUnmet": .number(Double(holdsUnmet)), "longestHoldMs": .number(longestHoldMs),
            "windowChanges": counts(windowChanges),
            "transcriptsAsked": .number(Double(transcriptsAsked)), "transcriptsGot": .number(Double(transcriptsGot)), "transcriptWhy": counts(transcriptWhy),
            "voices": counts(voices), "gateKinds": counts(gateKinds), "gateFailures": .number(Double(gateFailures)),
            "audio": .object(audio.mapValues { a in
                ["stackBytes": .number(a.stackBytes), "deepestBytes": .number(a.deepestBytes), "dropped": .number(a.dropped), "threads": .number(a.threads)]
            }),
            "placingCalls": .number(Double(placingCalls)), "placedWithoutCall": .number(Double(placedWithoutCall)),
            "plannerSeconds": .object(plannerSeconds.mapValues { .array($0.map { .number(($0 * 100).rounded() / 100) }) }),
            "plannerFailures": .number(Double(plannerFailures)),
            "readings": .array(readings.map { r in
                ["asked": .number(Double(r.asked)), "read": .number(Double(r.read)), "ms": .number(r.ms), "tabs": .bool(r.tabs),
                 "returned": r.returned.map(JSONValue.bool) ?? .null,
                 "perPage": .array(r.pages.map { ["ms": .number($0.ms), "chars": .number(Double($0.chars)), "why": $0.why.map(JSONValue.string) ?? .null] })]
            }),
            "problems": .array(problems.map(JSONValue.string)),
        ]
    }
}
