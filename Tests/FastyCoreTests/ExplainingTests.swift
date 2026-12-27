import CoreGraphics
import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

// SMART_DESIGN_PLAN step 5 (section 5.8): a lesson told section by section, spoken lessons that
// speech can only stop or pause, and a long answer that is not cut to the capsule.

@Suite("A long answer")
struct LongAnswerTests {
    let long = """
    # How it starts so fast
    The player asks for the first seconds of the song before you finish pressing play. Those seconds are small and sit on a server near you.

    What happens next:
    - The rest arrives in pieces while the start is playing.
    - Songs you are likely to play next are fetched ahead.
    1. Nothing waits for the whole file.

    So the wait you notice is only the first piece.
    """

    @Test("An answer the capsule holds is short; more characters or more lines than that is long")
    func whatIsLong() {
        #expect(!LongAnswer.isLong("Sent the deck to Martha."))
        #expect(!LongAnswer.isLong(String(repeating: "a", count: LongAnswer.capsuleCharacters)))
        #expect(LongAnswer.isLong(String(repeating: "a", count: LongAnswer.capsuleCharacters + 1)))
        #expect(LongAnswer.isLong((1...8).map { "line \($0)" }.joined(separator: "\n")))
        #expect(!LongAnswer.isLong("one\n\n\ntwo"))
        #expect(LongAnswer.isLong(long))
    }

    @Test("Headings, paragraphs and list items are told apart; nothing of the text is lost")
    func blocks() {
        let b = LongAnswer.blocks(long)
        #expect(b.first == .heading("How it starts so fast"))
        #expect(b.contains(.heading("What happens next")))
        #expect(b.contains(.item("The rest arrives in pieces while the start is playing.")))
        #expect(b.contains(.item("1. Nothing waits for the whole file.")))
        #expect(b.last == .paragraph("So the wait you notice is only the first piece."))
        // Lines that follow each other are one paragraph.
        #expect(LongAnswer.blocks("one line\nand its next\n\nanother") == [.paragraph("one line and its next"), .paragraph("another")])
        // A sentence that merely ends in a colon is not a heading when nothing follows it.
        #expect(LongAnswer.blocks("Here is the list:") == [.paragraph("Here is the list:")])
        for word in ["player", "server", "pieces", "ahead", "whole file", "first piece"] {
            #expect(LongAnswer.plain(long).contains(word), "\(word) was lost")
        }
    }

    @Test("The capsule's one line is the first sentence, past the heading, cut at a word")
    func summary() {
        #expect(LongAnswer.summary(long) == "The player asks for the first seconds of the song before you finish pressing play.")
        let one = LongAnswer.summary(String(repeating: "word ", count: 80))
        #expect(one.count <= LongAnswer.summaryCharacters && one.hasSuffix("…") && !one.contains("  "))
        #expect(LongAnswer.summary("Done.") == "Done.")
        #expect(LongAnswer.summary("# Only a heading") == "Only a heading")
    }

    @Test("The hands' output limit leaves room for an answer of several paragraphs; the one-sentence rule is for actions only")
    func noCut() {
        let p = Prompts.developer
        #expect(p.contains("After an action, `done` is one short sentence"))
        #expect(p.contains("`done` carries the answer itself"))
        #expect(p.contains("reading panel"))
        #expect(Prompts.version == "2026-12-27.5")
    }
}

@Suite("A lesson's sections")
struct LessonRowTests {
    func lessonTask() -> (TaskItem, Int) {
        var t = TaskItem(id: UUID(), number: 1, text: "Explain on the canvas how a request travels", authority: .strong, source: .typed, createdAt: Date())
        var next = 1
        #expect(t.thinkerWrite(.init(text: "The user's device", steps: ["Draw a box that says \"Phone\""], means: "Everything starts on your phone: it asks for the song."), next: &next) == nil)
        #expect(t.thinkerWrite(.init(text: "The servers", steps: ["Draw a box that says \"Servers\""], means: "The servers hold every song and send back only the piece you need."), next: &next) == nil)
        #expect(t.thinkerWrite(.init(text: "Check the spelling", steps: ["Read every label"]), next: &next) == nil)
        return (t, next)
    }

