import AppKit
import FastyCore
import Foundation
import SwiftUI
import Testing
import FastyPlatform
@testable import FastyUI

/// SMART_DESIGN_PLAN 5.8: the reading panel for a long answer, a lesson's lines in the capsule
/// and on the rows.
@Suite("Explaining surfaces")
@MainActor
struct ExplainingUITests {
    let long = "# How it starts\n" + String(repeating: "The first seconds of the song are fetched before you finish pressing play. ", count: 6)
        + "\n\n# What follows\n- The rest arrives while the start plays.\n- The next songs are fetched ahead."

    func task(_ status: TaskStatus, result: String?, parts: [ChecklistItem] = []) -> TaskSummary {
        var t = TaskSummary(id: UUID(), label: "t1", text: "explain how it plays at once", status: status, detail: result, title: "explain how it plays at once", parts: parts)
        t.number = 1
        t.result = result
        return t
    }

    @Test("A finished task with a long answer shows one line of it on its row and a Read button; a short answer has neither")
    func theRow() {
        let t = task(.done, result: long)
        let row = TaskPanel.boxes([t])[0].rows[0]
        #expect(row.controls == [.read(t.id)])
        #expect(row.detail == LongAnswer.summary(long))
        #expect(TaskPanel.Control.read(t.id).title == "Read")
        let short = TaskPanel.boxes([task(.done, result: "Made it bold.")])[0].rows[0]
        #expect(short.controls.isEmpty && short.detail == "Made it bold.")
        // A task that did not finish keeps Retry beside Read; a running one has only Stop.
        let half = task(.incomplete, result: long)
        #expect(TaskPanel.boxes([half])[0].rows[0].controls == [.read(half.id), .retry(half.id)])
        let running = task(.running, result: nil)
        #expect(TaskPanel.boxes([running])[0].rows[0].controls == [.stop(running.id)])
        // A task shown as a box has Read on its heading.
        var part = ChecklistItem(number: 1, text: "draw it", origin: .thinker)
        part.status = .done
        let boxed = task(.done, result: long, parts: [part])
        #expect(TaskPanel.boxes([boxed])[0].controls == [.read(boxed.id)])
    }

    @Test("A long answer opens in the reading panel, stays until dismissed, is reachable again from its row, and goes when its row is cleared")
    func openCloseReopen() {
        let m = AppModel(settings: AppSettings())
        let t = task(.done, result: long)
        m.taskList = [t]
        m.showAnswer(task: t.id, title: t.title, text: long)
        #expect(m.openAnswer?.text == long)
        // The capsule's line and the panel are separate: a new task's start does not close it.
        m.startTask()
        #expect(m.openAnswer != nil)
        m.dismissAnswer()
        #expect(m.openAnswer == nil)
        m.reopenAnswer(t.id)
        #expect(m.openAnswer == OpenAnswer(task: t.id, title: t.title, text: long))
        // A task that is not in the list has nothing to open.
        m.dismissAnswer()
        m.reopenAnswer(UUID())
        #expect(m.openAnswer == nil)
        // The row cleared: the answer goes with it. Another task's row leaving changes nothing.
        m.reopenAnswer(t.id)
        m.taskList = [t, task(.done, result: "Made it bold.")]
        #expect(m.openAnswer != nil)
        m.taskList = []
        #expect(m.openAnswer == nil)
    }

    @Test("The reading panel is as tall as its text needs, between its smallest and largest; nothing is cut to seven lines")
    func height() {
        #expect(AnswerPanel.textHeight("Short.") == AnswerPanel.minTextHeight)
        let some = AnswerPanel.textHeight(long)
        #expect(some > AnswerPanel.minTextHeight && some <= AnswerPanel.maxTextHeight)
        #expect(AnswerPanel.textHeight(String(repeating: long + "\n\n", count: 20)) == AnswerPanel.maxTextHeight)
        // On a small display it leaves room.
        #expect(AnswerPanel.textHeight(String(repeating: long + "\n\n", count: 20), available: 500) <= 350)
        // The view takes the whole text: every block is there.
        #expect(LongAnswer.blocks(long).count == 5)
        let host = NSHostingView(rootView: AnswerPanelView(answer: OpenAnswer(task: UUID(), title: "how it plays at once", text: long), textHeight: some))
        #expect(host.fittingSize.width >= AnswerPanel.width)
    }

    @Test("While something is explained the capsule says how to close it; what a section means stays on its finished row")
    func theLessonLine() {
        let m = AppModel(settings: AppSettings())
        let line = "The servers hold every song and send back only the piece you need, so the start is small and quick."
        m.apply(.stage(StageView(display: CGRect(x: 0, y: 0, width: 800, height: 600), shade: true, marks: [])))
        #expect(m.stageShown && m.fastyLine?.kind == .stage)
        m.apply(.stage(nil))
        #expect(!m.stageShown && m.fastyLine?.kind != .stage)
        // The line about collecting for it is over once it has begun.
        m.apply(.say("Collecting first."))
        #expect(m.thought == "Collecting first.")
        m.apply(.stage(StageView(display: CGRect(x: 0, y: 0, width: 800, height: 600), shade: true, marks: [])))
        #expect(m.thought == nil)
        m.apply(.stage(nil))
        // On the row: what the section means once it was told; before that, what was made.
        var part = ChecklistItem(number: 1, text: "the servers", origin: .thinker)
        part.status = .done
        part.produced = "the box on the canvas"
        part.lesson = line
        var row = TaskPanel.boxes([task(.running, result: nil, parts: [part])])[0].rows[0]
        #expect(row.detail == "The box on the canvas")
        part.lessonSaid = true
        row = TaskPanel.boxes([task(.running, result: nil, parts: [part])])[0].rows[0]
        #expect(row.detail == line)
        #expect(row.result?.hasPrefix(line) == true && row.result?.contains("Made: the box on the canvas") == true)
    }

    @Test("Settings says that explanations are shown and not spoken, and how to move in one, with no switch of its own")
    func theWording() {
        #expect(SettingsText.explanations.contains("not spoken") && SettingsText.explanations.contains("go back"))
        let keys = Mirror(reflecting: AppSettings()).children.compactMap(\.label)
        #expect(!keys.contains { $0.lowercased().contains("lesson") })
    }
}
