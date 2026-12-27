import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyOpenAI
@testable import FastyPlatform

// THIRD_RUN_PLAN section 3, build step 2: the one conversation record (A), the owner's turn
// judged by a model with safe defaults (B), the status answer (C) and `done` that declares its
// state (H).

/// A judge whose answer, and how long it takes, the test decides.
final class ScriptedJudgeModel: GateClassifier, Sendable {
    let answer: GateAnswer?
    let takes: Duration
    let inputs = Mutex<[GateModelInput]>([])
    init(_ answer: GateAnswer?, takes: Duration = .zero) {
        self.answer = answer
        self.takes = takes
    }
    func classify(_ input: GateModelInput) async -> ForFasty? { await judge(input)?.forFasty }
    func judge(_ input: GateModelInput) async -> GateAnswer? {
        inputs.withLock { $0.append(input) }
        if takes > .zero { try? await Task.sleep(for: takes) }
        return answer
    }
}

@Suite("Third run, step 2: the conversation record (A)")
struct DialogueTests {
    func outcome(_ label: String, answer: String, findings: String? = nil, produced: [String] = [], gap: String? = nil) -> Dialogue.Outcome {
        Dialogue.Outcome(task: UUID(), label: label, asked: "find the tallest mountain", ended: gap == nil ? "done" : "done, with gaps",
                         answer: answer, findings: findings, produced: produced, gap: gap)
    }

