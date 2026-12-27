import CoreGraphics
import Foundation

/// Strokes as a hand draws them (VISUAL_PLAN 3.4). The method is that of Rough.js by Preet Shihn
/// (MIT licence, see THIRD_PARTY_NOTICES.md): the ends of a line are a little off, it bows in the
/// middle, and a ring is not quite round and passes its beginning. Written new in Swift. The same
/// mark always gives the same stroke: its chance comes from its name, and not from its place.
enum StageSketch {
    /// A small, even source of chance (SplitMix64) begun from a name.
    private struct Chance {
        var state: UInt64
        init(_ name: String) { state = name.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 } }
        /// From -1 to 1.
        mutating func next() -> CGFloat {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return CGFloat((z ^ (z >> 31)) >> 11) / CGFloat(1 << 52) - 1
        }
    }

    /// How far off a stroke of this length may be: a long one is drawn steadier for its length.
    private static func off(_ length: CGFloat) -> CGFloat { min(2.2, 0.6 + length * 0.012) }

    /// A way through `points`: each long piece bows a little, and its corners are a little off.
    static func path(_ points: [CGPoint], seed: String, closed: Bool = false) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var chance = Chance(seed)
        var ends = points
        if closed { ends.append(points[0]) }
        var out: [CGPoint] = []
        for (a, b) in zip(ends, ends.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            // The short pieces of a round corner are left as they are.
            guard length > 14 else {
                if out.isEmpty { out.append(a) }
                out.append(b)
                continue
            }
            let o = off(length)
            let across = CGPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
            let bow = chance.next() * min(7, length * 0.022), wave = chance.next() * o * 0.7
            // Its true ends are kept where another piece or a head joins them.
            let from = out.last ?? CGPoint(x: a.x + chance.next() * o, y: a.y + chance.next() * o)
            if out.isEmpty { out.append(from) }
            let n = max(6, Int(length / 9))
            for i in 1...n {
                let t = CGFloat(i) / CGFloat(n)
                let side = bow * 4 * t * (1 - t) + wave * sin(t * 2 * .pi)
                out.append(CGPoint(x: from.x + (b.x - from.x) * t + across.x * side, y: from.y + (b.y - from.y) * t + across.y * side))
            }
        }
        return out
    }

    /// A ring round `r`, begun at the upper left, that passes its beginning.
    static func ring(_ r: CGRect, seed: String) -> [CGPoint] {
        var chance = Chance(seed)
        let o = off(max(r.width, r.height)) * 1.5
        let a = (chance.next(), chance.next(), chance.next()), n = 80
        let past = 0.35 + 0.12 * chance.next(), begin = -2.5 + 0.2 * chance.next()
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n), angle = begin + t * (2 * .pi + past)
            // It opens slowly, so the end lies beside the beginning and not on it.
            let grow = o * (a.0 * sin(angle) + 0.5 * a.1 * cos(2 * angle)) + (t - 0.5) * (4 + a.2)
            return CGPoint(x: r.midX + (r.width / 2 + grow) * cos(angle), y: r.midY + (r.height / 2 + grow) * sin(angle))
        }
    }

    /// The stripe of a marker pen over one line of words.
    static func marker(_ r: CGRect, seed: String) -> CGPath {
        var chance = Chance(seed)
        let path = CGMutablePath()
        func y(_ y: CGFloat) -> CGFloat { y + chance.next() * min(1.8, r.height * 0.08) }
        path.move(to: CGPoint(x: r.minX - 2, y: y(r.minY)))
        path.addQuadCurve(to: CGPoint(x: r.maxX + 3, y: y(r.minY)), control: CGPoint(x: r.midX, y: y(r.minY)))
        path.addLine(to: CGPoint(x: r.maxX + 1, y: y(r.maxY)))
        path.addQuadCurve(to: CGPoint(x: r.minX - 3, y: y(r.maxY)), control: CGPoint(x: r.midX, y: y(r.maxY)))
        path.closeSubpath()
        return path
    }
}
