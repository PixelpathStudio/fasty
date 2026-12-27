import CoreGraphics
import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// The one record of a task (SECOND_RUN_PLAN 3.C): the planner owns the rows, the hands own
/// each row's state, and what was found is in one store that rows point at.
@Suite("Checklist commands")
struct ChecklistParseTests {
    func verb(_ line: String) -> Verb? {
        if case .command(let c) = FCLLineParser.parse(line) { return c }
        return nil
    }

    @Test func theStateCommandsParse() {
        #expect(verb("tick 2") == .tick(2))
        #expect(verb("tick 1 f3") == .tick(1, evidence: [3]))
        #expect(verb(#"drop 2 "the site was down""#) == .drop(2, "the site was down"))
        #expect(verb(#"skipstep 2 "no such control""#) == .skipStep(2, "no such control"))
        // Wrong shapes are errors the model is told about.
        #expect(verb("drop 2") == nil)
        #expect(verb(#"tick x "y""#) == nil)
        #expect(verb("skipstep 2") == nil)
    }

    @Test func theyChangeNothingOnScreen() {
        for v in [Verb.tick(1), .tick(1, evidence: [2], made: "a note"), .drop(1, "x"), .step(1), .skipStep(1, "x")] {
            #expect(v.isReadOnly)
            #expect(!v.endsBatch)
            #expect(RiskClassifier.classify(v, context: RiskContext(appBundleID: nil, appName: "X")).risk == .r0)
        }
    }
}

