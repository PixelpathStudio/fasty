import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyPlatform

// THIRD_RUN_PLAN section 9, step 4: the audit's defects, one test each. A step that closes or
// cannot be undone needs the owner's whole turn, read (one rule: `Session.wholeTurn`); a turn
// the judge read as unfinished stays open to an explicit bound; every routing taken on a
// default can be taken back; a check's finding is kept; `busy` is not `blocked`.

/// One window (number 7, pid 4242) whose full screen is what its own Accessibility flag says.
private final class FlagScene: SceneSource, @unchecked Sendable {
    let full = Mutex(false)
    /// The flag of the app's main window, when that is another window than the target.
    let mainFull = Mutex(false)
    let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
    static let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    let asked = Mutex<[CGRect?]>([])

    var bounds: CGRect { full.withLock { $0 } ? display.frame : Self.frame }
    func scene() async -> Scene {
        let w = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: "dev.fasty.Fixture", title: "Fixture", bounds: bounds, layer: 0)
        return Scene(windows: [w], displays: [display], frontmostPID: 4242, frontmostBundleID: "dev.fasty.Fixture", frontmostName: "Fixture",
                     displayGeneration: 0, spaceGeneration: 0)
    }
    func frontWindowIsFullScreen() async -> Bool { false }
    func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { nil }
    func windowFlags(pid: pid_t, frame: CGRect?) async -> WindowFlags? {
        asked.withLock { $0.append(frame) }
        // The window at `frame` is the target; with no frame the app's main window answers.
        return WindowFlags(fullScreen: frame == nil ? mainFull.withLock { $0 } : full.withLock { $0 }, minimised: 0)
    }
}

/// A working run of one task, with no loop: the rule under test is called on it directly.
private func aRun(_ h: Harness) async -> TaskRun {
    await h.session.inside { s in
        guard case .added(let id) = s.tasks.add(TaskRequest(text: "Tidy the page")), let t = s.tasks[id] else { fatalError("not added") }
        let run = s.admit(t)
        s.setStatus(id, .running)
        s.markRunning(run)
        run.taskApps = [4242]
        return run
    }
}

private func said(_ text: String, turn: UInt64, relation: TurnRelation? = nil, finished: Bool? = true, status: String = "") -> TaskRequest {
    TaskRequest(text: text, authority: .strong, source: .voice, spokenAt: .now, turn: TurnID(turn), piece: UtteranceID(turn), finished: finished, relation: relation, status: status)
}

