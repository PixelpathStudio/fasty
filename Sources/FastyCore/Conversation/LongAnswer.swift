import Foundation

/// An answer that is longer than the capsule holds (SMART_DESIGN_PLAN 5.8): it opens in a
/// readable panel beside the task list, and the capsule keeps one line of it. This is the text
/// side of that: whether an answer is long, its one line, and its headings and paragraphs.
public enum LongAnswer {
    /// What the capsule shows of an answer without cutting it: seven lines of about forty
    /// characters. Anything longer, or with more separate lines than that, opens in the panel.
    public static let capsuleCharacters = 280
    public static let capsuleLines = 7
    /// The longest one-line summary the capsule keeps.
    public static let summaryCharacters = 110

    public static func isLong(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > capsuleCharacters || t.split(separator: "\n", omittingEmptySubsequences: true).count > capsuleLines
    }

    /// One piece of an answer as the panel draws it.
    public enum Block: Sendable, Equatable {
        case heading(String)
        case paragraph(String)
        /// One item of a list.
        case item(String)
    }

    /// The answer as headings, paragraphs and list items. A line that starts with `#`, or a
    /// short line of its own that ends in a colon, is a heading; a line that starts with a dash,
    /// a bullet or a number and a full stop is a list item; lines that follow each other with no
    /// empty line between them are one paragraph.
    public static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        func close() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for (i, line) in lines.enumerated() {
            if line.isEmpty {
                close()
            } else if line.hasPrefix("#") {
                close()
                let words = bare(String(line.drop { $0 == "#" }))
                if !words.isEmpty { out.append(.heading(words)) }
            } else if let item = listItem(line) {
                close()
                out.append(.item(bare(item)))
            } else if line.hasSuffix(":"), line.count <= 60, paragraph.isEmpty, i + 1 < lines.count {
                out.append(.heading(bare(String(line.dropLast()))))
            } else {
                paragraph.append(bare(line))
            }
        }
        close()
        return out
    }

    /// The words of a list item, or nil when the line is not one.
    static func listItem(_ line: String) -> String? {
        for mark in ["- ", "• ", "* ", "– "] where line.hasPrefix(mark) { return String(line.dropFirst(mark.count)) }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return String(digits) + ". " + rest.dropFirst(2)
    }

    /// The line without the marks of emphasis a model may write around words.
    static func bare(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The capsule's one line: the answer's first sentence (the first heading is passed over),
    /// cut at a word when it is longer than a line.
    public static func summary(_ text: String) -> String {
        let all = blocks(text)
        let first = all.lazy.compactMap { b -> String? in
            switch b {
            case .paragraph(let p): p
            case .item(let i): i
            case .heading: nil
            }
        }.first ?? all.lazy.compactMap { b -> String? in
            if case .heading(let h) = b { return h }
            return nil
        }.first ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        var line = first
        // The first sentence: up to a full stop, question mark or exclamation mark that ends a word.
        var i = first.startIndex
        while i < first.endIndex {
            let next = first.index(after: i)
            if ".?!".contains(first[i]), next == first.endIndex || first[next] == " ", first.distance(from: first.startIndex, to: i) >= 12 {
                line = String(first[...i])
                break
            }
            i = next
        }
        guard line.count > summaryCharacters else { return line }
        let cut = line.prefix(summaryCharacters - 1)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "…"
    }

    /// The whole answer as plain text, for copying.
    public static func plain(_ text: String) -> String {
        blocks(text).map { b in
            switch b {
            case .heading(let h): h
            case .paragraph(let p): p
            case .item(let i): "• " + i
            }
        }.joined(separator: "\n\n")
    }
}