@Suite("Rows of a task")
struct ChecklistRuleTests {
    func task() -> TaskItem {
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: "find the reports and put them in a doc")), let t = l[id] else { fatalError() }
        return t
    }

    func planned(_ rows: [String], next: inout Int) -> TaskItem {
        var t = task()
        for r in rows { _ = t.thinkerWrite(.init(text: r), next: &next) }
        return t
    }

    @Test("The planner's rows: twelve at most; the first takes the task's number, the others new ones")
    func aPlanNumbersItsRows() {
        var next = 4
        var t = planned(["find the reports", "put them in a doc"], next: &next)
        #expect(t.checklist?.map(\.number) == [t.number, 5])
        #expect(next == 5)
        #expect(t.openItems.count == 2)
        #expect(t.progress == "0 of 2 done")
        for i in 3...12 { #expect(t.thinkerWrite(.init(text: "row \(i)"), next: &next) == nil) }
        #expect(t.thinkerWrite(.init(text: "row 13"), next: &next) != nil)
    }

    @Test("A row the planner takes back is marked withdrawn, never renumbered; any open row can be taken back, a finished one cannot")
    func withdrawingNeverRenumbers() {
        var next = 1
        var t = planned(["find", "write", "send"], next: &next)
        let before = t.checklist ?? []
        #expect(t.tick(before[0].number) == nil)
        #expect(t.thinkerWithdraw(before[1].number) == nil)
        #expect(t.thinkerWithdraw(before[0].number) != nil, "a finished row was taken back")
        #expect(t.thinkerWrite(.init(text: "check the dates"), next: &next) == nil)
        let after = t.checklist ?? []
        #expect(after.prefix(3).map(\.id) == before.map(\.id))
        #expect(after.prefix(3).map(\.number) == before.map(\.number))
        #expect(after[1].withdrawn)
        #expect(after[0].status == .done && !after[0].withdrawn)
        #expect(after[3].text == "check the dates" && after[3].number == next)
        #expect(t.liveRows.count == 3)
        // What a model reads is the list as it stands: a withdrawn row is not in it.
        #expect(t.checklistText()?.contains("write") == false)
    }

    @Test("The planner puts rows in order: the rows it names take each other's places, the others stay, and no number changes")
    func thePlannerOrdersTheRows() {
        var next = 1
        var t = planned(["find", "write", "send", "file"], next: &next)
        let n = t.liveRows.map(\.number)
        t.thinkerOrder([n[2], n[0]])
        #expect(t.liveRows.map(\.text) == ["send", "write", "find", "file"])
        #expect(Set(t.liveRows.map(\.number)) == Set(n))
        #expect(t.rowInHand?.text == "send")
        // A number that names no row, or one alone, changes nothing.
        t.thinkerOrder([99, n[1]])
        #expect(t.liveRows.map(\.text) == ["send", "write", "find", "file"])
    }

    @Test("The user's words make no row: they are an addition to the request, and one that left as its own task keeps its place")
    func wordsAreAdditionsNotRows() {
        var next = 7
        var t = planned(["find", "write"], next: &next)
        t.amendments.append(Amendment(text: "also add the dates", authority: .strong))
        t.amendments.append(Amendment(text: "and book the room", authority: .strong))
        #expect(t.checklist?.count == 2)
        #expect(t.fullText.contains("Then the user added: also add the dates"))
        t.amendments[0].movedOut = true
        #expect(!t.fullText.contains("also add the dates"))
        #expect(t.fullText.contains("and book the room"))
        #expect(t.additions.map(\.text) == ["and book the room"])
        // The second addition is still the second: its number did not move.
        #expect(t.amendments[1].text == "and book the room")
    }

    @Test("A row that is done points at the findings that show it; a finding that is not in the store is refused")
    func aTickPointsAtFindings() {
        var next = 1
        var t = planned(["find", "save"], next: &next)
        let rows = t.checklist ?? []
        #expect(t.tick(rows[0].number, evidence: [1]) != nil, "a finding that does not exist was accepted")
        #expect(t.checklist?[0].status == .open)
        let kept = t.keepNote("total: 42", title: "Sales", url: nil)
        #expect(kept?.number == 1 && kept?.label == "f1")
        #expect(t.tick(rows[0].number, evidence: [1, 1], produced: "page: reports") == nil)
        #expect(t.checklist?[0].evidence == [1])
        #expect(t.checklist?[0].produced == "page: reports")
        #expect(t.checklistText()?.contains("[done] find → shown by f1 (made: page: reports)") == true)
        // What was found is in the store, once: the row holds only the pointer.
        #expect(t.found?.count == 1)
        #expect(t.foundText?.contains("total: 42") == true)
    }

    @Test("Findings keep their numbers: a source read again keeps its number, and a note about the same source joins it")
    func findingsKeepTheirNumbers() {
        var t = task()
        let a = t.keepFound(FoundSource(title: "Report A", url: "https://a.example/r", facts: ["A says 4."], quotes: []))
        let b = t.keepNote("the price: 12", title: "Shop", url: nil)
        #expect(a?.number == 1 && b?.number == 2)
        let again = t.keepFound(FoundSource(title: "Report A (updated)", url: "https://a.example/r", facts: ["A says 5."], quotes: []))
        #expect(again?.number == 1)
        let more = t.keepNote("the stock: 3", title: "Shop", url: nil)
        #expect(more?.number == 2)
        #expect(more?.facts == ["the price: 12", "the stock: 3"])
        #expect(t.keepNote("the stock: 3", title: "Shop", url: nil)?.facts.count == 2, "the same fact was written twice")
        #expect(t.found?.compactMap(\.number) == [1, 2])
        #expect(t.keepNote("  ", title: "Shop", url: nil) == nil)
    }

    @Test("A skipped or failed row never counts as done")
    func skippedIsNotDone() {
        var next = 1
        var t = planned(["find", "save"], next: &next)
        let rows = t.checklist ?? []
        _ = t.tick(rows[0].number)
        #expect(t.dropItem(rows[1].number, reason: " ") != nil)
        #expect(t.dropItem(rows[1].number, reason: "the site was down") == nil)
        #expect(t.openItems.isEmpty)
        #expect(t.missingRows.map(\.number) == [rows[1].number])
        #expect(t.progress == "1 of 2 done · save missing")
        #expect(t.tick(rows[1].number) != nil)
        #expect(t.tick(99) != nil)
    }

    @Test("The step record holds what was done and tried, newest last, up to its size")
    func theStepRecord() {
        var t = task()
        for i in 0..<(TaskItem.maxStepsKept + 5) { t.didStep("click e\(i)") }
        #expect(t.executedSteps.count == TaskItem.maxStepsKept)
        #expect(t.executedSteps.last == "click e\(TaskItem.maxStepsKept + 4)")
        #expect(t.executedSteps.first == "click e5")
    }

    @Test("A list saved when rows were also written from the user's words still loads: its rows are kept, and old fields are ignored")
    func rowsOfAnOlderListLoad() throws {
        var next = 1
        let t = planned(["find", "save"], next: &next)
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: "x")) else { return }
        l.update(id) { $0.checklist = t.checklist }
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as? [String: Any])
        var items = try #require(json["items"] as? [[String: Any]])
        var rows = try #require(items[0]["checklist"] as? [[String: Any]])
        rows[0]["origin"] = "change"
        rows[0]["result"] = "found A"
        rows[0]["changed"] = true
        rows[1]["origin"] = "added"
        rows[1]["redo"] = true
        items[0]["checklist"] = rows
        items[0]["result"] = ["summary": "done", "steps": ["click e1"], "notes": ["k": "v"], "findings": ["a: b"]]
        items[0]["assumed"] = "Documents"
        json["items"] = items
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("older-rows-\(UUID()).json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let back = try #require(TaskList.load(from: url))
        #expect(back.items[0].checklist?.map(\.origin) == [.request, .request])
        #expect(back.items[0].checklist?.map(\.text) == ["find", "save"])
        #expect(back.items[0].result?.summary == "done")
    }

    @Test func aSavedListWithoutChecklistsStillLoads() throws {
        // Lists saved before checklists existed have no `checklist` or `findings` keys.
        var l = TaskList()
        _ = l.add(TaskRequest(text: "open notes"))
        let data = try JSONEncoder().encode(l)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var items = try #require(json["items"] as? [[String: Any]])
        items[0].removeValue(forKey: "checklist")
        json["items"] = items
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-\(UUID()).json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        #expect(TaskList.load(from: url)?.items.count == 1)
    }

    @Test("A list saved by the build before this one is migrated: rows get ids and numbers counted across tasks")
    func anOldSavedListIsMigrated() throws {
        var l = TaskList()
        guard case .added(let a) = l.add(TaskRequest(text: "plan the trip")), case .added(let b) = l.add(TaskRequest(text: "tidy the notes")) else { return }
        l.editRows(a) { t, next in for r in ["check the budget", "find flights"] { _ = t.thinkerWrite(.init(text: r), next: &next) } }
        l.editRows(b) { t, next in for r in ["sort them", "delete the empty ones"] { _ = t.thinkerWrite(.init(text: r), next: &next) } }
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as? [String: Any])
        // As the old build wrote it: no version, rows numbered 1, 2 in each task, no ids, "dropped".
        json.removeValue(forKey: "version")
        var items = try #require(json["items"] as? [[String: Any]])
        for i in items.indices {
            var rows = try #require(items[i]["checklist"] as? [[String: Any]])
            for r in rows.indices {
                rows[r]["number"] = r + 1
                rows[r].removeValue(forKey: "id")
                rows[r].removeValue(forKey: "revision")
                rows[r].removeValue(forKey: "withdrawn")
                rows[r]["refused"] = false
            }
            rows[1]["status"] = "dropped"
            items[i]["checklist"] = rows
        }
        json["items"] = items
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("old-rows-\(UUID()).json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let back = try #require(TaskList.load(from: url))
        let numbers = back.items.flatMap { $0.checklist ?? [] }.map(\.number)
        #expect(Set(numbers).count == 4, "a row number was given twice: \(numbers)")
        #expect(back.items[0].checklist?.first?.number == back.items[0].number)
        #expect(back.items[1].checklist?.first?.number == back.items[1].number)
        #expect(back.items[0].checklist?[1].status == .skipped)
    }
}