    @Test("It keeps the owner's turns, what Fasty said back and each task's result, in order")
    func inOrder() {
        var d = Dialogue()
        #expect(d.isEmpty && d.section() == nil)
        d.heard("find the tallest mountain", turn: TurnID(1))
        d.ended(outcome("t1", answer: "It is the one in the north.", produced: ["last worked in Notes, window \"Mountains\""]))
        d.said(.status, "I am reading the second page.")
        d.heard("and how tall is it", turn: TurnID(2))
        let text = d.render()
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "The user said: \"find the tallest mountain\"")
        #expect(text.contains("Fasty's task t1 (done)") && text.contains("It is the one in the north."))
        #expect(text.contains("produced: last worked in Notes"))
        #expect(text.contains("Fasty said about its work: \"I am reading the second page.\""))
        #expect(lines.last == "The user said: \"and how tall is it\"")
        #expect(d.section()?.hasPrefix(Dialogue.heading) == true)
    }

    @Test("A turn that grows keeps one entry; a better transcript revises the heard words where they stand; a turn that was not for Fasty leaves")
    func turnsAreRevised() {
        var d = Dialogue()
        d.heard("send the file", turn: TurnID(4), piece: UtteranceID(1))
        d.heard("to Ravi", turn: TurnID(4), piece: UtteranceID(2))
        #expect(d.entries.count == 1)
        let revised = d.revise(piece: UtteranceID(2), "to Robbie")
        #expect(revised)
        #expect(d.render() == "The user said: \"send the file to Robbie\"")
        let other = d.revise(piece: UtteranceID(9), "y")
        #expect(!other)
        // Only the words that were not for Fasty leave: the rest of the turn stays.
        d.heard("and then call me", turn: TurnID(4), piece: UtteranceID(3))
        #expect(d.render() == "The user said: \"send the file to Robbie and then call me\"", "the better transcript was lost when the turn grew")
        d.forget(piece: UtteranceID(3))
        #expect(d.render() == "The user said: \"send the file to Robbie\"")
        d.forget(piece: UtteranceID(1))
        d.forget(piece: UtteranceID(2))
        #expect(d.isEmpty)
    }

    @Test("Bounded by tokens: the oldest result is shortened first, and what a task produced and its gap are the last to go")
    func bounded() {
        var d = Dialogue()
        let long = String(repeating: "A sentence of the old answer. ", count: 120)
        d.heard("the first request", turn: TurnID(1))
        d.ended(outcome("t1", answer: long, findings: String(repeating: "f1 a finding line\n", count: 60), produced: ["a document at https://example.com/doc"], gap: "the third source would not open"))
        d.heard("the second request", turn: TurnID(2))
        d.ended(outcome("t2", answer: "The new answer, short."))
        let text = d.render(for: Dialogue.Reader(newest: 300, history: 200))
        #expect(Dialogue.tokens(text) <= 500)
        // The old answer gave way; where its work is and what is missing did not.
        #expect(!text.contains(long))
        #expect(text.contains("produced: a document at https://example.com/doc"))
        #expect(text.contains("gap: the third source would not open"))
        #expect(text.contains("The new answer, short."))
        // With room for everything nothing is cut.
        #expect(d.render(for: Dialogue.Reader(newest: 100_000, history: 100_000)).contains(long.trimmingCharacters(in: .whitespaces)))
    }

    @Test("A task that ends again replaces its earlier result")
    func aRetryReplaces() {
        var d = Dialogue()
        var o = outcome("t1", answer: "first try")
        d.ended(o)
        o.answer = "second try"
        d.ended(o)
        #expect(d.entries.count == 1 && d.render().contains("second try") && !d.render().contains("first try"))
    }

    @Test("The same record reaches the hands of the next task, the planner and the judge; the old per-task line is gone")
    func givenToEveryReader() async throws {
        let c = await Conversation(scripts: ["on o1\n" + #"done "The capital is Paris.""#, "on o2\nwait ~900\nlook", "on o3\n" + #"done "ok""#],
                                   configure: { $0.confirmations = .never })
        await c.session.submit("What is the capital of France", source: .typed)
        #expect(await c.until { answers($0) == ["The capital is Paris."] })
        let said = await c.session.dialogueText
        #expect(said.hasPrefix(Dialogue.heading))
        #expect(said.contains("The user said: \"What is the capital of France\"") && said.contains("The capital is Paris."))
        // The hands of the next task start from it.
        await c.session.submit("Write that down", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count >= 2 })
        let told = c.toolOutputs(request: 1)
        #expect(told.contains(Dialogue.heading) && told.contains("Fasty's task t1 (done)") && told.contains("The capital is Paris."))
        #expect(!told.contains("Earlier t1"))
        // The planner's record carries the same text.
        let planner = await c.session.inside { s in s.workingRuns.first.map { s.thinkerRecord($0) } }
        #expect(try #require(planner).contains("Fasty's task t1 (done)"))
        // And the judge is given the same record, within its own budget, with the words it judges.
        let judge = ScriptedJudgeModel(GateAnswer(forFasty: .yes))
        var ctx = GateContext(mode: .open, speaker: .me)
        ctx.dialogue = await c.session.dialogueText
        _ = await Gate(classifier: judge).decide(Utterance(text: "and how many people live there", source: .handsFree), context: ctx)
        #expect(judge.inputs.withLock { $0.first?.dialogue } == ctx.dialogue)
        #expect(judge.inputs.withLock { $0.first?.render().contains("The capital is Paris.") } == true)
        #expect(await c.until { answers($0).count == 2 })
        await c.expectSettled()
    }
}

@Suite("Third run, step 2: the judge of the turn (B)")
struct TurnJudgeTests {
    func hf(_ text: String) -> Utterance { Utterance(text: text, source: .handsFree) }
    var mine: GateContext { GateContext(mode: .open, speaker: .me) }

    @Test("The cloud judge's schema asks for the five answers, and a reply with a field missing leaves that field unknown")
    func theSchemaAndItsReading() {
        let required = CloudGateClassifier.schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(Set(required) == ["for_fasty", "finished", "relation", "status", "explanation"])
        let whole = CloudGateClassifier.parse(["for_fasty": "yes", "finished": "more_coming", "relation": "corrects", "status": ""])
        #expect(whole == GateAnswer(forFasty: .yes, finished: false, relation: .corrects))
        let asked = CloudGateClassifier.parse(["for_fasty": "yes", "finished": "complete", "relation": "question", "status": " Reading the page. "])
        #expect(asked?.finished == true && asked?.relation == .question && asked?.status == "Reading the page.")
        let bare = CloudGateClassifier.parse(["for_fasty": "likely", "relation": "something else"])
        #expect(bare == GateAnswer(forFasty: .likely))
        #expect(CloudGateClassifier.parse(["finished": "complete"]) == nil)
    }

