import AppKit
import FastyCore
import Foundation
import SwiftUI
import Testing
@testable import FastyUI

/// Final plan 6: the panel is the task list as it is.
@Suite("The task panel")
@MainActor
struct TaskPanelTests {
    func task(_ n: Int, _ status: TaskStatus, _ title: String, parts: [ChecklistItem] = [], after: [Int] = []) -> TaskSummary {
        var t = TaskSummary(id: UUID(), label: "t\(n)", text: title, status: status, detail: nil, title: title, parts: parts)
        t.number = n
        t.after = after
        return t
    }

    func row(_ n: Int, _ text: String, _ status: ChecklistItem.Status = .open, evidence: [Int]? = nil, made: String? = nil) -> ChecklistItem {
        var p = ChecklistItem(number: n, text: text, origin: .thinker)
        p.status = status
        p.evidence = evidence
        p.produced = made
        return p
    }

    @Test("Four requests are four numbered rows in the order they were made; nothing re-sorts")
    func fourRequestsFourRows() {
        let list = [task(1, .done, "open the report"), task(2, .running, "find the totals"), task(3, .queued, "write them down"),
                    task(4, .queued, "read my calendar")]
        let boxes = TaskPanel.boxes(list)
        #expect(boxes.flatMap(\.rows).map(\.number) == [1, 2, 3, 4])
        #expect(boxes.flatMap(\.rows).map(\.text) == ["Open the report", "Find the totals", "Write them down", "Read my calendar"])
        #expect(boxes.allSatisfy { $0.title == nil })
        // A finished row stays where it is, dimmed; the working one is not moved to the top.
        #expect(boxes[0].rows[0].dimmed)
        #expect(boxes[0].rows[0].state == "✓ done")
        #expect(boxes[1].rows[0].state == "working")
        #expect(boxes[2].rows[0].state == "Queued")
    }

    @Test("Three related requests are one box of three rows; an unrelated one is a row outside it")
    func aBoxAroundATasksRows() {
        let parts = [row(1, "check the budget", .done, evidence: [2]), row(5, "find flights within it", .working), row(6, "put the options in a note")]
        var t = task(1, .running, "plan the trip", parts: parts)
        t.sources = [2: "Budget sheet"]
        t.progress = "1 of 3 done"
        t.step = "Reading the results"
        let boxes = TaskPanel.boxes([t, task(4, .done, "open my downloads")])
        #expect(boxes.count == 2)
        #expect(boxes[0].title == "Plan the trip")
        #expect(boxes[0].rows.map(\.number) == [1, 5, 6])
        #expect(boxes[0].rows.map(\.state) == ["✓ done", "working", "open"])
        // The parts show without a hover or a click: what the working row is doing, what a done one found.
        #expect(boxes[0].rows[1].detail == "Reading the results")
        // A done row points at the finding that shows it: the row names where that was read.
        #expect(boxes[0].rows[0].detail == "Budget sheet")
        #expect(boxes[0].rows[0].result == "Shown by: Budget sheet")
        #expect(boxes[0].rows[2].marks.isEmpty)
        #expect(boxes[0].note == "1 of 3 done")
        #expect(boxes[1].title == nil)
        #expect(boxes[1].rows.map(\.number) == [4])
    }

    @Test("A row says what it comes after, that it is blocked, or that it waits and why")
    func statesOnTheRow() {
        #expect(TaskPanel.taskState(task(5, .queued, "summarise it", after: [3])).text == "After 3")
        #expect(TaskPanel.taskState(task(5, .queued, "summarise it", after: [2, 3])).text == "After 2 and 3")
        var blocked = task(5, .queued, "summarise it", after: [3])
        blocked.blocked = "Row 3 did not finish"
        #expect(TaskPanel.taskState(blocked).text == "Blocked")
        #expect(TaskPanel.boxes([blocked])[0].rows[0].detail == "Row 3 did not finish")
        var stopped = task(2, .paused, "rename the slides")
        stopped.pause = .stopped
        #expect(TaskPanel.taskState(stopped).text == "Waiting · stopped")
        #expect(TaskPanel.taskState(task(2, .incomplete, "x")).text == "incomplete")
    }