@Suite("Checklists in a running task", .serialized)
struct ChecklistSessionTests {
    @Test("`done` with a row open is taken at once and says what was not done; what was kept as a finding reaches the next task")
    func doneSaysWhatIsLeft() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\n" + #"note name "the name is Ada""# + "\ntick 1 f1\n" + #"done "found Ada""#,
            #"on o3"# + "\n" + #"done "used it""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find the name and make it bold", source: .typed)
        await c.plan(["find the name", "make it bold"])
        #expect(await c.until { answers($0) == ["found Ada Not done: make it bold."] })
        // The note went into the one findings store, and the row points at it.
        let first = await c.session.taskSummaries.first
        #expect(first?.parts.first?.evidence == [1])
        #expect(first?.sources[1] != nil)
        // The next task gets what was found, in full, from that store.
        await c.session.submit("Use that name", source: .typed)
        #expect(await c.until { answers($0).count == 2 })
        let record = c.toolOutputs(request: 2)
        #expect(record.contains(Dialogue.heading) && record.contains("Fasty's task t1") && record.contains("name: the name is Ada"))
        await c.expectSettled()
    }

    @Test("A change while the task works reaches the hands before `done` runs, as an addition to the task (21 Dec)")
    func aChangeIsNeverLost() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~400\n" + #"done "opened it""#,
            "on o2\nclick e2\n" + #"done "opened it and made it bold""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Open the document", source: .typed)
        try? await Task.sleep(for: .milliseconds(120))
        await c.session.amend("and make it bold", authority: .strong, source: .typed, target: nil)
        #expect(await c.until { answers($0) == ["opened it and made it bold"] })
        let all = (0..<3).map { c.toolOutputs(request: $0) }.joined(separator: "\n")
        #expect(all.contains("and make it bold") && all.contains("addition 1 to this task"))
        #expect(all.contains("skipped: the user corrected the task"))
        await c.expectSettled()
    }

    @Test("`done` with a row still open ends the task and says what's left")
    func aSecondDoneEndsIt() async {
        let c = await Conversation(scripts: ["on o1\nwait ~600\nlook", "on o2\ntick 1\n" + #"done "found it""#], configure: { $0.confirmations = .never })
        await c.session.submit("Find the name and email it", source: .typed)
        await c.plan(["find the name", "email it"])
        #expect(await c.until { answers($0) == ["found it Not done: email it."] })
        await c.expectSettled()
    }

    @Test("The same long text is never typed twice into one app in a task (21 Dec, Google Docs)")
    func noLongTextTwice() async {
        let long = String(repeating: "Anthropic research notes. ", count: 12)
        let c = await Conversation(scripts: [
            "on o1\n" + #"type ""# + long + "\"\nlook",
            "on o2\n" + #"type ""# + long + "\"\nlook",
            #"on o3"# + "\n" + #"done "typed once""#,
        ], configure: { $0.confirmations = .never }, canvasFocus: true)
        await c.session.submit("Write the notes", source: .typed)
        #expect(await c.until { answers($0) == ["typed once"] })
        let typed = await c.input.actions.filter { if case .type = $0 { return true } else { return false } }
        #expect(typed.count == 1)
        #expect(c.toolOutputs(request: 2).contains("was already typed into"))
        await c.expectSettled()
    }

    @Test("A task getting parts done goes past its step limit with a note, and nothing is asked")
    func progressKeepsALongTaskGoing() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\nclick e2\nclick e2\ntick 1\nlook",
            "on o3\nclick e2\nclick e2\ntick 2\n" + #"done "both""#,
        ], configure: { $0.confirmations = .never; $0.limits.maxSteps = 2 })
        await c.session.submit("Do one and two", source: .typed)
        await c.plan(["one", "two"])
        #expect(await c.until { answers($0) == ["both"] })
        #expect(c.briefs().contains { $0.hasPrefix("Still on it: 1 of 2 done") })
        #expect(questions(c.all).isEmpty)
        await c.expectSettled()
    }
}

