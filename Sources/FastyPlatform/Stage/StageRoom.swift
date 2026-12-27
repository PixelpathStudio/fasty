import CoreGraphics

/// Where a window shows something and where it is empty, read from its picture: words beside what
/// is explained go where nothing is covered, on any page and in any app.
public struct StageRoom: Sendable, Equatable {
    /// The side of one tile, in points.
    static let tile: CGFloat = 12
    /// A tile whose brightness differs by more than this inside, or from the ones beside it,
    /// shows something.
    static let tolerance = 18

    public let region: CGRect
    private let columns: Int, rows: Int
    /// How many tiles show something, up to and left of each: any part is four look-ups.
    private let sums: [Int32]

    public init?(_ p: PictureSnapshot) {
        let n = Int(Self.tile / PictureSnapshot.block)
        let columns = p.columns / n, rows = p.rows / n
        guard columns > 0, rows > 0, p.luma.count >= p.columns * p.rows else { return nil }
        var sums = [Int32](repeating: 0, count: (columns + 1) * (rows + 1))
        for y in 0..<rows {
            var line: Int32 = 0
            for x in 0..<columns {
                var low = UInt8.max, high = UInt8.min
                // One block over its edge as well: a line between two tiles is seen by both.
                for j in max(0, y * n - 1)...min(p.rows - 1, (y + 1) * n) {
                    for i in max(0, x * n - 1)...min(p.columns - 1, (x + 1) * n) {
                        let v = p.luma[j * p.columns + i]
                        low = min(low, v)
                        high = max(high, v)
                    }
                }
                if Int(high) - Int(low) > Self.tolerance { line += 1 }
                sums[(y + 1) * (columns + 1) + x + 1] = sums[y * (columns + 1) + x + 1] + line
            }
        }
        region = CGRect(x: p.region.minX, y: p.region.minY, width: CGFloat(columns) * Self.tile, height: CGFloat(rows) * Self.tile)
        (self.columns, self.rows, self.sums) = (columns, rows, sums)
    }

    /// How much of `r` lies on something that shows, in square points.
    public func covered(by r: CGRect) -> CGFloat {
        let c = r.intersection(region)
        guard !c.isNull, c.width > 0, c.height > 0 else { return 0 }
        func at(_ v: CGFloat, _ most: Int, _ up: Bool) -> Int { max(0, min(most, Int((v / Self.tile).rounded(up ? .up : .down)))) }
        let x0 = at(c.minX - region.minX, columns, false), x1 = at(c.maxX - region.minX, columns, true)
        let y0 = at(c.minY - region.minY, rows, false), y1 = at(c.maxY - region.minY, rows, true)
        func sum(_ x: Int, _ y: Int) -> Int32 { sums[y * (columns + 1) + x] }
        return CGFloat(sum(x1, y1) - sum(x0, y1) - sum(x1, y0) + sum(x0, y0)) * Self.tile * Self.tile
    }
}