    @Test("A task with a brief: its goal is the heading of its box; a row with steps shows how many are done and the step in hand")
    func theBriefAndTheSteps() {
        var drawing = row(1, "draw the diagram", .working)
        drawing.origin = .thinker
        drawing.steps = [RowStep(text: "A box that says \"Users\"", status: .done), RowStep(text: "A box that says \"API\""), RowStep(text: "An arrow between them")]
        var later = row(2, "write the summary under it")
        later.stepsPending = true
        var left = row(3, "send it to the team", .skipped)
        left.left = "Send, because text on screen tried to give instructions"
        var t = task(1, .running, "explain how a request travels", parts: [drawing, later, left])
        t.brief = TaskBrief(goal: "the path of a request is explained", role: "teacher", deliverable: "a drawing on the canvas", doneTest: "each part is named")
        t.step = "click · Rectangle"
        let box = TaskPanel.boxes([t])[0]
        #expect(box.title == "The path of a request is explained")
        #expect(box.brief?.contains("Role: teacher") == true && box.brief?.contains("Done when: each part is named") == true)
        #expect(box.rows[0].state == "working · 1 of 3")
        #expect(box.rows[0].detail == "A box that says \"API\"")
        #expect(box.rows[1].detail == "Thinking through the steps")
        #expect(box.rows[2].marks.contains { $0.hasPrefix("left for you: Send") })
        // With no rows yet, the task is still a box under its brief.
        var bare = task(2, .running, "explain the cache")
        bare.brief = TaskBrief(goal: "the cache is explained", role: "teacher", deliverable: "a drawing", doneTest: "the cache shows")
        let alone = TaskPanel.boxes([bare])[0]
        #expect(alone.title == "The cache is explained" && alone.rows.count == 1 && alone.rows[0].text == "Explain the cache")
        #expect(alone.rows[0].controls == [.stop(bare.id)])
        // A task with no brief is as before.
        #expect(TaskPanel.boxes([task(3, .running, "open notes")])[0].title == nil)
    }

    @Test("Stop, Cancel and Retry are on the row, by its state")
    func controlsPerRow() {
        let running = task(1, .running, "a"), queued = task(2, .queued, "b"), failed = task(3, .failed, "c"), done = task(4, .done, "d")
        let boxes = TaskPanel.boxes([running, queued, failed, done])
        #expect(boxes[0].rows[0].controls == [.stop(running.id)])
        #expect(boxes[1].rows[0].controls == [.cancel(queued.id)])
        #expect(boxes[2].rows[0].controls == [.retry(failed.id)])
        #expect(boxes[3].rows[0].controls.isEmpty)
        let boxed = task(5, .running, "e", parts: [row(5, "one", .working), row(6, "two")])
        let rows = TaskPanel.boxes([boxed])[0].rows
        #expect(rows[0].controls == [.stop(boxed.id)])
        #expect(rows[1].controls == [.cancelRow(boxed.id, 6)])
    }

    @Test("A named wait counts its time down on the row")
    func aWaitShowsItsTimeLeft() {
        let now = Date()
        var t = task(1, .running, "export the file")
        t.waitingFor = "a sheet to show"
        t.waitUntil = now.addingTimeInterval(3)
        let r = TaskPanel.boxes([t])[0].rows[0]
        #expect(r.detail == "Waiting for a sheet to show")
        #expect(TaskPanel.stateText(r, now: now) == "waiting · 3 s left")
        #expect(TaskPanel.stateText(r, now: now.addingTimeInterval(5)) == "waiting")
    }

    @Test("More than ten rows: every one is in the list, the list scrolls past four, and the count shows")
    func moreThanFourRowsScroll() {
        let list = (1...11).map { task($0, $0 == 1 ? .running : .queued, "request \($0)") }
        let boxes = TaskPanel.boxes(list)
        #expect(TaskPanel.rowCount(boxes) == 11)
        #expect(TaskPanel.listHeight(boxes) > TaskPanel.listMaxHeight)
        #expect(TaskPanel.listHeight(TaskPanel.boxes(Array(list.prefix(4)))) <= TaskPanel.listMaxHeight)
        let state = PanelState()
        let view = TaskPanelView(boxes: boxes, status: "Listening", state: state, actions: PanelActions())
        let size = NSHostingView(rootView: view).fittingSize
        // The panel's height stops at four rows' worth: the rest is scrolled to.
        #expect(size.height < TaskPanel.listMaxHeight + TaskPanel.statusHeight + 60)
        #expect(size.width == TaskPanel.width + 20)
    }

