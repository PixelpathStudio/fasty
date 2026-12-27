import CoreGraphics
@testable import FastyCore
import FastyPlatform
import Foundation
import Testing

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let usable = CGRect(x: 0, y: 25, width: 1440, height: 805)
private let main = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)

@Suite("The stage's commands")
struct StageCommandTests {
    func one(_ line: String) -> Verb? { if case .command(let v) = FCLLineParser.parse(line) { v } else { nil } }

    @Test("Each command reads as it is written")
    func reads() {
        #expect(one("spot e12 e15 \"both\"") == .stage(.spot([.screen(.element(ElementID(12))), .screen(.element(ElementID(15)))], "both")))
        #expect(one("circle e3") == .stage(.mark(.circle, .screen(.element(ElementID(3))), nil)))
        #expect(one("box Phone \"asks\"") == .stage(.mark(.box, .node("Phone"), "asks")))
        #expect(one("underline 40,50 \"here\"") == .stage(.mark(.underline, .screen(.point(CGPoint(x: 40, y: 50), expectedLabel: nil)), "here")))
        #expect(one("arrow e3 Phone \"to\"") == .stage(.arrow(.screen(.element(ElementID(3))), .node("Phone"), "to")))
        #expect(one("pen 1,2 3,4 5,6") == .stage(.pen([CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4), CGPoint(x: 5, y: 6)])))
        #expect(one("node A \"The phone\" in \"at home\"") == .stage(.node(.init(name: "A", text: "The phone", place: "at home"))))
        #expect(one("link A B") == .stage(.link(.init(from: "A", to: "B"))))
        #expect(one("beat \"It starts here.\"") == .stage(.beat("It starts here.")))
        #expect(one("clear") == .stage(.clear))
    }

    @Test("What is missing is said; the old forms are gone", arguments: ["spot", "arrow e3", "label e3 \"text\"", "node A", "link A", "link A A", "beat", "beat \"\"", "pen 1,2"])
    func refuses(_ line: String) { #expect(one(line) == nil) }

    @Test("They touch nothing, and name the elements they are on")
    func harmless() {
        let v = Verb.stage(.arrow(.screen(.element(ElementID(3))), .node("A"), nil))
        #expect(v.isReadOnly && v.elementTargets == [ElementID(3)] && !v.endsBatch)
    }
}

@Suite("The beats of an explanation")
struct StageBeatTests {
    let a = UUID(), b = UUID()

    func written(_ lines: [String], task: UUID, into s: inout Stage) {
        for (i, l) in lines.enumerated() {
            s.add(.node(.init(name: "N\(i)", text: "part \(i)", place: nil)), task: task, display: screen, usable: usable)
            s.close(l, task: task, display: screen, usable: usable)
        }
    }

    /// Runs `s` for `seconds` and returns the lines that came, with when.
    @discardableResult
    func play(_ s: inout Stage, _ seconds: Double, writing: Bool = false, quiet: Double = .infinity) -> [(Double, String)] {
        var out: [(Double, String)] = []
        for i in 0..<Int((seconds / 0.05).rounded()) { if let x = s.advance(0.05, writing: { _ in writing }, quiet: quiet) { out.append((Double(i) * 0.05, x)) } }
        return out
    }

    func lines(_ x: [(Double, String)]) -> [String] { x.map(\.1) }

    @Test("A beat waits for the line before it: the time to read it and the words drawn with it, 12 s at most")
    func order() {
        #expect(abs(Stage.readingSeconds("one two three four") - 2.5) < 0.001 && Stage.readingSeconds(String(repeating: "w ", count: 90)) == 12)
        var s = Stage()
        written(["one two three four", "second"], task: a, into: &s)
        #expect(s.view(displays: [main], own: [])?.marks.contains { $0.id == "n:N1" } == false)
        let first = play(&s, 2.9)
        #expect(lines(first) == ["one two three four"] && first[0].0 == 0)
        #expect(s.shown?.now == 0)
        #expect(lines(play(&s, 0.3)) == ["second"])
        #expect(s.view(displays: [main], own: [])?.marks.contains { $0.id == "n:N1" } == true)
    }