    @Test("A row with a line is a section; its line waits until the row is finished, and is told once")
    func toldOnce() {
        var (t, _) = lessonTask()
        #expect(t.isLesson)
        #expect(t.liveRows.map { $0.lesson != nil } == [true, true, false])
        #expect(t.lessonsWaiting.isEmpty, "a line was due before its section was made")
        #expect(t.tick(1) == nil)
        #expect(t.lessonsWaiting == [1])
        #expect(t.lessonTold(1)?.lesson == "Everything starts on your phone: it asks for the song.")
        #expect(t.lessonsWaiting.isEmpty)
        #expect(t.lessonTold(1) == nil, "a line was told twice")
        // A row with no line is never a section.
        let third = t.liveRows[2].number
        #expect(t.tick(third) == nil)
        #expect(t.lessonsWaiting.isEmpty && t.lessonTold(third) == nil)
    }

    @Test("The line of a finished section can be put right without opening it again; a changed line is told again")
    func theLineAlone() {
        var (t, next) = lessonTask()
        _ = t.tick(1)
        _ = t.lessonTold(1)
        #expect(t.thinkerWrite(.init(number: 1, text: "", means: "Your phone asks for the song by its name."), next: &next) == nil)
        #expect(t.liveRows[0].status == .done && (t.liveRows[0].reopened ?? 0) == 0)
        #expect(t.lessonsWaiting == [1])
        // The same line again changes nothing.
        _ = t.lessonTold(1)
        #expect(t.thinkerWrite(.init(number: 1, text: "", means: "Your phone asks for the song by its name."), next: &next) == nil)
        #expect(t.lessonsWaiting.isEmpty)
        // Without a line or `reopen`, a finished row is still refused.
        #expect(t.thinkerWrite(.init(number: 1, text: "", steps: ["Move the box"]), next: &next) != nil)
    }

    @Test("A line is one paragraph of at most 320 characters; it is saved with the list and comes back")
    func heldAndSaved() throws {
        var t = TaskItem(id: UUID(), number: 1, text: "Explain it", authority: .strong, source: .typed, createdAt: Date())
        var next = 1
        _ = t.thinkerWrite(.init(text: "A section", steps: ["Draw it"], means: "First line.\n\n" + String(repeating: "word ", count: 120)), next: &next)
        let line = try #require(t.liveRows[0].lesson)
        #expect(line.count <= TaskItem.maxLessonCharacters && !line.contains("\n") && line.hasPrefix("First line. word"))
        _ = t.tick(1)
        _ = t.lessonTold(1)
        let back = try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(t))
        #expect(back.liveRows[0].lesson == line && back.liveRows[0].lessonSaid == true)
        // A list saved before lessons loads: its rows have no line.
        let old = try JSONDecoder().decode(ChecklistItem.self, from: Data(#"{"number":2,"text":"a row"}"#.utf8))
        #expect(old.lesson == nil && old.lessonSaid == nil && !old.lessonWaits)
    }

    @Test("The thinker's reply carries the line of each row, and its schema asks for it; the prompt says when to write one")
    func theReply() throws {
        let r = try #require(ThinkerReply.parse(thought(rows: [(0, "The servers", ["Draw the box"], false, false)], means: ["They hold every song."])))
        #expect(r.rows.first?.means == "They hold every song.")
        #expect(ThinkerReply.parse(thought(rows: [(0, "A row", [], false, false)]))?.rows.first?.means == "")
        let row = ThinkerPrompt.schema["properties"]?["rows"]?["items"]
        #expect(row?["properties"]?["means"]?["type"]?.stringValue == "string")
        #expect(row?["required"]?.arrayValue?.contains(.string("means")) == true)
        #expect(ThinkerPrompt.text.contains("`means`") && ThinkerPrompt.text.contains("plan it as a lesson"))
        #expect(ThinkerPrompt.version == "2026-12-27.thinker.15")
    }
}

@Suite("Telling a lesson", .serialized)
struct LessonDeliveryTests {
    /// A running task with a planned thinker and two sections, the first one finished.
    func lesson(_ h: Harness) async -> TaskRun {
        await h.session.inside { s in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Explain on the canvas how a request travels")), let t = s.tasks[id] else { fatalError("not added") }
            let run = s.admit(t)
            s.setStatus(id, .running)
            s.markRunning(run)
            let th = Thinker(lane: Lane.plan.of(id))
            th.planned = true
            run.thinker = th
            s.tasks.editRows(id) { t, next in
                _ = t.thinkerWrite(.init(text: "The phone", steps: ["Draw a box that says \"Phone\""], means: "It starts on your phone."), next: &next)
                _ = t.thinkerWrite(.init(text: "The servers", steps: ["Draw a box that says \"Servers\""], means: "The servers send the piece you need."), next: &next)
            }
            let first = s.tasks[id]!.liveRows[0].number
            s.tasks.update(id) { _ = $0.tick(first) }
            return run
        }
    }

