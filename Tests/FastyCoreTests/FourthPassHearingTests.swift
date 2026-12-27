import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

// THIRD_RUN_PLAN section 10, L1 to L6: hearing. Words and voice go in where the app sends them:
// events into the listening pipeline, directives and the judge's late answers into a session.

private func said(_ text: String, turn: UInt64, piece: UInt64? = nil, relation: TurnRelation? = nil, finished: Bool? = true,
                  verdictDue: Bool = false, continues: UInt64? = nil, whole: String? = nil) -> TaskRequest {
    var r = TaskRequest(text: text, authority: .strong, source: .voice, spokenAt: .now, turn: TurnID(turn), piece: UtteranceID(piece ?? turn),
                        turnText: whole, finished: finished, relation: relation)
    r.verdictDue = verdictDue
    r.continues = continues.map { TurnID($0) }
    return r
}

private func voices(_ out: [PipelineAction]) -> [OwnerVoice] {
    out.compactMap { if case .ownerVoice(let v) = $0 { v } else { nil } }
}

@Suite("Fourth pass, L1: every reader gets the newest result")
struct NewestResultTests {
    func result(_ label: String, answer: String, findings: String? = nil) -> Dialogue.Outcome {
        Dialogue.Outcome(task: UUID(), label: label, asked: "compare the two plans", ended: "done", answer: answer, findings: findings,
                         produced: ["a document named Plans"], gap: "one price was not shown")
    }

    @Test("A long history shortens itself, never the newest result: the worker reads that whole, findings included")
    func theNewestIsWhole() {
        var d = Dialogue()
        for i in 1...12 {
            d.heard("request number \(i)", turn: TurnID(UInt64(i)))
            d.ended(result("t\(i)", answer: String(repeating: "Old answer \(i). ", count: 80), findings: String(repeating: "old finding\n", count: 60)))
        }
        let answer = (1...40).map { "Point \($0) of the new answer." }.joined(separator: " ")
        let findings = (1...40).map { "f\($0) what page \($0) said" }.joined(separator: "\n")
        d.heard("the newest request", turn: TurnID(13))
        d.ended(result("t13", answer: answer, findings: findings))
        d.heard("and the second one", turn: TurnID(14))
        let text = d.render()
        #expect(text.contains(answer) && text.contains("f40 what page 40 said"))
        #expect(text.contains("The user said: \"and the second one\""))
        #expect(Dialogue.tokens(text) <= Dialogue.Reader.worker.newest + Dialogue.Reader.worker.history + 50)
    }

    @Test("The judge reads the same record within its own budget: what is left out of the newest result is marked, its gap and what it made are not lost")
    func theJudgeKnowsWhatIsLeftOut() {
        var d = Dialogue()
        d.heard("the newest request", turn: TurnID(1))
        d.ended(result("t1", answer: String(repeating: "A sentence of the answer. ", count: 60), findings: String(repeating: "f1 a finding line\n", count: 300)))
        let text = d.render(for: .judge)
        #expect(Dialogue.tokens(text) <= Dialogue.Reader.judge.newest + Dialogue.Reader.judge.history)
        #expect(text.contains("not shown here"))
        #expect(text.contains("a document named Plans") && text.contains("one price was not shown"))
    }
}

@Suite("Fourth pass, L2: the owner's voice from the ear to the hold")
struct OwnerVoiceTests {
    func harness() async -> PipelineDriver {
        var h = await PipelineDriver(model: ScriptedGateModel(), handsFree: true)
        h.context.hasVoiceProfile = true
        return h
    }

    @Test("A burst of voice under a second is told at once, before any reading of whose it is")
    func aShortBurst() async {
        var h = await harness()
        h.context.speaker = .unknown
        var out = await h.send(.speechStarted)
        out += await h.send(.voiceActivity(true))
        #expect(voices(out) == [.speaking(sure: false)])
        #expect(voices(await h.send(.voiceActivity(false))) == [.quiet])
    }

