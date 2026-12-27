import Foundation
import Synchronization
import Testing
@testable import FastyCore
import FastyPlatform

/// SMART_DESIGN_PLAN step 1 (sections 5.11, 5.12, 5.14): the turn is the unit of hearing, the
/// cloud transcript never holds a request back, and one meter counts every call against one
/// daily ceiling.

@Suite("One spend meter, one daily ceiling")
struct SpendBookTests {
    @Test("Every kind of call is counted for the task it was made for; calls before the task starts go to it")
    func everyCallIsCounted() {
        let book = SpendBook(ledger: SpendLedger(cap: 10))
        // The "for Fasty" question and the transcript come before the request's task.
        book.add(.gate, dollars: 0.001)
        book.add(.transcript, dollars: 0.002)
        let id = UUID()
        book.taskRunning(id)
        book.add(.hands, dollars: 0.05)
        book.add(.hands, dollars: 0.05)
        book.add(.thinker, dollars: 0.2)
        book.add(.judge, dollars: 0.01)
        book.add(.injection, dollars: 0.01)
        book.add(.place, dollars: 0.02)
        book.addPictures(3)
        let m = book.meter(id)
        #expect(m?.calls[.hands] == 2 && m?.calls[.gate] == 1 && m?.calls[.transcript] == 1 && m?.calls[.thinker] == 1)
        #expect(m?.pictures == 3)
        #expect(abs((m?.total ?? 0) - 0.343) < 1e-9)
        #expect(abs(book.spentToday - 0.343) < 1e-9)
        // After it stopped, a call belongs to the next task.
        book.taskStopped(id)
        book.add(.gate, dollars: 0.001)
        #expect(book.meter(id)?.calls[.gate] == 1)
        let next = UUID()
        book.taskRunning(next)
        #expect(book.meter(next)?.calls[.gate] == 1)
    }

    @Test("The ceiling is the one stop: no call at it, calls again once it is raised")
    func theCeiling() {
        let saved = Mutex<[Double]>([])
        let book = SpendBook(ledger: SpendLedger(cap: 1)) { l in saved.withLock { $0.append(l.dollars) } }
        #expect(SpendBook.defaultCeiling == 10)
        #expect(book.mayCall)
        book.add(.hands, dollars: 0.6)
        #expect(book.mayCall)
        book.add(.thinker, dollars: 0.4)
        #expect(!book.mayCall)
        book.setCeiling(2)
        #expect(book.mayCall && book.ceiling == 2)
        // Every change is handed over to be saved.
        #expect(saved.withLock { $0.count } == 3)
    }

    @Test("At the ceiling a task ends as incomplete with the reason, a line says so, and the model is not called")
    func aTaskEndsAtTheDailyLimit() async {
        let book = SpendBook(ledger: SpendLedger(dollars: 5, cap: 5))
        let c = await Conversation(scripts: ["on o1\nclick e2\ndone \"bold\""], configure: { $0.confirmations = .never }, spend: book)
        await c.session.submit("Make it bold", source: .typed)
        #expect(await c.until { _ in c.lastTasks().first?.status == .incomplete })
        #expect(c.briefs().contains { $0.contains("daily limit") })
        #expect(c.model.allRequests.isEmpty)
        #expect(await c.input.actions.isEmpty)
    }

    @Test("Below the ceiling nothing else stops a task for what it costs, and its calls are on its meter")
    func noOtherSpendStop() async {
        let book = SpendBook(ledger: SpendLedger(cap: 10))
        let c = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\ndone \"bold\""], configure: { $0.confirmations = .never }, spend: book)
        await c.session.submit("Make it bold", source: .typed)
        #expect(await c.until { answers($0) == ["bold"] })
        let id = c.lastTasks().first?.id
        #expect(id.flatMap { book.meter($0) }?.calls[.hands] == 2)
        #expect(book.spentToday > 0)
        await c.expectSettled()
    }
}

@Suite("The turn is the unit of hearing")
struct TurnHearingTests {
    func hf(_ text: String) -> Utterance { Utterance(text: text, source: .handsFree) }