    func said(_ h: Harness, _ run: TaskRun) async -> [Bool] {
        await h.session.tasks[run.id]?.liveRows.map { $0.lessonSaid == true } ?? []
    }

    @Test("A judged picture that leaves the finished section alone tells its line, once, and the hands are told under Fasty's plan")
    func judgedGood() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let first = try #require(await h.session.tasks[run.id]?.liveRows.first?.number)
        run.postedBatches = 2
        await h.session.take(run, .judge, look: ("o5", 2), sections: [first])
        let out = await h.session.deliverPlan(run)
        #expect(out.lines.contains { $0.contains("row \(first) was looked at and is right") && $0.contains("It starts on your phone.") })
        #expect(await said(h, run) == [true, false])
        // Judged again: nothing is told twice.
        await h.session.take(run, .judge, look: ("o5", 2), sections: [first])
        #expect(await h.session.deliverPlan(run).lines.isEmpty)
        await h.session.stop()
    }

    @Test("A finished section is judged whether or not the script that finished it drew, and the hands are held until its line is told")
    func heldForASection() async throws {
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook",
            // Drawn in one script, ticked in the next, which draws nothing.
            "on o2\nclick 500,500\nlook",
            "on o3\nstep 1\ntick 1\nlook",
            "on o4\nclick 600,500\nstep 2\ntick 2\nlook",
            "on o5\n" + #"done "drawn""#,
        ], configure: { $0.confirmations = .never }, screen: FakeScreen())
        c.model.thinkingTakes.withLock { $0 = .milliseconds(300) }
        c.model.thoughts.withLock { $0 = [
            thought(brief: aBrief, rows: [(0, "The phone", ["Draw a box that says \"Phone\""], false, false), (0, "The servers", ["Draw a box that says \"Servers\""], false, false)],
                    means: ["It starts on your phone.", "The servers send the piece you need."]),
            thought(), thought(), thought(verdict: "pass"),
        ] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until(.seconds(20)) { answers($0).count == 1 })
        // The part drawn in the second script was still being made: no judgement of it.
        #expect(c.model.thinkingTexts.filter { $0.contains("harness: job judge") }.count == 2)
        #expect(!c.toolOutputs(request: 2).contains("was looked at and is right"))
        // Each section's judgement was there before the hands' next call.
        #expect(c.toolOutputs(request: 3).contains("row 1 was looked at and is right"))
        #expect(c.toolOutputs(request: 4).contains("row 2 was looked at and is right"))
        #expect(stageLines(c.all) == ["It starts on your phone.", "The servers send the piece you need."])
        await c.expectSettled()
    }

    @Test("A section the judgement opens again is not told; a late judgement of a section touched since its look changes nothing, and the section is shown again")
    func notGood() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let th = try #require(run.thinker)
        let first = try #require(await h.session.tasks[run.id]?.liveRows.first?.number)
        run.postedBatches = 2
        th.sectionsShown = [first]
        // The next script drew on the section: what was judged is not what is on screen.
        run.noteMade(CGRect(x: 100, y: 100, width: 80, height: 40), row: first)
        run.postedBatches = 3
        await h.session.take(run, .judge, rows: [.init(number: first, text: "", steps: ["Make the label readable"], reopen: true)], look: ("o5", 2), sections: [first])
        #expect(await h.session.deliverPlan(run).lines.isEmpty)
        #expect(await said(h, run) == [false, false])
        #expect(th.judgeDue && !th.sectionsShown.contains(first))
        // In time: the row is open again, and its line waits.
        await h.session.take(run, .judge, rows: [.init(number: first, text: "", steps: ["Make the label readable"], reopen: true)], look: ("o6", 3), sections: [first])
        let out = await h.session.deliverPlan(run)
        #expect(!out.lines.contains { $0.contains("is right") })
        #expect(await h.session.tasks[run.id]?.liveRows[0].isOpen == true)
        #expect(await said(h, run) == [false, false])
        await h.session.stop()
    }

    @Test("A late judgement of a section the hands left alone is applied: its row opens again, and only that; new rows from an old look are dropped")
    func lateAndApplied() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let rows = try #require(await h.session.tasks[run.id]?.liveRows.map(\.number))
        run.noteMade(CGRect(x: 100, y: 100, width: 80, height: 40), row: rows[0])
        run.postedBatches = 1
        // Since the look, two scripts drew the next section elsewhere.
        run.noteMade(CGRect(x: 600, y: 400, width: 80, height: 40), row: rows[1])
        run.postedBatches = 3
        await h.session.take(run, .judge, rows: [.init(number: rows[0], text: "", steps: ["Make the label readable"], reopen: true), .init(text: "Another part", steps: ["Draw it"])],
                             look: ("o5", 1), sections: [rows[0]])
        let live = try #require(await h.session.tasks[run.id]?.liveRows)
        #expect(live.count == 2 && live[0].isOpen)
        #expect(await h.session.deliverPlan(run).lines.contains { $0.contains("a finished row is open again") })
        #expect(await said(h, run) == [false, false])
        // A stroke of another row that lands on the section touches it.
        #expect(run.untouched(rows[0], since: 1))
        run.noteMade(CGRect(x: 120, y: 110, width: 10, height: 10), row: rows[1])
        #expect(!run.untouched(rows[0], since: 1))
        await h.session.stop()
    }

    @Test("A judgement that asked for nothing is not lost to newer drawing: the section it saw finished is told")
    func lateButGood() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let first = try #require(await h.session.tasks[run.id]?.liveRows.first?.number)
        run.postedBatches = 4
        await h.session.take(run, .judge, look: ("o5", 2), sections: [first])
        #expect(await h.session.deliverPlan(run).lines.contains { $0.contains("is right") })
        #expect(await said(h, run) == [true, false])
        await h.session.stop()
    }

    @Test("A final check that fails tells nothing; one that passes tells every finished section still waiting, in order")
    func theFinalCheck() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let rows = try #require(await h.session.tasks[run.id]?.liveRows.map(\.number))
        await h.session.inside { s in s.tasks.update(run.id) { _ = $0.tick(rows[1]) } }
        await h.session.take(run, .check, look: ("o9", 0), sections: rows, verdict: .fail)
        #expect(await h.session.deliverPlan(run).lines.isEmpty)
        #expect(await said(h, run) == [false, false])
        await h.session.take(run, .check, look: ("o9", 0), sections: rows, verdict: .pass)
        let out = await h.session.deliverPlan(run).lines.filter { $0.contains("is right") }
        #expect(out.count == 2 && out[0].contains("your phone") && out[1].contains("servers send"))
        // Both are told, one after the other.
        #expect(await h.session.stage.part(run.id)?.beats.compactMap(\.line).count == 2)
        await h.session.stop()
    }

    @Test("A told section is marked where it was made: with a box while the hands go on, left clear in the dark when it is the last")
    func pointedAt() async throws {
        let h = await Harness(scripts: [])
        let run = await lesson(h)
        let rows = try #require(await h.session.tasks[run.id]?.liveRows.map(\.number))
        // What Fasty pressed while a row was in hand is where that row was made.
        _ = await h.session.screenView(run)
        await h.session.inside { s in
            s.own(run, CGRect(x: 300, y: 200, width: 80, height: 40))
            s.own(run, CGRect(x: 340, y: 260, width: 60, height: 20))
        }
        let inHand = try #require(await h.session.tasks[run.id]?.rowInHand?.number)
        #expect(run.sectionBoxes[inHand] == CGRect(x: 300, y: 200, width: 100, height: 80))
        run.sectionBoxes[rows[0]] = CGRect(x: 100, y: 100, width: 120, height: 60)
        await h.session.take(run, .judge, look: ("o5", 0), sections: [rows[0]])
        _ = await h.session.deliverPlan(run)
        let first = await h.session.stage.part(run.id)
        guard case .mark(.box, .pin(let n), nil, _)? = first?.beats.first?.items.first else { Issue.record("no box"); return }
        #expect(first?.pins[n]?.frame == CGRect(x: 100, y: 100, width: 120, height: 60))
        await h.session.inside { s in s.tasks.update(run.id) { _ = $0.tick(rows[1]) } }
        await h.session.take(run, .judge, look: ("o6", 0), sections: [rows[1]])
        _ = await h.session.deliverPlan(run)
        let last = await h.session.stage.part(run.id)?.beats.last?.items.first
        guard case .spot? = last else { Issue.record("not left clear: \(String(describing: last))"); return }
        await h.session.stop()
    }

    @Test("A lesson end to end: the thinker plans sections with their lines, each is told when its section is found right, and a long answer goes to the reading panel")
    func endToEnd() async throws {
        let answer = "The drawing shows the path of a request. " + String(repeating: "Your phone asks, the servers answer with the piece you need, and the rest follows while the start plays. ", count: 4)
        let c = await Conversation(scripts: [
            "on o1\nthink\nopen app \"Fixture\"\nlook",
            "on o2\n" + "step 1\ntick 1" + "\nlook",
            "on o3\n" + #"done "\#(answer)""#,
        ])
        c.model.thoughts.withLock { $0 = [
            thought(brief: aBrief, rows: [(0, "The phone", ["Draw a box that says \"Phone\""], false, false)], means: ["It starts on your phone."]),
            thought(verdict: "pass"),
        ] }
        await c.session.submit("Explain on the canvas how a request travels", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        let told = stageLines(c.all)
        #expect(told == ["It starts on your phone."])
        // The line came before the answer, and the answer was not cut and not put in the capsule.
        let lessonAt = try #require(c.all.firstIndex { if case .stageLine = $0 { true } else { false } })
        let answerAt = try #require(c.all.firstIndex { if case .explanation = $0 { true } else { false } })
        #expect(lessonAt < answerAt)
        #expect(!c.all.contains { if case .answer = $0 { true } else { false } })
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.result?.summary.hasPrefix("The drawing shows the path of a request.") == true)
        #expect((t.result?.summary.count ?? 0) >= answer.trimmingCharacters(in: .whitespaces).count)
        #expect(t.liveRows.first?.lessonSaid == true)
        #expect(c.all.contains { if case .explanation(let id, _) = $0 { id == t.id } else { false } })
        await c.expectSettled()
    }

    @Test("A short answer still goes to the capsule")
    func shortStaysShort() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "Made it bold.""#])
        await c.session.submit("Make it bold", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.all.contains(.answer("Made it bold.")))
        #expect(!c.all.contains { if case .explanation = $0 { true } else { false } })
        await c.expectSettled()
    }
}