    @Test("An utterance that ends while the next one is being said does not end the voice")
    func theLateSegment() async {
        var h = await harness()
        let first = PartialScript("open@0.3 the@0.5 notes@0.9")
        await h.startSaying(first)
        await h.send(.speaker(SpeakerReading(.me, score: 0.8, voiceSeconds: 1.2), final: false))
        await h.send(.voiceActivity(false))
        // He goes on; the words of the first part are ready only now.
        #expect(voices(await h.send(.voiceActivity(true))).count == 1)
        var out = await h.send(.voiceEnded(first.text))
        out += await h.send(.segment(first.segment(), voiceEndedAt: h.clock))
        #expect(!voices(out).contains(.quiet) && !voices(out).contains(.over), "\(voices(out))")
        #expect(voices(await h.send(.voiceActivity(false))) == [.quiet])
    }

    @Test("A voice read as another person's stops counting at that reading")
    func anothersVoice() async {
        var h = await harness()
        await h.send(.speechStarted)
        await h.send(.voiceActivity(true))
        let out = await h.send(.speaker(SpeakerReading(.other, score: 0.1, voiceSeconds: 1.1), final: false))
        #expect(voices(out) == [.over])
        // More of the same voice tells nothing.
        #expect(voices(await h.send(.partial(PartialScript("the@0.3 news@0.6").partials[1]))).isEmpty)
    }

    /// A session with one working task, and what the voice told to it holds at a time.
    func held(_ told: [(Double, OwnerVoice)], at: Double) async -> Bool {
        let h = await Harness(scripts: [])
        let t0 = MonoInstant.now
        @Sendable func t(_ s: Double) -> MonoInstant { t0.advanced(by: .milliseconds(Int(s * 1000))) }
        for (s, v) in told { await h.session.ownerVoice(v, now: t(s)) }
        let holds = await h.session.inside { $0.voiceHolds(now: t(at)) }
        await h.session.stop()
        return holds
    }

    @Test("Long speech of his own holds as long as it brings words, and what he said last is waited for after it")
    func longSpeech() async {
        var told: [(Double, OwnerVoice)] = [(0, .speaking(sure: true))]
        for s in stride(from: 1.0, through: 40, by: 2) { told.append((s, .words)) }
        #expect(await held(told, at: 40))
        #expect(await held(told + [(41, .quiet)], at: 42), "the words he had just spoken were not waited for")
        #expect(await !held(told + [(41, .quiet)], at: 41 + PauseTiming.today.hardPause + 0.1))
        // With no more words the voice itself holds for its bound only.
        #expect(await !held(told, at: 39 + Session.turnStaleSeconds + 0.5))
    }

    @Test("A voice that may be his or a television's holds while it brings words, up to its outer bound and not after it; another's holds nothing")
    func anUnsureVoice() async {
        var told: [(Double, OwnerVoice)] = [(0, .speaking(sure: false))]
        for s in stride(from: 1.0, through: Session.unsureVoiceSeconds + 5, by: 2) { told.append((s, .words)) }
        #expect(await held(told.filter { $0.0 <= 30 }, at: 30), "speech that still brings words was not waited for")
        #expect(await held(told.filter { $0.0 <= 30 } + [(31, .quiet)], at: 31.1))
        // Its words stopped: the bound counts from the last of them.
        #expect(await !held(told.filter { $0.0 <= 21 }, at: 21 + Session.turnStaleSeconds + 0.5))
        // It talks on: no longer than the outer bound, heard or just gone quiet.
        #expect(await !held(told, at: Session.unsureVoiceSeconds + 5.5))
        #expect(await !held(told + [(Session.unsureVoiceSeconds + 6, .quiet)], at: Session.unsureVoiceSeconds + 6.1))
        // With no words at all.
        #expect(await !held([(0, .speaking(sure: false))], at: Session.turnStaleSeconds + 0.5))
        #expect(await !held([(0, .speaking(sure: false)), (1, .over)], at: 1.01))
    }
}

@Suite("Fourth pass, L3: words for work in hand are not dropped")
struct WorkInHandTests {
    func hf(_ text: String) -> Utterance { Utterance(text: text, source: .handsFree) }

    func context(_ change: (inout GateContext) -> Void) -> GateContext {
        var c = GateContext(mode: .open, speaker: .me)
        change(&c)
        return c
    }