    @Test("No count of words decides what speech is: one word alone is the judge's to read, as it is after earlier words of the same turn; with no model it is not taken")
    func aFragmentStaysInItsTurn() async {
        let model = CountingModel(.yes)
        let gate = Gate(classifier: model)
        var ctx = GateContext(mode: .open, speaker: .me)
        let alone = await gate.decide(hf("tomorrow"), context: ctx)
        #expect(alone.rule != "one word" && alone.kind == .task)
        #expect(await Gate().decide(hf("tomorrow"), context: ctx).kind == .ignore)
        ctx.turnBefore = "move the review with the design team"
        let d = await gate.decide(hf("tomorrow"), context: ctx)
        #expect(d.kind == .task)
    }

    @Test("The model's question carries the earlier words of the turn")
    func theQuestionCarriesTheTurn() async {
        final class Keeping: GateClassifier, Sendable {
            let inputs = Mutex<[GateModelInput]>([])
            func classify(_ input: GateModelInput) async -> ForFasty? {
                inputs.withLock { $0.append(input) }
                return .yes
            }
        }
        let model = Keeping()
        let gate = Gate(classifier: model)
        var ctx = GateContext(mode: .open, speaker: .me)
        ctx.turnBefore = "find the quarterly numbers"
        _ = await gate.decide(hf("and put them in a table"), context: ctx)
        #expect(model.inputs.withLock { $0.first?.earlier } == "find the quarterly numbers")
    }

    @Test("The answer asked for at the pause stands when the final words only extend it; a no is asked again")
    func theAnswerAtThePauseStands() async {
        let ctx = GateContext(mode: .open, speaker: .me)
        let yes = CountingModel(.yes)
        var gate = Gate(classifier: yes)
        await gate.askAtPause(hf("find the quarterly numbers"), context: ctx)
        let grown = await gate.decide(hf("find the quarterly numbers and put them in a table"), context: ctx)
        #expect(grown.kind == .task && grown.atPause?.hit == true)
        // "For Fasty" stands from the pause; what the whole turn is to the work in hand is
        // asked beside the decision, which did not wait for it (THIRD_RUN_PLAN B).
        #expect(grown.verdictTicket != nil)
        if let t = grown.verdictTicket { _ = await gate.verdict(t) }
        #expect(yes.calls.withLock { $0 } == 2)

        let no = CountingModel(.no)
        gate = Gate(classifier: no)
        await gate.askAtPause(hf("I think the quarterly numbers"), context: ctx)
        _ = await gate.decide(hf("I think the quarterly numbers should go in a table"), context: ctx)
        #expect(no.calls.withLock { $0 } == 2)

        // Other words: asked again.
        let other = CountingModel(.yes)
        gate = Gate(classifier: other)
        await gate.askAtPause(hf("find the quarterly numbers"), context: ctx)
        let d = await gate.decide(hf("close this window"), context: ctx)
        // The decision did not take the answer of the call made at the pause. That call, which
        // is cancelled, may not have begun when the decision returns: its count is waited for.
        #expect(d.atPause?.hit == false && d.atPause?.calls == 1)
        for _ in 0..<100 where other.calls.withLock({ $0 }) < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(other.calls.withLock { $0 } == 2)
    }

    @Test("No list of command words decides: any words in your matched voice may be a request")
    func noCommandWordList() async {
        let gate = Gate(classifier: CountingModel(.yes))
        let ctx = GateContext(mode: .open, speaker: .me)
        #expect(await gate.decide(hf("the quarterly numbers in a table please"), context: ctx).kind == .task)
    }
}

