import FastyCore
import Foundation

/// The judge of the owner's turn (final plan 4.2; THIRD_RUN_PLAN B, C) on the cloud model: said
/// to Fasty, finished or not, what it is to the work in hand, and the status sentence. Only speech
/// that reached the model step is sent: never another person's or the Mac's own sound, and only
/// the utterance and short context, never audio.
public struct CloudGateClassifier: GateClassifier {
    let link: any ModelLink
    /// Past this the Gate uses its rules alone. Always leaves the second request time to answer.
    let budget: Duration
    /// With no answer by then, the same request goes again and the first answer wins (21 Dec: one
    /// slow reply ran the whole 2.5 s budget and the request ran with limited rights). At the
    /// measured slow answer (90th percentile, about 2.2 s), so only a slow one is asked twice
    /// (VISIBLE_MULTITASK_PLAN 8).
    let hedgeAfter: Duration
    /// Each request is counted here, and none is made at the daily ceiling (SMART_DESIGN_PLAN
    /// 5.14): the Gate then decides with its rules alone.
    let spend: SpendBook?

    /// Told why no answer came ("timeout", "cancelled" when the guess was no longer wanted, or
    /// the error), for the trace. Never the speech.
    let onFailure: (@Sendable (String) -> Void)?
    /// Told how long an answer took, whether the second request gave it, and where the
    /// request's time went (waiting, connecting, the first byte), for the trace.
    let onAnswer: (@Sendable (_ seconds: Double, _ hedged: Bool, _ timing: CallTiming?) -> Void)?
    /// Told how long making the call ready took, for the trace.
    let onWarm: (@Sendable (_ seconds: Double, _ timing: CallTiming?) -> Void)?

    /// What the second request needs to answer: the measured usual answer (23 Dec traces,
    /// 1.2–1.8 s). The budget leaves it that long after it goes, so a first request that stalls
    /// is answered by the second instead of running out the budget (23 Dec 14:21: the backup
    /// went at 2.2 s into a 2.5 s budget, had 0.3 s, and a request was dropped as "model failed").
    public static let backupAnswer: Duration = .milliseconds(1300)

    /// `budget` nil: `hedgeAfter + backupAnswer`. Only a failure waits that long; an answer ends
    /// the call when it comes.
    public init(link: any ModelLink, spend: SpendBook? = nil, budget: Duration? = nil, hedgeAfter: Duration = .milliseconds(2200),
                onFailure: (@Sendable (String) -> Void)? = nil, onAnswer: (@Sendable (Double, Bool, CallTiming?) -> Void)? = nil,
                onWarm: (@Sendable (Double, CallTiming?) -> Void)? = nil) {
        self.link = link
        self.spend = spend
        self.budget = budget ?? hedgeAfter + Self.backupAnswer
        self.hedgeAfter = hedgeAfter
        self.onFailure = onFailure
        self.onAnswer = onAnswer
        self.onWarm = onWarm
    }

    static let options = TurnOptions(reasoningEffort: "none", allowTools: false, priority: true, caller: .voice)

    /// What the call is made ready with: the question's own instructions and answer shape, on
    /// an input with no speech in it. The same request as the real one in everything the
    /// connection and the server prepare for; its answer is not used.
    static let warmInput = GateModelInput(utterance: "", tasks: [], openQuestion: nil, frontApp: nil, windowTitle: nil, engaged: false)

    /// Speech started (SECOND_RUN_PLAN 3.E): the same call the question makes goes once with no
    /// speech in it, so the question at the first pause finds the connection open and the model
    /// ready. Counted like any call, and not made at the daily ceiling.
    public func warm() async {
        guard spend?.mayCall != false else { return }
        let started = ContinuousClock.now
        do {
            var options = Self.options
            options.maxOutputTokens = 32
            let r = try await link.oneShot(instructions: GateModelInput.instructions, input: [.user(Self.warmInput.render())],
                                           jsonSchema: Self.schema, options: options)
            spend?.add(.gate, usage: r.usage, tier: "priority")
            let elapsed = ContinuousClock.now - started
            onWarm?(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18, r.timing)
        } catch {
            onFailure?("warm: " + String(String(describing: error).prefix(160)))
        }
    }

