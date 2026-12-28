import Foundation
import Testing
@testable import FastyCore
@testable import FastyPlatform

/// Final plan 5.1, 5.2, 5.5: the list.
@Suite("To-do rows: the list")
struct TodoListTests {
    func added(_ l: inout TaskList, _ text: String, after: [UUID] = []) -> UUID {
        guard case .added(let id) = l.add(TaskRequest(text: text), parents: after) else { fatalError("not added") }
        return id
    }

    func finish(_ l: inout TaskList, _ id: UUID, _ summary: String? = "ok") {
        l.setStatus(id, .running)
        if let summary { l.update(id) { $0.result = TaskResult(summary: summary) } }
        l.setStatus(id, .done)
    }

    @Test("The same short command said twice is two rows; only the same audio heard twice is merged")
    func repeatsAreRows() {
        var l = TaskList()
        guard case .added(let a) = l.add(TaskRequest(text: "next slide", audioStart: 1, audioEnd: 2)) else { Issue.record("not added"); return }
        guard case .added(let b) = l.add(TaskRequest(text: "next slide", audioStart: 4, audioEnd: 5)) else { Issue.record("merged by its text"); return }
        #expect(a != b)
        #expect(l.items.map(\.number) == [1, 2])
        // The recogniser heard one recording twice: one row.
        #expect(l.add(TaskRequest(text: "next slide", audioStart: 4.2, audioEnd: 5.1)) == .merged(b))
        // Typed twice, no audio at all: two rows.
        _ = added(&l, "open the report")
        _ = added(&l, "open the report")
        #expect(l.items.count == 4)
    }

    @Test("Over capacity is a row saying List full; it goes when a request fits again")
    func listFullIsARow() {
        var l = TaskList()
        for i in 0..<TaskList.maxQueued { _ = added(&l, "task \(i)") }
        #expect(l.add(TaskRequest(text: "one too many")) == .full)
        let rows = l.summaries()
        #expect(rows.count == TaskList.maxQueued + 1)
        #expect(rows.last?.listFull == true)
        #expect(rows.last?.title == "one too many")
        #expect(rows.dropLast().allSatisfy { !$0.listFull })
        let first = l.items[0].id
        l.setStatus(first, .cancelled)
        _ = added(&l, "now it fits")
        #expect(!l.summaries().contains { $0.listFull })
    }

    @Test("Two parents: the child runs only when both are done and left their outcome")
    func twoParents() {
        var l = TaskList()
        let a = added(&l, "find the totals"), b = added(&l, "find the dates")
        let c = added(&l, "put both in a note", after: [a, b])
        #expect(l.summaries().first { $0.id == c }?.after == [1, 2])
        finish(&l, a)
        #expect(l.next()?.id == b, "the child ran with one parent still open")
        // Done, but its outcome is missing: the child still does not run, and says why.
        finish(&l, b, nil)
        #expect(l.next() == nil)
        #expect(l.blockedReason(l[c]!) == "2 left no result")
        l.update(b) { $0.result = TaskResult(summary: "dates found") }
        #expect(l.next()?.id == c)
        #expect(l.blockedReason(l[c]!) == nil)
    }

    @Test("A missing, failed, cancelled or incomplete parent shows Blocked; the child is never run and never failed")
    func aMissingParentBlocks() {
        for end in [TaskStatus.failed, .cancelled, .incomplete] {
            var l = TaskList()
            let a = added(&l, "export the report")
            let c = added(&l, "send that file", after: [a])
            l.setStatus(a, .running)
            l.setStatus(a, end)
            #expect(l.next() == nil)
            #expect(l[c]?.status == .queued)
            #expect(l.summaries().first { $0.id == c }?.blocked != nil, "\(end)")
        }
        var l = TaskList()
        let gone = UUID()
        let c = added(&l, "send that file", after: [gone])
        #expect(l.next() == nil)
        #expect(l.blockedReason(l[c]!) == "What it comes after is gone")
        // A retried parent that then finishes frees it.
        var l2 = TaskList()
        let a = added(&l2, "export the report")
        let d = added(&l2, "send that file", after: [a])
        l2.setStatus(a, .running)
        l2.setStatus(a, .incomplete)
        let retried = l2.setStatus(a, .queued)
        #expect(retried)
        finish(&l2, a)
        #expect(l2.next()?.id == d)
    }