@Suite("Speech while Fasty speaks", .serialized)
struct SpeechOverFastyTests {
    /// Hands-free, Fasty's voice taken out of the microphone, the owner's voice recorded, a task
    /// running, and Fasty speaking.
    func whileItSpeaks(model: (any GateClassifier)? = nil) async -> PipelineHarness {
        var h = await PipelineHarness(classifier: model)
        h.context.hearsWhileSpeaking = true
        h.context.hasVoiceProfile = true
        h.context.fastySpeaking = true
        h.session.taskRunning = true
        return h
    }

    func briefs(_ out: [PipelineAction]) -> [String] { out.compactMap { if case .brief(let b, _) = $0 { b } else { nil } } }

    @Test("A spoken reply is ended by his voice")
    func aReplyIsEnded() async {
        var h = await whileItSpeaks()
        await h.send(.speechStarted)
        #expect(await h.send(.speaker(.me, final: false)).contains(.stopReply))
    }

    @Test("Wait, go back, again and go on, said alone while something is explained, work on it at once")
    func movesOnTheStage() async {
        let gate = Gate(classifier: nil)
        var g = GateContext(mode: .open, speaker: .me)
        g.explanation = "for t1; the line shown now: \"one\""
        for (words, control) in [("wait", Control.halt), ("next", .next), ("go back", .back), ("again", .again), ("go on", .resume)] {
            let d = await gate.decide(Utterance(text: words, source: .handsFree), context: g)
            #expect(d.kind == .control && d.control == control, "\(words)")
        }
        // With nothing explained "again" is no word of the stage's.
        g.explanation = nil
        #expect(await gate.decide(Utterance(text: "again", source: .handsFree), context: g).control == nil)
    }

