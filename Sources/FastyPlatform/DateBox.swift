import Foundation

/// Date and time boxes (LISTS_AND_DATES_PLAN A and C): what a box holds, the one written form of
/// its value, and which of its parts is which. Nothing here touches the screen.
public enum DateBox {
    public enum Part: Int, Sendable, CaseIterable, Comparable {
        case year, month, day, hour, minute, second
        /// Morning or afternoon: 0 or 1.
        case half
        public static func < (a: Part, b: Part) -> Bool { a.rawValue < b.rawValue }
    }

    /// One part as the app shows it, in reading order.
    public struct Field: Sendable, Equatable {
        public var value: Int?
        /// The range the app gives it, where it gives one.
        public var min: Int?
        public var max: Int?
        /// What it shows as text ("05", "PM"); empty where the app says it holds nothing.
        public var text: String?
        public init(value: Int?, min: Int? = nil, max: Int? = nil, text: String? = nil) {
            self.value = value
            self.min = min
            self.max = max
            self.text = text
        }
        /// It shows a word, not a number.
        var isWord: Bool { text.map { !$0.isEmpty && Int($0) == nil } ?? false }
    }

    /// What a box holds: a date, a time, or both.
    public struct Holds: Sendable, Equatable {
        public var date: Bool
        public var time: Bool
        public init(date: Bool, time: Bool) {
            self.date = date
            self.time = time
        }

        /// The form a value for it is written in.
        public var form: String { [date ? "YYYY-MM-DD" : nil, time ? "HH:MM" : nil].compactMap { $0 }.joined(separator: "T") }

        /// From the accessibility mask of the parts a box shows (`AXDateTimeComponents`).
        public init?(components: Int) {
            date = components & 0xE0 == 0xE0
            time = components & 0x0C == 0x0C
            // A month alone, or an era or a time zone, is no box `set` can fill whole.
            guard date || time, components & 0xE0 == (date ? 0xE0 : 0), components & 0x110 == 0 else { return nil }
        }
    }

    /// A value on the 24-hour clock. A part that is not known, or that the box leaves empty, is nil.
    public struct Value: Sendable, Equatable {
        public var parts: [Part: Int]
        public init(_ parts: [Part: Int]) { self.parts = parts }
        public subscript(_ p: Part) -> Int? { parts[p] }
        public var isEmpty: Bool { parts.isEmpty }

        /// `2027-05-14`, `14:30`, `2027-05-14T14:30`; a part that is missing shows as question marks.
        public func written(_ holds: Holds) -> String {
            guard !isEmpty else { return "" }
            func n(_ p: Part, _ width: Int) -> String {
                guard let v = parts[p] else { return String(repeating: "?", count: width) }
                let s = String(v)
                return String(repeating: "0", count: Swift.max(0, width - s.count)) + s
            }
            let date = holds.date ? "\(n(.year, 4))-\(n(.month, 2))-\(n(.day, 2))" : nil
            var time = holds.time ? "\(n(.hour, 2)):\(n(.minute, 2))" : nil
            if let t = time, let s = parts[.second], s != 0 { time = t + ":" + n(.second, 2) }
            return [date, time].compactMap { $0 }.joined(separator: "T")
        }
    }

    public struct Refused: Error, Equatable {
        public var why: String
    }

