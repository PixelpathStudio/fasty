import CoreGraphics
import Foundation

/// One region of the screen whose picture changed (global points), and when.
public struct ChangedRegion: Sendable, Equatable {
    public var rect: CGRect
    public var at: MonoInstant
    public init(rect: CGRect, at: MonoInstant) {
        self.rect = rect
        self.at = at
    }
}

/// A display's picture read as a coarse grid: one number per cell, the sum of the brightness of
/// a lattice of pixels inside it. Two frames are compared cell by cell, so "the screen changed"
/// is a fact about the pictures, never something the system said (SECOND_RUN_PLAN A1).
public struct ScreenGrid: Sendable, Equatable {
    public static let columns = 96
    public static let rows = 60
    /// Pixels read in each cell, along each side.
    public static let lattice = 8

    /// The display, in global points.
    public var frame: CGRect
    public var cells: [UInt16]

    public init(frame: CGRect, cells: [UInt16]) {
        self.frame = frame
        self.cells = cells
    }

    /// Reads a grid from a BGRA picture of the display.
    public static func sample(bgra p: UnsafePointer<UInt8>, width w: Int, height h: Int, bytesPerRow row: Int, frame: CGRect) -> ScreenGrid {
        var cells = [UInt16](repeating: 0, count: columns * rows)
        guard w >= columns * 2, h >= rows * 2 else { return ScreenGrid(frame: frame, cells: cells) }
        let n = lattice
        for gy in 0..<rows {
            let y0 = gy * h / rows, y1 = (gy + 1) * h / rows
            for gx in 0..<columns {
                let x0 = gx * w / columns, x1 = (gx + 1) * w / columns
                var sum = 0
                for j in 0..<n {
                    let y = min(h - 1, y0 + ((2 * j + 1) * (y1 - y0)) / (2 * n))
                    let line = y * row
                    for i in 0..<n {
                        let x = min(w - 1, x0 + ((2 * i + 1) * (x1 - x0)) / (2 * n))
                        let o = line + x * 4
                        sum += (Int(p[o]) + 2 * Int(p[o + 1]) + Int(p[o + 2])) >> 2
                    }
                }
                cells[gy * columns + gx] = UInt16(truncatingIfNeeded: sum)
            }
        }
        return ScreenGrid(frame: frame, cells: cells)
    }

    /// The cell's area, in global points.
    public func rect(column: Int, row: Int) -> CGRect {
        let cw = frame.width / CGFloat(Self.columns), ch = frame.height / CGFloat(Self.rows)
        return CGRect(x: frame.minX + CGFloat(column) * cw, y: frame.minY + CGFloat(row) * ch, width: cw, height: ch)
    }
}

/// The one rule for "the screen changed" (SECOND_RUN_PLAN A1): the picture of one frame differs
/// from the picture of the frame before it. Where it differs is found by the comparison itself.
/// Waits for stillness, look-again, the freshness of a look, typed-box ownership and "a change
/// the element list does not explain" all read the regions this gives.
public enum ScreenChange {
    /// Two cells differ when their sums differ by more than this: one brightness level per pixel
    /// read, so the capture's own rounding is not a change.
    public static let cellTolerance = ScreenGrid.lattice * ScreenGrid.lattice

    /// The regions (global points) where `b` differs from `a`: the boxes of each group of
    /// touching cells that differ. `ignoring`: areas left out of the comparison (the pointer as
    /// it is drawn now and was drawn before, Fasty's own windows).
    public static func regions(from a: ScreenGrid, to b: ScreenGrid, ignoring: [CGRect] = []) -> [CGRect] {
        let cols = ScreenGrid.columns, rows = ScreenGrid.rows
        guard a.cells.count == cols * rows, b.cells.count == cols * rows, a.frame == b.frame, a.frame.width > 0, a.frame.height > 0 else { return [] }
        var differs = [Bool](repeating: false, count: cols * rows)
        var any = false
        for i in 0..<(cols * rows) where abs(Int(a.cells[i]) - Int(b.cells[i])) > cellTolerance {
            differs[i] = true
            any = true
        }
        guard any else { return [] }
        let cw = b.frame.width / CGFloat(cols), ch = b.frame.height / CGFloat(rows)
        for r in ignoring {
            let local = r.intersection(b.frame)
            guard !local.isNull, local.width > 0, local.height > 0 else { continue }
            let c0 = max(0, Int((local.minX - b.frame.minX) / cw)), c1 = min(cols - 1, Int((local.maxX - b.frame.minX - 0.01) / cw))
            let r0 = max(0, Int((local.minY - b.frame.minY) / ch)), r1 = min(rows - 1, Int((local.maxY - b.frame.minY - 0.01) / ch))
            guard c0 <= c1, r0 <= r1 else { continue }
            for y in r0...r1 { for x in c0...c1 { differs[y * cols + x] = false } }
        }
        // Groups of touching cells, each as one box.
        var out: [CGRect] = []
        var stack: [Int] = []
        for start in 0..<(cols * rows) where differs[start] {
            differs[start] = false
            stack.append(start)
            var x0 = start % cols, x1 = x0, y0 = start / cols, y1 = y0
            while let i = stack.popLast() {
                let x = i % cols, y = i / cols
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                if x > 0, differs[i - 1] { differs[i - 1] = false; stack.append(i - 1) }
                if x < cols - 1, differs[i + 1] { differs[i + 1] = false; stack.append(i + 1) }
                if y > 0, differs[i - cols] { differs[i - cols] = false; stack.append(i - cols) }
                if y < rows - 1, differs[i + cols] { differs[i + cols] = false; stack.append(i + cols) }
            }
            out.append(CGRect(x: b.frame.minX + CGFloat(x0) * cw, y: b.frame.minY + CGFloat(y0) * ch,
                              width: CGFloat(x1 - x0 + 1) * cw, height: CGFloat(y1 - y0 + 1) * ch))
        }
        // A frame in very many pieces is kept as its largest ones and one box for the rest.
        if out.count > maxRegions {
            out.sort { $0.width * $0.height > $1.width * $1.height }
            let rest = out[maxRegions...].reduce(out[maxRegions]) { $0.union($1) }
            out = Array(out[..<maxRegions]) + [rest]
        }
        return out
    }

