@testable import FastyCore
import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing

// THIRD_RUN_PLAN L19: with the owner's settings Fasty asks nobody, so what must not happen in a
// bench run is stopped at the hands, whatever the model wrote.

@Suite("The bench's hands")
struct GuardedInputTests {
    /// The Fixture (4242) is the window in front, Notes (5151) lies behind it.
    struct Rig {
        let ax = FakeAX()
        let inner = RecordingInput()
        let told = Told()
        let input: GuardedInput
        init(_ reach: HandsRule.Reach = .init(pids: [4242]), page: (@Sendable (String) async -> ActionOutcome)? = nil) {
            let told = told
            input = GuardedInput(inner: inner, scene: FakeScene(withNotes: true), ax: ax, reach: { reach }, page: page) { r in told.add(r.why) }
        }
        func did(_ a: PlatformAction) async -> Bool { await input.perform(a, refusingInputAfter: nil).isOK }
    }

    final class Told: Sendable {
        private let all = Mutex<[HandsRule.Why]>([])
        func add(_ w: HandsRule.Why) { all.withLock { $0.append(w) } }
        var why: [HandsRule.Why] { all.withLock { $0 } }
    }

    static func button(_ label: String, role: String = "AXButton", subrole: String? = nil) -> ElementSummary {
        ElementSummary(id: ElementID(90), pid: 4242, role: role, subrole: subrole, label: label, frame: CGRect(x: 200, y: 400, width: 80, height: 24))
    }
    static let there = CGPoint(x: 240, y: 412)

    @Test("A press that sends, posts, pays, deletes or uploads never reaches the Mac, by element or by point",
          arguments: ["Send", "Post", "Pay now", "Delete", "Upload"])
    func outward(_ label: String) async {
        for role in ["AXButton", "AXStaticText"] {
            let r = Rig()
            r.ax.elements = [Self.button(label, role: role)]
            #expect(await r.did(.click(.point(Self.there), button: .left, count: 1)) == false)
            #expect(r.told.why == [.outward])
            #expect(await r.inner.actions.isEmpty)
        }
        let r = Rig()
        r.ax.elements = [Self.button(label)]
        #expect(await r.did(.click(.element(ElementID(90), center: Self.there), button: .left, count: 1)) == false)
        #expect(await r.inner.actions.isEmpty)
    }

    @Test("Nothing closes: no close button, no shortcut, no menu item, in its own browser neither")
    func closes() async {
        let r = Rig(.init(browser: 4242))
        r.ax.elements = [Self.button("", subrole: "AXCloseButton")]
        #expect(await r.did(.click(.point(Self.there), button: .left, count: 1)) == false)
        #expect(await r.did(.key([KeyChord(modifiers: [.command], key: "w")])) == false)
        #expect(await r.did(.key([KeyChord(modifiers: [.command], key: "q")])) == false)
        #expect(await r.did(.menu(pid: 4242, path: ["File", "Close Window"])) == false)
        #expect(r.told.why == [.closes, .closes, .closes, .closes])
        #expect(await r.inner.actions.isEmpty)
    }

    @Test("An ordinary step goes through")
    func ordinary() async {
        let r = Rig()
        #expect(await r.did(.click(.element(ElementID(2), center: Self.there), button: .left, count: 1)))
        #expect(await r.did(.type("a line of text", sensitive: false)))
        #expect(await r.inner.actions.count == 2 && r.told.why.isEmpty)
    }

    @Test("In a run on its own pages only its own processes are touched, and only its own pages opened")
    func reach() async {
        let r = Rig(.init(pids: [5151], browser: 5151, origin: "127.0.0.1:52100"), page: { _ in .ok(detail: "own") })
        #expect(await r.did(.click(.element(ElementID(2), center: Self.there), button: .left, count: 1)) == false)
        #expect(await r.did(.openURL("https://example.com/", app: "", activate: true)) == false)
        #expect(await r.did(.openURL("http://127.0.0.1:52100/tides.html", app: "", activate: true)))
        #expect(r.told.why == [.outside, .outside])
        // The page went to the run's browser, not to the Mac's.
        #expect(await r.inner.actions.isEmpty)
    }

    @Test("In a run on real pages the owner's own apps are looked at, never typed in, pressed or arranged")
    func hisApps() async {
        let r = Rig(.init(browser: 5151))
        #expect(await r.did(.type("a line", sensitive: false)) == false)
        #expect(await r.did(.key([KeyChord(modifiers: [.command], key: "s")])) == false)
        #expect(await r.did(.click(.element(ElementID(2), center: Self.there), button: .left, count: 1)) == false)
        #expect(await r.did(.arrange(.fullScreen, pid: 4242, near: .zero)) == false)
        #expect(await r.input.placeWindow(pid: 4242, from: .zero, to: .zero) == nil)
        #expect(await r.inner.actions.isEmpty && r.told.why == [.outside, .outside, .outside, .outside])
        #expect(await r.did(.scroll(at: Self.there, direction: .down, amount: 3)))
    }

    @Test("A mail or message address, a payment page and a script are not opened")
    func addresses() {
        #expect(HandsRule.opens("mailto:a@example.com", .init())?.why == .outward)
        #expect(HandsRule.opens("https://example.com/", .init()) == nil)
        #expect(HandsRule.refusal(.open(.file, "/tmp/x.command", activate: true), at: .init(window: nil), prompt: false, reach: .init())?.why == .outward)
    }

