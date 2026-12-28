@testable import FastyCore
import CoreGraphics
import FastyPlatform
import Foundation
import Testing

// LISTS_AND_DATES_PLAN. The hands themselves are tried on real boxes by `fasty-bench boxes`.

@Suite("The value of a date box")
struct DateBoxTests {
    typealias F = DateBox.Field
    static let date = DateBox.Holds(date: true, time: false), time = DateBox.Holds(date: false, time: true), both = DateBox.Holds(date: true, time: true)

    @Test("One written form for each kind of box, and back")
    func form() throws {
        #expect(Self.date.form == "YYYY-MM-DD" && Self.time.form == "HH:MM" && Self.both.form == "YYYY-MM-DDTHH:MM")
        #expect(try DateBox.parse("2027-05-14", for: Self.date).written(Self.date) == "2027-05-14")
        #expect(try DateBox.parse(" 00:05 ", for: Self.time).written(Self.time) == "00:05")
        #expect(try DateBox.parse("2028-02-29 14:30", for: Self.both).written(Self.both) == "2028-02-29T14:30")
        #expect(try DateBox.parse("", for: Self.date).isEmpty)
    }

    @Test("A date that does not exist and another way of writing one are refused before anything is touched",
          arguments: ["2027-02-31", "2027-02-29", "2100-02-29", "2027-13-01", "2027-00-10", "0000-01-01", "14/05/2027", "2027-5-14", "2027-05-14T10:00", "tomorrow", "2027-05"])
    func refused(_ s: String) {
        #expect(throws: DateBox.Refused.self) { try DateBox.parse(s, for: Self.date) }
    }

    @Test("Nor a time that does not exist", arguments: ["24:00", "12:60", "2:30", "14.30", "2 pm", "2027-05-14"])
    func refusedTime(_ s: String) {
        #expect(throws: DateBox.Refused.self) { try DateBox.parse(s, for: Self.time) }
    }

    @Test("The parts a box shows, from its mask; a month alone or an era is no box to fill whole")
    func mask() {
        #expect(DateBox.Holds(components: 14) == Self.time && DateBox.Holds(components: 12) == Self.time)
        #expect(DateBox.Holds(components: 224) == Self.date)
        #expect(DateBox.Holds(components: 238) == Self.both && DateBox.Holds(components: 236) == Self.both)
        #expect(DateBox.Holds(components: 0xC0) == nil && DateBox.Holds(components: 0xCC) == nil && DateBox.Holds(components: 0x1E0) == nil && DateBox.Holds(components: 0) == nil)
    }

    /// As Chromium shows them: ranges, and the text of each.
    static func chromium(_ d: Int, _ m: Int, _ y: Int) -> [F] {
        func t(_ n: Int, _ w: Int) -> String { n == 0 ? "" : String(repeating: "0", count: max(0, w - String(n).count)) + String(n) }
        return [F(value: d, min: 1, max: 31, text: t(d, 2)), F(value: m, min: 1, max: 12, text: t(m, 2)), F(value: y, min: 1, max: 275_760, text: t(y, 4))]
    }

    @Test("The app's own ranges say which part is which, whatever order this Mac writes")
    func ranges() {
        let f = Self.chromium(14, 5, 2027)
        for order: [DateBox.Part] in [[.month, .day, .year], [.year, .month, .day]] {
            #expect(DateBox.parts(of: f, holds: Self.date, order: order) == [.day, .month, .year])
        }
        #expect(DateBox.value(of: f, as: [.day, .month, .year]).written(Self.date) == "2027-05-14")
        // A page's limits can leave no telling ranges: this Mac's order is taken.
        let bare = [F(value: 5), F(value: 14), F(value: 2027)]
        #expect(DateBox.parts(of: bare, holds: Self.date, order: [.month, .day, .year]) == [.month, .day, .year])
        // Two parts (a month and a year) are no date to fill whole.
        #expect(DateBox.parts(of: Array(bare.prefix(2)), holds: Self.date, order: [.month, .day, .year]) == nil)
    }

    @Test("An empty box is empty, and a part left out shows as missing")
    func empty() {
        let p: [DateBox.Part] = [.day, .month, .year]
        #expect(DateBox.value(of: Self.chromium(0, 0, 0), as: p).written(Self.date) == "")
        #expect(DateBox.value(of: Self.chromium(0, 5, 2027), as: p).written(Self.date) == "2027-05-??")
    }

