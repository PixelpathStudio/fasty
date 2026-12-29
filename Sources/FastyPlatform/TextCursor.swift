import Foundation

/// Where the next typed text goes: the cursor, or the selection, in the text that has the focus.
/// Read from the app, so it is true whatever moved it: a key, a click, a menu, the app itself.
public struct TextCursor: Sendable, Equatable {
    public var element: ElementID
    /// The text has lines of its own: Return starts a new one there.
    public var hasLines: Bool
    /// Place, selected length and length of the whole text, as the app counts them.
    public var at: Int, selected: Int, length: Int
    /// The text just before and just after the cursor (or selection), at most `reach` long.
    public var before: String, after: String

    public static let reach = 24

    public init(element: ElementID, hasLines: Bool, at: Int, selected: Int, length: Int, before: String, after: String) {
        self.element = element
        self.hasLines = hasLines
        self.at = at
        self.selected = selected
        self.length = length
        self.before = before
        self.after = after
    }

    /// The cursor of a text known as a whole.
    public init(element: ElementID, hasLines: Bool, at: Int, selected: Int = 0, in text: String) {
        let t = text as NSString
        let from = max(0, min(at, t.length)), to = max(from, min(from + selected, t.length))
        let start = max(0, from - Self.reach)
        self.init(element: element, hasLines: hasLines, at: from, selected: to - from, length: t.length,
                  before: t.substring(with: NSRange(location: start, length: from - start)),
                  after: t.substring(with: NSRange(location: to, length: min(Self.reach, t.length - to))))
    }

    /// In words, with line ends written as a script writes them: `after "…the plants", before "\nFriday"`.
    public var place: String {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\""
        }
        if length == 0 { return "in an empty text" }
        let picked = selected > 0 ? "\(selected) character\(selected == 1 ? "" : "s") selected, " : ""
        let end = at + selected >= length
        if at == 0, end { return picked + "the whole text" }
        if at == 0 { return picked + "at the very start, before " + q(after) }
        if end { return picked + "at the very end, after " + q(before) }
        return picked + "after " + q(before) + ", before " + q(after)
    }

    /// Whether a key is one that moves a cursor: a property of the keyboard, the same in every app.
    public static func moves(_ chord: KeyChord) -> Bool {
        ["up", "down", "left", "right", "home", "end", "pageup", "pagedown"].contains(chord.key)
    }

    /// Whether such a key had somewhere to go from here. Where a key may mean the end of the line or
    /// of the text, either is a place it has nothing to do at; and which of left and right goes on
    /// depends on the script the text is written in, so both ends count for them.
    public func hasRoom(for chord: KeyChord) -> Bool {
        let start = at == 0, end = at + selected >= length
        let lineStart = start || before.last?.isNewline == true, lineEnd = end || after.first?.isNewline == true
        let whole = chord.modifiers.contains(.command) || chord.modifiers.contains(.control)
        return switch chord.key {
        case "up", "pageup": !start
        case "down", "pagedown": !end
        case "home": whole ? !start : !lineStart
        case "end": whole ? !end : !lineEnd
        case "left", "right": whole ? !lineStart && !lineEnd : !start && !end
        default: false
        }
    }
}
