import Foundation

/// A request for a set time, written by the task model with `later` or `remind` (it reads the
/// time out of the user's words; no pattern does): kept with the task list, sealed with it,
/// and run or said when it is due.
public struct LaterRequest: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    /// What to do then, or (`reminder`) what to say then.
    public var text: String
    /// The user's words as said.
    public var said: String
    public var due: Date
    public var authority: Authority
    /// Said back at the time, not done on the screen.
    public var reminder: Bool

    public init(id: UUID = UUID(), text: String, said: String, due: Date, authority: Authority, reminder: Bool) {
        self.id = id
        self.text = text
        self.said = said
        self.due = due
        self.authority = authority
        self.reminder = reminder
    }
}

public enum Later {
    /// The time format the task model writes, and the header tells it the time in: local,
    /// 24-hour, to the minute.
    static let format = "yyyy-MM-dd HH:mm"

    private static func formatter(_ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        f.isLenient = false
        return f
    }

    /// A time written as "YYYY-MM-DD HH:MM", or nil.
    public static func date(_ written: String, calendar: Calendar = .current) -> Date? {
        formatter(calendar).date(from: written.trimmingCharacters(in: .whitespaces))
    }

    /// A time as the task model reads and writes it.
    public static func written(_ date: Date, calendar: Calendar = .current) -> String {
        formatter(calendar).string(from: date)
    }

    /// The longest a request is kept for.
    public static let longest: TimeInterval = 7 * 24 * 3600

    /// How a due time is said: "at 5:30 PM", "tomorrow at 9:00 AM", "in 20 minutes".
    public static func describe(_ due: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let wait = due.timeIntervalSince(now)
        if wait < 3600 { return "in \(max(1, Int((wait / 60).rounded()))) min" }
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        let time = f.string(from: due)
        if calendar.isDateInToday(due) { return "at \(time)" }
        if calendar.isDateInTomorrow(due) { return "tomorrow at \(time)" }
        f.dateStyle = .medium
        return "on \(f.string(from: due))"
    }
}
