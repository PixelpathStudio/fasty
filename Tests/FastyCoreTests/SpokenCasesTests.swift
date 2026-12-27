import FastyCore
import FastyPlatform
import Foundation
import Testing

// Final plan, step 0: spoken test cases and timing. Timed speech (words with the audio time each
// ends at) goes through the real listening pipeline, the real Gate rules and a real session on a
// fake Mac, with a scripted task model: no microphone and no model call. Every case writes a
// trace, and the section 9 clocks are read back from it.

/// One spoken case end to end: the pipeline driver carrying out its actions on a live session.
struct Spoken {
    var driver: PipelineDriver
    let c: Conversation
    let trace: TraceWriter

    init(scripts: [String], handsFree: Bool, gateModel: ScriptedGateModel? = nil,
         configure: @escaping (inout SessionConfig) -> Void = { _ in }) async throws {
        trace = try TraceWriter(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fasty-spoken-\(UUID().uuidString)", isDirectory: true))
        c = await Conversation(scripts: scripts, configure: {
            $0.confirmations = .never
            configure(&$0)
        }, trace: trace)
        driver = await PipelineDriver(model: gateModel, handsFree: handsFree)
        driver.live = c.session
        driver.context.hasVoiceProfile = true
        driver.context.speaker = .me
    }

    /// Holds the talk key, says the words, and lets go; waits for the press to be handed over.
    mutating func pushToTalk(_ script: PartialScript) async {
        await driver.send(.keyDown)
        if driver.context.handsFree { await driver.fire(.pushToTalkHold) }
        for p in script.partials { await driver.send(.partial(p)) }
        await driver.send(.segment(script.segment(), voiceEndedAt: .now))
        await driver.send(.keyUp)
        await driver.settleLive(within: 3)
    }

    /// Says the words hands-free, in the user's voice.
    mutating func say(_ script: PartialScript) async {
        await driver.send(.speechStarted)
        for p in script.partials { await driver.send(.partial(p)) }
        await driver.send(.voiceActivity(false))
        await driver.send(.voiceEnded(script.text))
        await driver.send(.segment(script.segment(), voiceEndedAt: .now))
        await driver.settleLive(within: 3)
    }

    /// The panel draws: every row change gets its `clock` record.
    func draw() async { await c.session.rowsDrawn() }

    func records() async -> [TraceRecord] { (try? TraceReader.read(await trace.fileURL)) ?? [] }

    func clocks() async -> SpeedClocks { SpeedClocks.compute([await records()]) }
}

extension SpeedClocks {
    func row(_ name: String) -> Row? { rows.first { $0.name == name } }
}

@Suite("Spoken cases and the speed clocks (final plan, step 0)", .serialized)
struct SpokenCasesTests {
    @Test("Push-to-talk, a simple command: the trace gives end of speech to first action, the row, the end, all tied to the turn")
    func pushToTalkSimpleCommand() async throws {
        var s = try await Spoken(scripts: ["on o1\nclick e2\ndone \"Made it bold\""], handsFree: false)
        await s.pushToTalk(PartialScript("make@0.3 the@0.5 title@0.8 bold@1.1"))
        await s.draw()
        #expect(await s.c.until { answers($0) == ["Made it bold"] })
        await s.c.expectSettled()
        let records = await s.records()
        // The request's records carry the same turn; the command names its task, revision and run.
        let utterance = try #require(records.first { $0.kind == "utterance" })
        let turn = try #require(utterance.data["turn"]?.doubleValue)
        #expect(utterance.data["source"]?.stringValue == "pushToTalk")
        #expect(utterance.data["voiceStartedBefore"] != nil && utterance.data["firstPartialMs"] != nil && utterance.data["gateMs"] != nil)
        let first = try #require(records.first { $0.kind == "latency.first_action" })
        #expect(first.data["turn"]?.doubleValue == turn)
        let command = try #require(records.first { $0.kind == "command" && $0.data["verb"]?.stringValue == "click" })
        #expect(command.data["task"]?.stringValue == "t1" && command.data["rev"]?.doubleValue == 0 && command.data["run"]?.doubleValue == 1)
        #expect(command.data["turn"]?.doubleValue == turn)
        let grant = try #require(command.data["grantAt"]?.doubleValue), posted = try #require(command.data["postedAt"]?.doubleValue)
        #expect(grant <= posted && posted <= (command.data["finishedAt"]?.doubleValue ?? 0))
        let done = try #require(records.first { $0.kind == "task" && $0.data["event"]?.stringValue == "done" })
        #expect(done.data["turn"]?.doubleValue == turn && done.data["sinceSpoken"] != nil)
        let clocks = await s.clocks()
        #expect(clocks.row("End of speech → first action, push-to-talk")?.values.count == 1)
        #expect(clocks.row("End of speech → first action, hands-free")?.values.isEmpty == true)
        #expect(clocks.row("A task finishes, from the end of speech")?.values.count == 1)
        #expect(clocks.row("To-do rows appear, from the end of speech")?.values.count == 1)
        #expect(clocks.row("First word → draft line drawn")?.values.count == 1)
        #expect(clocks.row("Failed or stale commands")?.figure == 0)
        #expect(clocks.requests == 1 && clocks.neverActed == 0)
        print(clocks.render())
    }