    public static let maxRegions = 24

    /// Where the pointer is drawn around its position: left out of every comparison, since the
    /// pointer moving is not a change of what the screen shows.
    public static func pointerBox(_ p: CGPoint) -> CGRect {
        CGRect(x: p.x - 24, y: p.y - 24, width: 64, height: 72)
    }

    /// A region this small (points) on each side is a text cursor blinking, a spinner or one
    /// typed letter. It is a change (it is in the signal), but it does not keep a window from
    /// being still: a wait for stillness counts only what is larger.
    public static let smallSide: CGFloat = 48

    public static func isSmall(_ r: CGRect) -> Bool { r.width <= smallSide && r.height <= smallSide }

    /// Whether any of these regions keeps `area` from being still (nil: anywhere on screen).
    public static func disturbs(_ regions: [CGRect], area: CGRect?) -> Bool {
        regions.contains { r in !isSmall(r) && (area.map { $0.intersects(r) } ?? true) }
    }
}

/// The picture of a part of the screen as it was at one moment, kept coarsely (one number per
/// 4-point block of a lattice fixed to the screen): what a place looked like at a look, to compare with what it looks like when
/// Fasty is about to press there (SECOND_RUN_PLAN A3).
public struct PictureSnapshot: Sendable, Equatable {
    /// Points along each side of one block.
    public static let block: CGFloat = 4
    /// The side of the patch compared around a point, in points.
    public static let patchSide: CGFloat = 48
    /// Two blocks differ when their brightness differs by more than this.
    public static let blockTolerance = 14
    /// A patch is the same place while no more than this share of its blocks differ: a text
    /// cursor inside it is not another thing.
    public static let sameShare = 0.05

    /// The part of the screen it shows, in global points.
    public var region: CGRect
    public var columns: Int
    public var rows: Int
    public var luma: [UInt8]
    /// Where the pointer was when it was taken: the pointer is drawn in the picture, and is
    /// not part of the place.
    public var pointer: CGPoint?

    public init(region: CGRect, columns: Int, rows: Int, luma: [UInt8], pointer: CGPoint? = nil) {
        self.region = region
        self.columns = columns
        self.rows = rows
        self.luma = luma
        self.pointer = pointer
    }

    /// Reads `region` (global points) from a BGRA picture of the display `displayFrame`.
    public static func sample(bgra p: UnsafePointer<UInt8>, width w: Int, height h: Int, bytesPerRow row: Int,
                              displayFrame: CGRect, region: CGRect, pointer: CGPoint?) -> PictureSnapshot? {
        let cut = region.intersection(displayFrame)
        guard !cut.isNull, displayFrame.width > 0, displayFrame.height > 0 else { return nil }
        // The blocks lie on one lattice of the whole screen (multiples of `block` in global
        // points), whatever part was asked for: two pictures of overlapping parts then hold the
        // same blocks, and the same screen gives the same numbers. Blocks cut by the part's
        // edge are left out.
        let x0 = (cut.minX / block).rounded(.up) * block, y0 = (cut.minY / block).rounded(.up) * block
        let x1 = (cut.maxX / block).rounded(.down) * block, y1 = (cut.maxY / block).rounded(.down) * block
        guard x1 - x0 >= block, y1 - y0 >= block else { return nil }
        let r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        let cols = Int((r.width / block).rounded()), rws = Int((r.height / block).rounded())
        guard cols > 0, rws > 0 else { return nil }
        let sx = CGFloat(w) / displayFrame.width, sy = CGFloat(h) / displayFrame.height
        var luma = [UInt8](repeating: 0, count: cols * rws)
        for by in 0..<rws {
            let py0 = (r.minY - displayFrame.minY + CGFloat(by) * block) * sy
            for bx in 0..<cols {
                let px0 = (r.minX - displayFrame.minX + CGFloat(bx) * block) * sx
                var sum = 0
                // A 4 by 4 lattice inside the block.
                for j in 0..<4 {
                    let y = min(h - 1, max(0, Int(py0 + (CGFloat(j) + 0.5) * block * sy / 4)))
                    for i in 0..<4 {
                        let x = min(w - 1, max(0, Int(px0 + (CGFloat(i) + 0.5) * block * sx / 4)))
                        let o = y * row + x * 4
                        sum += (Int(p[o]) + 2 * Int(p[o + 1]) + Int(p[o + 2])) >> 2
                    }
                }
                luma[by * cols + bx] = UInt8(sum >> 4)
            }
        }
        return PictureSnapshot(region: CGRect(x: r.minX, y: r.minY, width: CGFloat(cols) * block, height: CGFloat(rws) * block),
                               columns: cols, rows: rws, luma: luma, pointer: pointer)
    }

