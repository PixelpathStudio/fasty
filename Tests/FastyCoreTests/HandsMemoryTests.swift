import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// SECOND_RUN_PLAN 3.B: what the hands' conversation keeps. The fixed prompt, the task's record
/// (written once) and a working history that holds one screen and every script's outcome in a
/// short form; it is renewed only when it must be.
@Suite("The rooms of the hands' memory")
struct MemoryPolicyTests {
    @Test("The conversation is renewed at the budget and not before; a normal call is far below it")
    func renewedOnlyAtTheBudget() {
        let p = MemoryPolicy()
        // The sizes the budget is set from: the prompt, a full look, a picture, and the short
        // history of thirty scripts.
        let normal = 5_200 + 4_000 + 1_500 + 30 * 250
        #expect(!p.mustRenew(contextTokens: normal))
        #expect(p.tokenBudget >= 2 * normal - 5_200, "a call after thirty scripts is near the budget")
        #expect(!p.mustRenew(contextTokens: p.tokenBudget - 1))
        #expect(p.mustRenew(contextTokens: p.tokenBudget))
        // What a renewed conversation starts with is far below the budget: it is not renewed again.
        #expect(!p.mustRenew(contextTokens: 13_000))
        #expect(p.renewalsApart > 1)
    }

    @Test("Changes-only looks have a room of their own: past it the next look is a full one")
    func changesHaveARoom() {
        let p = MemoryPolicy()
        #expect(!p.wantsFullLook(changesCharacters: 0, looks: 0))
        #expect(!p.wantsFullLook(changesCharacters: p.changesCharacters - 1, looks: p.changesLooks - 1))
        #expect(p.wantsFullLook(changesCharacters: p.changesCharacters, looks: 1))
        #expect(p.wantsFullLook(changesCharacters: 10, looks: p.changesLooks))
    }
}

@Suite("The written form of a result")
struct HistoryFormTests {
    let look = "obs o3 display=[0,0 1440x900] target=\"Mail\" window=\"Inbox\" focus=e2\ne1 button \"Reply\" [1,2 3x4]\ne2 textfield \"To:\" =\"\" [5,6 7x8]"
    let changes = "obs o4 diff since o3 target=\"Mail\" window=\"Inbox\"\n~ e2 textfield \"To:\" =\"Ana\" [5,6 7x8]"

    @Test("A result is its outcomes, what the harness added, then the look; it splits again where the look begins")
    func partsOfAResult() {
        let text = HistoryForm.result(outcomes: "results:\n  click e1 → ok", added: ["harness: the user said more", ""], screen: look)
        #expect(text == "results:\n  click e1 → ok\nharness: the user said more\n" + look)
        let p = HistoryForm.parts(of: text)
        #expect(p.kept == "results:\n  click e1 → ok\nharness: the user said more")
        #expect(p.screen == look)
        #expect(p.full)
        #expect(!HistoryForm.parts(of: HistoryForm.result(outcomes: "results:\n  wait → ok", screen: changes)).full)
        // No look at all: everything is kept.
        let none = HistoryForm.parts(of: "harness: the task's record\nobserved nothing yet")
        #expect(none.screen == nil && none.kept == "harness: the task's record\nobserved nothing yet")
        // Only a look's own first line opens one: a line that merely starts alike does not.
        #expect(HistoryForm.parts(of: "results:\n  look → ok\nobs old notes are kept").screen == nil)
    }

    @Test("A dropped look leaves its first line, so the history still says which look of which window it was")
    func aStub() {
        let stub = HistoryForm.stub(for: look)
        #expect(stub.hasPrefix("obs o3 display=[0,0 1440x900] target=\"Mail\""))
        #expect(stub.hasSuffix(HistoryForm.droppedNote))
        #expect(!stub.contains("e1 button") && !stub.contains("\n"))
        // A dropped look is dropped once: it is not a screen any more, and is not cut again.
        #expect(HistoryForm.stub(for: stub) == stub)
        #expect(HistoryForm.parts(of: stub).full == false)
    }