    @Test("Oldest ready first; a quick task that cut in goes ahead once")
    func oldestReadyFirst() {
        var l = TaskList()
        let a = added(&l, "long job"), b = added(&l, "second"), q = added(&l, "what time is it")
        #expect(l.next()?.id == a)
        l.update(q) { $0.cutIn = true }
        #expect(l.next()?.id == q)
        finish(&l, q)
        #expect(l.next()?.id == a)
        finish(&l, a)
        #expect(l.next()?.id == b)
    }

    @Test("State moves follow one table: a move not in it is refused and nothing changes")
    func stateMovesFollowOneTable() {
        var l = TaskList()
        let a = added(&l, "open the report")
        let jumped = l.setStatus(a, .done)
        #expect(!jumped, "queued went straight to done")
        #expect(l[a]?.status == .queued)
        let started = l.setStatus(a, .running), ended = l.setStatus(a, .done)
        #expect(started && ended)
        for s in [TaskStatus.running, .queued, .waiting, .failed, .incomplete, .cancelled] {
            let moved = l.setStatus(a, s)
            #expect(!moved, "done moved to \(s)")
        }
        #expect(l[a]?.status == .done)
        #expect(TaskStatus.incomplete.canMove(to: .queued))
        #expect(TaskStatus.failed.canMove(to: .queued))
        #expect(!TaskStatus.cancelled.canMove(to: .queued))
    }

    @Test("Nothing unfinished is removed by age; a finished task that something comes after keeps its outcome")
    func unfinishedIsNeverRemovedByAge() {
        var l = TaskList()
        let old = Date().addingTimeInterval(-30 * 24 * 3600)
        guard case .added(let waiting) = l.add(TaskRequest(text: "rename the slides"), now: old),
              case .added(let parent) = l.add(TaskRequest(text: "export the report"), now: old),
              case .added(let child) = l.add(TaskRequest(text: "send that file"), parents: [parent], now: old),
              case .added(let over) = l.add(TaskRequest(text: "open the downloads"), now: old) else { Issue.record("not added"); return }
        l.setStatus(parent, .running, now: old)
        l.update(parent) { $0.result = TaskResult(summary: "exported report.pdf") }
        l.setStatus(parent, .done, now: old)
        l.setStatus(over, .running, now: old)
        l.setStatus(over, .done, now: old)
        l.setStatus(child, .waiting, now: old)
        l.prune()
        #expect(l[waiting] != nil && l[child] != nil, "an unfinished task was removed by age")
        #expect(l[parent]?.result?.summary == "exported report.pdf", "a parent's outcome was removed while its child waits")
        #expect(l[over] == nil)
        let cleared = l.clearFinished()
        #expect(cleared == 0)
        #expect(l[parent] != nil)
    }

    @Test("A number names a task or a row, with its revision; a target that changed or finished no longer fits")
    func targetsByNumber() {
        var l = TaskList()
        let a = added(&l, "plan the trip"), b = added(&l, "read my calendar")
        l.editRows(a) { t, next in
            for row in ["check the budget", "find flights", "write the note"] { _ = t.thinkerWrite(.init(text: row), next: &next) }
        }
        let rows = l[a]?.checklist?.map(\.number) ?? []
        #expect(rows == [1, 3, 4])
        let row = l.target(number: 3)
        #expect(row == TaskList.Target(task: a, row: 3, revision: 0, finished: false))
        #expect(l.target(number: 2) == TaskList.Target(task: b, row: nil, revision: 0, finished: false))
        #expect(l.target(number: 99) == nil)
        #expect(l.stillFits(row!))
        // The row's words changed after it was resolved: the old target is not acted on.
        l.editRows(a) { t, next in _ = t.thinkerWrite(.init(number: 3, text: "find trains", steps: []), next: &next) }
        #expect(!l.stillFits(row!))
        #expect(l.target(number: 3)?.revision == 1)
        // A row that is done is a finished target.
        l.update(a) { _ = $0.tick(4) }
        #expect(l.target(number: 4)?.finished == true)
        l.setStatus(b, .cancelled)
        #expect(l.target(number: 2)?.finished == true)
    }

    @Test("\"That\" is the task being worked on, and the newest unfinished one: two that fit are both offered")
    func whatThatCanMean() {
        var l = TaskList()
        let a = added(&l, "long job")
        #expect(l.fitting().map(\.id) == [a])
        l.setStatus(a, .running)
        #expect(l.fitting().map(\.id) == [a])
        let b = added(&l, "read my calendar")
        #expect(l.fitting().map(\.id) == [a, b])
    }
}