    /// The value a command writes for a box, or why it is none. An empty text empties the box.
    public static func parse(_ text: String, for holds: Holds) throws(Refused) -> Value {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return Value([:]) }
        let wrong = Refused(why: "\"\(text)\" is not a value this box takes: write it as \(holds.form)")
        let halves = s.split(whereSeparator: { $0 == "T" || $0 == " " }).map(String.init)
        guard halves.count == (holds.date && holds.time ? 2 : 1) else { throw wrong }
        func numbers(_ s: String, _ separator: Character, _ widths: [Int]) -> [Int]? {
            let pieces = s.split(separator: separator, omittingEmptySubsequences: false)
            guard pieces.count == widths.count, zip(pieces, widths).allSatisfy({ $0.count == $1 && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            return pieces.compactMap { Int($0) }
        }
        var parts: [Part: Int] = [:]
        if holds.date {
            guard let d = numbers(halves[0], "-", [4, 2, 2]) else { throw wrong }
            guard isDate(year: d[0], month: d[1], day: d[2]) else { throw Refused(why: "there is no date \(halves[0]), so nothing was changed") }
            parts = [.year: d[0], .month: d[1], .day: d[2]]
        }
        if holds.time {
            guard let t = numbers(halves[halves.count - 1], ":", [2, 2]) else { throw wrong }
            guard t[0] < 24, t[1] < 60 else { throw Refused(why: "there is no time \(halves[halves.count - 1]), so nothing was changed") }
            parts[.hour] = t[0]
            parts[.minute] = t[1]
        }
        return Value(parts)
    }

    static func isDate(year: Int, month: Int, day: Int) -> Bool {
        guard year > 0, (1...12).contains(month), day > 0 else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        return day <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    /// Which part each field is, or nil when that cannot be told. The app's own ranges decide;
    /// where they do not, `order` does: the order this Mac writes a date in.
    public static func parts(of fields: [Field], holds: Holds, order: [Part]) -> [Part]? {
        let dates = holds.date ? 3 : 0
        guard fields.count >= dates + (holds.time ? 2 : 0), Set(order) == [.year, .month, .day] else { return nil }
        var out: [Part] = []
        if holds.date {
            func one(_ range: (Int, Int)) -> Int? {
                let hits = (0..<3).filter { fields[$0].min == range.0 && fields[$0].max == range.1 }
                return hits.count == 1 ? hits[0] : nil
            }
            out = order
            if let d = one((1, 31)), let m = one((1, 12)), d != m {
                out = [.year, .year, .year]
                out[d] = .day
                out[m] = .month
            }
        }
        let clock = fields.dropFirst(dates)
        guard holds.time else { return clock.isEmpty ? out : nil }
        // Hours before minutes before seconds in every language; the half of the day is a word,
        // before or after them, and a range of two.
        let words = clock.indices.filter { i in
            let f = fields[i]
            guard let least = f.min, let most = f.max else { return f.isWord }
            return f.isWord || most - least == 1
        }
        guard words.count <= 1 else { return nil }
        var numbers: [Part] = [.hour, .minute, .second]
        guard (2...3).contains(clock.count - words.count) else { return nil }
        for i in clock.indices { out.append(words.contains(i) ? .half : numbers.removeFirst()) }
        return out
    }

    /// The value the fields show. `whole`: the app's own word that it holds a whole value; without
    /// it a nought that could be an empty part is left out.
    public static func value(of fields: [Field], as parts: [Part], whole: Bool? = nil) -> Value {
        var v: [Part: Int] = [:]
        for (f, p) in zip(fields, parts) {
            // An app that gives a part's text shows none for an empty part; Safari shows 0, or -1
            // for the half of the day.
            guard let n = f.value, f.text?.isEmpty != true, n >= 0 else { continue }
            if p == .half {
                v[p] = f.min == 1 ? n - 1 : n
                if f.min == 1, n == 0 { v[p] = nil }
                continue
            }
            // No date has a nought in it. In a time it is one only when the app says the text ("00").
            if n == 0, p < .hour || (f.min == nil && whole != true) { continue }
            v[p] = n
        }
        let half = v.removeValue(forKey: .half)
        if parts.contains(.half), let h = v[.hour] { v[.hour] = half.map { h % 12 + $0 * 12 } }
        return Value(v)
    }

    /// The number a field takes for this value: on a 12-hour clock the hour is 1 to 12.
    public static func number(_ p: Part, of v: Value, twelveHours: Bool) -> Int? {
        switch p {
        case .half: v[.hour].map { $0 / 12 }
        case .hour where twelveHours: v[.hour].map { ($0 + 11) % 12 + 1 }
        case .second: v[.hour].map { _ in v[.second] ?? 0 }
        default: v[p]
        }
    }

    /// The order this Mac writes a day, a month and a year in.
    public static func order(for locale: Locale) -> [Part] {
        let pattern = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "dMy"
        var out: [Part] = []
        for c in pattern {
            let p: Part? = switch c {
            case "y", "Y", "u", "r": .year
            case "M", "L": .month
            case "d": .day
            default: nil
            }
            if let p, !out.contains(p) { out.append(p) }
        }
        return out.count == 3 ? out : [.day, .month, .year]
    }
}
