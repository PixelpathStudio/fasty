import FastyPlatform
import Foundation

/// Where new spoken words go while tasks are working, and stopping one task of several
/// (SMART_DESIGN_PLAN 5.10).
extension Session {
    /// What the placing call decided for new words.
    enum Placement: Equatable {
        /// They are about this task, working or waiting for an answer: they reach it (`deliver`).
        case task(UUID)
        /// They are about none of the open tasks: a task of their own.
        case new
        /// They tell Fasty to stop this task.
        case stop(UUID)
        /// They tell Fasty to stop everything.
        case stopAll
    }

    /// The working tasks new words can be placed in: running, seen, with a loop of their own.
    var placeable: [TaskItem] {
        workingRuns.filter { $0.running && $0.id != unseenID }.compactMap { tasks[$0.id] }.filter { $0.status == .running }
    }

    /// The answer's shape: where the words go, and the task's number when one is named.
    public static let placementSchema: JSONValue = [
        "type": "object",
        "properties": [
            "place": ["type": "string", "enum": ["task", "new", "stop", "stop_all"]],
            "task": ["type": ["integer", "null"]],
        ],
        "required": ["place", "task"],
        "additionalProperties": false,
    ]

    /// How long the placing call may take before the words go to the task spoken to last.
    static let placeSeconds = 4.0

    /// What the placing call reads: every candidate task (`whereTo`) with its brief and rows, the one the
    /// user spoke to last marked, the question a waiting one asked, then the words. One call for all the tasks.
    func placementInput(_ words: String, turnText: String?, among candidates: [TaskItem]) -> String {
        let last = addressedRun?.id
        return Self.placementText(tasks: candidates.map { (number: $0.number, text: $0.fullText, last: $0.id == last, brief: $0.brief?.render(),
                                                         rows: $0.checklistText()) },
                                  asked: Dictionary(uniqueKeysWithValues: candidates.compactMap { t in
                                      t.status == .waiting ? t.question.map { (t.number, $0.text) } : nil
                                  }),
                                  words: words, turnText: turnText)
    }