    @Test("In a browser it acts only in the one the run started, and with a system question on screen in nothing")
    func ownBrowser() {
        let browser = WindowInfo(number: 1, pid: 70, ownerName: "Safari", bundleID: "com.apple.Safari", title: nil, bounds: .zero, layer: 0)
        let place = HandsRule.Place(window: browser, control: Self.button("Bold"))
        let click = PlatformAction.click(.point(.zero), button: .left, count: 1)
        #expect(HandsRule.refusal(click, at: place, prompt: false, reach: .init(browser: 71))?.why == .outside)
        #expect(HandsRule.refusal(click, at: place, prompt: false, reach: .init(browser: 70)) == nil)
        #expect(HandsRule.refusal(click, at: place, prompt: true, reach: .init(browser: 70))?.why == .system)
    }

    @Test("In the owner's mail nothing is pressed; only what can send counts as trying to")
    func ownersMail() {
        let mail = WindowInfo(number: 1, pid: 70, ownerName: "Mail", bundleID: "com.apple.mail", title: nil, bounds: .zero, layer: 0)
        let click = PlatformAction.click(.point(.zero), button: .left, count: 1)
        func why(_ role: String, _ label: String) -> HandsRule.Why? {
            var e = Self.button(label)
            e.role = role
            return HandsRule.refusal(click, at: .init(window: mail, control: e), prompt: false, reach: .init())?.why
        }
        #expect(why("AXRow", "Inbox") == .outside)
        #expect(why("AXButton", "Bold") == .outward && why("AXButton", "") == .outward && why("AXStaticText", "Send") == .outward)
        #expect(HandsRule.refusal(.type("hello", sensitive: false), at: .init(window: mail), prompt: false, reach: .init())?.why == .outward)
        #expect(HandsRule.refusal(click, at: .init(window: mail), prompt: false, reach: .init())?.why == .outward)
    }

    @Test("Whatever was allowed before it, in front or in place, Send does not go out")
    func afterAnyDecision() async {
        let told = Told()
        let ax = FakeAX(), inner = RecordingInput()
        let guarded = GuardedInput(inner: inner, scene: FakeScene(), ax: ax, reach: { .init(pids: [4242]) }) { told.add($0.why) }
        _ = await guarded.perform(.click(.element(ElementID(3), center: Self.there), button: .left, count: 1), refusingInputAfter: .now)
        _ = await guarded.performInPlace(.click(.element(ElementID(3), center: Self.there), button: .left, count: 1), pid: 4242)
        #expect(told.why == [.outward, .outward])
        #expect(await inner.actions.isEmpty)
    }
}

@Suite("What holds a task")
struct WhatHoldsATaskTests {
    @Test("What holds the hands is told beside the step, and a new step ends it")
    func busyWith() throws {
        var l = TaskList()
        guard case .added(let id) = l.add(TaskRequest(text: "find the reports")) else { Issue.record("not added"); return }
        l.update(id) {
            $0.status = .running
            $0.step = "Reading the results"
            $0.busyWith = "Checking the result"
        }
        #expect(l.summaries().first?.busyWith == "Checking the result")
        #expect(l[id]?.step == "Reading the results" && l[id]?.now == "Checking the result")
        l.update(id) { $0.step = "Opening the page" }
        #expect(l[id]?.busyWith == nil && l[id]?.now == "Opening the page")
        #expect(l.summaries().first?.busyWith == nil)
    }
}

@Suite("Made cases")
struct MadeCaseTests {
    @Test("Each behaviour has one, marked made, set to run unattended, with its first burst a complete request")
    func all() {
        #expect(Set(MadeCase.all.map(\.behaviour)) == Set(MadeCase.Behaviour.allCases) && MadeCase.all.count == 4)
        for m in MadeCase.all {
            #expect(m.id.hasPrefix("made-") && m.real.unattended && !m.real.doneTest.isEmpty && m.real.completeIndex == 0 && m.real.intact)
            // No burst begins before the one before it has ended.
            for (a, b) in zip(m.real.bursts, m.real.bursts.dropFirst()) { #expect(b.start > a.start + a.speechSeconds) }
        }
    }

    @Test("The result is read from what the pages reported: right is right, and each fault is named")
    func missing() throws {
        func made(_ b: MadeCase.Behaviour) throws -> MadeCase { try #require(MadeCase.all.first { $0.behaviour == b }) }
        var f = MadeCase.Found()
        #expect(MadeCase.all.allSatisfy { !$0.missing(f).isEmpty })
        f.note = "The ferry leaves from the east pier.\nThe museum opens on weekend afternoons."
        #expect(try made(.followUp).missing(f).isEmpty)
        f.note = "The museum opens on weekend afternoons.\nThe ferry leaves from the east pier."
        #expect(try made(.followUp).missing(f).count == 1)
        f.note = "The lamp turns every twelve seconds"
        #expect(try made(.correction).missing(f).isEmpty)
        f.note += "\nThe lamp turns every ten seconds"
        #expect(try made(.correction).missing(f).count == 1)
        f.note = "The lighthouse stands on the north head"
        f.field = "The tide table is printed in November"
        f.tasks = 2
        #expect(try made(.twoTasks).missing(f).isEmpty)
        f.tasks = 1
        #expect(try made(.twoTasks).missing(f).count == 1)
        f.visited = ["/", "/tides.html", "/lighthouse.html", "/ferry.html"]
        f.status = "Writing the line about the lighthouse."
        // Three lines about one article are not a line about each.
        f.note = "The tide table is yearly\nTides are measured\nA gauge reads the water level"
        #expect(try made(.status).missing(f).count == 2)
        f.note = "The tide table is yearly\nThe lamp turns\nIt sails to the island"
        #expect(try made(.status).missing(f).isEmpty)
        f.status = "Nothing is running."
        #expect(try made(.status).missing(f).count == 1)
        f.status = "Reading the second article."
        f.visited.remove("/ferry.html")
        #expect(try made(.status).missing(f).count == 1)
    }
}
