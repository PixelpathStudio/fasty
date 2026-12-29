import Foundation

/// Where the time of tasks went, and which stops to look the next step did not need
/// (WATCH_AND_ACT_PLAN step 1). From traces, numbers only: before and after are counted alike.
///
/// A task's time is counted for each run by itself, so tasks side by side each count. A trace from
/// before `look.use` and `no.effect` were written has shares and no stops.
public struct TraceTime: Sendable, Equatable {
    public enum Part: String, Sendable, CaseIterable { case ai, pages, hands, wait, look, other }

    public struct Stop: Sendable, Equatable {
        public var after: String, next: String, need: String
        public var avoidable: Bool
        public var seconds: Double
    }

    public var traces = 0, answers = 0
    /// Seconds of task time by part.
    public var seconds: [Part: Double] = [:]
    /// How long each part of a look lasted, in milliseconds.
    public var lookParts: [String: [Double]] = [:]
    /// Scripts that acted and ended to look, by what the next step needed.
    public var stops: [Stop] = []
    /// Steps that acted or were refused, how each ended (the word before the reason).
    public var outcomes: [String: Int] = [:]
    /// Steps called `no effect`: where the first change showed in the second after.
    public var noEffect: [String: Int] = [:]
    /// Of those, in milliseconds from the press: when the press had returned, and when it was judged.
    public var noEffectActed: [Double] = [], noEffectJudged: [Double] = []

    public var total: Double { seconds.values.reduce(0, +) }
    public func share(_ p: Part) -> Double { total > 0 ? (seconds[p] ?? 0) / total : 0 }
    public var avoidable: [Stop] { stops.filter(\.avoidable) }
    public var avoidableSeconds: Double { avoidable.map(\.seconds).reduce(0, +) }
    public var avoidableShare: Double { total > 0 ? avoidableSeconds / total : 0 }

    static func part(of verb: String) -> Part {
        switch verb {
        case "open", "readpage": .pages
        case "wait": .wait
        case "look": .look
        default: .hands
        }
    }

    public static func compute(_ traces: [[TraceRecord]]) -> TraceTime {
        var out = TraceTime()
        for records in traces { out.add(records) }
        return out
    }

    private struct Span { var from: Double, to: Double }

    /// One run's way through the trace.
    private struct Run {
        var asked: Double?
        /// When its last call was answered, and whether a look was taken since.
        var answered: Double?
        var looked = false
        var calls: [Span] = [], looks: [Span] = [], gaps: [Span] = []
        var steps: [(part: Part, span: Span)] = []
    }

    private mutating func add(_ records: [TraceRecord]) {
        traces += 1
        var runs: [String: Run] = [:]
        func key(_ r: TraceRecord) -> String? { r.data["run"]?.doubleValue.map { "\($0)" } }
        // A call's record named no run up to 1.0.4: the newest one is taken for the call that is
        // answered next. With tasks side by side that is a guess.
        var of: [Int: String] = [:], unnamed: [Int] = []
        for (i, r) in records.enumerated() {
            switch r.kind {
            case "turn.request": if let k = key(r) { of[i] = k } else { unnamed.append(i) }
            case "turn.completed": if let k = key(r), !unnamed.isEmpty { of[unnamed.removeLast()] = k }
            case "turn.cancelled": if !unnamed.isEmpty { unnamed.removeLast() }
            default: break
            }
        }
        var lastAnswered: String?
        for (i, r) in records.enumerated() {
            switch r.kind {
            case "turn.request":
                guard let k = of[i] else { continue }
                if let a = runs[k, default: Run()].answered {
                    let span = Span(from: a, to: r.t)
                    if runs[k]!.looked { runs[k]!.looks.append(span) } else { runs[k]!.gaps.append(span) }
                }
                runs[k, default: Run()].asked = r.t
                runs[k]!.answered = nil
            case "turn.completed":
                guard let k = key(r) else { continue }
                answers += 1
                if let a = runs[k]?.asked { runs[k]!.calls.append(Span(from: a, to: r.t)) }
                runs[k, default: Run()].asked = nil
                runs[k]!.answered = r.t
                runs[k]!.looked = false
                lastAnswered = k
            case "obs":
                if let k = key(r) ?? lastAnswered { runs[k]?.looked = true }
                if case .object(let parts)? = r.data["parts"] {
                    for (name, ms) in parts { if let v = ms.doubleValue { lookParts[name, default: []].append(v) } }
                }
            case "command":
                guard let k = key(r), let verb = r.data["verb"]?.stringValue else { continue }
                if let a = r.data["startedAt"]?.doubleValue, let b = r.data["finishedAt"]?.doubleValue, b > a {
                    runs[k, default: Run()].steps.append((Self.part(of: verb), Span(from: a, to: b)))
                }
                // One that was refused before it was pressed (`stale`) has neither mark, and counts.
                if let o = r.data["outcome"]?.stringValue, o != "ok" || r.data["posted"]?.boolValue == true || r.data["risk"]?.stringValue != nil {
                    outcomes[String(o.prefix { $0 != ":" }), default: 0] += 1
                }
            case "look.use":
                stops.append(Stop(after: r.data["after"]?.stringValue ?? "", next: r.data["next"]?.stringValue ?? "", need: r.data["need"]?.stringValue ?? "",
                                  avoidable: r.data["avoidable"]?.boolValue ?? false, seconds: (r.data["ms"]?.doubleValue ?? 0) / 1000))
            case "no.effect":
                let places = ["control", "near", "event", "window", "outside"]
                let moved = r.data["state"]?.stringValue.flatMap { $0 == "same" ? nil : $0 } != nil
                let seen = moved ? "the control's own state" : places.first { r.data[$0]?.doubleValue != nil } ?? "nothing"
                noEffect[seen, default: 0] += 1
                if let a = r.data["actedMs"]?.doubleValue { noEffectActed.append(a) }
                if let a = r.data["settledMs"]?.doubleValue { noEffectJudged.append(a) }
            default: break
            }
        }
        for run in runs.values {
            // A step that runs while the answer still arrives is the step's time, once.
            for (part, s) in run.steps { seconds[part, default: 0] += s.to - s.from }
            func rest(_ spans: [Span]) -> Double {
                spans.map { c in
                    let inside = run.steps.map { max(0, min($0.span.to, c.to) - max($0.span.from, c.from)) }.reduce(0, +)
                    return max(0, c.to - c.from - inside)
                }.reduce(0, +)
            }
            seconds[.ai, default: 0] += rest(run.calls)
            seconds[.look, default: 0] += rest(run.looks)
            seconds[.other, default: 0] += rest(run.gaps)
        }
    }