    @Test("The judge failed: with a task working his words go in, with a question open they answer it; with no work in hand, or a doubtful voice, they do not")
    func theJudgeFailed() async {
        for judge in [ScriptedJudgeModel(nil), nil] {
            // A gate that has heard nothing yet each time: none of this is the engaged window.
            func decide(_ u: Utterance, _ c: GateContext) async -> GateDecision { await Gate(classifier: judge).decide(u, context: c) }
            let added = await decide(hf("and the footer too"), context { $0.taskRunning = true })
            #expect(added.kind == .task && added.authority == .strong && added.relation == nil)
            let answered = await decide(hf("the one from this morning"), context {
                $0.openQuestion = OpenQuestion(text: "Which file?", options: [], kind: .model)
            })
            #expect(answered.kind == .answer)
            #expect(await decide(hf("and the footer too"), context { _ in }).kind != .task)
            for c in [context { $0.taskRunning = true; $0.speaker = .unsure }, context { $0.taskRunning = true; $0.conversation = true }] {
                let d = await decide(hf("and the footer too"), c)
                #expect(d.kind != .task && d.kind != .answer)
            }
        }
    }

    @Test("Words the judge finds only likely for Fasty answer its open question in his own voice, with weak rights; said while talking with someone they are not dropped in silence")
    func onlyLikely() async {
        let gate = Gate(classifier: ScriptedJudgeModel(GateAnswer(forFasty: .likely, finished: true, relation: .answers)))
        let q = OpenQuestion(text: "Which file?", options: [], kind: .model)
        let d = await gate.decide(hf("the one from this morning"), context: context { $0.openQuestion = q })
        #expect(d.kind == .answer && d.authority == .weak)
        let talking = await gate.decide(hf("the one from this morning"), context: context { $0.openQuestion = q; $0.conversation = true })
        #expect(talking.kind == .unclear)
    }
}

@Suite("Fourth pass, L4 to L6: where words go, and how they leave", .serialized)
struct WordsInTheSessionTests {
    /// A task that asked, and one that works beside it: the question is set aside.
    func askedAndWorking() async -> Conversation {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock {
            $0["prepare the letter"] = ["on o1\n" + #"ask "Which address?""#, "on o2\n" + #"done "letter ready""#]
            $0["count the pages"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "counted""#]
        }
        await c.session.submit("prepare the letter", source: .typed)
        #expect(await c.until { questions($0) == ["Which address?"] })
        await c.session.handle(.task(said("count the pages", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().contains { $0.text == "count the pages" && $0.status == .running } })
        return c
    }

    func item(_ c: Conversation, _ text: String) async -> TaskItem? { await c.session.tasks.items.first { $0.text == text } }

    @Test("L4: while another task works, the question set aside is still a question, and words read as its answer reach the task that asked")
    func theParkedQuestionIsAnswered() async {
        let c = await askedAndWorking()
        #expect(await c.session.openQuestion?.text == "Which address?")
        await c.session.handle(.task(said("the one in the north", turn: 2, relation: .answers)))
        #expect(await item(c, "prepare the letter")?.answers.map(\.words) == ["the one in the north"])
        #expect(await item(c, "count the pages")?.amendments.isEmpty == true)
        #expect(await c.until { Set(answers($0)) == ["letter ready", "counted"] })
        await c.expectSettled()
    }

    @Test("L4: words read as more of the work are placed among the working task and the one that asked, with its question given")
    func moreForTheOneThatAsked() async throws {
        let c = await askedAndWorking()
        let letter = try #require(await item(c, "prepare the letter"))
        c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(letter.number)}"# }
        await c.session.handle(.task(said("and leave a line for the date", turn: 2, relation: .adds)))
        #expect(c.model.placeInputs.withLock { $0.last?.contains("Which address?") } == true)
        #expect(await item(c, "prepare the letter")?.additions.map(\.text) == ["and leave a line for the date"])
        #expect(await item(c, "count the pages")?.amendments.isEmpty == true)
        await c.session.stop()
    }

    @Test("L4: words added on the default are the answer once the judge says so: they leave the working task and reach the one that asked")
    func aLateAnswer() async throws {
        let c = await askedAndWorking()
        let count = try #require(await item(c, "count the pages"))
        c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(count.number)}"# }
        await c.session.handle(.task(said("the one in the north", turn: 2, finished: nil, verdictDue: true)))
        #expect(await item(c, "count the pages")?.additions.count == 1)
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(2), GateAnswer(forFasty: .yes, finished: true, relation: .answers))
        #expect(await item(c, "count the pages")?.additions.isEmpty == true)
        #expect(await item(c, "prepare the letter")?.answers.map(\.words) == ["the one in the north"])
        await c.session.stop()
    }

