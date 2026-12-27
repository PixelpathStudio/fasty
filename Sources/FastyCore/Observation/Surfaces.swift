import CoreGraphics
import FastyPlatform
import Foundation

/// Finds a window's drawing surface: a large area with no accessibility element inside it (a
/// canvas, a document page, media). Decided from the window's content at every look, never from
/// a list of apps (SMART_DESIGN_PLAN 5.3). Pure, so it is tested without a screen.
public enum SurfaceFinder {
    /// The window is read as a grid this fine.
    static let columns = 24
    static let rows = 18
    /// An empty area counts as a surface from this share of the window and this size (points).
    /// To be set by measurement.
    public static let minShare: CGFloat = 0.25
    public static let minSide: CGFloat = 240

    /// Roles that hold other things and show nothing themselves: their frame is not content.
    static let containerRoles: Set<String> = [
        "AXScrollArea", "AXWebArea", "AXSheet", "AXGroup", "AXWindow", "AXSplitGroup", "AXTabGroup", "AXLayoutArea",
        "AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid", "AXImage", "AXCanvas", "AXUnknown", "AXApplication",
    ]
    /// Roles that carry text of their own: a place with one of these is content, not a surface.
    static let textRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXLink", "AXCell", "AXRow", "AXOutlineRow", "AXMenuItem",
    ]
    static let textEntryRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// Whether an element fills its frame with something the list of elements already tells:
    /// a control, a line of text, a field with text in it. A container, a picture and an empty
    /// editing area do not.
    public static func covers(_ e: ElementSummary) -> Bool {
        if containerRoles.contains(e.role) { return false }
        if textEntryRoles.contains(e.role) { return !(e.value ?? "").isEmpty }
        return true
    }

    /// Whether the thing found at a point of a candidate area leaves it a surface: nothing, a
    /// container, a picture, or an editing area with no readable text.
    public static func isOpen(_ e: ElementSummary?) -> Bool {
        guard let e else { return true }
        if FreshnessGate.isPressable(e) { return false }
        if !(e.value ?? "").isEmpty { return false }
        if textRoles.contains(e.role) { return false }
        return true
    }

    /// The largest area of the window that no element covers, when it is large enough to be a
    /// surface (global points); nil otherwise.
    public static func candidate(window: CGRect, elements: [ElementSummary]) -> CGRect? {
        guard window.width >= minSide, window.height >= minSide else { return nil }
        let cw = window.width / CGFloat(columns), ch = window.height / CGFloat(rows)
        var covered = [[Bool]](repeating: [Bool](repeating: false, count: columns), count: rows)
        for e in elements where covers(e) {
            let f = e.frame.intersection(window)
            guard !f.isNull, f.width > 0, f.height > 0 else { continue }
            let c0 = max(0, Int((f.minX - window.minX) / cw)), c1 = min(columns - 1, Int((f.maxX - window.minX - 0.01) / cw))
            let r0 = max(0, Int((f.minY - window.minY) / ch)), r1 = min(rows - 1, Int((f.maxY - window.minY - 0.01) / ch))
            guard c0 <= c1, r0 <= r1 else { continue }
            for r in r0...r1 { for c in c0...c1 { covered[r][c] = true } }
        }
        // The largest rectangle of uncovered cells: for every row, the heights of the open
        // columns above it, then the widest run at each height.
        var heights = [Int](repeating: 0, count: columns)
        var best = (area: 0, row: 0, column: 0, width: 0, height: 0)
        for r in 0..<rows {
            for c in 0..<columns { heights[c] = covered[r][c] ? 0 : heights[c] + 1 }
            for c in 0..<columns where heights[c] > 0 {
                var h = heights[c]
                var k = c
                while k < columns, heights[k] > 0 {
                    h = min(h, heights[k])
                    let area = h * (k - c + 1)
                    if area > best.area { best = (area, r, c, k - c + 1, h) }
                    k += 1
                }
            }
        }
        guard best.area > 0 else { return nil }
        let rect = CGRect(x: window.minX + CGFloat(best.column) * cw, y: window.minY + CGFloat(best.row - best.height + 1) * ch,
                          width: CGFloat(best.width) * cw, height: CGFloat(best.height) * ch)
        guard rect.width >= minSide, rect.height >= minSide,
              rect.width * rect.height >= minShare * window.width * window.height else { return nil }
        return rect
    }

    /// The places of a candidate area that are asked for the element there: its middle and the
    /// middles of its four quarters. All of them open, and the area is a surface.
    public static func probes(_ area: CGRect) -> [CGPoint] {
        [CGPoint(x: area.midX, y: area.midY)] + [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)].map {
            CGPoint(x: area.minX + area.width * $0.0, y: area.minY + area.height * $0.1)
        }
    }
}