    @Test("Times on a clock of twelve and of twenty-four hours, counted from nought or from one")
    func clocks() {
        // Chromium: AM and PM are 1 and 2; Safari: 0 and 1, -1 for none.
        func chromium(_ h: Int, _ half: Int) -> [F] { [F(value: h, min: 1, max: 12, text: "\(h)"), F(value: 0, min: 0, max: 59, text: "00"), F(value: half, min: 1, max: 2, text: half == 1 ? "AM" : "PM")] }
        func safari(_ h: Int, _ m: Int, _ half: Int) -> [F] { [F(value: h, text: "\(h)"), F(value: m, text: "\(m)"), F(value: half, text: half == 0 ? "AM" : "PM")] }
        let p = DateBox.parts(of: chromium(2, 2), holds: Self.time, order: [.day, .month, .year])
        #expect(p == [.hour, .minute, .half])
        #expect(DateBox.parts(of: safari(0, 0, -1), holds: Self.time, order: [.day, .month, .year]) == [.hour, .minute, .half])
        for (h, half, want) in [(12, 1, "00:00"), (1, 1, "01:00"), (12, 2, "12:00"), (11, 2, "23:00")] {
            #expect(DateBox.value(of: chromium(h, half), as: p!).written(Self.time) == want)
            #expect(DateBox.value(of: safari(h, 0, half - 1), as: p!, whole: true).written(Self.time) == want)
        }
        #expect(DateBox.value(of: safari(0, 0, -1), as: p!).written(Self.time) == "")
        // Safari shows 0 for a minute that is empty: only the box's own word makes it a nought.
        #expect(DateBox.value(of: safari(2, 0, 1), as: p!).written(Self.time) == "14:??")
        // Twenty-four hours: no half, and midnight is a nought the app writes out.
        let day = [F(value: 0, min: 0, max: 23, text: "00"), F(value: 5, min: 0, max: 59, text: "05")]
        #expect(DateBox.parts(of: day, holds: Self.time, order: [.day, .month, .year]) == [.hour, .minute])
        #expect(DateBox.value(of: day, as: [.hour, .minute]).written(Self.time) == "00:05")
    }

    @Test("What is typed into each part is what reads back as the value")
    func typed() throws {
        for t in ["00:00", "00:30", "09:05", "11:59", "12:00", "14:30", "23:59"] {
            let v = try DateBox.parse(t, for: Self.time)
            let h = DateBox.number(.hour, of: v, twelveHours: true)!, m = DateBox.number(.minute, of: v, twelveHours: true)!, half = DateBox.number(.half, of: v, twelveHours: true)!
            #expect((1...12).contains(h))
            let shown = [F(value: h, text: "\(h)"), F(value: m, text: "\(m)"), F(value: half, text: half == 0 ? "AM" : "PM")]
            #expect(DateBox.value(of: shown, as: [.hour, .minute, .half], whole: true).written(Self.time) == t)
        }
    }

    @Test("The order of the parts, by country")
    func order() {
        #expect(DateBox.order(for: Locale(identifier: "en_IN")) == [.day, .month, .year])
        #expect(DateBox.order(for: Locale(identifier: "en_US")) == [.month, .day, .year])
        #expect(DateBox.order(for: Locale(identifier: "ja_JP")) == [.year, .month, .day])
    }
}

@Suite("Lists and date boxes in a step", .serialized)
struct ListsAndDatesTests {
    static func box(_ id: Int, _ role: String, _ label: String, _ value: String? = nil, takes: String? = nil, expanded: Bool? = nil) -> ElementSummary {
        ElementSummary(id: ElementID(id), pid: 4242, role: role, label: label, value: value, frame: CGRect(x: 200, y: 300 + 30 * id, width: 120, height: 24), takes: takes, expanded: expanded)
    }

    static func harness(_ scripts: [String], open: Bool = false, focus: Int? = nil, expanded: Bool? = nil, configure: (inout SessionConfig) -> Void = { _ in }) async -> Harness {
        let h = await Harness(scripts: scripts, scene: FakeScene(menuOpen: open), configure: configure)
        h.ax.elements += [box(11, "AXPopUpButton", "Size", "Small", expanded: expanded), box(12, "AXDateField", "Start", "", takes: "YYYY-MM-DD"), box(13, "AXPopUpButton", "Actions")]
        h.ax.focusOn = focus.map { ElementID($0) }
        return h
    }
    static func keys(_ h: Harness) async -> Int { await h.input.actions.filter { if case .key = $0 { return true } else { return false } }.count }

    @Test("A Return that finds its list closed is not sent: the form behind it stays unsent", arguments: ["key return", "key m return", "type \"M\\n\""])
    func closed(_ step: String) async {
        let h = await Self.harness(["on o1\n\(step)\ndone \"ok\""], focus: 11)
        _ = await h.run("Choose Medium as the size")
        #expect(await h.input.actions.isEmpty)
    }

    @Test("Nor when the list was pressed open by the step before and closed by itself, wherever the focus is")
    func closedAfterPress() async {
        let h = await Self.harness(["on o1\nclick e11\nkey m\nkey return\ndone \"ok\""])
        _ = await h.run("Choose Medium as the size")
        // The letter goes out; the Return does not.
        #expect(await Self.keys(h) == 1)
    }

    @Test("An arrow opens no list that does not have the focus: the Return after it is held back too")
    func arrowElsewhere() async {
        let h = await Self.harness(["on o1\nclick e11\nkey down return\ndone \"ok\""])
        _ = await h.run("Choose Medium as the size")
        #expect(await Self.keys(h) == 0)
    }