    @Test("L5: a new request has the same end whether the judge says so with the decision or after it")
    func earlyAndLateAreOne() async {
        for late in [false, true] {
            let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
            c.model.scriptsFor.withLock {
                $0["open the report"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "opened""#]
                $0["find the opening hours"] = ["on o1\n" + #"done "found""#]
            }
            await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
            #expect(await c.until { _ in c.lastTasks().first?.status == .running })
            // Said soon after, in the same turn.
            await c.session.handle(.task(said("find the opening hours", turn: 1, piece: 2, relation: late ? nil : .newRequest, finished: late ? nil : true,
                                              verdictDue: late, continues: 1, whole: "open the report find the opening hours")))
            if late { await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: .newRequest)) }
            let items = await c.session.tasks.items
            #expect(items.map(\.text) == ["open the report", "find the opening hours"], "late: \(late)")
            #expect(items.last?.turnText == nil && items.first?.additions.isEmpty == true, "late: \(late)")
            #expect(await c.until { Set(answers($0)) == ["opened", "found"] })
            await c.expectSettled()
        }
    }

    @Test("L5: the words a task began with leave it; what was added since keeps the task, though it repeats them")
    func aTaskThatHasGrownStays() async {
        let c = await Conversation(scripts: ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "closed""#], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("good morning", turn: 1, finished: nil, verdictDue: true)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(said("good morning close the window", turn: 1, piece: 2, continues: 1, whole: "good morning good morning close the window")))
        await c.session.judged(piece: UtteranceID(1), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: .noRequestYet))
        #expect(await c.session.tasks.items.map(\.text) == ["good morning close the window"])
        #expect(await c.until { answers($0) == ["closed"] })
        await c.expectSettled()
    }