@Suite("The cloud transcript of a request is never waited for", .serialized)
struct AlsoHeardTests {
    @Test("A name heard two ways reaches the running task with its next results, and revises the owner's words in the conversation record")
    func aNameHeardTwoWays() async {
        let c = await Conversation(scripts: ["on o1\nwait ~800\nlook", "on o2\ndone \"sent\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(TaskRequest(text: "send the file to Ravi", authority: .strong, source: .voice, turn: TurnID(1), piece: UtteranceID(1))))
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.alsoHeard("send the file to Robbie", of: SecondWords(words: "send the file to Ravi", audio: 1, piece: UtteranceID(1), turn: TurnID(1)))
        #expect(await c.until { answers($0) == ["sent"] })
        #expect(c.model.allRequests.count == 2)
        #expect("\(c.model.allRequests[1])".contains("also heard as"))
        #expect("\(c.model.allRequests[1])".contains("Robbie"))
        #expect(await c.session.dialogueText.contains("send the file to Robbie"))
        await c.expectSettled()
    }

    @Test("The same words heard twice tell the task nothing")
    func theSameWords() async {
        let c = await Conversation(scripts: ["on o1\nwait ~600\nlook", "on o2\ndone \"open\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(TaskRequest(text: "open my email", authority: .strong, source: .voice, turn: TurnID(1), piece: UtteranceID(1))))
        try? await Task.sleep(for: .milliseconds(150))
        await c.session.alsoHeard("Open my email.", of: SecondWords(words: "open my email", audio: 1, piece: UtteranceID(1), turn: TurnID(1)))
        #expect(await c.until { answers($0) == ["open"] })
        #expect(!c.model.allRequests.contains { "\($0)".contains("also heard as") })
        await c.expectSettled()
    }

    @Test("A transcript that arrives after its task ended changes nothing")
    func afterTheTaskEnded() async {
        let c = await Conversation(scripts: ["on o1\ndone \"open\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(TaskRequest(text: "open my email", authority: .strong, source: .voice, turn: TurnID(1), piece: UtteranceID(1))))
        #expect(await c.until { answers($0) == ["open"] })
        await c.session.alsoHeard("open my mail from Robbie", of: SecondWords(words: "open my email", audio: 1, piece: UtteranceID(1), turn: TurnID(1)))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.model.allRequests.count == 1)
        await c.expectSettled()
    }
}

@Suite("Words already sent are found by what they spell")
struct SegmenterRewriteTests {
    @Test("The recogniser rewrites the running text after a pause: the next sentence keeps its first words")
    func aRewriteLosesNoLeadingWords() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("Open the mail", 0, 1.5)], through: 1.5)
        s.speechEnded(at: 1.4)
        s.recognized(volatile: [TimedWord("Open the mail", 0, 2.0)], through: 2.0)
        var first: SegmentedUtterance?
        var t = 1.4
        while first == nil, t < 3 { t += 0.05; first = s.tick(now: t) }
        #expect(first?.text == "Open the mail")
        // Three words went out; the same sounds are now two, with the new sentence after them.
        s.speechStarted(at: t + 0.2)
        s.recognized(volatile: [TimedWord("Open Gmail and find the invoice", 0, t + 1.0)], through: t + 1.1)
        s.speechEnded(at: t + 1.0)
        s.recognized(volatile: [TimedWord("Open Gmail and find the invoice", 0, t + 1.6)], through: t + 1.6)
        var second: SegmentedUtterance?
        let end = t + 4
        while second == nil, t < end { t += 0.05; second = s.tick(now: t) }
        #expect(second?.text == "and find the invoice")
    }

    @Test("Where the sent words end in the recogniser's text now")
    func alignment() {
        let used = ["open", "the", "browser"]
        // The same words: all three are skipped.
        #expect(UtteranceSegmenter.alreadySent(used, in: ["Open", "the", "browser", "mute"]).map { [$0.skip, $0.left] } == [3, 0])
        // Two written as one, or respelled: found by their letters.
        #expect(UtteranceSegmenter.alreadySent(["open", "the", "mail"], in: ["Open", "Gmail", "and", "find"]).map { [$0.skip, $0.left] } == [2, 0])
        #expect(UtteranceSegmenter.alreadySent(["note", "book"], in: ["Notebook,", "then", "save"]).map { [$0.skip, $0.left] } == [1, 0])
        // A final that covers only the first of them: the rest is still to come.
        #expect(UtteranceSegmenter.alreadySent(used, in: ["Open", "the"]).map { [$0.skip, $0.left] } == [2, 1])
        // Text that does not begin with them: nothing is taken as sent, so no word is lost.
        #expect(UtteranceSegmenter.alreadySent(used, in: ["mute", "notifications"]) == nil)
        #expect(UtteranceSegmenter.alreadySent([], in: ["mute"]).map { [$0.skip, $0.left] } == [0, 0])
    }
}
