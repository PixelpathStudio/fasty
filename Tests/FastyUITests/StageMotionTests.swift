import CoreGraphics
import FastyPlatform
@testable import FastyUI
import Testing

@Suite("The stage's movement")
struct StageMotionTests {
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func view(_ x: CGFloat, step: Int, shade: Bool = true, ring: Bool = false) -> StageView {
        var marks = [StageMark(id: "o0", shape: .opening(CGRect(x: x, y: 100, width: 200, height: 80)))]
        if ring { marks.append(StageMark(id: "r", shape: .ring(CGRect(x: x + 20, y: 120, width: 60, height: 30)), order: 1)) }
        return StageView(display: display, shade: shade, marks: marks, step: step)
    }

    @Test("The shade comes in 0.2 s and is gone within 0.1 s of being lifted")
    func shade() {
        var m = StageMotion()
        m.show(view(100, step: 1), at: 0)
        #expect(m.shade(at: 0) == 0 && abs(m.shade(at: 0.1) - StageInk.shade / 2) < 0.01 && m.shade(at: 0.2) == StageInk.shade)
        m.show(view(100, step: 2, shade: false), at: 1)
        #expect(m.shade(at: 1.1) == 0)
        // Lifted half way in, it goes from where it was.
        var n = StageMotion()
        n.show(view(100, step: 1), at: 0)
        n.show(view(100, step: 2, shade: false), at: 0.1)
        #expect(n.shade(at: 0.1) <= 0.51 && n.shade(at: 0.1) > 0.4)
    }

    @Test("The opening slides to the next part, and follows what it is on without a delay")
    func slides() {
        var m = StageMotion()
        m.show(view(100, step: 1), at: 0)
        m.show(view(500, step: 2), at: 1)
        let half = m.drawn(at: 1.1)[0].frame.minX
        #expect(half > 100 && half < 500 && m.drawn(at: 1.3)[0].frame.minX == 500)
        #expect(!m.settled(at: 1.1) && m.settled(at: 1.31))
        // The page scrolled: the same step, another place.
        m.show(view(530, step: 2), at: 2)
        #expect(m.drawn(at: 2)[0].frame.minX == 530)
    }

    @Test("A stroke draws itself in its turn; one that comes back into view is whole at once; one that goes fades")
    func strokes() {
        var m = StageMotion()
        m.show(view(100, step: 1, ring: true), at: 0)
        func ring(_ t: Double) -> StageMotion.Drawn? { m.drawn(at: t).first { $0.mark.id == "r" } }
        #expect(ring(0.05)?.progress == 0)
        #expect((ring(0.3)?.progress ?? 0) > 0 && (ring(0.3)?.progress ?? 1) < 1)
        #expect(ring(0.6)?.progress == 1)
        m.show(view(100, step: 1), at: 1)
        #expect((ring(1.05)?.opacity ?? 0) < 1)
        #expect(ring(1.2) == nil)
        m.show(view(100, step: 1, ring: true), at: 2)
        #expect(ring(2)?.progress == 1)
    }

    @Test("With Reduce Motion everything is there at once")
    func still() {
        var m = StageMotion()
        m.still = true
        m.show(view(100, step: 1, ring: true), at: 0)
        #expect(m.drawn(at: 0).allSatisfy { $0.progress == 1 } && m.shade(at: 0.01) == StageInk.shade)
        m.show(view(500, step: 2, ring: true), at: 1)
        #expect(m.drawn(at: 1)[0].frame.minX == 500)
        m.show(nil, at: 2)
        #expect(m.drawn(at: 2).isEmpty && m.isEmpty)
    }

    @Test("Another display starts afresh")
    func display2() {
        var m = StageMotion()
        m.show(view(100, step: 1), at: 0)
        m.show(StageView(display: CGRect(x: 1440, y: 0, width: 1920, height: 1080), shade: true, marks: [StageMark(id: "o0", shape: .opening(CGRect(x: 1500, y: 100, width: 200, height: 80)))], step: 2), at: 1)
        #expect(m.shade(at: 1) == 0 && m.drawn(at: 1)[0].frame.minX == 1500)
    }
}