    @Test("The judge's prompt describes the two new answers as behaviour and gives it the tasks and the conversation")
    func thePrompt() {
        let p = GateModelInput.instructions
        for s in ["`for_fasty`", "`finished`", "`relation`", "`status`", "\"more_coming\"", "\"no_request_yet\""] { #expect(p.contains(s), "\(s)") }
        #expect(GateModelInput.version == "2026-12-27.gate.7")
        #expect(p.contains("\"answers\"") && p.contains("Never choose \"answers\" when"))
        let input = GateModelInput(utterance: "is it done", dialogue: Dialogue.heading + "\nThe user said: \"x\"", tasks: ["t1 [running] x."],
                                   openQuestion: nil, frontApp: nil, windowTitle: nil, engaged: true)
        #expect(input.render().contains(Dialogue.heading) && input.render().contains("t1 [running] x."))
    }

    @Test("Nothing waits for a late judge inside the engaged window: the decision goes out at once with nothing guessed, and the answer follows")
    func aLateJudge() async throws {
        let judge = ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: true, relation: .corrects), takes: .milliseconds(400))
        let g = Gate(classifier: judge)
        let t0 = MonoInstant.now
        await g.noteAddressed(now: t0)
        let from = ContinuousClock.now
        let d = await g.decide(hf("not that one use the second"), context: mine, now: t0.advanced(by: .seconds(2)))
        #expect(ContinuousClock.now - from < .milliseconds(250), "the decision waited for the judge")
        #expect(d.kind == .task && d.authority == .strong)
        // Never a correction, never "finished", never dropped by default.
        #expect(d.relation == nil && d.finished == nil)
        let ticket = try #require(d.verdictTicket)
        let answer = await g.verdict(ticket)
        #expect(answer?.relation == .corrects && answer?.finished == true)
        // A ticket is read once.
        #expect(await g.verdict(ticket) == nil)
    }

    @Test("A judge that fails leaves the defaults standing: the words are still taken, and its answer is nil")
    func aFailedJudge() async throws {
        let g = Gate(classifier: ScriptedJudgeModel(nil))
        let t0 = MonoInstant.now
        await g.noteAddressed(now: t0)
        let d = await g.decide(hf("open my calendar for tomorrow"), context: mine, now: t0.advanced(by: .seconds(2)))
        #expect(d.kind == .task && d.relation == nil)
        if let ticket = d.verdictTicket { #expect(await g.verdict(ticket) == nil) }
    }

    @Test("Asked at the pause inside the engaged window too: when its answer is in hand at the decision, the decision carries it")
    func askedAtEveryPause() async throws {
        let judge = ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: false, relation: .adds))
        let g = Gate(classifier: judge)
        let t0 = MonoInstant.now
        await g.noteAddressed(now: t0)
        await g.askAtPause(hf("and put the total at the"), context: mine, now: t0.advanced(by: .seconds(1)))
        for _ in 0..<100 where judge.inputs.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        let d = await g.decide(hf("and put the total at the"), context: mine, now: t0.advanced(by: .seconds(2)))
        #expect(d.kind == .task)
        #expect(d.relation == .adds && d.finished == false && d.verdictTicket == nil)
        #expect(judge.inputs.withLock { $0.count } == 1)
    }

    @Test("The judge's explicit \"not for Fasty\" inside the engaged window drops the words; a bare \"no\" does not")
    func notForFastyOnlyWhenSaid() async throws {
        for (answer, kind) in [(GateAnswer(forFasty: .no, relation: .notForFasty), GateKind.ignore), (GateAnswer(forFasty: .no), .task)] {
            let judge = ScriptedJudgeModel(answer)
            let g = Gate(classifier: judge)
            let t0 = MonoInstant.now
            await g.noteAddressed(now: t0)
            await g.askAtPause(hf("yes I will call you back"), context: mine, now: t0.advanced(by: .seconds(1)))
            for _ in 0..<100 where judge.inputs.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
            try await Task.sleep(for: .milliseconds(50))
            #expect(await g.decide(hf("yes I will call you back"), context: mine, now: t0.advanced(by: .seconds(2))).kind == kind)
        }
    }

    @Test("Outside the engaged window the answer is waited for, as before, and the decision carries the whole of it; a typed line is a finished turn")
    func outsideTheWindow() async {
        let judge = ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: true, relation: .question, status: "It is reading the second page."))
        let d = await Gate(classifier: judge).decide(hf("how far along are you"), context: mine)
        #expect(d.kind == .task && d.relation == .question && d.finished == true && d.status == "It is reading the second page.")
        guard case .directive(.task(let r)) = d.outcome(for: hf("how far along are you")) else { Issue.record("no task"); return }
        #expect(r.relation == .question && r.status == "It is reading the second page.")
        let typed = await Gate(classifier: judge).decide(Utterance(text: "make it bold", source: .typed), context: GateContext(mode: .open))
        #expect(typed.finished == true && typed.relation == .newRequest && typed.verdictTicket == nil)
    }

    @Test("The talk key with work running and no judge to ask: the relation stays unknown, so the session's default stands and the words add to the task")
    func theTalkKeyWithNoJudge() async {
        var busy = GateContext(mode: .pushToTalk)
        busy.taskRunning = true
        let said = Utterance(text: "also fill in the name", source: .pushToTalk)
        // No judge: never a new request by rule. A finished turn all the same.
        let alone = await Gate().decide(said, context: busy)
        #expect(alone.kind == .task && alone.relation == nil && alone.finished == true && alone.verdictTicket == nil)
        // With nothing running it is a request of its own, and no call is made.
        let idle = await Gate().decide(said, context: GateContext(mode: .pushToTalk))
        #expect(idle.relation == .newRequest && idle.finished == true)
        // With a judge and work running, its reading is asked for beside the decision.
        let judged = await Gate(classifier: ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: true, relation: .adds))).decide(said, context: busy)
        #expect(judged.kind == .task && judged.finished == true && (judged.relation == .adds || judged.verdictTicket != nil))
    }

    @Test("The pipeline asks the judge at the pause inside the engaged window, and tells the session when the owner's voice is heard and when it is quiet")
    func thePipelineAsksAndReportsTheVoice() async {
        var h = await PipelineDriver(model: ScriptedGateModel(), handsFree: true)
        h.context.hasVoiceProfile = true
        await h.gate.noteAddressed(now: h.clock)
        var out = await h.speak(PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6"))
        out += await h.settle(within: 3)
        #expect(out.asksAtPause.count == 1)
        let voice = out.compactMap { a -> OwnerVoice? in if case .ownerVoice(let v) = a { v } else { nil } }
        // His words and then his quiet: the decision on the words ends the wait (`turnDecided`).
        #expect(voice == [.speaking(sure: false), .words, .quiet], "\(voice)")
    }
}