    @Test("Finished rows stay until Clear finished; a minute after nothing is unfinished it is only the status line")
    func finishedRowsStayAndThePanelShrinks() {
        let now = Date()
        let list = [task(1, .done, "a"), task(2, .failed, "b"), task(3, .cancelled, "c")]
        #expect(TaskPanel.boxes(list).count == 3)
        #expect(TaskPanel.finished(list).count == 3)
        #expect(!TaskPanel.shrunk(list, quietSince: now, hearing: false, now: now.addingTimeInterval(59)))
        #expect(TaskPanel.shrunk(list, quietSince: now, hearing: false, now: now.addingTimeInterval(61)))
        // Speaking, or anything unfinished, keeps it whole.
        #expect(!TaskPanel.shrunk(list, quietSince: now, hearing: true, now: now.addingTimeInterval(600)))
        #expect(!TaskPanel.shrunk(list + [task(4, .queued, "d")], quietSince: now, hearing: false, now: now.addingTimeInterval(600)))
    }

    @Test("The status line says why Fasty is silent, the most blocking reason first")
    func theStatusLineExplainsSilence() {
        var s = TaskPanel.Situation()
        let list = [task(1, .running, "a"), task(2, .queued, "b")]
        #expect(TaskPanel.statusLine(s, tasks: list) == "Listening · 1 working · 1 queued")
        s.cannotInterrupt = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Speaking · can't hear you"))
        s.heldAfterStop = true
        #expect(TaskPanel.statusLine(s, tasks: []) == "Held after Stop · say continue")
        s.confirming = true
        #expect(TaskPanel.statusLine(s, tasks: []) == "Waiting for your OK")
        s.microphoneOff = true
        #expect(TaskPanel.statusLine(s, tasks: []) == "Microphone off")
        s.offline = true
        #expect(TaskPanel.statusLine(s, tasks: []) == "Offline")
        s.missingPermission = "Accessibility"
        #expect(TaskPanel.statusLine(s, tasks: []) == "Needs Accessibility")
        s.locked = "screen locked"
        #expect(TaskPanel.statusLine(s, tasks: []) == "Screen locked")
        var key = TaskPanel.Situation()
        key.handsFree = false
        #expect(TaskPanel.statusLine(key, tasks: []) == "Hold the key to talk")
    }

    @Test("A step whose target is under the panel is noticed; the panel has no other corner to hop to")
    func coversAStepsTarget() {
        let f = CGRect(x: 1000, y: 700, width: 360, height: 200)
        #expect(TaskPanel.covers(f, CGPoint(x: 1100, y: 750)))
        #expect(TaskPanel.covers(f, CGPoint(x: 996, y: 750)))
        #expect(!TaskPanel.covers(f, CGPoint(x: 900, y: 750)))
    }

    @Test("The draft line is the words being heard; long speech shows its end")
    func theDraftLine() {
        #expect(TaskPanel.draft("") == nil)
        #expect(TaskPanel.draft("  \n ") == nil)
        #expect(TaskPanel.draft(" open the report and ") == "open the report and")
        let long = String(repeating: "word ", count: 60) + "last"
        #expect(TaskPanel.draft(long)?.hasSuffix("last") == true)
        #expect(TaskPanel.draft(long)?.count == 120)
    }

    @Test("Only a row that changed is drawn again: equal rows compare equal")
    func onlyTheChangedRowIsRedrawn() {
        let a = task(1, .running, "a"), b = task(2, .queued, "b")
        let before = TaskPanel.boxes([a, b])
        var a2 = a
        a2.step = "Clicking Save"
        let after = TaskPanel.boxes([a2, b])
        #expect(before[1].rows[0] == after[1].rows[0])
        #expect(before[0].rows[0] != after[0].rows[0])
        let r1 = RowView(row: before[1].rows[0], expanded: false, actions: PanelActions())
        let r2 = RowView(row: after[1].rows[0], expanded: false, actions: PanelActions())
        #expect(r1 == r2)
    }

