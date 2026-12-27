import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// SECOND_RUN_PLAN 3.C, 3.E and decision D10, in a running session: words that go on with a
/// turn are the same request; words taken back leave it; and on a task that asked for thought
/// only the opening runs before the plan is in the record.
@Suite("One record of the task, in a session", .serialized)
struct OneLedgerSessionTests {
    func clicks(_ c: Conversation) async -> Int {
        await c.input.actions.filter { if case .click = $0 { return true } else { return false } }.count
    }

    func traced(_ w: TraceWriter) async -> [TraceRecord] { (try? TraceReader.read(await w.fileURL)) ?? [] }

    func writer() throws -> TraceWriter {
        try TraceWriter(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fasty-ledger-\(UUID().uuidString)", isDirectory: true))
    }

    @Test("Words that go on with a turn Fasty already took are the same request: no placing call, no task and no addition of their own")
    func aTurnThatGoesOnIsOneRequest() async throws {
        let w = try writer()
        let c = await Conversation(scripts: ["on o1\nwait ~800\nlook", "on o2\ndone \"both done\""], configure: { $0.confirmations = .never }, trace: w)
        await c.session.handle(.task(TaskRequest(text: "open the report", authority: .strong, source: .voice, turn: TurnID(7))))
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        var more = TaskRequest(text: "and scroll to its end", authority: .strong, source: .voice, turn: TurnID(8), turnText: "open the report and scroll to its end")
        more.continues = TurnID(7)
        await c.session.handle(.task(more))
        #expect(await c.until { answers($0) == ["both done"] })
        #expect(c.lastTasks().count == 1, "the rest of the turn became a task of its own")
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.text == "open the report and scroll to its end")
        #expect(t.additions.isEmpty, "the rest of the turn was kept as an addition")
        #expect(c.model.placeInputs.withLock { $0.isEmpty }, "a placing call was made for words of the same turn")
        // The task read the whole turn, once, with the call after the words came.
        let told = c.everythingTold()
        #expect(told.components(separatedBy: "the user went on speaking").count == 2 && told.contains("open the report and scroll to its end"))
        #expect(!told.contains("addition 1 to this task"))
        await c.expectSettled()
        let records = await traced(w)
        #expect(records.contains { $0.kind == "turn.continued" })
        #expect(records.contains { $0.kind == "words.routed" && $0.data["why"]?.stringValue == "same turn" })
    }

    @Test("Words that go on with a turn whose task has finished are placed like any other words")
    func aTurnWhoseTaskFinishedIsNotContinued() async throws {
        let c = await Conversation(scripts: ["on o1\ndone \"opened\"", "on o1\ndone \"scrolled\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(TaskRequest(text: "open the report", authority: .strong, source: .voice, turn: TurnID(7))))
        #expect(await c.until { answers($0) == ["opened"] })
        var more = TaskRequest(text: "scroll to its end", authority: .strong, source: .voice, turn: TurnID(8))
        more.continues = TurnID(7)
        await c.session.handle(.task(more))
        #expect(await c.until { answers($0) == ["opened", "scrolled"] })
        #expect(c.lastTasks().count == 2)
        await c.expectSettled()
    }

    @Test("\"Cancel that\" after words added to a working task takes those words back: the task goes on with the rest")
    func cancelThatTakesTheNewestWordsBack() async throws {
        let w = try writer()
        let c = await Conversation(scripts: ["on o1\nwait ~900\nlook", "on o2\ndone \"opened\""], configure: { $0.confirmations = .never }, trace: w)
        await c.session.submit("Open the report", source: .typed)
        #expect(await c.until { _ in c.lastTasks().first?.status == .running })
        await c.session.handle(.task(TaskRequest(text: "also print it", authority: .strong, source: .voice)))
        #expect(await c.session.tasks.items.first?.additions.map(\.text) == ["also print it"])
        await c.session.handle(.control(.cancelLast, source: .voice))
        #expect(await c.until { answers($0) == ["opened"] })
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.status == .done, "the task itself was cancelled")
        #expect(t.additions.isEmpty)
        // Said before the first call, it is in that one; else in the next.
        #expect(c.model.allRequests.contains { "\($0)".contains("the user took back addition 1 to this task") })
        await c.expectSettled()
        #expect(await traced(w).contains { $0.kind == "addition.takenBack" })
    }

    @Test("On a task that asked for thought, only the opening runs before the plan is in the record; the hands go on from the plan")
    func onlyTheOpeningBeforeThePlan() async throws {
        let w = try writer()
        let c = await Conversation(scripts: ["on o1\nthink\nclick e2\nlook", "on o2\nclick e2\nstep 1\ntick 1\nlook", "on o3\n" + #"done "bold""#],
                                   configure: { $0.confirmations = .never }, trace: w)
        c.model.thinkingTakes.withLock { $0 = .milliseconds(300) }
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief, rows: [(0, "Make the text bold", ["Press the Bold button"], false, false)]), thought(verdict: "pass")] }
        await c.session.submit("Make the text bold and check how it reads", source: .typed)
        #expect(await c.until { answers($0) == ["bold"] })
        // The first script's click did not run: it was held, and the plan came with that result.
        let second = c.toolOutputs(request: 1)
        #expect(second.contains("held: Fasty's plan is not here yet"))
        #expect(second.contains("Fasty's plan (written by Fasty's own planner"))
        #expect(second.contains("step in hand: Press the Bold button"))
        // The click ran once: from the plan.
        #expect(await clicks(c) == 1)
        let t = try #require(await c.session.tasks.items.first)
        #expect(t.liveRows.map(\.status) == [.done])
        await c.expectSettled()
        let records = await traced(w)
        #expect(records.filter { $0.kind == "plan.held" }.count == 1)
        #expect(records.contains { $0.kind == "thinker.waited" && $0.data["for"]?.stringValue == "plan" && $0.data["came"] == .bool(true) })
    }

    @Test("A task that did not ask for thought is never held: its first script runs whole")
    func noHoldWithoutThink() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\nlook", "on o2\n" + #"done "bold""#], configure: { $0.confirmations = .never })
        c.model.thoughts.withLock { $0 = [thought(brief: aBrief), thought(verdict: "pass")] }
        await c.session.submit("Make the text bold", source: .typed)
        #expect(await c.until { answers($0) == ["bold"] })
        #expect(await clicks(c) == 1)
        #expect(!c.toolOutputs(request: 1).contains("held:"))
        await c.expectSettled()
    }

    @Test("What may run before the plan is decided from the verb: opening and reading, nothing that changes the screen's content")
    func theOpening() {
        func verb(_ line: String) -> Verb? {
            if case .command(let v) = FCLLineParser.parse(line) { return v }
            return nil
        }
        for line in ["open app \"Notes\"", "open url \"https://example.org\"", "look", "readpage"] { #expect(verb(line).map(Session.opening) == true, "\(line)") }
        for line in ["click e2", "type \"hello\"", "key cmd+s"] { #expect(verb(line).map(Session.opening) == false, "\(line)") }
    }
}