    @Test("Return goes out as ever: in an open list, one that says it is open, after an arrow opens it, in a field, and after another step")
    func stillSent() async {
        let step = "on o1\nkey return\ndone \"ok\""
        for h in [await Self.harness([step], open: true, focus: 11), await Self.harness([step], focus: 11, expanded: true),
                  await Self.harness(["on o1\nkey down return\ndone \"ok\""], focus: 11), await Self.harness([step], focus: 1)] {
            _ = await h.run("Press Return")
            #expect(await Self.keys(h) == 1)
        }
        let h = await Self.harness(["on o1\nclick e11\nset e11 \"Medium\"\nclick e1\nkey return\ndone \"ok\""])
        _ = await h.run("Choose Medium, then press Return in Name")
        #expect(await Self.keys(h) == 1)
    }

    @Test("Picking an item is judged by the item: one that deletes is asked about, one that chooses a size is not")
    func judged() async {
        let context = { (e: ElementSummary) in RiskContext(appBundleID: "dev.fasty.Fixture", appName: "Fixture", element: e) }
        let list = Self.box(13, "AXPopUpButton", "Actions")
        let delete = RiskClassifier.classify(.set(list.id, "Delete"), context: context(list))
        #expect(delete.risk == .r3 && delete.outbound == [.delete])
        #expect(RiskClassifier.classify(.set(list.id, "Send"), context: context(list)).outbound == [.send])
        #expect(RiskClassifier.classify(.set(list.id, "Medium"), context: context(list)).risk == .r1)
        // Words put in a text field name nothing that is pressed.
        let field = Self.box(1, "AXTextField", "Name")
        #expect(RiskClassifier.classify(.set(field.id, "Delete"), context: context(field)).risk == .r1)
        #expect(Session.submits(.set(list.id, "Submit"), target: list) && !Session.submits(.set(list.id, "Medium"), target: list))
        #expect(!Session.submits(.set(ElementID(12), "2027-05-14"), target: Self.box(12, "AXDateField", "Submit by")))

        let h = await Self.harness(["on o1\nset e13 \"Delete\"\ndone \"ok\""])
        _ = await h.run("Choose Bold in Actions")
        #expect(await h.input.actions.isEmpty)
    }

    @Test("The bench's hands pick no item that sends or deletes, and fill dates in")
    func guarded() async {
        let r = GuardedInputTests.Rig()
        r.ax.elements = [Self.box(13, "AXPopUpButton", "Actions"), Self.box(12, "AXDateField", "Payment date")]
        #expect(await r.did(.setValue(ElementID(13), "Delete")) == false)
        #expect(await r.did(.setValue(ElementID(13), "Send")) == false)
        #expect(await r.did(.setValue(ElementID(13), "Medium")))
        #expect(await r.did(.setValue(ElementID(12), "2027-05-14")))
    }

    @Test("The model sees a date box as one line with the form it takes, and what the box holds after a step")
    func shown() async {
        let e = Self.box(12, "AXDateField", "Start", "", takes: "YYYY-MM-DD")
        #expect(ObservationRenderer.line(e, space: nil) == "e12 dateField \"Start\" =\"\" takes YYYY-MM-DD")
        let h = await Self.harness(["on o1\nset e11 \"Medium\"\nlook", "on o2\ndone \"ok\""])
        await h.input.setOnPerform { [ax = h.ax] a in
            if case .setValue(let id, let v) = a, let i = ax.elements.firstIndex(where: { $0.id == id }) { ax.elements[i].value = v }
        }
        _ = await h.run("Choose Medium")
        let told = h.model.requests.withLock { $0 }.flatMap { $0 }.map { "\($0)" }.joined()
        #expect(told.contains("it now reads"))
    }

    @Test("Another app comes to the front halfway through a date: nothing more of it is typed there")
    func frontLostInADate() async {
        let h = await Self.harness(["on o1\nset e12 \"2027-05-14\"\nlook", "on o2\ndone \"ok\""])
        await h.input.holdAtDispatch { if case .setValue(ElementID(12), _) = $0 { return true } else { return false } }
        async let ended = h.run("Fill in the start date")
        for _ in 0..<200 {
            if await h.input.holding { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await h.input.holding)
        await h.session.onScene(SceneEvent(kind: .appActivated, pid: 5151))
        await h.input.releaseHeld()
        _ = await ended
        #expect(await h.input.withdrawn.contains { if case .setValue = $0 { return true } else { return false } })
        #expect(await h.input.actions.isEmpty)
    }

    @Test("A date goes in as keys do: only while its app is in front")
    func asKeys() {
        #expect(Session.fillsWithKeys(.set(ElementID(12), "2027-05-14"), Self.box(12, "AXDateField", "Start")))
        #expect(!Session.fillsWithKeys(.set(ElementID(11), "Medium"), Self.box(11, "AXPopUpButton", "Size")))
        #expect(!Session.fillsWithKeys(.set(ElementID(1), "Ada"), Self.box(1, "AXTextField", "Name")))
    }
}