    @Test("L5: words not said to Fasty leave the record and the task, and only they")
    func notForFasty() async {
        let c = await Conversation(scripts: ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "opened""#], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(said("put it over there", turn: 1, piece: 2, finished: nil, verdictDue: true, continues: 1, whole: "open the report put it over there")))
        #expect(await c.session.dialogueText.contains("put it over there"))
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .no, relation: .notForFasty))
        #expect(await c.session.tasks.items.map(\.text) == ["open the report"])
        let record = await c.session.dialogueText
        #expect(record.contains("open the report") && !record.contains("put it over there"))
        await c.session.stop()
    }

    @Test("L6: the better transcript of a part stays when the turn goes on after it, on the record and on the task")
    func theTranscriptSurvives() async {
        let c = await Conversation(scripts: ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "sent""#], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("write to Ravi", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.alsoHeard("write to Robbie", of: SecondWords(words: "write to Ravi", audio: 1, piece: UtteranceID(1), turn: TurnID(1)))
        await c.session.handle(.task(said("about the meeting", turn: 1, piece: 2, relation: .adds, continues: 1, whole: "write to Ravi about the meeting")))
        #expect(await c.session.dialogueText.contains("The user said: \"write to Robbie about the meeting\""))
        // One for the later part revises that part.
        await c.session.alsoHeard("about the meetings", of: SecondWords(words: "about the meeting", audio: 2, piece: UtteranceID(2), turn: TurnID(1)))
        #expect(await c.session.dialogueText.contains("The user said: \"write to Robbie about the meetings\""))
        #expect(await c.session.tasks.items.first?.heardAs == "write to Robbie")
        await c.session.stop()
    }

    @Test("Words that add to a task leave its card up; approved, the step is not taken over words the hands have not read")
    func theCardStays() async {
        let approvals = HangingApprovals()
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"sent\"", "on o2\ndone \"read both\""], approvals: approvals)
        await c.session.submit("Press send", source: .typed)
        #expect(await c.until { $0.contains { if case .state(.confirming, _) = $0 { return true } else { return false } } })
        await c.session.handle(.task(said("and make the title larger", turn: 1, relation: .adds)))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(approvals.waiter.withLock { $0 != nil }, "an addition answered the card")
        approvals.answer(.approved)
        #expect(await c.until { answers($0) == ["read both"] })
        #expect(await c.input.actions.isEmpty)
        #expect(c.toolOutputs(request: 1).contains("and make the title larger") && !c.toolOutputs(request: 1).contains("declined"))
        await c.expectSettled()
    }

    @Test("A correction takes the card away")
    func aCorrectionDismissesTheCard() async {
        let approvals = HangingApprovals()
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"sent\"", "on o2\ndone \"replanned\""], approvals: approvals)
        await c.session.submit("Press send", source: .typed)
        #expect(await c.until { $0.contains { if case .state(.confirming, _) = $0 { return true } else { return false } } })
        await c.session.handle(.task(said("no not that one", turn: 1, relation: .corrects)))
        #expect(await c.until { answers($0) == ["replanned"] })
        #expect(await c.input.actions.isEmpty)
        await c.expectSettled(stopUsed: true)
    }

    // MARK: - The audit of the merged code

    @Test("Audit A: words about the working task, taken as the answer to another's question, go to the working task when the judge says so late")
    func lateWordsAreRoutedAgain() async throws {
        for relation in [TurnRelation.adds, .corrects] {
            let c = await askedAndWorking()
            let letter = try #require(await item(c, "prepare the letter")), count = try #require(await item(c, "count the pages"))
            c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(letter.number)}"# }
            await c.session.handle(.task(said("only the odd ones", turn: 2, finished: nil, verdictDue: true)))
            #expect(await item(c, "prepare the letter")?.answers.map(\.words) == ["only the odd ones"])
            c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(count.number)}"# }
            await c.session.judged(piece: UtteranceID(2), turn: TurnID(2), GateAnswer(forFasty: .yes, finished: true, relation: relation))
            #expect(await item(c, "prepare the letter")?.answers.isEmpty == true)
            #expect(await item(c, "prepare the letter")?.amendments.isEmpty == true, "\(relation)")
            #expect(await item(c, "count the pages")?.amendments.map(\.text) == ["only the odd ones"], "\(relation)")
            #expect(await c.session.taskOfPiece(UtteranceID(2)) == count.id)
            await c.session.stop()
        }
    }

    @Test("Audit B: a verdict that arrives while the next words are being placed changes nothing about where those go")
    func aVerdictDuringThePlacing() async throws {
        let c = await askedAndWorking()
        let count = try #require(await item(c, "count the pages"))
        c.model.placeAnswer.withLock { $0 = #"{"place":"task","task":\#(count.number)}"# }
        await c.session.handle(.task(said("in both parts", turn: 2, finished: nil, verdictDue: true)))
        c.model.placeTakes.withLock { $0 = .milliseconds(400) }
        let next = Task { await c.session.handle(.task(said("and the covers", turn: 3, finished: nil, verdictDue: true))) }
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(2), GateAnswer(forFasty: .yes, finished: true, relation: .noRequestYet))
        await next.value
        #expect(await item(c, "count the pages")?.additions.map(\.text) == ["and the covers"])
        let id = count.id
        #expect(await c.session.inside { $0.routedWords.map { $0.routing?.task } } == [id])
        #expect(await c.session.inside { $0.sentence?.tasks.contains(id) } == true, "the task does not hold for the end of its own turn")
        await c.session.stop()
    }

    private func typed(_ text: String, piece: UInt64) -> TaskRequest {
        var r = TaskRequest(text: text, authority: .strong, source: .typed, piece: UtteranceID(piece))
        r.verdictDue = true
        return r
    }

    @Test("An app a task took up for words that then left it is free for the task they became")
    func anAppGoesWithTheWords() async {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock { $0["open the report"] = ["on o1\nwait ~2500\nlook", "on o2\n" + #"done "opened""#] }
        await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(said("put the date in the other app", turn: 1, piece: 2, finished: nil, verdictDue: true, continues: 1,
                                          whole: "open the report put the date in the other app")))
        // Taken before the hands read the words, it is the task's own; taken after, it may be theirs.
        await c.session.takeAppForFirstTask(91_918)
        await c.session.inside { s in _ = s.takeUnread(s.runs[s.tasks.items[0].id]!) }
        await c.session.takeAppForFirstTask(91_919)
        #expect(await c.session.leases.appOwner(91_919) != nil)
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: .newRequest))
        #expect(await c.session.leases.appOwner(91_919) == nil)
        #expect(await c.session.leases.appOwner(91_918) != nil, "an app of the task's own work was let go")
        await c.session.stop()
    }

    @Test("A pointer step after an `open` in the same script is work in the app that opened, not in the one the script's look saw")
    func pointerStepAfterAnOpen() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock { $0["tidy the notes"] = ["on o1\nopen app \"Notes\"\nscroll 200,300 down 3\nlook", "on o2\nwait ~2500\nlook", "on o3\n" + #"done "tidied""#] }
        await c.input.setRunning("Notes", FakeScene.notes.pid)
        await c.session.handle(.task(said("tidy the notes", turn: 1, relation: .newRequest)))
        func scrolled() async -> Bool { await c.input.actions.contains { if case .scroll = $0 { true } else { false } } }
        for _ in 0..<300 where await !scrolled() { try? await Task.sleep(for: .milliseconds(30)) }
        #expect(await scrolled(), "\(c.toolOutputs(request: 1))")
        try? await Task.sleep(for: .milliseconds(400))
        let id = try #require(c.lastTasks().first?.id)
        #expect(await c.session.inside { $0.leases.apps(of: id) } == [FakeScene.notes.pid])
        await c.session.stop()
    }

    @Test("Words that followed others into a task go on with them when those become a task of their own, whichever reading comes first; a request of its own does not")
    func wordsFollowTheOnesTheyWentWith() async throws {
        for (first, relation) in [(false, TurnRelation.adds), (true, .adds), (true, .newRequest), (false, .newRequest)] {
            let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
            c.model.scriptsFor.withLock { $0["open the report"] = ["on o1\nwait ~2500\nlook", "on o2\n" + #"done "opened""#] }
            await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
            #expect(await c.until { _ in c.lastTasks().first?.status == .running })
            await c.session.handle(.task(said("draw a map", turn: 1, piece: 2, finished: nil, verdictDue: true, continues: 1,
                                              whole: "open the report draw a map")))
            await c.session.handle(.task(said("make it blue", turn: 1, piece: 3, finished: nil, verdictDue: true, continues: 1,
                                              whole: "open the report draw a map make it blue")))
            let report = try #require(await c.session.taskOfPiece(UtteranceID(3)).flatMap { $0 })
            #expect(await c.session.inside { $0.tasks.items.map(\.id) } == [report])
            func read(_ piece: UInt64, _ r: TurnRelation) async {
                await c.session.judged(piece: UtteranceID(piece), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: r))
            }
            if first { await read(3, relation) }
            await read(2, .newRequest)
            if !first { await read(3, relation) }
            let map = await c.session.taskOfPiece(UtteranceID(2)), blue = await c.session.taskOfPiece(UtteranceID(3))
            #expect(map != nil && map != report && blue != nil && blue != report)
            #expect((blue == map) == (relation == .adds), "\(first) \(relation)")
            #expect(await c.session.inside { $0.tasks[report]?.fullText } == "open the report")
            #expect(await c.session.inside { $0.routedWords.isEmpty }, "words that were read are kept")
            await c.session.stop()
        }
    }

    @Test("A verdict that comes after a stop starts nothing, sets nothing going, and gives no other task the words")
    func aVerdictAfterAStop() async {
        for relation in [TurnRelation.newRequest, .adds, .corrects, .answers] {
            for one in [false, true] {
                let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
                c.model.scriptsFor.withLock { $0["open the report"] = ["on o1\nwait ~2500\nlook", "on o2\n" + #"done "opened""#] }
                await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
                #expect(await c.until { _ in c.lastTasks().first?.status == .running })
                await c.session.handle(.task(said("put the date in the other app", turn: 1, piece: 2, finished: nil, verdictDue: true, continues: 1,
                                                  whole: "open the report put the date in the other app")))
                if one, let id = await c.session.tasks.items.first?.id { await c.session.stopTask(id) } else { await c.session.stop() }
                #expect(await c.until { _ in c.lastTasks().first?.status == .paused })
                await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: relation))
                try? await Task.sleep(for: .milliseconds(200))
                let items = await c.session.tasks.items
                #expect(items.count == 1 && items.first?.status == .paused, "\(relation), one task: \(one)")
                await c.session.stop()
            }
        }
    }

    @Test("A stop holds a task that was only waiting for a place to go on")
    func aStopHoldsWhatWaitsForAPlace() async throws {
        let busy = Session.maxTasksAtOnce
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never })
        c.model.scriptsFor.withLock { for i in 0...busy { $0["task \(i)"] = ["on o1\nwait ~2500\nlook", "on o2\n" + #"done "ok""#] } }
        await c.session.submit("task 0", source: .typed)
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        let first = try #require(await c.session.tasks.items.first?.id)
        await c.session.stopTask(first)
        #expect(await c.until { _ in c.lastTasks().first?.status == .paused })
        for i in 1...busy { await c.session.submit("task \(i)", source: .typed) }
        #expect(await c.until { _ in c.lastTasks().filter { $0.status == .running }.count == busy })
        await c.session.resumeTask(first, note: nil)
        #expect(await c.session.inside { $0.resumesDue.count } == 1)
        await c.session.stop()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(await c.session.tasks.items.allSatisfy { $0.status == .paused }, "a stopped list went on by itself")
        #expect(await c.session.listHeld)
        await c.session.stop()
    }

    @Test("Words a finished task has done are not done again as a request of their own")
    func wordsDoneOnce() async {
        let c = await Conversation(scripts: ["on o1\nwait ~400\nlook", "on o2\n" + #"done "both""#], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(said("put the date in it", turn: 1, piece: 2, relation: nil, finished: nil, verdictDue: true, continues: 1,
                                          whole: "open the report put the date in it")))
        #expect(await c.until(.seconds(12)) { answers($0) == ["both"] })
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: .newRequest))
        let items = await c.session.tasks.items
        #expect(items.count == 1, "\(items.map(\.text))")
        await c.session.stop()
    }

    @Test("A request given to a task that then failed is still done, as a task of its own")
    func wordsOfAFailedTask() async throws {
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
        c.model.scriptsFor.withLock { $0["open the report"] = ["on o1\nwait ~2500\nlook"] }
        await c.session.handle(.task(said("open the report", turn: 1, relation: .newRequest)))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(said("find the opening hours", turn: 1, piece: 2, finished: nil, verdictDue: true, continues: 1,
                                          whole: "open the report find the opening hours")))
        let first = try #require(await c.session.tasks.items.first?.id)
        await c.session.inside { s in _ = s.setStatus(first, .failed, reason: "test") }
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: true, relation: .newRequest))
        #expect(await c.session.tasks.items.last?.text == "find the opening hours")
        await c.session.stop()
    }

    @Test("Audit C: a typed line starts at once beside the work; read late as about that work it moves there, and read as new it stays")
    func aTypedCorrection() async {
        for relation in [TurnRelation.corrects, .adds, .newRequest] {
            let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, withNotes: true)
            c.model.scriptsFor.withLock {
                $0["open the report"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "opened""#]
                $0["the one from May"] = ["on o1\nwait ~1500\nlook", "on o2\n" + #"done "May""#]
            }
            await c.session.submit("open the report", source: .typed)
            #expect(await c.until { _ in c.lastTasks().first?.status == .running })
            await c.session.handle(.task(typed("the one from May", piece: 2)))
            #expect(await c.session.tasks.items.map(\.text) == ["open the report", "the one from May"])
            #expect(await c.session.tasks.items.last?.status == .running, "a typed request waited for the judge")
            await c.session.judged(piece: UtteranceID(2), turn: nil, GateAnswer(forFasty: .yes, finished: true, relation: relation))
            let items = await c.session.tasks.items
            if relation == .newRequest {
                #expect(items.count == 2 && items.first?.amendments.isEmpty == true)
            } else {
                #expect(items.map(\.text) == ["open the report"], "\(relation)")
                #expect(items.first?.amendments.map(\.text) == ["the one from May"])
                #expect(items.first?.amendments.first?.kind == (relation == .corrects ? .corrects : .adds))
            }
            await c.session.stop()
        }
    }

    @Test("Audit E: words added during a script are read when the task goes on after a stop, a wait or a card nobody answered")
    func unreadWordsSurviveAPause() async {
        for how in ["stop", "wait", "card"] {
            let approvals = HangingApprovals()
            let c = await Conversation(scripts: [how == "card" ? "on o1\nclick e3\ndone \"sent\"" : "on o1\nwait ~1500\nlook", "on o2\ndone \"read all\""],
                                       approvals: approvals, configure: { $0.unansweredCardSeconds = 0.8 })
            await c.session.submit("Press send", source: .typed)
            #expect(await c.until { _ in c.lastTasks().first?.status == .running })
            if how == "card" { #expect(await c.until { _ in approvals.waiter.withLock { $0 != nil } }) } else { try? await Task.sleep(for: .milliseconds(250)) }
            await c.session.handle(.task(said("and make the title larger", turn: 1, relation: .adds)))
            if how != "card" { await c.session.handle(.control(how == "stop" ? .stop : .halt, source: .voice)) }
            #expect(await c.until { _ in [.paused, .waiting].contains(c.lastTasks().first?.status) }, "\(how)")
            #expect(c.model.allRequests.count == 1, "\(how)")
            await c.session.handle(.control(.resume, source: .voice))
            #expect(await c.until { answers($0) == ["read all"] }, "\(how)")
            #expect("\(c.model.allRequests.dropFirst())".contains("and make the title larger"), "\(how): the hands never read the words")
            await c.session.stop()
        }
    }

    @Test("Audit: an answer is taken back by its piece: the same words given to a later question stay")
    func theSameAnswerTwice() async {
        let c = await Conversation(scripts: ["on o1\n" + #"ask "Which door?""#, "on o2\n" + #"ask "Which window?""#, "on o3\nwait ~1500\nlook", "on o4\ndone \"painted\""],
                                   configure: { $0.confirmations = .never })
        await c.session.submit("paint them", source: .typed)
        #expect(await c.until { questions($0) == ["Which door?"] })
        await c.session.handle(.task(said("the left one", turn: 1, relation: .answers, verdictDue: true)))
        #expect(await c.until(.seconds(20)) { questions($0) == ["Which door?", "Which window?"] })
        await c.session.handle(.task(said("the left one", turn: 2, relation: .answers)))
        await c.session.judged(piece: UtteranceID(1), turn: TurnID(1), GateAnswer(forFasty: .no, relation: .notForFasty))
        #expect(await c.session.tasks.items.first?.answers.map(\.piece) == [UtteranceID(2)])
        await c.session.stop()
    }

    @Test("Audit: a stop placed on a task that waits for an answer pauses it, and it goes on with \"continue\"")
    func stopOnAWaitingTask() async throws {
        let c = await askedAndWorking()
        let letter = try #require(await item(c, "prepare the letter"))
        c.model.placeAnswer.withLock { $0 = #"{"place":"stop","task":\#(letter.number)}"# }
        await c.session.handle(.task(said("leave that one for now", turn: 2)))
        let stopped = try #require(await item(c, "prepare the letter"))
        #expect(stopped.status == .paused && stopped.pause == .stopped && stopped.question == nil)
        #expect(await c.until { answers($0) == ["counted"] })
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { answers($0) == ["counted", "letter ready"] })
        #expect("\(c.model.allRequests)".contains("it was not answered"))
        await c.expectSettled()
    }

    @Test("Audit: words given to the hands no longer mark the script they came during, whichever place gives them")
    func theMarkGoesWithTheWords() async {
        let h = await Harness(scripts: [])
        let run: TaskRun = await h.session.inside { s in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Tidy the page")), let t = s.tasks[id] else { fatalError("not added") }
            return s.admit(t)
        }
        run.pendingAmendments = [Amendment(text: "and the footer", authority: .strong)]
        run.startedOn = Session.OpenSentence(words: "tidy", context: EarlyContext())
        await h.session.inside { $0.giveUnread(run) }
        #expect(run.startedOn == nil && !run.unread && "\(run.pending)".contains("and the footer"))
        await h.session.stop()
    }
}

private extension Session {
    /// As when a step of the first task opens an app.
    func takeAppForFirstTask(_ pid: pid_t) { _ = leases.claim(pid, for: tasks.items[0].id) }
}
