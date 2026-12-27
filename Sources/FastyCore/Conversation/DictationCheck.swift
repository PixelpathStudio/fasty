import Foundation

/// Speech the user was dictating into another app (21 Dec: words dictated to Claude about the
/// round icon "in the bright mode… the opposite of it" switched Claude to dark mode). macOS
/// dictation types the words into the focused field as you speak, so the field's text grows by
/// what was heard. That speech is the other app's, never a request to Fasty.
public enum DictationCheck {
    /// The text that appeared in the field between `before` and `after` (what was inserted).
    static func inserted(before: String, after: String) -> String {
        let a = Array(before), b = Array(after)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        return endB > start ? String(b[start..<endB]) : ""
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 }
    }

    /// Whether the speech went into the field: at least three of the heard words appeared there,
    /// and they are most of what was heard.
    public static func wentIntoField(before: String?, after: String?, heard: String) -> Bool {
        guard let before, let after, after.count > before.count else { return false }
        let added = Set(words(inserted(before: before, after: after)))
        let said = words(heard)
        guard said.count >= 3 || added.count >= 3 else { return false }
        let found = said.filter(added.contains).count
        return found >= min(3, said.count) && Double(found) >= 0.6 * Double(said.count)
    }
}