@Suite("Third run, step 4: the whole turn, read (audit 1, 2, 3, 7)", .serialized)
struct WholeTurnTests {
    @Test("Audit 1: a step that needs the whole turn is not taken over words the hands have not read, whatever kind they are")
    func unreadWordsStopTheStep() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        #expect(await h.session.wholeTurn(run, before: "click") == .go)
        run.pendingAmendments = [Amendment(text: "and one more thing", authority: .strong)]
        #expect(await h.session.wholeTurn(run, before: "click") == .notTaken(Session.notTakenUnread))
        run.pendingAmendments = [Amendment(text: Session.alsoHeardLine("a better hearing"), authority: .strong, kind: .revises)]
        #expect(await h.session.wholeTurn(run, before: "click") == .notTaken(Session.notTakenUnread))
        run.pendingAmendments = [Amendment(text: "not that one", authority: .strong, kind: .corrects)]
        #expect(await h.session.wholeTurn(run, before: "click") == .notTaken(Session.notTakenCorrected))
        // Read: the step is taken again.
        let lines = await h.session.inside { $0.takeUnread(run) }
        #expect(lines.count == 2 && !run.unread)
        #expect(await h.session.wholeTurn(run, before: "click") == .go)
        await h.session.stop()
    }

    @Test("Audit 2: words that arrive while `done` is checked are not dropped: the task does not end, and the hands read them")
    func wordsDuringTheCheck() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\n" + #"done "Made it bold""#, "on o2\n" + #"done "Made both bold""#],
                                   configure: { $0.confirmations = .never })
        // The check takes a moment (the scripted model's delay is the model's own): the words come during it.
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"met","missing":""}"# }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count >= 1 })
        // Unread words at the task's exit, however they got there.
        let id = await c.session.tasks.items.first?.id
        await c.session.inside { s in
            if let id, let run = s.runs[id] { run.pendingAmendments.append(Amendment(text: "and the footer too", authority: .strong)) }
        }
        #expect(await c.until { answers($0).count == 1 })
        // Whichever side of the exit the words landed on, they were never lost: either the
        // first `done` was not taken and the second script read them, or the task had ended
        // before they arrived.
        if c.model.allRequests.count == 2 {
            #expect(answers(c.all) == ["Made both bold"])
            #expect(c.toolOutputs(request: 1).contains("and the footer too"))
        }
        await c.session.stop()
    }

    @Test("Audit 2: the task's one exit goes through the rule: with unread words `done` is not taken, in any declared state")
    func theExitReadsFirst() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        run.pendingAmendments = [Amendment(text: "and the footer too", authority: .strong)]
        let goesOn = await h.session.finishChecked(run, "Made it bold", state: .gaps, gap: "the footer", callID: nil, results: nil)
        #expect(goesOn, "the task ended over words its hands had not read")
        #expect(await h.session.taskSummaries.first?.status == .running)
        #expect(!run.unread)
        let told = await h.session.inside { _ in "\(run.pending)" }
        #expect(told.contains("your `done` was not taken") && told.contains("and the footer too"))
        await h.session.stop()
    }

    @Test("Audit 3: the owner's voice holds such a step from the first moment, for any working task, before any decision")
    func theVoiceHoldsBeforeTheDecision() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        let t0 = MonoInstant.now
        #expect(await h.session.inside { $0.turnHolds(run, now: t0) } == nil)
        await h.session.ownerVoice(.speaking(sure: true), now: t0)
        #expect(await h.session.inside { $0.sentence } == nil)
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(1))) } == "you to finish speaking")
        // A voice that goes on and brings no words holds nothing past its own bound.
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(Session.turnStaleSeconds + 0.5))) } == nil)
        await h.session.ownerVoice(.quiet, now: t0.advanced(by: .seconds(2)))
        // Quiet: the words it brought are still being read, for the hard pause and no longer.
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(2.1))) } == "you to finish speaking")
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(2.1 + PauseTiming.today.hardPause))) } == nil)
        await h.session.stop()
    }

    @Test("An app a task only looked at when it began is free once it works in another; one it works in stays its own")
    func onlyLookedAt() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        await h.session.inside { s in
            _ = s.leases.claim(77, for: run.id, looking: true)
            run.taskApps = []
        }
        await h.session.noteTaskApp(run, 77)
        await h.session.noteTaskApp(run, 78)
        #expect(await h.session.inside { $0.leases.apps(of: run.id) } == [77, 78])
        await h.session.inside { s in run.taskApps = []; _ = s.leases.leave(run.id); _ = s.leases.claim(78, for: run.id, looking: true); _ = s.leases.claim(79, for: run.id, looking: true) }
        await h.session.noteTaskApp(run, 77)
        #expect(await h.session.inside { $0.leases.apps(of: run.id) } == [77])
        // A look that brings an app in front asks for it, and is no work there either.
        #expect(await h.session.claimApp(run, 80) == .go)
        #expect(await h.session.inside { $0.leases.apps(of: run.id) } == [77, 80])
        await h.session.noteTaskApp(run, 77)
        #expect(await h.session.inside { $0.leases.apps(of: run.id) } == [77])
        await h.session.stop()
    }

    @Test("Words the hands have read leave the task: the step they are writing is not posted; unread words stop nothing")
    func leavingWordsStopTheStep() async {
        for read in [true, false] {
            let h = await Harness(scripts: [])
            let run = await aRun(h)
            await h.session.inside { s in
                s.tasks.update(run.id) {
                    $0.begins(with: "Tidy the page", piece: UtteranceID(1), authority: .strong)
                    $0.continueTurn("find the news", piece: UtteranceID(2), whole: "Tidy the page find the news", authority: .strong)
                }
                run.running = true
                if read { run.readAt[UtteranceID(2)] = .now }
                var w = Session.RoutedWords(piece: UtteranceID(2), request: said("find the news", turn: 2), routing: .continued(run.id), at: .now)
                w.holds = false
                s.routedWords.append(w)
            }
            await h.session.judged(piece: UtteranceID(2), turn: TurnID(2), GateAnswer(forFasty: .no, relation: .notForFasty))
            #expect(run.corrected == read)
            await h.session.inside { _ in run.running = false }
            await h.session.stop()
        }
    }

    @Test("A step that waits for the owner's turn gives the pointer and keyboard to the other tasks meanwhile")
    func theWaitHoldsNothing() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        #expect(await h.session.takeHands(run) == .go)
        await h.session.ownerVoice(.speaking(sure: true), now: .now)
        let wait = Task { await h.session.wholeTurn(run, before: "click") }
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await h.session.inside { $0.leases.handsTask } == nil)
        run.interrupt = .halt
        #expect(await wait.value == .stopped)
        await h.session.stop()
    }

    @Test("Audit 7: a second transcript that was asked for holds such a step until it comes, says it will not, or its bound passes; when it differs the hands read it first")
    func theSecondTranscriptIsWaitedFor() async {
        let h = await Harness(scripts: [])
        let run = await aRun(h)
        let t0 = MonoInstant.now
        var asked = said("send it to the first name", turn: 4)
        asked.transcriptDue = true
        let r = asked
        await h.session.inside {
            $0.routed(.started(run.id), UtteranceID(4), turn: TurnID(4))
            $0.expectTranscript(r)
        }
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(1))) } == "the second transcript of your words")
        // Past the bound the first words stand.
        #expect(await h.session.inside { $0.turnHolds(run, now: t0.advanced(by: .seconds(Session.transcriptWaitSeconds + 1))) } == nil)
        // It will not come: nothing waits.
        await h.session.inside { $0.expectTranscript(r) }
        await h.session.noTranscript(piece: UtteranceID(4))
        #expect(await h.session.inside { $0.turnHolds(run) } == nil)
        // It comes and differs: it is words the hands have not read.
        await h.session.inside { s in
            s.expectTranscript(r)
            run.loop = Task {}
        }
        await h.session.alsoHeard("send it to the second name", of: SecondWords(words: "send it to the first name", audio: 1, piece: UtteranceID(4), turn: TurnID(4)))
        #expect(await h.session.inside { $0.transcriptDue.isEmpty })
        #expect(run.pendingAmendments.map(\.kind) == [.revises])
        #expect(await h.session.wholeTurn(run, before: "ask") == .notTaken(Session.notTakenUnread))
        await h.session.stop()
    }
}

