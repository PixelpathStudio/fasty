import CoreGraphics
import FastyPlatform
import Foundation

/// How the stage moves (STAGE_PLAN 3.2): the shade comes and lifts, strokes are drawn, the
/// opening slides to the next part, and what is marked is followed without a delay. Pure: it is
/// told the time, so it is tested without drawing.
struct StageMotion {
    static let shadeIn = 0.2, shadeOut = 0.08, slide = 0.3, stroke = 0.4, words = 0.2, leave = 0.15
    /// Between the marks of one beat.
    static let stagger = 0.12, longestWait = 0.9

    struct Drawn: Equatable {
        var mark: StageMark
        /// How far it is drawn, 0…1.
        var progress: Double
        var opacity: Double
        /// Where it is now, against its own place.
        var frame: CGRect
    }

    private struct Item {
        var mark: StageMark
        var began: Double
        var drawing: Double
        /// It slides here from there, since when.
        var from: CGRect?
        var slid = 0.0
        var leaving: Double?
    }

    private(set) var display: CGRect = .null
    private var items: [String: Item] = [:]
    private var step = 0
    private var shadeFrom = 0.0, shadeTo = 0.0, shadeAt = -10.0, shadeTakes = shadeIn
    /// Reduce Motion: everything is there at once.
    var still = false

    static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return 1 - pow(1 - t, 3)
    }

    func shade(at t: Double) -> Double { shadeFrom + (shadeTo - shadeFrom) * min(1, max(0, (t - shadeAt) / shadeTakes)) }

    private func frame(_ i: Item, at t: Double) -> CGRect {
        guard let from = i.from else { return i.mark.frame }
        let k = Self.ease((t - i.slid) / Self.slide), to = i.mark.frame
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        return CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY), width: mix(from.width, to.width), height: mix(from.height, to.height))
    }

    mutating func show(_ view: StageView?, at t: Double) {
        if let view, view.display != display {
            // Another display: nothing slides from one to the other.
            items = [:]
            shadeFrom = 0
            shadeTo = 0
            display = view.display
        }
        let dark = Double(view?.depth ?? 0)
        if dark != shadeTo {
            shadeFrom = shade(at: t)
            shadeTo = dark
            shadeAt = t
            shadeTakes = still ? 0.001 : dark > shadeFrom ? Self.shadeIn : Self.shadeOut
        }
        // The same step with marks elsewhere: what they are on moved, and they are there at once.
        let follows = view?.step == step
        step = view?.step ?? 0
        let marks = view?.marks ?? [], ids = Set(marks.map(\.id))
        for (id, i) in items where !ids.contains(id) && i.leaving == nil {
            if still { items[id] = nil } else { items[id]?.leaving = t }
        }
        for m in marks {
            if var i = items[m.id], i.leaving == nil {
                if i.mark.frame != m.frame {
                    i.from = follows || still ? nil : frame(i, at: t)
                    i.slid = t
                }
                i.mark = m
                items[m.id] = i
            } else {
                var takes = Self.words
                if m.shape.isStroke { takes = Self.stroke }
                let wait = min(Self.longestWait, Double(m.order) * Self.stagger)
                items[m.id] = still || follows ? Item(mark: m, began: t - 10, drawing: takes) : Item(mark: m, began: t + wait, drawing: takes)
            }
        }
    }

    /// What is on the stage at `t`, in drawing order.
    mutating func drawn(at t: Double) -> [Drawn] {
        items = items.filter { $0.value.leaving.map { t - $0 < Self.leave } ?? true }
        return items.values.sorted { ($0.mark.layer, $0.mark.order, $0.mark.id) < ($1.mark.layer, $1.mark.order, $1.mark.id) }.map { i in
            Drawn(mark: i.mark, progress: Self.ease((t - i.began) / i.drawing),
                  opacity: i.leaving.map { max(0, 1 - (t - $0) / Self.leave) } ?? 1, frame: frame(i, at: t))
        }
    }

    /// Nothing moves any more.
    func settled(at t: Double) -> Bool {
        t - shadeAt >= shadeTakes && items.values.allSatisfy { i in
            i.leaving == nil && t - i.began >= i.drawing && (i.from == nil || t - i.slid >= Self.slide)
        }
    }

    var isEmpty: Bool { items.isEmpty && shadeTo == 0 }
}
