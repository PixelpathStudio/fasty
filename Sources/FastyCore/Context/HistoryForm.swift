import Foundation

/// The written form of one result of the hands (SECOND_RUN_PLAN 3.B), in one place: the session
/// writes it and the model link shortens it, so both read the same marks.
///
/// A result has three parts, always in this order:
///
/// 1. the outcomes: `results:` and one line per command, with its detail on the lines under it;
/// 2. what the harness adds (a change of the user's, Fasty's plan, a finding that was kept);
/// 3. the screen: the look, from its `obs oN` line to the end.
///
/// Parts 1 and 2 are what happened and stay in the conversation. Part 3 is what the screen
/// showed at that moment: it is stale as soon as there is a newer full look. Stale looks and
/// pictures are dropped several at a time, when they have reached `staleTokens`.
public enum HistoryForm {
    /// How much stale screen and picture the hands' conversation may carry, in tokens, before
    /// all of it is dropped at once: some three looks with their pictures. Read from the cache
    /// it costs a twentieth of its size on a call, while dropping it makes the next call pay in
    /// full for everything after the place it was cut (L17).
    public static let staleTokens = 16_000
    /// The line that opens the outcomes.
    public static let resultsLine = "results:"
    /// How a look's first line begins.
    public static let screenPrefix = "obs o"
    /// What a look's first line holds when it lists only what changed since the look before it.
    public static let changesMark = " diff since "
    /// The most characters of one outcome line, and of one outcome's detail, in the short form.
    public static let lineCharacters = 300
    public static let detailCharacters = 300
    /// What stands in place of a look that was dropped.
    public static let droppedNote = "(this look is no longer current and was dropped)"

    /// Outcomes, the harness's lines and the look, joined as one result.
    public static func result(outcomes: String, added: [String] = [], screen: String?) -> String {
        var parts = [outcomes]
        parts += added.filter { !$0.isEmpty }
        if let screen, !screen.isEmpty { parts.append(screen) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A result split where its look begins. `full`: the look lists the whole window, not only
    /// what changed since the look before.
    public struct Parts: Sendable, Equatable {
        public var kept: String
        public var screen: String?
        public var full: Bool
    }

    public static func parts(of text: String) -> Parts {
        var lines = text.components(separatedBy: "\n")
        // A look's first line: `obs o` and the look's number. No other line is taken for one.
        func opensLook(_ l: String) -> Bool { l.hasPrefix(screenPrefix) && l.dropFirst(screenPrefix.count).first?.isNumber == true }
        guard let start = lines.firstIndex(where: opensLook) else { return Parts(kept: text, screen: nil, full: false) }
        let screen = lines[start...].joined(separator: "\n")
        lines.removeSubrange(start...)
        let first = screen.prefix(while: { $0 != "\n" })
        // A look that was already dropped is no longer a screen at all.
        return Parts(kept: lines.joined(separator: "\n"), screen: screen, full: !first.contains(changesMark) && !first.hasSuffix(droppedNote))
    }

    /// The first line of a dropped look (which look, of which window, at which address), and
    /// the note that the rest is gone.
    public static func stub(for screen: String) -> String {
        let first = String(screen.prefix(while: { $0 != "\n" }))
        // Dropping a look twice changes nothing.
        if first.hasSuffix(droppedNote) { return first }
        return clip(first, lineCharacters) + " " + droppedNote
    }

    /// Parts 1 and 2 in their short form: every outcome on one line of at most
    /// `lineCharacters`, its detail cut to `detailCharacters`; the harness's lines as they are.
    /// Shortening twice changes nothing.
    public static func short(_ kept: String) -> String {
        let lines = kept.components(separatedBy: "\n")
        guard let first = lines.firstIndex(of: resultsLine) else { return kept }
        var out = Array(lines[..<first]) + [resultsLine]
        var i = first + 1
        // Outcome lines are indented by two spaces, their detail by four.
        while i < lines.count, lines[i].hasPrefix("  ") {
            if lines[i].hasPrefix("    ") {
                var detail: [String] = []
                while i < lines.count, lines[i].hasPrefix("    ") {
                    detail.append(lines[i])
                    i += 1
                }
                let whole = detail.joined(separator: "\n")
                if whole.count <= detailCharacters + cutMark.count + 12 {
                    out += detail
                } else {
                    let head = String(whole.prefix(detailCharacters)).replacingOccurrences(of: "\n", with: " ")
                    out.append("    " + head.trimmingCharacters(in: .whitespaces) + cutMark)
                }
            } else {
                out.append(clip(lines[i], lineCharacters))
                i += 1
            }
        }
        out += lines[i...]
        return out.joined(separator: "\n")
    }

    /// Ends a detail that was cut.
    static let cutMark = " … (cut: the rest is no longer kept)"

    static func clip(_ s: String, _ n: Int) -> String { s.count <= n ? s : String(s.prefix(n)) + "…" }
}