@Suite("Third run, step 4: the turn the judge read (audit 4, 5, 10e)", .serialized)
struct JudgedTurnTests {
    func hf(_ text: String) -> Utterance { Utterance(text: text, source: .handsFree) }

    @Test("Audit 4: a turn the judge read as unfinished stays open through a pause longer than the hard pause, and closes at its own bound")
    func moreComingHasItsOwnBound() async {
        let h = await Harness(scripts: [])
        let t0 = MonoInstant.now
        #expect(Session.moreComingSeconds > PauseTiming.today.hardPause + 2)
        let (mid, late, unknownMid) = await h.session.inside { s -> (String?, String?, String?) in
            s.ownerVoice(.speaking(sure: true), now: t0)
            s.turnDecided(said("and put the total at the", turn: 1, finished: false))
            s.ownerVoice(.quiet, now: t0.advanced(by: .seconds(1)))
            let mid = s.turnFinished(now: t0.advanced(by: .seconds(1 + 5)))
            let late = s.turnFinished(now: t0.advanced(by: .seconds(1 + Session.moreComingSeconds + 0.1)))
            // With no reading from the judge the safe default stands: the hard pause.
            s.sentence?.finished = nil
            return (mid, late, s.turnFinished(now: t0.advanced(by: .seconds(1 + PauseTiming.today.hardPause + 0.1))))
        }
        #expect(mid == nil, "a 5 s pause ended a turn the judge said was not finished")
        #expect(late != nil, "a turn judged unfinished held past its bound")
        #expect(unknownMid != nil)
        await h.session.stop()
    }