    @Test("Several requests in one breath, hands-free: one request reaches the task model with every part, and its clocks are measured")
    func severalRequestsInOneBreath() async throws {
        var s = try await Spoken(scripts: ["on o1\nclick e2\nset e1 \"Ada\"\nclick e3\ndone \"All three done\""],
                                   handsFree: true, gateModel: ScriptedGateModel())
        await s.say(PartialScript("make@0.3 the@0.5 title@0.8 bold@1.1 then@1.4 fill@1.7 in@1.9 the@2.0 name@2.3 and@2.6 send@2.9 it@3.1"))
        await s.draw()
        #expect(await s.c.until { answers($0) == ["All three done"] })
        await s.c.expectSettled()
        // The three parts are one task; it needed no thought, so it has no rows.
        #expect(s.c.lastTasks().count == 1)
        #expect(s.c.lastTasks().first?.parts.isEmpty == true)
        let clocks = await s.clocks()
        #expect(clocks.row("End of speech → first action, hands-free")?.values.count == 1)
        #expect(clocks.row("A task finishes, from the end of speech")?.values.count == 1)
        #expect(clocks.requests == 1 && clocks.neverActed == 0)
        print(clocks.render())
    }

    @Test("Speech over a running task: the new words reach the running task at its next command, and the row update is timed")
    func speechOverARunningTask() async throws {
        var s = try await Spoken(scripts: ["on o1\nwait ~900\nclick e3\ndone \"sent\"",
                                           "on o2\nset e1 \"Ada\"\nclick e3\ndone \"Filled in the name and sent\""],
                                 handsFree: false)
        await s.pushToTalk(PartialScript("send@0.3 the@0.5 form@0.8"))
        #expect(await s.c.until { _ in s.c.model.allRequests.count == 1 })
        await s.draw()
        await s.pushToTalk(PartialScript("also@0.3 fill@0.6 in@0.8 the@0.9 name@1.2"))
        await s.draw()
        #expect(await s.c.until { answers($0) == ["Filled in the name and sent"] })
        await s.c.expectSettled()
        // The words joined the running task as an addition to its request: the send planned before them
        // did not run then; the only send came after the name, in the script written with them.
        let acted = await s.c.input.actions
        #expect(acted.count == 2)
        if acted.count == 2 {
            if case .setValue = acted[0] {} else { Issue.record("the name was not first: \(acted)") }
            if case .click = acted[1] {} else { Issue.record("the send was not second: \(acted)") }
        }
        #expect(s.c.toolOutputs(request: 1).contains("addition 1 to this task"))
        #expect(s.c.lastTasks().first?.parts.isEmpty == true, "the words made a row")
        #expect(s.c.lastTasks().first?.status == .done)
        #expect(s.c.toolOutputs(request: 1).contains("fill in the name"))
        let records = await s.records()
        #expect(records.contains { $0.kind == "clock" && $0.data["event"]?.stringValue == "rowUpdated" && $0.data["rev"]?.doubleValue == 1 })
        // The command that ran after the change says which revision it was planned for.
        let set = try #require(records.first { $0.kind == "command" && $0.data["verb"]?.stringValue == "set" })
        #expect(set.data["rev"]?.doubleValue == 1)
        let clocks = await s.clocks()
        #expect((clocks.row("A correction or decision → row updated")?.values.count ?? 0) >= 2)
        print(clocks.render())
    }