    @Test("A question in his own voice over Fasty goes to the Gate like any words")
    func aQuestionIsHeard() async {
        let script = PartialScript("why@0.3 does@0.5 it@0.6 wait@0.9 there@1.2")
        var h = await whileItSpeaks(model: ScriptedGateModel())
        let mine = await h.speak(script, speaker: .me)
        #expect(mine.routes.count == 1)
    }

    @Test("Without echo removal Fasty is deaf while it speaks")
    func deafWithoutEchoRemoval() async {
        var h = await whileItSpeaks()
        h.context.hearsWhileSpeaking = false
        #expect(await h.send(.speechStarted).isEmpty)
        #expect(await h.send(.partial(PartialScript("stop@0.5").partials.last!)).isEmpty)
    }

    @Test("Speech heard while Fasty itself speaks never skips the Gate as engaged")
    func neverEngaged() async {
        // The context: engaged, matched voice, quiet room, and Fasty speaking.
        var c = ListeningContext()
        c.engaged = true
        c.speaker = .me
        #expect(c.noGate)
        c.fastySpeaking = true
        #expect(!c.noGate)
        // The Gate: the same words are taken as engaged in quiet, and asked of the model (here:
        // none, so ignored) when they were heard over Fasty's voice.
        let gate = Gate(classifier: nil)
        await gate.noteAddressed()
        var g = GateContext(mode: .open, speaker: .me)
        let u = Utterance(text: "open my calendar", source: .handsFree)
        #expect(await gate.decide(u, context: g).rule == "engaged")
        await gate.noteAddressed()
        g.overFasty = true
        let d = await gate.decide(u, context: g)
        #expect(d.kind == .ignore && d.rule == "no model")
    }

    @Test("Speech over a spoken reply carries that with it to the Gate, even when the reply was ended on the way; no task starts on it as engaged")
    func overAReply() async {
        var h = await PipelineHarness(classifier: ScriptedGateModel())
        h.context.hearsWhileSpeaking = true
        h.context.hasVoiceProfile = true
        h.context.fastySpeaking = true
        await h.gate.noteAddressed(now: h.clock)
        let script = PartialScript("open@0.3 my@0.5 calendar@0.9")
        var out = await h.startSaying(script)
        // His voice ended the reply.
        h.context.fastySpeaking = false
        out += await h.send(.voiceEnded(script.text))
        #expect(out.starts.allSatisfy { !$0.confirmed }, "a task started with no Gate question on speech heard over Fasty's voice")
        out += await h.send(.segment(script.segment(), voiceEndedAt: h.clock))
        let route = out.routes.first
        #expect(route?.utterance.overFasty == true)
        if let route {
            #expect(ListeningPipeline.gateContext(for: route, session: h.session, h.context).overFasty)
        }
    }
}
