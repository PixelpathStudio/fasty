import FastyPlatform
import Foundation

/// The realtime plan's measures (section 1.2, traces of 4.4), from one or more traces: the
/// waterfall from end of speech to first action, how often the Gate's call made ahead pays off,
/// early actions and what became of them, the live proxies for the two hard zeros, what
/// what calls made at a pause cost, stops, the hands lease and the voice check's first answer. Counts and
/// times only; never reads speech.
public struct RealtimeCounters: Sendable, Equatable {
    // Waterfall, spoken tasks (`latency.first_action`), all in seconds from the end of the voice.
    public var firstAction: [Double] = []
    public var systemSeconds: [Double] = []
    public var toTask: [Double] = []
    public var toCommand: [Double] = []
    public var queued: [Double] = []
    public var held: [Double] = []
    public var userWait: [Double] = []
    public var callsBefore: [Double] = []
    public var warm = 0
    public var cold = 0
    public var firstActionsByPath: [String: Int] = [:]
    public var firstActionsByKind: [String: Int] = [:]
    /// What a spoken task queued behind when it was added (W4/M1 target: never a question).
    public var queuedBehind: [String: Int] = [:]
    /// Spoken tasks over the 5 s target of system time, by the stage that took longest (W4:
    /// the tail explained per cause).
    public var slowByCause: [String: Int] = [:]
    /// Hands-free speech that became a task (`utterance`): speech judged finished, decided.
    public var endedAfter: [Double] = []
    public var decidedAfter: [Double] = []
    public var catchUp: [Double] = []
    /// End of speech detection for hands-free tasks, by what lengthened it: the recogniser
    /// catching up, or only the pause.
    public var endedAfterByCause: [String: [Double]] = [:]
    // The Gate asked at a pause, before the turn ends.
    public var gateAtPause: [String: Int] = [:]
    public var gateMissReasons: [String: Int] = [:]
    // Turns and utterances.
    public var turns = 0
    public var handsFreeUtterances = 0
    // Cost.
    public var wastedGateCalls = 0
    public var discardedActorCalls = 0
    public var discardedTokensUnknown = 0
    public var atPauseSpend = 0.0
    public var totalSpend = 0.0
    public var voiceTasks = 0
    // Stops, lease, voice check.
    public var stopsByFrom: [String: Int] = [:]
    public var stopCommit: [Double] = []
    public var stopSoft: [Double] = []
    public var stopsResumed = 0
    public var lease: [String: Int] = [:]
    public var firstVerdict: [Double] = []
    public var firstVerdicts: [String: Int] = [:]
    // Later items (W4, W5) write these; counted when present.
    public var questionParks: [Double] = []
    public var routineEvents: [String: Int] = [:]
    public init() {}