    /// The brightness of the block at a global point; nil outside the picture.
    func value(at p: CGPoint) -> UInt8? {
        guard region.contains(p) else { return nil }
        let x = min(columns - 1, Int((p.x - region.minX) / Self.block)), y = min(rows - 1, Int((p.y - region.minY) / Self.block))
        return luma[y * columns + x]
    }

    /// The share of this place's blocks that look different in `now`, the pointer left out. Nil
    /// when the two hold too little of the same place to tell.
    public func changedShare(in now: PictureSnapshot) -> Double? {
        let pointers = [pointer, now.pointer].compactMap { $0 }.map(ScreenChange.pointerBox)
        var compared = 0, different = 0
        for y in 0..<rows {
            for x in 0..<columns {
                let q = CGPoint(x: region.minX + (CGFloat(x) + 0.5) * Self.block, y: region.minY + (CGFloat(y) + 0.5) * Self.block)
                guard !pointers.contains(where: { $0.contains(q) }), let b = now.value(at: q) else { continue }
                compared += 1
                if abs(Int(luma[y * columns + x]) - Int(b)) > Self.blockTolerance { different += 1 }
            }
        }
        guard compared * 3 >= rows * columns, compared > 0 else { return nil }
        return Double(different) / Double(compared)
    }

    /// Whether the place around `p` looks different in `now` from how it looks here. Nil when
    /// either picture does not show enough of the place to tell. The pointer, where it is drawn
    /// in either picture, is left out.
    public func differs(from now: PictureSnapshot, around p: CGPoint) -> Bool? {
        let half = Self.patchSide / 2
        let pointers = [pointer, now.pointer].compactMap { $0 }.map(ScreenChange.pointerBox)
        var compared = 0, different = 0
        var y = p.y - half + Self.block / 2
        while y < p.y + half {
            var x = p.x - half + Self.block / 2
            while x < p.x + half {
                let q = CGPoint(x: x, y: y)
                if !pointers.contains(where: { $0.contains(q) }), let a = value(at: q), let b = now.value(at: q) {
                    compared += 1
                    if abs(Int(a) - Int(b)) > Self.blockTolerance { different += 1 }
                }
                x += Self.block
            }
            y += Self.block
        }
        let whole = Int((Self.patchSide / Self.block) * (Self.patchSide / Self.block))
        // Less than a third of the place in both pictures: nothing to say.
        guard compared * 3 >= whole else { return nil }
        return Double(different) > Self.sameShare * Double(compared)
    }
}

/// What one captured frame said, for `fasty-bench screen-signal`: the system's own changed
/// rectangles beside what the comparison of the pictures found.
public struct FrameSignal: Sendable {
    public var sequence: Int
    public var at: MonoInstant
    /// The system's changed rectangles, in global points (nil: the frame carried none).
    public var systemRects: [CGRect]?
    /// The regions the comparison of this frame with the one before it found.
    public var changed: [CGRect]
    /// Whether any cell of the grid differs, the pointer's and Fasty's own windows' included.
    public var gridDiffers: Bool
    /// Whether any pixel differs from the frame before (nil: not compared; it is only for the
    /// bench, since it reads every pixel).
    public var pixelsDiffer: Bool?
    public var pointer: CGPoint?

    public init(sequence: Int, at: MonoInstant, systemRects: [CGRect]?, changed: [CGRect], gridDiffers: Bool, pixelsDiffer: Bool?, pointer: CGPoint?) {
        self.sequence = sequence
        self.at = at
        self.systemRects = systemRects
        self.changed = changed
        self.gridDiffers = gridDiffers
        self.pixelsDiffer = pixelsDiffer
        self.pointer = pointer
    }
}