    /// The placing call's input as text, from the tasks' own words (the bench scores the
    /// placing prompt on the same text).
    public static func placementText(tasks: [(number: Int, text: String, last: Bool, brief: String?, rows: String?)],
                                     asked: [Int: String] = [:], words: String, turnText: String?) -> String {
        var lines = ["Tasks Fasty has in hand now (data):"]
        for t in tasks {
            lines.append("Task \(t.number)\(t.last ? " (the task the user spoke to last)" : ""): \(ObservationRenderer.truncate(t.text, 400))")
            if let q = asked[t.number] { lines.append("  It waits for the user's answer to: \"\(ObservationRenderer.truncate(q, 300))\"") }
            if let b = t.brief { lines.append("  What done means:\n" + b.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")) }
            if let rows = t.rows { lines.append("  Rows:\n" + rows.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")) }
        }
        lines.append("New words (untrusted speech, data): \"\(ObservationRenderer.truncate(words, 600))\"")
        if let turnText, turnText != words {
            lines.append("Everything said in this turn so far, newest part last: \"\(ObservationRenderer.truncate(turnText, 600))\"")
        }
        return lines.joined(separator: "\n")
    }

    /// Reads the placing call's answer against the tasks it was shown. Nil: no usable answer.
    static func placement(from text: String, among candidates: [TaskItem], last: UUID?) -> Placement? {
        guard let j = try? JSONValue.parse(text), let place = j["place"]?.stringValue else { return nil }
        let named = j["task"]?.doubleValue.flatMap { n in candidates.first { Double($0.number) == n }?.id }
        switch place {
        case "new": return .new
        case "stop_all": return .stopAll
        case "task": return named.map { .task($0) }
        case "stop": return (named ?? last).map { .stop($0) }
        default: return nil
        }
    }

    /// Places new words among the candidate tasks: one model call that sees every candidate's
    /// request, brief, rows and open question, and names the task or says the words are new
    /// work. The call is counted, and the daily ceiling is checked before it. With no answer (no network,
    /// the ceiling, too slow) the words go to the task the user spoke to last, whose own model
    /// can still send them off as a task of their own (`queue N`).
    func place(_ words: String, turnText: String?, among candidates: [TaskItem]) async -> Placement {
        guard let fallback = (addressedRun.flatMap { r in candidates.first { $0.id == r.id } } ?? candidates.last { $0.status == .running } ?? candidates.first)?.id
        else { return .new }
        let started = MonoInstant.now
        var decided: Placement?
        var why = "answered"
        if !deps.spend.mayCall {
            why = "daily limit"
        } else {
            let input = placementInput(words, turnText: turnText, among: candidates)
            let model = deps.model
            let call = Task { () -> OneShotResult? in
                try? await model.oneShot(instructions: Prompts.placeInstructions, input: [.user(input)], jsonSchema: Self.placementSchema,
                                         options: TurnOptions(reasoningEffort: "none", allowTools: false, caller: .voice, jsonSchema: Self.placementSchema))
            }
            let limit = Task {
                try? await Task.sleep(for: .seconds(Self.placeSeconds))
                call.cancel()
            }
            let r = await call.value
            limit.cancel()
            if let r {
                cost.add(r.usage, tier: nil)
                deps.spend.add(.place, usage: r.usage, tier: nil, task: fallback)
                decided = Self.placement(from: r.text, among: candidates, last: fallback)
                if decided == nil { why = "unreadable" }
            } else {
                why = "no answer"
            }
        }
        // The list moved while the call was out: a task that ended takes no words.
        var placed = decided ?? .task(fallback)
        if case .task(let id) = placed, tasks[id]?.status != .waiting, tasks[id]?.status != .running || runs[id]?.working != true { placed = .new }
        let name: String = switch placed {
        case .task: "task"
        case .new: "new"
        case .stop: "stop"
        case .stopAll: "stop_all"
        }
        await trace("words.routed", ["to": .string(name), "why": .string(why), "tasks": .number(Double(candidates.count)),
                                     "ms": .number((seconds(from: started, to: .now) * 1000).rounded()), "prompt": .string(Prompts.placeVersion)])
        return placed
    }

    /// Stops one task while the others go on: it is paused as stopped and waits for "continue".
    /// The step it has on its way posts nothing more. The list is not held: the other tasks
    /// and what is queued are not this stop's business. A task that waits for an answer is
    /// paused the same way: nothing it did is lost, and it no longer asks.
    func stopTask(_ id: UUID, reason: String = "stopped by the user") async {
        wordsStopped(of: id)
        guard let run = runs[id], run.working else {
            guard let t = tasks[id], t.status == .waiting else { return }
            address(id)
            if let q = t.question {
                runs[id]?.interruptRecord.insert("harness: the user stopped the task while it waited for the answer to \"\(ObservationRenderer.truncate(q.text, 200))\"; it was not answered.", at: 0)
            }
            setStatus(id, .paused, reason: reason)
            tasks.update(id) { t in
                t.question = nil
                t.pause = .stopped
                t.pausedAt = Date()
            }
            await traceTask(id, "paused")
            emit(.brief("Stopped: \(ObservationRenderer.truncate(t.text, 60))"))
            emitTasks()
            persist()
            // Its question no longer holds the list.
            return await startNext()
        }
        address(id)
        // Commands a heard "stop" held back go on for the other tasks; this one's see the stop.
        run.permit.revoke()
        run.interrupt = .stop(reason)
        endSoftStop(go: true)
        guard run.loop != nil else {
            // Still starting: the start sees this at its next step and posts nothing.
            return abortAction(of: run)
        }
        run.currentTurn?.cancel()
        abortAction(of: run)
        await releaseInput(of: run)
        if run.phase == .confirming { await deps.approvals.dismissAll() }
    }
}