@Suite("Third run, step 2: the turn in the session (B, C)", .serialized)
struct TurnRoutingTests {
    func said(_ text: String, turn: UInt64, relation: TurnRelation? = nil, finished: Bool? = true, status: String = "") -> TaskRequest {
        TaskRequest(text: text, authority: .strong, source: .voice, spokenAt: .now, turn: TurnID(turn), piece: UtteranceID(turn), finished: finished, relation: relation, status: status)
    }

    /// A task that waits, then clicks, then looks; and a second script that ends it.
    func working() async -> Conversation {
        await Conversation(scripts: ["on o1\nwait ~700\nclick e2\nlook", "on o2\n" + #"done "finished""#], configure: { $0.confirmations = .never })
    }

    @Test("Words that add to a running task stop nothing: the script runs to its end, and they are read with its results")
    func addsStopsNothing() async {
        let c = await working()
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.handle(.task(said("and make the heading larger", turn: 2, relation: .adds)))
        #expect(await c.until { answers($0) == ["finished"] })
        #expect(clicks(on: 2, in: await c.input.actions) == 1, "a command after the words was not run")
        let out = c.toolOutputs(request: 1)
        #expect(out.contains("harness: the user said more for this task") && out.contains("and make the heading larger"))
        #expect(out.contains("nothing was stopped") && !out.contains("skipped: the user corrected the task"))
        #expect(await c.session.tasks.items.first?.additions.map(\.text) == ["and make the heading larger"])
        await c.expectSettled()
    }

    @Test("With the judge's reading unknown and a task running, the words add to it: never a correction by default")
    func theDefaultIsAdds() async {
        let c = await working()
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.handle(.task(said("and make the heading larger", turn: 2, relation: nil)))
        #expect(await c.until { answers($0) == ["finished"] })
        #expect(clicks(on: 2, in: await c.input.actions) == 1)
        #expect(await c.session.taskSummaries.count == 1)
        #expect(await c.session.tasks.items.first?.amendments.first?.kind == .adds)
        await c.expectSettled()
    }

    @Test("Words that correct a running task cancel the work in flight: the commands after them are not run")
    func correctsCancels() async {
        let c = await working()
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.handle(.task(said("no the other document", turn: 2, relation: .corrects)))
        #expect(await c.until { answers($0) == ["finished"] })
        #expect(clicks(on: 2, in: await c.input.actions) == 0, "a command ran after the correction")
        let out = c.toolOutputs(request: 1)
        #expect(out.contains("skipped: the user corrected the task") && out.contains("harness: the user corrected the task"))
        #expect(await c.session.tasks.items.first?.amendments.first?.kind == .corrects)
        await c.expectSettled(stopUsed: true)
    }

    @Test("The judge's answer that follows the decision turns an addition into a correction; with no answer the defaults stand")
    func theLateAnswer() async {
        for (answer, clicked) in [(GateAnswer(forFasty: .yes, finished: true, relation: .corrects) as GateAnswer?, 0), (nil, 1)] {
            let c = await working()
            await c.session.submit("Open the document", source: .typed)
            try? await Task.sleep(for: .milliseconds(150))
            var r = said("no the other document", turn: 2, relation: nil, finished: nil)
            r.verdictDue = true
            await c.session.handle(.task(r))
            await c.session.judged(piece: UtteranceID(2), turn: TurnID(2), answer)
            #expect(await c.until { answers($0) == ["finished"] })
            #expect(clicks(on: 2, in: await c.input.actions) == clicked)
            #expect(await c.session.routedWords.isEmpty)
            await c.session.stop()
        }
    }

    @Test("A question about Fasty's work is answered with the status sentence, written to the record, and the task keeps running; nothing is done again")
    func theStatusAnswer() async {
        let c = await working()
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.handle(.task(said("what are you doing", turn: 2, relation: .question, status: "I am opening the document and waiting for its window.")))
        #expect(await c.until(.seconds(2)) { answers($0) == ["I am opening the document and waiting for its window."] })
        #expect(await c.session.taskSummaries.map(\.status) == [.running])
        #expect(await c.session.dialogueText.contains("Fasty said about its work: \"I am opening the document and waiting for its window.\""))
        // The task goes on as it was: its click runs, once, and it was told nothing.
        #expect(await c.until { answers($0).last == "finished" })
        #expect(clicks(on: 2, in: await c.input.actions) == 1)
        #expect(await c.session.taskSummaries.count == 1)
        #expect(await c.session.tasks.items.first?.amendments.isEmpty == true)
        #expect(!c.everythingTold().contains("the user said more") && !c.everythingTold().contains("the user corrected"))
        #expect(c.model.allRequests.count == 2)
        await c.expectSettled()
    }

    @Test("With no sentence from the judge the status is written from the task's own state: what it does, and for how long")
    func theStatusFromTheTaskState() async {
        let c = await working()
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(250))
        await c.session.handle(.task(said("what are you doing", turn: 2, relation: .question)))
        #expect(await c.until(.seconds(2)) { !answers($0).isEmpty })
        let line = answers(c.all).first ?? ""
        #expect(line.contains("t1 [running] Open the document") && line.contains("waiting for the window to settle"))
        #expect(await c.session.taskLines.first?.contains("now: waiting for the window to settle") == true)
        await c.session.stop()
    }

    @Test("Words said to Fasty that ask for nothing yet make no task; a request of its own becomes a task also while another works")
    func noRequestAndNewRequest() async {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never })
        c.model.scriptsFor.withLock {
            $0["Open the document"] = ["on o1\nwait ~700\nlook", "on o2\n" + #"done "first done""#]
            $0["find the phone number of the bakery"] = ["on o1\n" + #"done "second done""#]
        }
        await c.session.handle(.task(said("okay so listen", turn: 1, relation: .noRequestYet, finished: false)))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await c.session.taskSummaries.isEmpty && c.model.allRequests.isEmpty)
        #expect(await c.session.dialogueText.contains("okay so listen"))
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.handle(.task(said("find the phone number of the bakery", turn: 2, relation: .newRequest)))
        #expect(await c.until { answers($0).sorted() == ["first done", "second done"] })
        #expect(await c.session.taskSummaries.count == 2)
        #expect(await c.session.tasks.items.first?.amendments.isEmpty == true)
        await c.expectSettled()
    }