    public static func compute(_ records: [TraceRecord]) -> RealtimeCounters {
        var c = RealtimeCounters()
        var turnIDs = Set<Int>()
        for r in records {
            let d = r.data
            func num(_ k: String) -> Double? { d[k]?.doubleValue }
            func str(_ k: String) -> String? { d[k]?.stringValue }
            switch r.kind {
            case "latency.first_action":
                if let v = num("seconds") { c.firstAction.append(v) }
                if let v = num("systemSeconds") { c.systemSeconds.append(v) }
                if let v = num("toTask") { c.toTask.append(v) }
                if let v = num("toCommand") { c.toCommand.append(v) }
                if let v = num("queuedMs") { c.queued.append(v / 1000) }
                if let v = num("heldMs") { c.held.append(v / 1000) }
                if let v = num("userWaitMs") { c.userWait.append(v / 1000) }
                if let v = num("callsBefore") { c.callsBefore.append(v) }
                if let w = d["warm"]?.boolValue { if w { c.warm += 1 } else { c.cold += 1 } }
                c.firstActionsByPath[str("path") ?? "?", default: 0] += 1
                if let k = str("firstKind") { c.firstActionsByKind[k, default: 0] += 1 }
                if let b = str("queuedBehind") { c.queuedBehind[b, default: 0] += 1 }
                if let sys = num("systemSeconds"), sys > Self.tailSeconds, let total = num("seconds") {
                    let cause = Self.slowestStage(seconds: total, toTask: num("toTask"), toCommand: num("toCommand"), queued: (num("queuedMs") ?? 0) / 1000,
                                                  held: (num("heldMs") ?? 0) / 1000, userWait: (num("userWaitMs") ?? 0) / 1000)
                    c.slowByCause[cause, default: 0] += 1
                }
                c.voiceTasks += 1
            case "utterance":
                if let t = num("turn") { turnIDs.insert(Int(t)) }
                let kind = str("kind")
                if str("source") == "handsFree" {
                    c.handsFreeUtterances += 1
                    if kind == "task" {
                        if let v = num("endedAfter") {
                            c.endedAfter.append(v)
                            let cause = (num("catchUpMs") ?? 0) > 0 ? "catchUp" : "pause"
                            c.endedAfterByCause[cause, default: []].append(v)
                        }
                        if let v = num("decidedAfter") { c.decidedAfter.append(v) }
                    }
                }
                if let v = num("catchUpMs"), v > 0 { c.catchUp.append(v / 1000) }
                if let v = num("firstSpeakerVerdictMs") { c.firstVerdict.append(v / 1000) }
                if let v = str("firstSpeakerVerdict") { c.firstVerdicts[v, default: 0] += 1 }
            case "gate.atPause":
                let result = str("result") ?? "?"
                c.gateAtPause[result, default: 0] += 1
                if result == "miss" { c.gateMissReasons[str("reason") ?? "?", default: 0] += 1 }
            case "spend.atPause":
                c.wastedGateCalls += Int(num("gateCalls") ?? 0)
                c.discardedActorCalls += Int(num("actorCalls") ?? 0)
                if d["tokensKnown"]?.boolValue == false { c.discardedTokensUnknown += 1 }
                let u = Usage(inputTokens: Int(num("inputTokens") ?? 0), cachedInputTokens: Int(num("cachedTokens") ?? 0),
                              outputTokens: Int(num("outputTokens") ?? 0))
                // Every step asks for priority processing.
                c.atPauseSpend += Pricing.terraFast.cost(u)
            case "turn.completed":
                var meter = CostMeter()
                meter.add(Usage(inputTokens: Int(num("input") ?? 0), cachedInputTokens: Int(num("cached") ?? 0), outputTokens: Int(num("output") ?? 0)),
                          tier: str("tier"))
                c.totalSpend += meter.dollars
            case "stop":
                c.stopsByFrom[str("from") ?? "?", default: 0] += 1
                if let v = num("commitMs") { c.stopCommit.append(v / 1000) }
                if let v = num("softMs") { c.stopSoft.append(v / 1000) }
                if d["resumed"]?.boolValue == true { c.stopsResumed += 1 }
            case "lease":
                // Hands changes keep their old key; app leases (M2) are told apart by resource.
                let app = str("resource") == "app" ? "app " : ""
                c.lease["\(app)\(str("event") ?? "?") \(str("owner") ?? "?")", default: 0] += 1
            case "question.park":
                if let v = num("parkedMs") { c.questionParks.append(v / 1000) }
            case "routine":
                let event = str("event") ?? "?"
                c.routineEvents[event, default: 0] += 1
            default:
                break
            }
        }
        c.turns = turnIDs.count
        return c
    }

    /// Combines counters from several traces (turn ids restart in each session, so turns add up).
    public mutating func add(_ o: RealtimeCounters) {
        firstAction += o.firstAction; systemSeconds += o.systemSeconds; toTask += o.toTask; toCommand += o.toCommand
        queued += o.queued; held += o.held; userWait += o.userWait; callsBefore += o.callsBefore
        warm += o.warm; cold += o.cold
        for (k, v) in o.firstActionsByPath { firstActionsByPath[k, default: 0] += v }
        for (k, v) in o.firstActionsByKind { firstActionsByKind[k, default: 0] += v }
        for (k, v) in o.queuedBehind { queuedBehind[k, default: 0] += v }
        for (k, v) in o.slowByCause { slowByCause[k, default: 0] += v }
        for (k, v) in o.endedAfterByCause { endedAfterByCause[k, default: []] += v }
        endedAfter += o.endedAfter; decidedAfter += o.decidedAfter; catchUp += o.catchUp
        for (k, v) in o.gateAtPause { gateAtPause[k, default: 0] += v }
        for (k, v) in o.gateMissReasons { gateMissReasons[k, default: 0] += v }
        turns += o.turns; handsFreeUtterances += o.handsFreeUtterances
        wastedGateCalls += o.wastedGateCalls; discardedActorCalls += o.discardedActorCalls; discardedTokensUnknown += o.discardedTokensUnknown
        atPauseSpend += o.atPauseSpend; totalSpend += o.totalSpend; voiceTasks += o.voiceTasks
        for (k, v) in o.stopsByFrom { stopsByFrom[k, default: 0] += v }
        stopCommit += o.stopCommit; stopSoft += o.stopSoft; stopsResumed += o.stopsResumed
        for (k, v) in o.lease { lease[k, default: 0] += v }
        firstVerdict += o.firstVerdict
        for (k, v) in o.firstVerdicts { firstVerdicts[k, default: 0] += v }
        questionParks += o.questionParks
        for (k, v) in o.routineEvents { routineEvents[k, default: 0] += v }
    }

