import FastyPlatform
import Foundation

/// The conversation plan's counters (section 8), from one or more traces: utterances by Gate
/// decision, tasks by final status, cancelled model calls and why, end of speech to first
/// action, clicks and keys at the settle limit, repeated identical commands, model calls per
/// task and false pauses. Never reads the text of speech.
public struct ConversationCounters: Sendable, Equatable {
    public var utterancesByKind: [String: Int] = [:]
    public var utterancesByRule: [String: Int] = [:]
    public var tasksByStatus: [String: Int] = [:]
    public var cancelledCalls: [String: Int] = [:]
    /// End of speech to first action without the user's own time (a question waiting on them):
    /// `systemSeconds`, or `seconds` in traces written before it existed.
    public var firstActionSeconds: [Double] = []
    /// Stages of end of speech to first action, for spoken tasks: speech judged finished, decided,
    /// task started, first command complete.
    public var endedAfter: [Double] = []
    public var decidedAfter: [Double] = []
    public var toTask: [Double] = []
    public var toCommand: [Double] = []
    public var quickActions = 0
    public var quickActionsAtLimit = 0
    public var repeatedCommands = 0
    public var commands = 0
    public var modelCallsPerTask: [Int] = []
    public var halts = 0
    public var falsePauses = 0
    public var questionsParked = 0
    public var amendments = 0

    public init() {}

    static let quickVerbs: Set<String> = ["click", "dclick", "rclick", "key"]

    public static func compute(_ records: [TraceRecord]) -> ConversationCounters {
        var c = ConversationCounters()
        var finalStatus: [String: String] = [:]
        var turnsByTask: [String: Int] = [:]
        var lastCommand: String?
        for r in records {
            let d = r.data
            switch r.kind {
            case "utterance":
                c.utterancesByKind[d["kind"]?.stringValue ?? "?", default: 0] += 1
                c.utterancesByRule[d["rule"]?.stringValue ?? "?", default: 0] += 1
                if d["kind"]?.stringValue == "task", d["source"]?.stringValue == "handsFree" {
                    if let v = d["endedAfter"]?.doubleValue { c.endedAfter.append(v) }
                    if let v = d["decidedAfter"]?.doubleValue { c.decidedAfter.append(v) }
                }
            case "task":
                guard let label = d["task"]?.stringValue else { break }
                // Task labels restart at t1 each session; files are read one at a time, in order.
                finalStatus[label] = d["status"]?.stringValue ?? "?"
                if let turns = d["turns"]?.doubleValue { turnsByTask[label] = Int(turns) }
            case "instruction":
                lastCommand = nil
            case "turn.cancelled":
                c.cancelledCalls[d["reason"]?.stringValue ?? "?", default: 0] += 1
            case "latency.first_action":
                if let s = d["systemSeconds"]?.doubleValue ?? d["seconds"]?.doubleValue { c.firstActionSeconds.append(s) }
                if let v = d["toTask"]?.doubleValue { c.toTask.append(v) }
                if let v = d["toCommand"]?.doubleValue { c.toCommand.append(v) }
            case "settle":
                if let v = d["verb"]?.stringValue, quickVerbs.contains(v) {
                    c.quickActions += 1
                    if d["settled"]?.boolValue == false { c.quickActionsAtLimit += 1 }
                }
            case "command":
                guard let line = d["line"]?.stringValue else { break }
                if line.hasPrefix("on ") || line.hasPrefix("say ") { break }
                c.commands += 1
                if line == lastCommand { c.repeatedCommands += 1 }
                lastCommand = line
            case "control":
                if d["kind"]?.stringValue == "halt" { c.halts += 1 }
            case "halt.resumed":
                if d["changed"]?.boolValue == false { c.falsePauses += 1 }
            case "question.parked", "question.park":
                c.questionsParked += 1
            case "amend":
                c.amendments += 1
            default:
                break
            }
        }
        for (_, s) in finalStatus { c.tasksByStatus[s, default: 0] += 1 }
        c.modelCallsPerTask = turnsByTask.values.sorted()
        return c
    }