    @Test("The short form keeps every outcome, a failure and a refusal included, and cuts only what is long; shortening twice changes nothing")
    func theShortForm() {
        let page = (0..<40).map { "    line \($0) of the page that was read, with enough words to be long" }.joined(separator: "\n")
        let kept = "results:\n  click e1 → ok\n  readpage → ok\n" + page + "\n  click e9 → stale: the window changed\n  click e3 → blocked: not clearly asked for\n"
            + "  type \"" + String(repeating: "word ", count: 120) + "\" → failed: nothing took the keys\nharness: the user said: and also check the date"
        let short = HistoryForm.short(kept)
        #expect(short.count < kept.count / 3)
        for outcome in ["click e1 → ok", "readpage → ok", "click e9 → stale: the window changed", "click e3 → blocked: not clearly asked for"] {
            #expect(short.contains("  " + outcome), "\(outcome)")
        }
        #expect(short.contains("line 0 of the page") && !short.contains("line 39 of the page"))
        #expect(short.contains(HistoryForm.cutMark))
        // The harness's own lines stay whole.
        #expect(short.hasSuffix("harness: the user said: and also check the date"))
        #expect(short.split(separator: "\n").allSatisfy { $0.count <= HistoryForm.lineCharacters + HistoryForm.cutMark.count + 16 })
        #expect(HistoryForm.short(short) == short)
        // A short result is left exactly as it was.
        let small = "results:\n  click e1 → ok\n    the text was seen on screen\n  look → ok"
        #expect(HistoryForm.short(small) == small)
        #expect(HistoryForm.short("no outcomes here") == "no outcomes here")
    }
}

@Suite("The hands' memory in a running task", .serialized)
struct HandsMemorySessionTests {
    static let scripts = ["on o1\nclick e2\nlook", "on o2\nclick e2\nlook", "on o3\nclick e2\nlook", "on o4\ndone \"done\""]

    func sent(_ c: Conversation) -> String {
        (0..<c.model.allRequests.count).map { c.toolOutputs(request: $0) }.joined(separator: "\n")
    }