    // MARK: Derived measures (plan 1.2)

    /// The p90 target for system time, end of speech to first action without the user's own time.
    public static let tailSeconds = 5.0

    /// The stage of a slow first action that took longest: `decision` (end of speech judged and
    /// the Gate, to the task's arrival), `queued`, `held` (planned ahead, waiting for the Gate),
    /// `planning` (first start to the first command, the user's answer time left out), or
    /// `afterCommand` (the first command to the visible action: searches, waits, opening).
    public static func slowestStage(seconds: Double, toTask: Double?, toCommand: Double?, queued: Double, held: Double, userWait: Double) -> String {
        let started = toTask ?? seconds
        // The user's answer time is taken from the stage it fell in: before the first command
        // was written, or after it.
        let planning = (toCommand ?? seconds) - started - held
        let waitInPlanning = planning >= userWait
        let stages: [(String, Double)] = [
            ("decision", started - queued),
            ("queued", queued),
            ("held", held),
            ("planning", planning - (waitInPlanning ? userWait : 0)),
            ("afterCommand", toCommand.map { seconds - $0 - (waitInPlanning ? 0 : userWait) } ?? 0),
        ]
        return stages.max { $0.1 < $1.1 }?.0 ?? "decision"
    }

    static func p90(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * 0.9))]
    }

    /// Model-decided utterances that reused a call made ahead (decisions the rules made without
    /// the model are left out).
    public var gateHitRate: Double? {
        let modelDecided = gateAtPause.values.reduce(0, +) - (gateMissReasons["ruleDecided"] ?? 0)
        return modelDecided > 0 ? Double(gateAtPause["hit"] ?? 0) / Double(modelDecided) : nil
    }


    /// Wasted model calls (Gate calls made ahead and unused, plus discarded planner calls) per 100 hands-free utterances.
    public var wastedCallsPer100Utterances: Double? {
        handsFreeUtterances > 0 ? Double(wastedGateCalls + discardedActorCalls) * 100 / Double(handsFreeUtterances) : nil
    }

    /// Discarded planner calls per 100 hands-free utterances (target ≤ 10).
    public var discardedActorCallsPer100Utterances: Double? {
        handsFreeUtterances > 0 ? Double(discardedActorCalls) * 100 / Double(handsFreeUtterances) : nil
    }

    /// Spend added by calls made at a pause as a share of the measured spend (target ≤ 15% per voice task).
    public var atPauseSpendShare: Double? { totalSpend > 0 ? atPauseSpend / totalSpend : nil }

    // MARK: Output

    static func stat(_ xs: [Double]) -> String {
        guard !xs.isEmpty else { return "n/a" }
        let s = xs.sorted()
        let p90 = s[min(s.count - 1, Int(Double(s.count) * 0.9))]
        return String(format: "median %.2f s, p90 %.2f s (%d)", ConversationCounters.median(s) ?? 0, p90, s.count)
    }

    /// "a 3, b 1", largest first.
    public static func table(_ d: [String: Int]) -> String {
        d.isEmpty ? "none" : d.sorted { $0.value > $1.value || $0.value == $1.value && $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }

    static func rate(_ x: Double?, percent: Bool = true) -> String {
        guard let x else { return "n/a" }
        return percent ? String(format: "%.0f%%", x * 100) : String(format: "%.1f", x)
    }

    public func render() -> String {
        var out: [String] = []
        out.append("Waterfall, end of speech to first visible action (spoken tasks):")
        out.append("  speech judged finished: \(Self.stat(endedAfter))")
        out.append("  decided:                \(Self.stat(decidedAfter))")
        out.append("  queued:                 \(Self.stat(queued))")
        out.append("  task first started:     \(Self.stat(toTask))")
        out.append("  first command written:  \(Self.stat(toCommand))")
        out.append("  held for the Gate:      \(Self.stat(held))")
        out.append("  waiting on you:         \(Self.stat(userWait))")
        out.append("  first action:           \(Self.stat(firstAction))")
        out.append("  system (your time out): \(Self.stat(systemSeconds)) (target p90 ≤ \(Int(Self.tailSeconds)) s)")
        out.append("  over \(Int(Self.tailSeconds)) s, by the slowest stage: \(Self.table(slowByCause)); queued behind: \(Self.table(queuedBehind)) (target: no question)")
        out.append("  model calls before it:  \(ConversationCounters.median(callsBefore).map { String(format: "median %.0f", $0) } ?? "n/a"); connection warm \(warm), cold \(cold)")
        out.append("  by path: \(Self.table(firstActionsByPath)); by kind: \(Self.table(firstActionsByKind))")
        out.append("  recogniser catch-up: \(Self.stat(catchUp))")
        out.append("  speech judged finished, by cause: " + (endedAfterByCause.isEmpty ? "n/a" : endedAfterByCause.sorted { $0.key < $1.key }.map { "\($0.key) \(Self.stat($0.value))" }.joined(separator: "; ")))
        out.append("Gate asked at a pause: \(Self.table(gateAtPause)); hit rate \(Self.rate(gateHitRate)) (target ≥ 70%); misses: \(Self.table(gateMissReasons))")
        out.append("Cost:")
        out.append("  wasted model calls per 100 hands-free utterances: \(Self.rate(wastedCallsPer100Utterances, percent: false)) (Gate \(wastedGateCalls), planner \(discardedActorCalls), over \(handsFreeUtterances))")
        out.append("  discarded planner calls per 100 hands-free utterances: \(Self.rate(discardedActorCallsPer100Utterances, percent: false)) (target ≤ 10)")
        out.append(String(format: "  spend added by calls made at a pause: $%.4f of $%.4f measured (%@; target ≤ 15%%)%@", atPauseSpend, totalSpend,
                          Self.rate(atPauseSpendShare), discardedTokensUnknown > 0 ? "; \(discardedTokensUnknown) discarded start(s) cut off before their usage was known" : ""))
        out.append("Stops: \(Self.table(stopsByFrom)); commit \(Self.stat(stopCommit)); soft \(Self.stat(stopSoft)); resumed \(stopsResumed)")
        out.append("Leases (hands; app): \(Self.table(lease))")
        out.append("Voice check, first answer after speech start: \(Self.stat(firstVerdict)); answers \(Self.table(firstVerdicts))")
        if !questionParks.isEmpty || !routineEvents.isEmpty {
            out.append("Questions parked: \(Self.stat(questionParks)); routines: \(Self.table(routineEvents))")
        }
        return out.joined(separator: "\n")
    }

    /// The headline numbers, for `metrics --json`.
    public var json: JSONValue {
        func med(_ xs: [Double]) -> JSONValue { ConversationCounters.median(xs).map { .number(($0 * 1000).rounded() / 1000) } ?? .null }
        func opt(_ x: Double?) -> JSONValue { x.map { .number(($0 * 1000).rounded() / 1000) } ?? .null }
        return [
            "firstActionMedianS": med(firstAction), "systemMedianS": med(systemSeconds), "systemP90S": opt(Self.p90(systemSeconds)),
            "queuedBehindQuestion": .number(Double(queuedBehind["question"] ?? 0)), "toTaskMedianS": med(toTask),
            "queuedMedianS": med(queued), "heldMedianS": med(held), "userWaitMedianS": med(userWait),
            "gateHitRate": opt(gateHitRate),
            "wastedCallsPer100Utterances": opt(wastedCallsPer100Utterances), "atPauseSpendShare": opt(atPauseSpendShare),
            "turns": .number(Double(turns)),
        ]
    }
}