@Suite("Stopping one task from its capsule", .serialized)
struct CapsuleStopTests {
    @Test("Stop on a waiting task cancels only it; Stop on a working one ends it, the others go on and the next starts")
    func stopOneTask() async {
        // Three work at once (SMART_DESIGN_PLAN 5.10); the fourth and fifth wait for a place.
        let c = await Conversation(scripts: [], withNotes: true, withReminders: true)
        c.model.scriptsFor.withLock {
            for name in ["First", "Second", "Third"] { $0[name] = ["on o1\nwait ~900\ndone \"\(name.lowercased())\""] }
            $0["Fourth"] = ["on o1\ndone \"fourth\""]
            $0["Fifth"] = ["on o1\ndone \"fifth\""]
        }
        for name in ["First", "Second", "Third", "Fourth", "Fifth"] { await c.session.submit(name, source: .typed) }
        #expect(await c.until { _ in c.lastTasks().count == 5 && c.lastTasks().filter { $0.status == .running }.count == 3 })
        let fourth = c.lastTasks().first { $0.title == "Fourth" }!.id
        await c.session.handle(.control(.cancelTask(fourth), source: .typed))
        #expect(await c.until { _ in c.statuses()["Fourth"] == .cancelled })
        #expect(c.lastTasks().filter { $0.status == .running }.count == 3)
        let first = c.lastTasks().first { $0.title == "First" }!.id
        await c.session.handle(.control(.cancelTask(first), source: .typed))
        #expect(await c.until(.seconds(15)) { Set(answers($0)) == ["second", "third", "fifth"] })
        #expect(c.statuses()["First"] == .cancelled)
        #expect(c.statuses()["Fourth"] == .cancelled)
        #expect(c.statuses()["Fifth"] == .done)
        #expect(!c.model.allRequests.contains { "\($0)".contains("Current task t4") })
        // Stopping a working task cancels its model call, as Stop does.
        await c.expectSettled(stopUsed: true)
    }
}