    @Test("A wait said over an explanation that is then stopped does not hold the next one")
    func aWaitEndsWithIt() {
        var s = Stage()
        written(["old"], task: a, into: &s)
        _ = play(&s, 10)
        #expect(s.part(a)?.asleep == true)
        let b = UUID()
        written(["one"], task: b, into: &s)
        s.held = true
        s.remove(b)
        #expect(!s.held)
    }

    @Test("Marks with no line yet hold another task's explanation back no longer than a rest, and come back with the next mark")
    func anOpenBeatGivesWay() {
        var s = Stage()
        let b = UUID()
        s.add(.node(.init(name: "A", text: "first", place: nil)), task: a, display: screen, usable: usable)
        written(["from b"], task: b, into: &s)
        #expect(lines(play(&s, Stage.restSeconds + 1, writing: true)) == ["from b"])
        #expect(s.shown?.task == b && s.finished(a))
        s.add(.node(.init(name: "B", text: "second", place: nil)), task: a, display: screen, usable: usable)
        #expect(s.shown?.task == b)
        _ = play(&s, 20)
        #expect(s.part(a)?.names == ["A", "B"])
    }

    @Test("Closing what shows closes that one: another task's, not seen yet, comes; a paused task's gives way")
    func closedOneByOne() {
        var s = Stage()
        let b = UUID()
        written(["one"], task: a, into: &s)
        written(["two"], task: b, into: &s)
        #expect(!s.giveWay(to: { _ in false }) && s.shown?.task == a)
        #expect(s.giveWay(to: { $0 == b }) && s.shown?.task == b)
        s.dismiss()
        #expect(s.shown?.task == a && s.part(b)?.dismissed == true)
        s.held = true
        s.welcome(b)
        #expect(s.held)
        s.welcome(a)
        #expect(!s.held)
    }

    @Test("Marks show as they are written; the stage stays while the task writes, and leaves after the last line")
    func openBeat() {
        var s = Stage()
        s.add(.node(.init(name: "A", text: "first", place: nil)), task: a, display: screen, usable: usable)
        #expect(s.view(displays: [main], own: [])?.marks.contains { $0.id == "n:A" } == true)
        #expect(play(&s, 8, writing: true).isEmpty && s.shown != nil)
        s.close("line", task: a, display: screen, usable: usable)
        #expect(lines(play(&s, 20, writing: true)) == ["line"] && s.shown != nil)
        // It is written to its end.
        let end = play(&s, 8)
        #expect(s.shown == nil && end.isEmpty && s.finished(a))
        // A question brings the same drawing back with a new beat.
        s.add(.node(.init(name: "B", text: "more", place: nil)), task: a, display: screen, usable: usable)
        s.close("the answer", task: a, display: screen, usable: usable)
        #expect(lines(play(&s, 1)) == ["the answer"])
        let ids = Set(s.view(displays: [main], own: [])?.marks.map(\.id) ?? [])
        #expect(ids.isSuperset(of: ["n:A", "n:B"]))
    }

    @Test("Go back and again tell a beat once more; the ones after it follow")
    func back() {
        var s = Stage()
        written(["one", "two", "three"], task: a, into: &s)
        play(&s, 2.5)
        #expect(s.shown?.now == 1)
        s.held = true
        s.back()
        #expect(!s.held && lines(play(&s, 2.5)) == ["one", "two"])
        s.again()
        #expect(lines(play(&s, 0.1)) == ["two"])
    }

    @Test("Another task's explanation waits for the one that shows; `clear` starts an empty scene")
    func turns() {
        var s = Stage()
        written(["one"], task: a, into: &s)
        written(["other"], task: b, into: &s)
        #expect(s.shown?.task == a)
        let l = play(&s, 4.5)
        #expect(lines(l) == ["one", "other"] && s.shown?.task == b)
        s.clear(b)
        #expect(s.part(b)?.names.isEmpty == true)
        s.add(.node(.init(name: "Z", text: "z", place: nil)), task: b, display: screen, usable: usable)
        s.close("fresh", task: b, display: screen, usable: usable)
        play(&s, 2.5)
        let ids = s.view(displays: [main], own: [])?.marks.map(\.id) ?? []
        #expect(ids.contains("n:Z") && !ids.contains("n:N0"))
    }