@Suite("To-do rows: the command language and the prompt")
struct TodoLanguageTests {
    func verb(_ line: String) -> Verb? {
        if case .command(let c) = FCLLineParser.parse(line) { return c }
        return nil
    }

    @Test("The hands' commands for the list report a row's state; the ones that wrote rows are gone")
    func theListCommandsParse() {
        #expect(verb("queue 5") == .queue(5))
        #expect(verb("queue 5 now") == nil, "the quick cut-in is gone: separate work runs beside the task")
        #expect(verb("queue") == nil)
        #expect(verb(#"queue "read my calendar""#) == nil, "the model wrote a task of its own words")
        // A row that is done points at the findings that show it, and names what it made.
        #expect(verb("tick 4") == .tick(4))
        #expect(verb("tick 4 f2 f5") == .tick(4, evidence: [2, 5]))
        #expect(verb(#"tick 4 f2 "note: Films this week""#) == .tick(4, evidence: [2], made: "note: Films this week"))
        #expect(verb(#"tick 4 "note: Films this week""#) == .tick(4, made: "note: Films this week"))
        #expect(verb("tick 4 two") == nil)
        #expect(verb("step 2") == .step(2))
        #expect(verb(#"step 2 "drew the box""#) == nil, "what happened is in the step record, not in the step")
        // Rows are the planner's: the hands have no command that writes, changes or reopens one.
        for gone in [#"plan "find the total" "write it down""#, #"add "check the date" "the page had two""#, #"change 2 "find last year's reports""#, "redo 3"] {
            #expect(verb(gone) == nil, "\(gone)")
        }
        // The task never gives way: its script goes on after it.
        #expect(!Verb.queue(5).endsBatch)
        #expect(Verb.queue(1).isReadOnly && Verb.tick(1).isReadOnly && Verb.step(1).isReadOnly)
    }

    @Test("The prompt: fixed headed sections; rows are the planner's, the hands report their state; a question waits")
    func thePrompt() {
        let p = Prompts.developer
        // The same sections in the same order (SMART_DESIGN_PLAN 5.15): rules are found by heading.
        let headings = p.split(separator: "\n").filter { $0.hasPrefix("# ") }.map(String.init)
        #expect(headings == ["# 1. Acting", "# 2. Commands", "# 3. Seeing", "# 4. Pointing", "# 5. The stage", "# 6. Waiting", "# 7. Hearing",
                             "# 8. The to-do list", "# 9. Asking", "# 10. Safety", "# 11. Finishing", "# 12. Script shapes"])
        #expect(!p.contains("Do only the current task"))
        // One owner each (SECOND_RUN_PLAN 3.C).
        #expect(p.contains("It alone writes rows and their steps"))
        #expect(p.contains("You report what happened to them: `tick`, `drop`, `step`, `skipstep`"))
        for c in ["tick N [fK …]", "queue N ", "`queue N`", "runs beside yours", "never write what was found into the tick"] {
            #expect(p.contains(c), "\(c)")
        }
        for gone in ["plan \"row\"", "add \"row\"", "change N", "redo N", "queue N [now]", "queue M", "restated at the end of every result", "starts with `plan`"] {
            #expect(!p.contains(gone), "\(gone)")
        }
        // Memory (3.B): the hands are told what stays, so they keep what they will need.
        #expect(p.contains("Only the newest look shows the screen as it is"))
        #expect(p.contains("they are dropped several at a time"))
        // Asking (3.E): a question waits for its answer; nothing answers it for the user.
        #expect(p.contains("The task then waits for their answer"))
        #expect(!p.contains("you go on without them"))
        // Decision D10: after `think`, only the opening.
        #expect(p.contains("After it, in the same script, do the opening and nothing else"))
        #expect(p.contains("notforme") && !p.contains("mid-sentence") && !p.contains("then `more`"))
        #expect(Prompts.version == "2026-12-29.1")
        // New words: the hands may send them off, and are never asked to write a row. Where a
        // planner works, the rows are said to be its.
        let told = Session.wordChoices(addition: 2, planned: true)
        #expect(told.contains("`queue 2`") && told.contains("addition 2") && told.contains("Fasty's planner changes the to-do list"))
        #expect(!Session.wordChoices(addition: 2, planned: false).contains("row"))
    }

    @Test("The prompt's examples are neutral: no rule is named after one app, and nothing comes from a session")
    func thePromptIsNeutral() {
        let p = Prompts.developer.lowercased()
        // Rules about a kind of app are written as the kind, never as one product.
        for rule in ["in whatsapp", "in gmail", "in google docs", "in slack", "on youtube", "in chrome,", "in safari,"] {
            #expect(!p.contains(rule), "a rule is named after one app: \(rule)")
        }
        // The examples added for the to-do list and the four choices name no person and no site.
        let added = Session.wordChoices(addition: 3, planned: true) + Session.continueNote + Prompts.placeInstructions
        #expect(added.range(of: #"https?://|\.com"#, options: .regularExpression) == nil)
    }
}

