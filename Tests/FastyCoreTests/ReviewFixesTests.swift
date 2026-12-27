import CryptoKit
import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// Fixes from the strict review of 22 December 2026.
@Suite("Review of 22 December: safety and stop fixes")
struct ReviewFixesTests {
    @Test("An unreadable memory file is kept aside, never overwritten")
    func unreadableMemoryIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.sealed")
        let key = SymmetricKey(size: .bits256)
        MemoryStore(url: url, key: key).remember(key: "Milan", value: "Milan Kovac", source: .answer)
        // Opened with another key (the Keychain item made again): starts empty, and saves.
        let other = MemoryStore(url: url, key: SymmetricKey(size: .bits256))
        #expect(other.facts.isEmpty)
        other.remember(key: "Nora", value: "Nora Sharma", source: .answer)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("memory.sealed.unreadable-") }
        #expect(aside.count == 1)
        // The old facts are still there, readable with the old key.
        let kept = MemoryStore(url: dir.appendingPathComponent(aside[0]), key: key)
        #expect(kept.facts.map(\.value) == ["Milan Kovac"])
    }

}

@Suite("Review of 22 December: listening fixes")
struct ReviewListeningTests {
    @Test("Words dictated into another app's field are that app's, not a request")
    func dictationIntoAField() {
        let before = "Paint the garden fence"
        let after = "Paint the garden fence in a pale green and I want the gate beside it in dark green"
        #expect(DictationCheck.wentIntoField(before: before, after: after, heard: "in a pale green and I want the gate beside it in dark green"))
        // Text that didn't change, or changed with other words (the user typing), is not dictation.
        #expect(!DictationCheck.wentIntoField(before: before, after: before, heard: "switch to dark mode please"))
        #expect(!DictationCheck.wentIntoField(before: "", after: "lunch at noon", heard: "open my calendar and add the dentist"))
        #expect(!DictationCheck.wentIntoField(before: nil, after: "anything", heard: "open notes"))
        // Inserted in the middle of the text counts too.
        #expect(DictationCheck.wentIntoField(before: "Hi team. Thanks", after: "Hi team. The build is green now. Thanks", heard: "the build is green now"))
    }

    @Test("Two transcripts differ only when a name, a number or an address does")
    func whichDifferencesMatter() {
        #expect(HeardCheck.differs("send it to Ravi", "send it to Robbie"))
        #expect(HeardCheck.differs("the code is 4471", "the code is 4417"))
        #expect(!HeardCheck.differs("Open my email", "open my email"))
        #expect(!HeardCheck.differs("make a note about the meeting", "make a note about a meeting"))
    }
}

@Suite("Review of 22 December: session fixes")
struct ReviewSessionTests {
    @Test("Closing a whole browser window, every tab or the browser needs the user's words")
    func wholeWindowCloses() {
        #expect(Session.closesWholeWindow("key cmd+shift+w", label: nil))
        #expect(Session.closesWholeWindow("key cmd+q", label: nil))
        #expect(!Session.closesWholeWindow("key cmd+w", label: nil))
        #expect(Session.closesWholeWindow("click e2275", label: "Close 32 Tabs"))
        #expect(Session.closesWholeWindow("menu \"File\" \"Close Window\"", label: nil))
        #expect(!Session.closesWholeWindow("click e12", label: "Close tab"))
        // "These tabs" are the ones Fasty opened; a window, all my tabs or quitting are asked for.
        #expect(!Session.requestClosesWholeWindow("close all of these tabs"))
        #expect(!Session.requestClosesWholeWindow("close the ones you opened"))
        #expect(Session.requestClosesWholeWindow("close this window"))
        #expect(Session.requestClosesWholeWindow("close all my tabs"))
        #expect(Session.requestClosesWholeWindow("quit Brave"))
    }

}

@Suite("Review of 22 December: task record and requests for later")
struct ReviewLaterTests {
    let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; return c }()
    func at(_ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2026, month: 12, day: 22, hour: h, minute: m))!
    }

    @Test("The task record is sealed with the key, kept a week, and old plain files still load")
    func sealedTaskRecord() throws {
        let key = SymmetricKey(size: .bits256)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-\(UUID()).json")
        var l = TaskList()
        _ = l.add(TaskRequest(text: "email Ravi the invoice"))
        l.save(to: url, key: key)
        let raw = try Data(contentsOf: url)
        #expect(!String(decoding: raw, as: UTF8.self).contains("Ravi"))
        #expect(TaskList.load(from: url, key: key)?.items.count == 1)
        // A plain list from before sealing loads with the key too.
        l.save(to: url)
        #expect(TaskList.load(from: url, key: key)?.items.count == 1)
        #expect(TaskList.keepFor == 7 * 24 * 3600)
    }
}

@Suite("Review of 22 December: a long task across a relaunch")
struct ReviewRelaunchTests {
    @Test("A 30-minute task stopped by a relaunch comes back with its checklist and findings, and goes on from the open parts")
    func longTaskSurvivesARelaunch() async throws {
        let key = SymmetricKey(size: .bits256)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("long-\(UUID()).json")
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: "Compare flights to Goa on three sites and put the cheapest in a note")) else {
            Issue.record("not added")
            return
        }
        l.setStatus(id, .running)
        l.update(id) { t in
            t.startedAt = Date().addingTimeInterval(-30 * 60)
            var parts = ["MakeMyTrip", "Cleartrip", "Skyscanner", "write the note"].enumerated().map {
                ChecklistItem(number: $0.offset + 1, text: $0.element, origin: .request)
            }
            parts[0].status = .done
            parts[0].evidence = [1]
            parts[1].status = .done
            parts[1].evidence = [2]
            t.checklist = parts
            t.keepNote("fare: ₹4,820 IndiGo 6:10", title: "MakeMyTrip", url: nil)
            t.keepNote("fare: ₹4,650 Akasa 7:40", title: "Cleartrip", url: nil)
            t.executedSteps = ["open url \"https://www.cleartrip.com\""]
        }
        l.save(to: url, key: key)
        let c = await Conversation(scripts: ["on o1\nnote fare \"₹4,990\"\ntick 3 f3\ntick 4 \"note: Akasa ₹4,650\"\ndone \"cheapest is Akasa at ₹4,650\""],
                                   url: url, taskListKey: key)
        #expect(await c.until { questions($0).contains { $0.contains("unfinished") } })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.model.allRequests.isEmpty)
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { answers($0) == ["cheapest is Akasa at ₹4,650"] })
        let sent = c.toolOutputs(request: 0)
        #expect(sent.contains("₹4,650 Akasa 7:40"))
        #expect(sent.contains("3. [open] Skyscanner"))
        #expect(sent.contains("already did and tried"))
        await c.expectSettled()
    }
}
