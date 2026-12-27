import FastyCore
import FastyPlatform
import Foundation
import Testing
@testable import FastyUI

/// THIRD_RUN_PLAN L7: what Fasty says and why it waits is on screen.
@Suite("What the owner sees")
@MainActor
struct WhatIsSeenTests {
    func task(_ n: Int, _ status: TaskStatus, parts: [ChecklistItem] = [], id: UUID = UUID()) -> TaskSummary {
        var t = TaskSummary(id: id, label: "t\(n)", text: "work \(n)", status: status, detail: nil, title: "work \(n)", parts: parts)
        t.number = n
        return t
    }

    func row(_ n: Int, _ status: ChecklistItem.Status, stepsPending: Bool = false) -> ChecklistItem {
        var p = ChecklistItem(number: n, text: "row \(n)", origin: .thinker)
        p.status = status
        p.stepsPending = stepsPending
        return p
    }

    func working() -> AppModel {
        let m = AppModel(settings: AppSettings())
        m.apply(.state(.planning, nil))
        m.apply(.state(.acting, nil))
        return m
    }

    @Test("An answer given while a task works is on screen, whatever the task does next")
    func answerWhileWorking() {
        let m = working()
        m.apply(.answer("Reading the second page."))
        for s in [SessionState.acting, .settling, .watching, .planning, .acting] {
            m.apply(.state(s, nil))
            #expect(m.fastyLine == IslandLine(.reply, "Reading the second page."), "\(s)")
        }
        m.apply(.say("Next page"))
        #expect(m.fastyLine?.kind == .reply)
        m.reply = nil
        #expect(m.fastyLine == IslandLine(.thought, "Next page"))
    }

    @Test("An answer never takes the place of one still being read: it comes when that one was read or clicked away")
    func answersTakeTurns() async throws {
        let m = working()
        m.apply(.answer("Two of three are read."))
        m.apply(.answer("Added a line for each."))
        #expect(m.reply == "Two of three are read." && m.pendingReplies.map(\.text) == ["Added a line for each."])
        m.dismissReply()
        #expect(m.reply == "Added a line for each." && m.pendingReplies.isEmpty)
        #expect(m.replyClockRunning, "the second answer has a time of its own")
        m.dismissReply()
        #expect(m.reply == nil)
        // A new request of the owner's makes all of them old.
        m.apply(.answer("one"))
        m.apply(.answer("two"))
        m.newInstruction()
        #expect(m.reply == nil && m.pendingReplies.isEmpty)
        // Read by the clock, not by a click.
        m.messageTimeScale = 0.01
        m.apply(.answer("one"))
        m.apply(.answer("two"))
        for _ in 0..<100 where m.reply != "two" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(m.reply == "two")
    }

    @Test("A reply to what the owner just asked comes before an older task's result, which comes back after it")
    func aReplyBeforeAResult() {
        let m = working()
        var done = task(1, .done)
        done.result = "The first is written."
        m.apply(.tasks([done, task(2, .running)]))
        m.apply(.answer("The first is written."))
        m.apply(.answer("The second is half way."))
        #expect(m.reply == "The second is half way." && m.pendingReplies.map(\.text) == ["The first is written."])
        m.dismissReply()
        #expect(m.reply == "The first is written." && m.pendingReplies.isEmpty)
        // Another result takes its turn.
        var also = task(2, .done)
        also.result = "The second is written."
        m.apply(.tasks([done, also]))
        m.apply(.answer("The second is written."))
        #expect(m.reply == "The first is written." && m.pendingReplies.map(\.text) == ["The second is written."])
    }

    @Test("A question or a problem comes first, and the answer keeps a line of its own beside it")
    func besideAQuestion() {
        let m = working()
        m.apply(.answer("Half way."))
        m.apply(.question("Which one?", options: ["A", "B"]))
        #expect(m.capsuleLines.map(\.kind) == [.reply, .question])
        let p = working()
        p.apply(.answer("Half way."))
        p.apply(.error("The page is gone."))
        #expect(p.capsuleLines.map(\.kind) == [.reply, .problem])
    }