    public static let schema: JSONValue = [
        "type": "object",
        "properties": [
            "for_fasty": ["type": "string", "enum": ["yes", "likely", "no"]],
            "finished": ["type": "string", "enum": ["complete", "more_coming"]],
            "relation": ["type": "string", "enum": ["new_request", "adds", "corrects", "question", "no_request_yet", "not_for_fasty", "answers"]],
            "explanation": ["type": "string", "enum": .array(ExplanationReading.allCases.map { .string($0.rawValue) })],
            "status": ["type": "string"],
        ],
        "required": ["for_fasty", "finished", "relation", "explanation", "status"],
        "additionalProperties": false,
    ]

    public func classify(_ input: GateModelInput) async -> ForFasty? {
        await judge(input)?.forFasty
    }

    public func judge(_ input: GateModelInput) async -> GateAnswer? {
        let link = self.link
        let spend = self.spend
        // Not asked at the daily ceiling. That is the owner's limit, not a failure of the check;
        // the session tells and records it (`limit.daily`).
        if spend?.mayCall == false { return nil }
        let text = input.render()
        let started = ContinuousClock.now
        // One request; a second one after `hedgeAfter`; the first understood answer wins and the
        // other is cancelled. Nothing past `budget`.
        let result: (GateAnswer, Bool, CallTiming?)? = await withTaskGroup(of: (GateAnswer?, Bool, String?, CallTiming?).self) { group in
            group.addTask { await Self.ask(link, text, hedged: false, spend: spend) }
            group.addTask { [hedgeAfter] in
                try? await Task.sleep(for: hedgeAfter)
                if Task.isCancelled { return (nil, true, nil, nil) }
                return await Self.ask(link, text, hedged: true, spend: spend)
            }
            group.addTask { [budget] in
                try? await Task.sleep(for: budget)
                return (nil, false, Task.isCancelled ? nil : "timeout", nil)
            }
            var failure: String?
            var finished = 0
            for await (out, hedged, why, timing) in group {
                if let out {
                    group.cancelAll()
                    return (out, hedged, timing)
                }
                if why == "timeout" { failure = "timeout"; group.cancelAll(); break }
                if let why, failure == nil { failure = why }
                finished += 1
                // Both requests failed outright: no reason to wait for the budget.
                if finished >= 2, failure != nil, failure != "timeout" { group.cancelAll(); break }
            }
            // A guess dropped because the speech went on is cancelled, not timed out.
            onFailure?(Task.isCancelled ? "cancelled" : failure ?? "timeout")
            return nil
        }
        guard let (out, hedged, timing) = result else { return nil }
        let elapsed = ContinuousClock.now - started
        onAnswer?(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18, hedged, timing)
        return out
    }

    /// One request. Returns the answer, or why there is none (nil when cancelled).
    private static func ask(_ link: any ModelLink, _ text: String, hedged: Bool, spend: SpendBook?) async -> (GateAnswer?, Bool, String?, CallTiming?) {
        do {
            let r = try await link.oneShot(instructions: GateModelInput.instructions, input: [.user(text)], jsonSchema: schema, options: options)
            spend?.add(.gate, usage: r.usage, tier: "priority")
            guard let data = r.text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let out = parse(o) else { return (nil, hedged, "answer not understood", r.timing) }
            return (out, hedged, nil, r.timing)
        } catch {
            return (nil, hedged, Task.isCancelled ? nil : "error: " + String(String(describing: error).prefix(160)), nil)
        }
    }

    /// The answer as the session reads it. Only `for_fasty` must be there: a field that is
    /// missing or not one of its values is left unknown, and the safe defaults stand for it.
    static func parse(_ o: [String: Any]) -> GateAnswer? {
        guard let forFasty = (o["for_fasty"] as? String).flatMap(ForFasty.init(rawValue:)) else { return nil }
        var a = GateAnswer(forFasty: forFasty)
        switch o["finished"] as? String {
        case "complete": a.finished = true
        case "more_coming": a.finished = false
        default: break
        }
        a.relation = (o["relation"] as? String).flatMap(TurnRelation.init(rawValue:))
        a.explanation = (o["explanation"] as? String).flatMap(ExplanationReading.init(rawValue:))
        a.status = ((o["status"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return a
    }
}