    @Test("Before the turn is finished `done` is held and steps that can be undone run; it ends once the owner's voice has been quiet for the hard pause")
    func doneWaitsForTheTurn() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "made it bold""#], configure: { $0.confirmations = .never })
        await c.session.ownerVoice(.speaking(sure: true))
        await c.session.handle(.task(said("make the title bold", turn: 1, relation: .newRequest, finished: nil)))
        try? await Task.sleep(for: .milliseconds(900))
        // The click ran while he was still speaking; the `done` did not.
        #expect(clicks(on: 2, in: await c.input.actions) == 1)
        #expect(answers(c.all).isEmpty)
        #expect(await c.session.turnOpen)
        #expect(c.lastTasks().first?.waitingFor == "you to finish speaking")
        let quiet = ContinuousClock.now
        await c.session.ownerVoice(.quiet)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(answers(c.all).isEmpty, "the turn was taken as finished before the hard pause")
        #expect(await c.until { answers($0) == ["made it bold"] })
        #expect(ContinuousClock.now - quiet >= .seconds(PauseTiming.today.hardPause - 0.1))
        #expect(await !c.session.turnOpen)
        await c.expectSettled()
    }

    @Test("A turn the judge called complete is finished as soon as the owner's voice is quiet; a typed line opens no turn, and waits only while his voice is heard")
    func aCompleteTurnIsNotHeld() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done "first""#, "on o2\n" + #"done "second""#, "on o3\n" + #"done "third""#],
                                   configure: { $0.confirmations = .never })
        await c.session.ownerVoice(.speaking(sure: true))
        await c.session.ownerVoice(.quiet)
        let from = ContinuousClock.now
        await c.session.handle(.task(said("make the title bold", turn: 1, relation: .newRequest, finished: true)))
        #expect(await c.until { answers($0) == ["first"] })
        #expect(await !c.session.turnOpen)
        // A typed line is a finished turn by definition: it opens none, and nothing is waited for.
        await c.session.submit("and the footer", source: .typed)
        #expect(await c.until { answers($0) == ["first", "second"] })
        #expect(await !c.session.turnOpen)
        #expect(ContinuousClock.now - from < .seconds(2))
        // His voice is heard while a typed task works: what he is saying may be for it, so its
        // `done` waits for the voice (step 4, audit 3), with the reason on the row. It waits
        // for the voice and the words it brings; none come here, so it is taken at the hard pause.
        await c.session.ownerVoice(.speaking(sure: true))
        await c.session.submit("and the header", source: .typed)
        #expect(await c.until(.seconds(2)) { _ in c.lastTasks().last?.waitingFor == "you to finish speaking" })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(answers(c.all) == ["first", "second"])
        #expect(await !c.session.turnOpen, "a typed line opened a turn")
        let quiet = ContinuousClock.now
        await c.session.ownerVoice(.quiet)
        #expect(await c.until { answers($0) == ["first", "second", "third"] })
        #expect(ContinuousClock.now - quiet >= .seconds(PauseTiming.today.hardPause - 0.2), "taken before the words he had just spoken could arrive")
        #expect(ContinuousClock.now - quiet < .seconds(PauseTiming.today.hardPause + 1))
        await c.expectSettled()
    }

    @Test("Words spoken over a task reach the hands before its `done`, also when they arrive a second after the voice went quiet")
    func wordsStillOnTheirWayHoldTheDone() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done "too early""#, "on o2\n" + #"done "both read""#], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("make the title bold", turn: 1, relation: .newRequest, finished: true)))
        await c.session.ownerVoice(.speaking(sure: true))
        try? await Task.sleep(for: .milliseconds(700))
        await c.session.ownerVoice(.quiet)
        try? await Task.sleep(for: .milliseconds(1000))
        #expect(answers(c.all).isEmpty, "the `done` was taken while his words were on their way")
        var more = said("and make it red", turn: 1, relation: .adds, finished: true)
        more.piece = UtteranceID(2)
        await c.session.handle(.task(more))
        #expect(await c.until { answers($0) == ["both read"] })
        await c.expectSettled()
    }

    @Test("A second transcript never interrupts: the script goes on, and the heard words are revised in the record and on the task")
    func aSecondTranscriptRevises() async {
        let c = await working()
        await c.session.handle(.task(said("send the file to Ravi", turn: 1, relation: .newRequest)))
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.alsoHeard("send the file to Robbie", of: SecondWords(words: "send the file to Ravi", audio: 1, piece: UtteranceID(1), turn: TurnID(1)))
        #expect(await c.until { answers($0) == ["finished"] })
        #expect(clicks(on: 2, in: await c.input.actions) == 1, "the second transcript stopped the script")
        #expect(c.toolOutputs(request: 1).contains("also heard as") && !c.toolOutputs(request: 1).contains("skipped"))
        #expect(await c.session.dialogueText.contains("The user said: \"send the file to Robbie\""))
        #expect(await c.session.tasks.items.first?.heardAs == "send the file to Robbie")
        await c.expectSettled()
    }
}