    @Test(arguments: [1, 5, 8], [false, true])
    func thePanelDrawsAtAnyCount(_ n: Int, _ dark: Bool) throws {
        let view = CapsuleSample(tasks: IslandSample.capsuleTasks(n))
        let png = try FastyGallery.png(view, dark: dark, scale: 1)
        #expect(png.count > 1000)
    }

    @Test func outcomeChipsShareTheBriefQueue() {
        let m = AppModel(settings: AppSettings())
        m.showBrief("Next: add lunch")
        m.showOutcome(.ready("Safari"))
        #expect(m.islandLine == IslandLine(.notice, "Next: add lunch"))
        m.advanceBrief()
        #expect(m.islandLine == IslandLine(.outcome(.ready), "Safari ready"))
        #expect(m.recentLines.last?.kind == .outcome(.ready))
        m.advanceBrief()
        #expect(m.briefOutcome == nil && m.brief == nil)
    }
}

/// Final plan 6, R8: the text under the Fasty capsule.
@Suite("The capsule's two lines")
@MainActor
struct CapsuleLinesTests {
    @Test("His words stay beside Fasty's line after the decision, until he speaks again")
    func hisWordsStayBesideFastysLine() {
        let m = AppModel(settings: AppSettings())
        m.listening = true
        m.transcript = "open the report"
        #expect(m.capsuleLines == [IslandLine(.user, "open the report")])
        // Decided as his, for Fasty: the words are kept, not blanked.
        m.keepWords()
        #expect(m.transcript.isEmpty)
        #expect(m.said == "open the report")
        m.showBrief("Got it")
        #expect(m.capsuleLines == [IslandLine(.user, "open the report"), IslandLine(.notice, "Got it")])
        #expect((m.saidTimeLeft ?? 0) > 19 && (m.saidTimeLeft ?? 0) <= 20)
        // He speaks again: the kept words give way to the live ones.
        m.listening = true
        m.transcript = "and"
        #expect(m.said == nil)
        #expect(m.capsuleLines.first == IslandLine(.user, "and"))
    }

    @Test("His kept words go after 20 s")
    func hisWordsGoAfterTwentySeconds() async throws {
        let m = AppModel(settings: AppSettings())
        m.messageTimeScale = 0.005
        m.listening = true
        m.transcript = "open the report"
        m.keepWords()
        #expect(m.said != nil)
        // 20 s at this scale is 100 ms. The timer runs on the main actor, which the other UI
        // tests share and sometimes hold for longer than that: give it turns, counted, so a
        // held main actor cannot use up the wait before the timer has run.
        for _ in 0..<150 where m.said != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.said == nil)
    }

    @Test("Other speakers' and media words clear at once and are never kept")
    func othersWordsAreNeverKept() {
        let m = AppModel(settings: AppSettings())
        m.listening = true
        m.transcript = "did you see the match last night"
        m.dropWords()
        #expect(m.transcript.isEmpty)
        #expect(m.said == nil)
        #expect(m.capsuleLines.isEmpty)
        #expect(!m.recentLines.contains { $0.text.contains("match") })
    }

    @Test("Fasty's lines stay at least 8 s; answers 8 to 30 s; hovering pauses the clocks")
    func fastysLinesStay() {
        let m = AppModel(settings: AppSettings())
        m.showBrief("Ok")
        #expect((m.briefTimeLeft ?? 0) >= 7.9)
        m.showBrief("Short", seconds: 2)
        #expect((m.pendingBriefs.first?.duration ?? 0) >= 8)
        #expect(AppModel.readingTime("Done", base: 8, max: 30) >= 8)
        #expect(AppModel.readingTime(String(repeating: "word ", count: 200), base: 8, max: 30) == 30)
        m.listening = true
        m.transcript = "open the report"
        m.keepWords()
        m.pauseMessages()
        let held = m.saidTimeLeft
        #expect(m.saidTimeLeft == held)
        #expect(m.messagesPaused)
        m.resumeMessages()
    }

    @Test("Step-by-step status is on the rows, not in the capsule; a click shows the last ten lines")
    func stepsAreNotInTheCapsule() {
        let m = AppModel(settings: AppSettings())
        m.state = .acting
        m.currentStep = "click · Send"
        #expect(m.fastyLine == IslandLine(.thought, "Working…"))
        for i in 1...12 { m.remember(.notice, "line \(i)") }
        #expect(m.recentLines.count == 10)
        #expect(m.recentLines.first?.text == "line 3")
    }
}

