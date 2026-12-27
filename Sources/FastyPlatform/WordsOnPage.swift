import CoreGraphics
import Foundation

/// Where words stand in a page's text (VISUAL_PLAN 3.5). The text comes in runs, as a page gives
/// it: one run ends where a link or bold words begin. Case, spaces and punctuation do not count,
/// since a page writes them in its own way. Pure.
public enum WordsOnPage {
    public struct Piece: Sendable, Equatable {
        public var run: Int
        /// In UTF-16 units, as accessibility counts.
        public var range: Range<Int>
        public init(run: Int, range: Range<Int>) {
            self.run = run
            self.range = range
        }
    }

    private struct Letter {
        var character: Character
        var run: Int
        var at: Range<Int>
    }

    private static func letters(_ s: String, run: Int) -> [Letter] {
        var out: [Letter] = [], at = 0
        for c in s {
            let n = c.utf16.count
            if c.isLetter || c.isNumber { out += c.lowercased().map { Letter(character: $0, run: run, at: at..<(at + n)) } }
            at += n
        }
        return out
    }

    /// The first place where all of `words` stand one after the other. Nil: nowhere.
    public static func find(_ words: String, in runs: [String]) -> [Piece]? {
        let wanted = letters(words, run: 0).map(\.character)
        guard !wanted.isEmpty else { return nil }
        let page = runs.enumerated().flatMap { letters($0.element, run: $0.offset) }
        guard page.count >= wanted.count else { return nil }
        /// Two letters with nothing between them belong to one word, where words have ends.
        func joined(_ a: Letter, _ b: Letter) -> Bool {
            a.run == b.run && a.at.upperBound == b.at.lowerBound && [a, b].allSatisfy { $0.character.isASCII || $0.character.isCased }
        }
        search: for i in 0...(page.count - wanted.count) where page[i].character == wanted[0] {
            for k in wanted.indices where page[i + k].character != wanted[k] { continue search }
            let last = i + wanted.count - 1
            if i > 0, joined(page[i - 1], page[i]) { continue }
            if last + 1 < page.count, joined(page[last], page[last + 1]) { continue }
            var out: [Piece] = []
            for l in page[i...last] {
                if let p = out.last, p.run == l.run { out[out.count - 1].range = p.range.lowerBound..<l.at.upperBound } else { out.append(Piece(run: l.run, range: l.at)) }
            }
            return out
        }
        return nil
    }

    /// The run that says most of `words`: at least four of five of them, and of four words or
    /// more. Nil: no run does.
    public static func nearest(_ words: String, in runs: [String]) -> Int? {
        func set(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let wanted = set(words)
        guard wanted.count >= 4 else { return nil }
        let best = runs.indices.map { ($0, set(runs[$0]).intersection(wanted).count) }.max { $0.1 < $1.1 }
        guard let best, best.1 * 5 >= wanted.count * 4 else { return nil }
        return best.0
    }

    /// The words of one run's piece, each with its own range: a line break falls between two.
    public static func words(of s: String, in range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = [], at = 0
        for c in s {
            let n = c.utf16.count
            defer { at += n }
            guard at >= range.lowerBound, at < range.upperBound, !c.isWhitespace else { continue }
            if let l = out.last, l.upperBound == at { out[out.count - 1] = l.lowerBound..<(at + n) } else { out.append(at..<(at + n)) }
        }
        return out
    }

    /// The places of words put together to the lines they stand on.
    public static func lines(_ places: [CGRect]) -> [CGRect] {
        var out: [CGRect] = []
        for r in places where r.width > 0 && r.height > 0 {
            if let l = out.last, abs(l.midY - r.midY) < min(l.height, r.height) * 0.5 { out[out.count - 1] = l.union(r) } else { out.append(r) }
        }
        return out
    }

    /// Where `words` stand among lines read from the picture: each line's share of them, as wide
    /// as its letters are.
    public static func places(of words: String, among seen: [SeenText]) -> [CGRect]? {
        // In reading order, lines of one column after each other.
        let ordered = seen.sorted { abs($0.frame.minY - $1.frame.minY) > 4 ? $0.frame.minY < $1.frame.minY : $0.frame.minX < $1.frame.minX }
        return find(words, in: ordered.map(\.text))?.map { p in
            let t = ordered[p.run], all = CGFloat(max(1, t.text.utf16.count))
            return CGRect(x: t.frame.minX + t.frame.width * CGFloat(p.range.lowerBound) / all, y: t.frame.minY,
                          width: t.frame.width * CGFloat(p.range.count) / all, height: t.frame.height)
        }
    }
}

/// Words found on a page (`AXSource.find`).
public struct FoundWords: Sendable, Equatable {
    /// The element they are in, and where it is now. It may be out of view.
    public var element: ElementID
    public var frame: CGRect
    /// The lines the words stand on, from the frame's upper left. Empty: the app does not say.
    public var lines: [CGRect]
    /// The part of the window that shows the page.
    public var page: CGRect
    /// False: not these words, but the one paragraph that says nearly the same.
    public var exact: Bool
    /// The page's address.
    public var url: String?
    public init(element: ElementID, frame: CGRect, lines: [CGRect] = [], page: CGRect, exact: Bool = true, url: String? = nil) {
        self.url = url
        self.element = element
        self.frame = frame
        self.lines = lines
        self.page = page
        self.exact = exact
    }
}