    public func render() -> String {
        func n(_ x: Double, _ f: String = "%.0f") -> String { String(format: f, x) }
        func mid(_ v: [Double], _ p: Double) -> String { SpeedClocks.percentile(v, p).map { n($0) } ?? "-" }
        var out = ["\(traces) trace(s), \(answers) answers, \(n(total)) s of task time"]
        let names: [Part: String] = [.ai: "the AI's answers", .pages: "opening and reading pages", .hands: "keys, clicks, other steps", .wait: "wait",
                                     .look: "looking again, to the next call", .other: "other, between two calls"]
        for p in Part.allCases { out.append("  \(names[p]!.padding(toLength: 34, withPad: " ", startingAt: 0)) \(n(seconds[p] ?? 0, "%7.1f")) s  \(n(share(p) * 100, "%5.1f")) %") }
        if !lookParts.isEmpty {
            out.append("a look, ms (typical, 9 in 10):")
            for (k, v) in lookParts.sorted(by: { $0.key < $1.key }) { out.append("  \(k.padding(toLength: 34, withPad: " ", startingAt: 0)) \(mid(v, 0.5)), \(mid(v, 0.9))") }
        }
        out.append("scripts that acted and ended to look: \(stops.count)")
        for need in StopToLook.Need.allCases {
            let s = stops.filter { $0.need == need.rawValue }
            if !s.isEmpty { out.append("  \((need.avoidable ? "avoidable: " : "needed: ") + need.rawValue)".padding(toLength: 36, withPad: " ", startingAt: 0) + " \(s.count)  \(n(s.map(\.seconds).reduce(0, +), "%.1f")) s") }
        }
        // Such a look brought either the answer or only the sight that a step had worked: which, the trace cannot say.
        let ended = stops.filter { $0.next == "done" }
        if !ended.isEmpty { out.append("  of the needed, followed by done at once: \(ended.count)  \(n(ended.map(\.seconds).reduce(0, +), "%.1f")) s") }
        out.append("avoidable stops: \(avoidable.count), \(n(avoidableSeconds, "%.1f")) s, \(n(avoidableShare * 100, "%.1f")) % of task time")
        out.append("steps that acted or were refused: " + outcomes.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        if !noEffect.isEmpty {
            out.append("no effect, and where something changed after all: " + noEffect.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
            out.append("  ms from the press: returned \(mid(noEffectActed, 0.5)), judged \(mid(noEffectJudged, 0.5))")
        }
        return out.joined(separator: "\n")
    }

    /// The same as values, for a result file.
    public var json: JSONValue {
        func r(_ x: Double) -> JSONValue { .number((x * 1000).rounded() / 1000) }
        return [
            "traces": .number(Double(traces)), "answers": .number(Double(answers)), "seconds": r(total),
            "parts": .object(Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0.rawValue, r(seconds[$0] ?? 0)) })),
            "stops": .number(Double(stops.count)), "avoidableStops": .number(Double(avoidable.count)),
            "avoidableSeconds": r(avoidableSeconds), "avoidableShare": r(avoidableShare),
            "stopsByNeed": .object(Dictionary(grouping: stops, by: \.need).mapValues { .number(Double($0.count)) }),
            "stopsThenDone": .number(Double(stops.filter { $0.next == "done" }.count)),
            "outcomes": .object(outcomes.mapValues { .number(Double($0)) }), "noEffect": .object(noEffect.mapValues { .number(Double($0)) }),
        ]
    }
}