@Suite("The lock screen", .serialized)
struct LockScreenTests {
    @Test("A task asked for before the lock waits behind it and starts when you're back")
    func nothingStartsWhileLocked() async {
        let c = await Conversation(scripts: ["on o1\ndone \"opened\""])
        await c.session.systemPause("the screen is locked")
        await c.session.submit("Open Notes", source: .typed)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(c.model.allRequests.isEmpty)
        #expect(c.statuses()["Open Notes"] == .queued)
        await c.session.systemResume()
        #expect(await c.until { answers($0) == ["opened"] })
        await c.expectSettled()
    }

    @Test("After a long lock the task carries on from its record")
    func aLongLockResumesFromTheRecord() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~800\nlook",
            "on o2\nclick e2\n" + #"done "found and bolded""#,
        ], configure: { $0.confirmations = .never; $0.longLockSeconds = 0.2; $0.resumeAfterIdleSeconds = 0.1 })
        await c.session.submit("Find the name and bold it", source: .typed)
        try? await Task.sleep(for: .milliseconds(250))
        await c.session.systemPause("the screen is locked")
        try? await Task.sleep(for: .milliseconds(400))
        await c.session.systemResume()
        #expect(await c.until { answers($0) == ["found and bolded"] })
        let resumed = (0..<3).map { c.toolOutputs(request: $0) }.joined(separator: "\n")
        #expect(resumed.contains("the screen was locked for"))
        // The record is in the conversation already, once: it is not written again.
        #expect(resumed.components(separatedBy: "harness: the task's record").count == 2)
        await c.expectSettled(stopUsed: true)
    }
}
