import FastyCore
import FastyPlatform
import Foundation
import Testing

// Realtime plan W4 (with M1): the latency tail. An open question holds up only the tasks that
// depend on the task that asked; recovered speech is decided beside the Gate and replaces a
// task's words only before its first command; a research request opens the place it names while
// its first search runs; the counters explain the tail per cause.

private func traceRecords(_ w: TraceWriter) async -> [TraceRecord] {
    (try? TraceReader.read(await w.fileURL)) ?? []
}

private func waitForTrace(_ w: TraceWriter, _ kind: String, timeout: Duration = .seconds(10)) async -> [String: JSONValue]? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let r = await traceRecords(w).first(where: { $0.kind == kind }), case .object(let o) = r.data { return o }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return nil
}

/// Waits until the condition holds (10 s at most).
private func eventually(_ ok: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
        if await ok() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

private func traceFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("fasty-w4-\(UUID().uuidString)", isDirectory: true)
}

/// Which request each model call was for, by the task line of its header.
private func requestTexts(_ c: Conversation) -> [String] {
    c.model.allRequests.map { r in
        r.compactMap { e -> String? in if case .user(let t) = e { return t } else { return nil } }.joined(separator: "\n")
    }
}

@Suite("Questions don't block unrelated work (W4/M1)", .serialized)
struct QuestionsDontBlockTests {
    @Test("\"Which Sam?\" is open; \"open my calendar\" runs at once; the question comes back after it, with its full time")
    func anIndependentTaskRunsWhileAQuestionIsOpen() async throws {
        let w = try TraceWriter(directory: traceFolder())
        let c = await Conversation(scripts: ["on o1\nask \"Which Sam?\" \"Sam A\" \"Sam B\"",
                                             "on o3\nwait ~400\nclick e2\ndone \"calendar open\"",
                                             "on o4\ndone \"emailed Sam B\""],
                                   configure: { $0.confirmations = .never }, trace: w)
        await c.session.submit("Email Sam the notes", source: .typed)
        #expect(await c.until { questions($0) == ["Which Sam?"] })
        // The asking task's script has ended; the user speaks a moment later.
        try? await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        await c.session.handle(.task(TaskRequest(text: "Open my calendar", source: .voice, spokenAt: .now)))
        // It started at once: the question did not hold it.
        #expect(await c.until { _ in c.model.allRequests.count >= 2 })
        #expect(ContinuousClock.now - started < .milliseconds(250))
        #expect(requestTexts(c)[1].contains("Open my calendar"))
        // The question is set aside while it works.
        #expect(await c.until { answers($0).contains("calendar open") })
        #expect(c.model.allRequests.count == 2, "the asking task was resumed behind the running one")
        // Then it comes back, named, and waits for its answer.
        #expect(await c.until { questions($0).contains { $0.hasPrefix("About “Email Sam the notes”") && $0.hasSuffix("Which Sam?") } })
        let park = try #require(await waitForTrace(w, "question.park"))
        #expect((park["parkedMs"]?.doubleValue ?? 0) >= 300)
        #expect(park["task"]?.stringValue == "t1")
        // Nothing answers it for the user: the task is still waiting a while later.
        try? await Task.sleep(for: .milliseconds(500))
        #expect(c.model.allRequests.count == 2, "the question was answered for the user")
        await c.session.handle(.answer(text: "Sam B", authority: .strong, source: .typed))
        #expect(await c.until { answers($0).contains("emailed Sam B") })
        // Its own conversation went on (the other task ran in its own): the answer follows the
        // result of the question it asked.
        let resumed = entriesText(c.model.allRequests[2])
        let asked = try #require(resumed.range(of: "ask \"Which Sam?\""))
        let answered = try #require(resumed.range(of: "USER: Sam B"))
        #expect(asked.upperBound <= answered.lowerBound)
        // The calendar task queued behind nothing.
        let first = try #require(await waitForTrace(w, "latency.first_action"))
        #expect(first["queuedBehind"] == .null)
        await c.expectSettled()
    }