    @Test("Speech that was not for Fasty leaves no words in the trace, whatever the setting")
    func backgroundSpeechLeavesNoWords() async throws {
        var s = try await Spoken(scripts: [], handsFree: true, gateModel: ScriptedGateModel(answers: [
            "the quarterly numbers look fine to me": ForFasty.no,
        ]))
        s.driver.context.speechInTraces = true
        await s.say(PartialScript("the@0.2 quarterly@0.6 numbers@0.9 look@1.1 fine@1.4 to@1.5 me@1.7"))
        let text = try String(contentsOf: await s.trace.fileURL, encoding: .utf8)
        #expect(text.contains("\"kind\":\"ignore\""))
        #expect(!text.contains("quarterly"))
        // The first call may be prepared unseen beside the Gate's question (SMART_DESIGN_PLAN
        // 5.12); the Gate's no withdraws it. Nothing is done, shown or kept.
        #expect(s.c.model.allRequests.count <= 1)
        #expect(await s.c.input.actions.isEmpty)
        #expect(s.c.lastTasks().isEmpty)
        #expect(await s.c.session.taskSummaries.isEmpty)
    }

    @Test("Push-to-talk with a pause: the task starts on the words so far, the app opens while the key is held, the rest waits for the release; one model call, no Gate call")
    func pushToTalkStartsAtThePause() async throws {
        var s = try await Spoken(scripts: ["on o1\n" + #"open app "Notes""# + "\nkey cmd+down\n" + #"done "At the end""#], handsFree: false)
        let script = PartialScript("open@0.3 Notes@0.6 and@0.8 scroll@1.1 to@1.2 the@1.3 end@1.6")
        await s.driver.send(.keyDown)
        for p in script.partials { await s.driver.send(.partial(p)) }
        // A pause, the key still held.
        await s.driver.send(.voiceEnded(script.text))
        #expect(s.driver.pipeline.startedWhileSpeaking)
        let input = s.c.input
        for _ in 0..<150 where await input.actions.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(await input.actions.contains { if case .open = $0 { true } else { false } })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await s.c.session.sentenceOpen)
        #expect(await input.actions.count == 1, "something other than the open was posted before the release")
        #expect(s.c.lastTasks().map(\.status) == [.running])
        // The release: the sentence ends, and the rest runs.
        await s.driver.send(.segment(script.segment(), voiceEndedAt: .now))
        await s.driver.send(.keyUp)
        await s.driver.settleLive(within: 3)
        #expect(await s.c.until { answers($0) == ["At the end"] })
        #expect(await input.actions.count == 2)
        #expect(s.c.model.allRequests.count == 1)
        #expect(s.c.lastTasks().count == 1)
        let records = await s.records()
        #expect(records.contains { $0.kind == "sentence" && $0.data["event"]?.stringValue == "start" })
        #expect(records.contains { $0.kind == "sentence" && $0.data["event"]?.stringValue == "end" })
        #expect(!records.contains { $0.kind == "gate.speculation" })
        await s.c.expectSettled()
    }

    @Test("The clocks report typical and 9-in-10 values, by mode, and counts requests that never acted")
    func clocksReport() {
        func rec(_ t: Double, _ kind: String, _ data: [String: JSONValue]) -> TraceRecord { TraceRecord(t: t, kind: kind, data: .object(data)) }
        var records: [TraceRecord] = []
        for (i, s) in [0.8, 1.0, 1.2, 1.4, 3.0].enumerated() {
            records.append(rec(Double(i), "utterance", ["turn": .number(Double(i + 1)), "source": "pushToTalk", "kind": "task"]))
            records.append(rec(Double(i) + 0.5, "latency.first_action", ["turn": .number(Double(i + 1)), "seconds": JSONValue.number(s), "warm": true]))
        }
        records.append(rec(6, "utterance", ["turn": 6, "source": "handsFree", "kind": "task"]))
        records.append(rec(7, "command", ["verb": "wait", "outcome": "ok", "ms": 300, "posted": false]))
        records.append(rec(8, "command", ["verb": "click", "outcome": "failed: nothing there", "ms": 100, "posted": true, "postedAt": 8]))
        records.append(rec(9, "stop", ["from": "key", "resumed": false]))
        records.append(rec(9.5, "command", ["verb": "click", "outcome": "ok", "ms": 100, "posted": true, "postedAt": JSONValue.number(9.4)]))
        let c = SpeedClocks.compute([records])
        let ptt = c.row("End of speech → first action, push-to-talk")
        #expect(ptt?.median == 1.2 && ptt?.nineInTen == 3.0)
        #expect(c.requests == 6 && c.neverActed == 1)
        #expect(c.row("Failed or stale commands")?.figure == 1.0 / 3)
        #expect(c.row("Time in `wait` commands")?.figure == 0.6)
        #expect(c.row("Posts after a stop")?.values == [1])
        #expect(c.render().contains("push-to-talk"))
    }

    @Test("The spoken set covers every kind, and each case states its done test")
    func spokenSetIsComplete() {
        for kind in SpokenCase.Kind.allCases { #expect(SpokenCases.all.contains { $0.kind == kind }) }
        #expect(Set(SpokenCases.all.map(\.id)).count == SpokenCases.all.count)
        for c in SpokenCases.all {
            #expect(!c.said.isEmpty && !c.doneTest.isEmpty && !c.setup.isEmpty)
        }
        #expect(SpokenCases.named(["explain-screen"]).map(\.kind) == [.explain])
    }

    @Test("The per-case report: first action, refused commands, time in waits and tokens per call, by turn")
    func spokenReport() {
        func rec(_ t: Double, _ kind: String, _ data: [String: JSONValue]) -> TraceRecord { TraceRecord(t: t, kind: kind, data: .object(data)) }
        let cases = [SpokenCase(id: "a", kind: .simple, setup: "s", said: ["one"], doneTest: "d"),
                     SpokenCase(id: "b", kind: .twoAtOnce, setup: "s", said: ["one", "two"], doneTest: "d"),
                     SpokenCase(id: "c", kind: .explain, setup: "s", said: ["one"], doneTest: "d")]
        let records = [
            rec(0, "utterance", ["turn": 1, "source": "handsFree", "kind": "task", "voiceProfile": true, "voiceActedOn": "unsure"]),
            rec(1, "latency.first_action", ["turn": 1, "seconds": JSONValue.number(1.5)]),
            rec(2, "turn.completed", ["turn": 1, "input": 6000, "output": 200]),
            rec(2, "turn.completed", ["turn": 1, "input": 7000, "output": 800]),
            rec(3, "command", ["turn": 1, "verb": "click", "outcome": "stale: the look showed no element at 10,10; nothing is there now", "ms": 100]),
            rec(3, "refused.point", ["turn": 1, "reason": "picture", "firstPointer": true]),
            rec(4, "command", ["turn": 1, "verb": "wait", "outcome": "ok", "ms": 300]),
            rec(5, "utterance", ["turn": 2, "source": "handsFree", "kind": "task", "voiceProfile": true, "voiceActedOn": "me"]),
            rec(5, "utterance", ["turn": 2, "source": "handsFree", "kind": "ignore", "voiceProfile": true, "voiceActedOn": "unsure"]),
            rec(6, "utterance", ["turn": 3, "source": "pushToTalk", "kind": "task"]),
            rec(7, "latency.first_action", ["turn": 3, "seconds": JSONValue.number(9.0)]),
            rec(7, "latency.first_action", ["turn": 2, "seconds": JSONValue.number(2.0)]),
            rec(8, "command", ["turn": 3, "verb": "type", "outcome": "ok", "ms": 50]),
        ]
        let r = SpokenReport.compute(records, cases: cases)
        #expect(r.rows.map(\.turns) == [[1], [2, 3], []])
        #expect(r.rows[0].firstAction == 1.5 && r.rows[0].refusedShare == 0.5 && r.rows[0].waitShare == 0.75)
        #expect(r.rows[0].tokensPerCall == 7000 && r.rows[0].refusedPoints == ["picture": 1] && r.rows[0].refusedFirstPointer == 1)
        // The case's first request gives its first action, not a later one.
        #expect(r.rows[1].firstAction == 2.0 && r.rows[1].commands == 1)
        #expect(r.handsFreeAccepted == 2 && r.handsFreeUnsure == 1 && r.unassignedTurns == 0)
        #expect(r.render().contains("not in this trace"))
    }
}
