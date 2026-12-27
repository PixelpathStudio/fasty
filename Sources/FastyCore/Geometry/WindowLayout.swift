import CoreGraphics
import Foundation

/// Where a task's windows go when it works in more than one (VISIBLE_MULTITASK_PLAN 9): side by
/// side across the usable area of the display they are on, so every window it acts in shows. Pure.
public enum WindowLayout {
    /// The most windows placed; a task keeps at most this many (`Session.taskApps`).
    public static let maxWindows = 4

    /// Frames for `count` windows in `area` (global points, top-left origin): none for one window
    /// (it keeps its own frame), halves for two, a two-by-two grid for three or four (filled row
    /// by row). More than four: the first four.
    public static func frames(count: Int, in area: CGRect) -> [CGRect] {
        guard count >= 2 else { return [] }
        let a = area.integral
        if count == 2 {
            let w = (a.width / 2).rounded(.down)
            return [CGRect(x: a.minX, y: a.minY, width: w, height: a.height),
                    CGRect(x: a.minX + w, y: a.minY, width: a.width - w, height: a.height)]
        }
        let w = (a.width / 2).rounded(.down), h = (a.height / 2).rounded(.down)
        let cells = [CGRect(x: a.minX, y: a.minY, width: w, height: h),
                     CGRect(x: a.minX + w, y: a.minY, width: a.width - w, height: h),
                     CGRect(x: a.minX, y: a.minY + h, width: w, height: a.height - h),
                     CGRect(x: a.minX + w, y: a.minY + h, width: a.width - w, height: a.height - h)]
        return Array(cells.prefix(min(count, maxWindows)))
    }

    /// Whether two frames agree within `slack` points on every side.
    public static func near(_ a: CGRect, _ b: CGRect, within slack: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }

    /// Whether a frame fills `area`, or a half or a quarter of it, up to the margins tiling leaves.
    public static func tiles(_ r: CGRect, _ area: CGRect) -> Bool {
        let m: CGFloat = 12
        func spans(_ lo: CGFloat, _ hi: CGFloat, _ from: CGFloat, _ to: CGFloat) -> (whole: Bool, half: Bool) {
            let mid = (from + to) / 2, starts = abs(lo - from) <= m, ends = abs(hi - to) <= m
            return (starts && ends, starts && abs(hi - mid) <= m || ends && abs(lo - mid) <= m)
        }
        let x = spans(r.minX, r.maxX, area.minX, area.maxX), y = spans(r.minY, r.maxY, area.minY, area.maxY)
        return (x.whole || x.half) && (y.whole || y.half)
    }

    /// Whether a window already sits at `frame`, within a few points (apps round sizes to their
    /// own steps).
    public static func sits(_ window: CGRect, at frame: CGRect) -> Bool {
        abs(window.minX - frame.minX) <= 4 && abs(window.minY - frame.minY) <= 4
            && abs(window.width - frame.width) <= 24 && abs(window.height - frame.height) <= 24
    }
}