@Suite("Third run, step 2: `done` declares its state (H)", .serialized)
struct DoneStateTests {
    func verb(_ line: String) -> Verb? {
        if case .command(let v) = FCLLineParser.parse(line) { return v }
        return nil
    }

    @Test("`done` parses with its state: met, met with gaps and what is missing, not met and why")
    func theGrammar() {
        #expect(verb(#"done "Made it bold""#) == .done("Made it bold", state: .met, gap: nil))
        #expect(verb(#"done gaps "Wrote the summary." "the third source would not open""#) == .done("Wrote the summary.", state: .gaps, gap: "the third source would not open"))
        #expect(verb(#"done notmet "the page would not open""#) == .done("the page would not open", state: .notMet, gap: nil))
        #expect(verb("done gaps") == nil && verb("done notmet") == nil)
        #expect(Verb.done("x", state: .gaps, gap: "y").endsBatch)
        let p = Prompts.developer
        #expect(p.contains("done gaps \"summary\" \"what is missing\"") && p.contains("done notmet \"why\""))
        #expect(p.contains("`The conversation so far`"))
    }

    @Test("Met with gaps is taken as said, with no check: the gap reaches the answer, the row and the conversation record")
    func gapsAreTold() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done gaps "Made the title bold." "the footer could not be found""#], configure: { $0.confirmations = .never })
        await c.session.submit("Make the title and the footer bold", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(answers(c.all).first == "Made the title bold. Missing: the footer could not be found.")
        let row = c.lastTasks().first
        #expect(row?.status == .done && row?.gap == "the footer could not be found")
        #expect(await c.session.tasks.items.first?.result?.state == .gaps)
        #expect(await c.session.tasks.items.first?.endedAs == "done, with gaps")
        let said = await c.session.dialogueText
        #expect(said.contains("Fasty's task t1 (done, with gaps)") && said.contains("gap: the footer could not be found"))
        #expect(c.model.doneCheckInputs.withLock { $0.isEmpty }, "a declared gap was checked")
        await c.expectSettled()
    }