    @Test("What was not told is taken back when the owner speaks; closed, nothing shows until they do")
    func cutAndClosed() {
        var s = Stage()
        written(["one", "two", "three"], task: a, into: &s)
        play(&s, 0.1)
        #expect(s.cut(a) == ["two", "three"] && s.part(a)?.told == ["one"])
        s.dismiss()
        #expect(s.shown == nil && s.finished(a))
        s.welcome(a)
        written(["again"], task: a, into: &s)
        #expect(s.shown?.beats.count == 1)
    }

    @Test("A lifted shade comes back only at a later beat, and only when the owner has been quiet for 3 s")
    func lifted() {
        var s = Stage()
        written(["one", "two", "three"], task: a, into: &s)
        play(&s, 0.1)
        #expect(s.view(displays: [main], own: [])?.shade == true)
        #expect(s.lift() && !s.lift())
        #expect(s.view(displays: [main], own: [])?.shade == false)
        play(&s, 2.3, quiet: 1)
        #expect(s.shown?.now == 1 && s.view(displays: [main], own: [])?.shade == false)
        play(&s, 2.3, quiet: 4)
        #expect(s.shown?.now == 2 && s.view(displays: [main], own: [])?.shade == true)
    }
}

@Suite("Where things go on the stage")
struct StagePlacingTests {
    let task = UUID()

    func overlap(_ a: CGRect, _ b: CGRect) -> Bool { let c = a.insetBy(dx: 0.5, dy: 0.5).intersection(b.insetBy(dx: 0.5, dy: 0.5)); return !c.isNull && c.width > 0 && c.height > 0 }

    func explain(_ frames: [CGRect], words: String, line: String, on d: DisplayInfo = main) -> StageView? {
        var s = Stage()
        for f in frames {
            let n = s.newPin()
            s.add(.spot([.pin(n)], nil), pins: [n: StagePin(frame: f)], task: task, display: d.frame, usable: d.usable)
            s.add(.mark(.circle, .pin(n), words), task: task, display: d.frame, usable: d.usable)
        }
        s.close(line, task: task, display: d.frame, usable: d.usable)
        return s.view(displays: [d], own: [CGRect(x: d.frame.minX + 560, y: d.frame.minY, width: 320, height: 60)])
    }