/// Final plan 5.2 and 5.5, through the session with a scripted model and a fake Mac.
@Suite("To-do rows: a running task", .serialized)
struct TodoSessionTests {
    func task(_ c: Conversation, _ title: String) async -> TaskSummary? {
        await c.session.taskSummaries.first { $0.title == title }
    }

    @Test("A skipped row never counts as done: the task ends incomplete and says what is missing")
    func aSkippedRowEndsIncomplete() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\ntick 1\n" + #"drop 2 "the note would not save""# + "\n" + #"done "found the total""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find the total and save it in a note", source: .typed)
        #expect(await c.plan(["find the total", "save it in a note"]) == [1, 2])
        #expect(await c.until { answers($0) == ["found the total Not done: save it in a note."] })
        let t = await task(c, "Find the total and save it in a note")
        #expect(t?.status == .incomplete)
        #expect(t?.progress == "1 of 2 done · save it in a note missing")
        #expect(t?.parts.map(\.status) == [.done, .skipped])
        // Its outcome is kept: something may come after it.
        #expect(t?.result?.contains("found the total") == true)
        await c.expectSettled()
    }

    @Test("A row still open at done is not done either")
    func anOpenRowAtDoneIsMissing() async {
        let c = await Conversation(scripts: ["on o1\nwait ~600\nlook", "on o2\ntick 1\n" + #"done "all done""#], configure: { $0.confirmations = .never })
        await c.session.submit("Find the total and save it in a note", source: .typed)
        await c.plan(["find the total", "save it in a note"])
        #expect(await c.until { answers($0).first?.hasSuffix("Not done: save it in a note.") == true })
        #expect(await task(c, "Find the total and save it in a note")?.status == .incomplete)
    }

    @Test("A first output that is cut short fails the task and leaves no rows")
    func aCutShortFirstOutputMakesNoRows() async {
        let c = await Conversation(scripts: ["!incomplete"], configure: { $0.confirmations = .never })
        await c.session.submit("Find the total and save it in a note", source: .typed)
        #expect(await c.until { _ in c.briefs().contains("Didn't catch that") })
        let t = await task(c, "Find the total and save it in a note")
        #expect(t?.parts.isEmpty == true)
        #expect(t?.status == .failed)
    }

    @Test("Retry resumes at the missing row; the child was blocked until then and runs after")
    func retryResumesAtTheMissingRow() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\ntick 1\n" + #"drop 2 "the note would not save""# + "\n" + #"done "found it""#,
            "on o3\n" + #"tick 2 "note: Totals""# + "\n" + #"done "found and saved""#,
            "on o4\n" + #"done "shared""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find the total and save it in a note", source: .typed)
        await c.plan(["find the total", "save it in a note"])
        #expect(await c.until { answers($0).count == 1 })
        let parent = await task(c, "Find the total and save it in a note")
        await c.session.handle(.task(TaskRequest(text: "share that note", source: .typed, after: [parent!.id])))
        try? await Task.sleep(for: .milliseconds(200))
        let child = await task(c, "share that note")
        #expect(child?.status == .queued)
        #expect(child?.blocked == "1 is incomplete")
        #expect(c.model.allRequests.count == 2, "the child ran on a parent that did not finish")
        await c.session.handle(.control(.retry(parent!.id), source: .clicked))
        #expect(await c.until { answers($0) == ["found it Not done: save it in a note.", "found and saved", "shared"] })
        // The retry was told its list: row 1 done, row 2 open again.
        let header = "\(c.model.allRequests[2])"
        #expect(header.contains("[done] find the total") && header.contains("[open] save it in a note"))
        let after = await task(c, "Find the total and save it in a note")
        #expect(after?.status == .done)
        #expect(after?.parts.last?.produced == "note: Totals")
        await c.expectSettled()
    }

    @Test("Separate words leave the task as a task of their own, with the user's own words, and it runs beside the task that goes on")
    func separateWorkRunsBeside() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~700\nlook",
            "on o2\nqueue 1\nwait ~900\nlook",
            // The new task looks through its own screen reader: its first look is its o1.
            "on o1\n" + #"done "trip planned""#,
            "on o3\nclick e2\n" + #"done "made it bold""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Make it bold", source: .typed)
        try? await Task.sleep(for: .milliseconds(200))
        await c.session.handle(.task(TaskRequest(text: "plan next month's trip", authority: .strong, source: .voice)))
        // The new task ends while the first is still at work: it did not wait for it.
        #expect(await c.until { answers($0) == ["trip planned", "made it bold"] })
        let list = await c.session.taskSummaries
        #expect(list.map(\.title) == ["Make it bold", "plan next month's trip"])
        #expect(list.map(\.status) == [.done, .done])
        // The words left the first task (they made no row in it); the task was not started again.
        #expect(list.first?.parts.isEmpty == true)
        #expect(c.toolOutputs(request: 1).contains("addition 1 to this task"))
        #expect(!c.toolOutputs(request: 3).contains("gave way"))
        await c.expectSettled()
    }

    @Test("Only the user's words can be queued: a row of the plan, or text the model read, cannot leave as a task")
    func onlyTheUsersWordsAreQueued() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~600\nlook",
            "on o2\nqueue 2",
            "on o3\ntick 1\ntick 2\n" + #"done "both""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find the total and write it down", source: .typed)
        await c.plan(["find the total", "write it down"])
        #expect(await c.until { answers($0) == ["both"] })
        #expect(c.toolOutputs(request: 2).contains("only words the user added while it worked can be queued"))
        #expect(await c.session.taskSummaries.count == 1)
        await c.expectSettled()
    }

    @Test("New words make no row: they are an addition to the task's request, and the rows stay the planner's")
    func newWordsAreAnAdditionNotARow() async {
        let c = await Conversation(scripts: [
            "on o1\nwait ~3000\nlook",
            "on o2\ntick 1\ntick 2\n" + #"done "last year's total is in the note""#,
        ], configure: { $0.confirmations = .never })
        await c.session.submit("Find this year's total and write it in a note", source: .typed)
        #expect(await c.plan(["find this year's total", "write it in a note"]) == [1, 2])
        await c.session.amend("no, last year's", authority: .strong, source: .voice, target: nil)
        #expect(await c.until { answers($0) == ["last year's total is in the note"] })
        let t = await task(c, "Find this year's total and write it in a note")
        #expect(t?.status == .done)
        // Two rows, as planned: the words added none.
        #expect(t?.parts.map(\.number) == [1, 2])
        #expect(t?.parts.allSatisfy { $0.origin == .thinker } == true)
        // The hands were given the words once, as an addition, with the call after they came.
        let told = c.everythingTold()
        #expect(told.components(separatedBy: "no, last year's").count == 2 && told.contains("addition 1 to this task"))
        await c.expectSettled()
    }

    @Test("A full list is a row, not a line said to the user")
    func aFullListIsARow() async {
        // Three tasks work at once: each is kept busy, so the ones after them wait and fill the list.
        let busy = Session.maxTasksAtOnce
        let c = await Conversation(scripts: Array(repeating: "on o1\nwait ~2500\n" + #"done "ok""#, count: busy) + Array(repeating: "on o2\n" + #"done "ok""#, count: 12),
                                   configure: { $0.confirmations = .never })
        for i in 0..<busy { await c.session.submit("task \(i)", source: .typed) }
        #expect(await c.until { _ in c.lastTasks().filter { $0.status == .running }.count == busy })
        for i in busy...(busy + TaskList.maxQueued) { await c.session.submit("task \(i)", source: .typed) }
        let list = await c.session.taskSummaries
        #expect(list.last?.listFull == true)
        #expect(list.last?.title == "task \(busy + TaskList.maxQueued)")
        #expect(!c.briefs().contains { $0.contains("list is full") })
        await c.session.handle(.control(.clear, source: .typed))
    }

    @Test("A question keeps its task waiting until it is answered, with or without options; a task after it does not start")
    func aQuestionWaits() async {
        let c = await Conversation(scripts: ["on o1\n" + #"ask "Which folder?" "Documents" "Desktop""#, "on o2\n" + #"done "saved on the Desktop""#, "on o3\n" + #"done "filed""#])
        await c.session.submit("Email the notes to the team", source: .typed)
        #expect(await c.until { questions($0) == ["Which folder?"] })
        let asking = await task(c, "Email the notes to the team")
        await c.session.handle(.task(TaskRequest(text: "then file the reply", source: .typed, after: [asking!.id])))
        // Nothing answers for the user (SECOND_RUN_PLAN 3.E): no option is picked, however
        // harmless it looks, and no time limit ends the wait.
        try? await Task.sleep(for: .milliseconds(900))
        #expect(c.model.allRequests.count == 1, "the question was answered for the user, or the child was freed")
        #expect(await task(c, "Email the notes to the team")?.status == .waiting)
        #expect(await task(c, "then file the reply")?.status == .queued)
        await c.session.handle(.answer(text: "Desktop", authority: .strong, source: .typed))
        #expect(await c.until { answers($0) == ["saved on the Desktop", "filed"] })
        #expect(c.toolOutputs(request: 1).contains("Desktop"))
        await c.expectSettled()
    }

    @Test("Continue names what it continues and looks first; a stopped task does not run out")
    func continueNamesWhatItContinues() async {
        let c = await Conversation(scripts: ["on o1\nwait ~2000\nclick e2\n" + #"done "never""#, "on o2\n" + #"done "made it bold""#],
                                   configure: { $0.confirmations = .never })
        await c.session.submit("Make it bold", source: .typed)
        try? await Task.sleep(for: .milliseconds(200))
        await c.session.stop()
        #expect(await c.until { _ in c.lastTasks().first?.status == .paused })
        // As if it was stopped long ago: it is still there for Continue.
        try? await Task.sleep(for: .milliseconds(300))
        await c.session.handle(.control(.resume, source: .typed))
        #expect(await c.until { answers($0) == ["made it bold"] })
        #expect(c.briefs().contains("Continuing: Make it bold"))
        #expect("\(c.model.allRequests.last!)".contains("Look at the screen first"))
        await c.expectSettled(stopUsed: true)
    }

    @Test("After a relaunch every unfinished task waits for Continue or Clear, and a step that may have gone out is checked before it repeats")
    func relaunchBringsTasksBackWaiting() async throws {
        var l = TaskList()
        guard case .added(let a) = l.add(TaskRequest(text: "Email the notes to the team")),
              case .added = l.add(TaskRequest(text: "read my calendar")) else { return }
        l.setStatus(a, .running)
        l.update(a) { t in
            t.executedSteps = ["click e3 \"Send\""]
            t.outward = [OutwardStep(line: "click e3", what: "click · Send", app: "Mail", attempt: 0)]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("relaunch-\(UUID()).json")
        l.save(to: url)
        // Both go on at once after Continue: each has its own script.
        let c = await Conversation(scripts: [], configure: { $0.confirmations = .never }, url: url)
        c.model.scriptsFor.withLock {
            $0["Email the notes to the team"] = ["on o1\n" + #"done "it had gone out""#]
            $0["read my calendar"] = ["on o1\n" + #"done "calendar read""#]
        }
        let back = await c.session.taskSummaries
        #expect(back.count == 2)
        #expect(back.allSatisfy { !$0.status.isFinal && $0.status != .running })
        #expect(await c.session.listHeld)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.model.allRequests.isEmpty, "something ran by itself after the relaunch")
        await c.session.handle(.answer(text: "Continue", authority: .strong, source: .typed))
        // A send whose result is not known is said with the answer (SMART_DESIGN_PLAN 5.13).
        #expect(await c.until { answers($0).count == 2 })
        #expect(answers(c.all).contains("calendar read"))
        #expect(answers(c.all).contains { $0.hasPrefix("it had gone out") && $0.contains("Not known whether it went out: click · Send in Mail") })
        // Both went on at once: the second did not wait for the first to end.
        #expect(c.model.allRequests.allSatisfy { !"\($0)".contains("Fasty's task t1 (done)") })
        let header = "\(c.model.allRequests.first { "\($0)".contains("Current task t1: Email the notes") } ?? [])"
        #expect(header.contains("May or may not have gone out") && header.contains("click · Send in Mail"))
        await c.expectSettled()
    }

}