    @Test("An old answer gives way to newer words that were for Fasty, and not to words that were not")
    func newerWords() async throws {
        let m = working()
        m.showReply("Old answer")
        try await Task.sleep(for: .milliseconds(5))
        m.listening = true
        m.transcript = "something else"
        m.dropWords()
        #expect(m.reply == "Old answer")
        try await Task.sleep(for: .milliseconds(5))
        m.listening = true
        m.transcript = "the next thing"
        m.keepWords()
        #expect(m.reply == nil)
    }

    @Test("Another task's work does not take a waiting task's question off the screen")
    func anothersQuestion() {
        let m = AppModel(settings: AppSettings())
        let id = UUID()
        var asking = task(1, .waiting, id: id)
        asking.asks = OpenQuestion(text: "Which one?", kind: .model)
        m.apply(.question("Which one?"))
        m.apply(.tasks([asking, task(2, .running)]))
        m.apply(.state(.planning, nil))
        #expect(m.pendingQuestion?.text == "Which one?")
        m.apply(.tasks([task(1, .running, id: id), task(2, .running)]))
        #expect(m.pendingQuestion == nil)
    }

    @Test("The done mood is for work that ended with nothing missing, and none still going")
    func doneMood() {
        func ends(_ end: (inout TaskSummary) -> Void, beside: TaskStatus? = nil) -> Bool {
            let m = AppModel(settings: AppSettings()), id = UUID()
            let other = beside.map { [task(2, $0)] } ?? []
            m.apply(.tasks([task(1, .running, id: id)] + other))
            var t = task(1, .done, id: id)
            end(&t)
            m.apply(.tasks([t] + other))
            return m.justFinished
        }
        #expect(ends { _ in })
        #expect(!ends { $0.gap = "one page was not read" })
        #expect(!ends { $0.status = .incomplete })
        #expect(!ends { $0.status = .failed })
        #expect(!ends({ _ in }, beside: .running))
    }

    @Test("Why a task waits comes before its plan's steps, on the row and with every row ticked")
    func whyItWaits() {
        var t = task(1, .running, parts: [row(1, .working, stepsPending: true)])
        #expect(TaskPanel.boxes([t])[0].rows[0].detail == "Thinking through the steps")
        t.busyWith = "Looking at what was drawn"
        #expect(TaskPanel.boxes([t])[0].rows[0].detail == "Looking at what was drawn")
        #expect(TaskPanel.boxes([t])[0].detail == nil)

        var over = task(1, .running, parts: [row(1, .done), row(2, .done)])
        over.busyWith = "Checking the result"
        let box = TaskPanel.boxes([over])[0]
        #expect(box.detail == "Checking the result" && box.controls == [.stop(over.id)])
        #expect(TaskPanel.boxes([task(1, .done, parts: [row(1, .done)])])[0].detail == nil)
    }

    @Test("Someone new is asked before a send; a choice made earlier stays, also from before it was one")
    func askingIsForNewUsers() throws {
        let name = "dev.fasty.test-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        #expect(AppSettings.load(d).confirmations == .ask)
        #expect(AppSettings.load(d).confirmations == .ask, "asked at the first launch only")
        var s = AppSettings()
        s.confirmations = .never
        d.set(try JSONEncoder().encode(s), forKey: AppSettings.key)
        #expect(AppSettings.load(d).confirmations == .never)
        // Settings from before Fasty stopped asking: that change is still made once.
        d.removeObject(forKey: AppSettings.neverAsksKey)
        s.confirmations = .ask
        d.set(try JSONEncoder().encode(s), forKey: AppSettings.key)
        #expect(AppSettings.load(d).confirmations == .never)
    }

    @Test("Reading the owner's settings writes nothing")
    func settingsReadOnly() throws {
        let name = "dev.fasty.test-\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let s = AppSettings.saved(in: d)
        #expect(s == AppSettings() && s.tellMediaApart)
        #expect((d.persistentDomain(forName: name) ?? [:]).isEmpty)
        _ = AppSettings.load(d)
        #expect(!(d.persistentDomain(forName: name) ?? [:]).isEmpty)
    }
}