    @Test("No words lie on what is explained, on each other or off the screen, wherever it is", arguments: [
        CGRect(x: 0, y: 30, width: 120, height: 40), CGRect(x: 1300, y: 780, width: 130, height: 40), CGRect(x: 400, y: 760, width: 600, height: 60),
        CGRect(x: 0, y: 25, width: 500, height: 800), CGRect(x: 700, y: 25, width: 740, height: 800), CGRect(x: 300, y: 300, width: 30, height: 18),
    ])
    func words(_ f: CGRect) throws {
        let line = "This is the part that decides what happens next, so everything after it depends on what you choose here."
        let v = try #require(explain([f, CGRect(x: 200, y: 200, width: 90, height: 24)], words: "the first choice", line: line))
        // One part inside the other is left clear with it.
        #expect(v.shade && v.openings.count == (f.contains(CGRect(x: 200, y: 200, width: 90, height: 24)) ? 1 : 2))
        let texts = v.marks.compactMap { m -> CGRect? in switch m.shape { case .words(let r, _), .caption(let r, _): r; default: nil } }
        #expect(texts.count == 3)
        for (i, t) in texts.enumerated() {
            #expect(screen.contains(t))
            #expect(!v.openings.contains { overlap($0, t) }, "\(t) on an opening")
            for u in texts[(i + 1)...] { #expect(!overlap(t, u)) }
        }
    }

    @Test("A drawn idea of 2 to 12 parts fits large, small and second displays with nothing on anything else",
          arguments: [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 0, y: 0, width: 1024, height: 640), CGRect(x: -1920, y: -200, width: 1920, height: 1080)])
    func ideas(_ frame: CGRect) throws {
        let d = DisplayInfo(id: 2, frame: frame, scale: 2, isMain: false)
        let texts = ["The phone", "Nearest server", "The whole library of songs", "Cache", "Who may listen", "Next piece", "Player", "Speaker", "A slower but complete copy", "Bill", "Taste", "Suggestions"]
        for count in 2...12 { for shape in 0..<3 {
            var s = Stage()
            for i in 0..<count { s.add(.node(.init(name: "N\(i)", text: texts[i], place: shape == 2 ? (i < count / 2 ? "at home" : "far away") : nil)), task: task, display: d.frame, usable: d.usable) }
            for i in 1..<count { s.add(.link(.init(from: "N\(shape == 0 ? i - 1 : (i - 1) / 2)", to: "N\(i)", text: i % 2 == 0 ? "asks for" : nil)), task: task, display: d.frame, usable: d.usable) }
            s.close("Every part does one thing and hands over to the next.", task: task, display: d.frame, usable: d.usable)
            let v = try #require(s.view(displays: [d], own: []))
            #expect(v.shade)
            let solid = v.marks.compactMap { m -> CGRect? in switch m.shape { case .node(let r, _), .tag(let r, _), .caption(let r, _): r; default: nil } }
            #expect(solid.count >= count + 1)
            for (i, r) in solid.enumerated() {
                #expect(frame.contains(r), "\(count) parts, shape \(shape)")
                for q in solid[(i + 1)...] { #expect(!overlap(r, q), "\(count) parts, shape \(shape), \(frame.size): \(r) on \(q)") }
            }
            let size = v.marks.compactMap { m -> CGFloat? in if case .node(_, let t) = m.shape { t.size } else { nil } }.min() ?? 0
            #expect(size >= (count <= 6 ? 14 : 9), "\(count) parts, shape \(shape), \(frame.size): text \(size)")
        } }
    }

    @Test("A mark on something gone or covered is not drawn, and the shade goes with the last opening")
    func gone() {
        var s = Stage()
        let n = s.newPin()
        s.add(.spot([.pin(n)], "this"), pins: [n: StagePin(frame: CGRect(x: 100, y: 100, width: 80, height: 30))], task: task, display: screen, usable: usable)
        #expect(s.view(displays: [main], own: [])?.shade == true)
        var p = s.pinsInUse[n]!
        p.visible = false
        s.setPins([n: p], task: task)
        #expect(s.view(displays: [main], own: [])?.shade == false && s.view(displays: [main], own: [])?.marks.isEmpty == true)
        p.visible = true
        p.gone = true
        s.setPins([n: p], task: task)
        #expect(s.view(displays: [main], own: [])?.marks.isEmpty == true && s.pinsInUse.isEmpty)
    }

    @Test("The picture the model gets and the screen are drawn by one renderer and look the same")
    func samePicture() throws {
        let v = try #require(explain([CGRect(x: 300, y: 300, width: 160, height: 40)], words: "here", line: "Look here."))
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let blank = try #require(CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        for m in v.drawing {
            let whole = StageRenderer.draw([m], on: blank, showing: area)
            let r = StageRenderer.bounds(m).integral.intersection(area)
            let alone = try #require(StageRenderer.image(m, progress: 1, in: r, scale: 1))
            let cut = try #require(whole.cropping(to: r))
            #expect(difference(cut, alone) < 0.01, "\(m.id)")
        }
        // The line being said is for the owner, not for the model.
        #expect(!v.drawing.contains { $0.id == "line" } && v.marks.contains { $0.id == "line" })
    }

    /// The share of pixels that differ clearly.
    func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func bytes(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: a.width * a.height * 4)
            CGContext(data: &out, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: a.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(i, in: CGRect(x: 0, y: 0, width: a.width, height: a.height))
            return out
        }
        let x = bytes(a), y = bytes(b)
        return Double(zip(x, y).filter { abs(Int($0) - Int($1)) > 24 }.count) / Double(max(1, x.count))
    }
}