    /// Combines counters from several traces.
    public mutating func add(_ o: ConversationCounters) {
        for (k, v) in o.utterancesByKind { utterancesByKind[k, default: 0] += v }
        for (k, v) in o.utterancesByRule { utterancesByRule[k, default: 0] += v }
        for (k, v) in o.tasksByStatus { tasksByStatus[k, default: 0] += v }
        for (k, v) in o.cancelledCalls { cancelledCalls[k, default: 0] += v }
        firstActionSeconds += o.firstActionSeconds
        endedAfter += o.endedAfter
        decidedAfter += o.decidedAfter
        toTask += o.toTask
        toCommand += o.toCommand
        quickActions += o.quickActions
        quickActionsAtLimit += o.quickActionsAtLimit
        repeatedCommands += o.repeatedCommands
        commands += o.commands
        modelCallsPerTask += o.modelCallsPerTask
        halts += o.halts
        falsePauses += o.falsePauses
        questionsParked += o.questionsParked
        amendments += o.amendments
    }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    public func render() -> String {
        func table(_ d: [String: Int]) -> String {
            d.isEmpty ? "  (none)" : d.sorted { $0.value > $1.value }.map { "  \($0.key): \($0.value)" }.joined(separator: "\n")
        }
        var out = ["Utterances by Gate decision:", table(utterancesByKind), "Utterances by rule:", table(utterancesByRule),
                   "Tasks by final status:", table(tasksByStatus), "Model calls cancelled, by reason:", table(cancelledCalls)]
        if let m = Self.median(firstActionSeconds) {
            let p90 = firstActionSeconds.sorted()[min(firstActionSeconds.count - 1, Int(Double(firstActionSeconds.count) * 0.9))]
            out.append(String(format: "End of speech to first action, your answer time left out: median %.2f s, p90 %.2f s (%d tasks)", m, p90, firstActionSeconds.count))
            let stages = [("speech judged finished", endedAfter), ("decided", decidedAfter), ("task started", toTask), ("first command written", toCommand)]
                .compactMap { name, xs in Self.median(xs).map { String(format: "%@ %.2f s", name, $0) } }
            if !stages.isEmpty { out.append("  medians from the end of speech: " + stages.joined(separator: ", ")) }
        } else {
            out.append("End of speech to first action: no data")
        }
        if quickActions > 0 {
            out.append(String(format: "Clicks and keys at the settle limit: %d of %d (%.0f%%)", quickActionsAtLimit, quickActions,
                              100 * Double(quickActionsAtLimit) / Double(quickActions)))
        }
        out.append("Repeated identical commands: \(repeatedCommands) of \(commands)")
        if let m = Self.median(modelCallsPerTask.map(Double.init)) {
            out.append(String(format: "Model calls per task: median %.1f, total %d over %d tasks", m, modelCallsPerTask.reduce(0, +), modelCallsPerTask.count))
        }
        out.append("Halts: \(halts), false pauses (continue with no change): \(falsePauses)")
        out.append("Amendments: \(amendments), questions parked: \(questionsParked)")
        return out.joined(separator: "\n")
    }
}

/// One labelled utterance for the Gate's kind accuracy (plan 8). Stays local.
public struct LabelledUtterance: Codable, Sendable {
    public var text: String
    /// pushToTalk, handsFree, typed
    public var source: String
    /// open (older sets also say nameOnly, read as open)
    public var mode: String
    public var engaged: Bool?
    public var taskRunning: Bool?
    public var acting: Bool?
    public var question: String?
    public var audioRisk: Bool?
    /// Whose voice the check heard: me (default), other, unsure, unknown.
    public var speaker: String?
    /// Another person spoke in the last 10 seconds (you are talking with someone).
    public var conversation: Bool?
    /// The expected kind (GateKind raw value).
    public var expect: String
    public var note: String?

    /// Runs the case through a fresh Gate and returns the kind it decided.
    /// Apps a typical Mac has, so the sets also check that opening an installed app at once
    /// never takes ambient speech.
    public func run(classifier: (any GateClassifier)?) async -> GateDecision {
        let g = Gate(classifier: classifier)
        if engaged == true { await g.noteAddressed() }
        let src = UtteranceSource(rawValue: source) ?? .handsFree
        let ctx = GateContext(mode: FastyCore.ListeningMode(rawValue: mode) ?? .open, acting: acting ?? false,
                              taskRunning: taskRunning ?? false,
                              openQuestion: question.map { OpenQuestion(text: $0, kind: .model) }, audioRisk: audioRisk ?? false,
                              speaker: SpeakerMatch(rawValue: speaker ?? "me") ?? .me, conversation: conversation ?? false)
        return await g.decide(Utterance(text: text, source: src), context: ctx)
    }
}