@Suite("The panel explains waiting and silence (final plan 5.4, 6)")
@MainActor
struct PanelReasonsTests {
    func task(_ n: Int, _ status: TaskStatus, _ title: String) -> TaskSummary {
        var t = TaskSummary(id: UUID(), label: "t\(n)", text: title, status: status, detail: nil, title: title)
        t.number = n
        return t
    }

    @Test("Work that is not moving always says why: no unfinished row is without a reason")
    func everyUnfinishedRowHasAReason() {
        for status in [TaskStatus.running, .waiting, .paused] {
            #expect(TaskPanel.reason(task(1, status, "Open the report")) != nil, "\(status)")
        }
        #expect(TaskPanel.reason(task(1, .running, "Open the report")) == "Thinking")
        var typing = task(1, .running, "Open the report")
        typing.step = Session.waitingTyping
        #expect(TaskPanel.reason(typing) == "Waiting · you're typing")
        typing.step = Session.waitingFullScreen
        #expect(TaskPanel.reason(typing) == "Waiting · full screen")
        // A queued row: blocked says why; held after Stop says so.
        var blocked = task(2, .queued, "Send it")
        blocked.blocked = "Blocked: 1 did not finish"
        #expect(TaskPanel.reason(blocked) == "Blocked: 1 did not finish")
        #expect(TaskPanel.reason(task(2, .queued, "Send it"), held: true) == "Held after Stop")
        // Plainly queued: the row's own state ("queued") is the reason.
        #expect(TaskPanel.reason(task(2, .queued, "Send it")) == nil)
        #expect(TaskPanel.reason(task(1, .done, "Open the report")) == nil)
        // The rows the panel draws carry it.
        var stopped = task(1, .paused, "Open the report")
        stopped.pause = .stopped
        let boxes = TaskPanel.boxes([stopped, task(2, .queued, "Send it")])
        #expect(boxes.last?.rows.first?.detail == "Held after Stop")
    }

    @Test("Diagnostics: which of local recognition, the Gate and the second transcription are live")
    func diagnosticsLine() {
        let all = TaskPanel.Hearing(recognition: true, gate: "cloud", secondTranscript: true)
        #expect(TaskPanel.diagnostics(all) == "Recognition on · Gate cloud · Second transcription on")
        #expect(TaskPanel.diagnostics(TaskPanel.Hearing()) == "Recognition off · Gate off · Second transcription off")
        // Drawn when hands-free listening is missing a part; otherwise it is the tooltip.
        var s = TaskPanel.Situation()
        #expect(!TaskPanel.diagnosticsShown(all, s))
        #expect(TaskPanel.diagnosticsShown(TaskPanel.Hearing(recognition: true, gate: nil), s))
        #expect(TaskPanel.diagnosticsShown(TaskPanel.Hearing(recognition: false, gate: "cloud"), s))
        // The status line already says why: microphone off, locked, or the talk key.
        s.microphoneOff = true
        #expect(!TaskPanel.diagnosticsShown(TaskPanel.Hearing(), s))
        s = TaskPanel.Situation()
        s.handsFree = false
        #expect(!TaskPanel.diagnosticsShown(TaskPanel.Hearing(), s))
    }

    @Test("The status line explains silence, most blocking first")
    func theStatusLineExplainsSilence() {
        var s = TaskPanel.Situation()
        s.cannotInterrupt = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Speaking"))
        s.heldAfterStop = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Held after Stop"))
        s.confirming = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Waiting for your OK"))
        s.microphoneOff = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Microphone off"))
        s.offline = true
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Offline"))
        s.missingPermission = "Accessibility"
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Needs Accessibility"))
        s.locked = "screen locked"
        #expect(TaskPanel.statusLine(s, tasks: []).hasPrefix("Screen locked"))
    }
}
