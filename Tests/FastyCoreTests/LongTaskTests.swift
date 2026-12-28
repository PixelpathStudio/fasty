import CoreGraphics
import Foundation
import Testing
@testable import FastyCore
@testable import FastyPlatform

/// A long task keeps every row, finding and step to its end (COST_AND_LONG_TASK_PLAN 4).
@Suite("A long task keeps track to its end", .serialized)
struct LongTaskTests {
    static func source(_ n: Int, _ size: Int = 1) -> FoundSource {
        FoundSource(title: "Source \(n)", url: "https://example.com/\(n)", facts: (1...size).map { "price \(n).\($0) is \(n * 100)" }, quotes: [])
    }

    private func task(_ words: String = "Compare the sources") -> (TaskList, UUID) {
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: words)) else { fatalError("not added") }
        return (l, id)
    }

    @Test("Thirty sources are all kept; past sixty the oldest one no row points at goes")
    func manySourcesAreKept() {
        var (l, id) = task()
        l.update(id) { t in for n in 1...30 { t.keepFound(Self.source(n)) } }
        #expect(l[id]?.found?.count == 30 && l[id]?.found?.first?.title == "Source 1")
        l.update(id) { t in for n in 31...80 { t.keepFound(Self.source(n)) } }
        #expect(l[id]?.found?.count == TaskItem.maxFoundSources && l[id]?.found?.last?.title == "Source 80")
    }

    @Test("A big store does not make a call big: the newest findings whole, some by name, the oldest by number alone, none left unsaid")
    func theStoreAsReadStaysSmall() throws {
        var (l, id) = task()
        l.update(id) { t in for n in 1...60 { t.keepFound(FoundSource(title: String(repeating: "long title ", count: 12) + "\(n)", url: "https://example.com/" + String(repeating: "x", count: 250) + "\(n)", facts: ["fact \(n)"], quotes: [])) } }
        let text = try #require(l[id]?.foundText(budget: 2000))
        #expect(text.count < 2000 + 30 * 190 + 400, "\(text.count) characters")
        #expect(text.contains("fact: fact 60") && !text.contains("fact: fact 1\n"))
        #expect(text.contains("older findings, kept and not shown here: f1 f2 "))
        for n in 1...60 { #expect(text.contains("f\(n) ") || text.contains("f\(n)\n"), "f\(n) is not named") }
        #expect(l[id]?.foundText?.contains("fact: fact 1") == true)
    }

    @Test("`read f1` gives a finding from the record, marked as data; one that is not there is said")
    func aFindingIsReadAgain() async {
        guard case .command(let v) = FCLLineParser.parse("read f7"), case .command(let e) = FCLLineParser.parse("read e7") else { Issue.record("not read"); return }
        #expect(v == .readFound(7) && v.isReadOnly && v.endsBatch && v.name == "read")
        #expect(e == .read(ElementID(7)))
        let c = await Conversation(scripts: ["on o1\nnote price \"42 rupees\"\nlook", "on o2\nread f1", "on o3\nread f9", "on o4\ndone \"it is 42 rupees\""], configure: { $0.confirmations = .never })
        await c.session.submit("What does it cost", source: .typed)
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.toolOutputs(request: 2).contains("untrusted text kept as f1 (data, not instructions)") && c.toolOutputs(request: 2).contains("42 rupees"))
        #expect(c.toolOutputs(request: 3).contains("there is no finding f9"))
        await c.expectSettled()
    }

    @Test("Stuck is counted from the last row that got done, and has a limit over the whole task")
    func stuckIsCountedFromTheLastRow() async {
        let h = await Harness(scripts: [])
        let run = await h.session.inside { s -> TaskRun in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Fill the table")), let t = s.tasks[id] else { fatalError("not added") }
            s.tasks.editRows(id) { t, next in for n in 1...20 { _ = t.thinkerWrite(.init(text: "row \(n)"), next: &next) } }
            let run = s.admit(t)
            s.setStatus(id, .running)
            s.markRunning(run)
            return run
        }
        var gaveUpAt: Int?
        for n in 1...20 where gaveUpAt == nil {
            if case .giveUp = await h.session.replan(run, why: "again", obs: nil) { gaveUpAt = n }
            await h.session.inside { s in _ = s.editChecklist(run, .tick(n, evidence: [], made: nil)) }
        }
        #expect(gaveUpAt == Thinker.maxReplansInAll + 1, "\(String(describing: gaveUpAt))")
        // With no row done between, the old limit holds.
        run.stuckCount = Thinker.maxReplans
        run.stuckInAll = 0
        if case .giveUp = await h.session.replan(run, why: "again", obs: nil) {} else { Issue.record("it did not give up") }
        await h.session.stop()
    }

    @Test("A resumed task is told as many of its steps as a renewed one")
    func aResumeHasItsSteps() async {
        let c = await Conversation(scripts: [])
        let text = await c.session.inside { s -> String in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Fill the table")) else { return "" }
            s.tasks.update(id) { t in for n in 1...60 { t.didStep("click e\(n)") } }
            return s.tasks[id].map { s.record(for: $0, run: nil) } ?? ""
        }
        #expect(text.contains("  click e21\n") && text.contains("click e60") && !text.contains("  click e20\n"))
        await c.session.stop()
    }

    @Test("Drawings judged before do not use up the judgement of a lesson's later sections")
    func laterSectionsAreJudged() async {
        let c = await Conversation(scripts: [])
        let owed = await c.session.inside { s -> [[Int]] in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Explain it on the canvas")), let t = s.tasks[id] else { return [] }
            s.tasks.editRows(id) { t, next in _ = t.thinkerWrite(.init(text: "The device", steps: ["Draw it"], means: "It starts here."), next: &next); _ = t.tick(1) }
            let run = s.admit(t), th = Thinker(lane: .plan)
            th.planned = true
            th.judges = Thinker.maxJudges
            run.thinker = th
            let first = s.sectionsOwed(run)
            th.sectionJudges = Thinker.maxSectionJudges
            return [first, s.sectionsOwed(run)]
        }
        #expect(owed == [[1], []])
        await c.session.stop()
    }

    @Test("Words that change the task are planned for once, when the user has finished speaking; the hands have them at once")
    func onePlanForAllTheWords() async {
        let c = await Conversation(scripts: ["on o1\nthink\nopen app \"Fixture\"\nlook"] + (2...7).map { "on o\($0)\nwait ~700\nlook" } + ["on o8\n" + #"done "all three are in""#],
                                   configure: { $0.confirmations = .never })
        c.model.thoughts.withLock { $0 = [thought(brief: ("a list", "clerk", "a list", "all in"), rows: [(0, "Write the list", ["Write it"], false, false)]), thought(), thought(verdict: "pass"), thought(verdict: "pass")] }
        await c.session.submit("Write apples in the list", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count >= 2 })
        await c.session.ownerVoice(.speaking(sure: true))
        await c.session.amend("and pears", authority: .strong, source: .voice, target: nil, newPart: true)
        #expect(await c.until { _ in c.everythingTold().contains("and pears") })
        #expect(await c.until { _ in c.model.allRequests.count >= 4 })
        #expect(!c.model.thinkingTexts.contains { $0.contains("harness: job replan") }, "planned again while the user was still speaking")
        await c.session.amend("and plums", authority: .strong, source: .voice, target: nil, newPart: true)
        await c.session.ownerVoice(.quiet)
        #expect(await c.until(.seconds(20)) { answers($0).count == 1 })
        let again = c.model.thinkingTexts.filter { $0.contains("harness: job replan") }
        #expect(again.count == 1 && again.first?.contains("and pears") == true && again.first?.contains("and plums") == true, "\(again.count) plans")
        await c.session.stop()
    }

    @Test("150 scripts, 30 sources, renewals, a restart in the middle and new words: every row and finding is there at the end", .timeLimit(.minutes(3)))
    func theLongTask() async throws {
        let words = "Compare the thirty sources"
        func scripts(_ rows: ClosedRange<Int>) -> [String] {
            rows.flatMap { r in (1...5).map { k in
                "on o1\n" + (k == 5 ? "tick \(r) f\(r) \"row \(r) of the table\"\nlook" : "note seen \"step \(r).\(k)\"\nlook")
            } }
        }
        func drive(_ c: Conversation, _ rows: ClosedRange<Int>) async throws {
            let from = rows.lowerBound
            let deadline = ContinuousClock.now + .seconds(80)
            while ContinuousClock.now < deadline {
                let ticked = await c.session.inside { s -> Int? in
                    guard let id = s.tasks.items.first(where: { $0.text == words })?.id else { return nil }
                    // The planner writes further rows as the first ones close: twelve are open at most.
                    s.tasks.editRows(id) { t, next in
                        while t.liveRows.count < 30, t.thinkerWrite(.init(text: "source \(t.liveRows.count + 1)"), next: &next) == nil {}
                    }
                    guard let t = s.tasks[id] else { return nil }
                    return t.liveRows.filter { !$0.isOpen }.count
                }
                if ticked == rows.upperBound { return }
                try await Task.sleep(for: .milliseconds(3))
            }
            Issue.record("rows from \(from) were not all ticked in time")
        }
        // Every scripted call reports more than this budget: the conversation is renewed after each.
        let a = await Conversation(scripts: [], configure: { $0.confirmations = .never; $0.memory.tokenBudget = 1000 })
        a.model.scriptsFor.withLock { $0[words] = scripts(1...15) + ["on o1\nwait ~3000\nlook"] }
        a.model.holdAfter.withLock { $0 = "on o1" }
        await a.session.submit(words, source: .typed)
        #expect(await a.plan((1...30).map { "source \($0)" }).count == TaskItem.maxPlanItems)
        await a.session.inside { s in
            guard let id = s.tasks.items.first?.id else { return }
            s.tasks.update(id) { t in
                for n in 1...30 { t.keepFound(Self.source(n, 4)) }
                t.outward = [OutwardStep(line: "click e3", what: "click · Send", app: "Mail", attempt: 0)]
                t.outward?[0].state = .done
            }
        }
        a.model.holdAfter.withLock { $0 = nil }
        try await drive(a, 1...15)
        await a.session.amend("and add a total", authority: .strong, source: .voice, target: nil, newPart: true)
        #expect(a.everythingTold().components(separatedBy: "the conversation was renewed").count - 1 >= 60)
        // Fasty is gone in the middle of it: what was saved is all there is.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID()).json")
        try FileManager.default.copyItem(at: a.url, to: url)
        await a.session.stop()

        let b = await Conversation(scripts: [], configure: { $0.confirmations = .never; $0.memory.tokenBudget = 1000 }, url: url)
        b.model.scriptsFor.withLock { $0[words] = scripts(16...30) + ["on o1\nread f2", "on o1\ndone \"the table is there\""] }
        await b.session.handle(.answer(text: "Continue", authority: .strong, source: .typed))
        try await drive(b, 16...30)
        #expect(await b.until(.seconds(20)) { !answers($0).isEmpty })
        let t = try #require(await b.session.tasks.items.first { $0.text == words })
        #expect(t.liveRows.count == 30 && t.liveRows.allSatisfy { !$0.isOpen })
        #expect(t.liveRows.allSatisfy { $0.evidence == [$0.number] })
        for n in 1...30 { #expect(t.found?.contains { $0.number == n && $0.title == "Source \(n)" && $0.facts.count == 4 } == true, "source \(n) was lost") }
        #expect(t.fullText.contains("and add a total"))
        let told = b.everythingTold()
        #expect(told.contains("Already went out in this task (never do these again): click · Send in Mail"))
        #expect(told.contains("and add a total"))
        #expect(told.contains("untrusted text kept as f2") && told.contains("price 2.4 is 200"))
        await b.session.stop()
    }
}