    @Test("A request that depends on the asking task waits for the answer; the question stays open")
    func aDependentTaskWaits() async {
        let c = await Conversation(scripts: ["on o1\nask \"Which Sam?\" \"Sam A\" \"Sam B\"", "on o3\ndone \"emailed Sam B\"", "on o4\ndone \"added to calendar\""],
                                   configure: { $0.confirmations = .never })
        await c.session.submit("Email Sam the notes", source: .typed)
        #expect(await c.until { questions($0) == ["Which Sam?"] })
        await c.session.handle(.task(TaskRequest(text: "and then put it in my calendar", source: .typed, dependsOnPrevious: true)))
        // It shows on its row as coming after the asking task; no line is said for it.
        #expect(await c.until { $0.contains { if case .tasks(let t) = $0 { t.contains { $0.after == [1] && $0.status == .queued } } else { false } } })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.model.allRequests.count == 1, "the dependent task started before the answer")
        #expect(await c.session.openQuestion?.text == "Which Sam?")
        await c.session.handle(.answer(text: "Sam B", authority: .strong, source: .typed))
        #expect(await c.until { answers($0) == ["emailed Sam B", "added to calendar"] })
        await c.expectSettled()
    }
}

@Suite("The tail, per cause (W4)")
struct TailCauseTests {
    private func r(_ kind: String, _ data: [String: JSONValue], t: Double = 0) -> TraceRecord {
        TraceRecord(t: t, kind: kind, data: .object(data))
    }

    @Test func slowestStage() {
        // 8 s behind a question that ran out: queued.
        #expect(RealtimeCounters.slowestStage(seconds: 9, toTask: 8.5, toCommand: 9, queued: 8, held: 0, userWait: 0) == "queued")
        // A long search after the first command.
        #expect(RealtimeCounters.slowestStage(seconds: 9, toTask: 1, toCommand: 1.5, queued: 0, held: 0, userWait: 0) == "afterCommand")
        // The user's answer time is not the model's: 7 s of answering leaves 1 s of planning.
        #expect(RealtimeCounters.slowestStage(seconds: 11, toTask: 1, toCommand: 9, queued: 0, held: 0, userWait: 7) == "afterCommand")
        // End of speech judged late.
        #expect(RealtimeCounters.slowestStage(seconds: 6, toTask: 4.8, toCommand: 5.5, queued: 0, held: 0, userWait: 0) == "decision")
    }

    @Test("The counters use the system time (the user's answer time out) and explain the tail")
    func countersExplainTheTail() {
        let records = [
            r("latency.first_action", ["seconds": .number(15.15), "systemSeconds": .number(15.15), "toTask": .number(8.5), "toCommand": .number(9.0), "queuedMs": 8000, "heldMs": 0,
                                       "userWaitMs": 0, "queuedBehind": "question"]),
            r("latency.first_action", ["seconds": .number(17.7), "systemSeconds": .number(10.7), "toTask": .number(0.6), "toCommand": .number(1.2), "queuedMs": 0, "heldMs": 0, "userWaitMs": 7000]),
            r("latency.first_action", ["seconds": .number(2.0), "systemSeconds": .number(2.0), "toTask": .number(0.5), "toCommand": .number(1.5), "queuedMs": 0, "heldMs": 0, "userWaitMs": 0]),
            r("utterance", ["source": "handsFree", "kind": "task", "endedAfter": .number(4.62), "heldMs": 3500]),
            r("utterance", ["source": "handsFree", "kind": "task", "endedAfter": .number(0.9)]),
            r("recovery.late", ["reason": "started"]),
            r("recovery.replaced", [:]),
        ]
        let c = RealtimeCounters.compute(records)
        #expect(c.slowByCause == ["queued": 1, "afterCommand": 1])
        #expect(c.queuedBehind == ["question": 1])
        #expect(c.endedAfterByCause["pause"]?.sorted() == [0.9, 4.62])
        #expect(c.json["queuedBehindQuestion"]?.doubleValue == 1)
        #expect(c.json["systemP90S"]?.doubleValue == 15.15)
        let conversation = ConversationCounters.compute(records)
        #expect(conversation.firstActionSeconds == [15.15, 10.7, 2.0])
        #expect(conversation.render().contains("your answer time left out"))
    }
}