    @Test("Below the budget nothing is renewed: the record is written once, and no result carries the list or the record again")
    func theRecordIsWrittenOnce() async {
        let c = await Conversation(scripts: Self.scripts, configure: { $0.confirmations = .never })
        await c.session.submit("Click it three times", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        let all = sent(c)
        #expect(all.components(separatedBy: "harness: the task's record").count == 2)
        #expect(!all.contains("the conversation was renewed"))
        // The first request: the user's words, then the record as an item of its own, then the look.
        let first = c.model.allRequests[0]
        if case .user(let words)? = first.first { #expect(words == "Click it three times") } else { Issue.record("the request is not first") }
        let items = first.compactMap { e -> (text: String, pictures: Int)? in
            if case .syntheticObservation(_, let t, let i) = e { return (t, i.count) } else { return nil }
        }
        #expect(items.count == 2)
        if items.count == 2 {
            #expect(items[0].text.hasPrefix("harness: the task's record") && HistoryForm.parts(of: items[0].text).screen == nil && items[0].pictures == 0,
                    "the record is not an item of its own, before the look")
            #expect(items[1].text.hasPrefix(HistoryForm.screenPrefix))
        }
        // Every later request carries one result: outcomes first, the look last.
        for request in c.model.allRequests.dropFirst() {
            let results = request.compactMap { e -> String? in if case .toolOutput(_, let t, _) = e { return t } else { return nil } }
            #expect(results.count == 1)
            guard let text = results.first else { continue }
            let p = HistoryForm.parts(of: text)
            #expect(p.kept.hasPrefix(HistoryForm.resultsLine) && p.screen != nil)
        }
        await c.expectSettled()
    }

    @Test("At the budget the conversation is renewed from the record: the request, what was done and tried, the last outcomes and a full look; no model call is made for it")
    func renewedFromTheRecord() async throws {
        // Each scripted call reports 1,040 tokens: every script reaches this budget.
        let c = await Conversation(scripts: Self.scripts, configure: { $0.confirmations = .never; $0.memory.tokenBudget = 1000 })
        await c.session.submit("Click it three times", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        let second = try #require(c.model.allRequests.dropFirst().first)
        if case .user(let words)? = second.first { #expect(words == "Click it three times") } else { Issue.record("the request is not first") }
        let items = second.compactMap { e -> String? in if case .syntheticObservation(_, let t, _) = e { return t } else { return nil } }
        let record = try #require(items.first)
        #expect(record.hasPrefix("harness: the conversation was renewed"))
        #expect(record.contains("harness: the task's record"))
        #expect(record.contains("What this task already did and tried") && record.contains("click e2"))
        #expect(record.contains("The last script:\nresults:\n  click e2 → "))
        #expect(HistoryForm.parts(of: record).screen == nil, "the stale look was carried over")
        // It ends with a new look of the whole window, never one that lists only changes.
        let look = try #require(items.last)
        #expect(look.hasPrefix(HistoryForm.screenPrefix) && HistoryForm.parts(of: look).full)
        // Nothing of the old conversation is sent again as a result.
        #expect(!second.contains { if case .toolOutput = $0 { true } else { false } })
        // The conversation was set up again from the prompt each time, and only the hands called.
        #expect(c.model.resets.withLock { $0.filter { $0.lane.role == .act }.count } >= 2)
        // (The one other call a task makes is the fast check of its `done`, the task's own.)
        #expect(c.model.callers.withLock { $0 }.allSatisfy { $0.kind == "turn" || $0.caller == .screen })
        await c.expectSettled()
    }

    @Test("Renewed twice with only a few scripts between: the memory itself is at fault, and the trace says so")
    func twoRenewalsCloseTogetherAreAFault() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-memory-\(UUID().uuidString)", isDirectory: true)
        let w = try TraceWriter(directory: dir)
        let c = await Conversation(scripts: Self.scripts, configure: { $0.confirmations = .never; $0.memory.tokenBudget = 1000 }, trace: w)
        await c.session.submit("Click it three times", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        await c.expectSettled()
        let records = (try? TraceReader.read(await w.fileURL)) ?? []
        let renewals = records.filter { $0.kind == "context.renewed" }
        #expect(renewals.count >= 2)
        #expect(renewals.first?.data["scriptsSinceLast"] == .null)
        let faults = records.filter { $0.kind == "signal.fault" }.compactMap { $0.data["what"]?.stringValue }
        #expect(faults.contains { $0.hasPrefix("memory: the conversation was renewed twice") })
        // With the room it is built for, the same task renews nothing and records no fault.
        let w2 = try TraceWriter(directory: dir.appendingPathComponent("b", isDirectory: true))
        let calm = await Conversation(scripts: Self.scripts, configure: { $0.confirmations = .never }, trace: w2)
        await calm.session.submit("Click it three times", source: .typed)
        #expect(await calm.until { answers($0) == ["done"] })
        await calm.expectSettled()
        let quiet = (try? TraceReader.read(await w2.fileURL)) ?? []
        #expect(!quiet.contains { $0.kind == "context.renewed" || ($0.kind == "signal.fault" && $0.data["what"]?.stringValue?.hasPrefix("memory") == true) })
    }

    @Test("A step that failed is in the task's step record with how it went, beside the ones that worked")
    func failuresAreInTheStepRecord() async throws {
        let c = await Conversation(scripts: ["on o1\nclick e2\nclick e99\nlook", "on o2\ndone \"done\""], configure: { $0.confirmations = .never })
        await c.session.submit("Click it", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        let steps = try #require(await c.session.tasks.items.first?.executedSteps)
        #expect(steps.first == "click e2")
        #expect(steps.count == 2 && steps[1].hasPrefix("click e99 → "), "\(steps)")
        await c.expectSettled()
    }

    @Test("When changes-only looks have used their room, the next look is a full one")
    func aFullLookWhenChangesHaveUsedTheirRoom() async throws {
        let c = await Conversation(scripts: (1...5).map { "on o\($0)\nclick e2\nlook" } + ["on o6\ndone \"done\""],
                                   configure: { $0.confirmations = .never; $0.memory.changesLooks = 2 })
        await c.session.submit("Click it five times", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        let run = try #require(await c.session.runs.values.first)
        #expect(run.chain.changesLooks <= 2, "changes-only looks went past their room")
        await c.expectSettled()
    }
}

@Suite("Stuck on an old screen")
struct StaleLoopTests {
    @Test func fourStaleScriptsInARowAreStuck() {
        var d = StuckDetector()
        let stale = [CommandResult(id: CommandID(batch: 1, index: 0), line: "click e2", outcome: .stale("planned against o1"), startedAt: .now)]
        for _ in 0..<3 { #expect(d.record(results: stale, contentHash: 1) == .ok) }
        if case .stuck(let why) = d.record(results: stale, contentHash: 1) {
            #expect(why.contains("old") || why.contains("already changed"))
        } else {
            Issue.record("not stuck")
        }
        // A script where something ran starts the count again.
        let ok = [CommandResult(id: CommandID(batch: 2, index: 0), line: "look", outcome: .ok, startedAt: .now)]
        for _ in 0..<3 { _ = d.record(results: stale, contentHash: 2) }
        _ = d.record(results: ok, contentHash: 3)
        #expect(d.record(results: stale, contentHash: 3) == .ok)
    }

    @Test("Looking again and again at a still screen is stuck; a screen that changes, a wait, or a plan on its way is not")
    func onlyLookingIsStuck() {
        func script(_ lines: String...) -> [CommandResult] {
            lines.enumerated().map { CommandResult(id: CommandID(batch: 1, index: $0), line: $1, outcome: .ok, startedAt: .now) }
        }
        var d = StuckDetector()
        for _ in 0..<4 { #expect(d.record(results: script("look"), contentHash: 1) == .ok) }
        if case .stuck(let why) = d.record(results: script("look"), contentHash: 1) { #expect(why.contains("same screen")) } else { Issue.record("not stuck") }
        d.reset()
        for i in 0..<12 { #expect(d.record(results: script("look"), contentHash: i) == .ok) }
        for _ in 0..<12 { #expect(d.record(results: script("wait ~400", "look"), contentHash: 1) == .ok) }
        for _ in 0..<12 { #expect(d.record(results: script("look"), contentHash: 1, planning: true) == .ok) }
    }
}
