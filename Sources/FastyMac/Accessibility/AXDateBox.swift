import ApplicationServices
import FastyPlatform
import Foundation

/// A date or time box as it is on screen now (LISTS_AND_DATES_PLAN A). Made only for a box that
/// can be filled whole: any other stays the loose parts it is.
struct AXDateBox {
    enum Kind {
        /// The app takes a whole date (a Mac app's date picker).
        case whole
        /// It is filled part by part, with keys (a web page's box).
        case parts([AXUIElement], [DateBox.Part])
    }

    var kind: Kind
    var holds: DateBox.Holds
    var value: DateBox.Value
    /// The parts show a value the box itself does not hold (a date that does not exist).
    var refused: Bool
    /// The parts of a box filled part by part: they are not shown beside it.
    var fields: [AXUIElement] { if case .parts(let f, _) = kind { f } else { [] } }
    var twelveHours: Bool { if case .parts(_, let p) = kind { p.contains(.half) } else { false } }

    init?(_ e: AXUIElement, role: String) {
        let own = AXReader.attr(e, kAXValueAttribute)
        let date = own.flatMap { CFGetTypeID($0) == CFDateGetTypeID() ? ($0 as! CFDate) as Date : nil }
        if role == "AXDateTimeArea" {
            guard let mask = AXReader.attr(e, "AXDateTimeComponents") as? NSNumber, let h = DateBox.Holds(components: mask.intValue) else { return nil }
            holds = h
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
            if settable.boolValue {
                guard let date else { return nil }
                kind = .whole
                value = Self.local(date, h, .current)
                refused = false
                return
            }
        } else {
            holds = DateBox.Holds(date: role == "AXDateField", time: role == "AXTimeField")
        }
        let found = Self.fields(under: e)
        let shown = found.map(Self.field)
        // A box that says only "date" may hold a time too: three parts are a date, five or more both.
        if role == "AXDateField", found.count >= 5 { holds.time = true }
        guard let parts = DateBox.parts(of: shown, holds: holds, order: DateBox.order(for: .current)) else { return nil }
        kind = .parts(found, parts)
        // The box's own date tells an empty part from a nought, and a value it took from one it
        // refused. An empty box gives the present moment there, which the parts do not show.
        guard let date else {
            value = DateBox.value(of: shown, as: parts)
            refused = false
            return
        }
        let all = DateBox.value(of: shown, as: parts, whole: true)
        // A time alone is a moment of 1 January 1970, when a place's clock may have differed.
        let now = TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT()) ?? .current
        let h = holds
        let isWhole = [TimeZone.current, now].contains { Self.local(date, h, $0).written(h) == all.written(h) }
        let seen = isWhole ? all : DateBox.value(of: shown, as: parts)
        value = seen
        refused = !isWhole && !seen.isEmpty && !all.written(holds).contains("?")
    }

    static func local(_ d: Date, _ h: DateBox.Holds, _ zone: TimeZone) -> DateBox.Value {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let k = c.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        var v: [DateBox.Part: Int] = [:]
        if h.date { v[.year] = k.year; v[.month] = k.month; v[.day] = k.day }
        if h.time { v[.hour] = k.hour; v[.minute] = k.minute }
        return DateBox.Value(v)
    }

    /// The date that puts `v` in a box that shows `now`: what the box does not hold stays.
    static func date(_ v: DateBox.Value, over now: Date) -> Date? {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        var k = c.dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: now)
        k.era = v[.year] == nil ? k.era : 1
        k.year = v[.year] ?? k.year
        k.month = v[.month] ?? k.month
        k.day = v[.day] ?? k.day
        k.hour = v[.hour] ?? k.hour
        k.minute = v[.minute] ?? k.minute
        return c.date(from: k)
    }

    /// The number parts in a box, in reading order.
    private static func fields(under box: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var stack = [(box, 0)]
        var visited = 0
        while let (e, depth) = stack.popLast(), visited < 80 {
            visited += 1
            if depth > 0, AXReader.string(AXReader.attr(e, kAXRoleAttribute)) == "AXIncrementor" {
                out.append(e)
                continue
            }
            if depth < 6 { for k in ((AXReader.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).reversed() { stack.append((k, depth + 1)) } }
        }
        return out
    }

    private static func field(_ e: AXUIElement) -> DateBox.Field {
        /// Safari gives the largest number there is where it knows no range.
        func number(_ name: String) -> Int? {
            guard let d = (AXReader.attr(e, name) as? NSNumber)?.doubleValue, abs(d) < 1_000_000_000 else { return nil }
            return Int(d)
        }
        return DateBox.Field(value: number(kAXValueAttribute), min: number(kAXMinValueAttribute), max: number(kAXMaxValueAttribute),
                             text: AXReader.string(AXReader.attr(e, kAXValueDescriptionAttribute)))
    }
}