    @Test("Not met is taken as said: the task ends not finished, with the reason")
    func notMetIsNotDone() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done notmet "the document would not open""#], configure: { $0.confirmations = .never })
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { answers($0) == ["the document would not open"] })
        #expect(c.lastTasks().first?.status == .incomplete)
        #expect(await c.session.tasks.items.first?.result?.state == .notMet)
        #expect(await c.session.dialogueText.contains("Fasty's task t1 (not finished)"))
        #expect(c.model.doneCheckInputs.withLock { $0.isEmpty })
        await c.expectSettled()
    }

    @Test("Met without a brief gets one fast check: found short, the hands are told what is missing once, and their next `done` is taken as said")
    func theFastCheck() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done "Made it bold""#, "on o2\n" + #"done notmet "the title could not be changed""#],
                                   configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"not_met","missing":"no step was taken"}"# }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { answers($0) == ["the title could not be changed"] })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1)
        #expect(c.model.doneCheckInputs.withLock { $0.first?.contains("Make the title bold") } == true)
        let told = c.toolOutputs(request: 1)
        #expect(told.contains("found it short: no step was taken") && told.contains("`done notmet`"))
        #expect(c.lastTasks().first?.status == .incomplete)
        await c.expectSettled()
    }

    @Test("A fast check that says met ends the task done; one a first-script finish gets too")
    func theFastCheckPasses() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "Made it bold""#], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"met","missing":""}"# }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { answers($0) == ["Made it bold"] })
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1)
        #expect(c.lastTasks().first?.status == .done && c.lastTasks().first?.gap == nil)
        await c.expectSettled()
    }

    @Test("A fast check that does not answer in 2 s: the task finishes as said")
    func theFastCheckTimesOut() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done "Made it bold""#], configure: { $0.confirmations = .never })
        c.model.doneCheckTakes.withLock { $0 = .seconds(8) }
        let from = ContinuousClock.now
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { answers($0) == ["Made it bold"] })
        let took = ContinuousClock.now - from
        #expect(took >= .seconds(1.8) && took < .seconds(5), "\(took)")
        #expect(c.lastTasks().first?.status == .done)
        await c.expectSettled(stopUsed: true)
    }

    @Test("What a check that passed still named as missing, and a step that was skipped, end the task done with gaps")
    func aPassKeepsWhatIsMissing() async {
        let c = await Conversation(scripts: ["on o1\nwait ~500\n" + #"done gaps "Drew the boxes." "the arrow is missing""#], configure: { $0.confirmations = .never })
        await c.session.submit("Draw two boxes and an arrow", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.inside { s in s.workingRuns.first?.checkGap = "the second label is cut off" }
        #expect(await c.until { answers($0).count == 1 })
        let answer = answers(c.all).first ?? ""
        #expect(answer.contains("the arrow is missing") && answer.contains("the second label is cut off"))
        #expect(c.lastTasks().first?.gap?.contains("the second label is cut off") == true)
        // A skipped step is a gap of its task.
        var list = TaskList()
        guard case .added(let id) = list.add(TaskRequest(text: "x")), var t = list[id] else { Issue.record("no task"); return }
        var next = 1
        _ = t.thinkerWrite(.init(text: "A row", steps: ["first step", "second step"]), next: &next)
        t.checklist?[0].steps?[1].status = .skipped
        t.checklist?[0].steps?[1].note = "the menu was not there"
        #expect(t.skippedSteps == ["second step (the menu was not there)"])
        await c.expectSettled()
    }
}