    @Test("Audit 4: speech after Fasty's question is the answer only when the judge reads it as one")
    func speechAfterAQuestion() async {
        var ctx = GateContext(mode: .open, speaker: .me)
        ctx.openQuestion = OpenQuestion(text: "Which file?", options: ["The first", "The second"], kind: .model)
        let more = await Gate(classifier: ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: false, relation: .adds)))
            .decide(hf("and then put it in the shared folder"), context: ctx)
        #expect(more.kind == .task && more.relation == .adds && more.finished == false)
        let answer = await Gate(classifier: ScriptedJudgeModel(GateAnswer(forFasty: .yes, finished: true, relation: .answers)))
            .decide(hf("the one from this morning"), context: ctx)
        #expect(answer.kind == .answer)
        // The question's own words never need a model.
        #expect(await Gate().decide(hf("the second"), context: ctx).kind == .answer)
    }

    @Test("Audit 5: a question about Fasty's work is always answered, also when its words went to a task on the default, and they leave that task")
    func aLateQuestionIsAnswered() async {
        let c = await Conversation(scripts: ["on o1\nwait ~700\nclick e2\nlook", "on o2\n" + #"done "finished""#], configure: { $0.confirmations = .never })
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(150))
        var r = said("how far along is it", turn: 2, relation: nil, finished: nil)
        r.verdictDue = true
        await c.session.handle(.task(r))
        #expect(await c.session.tasks.items.first?.additions.count == 1)
        await c.session.judged(piece: UtteranceID(2), turn: TurnID(2),
                               GateAnswer(forFasty: .yes, finished: true, relation: .question, status: "It is opening the document."))
        #expect(await c.until(.seconds(2)) { answers($0).contains("It is opening the document.") })
        #expect(await c.session.tasks.items.first?.additions.isEmpty == true)
        #expect(await c.session.taskSummaries.count == 1)
        // Words no longer in hand: the question is answered all the same.
        await c.session.judged(piece: UtteranceID(9), turn: TurnID(9),
                               GateAnswer(forFasty: .yes, finished: true, relation: .question, status: "Still opening it."))
        #expect(await c.until(.seconds(2)) { answers($0).contains("Still opening it.") })
        #expect(await c.until { answers($0).last == "finished" })
        await c.session.stop()
    }

    @Test("Audit 5: a task started on words that were no request leaves the list when the judge says so, also after it acted, and that is said")
    func aStartedTaskIsTakenBack() async {
        let c = await Conversation(scripts: ["on o1\nclick e2\nwait ~3000\nlook", "on o2\n" + #"done "finished""#], configure: { $0.confirmations = .never })
        var r = said("good morning there", turn: 1, relation: nil, finished: nil)
        r.verdictDue = true
        await c.session.handle(.task(r))
        // Until its click has run and is counted as a step that acted.
        for _ in 0..<200 {
            if await c.session.inside({ s in s.runs.values.contains { $0.actedSteps > 0 } }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(clicks(on: 2, in: await c.input.actions) == 1)
        await c.session.judged(piece: UtteranceID(1), turn: TurnID(1), GateAnswer(forFasty: .yes, finished: false, relation: .noRequestYet))
        #expect(await c.session.taskSummaries.isEmpty)
        // The line reaches the listener a moment after the session sent it.
        #expect(await c.until(.seconds(2)) { events in
            events.contains { if case .brief(let t) = $0 { t.contains("those words were not a request") && t.contains("had already run") } else { false } }
        })
        #expect(!answers(c.all).contains("finished"))
        await c.session.stop()
    }

    @Test("Audit 5: a part of a turn that went on with a task's request leaves it again, and the request is what it was")
    func aPartOfATurnLeaves() {
        var t = TaskItem(id: UUID(), number: 1, text: "open the report", authority: .strong, source: .voice, createdAt: Date())
        t.begins(with: "open the report", piece: UtteranceID(1))
        t.continueTurn("what are you doing", piece: UtteranceID(2), whole: "open the report what are you doing", authority: .strong)
        #expect(t.text == "open the report what are you doing")
        let left = t.takeBack(piece: UtteranceID(2))
        #expect(left == "what are you doing" && t.text == "open the report")
        let again = t.takeBack(piece: UtteranceID(2))
        #expect(again == nil)
    }
}

@Suite("Third run, step 4: the check's finding, `busy`, the grammar (audit 6, 8, 10c)", .serialized)
struct CheckAndWaitTests {
    @Test("Audit 6: a check that found the result not there is not erased by saying `done` again: with no step since, the task ends not finished")
    func theFindingIsKept() async {
        let c = await Conversation(scripts: ["on o1\n" + #"done "Made it bold""#, "on o2\n" + #"done "Made it bold""#], configure: { $0.confirmations = .never })
        c.model.doneCheckAnswer.withLock { $0 = #"{"verdict":"not_met","missing":"no step was taken"}"# }
        await c.session.submit("Make the title bold", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.lastTasks().first?.status == .incomplete)
        #expect(answers(c.all).first?.contains("no step was taken") == true)
        #expect(await c.session.tasks.items.first?.result?.state == .notMet)
        #expect(c.model.doneCheckInputs.withLock { $0.count } == 1)
        await c.session.stop()
    }

    @Test("Audit 8: the first time a blocker lasts the bound the step ends `busy`; the same blocker again is waited out with no outcome, until it goes")
    func busyIsWaitedOutTheSecondTime() async {
        let scene = TwoAppScene(fullScreen: true)
        let h = await Harness(scripts: [], scene: scene, configure: { $0.routableWaitSeconds = 0.3 })
        let run = await aRun(h)
        guard case .busy(let why) = await h.session.takeHands(run) else { Issue.record("the first wait did not end busy"); return }
        #expect(why.contains("Nothing was refused"))
        #expect(Outcome.busy(why).description.hasPrefix("busy"))
        #expect(run.blockers[.hands]?.times == 1)
        // Not yet told to the model: the next step ends on it at once, it is not waited out.
        guard case .busy = await h.session.takeHands(run) else { Issue.record("a blocker the model never heard of was waited out"); return }
        run.blockers[.hands]?.told = true
        let ended = Mutex<Session.WaitEnd?>(nil)
        let second = Task { let e = await h.session.takeHands(run); ended.withLock { $0 = e } }
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(ended.withLock { $0 } == nil, "the same blocker ended a second step with an outcome: a loop of model calls")
        #expect(await h.session.taskSummaries.first?.step?.hasSuffix(Session.waitingItOut) == true)
        scene.fullScreen.withLock { $0 = false }
        await second.value
        #expect(ended.withLock { $0 } == .go)
        #expect(run.blockers[.hands] == nil)
        await h.session.stop()
    }

    @Test("Audit 8: the prompt has one meaning for each word: `busy` keeps the goal, `blocked` leaves it")
    func thePromptDoesNotContradictItself() {
        let p = Prompts.developer
        #expect(p.contains("its result is `busy`") && p.contains("Nothing was refused and the goal stays"))
        #expect(p.contains("`blocked` and `declined by user` are refusals"))
        #expect(!p.contains("its result is `blocked` and names what is in the way"))
        #expect(Prompts.version == "2026-12-29.1")
    }

    @Test("Audit 10c: a summary written without quotes that begins with a state's word is a summary, not a state")
    func theDoneGrammar() {
        func verb(_ line: String) -> Verb? {
            if case .command(let v) = FCLLineParser.parse(line) { return v }
            return nil
        }
        if case .done(let text, let state, let gap)? = verb("done gaps in the report were filled") {
            #expect(state == .met && gap == nil && text.contains("gaps in the report"))
        } else {
            Issue.record("not a done")
        }
        #expect(verb(#"done gaps "Wrote the summary." "the third source would not open""#) == .done("Wrote the summary.", state: .gaps, gap: "the third source would not open"))
        #expect(verb(#"done notmet "the page would not open""#) == .done("the page would not open", state: .notMet, gap: nil))
        #expect(verb("done gaps") == nil)
    }
}

@Suite("Third run, step 4: the window arrangement (audit 10a, 10d, plan E)", .serialized)
struct ArrangementStepFourTests {
    func result() -> CommandResult { CommandResult(id: CommandID(batch: 1, index: 0), line: "key cmd+f", outcome: .ok, startedAt: .now) }
    var before: WindowArrangement { WindowArrangement(pid: 4242, number: 7, frame: FlagScene.frame, flags: WindowFlags(fullScreen: false, minimised: 0)) }

    /// The check around one step, as the loop makes it.
    func checked(_ h: Harness, _ run: TaskRun, _ verb: Verb) async -> CommandResult {
        var none: FreshnessFingerprint?
        return await h.session.arrangementChecked(run, before: before, verb: verb, result(), baseline: &none)
    }

    @Test("L10: a full screen that a step did not declare is put back by the harness, and the result says so once it is really back")
    func anUnmeantFullScreenIsUndone() async {
        let scene = FlagScene()
        let h = await Harness(scripts: [], scene: scene)
        await h.input.setOnPerform { if case .arrange(.exitFullScreen, _, _) = $0 { scene.full.withLock { $0 = false } } }
        let run = await aRun(h)
        run.commandPosted = true
        scene.full.withLock { $0 = true }
        let r = await checked(h, run, .key([KeyChord(modifiers: [.command], key: "f")]))
        #expect(await h.input.arranged == [.exitFullScreen])
        #expect(r.detail?.contains("it is as it was") == true)
        #expect(!scene.full.withLock { $0 })
        await h.session.stop()
    }

    @Test("L10: a window that does not go back is never reported as put back")
    func aFailedPutBackIsSaid() async {
        let scene = FlagScene()
        let h = await Harness(scripts: [], scene: scene)
        let run = await aRun(h)
        run.commandPosted = true
        scene.full.withLock { $0 = true }
        let r = await checked(h, run, .key([KeyChord(modifiers: [.command], key: "f")]))
        #expect(await h.input.arranged == [.exitFullScreen])
        #expect(r.detail?.contains("it did not go back") == true && r.detail?.contains("window exitfullscreen") == true)
        await h.session.stop()
    }

    @Test("Audit 10a: the flags are read from the target window, by its frame, not from the app's main window")
    func theTargetWindowIsRead() async {
        let scene = FlagScene()
        // Another window of the app, its main one, is in full screen; the target is not.
        scene.mainFull.withLock { $0 = true }
        let h = await Harness(scripts: [], scene: scene)
        let run = await aRun(h)
        let now = await h.session.arrangement(run, of: 4242)
        #expect(now?.flags?.fullScreen == false)
        #expect(scene.asked.withLock { $0.last ?? nil } == FlagScene.frame)
        run.commandPosted = true
        let r = await checked(h, run, .key([KeyChord(modifiers: [.command], key: "f")]))
        #expect(r.detail == nil)
        await h.session.stop()
    }

    @Test("L9: a window Fasty itself moves while a step is on its way was not moved by the step")
    func fastysOwnMoveIsNotTheSteps() async {
        let h = await Harness(scripts: [])
        let from = MonoInstant.now
        #expect(await h.session.inside { !$0.movedByFasty(7, since: from) })
        _ = await h.session.place(7, pid: 4242, from: FlagScene.frame, to: FlagScene.frame.offsetBy(dx: 50, dy: 0))
        #expect(await h.session.inside { $0.movedByFasty(7, since: from) })
        #expect(await h.session.inside { !$0.movedByFasty(7, since: .now) }, "a step begun after the move is judged by what it does")
        await h.session.stop()
    }
}

@Suite("Third run, step 4: the real set's own measures (audit 9)")
struct RealSetStepFourTests {
    func rec(_ t: Double, _ kind: String, _ data: [String: JSONValue] = [:]) -> TraceRecord { TraceRecord(t: t, kind: kind, data: .object(data)) }
    func burst(_ start: Double, words: String = "one two three") -> RealCase.Burst {
        RealCase.Burst(text: words, start: start, speechSeconds: 1, endedAfter: 0.3, decidedAfter: 0.3, voice: "me")
    }

    @Test("A case's requests are its own: every burst up to the first recorded end of a task, however long the pauses, unless a person marked the ends")
    func theCasesOwnRequests() {
        var c = RealCase(id: "c-1", sourceTrace: "s", bursts: [burst(0), burst(6), burst(12), burst(40)], outcome: RealCase.Outcome())
        let hash = c.hash
        // Nothing known of where a task ended: one request.
        #expect(c.requests == [[0, 1, 2, 3]])
        c.firstTaskEndAt = 30
        #expect(c.requests == [[0, 1, 2], [3]])
        c.requestEnds = [2]
        #expect(c.requests == [[0, 1], [2, 3]])
        c.kind = .status
        c.statusBursts = [4]
        #expect(c.requests == [[0, 1], [2]])
        // None of it is part of the frozen case.
        #expect(c.intact && c.hash == hash)
    }

    @Test("A `done` between two bursts 5 s apart of one request fails, whatever pause the harness uses")
    func theEpisodeIsNotTheHardPause() {
        func b(_ i: Int, _ start: Double) -> [TraceRecord] {
            [("start", start), ("voiceEnd", start + 1), ("segment", start + 1.4)].map {
                rec($0.1, "realset.burst", ["burst": .number(Double(i)), "event": .string($0.0), "forFasty": true])
            }
        }
        let done = rec(4, "command", ["verb": "done", "line": "done", "task": "t1", "outcome": "ok", "posted": true])
        let records = (b(0, 0) + b(1, 6) + [done]).sorted { $0.t < $1.t }
        let a = RealSetAssertions(records: records, kind: .answer, requests: [[0, 1]])
        #expect(a.failures.contains { $0.contains("`done`") && $0.contains("before the last burst of the request") })
    }

    @Test("The drawing's measures are read from the trace: strokes posted and refused per script, the tool kept, text entries, seconds and looks per section")
    func theDrawingMeasures() {
        func cmd(_ t: Double, _ verb: String, _ outcome: String = "ok", posted: Bool = true) -> TraceRecord {
            rec(t, "command", ["verb": .string(verb), "line": .string(verb), "task": "t1", "outcome": .string(outcome), "posted": .bool(posted)])
        }
        let records = [
            rec(1, "turn.request", ["lane": "act"]),
            cmd(2, "click"), cmd(3, "drag"), cmd(4, "drag"), cmd(5, "path", "failed: off the board", posted: false), cmd(6, "drag", "skipped: after a failure", posted: false),
            rec(7, "obs"),
            rec(8, "turn.request", ["lane": "act"]),
            cmd(9, "drag"), cmd(10, "key"), cmd(11, "drag"), cmd(12, "type"), cmd(13, "tick"),
            rec(14, "obs"),
        ]
        let d = DrawingMeasures(records: records)
        #expect(d.strokesTried == 6 && d.strokesPosted == 4)
        #expect(d.refusedPerBatch == [1, 0])
        // Script 1: the second and third stroke followed a stroke with no new choice; script 2:
        // something else was chosen between, which is not the same tool chosen again.
        #expect(d.toolKeptOf == 2 && d.toolKept == 2)
        // The same choice before each of three strokes is the tool chosen again, twice; one after
        // text, or another tool, had to be chosen.
        func click(_ t: Double, _ id: String) -> TraceRecord { rec(t, "command", ["verb": "click", "line": .string("click \(id)"), "outcome": "ok", "posted": true]) }
        let again = DrawingMeasures(records: [rec(1, "turn.request", ["lane": "act"]), click(2, "e1"), cmd(3, "drag"), click(4, "e1"), cmd(5, "drag"), click(6, "e1"), cmd(7, "drag"),
                                              click(8, "e2"), cmd(9, "drag"), cmd(10, "type"), click(11, "e2"), cmd(12, "drag")])
        #expect(again.toolKeptOf == 2 && again.toolKept == 0)
        #expect(d.textEntries == 1)
        #expect(d.secondsPerSection == [11] && d.looksPerSection == [1])
        #expect(RealSetAssertions(records: records, kind: .whiteboard).drawing == d)
        #expect(RealSetAssertions(records: records, kind: .document).drawing == nil)
        #expect(!d.line.isEmpty && d.json["strokesPosted"]?.intValue == 4)
        // One of six strokes refused is more than one in ten; three pairs are too few to judge the tool by.
        #expect(d.faults.count == 1 && d.faults[0].contains("1 of 6 strokes"))
        var slow = DrawingMeasures(records: [])
        #expect(slow.faults == ["nothing was drawn"])
        slow.strokesTried = 20
        slow.strokesPosted = 20
        slow.toolKeptOf = 10
        slow.toolKept = 5
        slow.secondsPerSection = [60]
        #expect(slow.faults.isEmpty)
        slow.toolKept = 4
        slow.secondsPerSection = [60, 75]
        #expect(slow.faults.count == 2)
    }
}
