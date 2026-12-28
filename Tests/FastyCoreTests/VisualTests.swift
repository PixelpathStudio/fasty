import AppKit
import CoreGraphics
@testable import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let usable = CGRect(x: 0, y: 25, width: 1440, height: 805)

@Suite("Words on a page")
struct WordsOnPageTests {
    let runs = ["The tax is ", "12.5 %", " of what you earn, up to a limit.", "Taxes rise later."]

    @Test("They are found across links and bold words, whatever the case, spaces and marks")
    func across() {
        #expect(WordsOnPage.find("the TAX is 12.5% of what", in: runs) == [.init(run: 0, range: 0..<10), .init(run: 1, range: 0..<4), .init(run: 2, range: 1..<8)])
        #expect(WordsOnPage.find("\u{201C}up to a limit\u{201D}", in: runs)?.count == 1)
    }

    @Test("Only whole words are found, and what is not there is not found")
    func whole() {
        #expect(WordsOnPage.find("tax", in: ["Taxes rise", "a tax"]) == [.init(run: 1, range: 2..<5)])
        #expect(WordsOnPage.find("tax is 13", in: runs) == nil && WordsOnPage.find("…", in: runs) == nil && WordsOnPage.find("a", in: []) == nil)
    }

    @Test("Letters outside the plain ones count by their place in the text")
    func places() {
        #expect(WordsOnPage.find("naïve 👍 plan", in: ["👍 a naïve 👍 plan"]) == [.init(run: 0, range: 5..<18)])
        #expect(WordsOnPage.words(of: "a naïve plan", in: 2..<12) == [2..<7, 8..<12])
    }

    @Test("Words that are nearly there give their paragraph, a few words that are not give none")
    func near() {
        #expect(WordsOnPage.nearest("up to one limit of what you earn", in: runs) == 2)
        #expect(WordsOnPage.nearest("the limit", in: runs) == nil && WordsOnPage.nearest("something else said about other things", in: runs) == nil)
    }

    @Test("Words of one line are one place, a second line is another; read from the picture they get their share of the line")
    func lines() {
        #expect(WordsOnPage.lines([CGRect(x: 0, y: 0, width: 30, height: 10), CGRect(x: 34, y: 1, width: 20, height: 10), CGRect(x: 0, y: 14, width: 9, height: 10)])
            == [CGRect(x: 0, y: 0, width: 54, height: 11), CGRect(x: 0, y: 14, width: 9, height: 10)])
        let seen = [SeenText(text: "second line", frame: CGRect(x: 0, y: 40, width: 110, height: 20), confidence: 1), SeenText(text: "ends the", frame: CGRect(x: 0, y: 10, width: 80, height: 20), confidence: 1)]
        #expect(WordsOnPage.places(of: "the second", among: seen) == [CGRect(x: 50, y: 10, width: 30, height: 20), CGRect(x: 0, y: 40, width: 60, height: 20)])
    }
}

/// One at a time: laying out hundreds of pictures on every thread holds up the tests that measure time.
@Suite("Every kind of picture", .serialized)
struct PictureKindTests {
    let task = UUID()
    static let words = ["The phone", "Nearest server", "The whole library", "Cache", "Who may listen", "Next piece", "Player", "Speaker", "A complete copy", "Bill", "Taste", "Hints"]

    static func items(_ kind: StageIdea.Kind, _ n: Int) -> [StageItem] {
        var out: [StageItem] = [.picture(kind, "What it is about")]
        func node(_ i: Int, _ place: String? = nil) { out.append(.node(.init(name: "N\(i)", text: words[i], place: place, tone: StageTone.allCases[i % 5], icon: i % 3 == 0 ? "clock" : nil))) }
        switch kind {
        case .flow:
            for i in 0..<n { node(i) }
            for i in 1..<n { out.append(.link(.init(from: "N\((i - 1) / 2)", to: "N\(i)", text: "asks for"))) }
        case .matrix:
            out += [.axis(.init(.x, low: "Can wait", high: "Urgent", name: "How soon?")), .axis(.init(.y, low: "Small", high: "Large", name: "How much?"))]
            for i in 0..<n { node(i, "\(i % 2 == 0 ? "low" : "high"),\(i % 4 < 2 ? "low" : "high")") }
        case .table: for i in 0..<n { node(i, "\(i / 4 + 1),\(i % 4 + 1)") }
        case .timeline: for i in 0..<n { node(i, "\(1900 + i * 10)") }
        case .cycle:
            for i in 0..<n { node(i) }
            out.append(.link(.init(from: "N0", to: "N1", text: "then")))
        case .layers: for i in 0..<n { node(i, i % 3 == 0 ? nil : "N\(i / 3 * 3)") }
        case .tree: for i in 0..<n { node(i, i == 0 ? nil : "N\((i - 1) / 3)") }
        case .chart:
            for i in 0..<n {
                node(i)
                out.append(.value(.init(name: "N\(i)", number: Double(7 * i + 3), unit: "km", source: nil)))
            }
        }
        return out
    }

    func view(_ items: [StageItem], _ d: DisplayInfo) -> StageView? {
        var s = Stage()
        for i in items { s.add(i, task: task, display: d.frame, usable: d.usable) }
        s.close("One plain line that says what it means.", task: task, display: d.frame, usable: d.usable)
        return s.view(displays: [d], own: [])
    }

    @Test("Of 3 to 12 parts it fits on every screen with nothing on anything else, and is the same each time", arguments: StageIdea.Kind.allCases)
    func fits(_ kind: StageIdea.Kind) throws {
        for frame in [screen, CGRect(x: 0, y: 0, width: 1024, height: 640), CGRect(x: -1920, y: -200, width: 1920, height: 1080)] {
            let d = DisplayInfo(id: 2, frame: frame, scale: 2, isMain: false)
            for n in 3...12 {
                let items = Self.items(kind, n), v = try #require(view(items, d))
                #expect(v == view(items, d))
                let boxes = v.marks.compactMap { m -> (String, CGRect)? in
                    switch m.shape { case .node(let r, _), .tag(let r, _), .caption(let r, _), .label(let r, _): (m.id, r); default: nil }
                }
                // A level with parts in it is their frame.
                #expect(boxes.count + v.marks.filter { if case .group = $0.shape { true } else { false } }.count > n)
                for (i, a) in boxes.enumerated() {
                    #expect(frame.contains(a.1), "\(kind) of \(n), \(frame.size): \(a.0) is off the screen")
                    for b in boxes[(i + 1)...] {
                        let c = a.1.insetBy(dx: 1, dy: 1).intersection(b.1.insetBy(dx: 1, dy: 1))
                        #expect(c.isNull || c.isEmpty, "\(kind) of \(n), \(frame.size): \(a.0) on \(b.0)")
                    }
                }
            }
        }
    }

    @Test("A part with no place in the picture is not drawn as if it had one")
    func noPlace() {
        for kind in [StageIdea.Kind.matrix, .table] {
            let v = view([.picture(kind, "P"), .node(.init(name: "A", text: "Placed", place: kind == .matrix ? "low,low" : "1,1")), .node(.init(name: "B", text: "Lost"))],
                         DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true))
            #expect(v?.marks.contains { $0.id.hasSuffix(":A") } == true && v?.marks.contains { $0.id.hasSuffix(":B") } == false)
        }
    }

    @Test("What the line points at in a drawing is lit, and no box is drawn round it")
    func litNotBoxed() {
        let v = view(Self.items(.table, 4) + [.spot([.node("N0"), .node("N1")], nil), .mark(.box, .node("N1"), nil, nil)], DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true))
        #expect(v?.isDrawn == true && v?.marks.contains { if case .box = $0.shape { true } else { false } } == false)
    }

    @Test("Nothing in a drawing is filled: the screen is seen through every part, bar and point", arguments: [StageTone.plain, .one, .focus])
    func seenThrough(_ tone: StageTone) throws {
        let r = CGRect(x: 0, y: 0, width: 200, height: 80)
        for shape in [StageMark.Shape.node(r, StageText(lines: ["A"], size: 12)), .area(r), .bar(r), .dot(r)] {
            let image = try #require(StageRenderer.image(StageMark(id: "m", shape: shape, tone: tone), progress: 1, in: r, scale: 1))
            // Between its edge and its words.
            let at = NSBitmapImageRep(cgImage: image).colorAt(x: 50, y: 40)
            #expect((at?.alphaComponent ?? 1) < 0.02, "\(shape)")
        }
    }

    @Test("A connection's words lie close beside their own line, and nearer to it than to any other")
    func labels() throws {
        func away(_ r: CGRect, _ m: StageMark) -> CGFloat {
            guard case .line(let p, _) = m.shape else { return .infinity }
            return zip(p, p.dropFirst()).flatMap { a, b in
                (0...60).map { i in
                    let u = CGFloat(i) / 60, x = a.x + (b.x - a.x) * u, y = a.y + (b.y - a.y) * u
                    return hypot(max(r.minX - x, 0, x - r.maxX), max(r.minY - y, 0, y - r.maxY))
                }
            }.min() ?? .infinity
        }
        for kind in [StageIdea.Kind.flow, .cycle] { for n in 3...9 {
            let v = try #require(view(Self.items(kind, n), DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)))
            for t in v.marks where t.id.hasSuffix(".t") {
                let own = try #require(v.marks.first { $0.id == String(t.id.dropLast(2)) })
                let d = away(t.frame, own)
                // Larger words stand off by more: by a part of their own size.
                #expect(d <= max(16, (t.shape.text?.size ?? 0) * 0.65), "\(kind) of \(n): \(t.id) is \(d) away")
                // Lines that say the same share their words: those of the same words may be as near.
                let others = v.marks.filter { m in m.id != own.id && m.id.hasPrefix("l:") && v.marks.contains { $0.id == m.id + ".t" } }
                #expect(!others.contains { away(t.frame, $0) < d - 0.5 }, "\(kind) of \(n): \(t.id) is nearer to another line")
            }
        } }
    }

    @Test("The system has the symbols it says it knows, and an unknown one is not known")
    func icons() { #expect(StageRenderer.knows(icon: "clock") && !StageRenderer.knows(icon: "no.such.symbol")) }
}

@Suite("Colours with a meaning")
struct ToneTests {
    /// Linear red, green and blue.
    func linear(_ hex: Int) -> [Double] {
        [16, 8, 0].map { let c = Double((hex >> $0) & 255) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    }
    func luminance(_ c: [Double]) -> Double { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
    func lab(_ c: [Double]) -> [Double] {
        let x = (0.4124 * c[0] + 0.3576 * c[1] + 0.1805 * c[2]) / 0.9505, y = luminance(c), z = (0.0193 * c[0] + 0.1192 * c[1] + 0.9505 * c[2]) / 1.089
        let f = [x, y, z].map { $0 > 0.008856 ? cbrt($0) : 7.787 * $0 + 16 / 116 }
        return [116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2])]
    }
    /// How the colour looks with one kind of cone missing (Machado and others, 2009).
    static let eyes: [(String, [[Double]])] = [
        ("all", [[1, 0, 0], [0, 1, 0], [0, 0, 1]]),
        ("no red", [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]]),
        ("no green", [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]]),
        ("no blue", [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]]),
    ]

    @Test("Each can be read on the board, and no two look the same, also to colour-blind eyes")
    func apart() {
        let tones = StageTone.allCases
        // The shade as it is over a white page, the brightest it can be.
        func through(_ c: Int) -> Int { Int((Double(c) * Double(StageInk.shade) + 255 * (1 - Double(StageInk.shade))).rounded()) }
        let g = StageInk.ground, lit = luminance(linear(through(g >> 16 & 255) << 16 | through(g >> 8 & 255) << 8 | through(g & 255)))
        for (name, hex) in tones.map({ ("\($0)", $0.hex) }) + [("words", StageInk.white)] {
            #expect((luminance(linear(hex)) + 0.05) / (lit + 0.05) >= 4.5, "\(name)")
        }
        for (eye, m) in Self.eyes {
            func seen(_ t: StageTone) -> [Double] { let c = linear(t.hex); return lab(m.map { r in min(1, max(0, zip(r, c).map(*).reduce(0, +))) }) }
            for (i, a) in tones.enumerated() { for b in tones[(i + 1)...] {
                let d = sqrt(zip(seen(a), seen(b)).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
                #expect(d >= 11, "\(a) and \(b), \(eye): \(d)")
            } }
        }
    }
}

/// The page is a whiteboard: it stays readable, and nothing written on it is grey or lost in it.
@Suite("Writing on a page")
struct PageBoardTests {
    static let window = CGRect(x: 0, y: 25, width: 1440, height: 875)
    static let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true, usable: CGRect(x: 0, y: 25, width: 1440, height: 805))
    static let words = CGRect(x: 200, y: 300, width: 500, height: 24)

    /// A white page with stripes, as lines of text are, inside `text`.
    static func room(_ text: [CGRect]) -> StageRoom? {
        let b = PictureSnapshot.block, columns = Int(window.width / b), rows = Int(window.height / b)
        let luma = (0..<rows * columns).map { i -> UInt8 in
            let q = CGPoint(x: window.minX + (CGFloat(i % columns) + 0.5) * b, y: window.minY + (CGFloat(i / columns) + 0.5) * b)
            return text.contains { $0.contains(q) } && (i / columns) % 2 == 0 ? 30 : 255
        }
        return StageRoom(PictureSnapshot(region: CGRect(x: window.minX, y: window.minY, width: CGFloat(columns) * b, height: CGFloat(rows) * b), columns: columns, rows: rows, luma: luma))
    }

    static func view(_ items: [StageItem], room: StageRoom? = nil) -> StageView? {
        var s = Stage(), pin = StagePin(frame: words, windowFrame: window)
        pin.site = "example.org"
        let t = UUID()
        for i in items { s.add(i, pins: [1: pin], task: t, display: display.frame, usable: display.usable) }
        s.close("What this part of the page means.", task: t, display: display.frame, usable: display.usable)
        s.setRoom(room, task: t)
        return s.view(displays: [display], own: [])
    }

    @Test("The whole page stays bright, and all that is written on it has a card of its own")
    func bright() throws {
        let v = try #require(Self.view([.spot([.pin(1)], "here"), .mark(.write, .pin(1), "a note", nil)]))
        #expect(v.pages == [Self.window])
        let texts = v.marks.compactMap(\.shape.text)
        #expect(texts.count == 4 && texts.allSatisfy(\.card))
    }

    @Test("Words are written where the page is empty")
    func empty() throws {
        // Text everywhere round what is marked; the right part of the page is empty.
        let text = CGRect(x: 0, y: 25, width: 760, height: 875), room = try #require(Self.room([text]))
        #expect(room.covered(by: text.insetBy(dx: 24, dy: 24)) > 0 && room.covered(by: CGRect(x: 900, y: 200, width: 300, height: 300)) == 0)
        let v = try #require(Self.view([.mark(.highlight, .pin(1), nil, nil), .mark(.write, .pin(1), "a note", nil)], room: room))
        for m in v.marks where m.shape.text != nil { #expect(!m.frame.intersects(text.insetBy(dx: 12, dy: 12)), "\(m.id) lies on the page's words") }
        // And a line leads from the note to its part.
        #expect(v.marks.contains { $0.id.hasSuffix(".l") })
    }

    /// Words in the middle of a full column of text, with an empty margin right of it.
    static func marked(_ kind: StageItem, column: CGRect, words: CGRect, lines: [CGRect]) -> (view: StageView?, room: StageRoom?) {
        var s = Stage(), pin = StagePin(frame: words, windowFrame: window)
        pin.lines = lines
        let t = UUID(), room = room([column])
        for i in [kind, .mark(.write, .pin(1), "a short note", nil)] { s.add(i, pins: [1: pin], task: t, display: display.frame, usable: display.usable) }
        s.close("What this part of the page means.", task: t, display: display.frame, usable: display.usable)
        s.setRoom(room, task: t)
        return (s.view(displays: [display], own: []), room)
    }

    @Test("A note's line never strikes through the page's words: it runs in the gap under them, or there is none", arguments: [1000, 1400] as [CGFloat])
    func lineBesideTheWords(_ right: CGFloat) throws {
        let column = CGRect(x: 60, y: 60, width: right - 60, height: 740), words = CGRect(x: 800, y: 420, width: 90, height: 20)
        let v = try #require(Self.marked(.mark(.underline, .pin(1), nil, nil), column: column, words: words, lines: [CGRect(x: 0, y: 0, width: 90, height: 20)]).view)
        #expect(v.marks.contains { if case .note = $0.shape { true } else { false } })
        let lines = v.marks.compactMap { m -> [CGPoint]? in if case .arrow(let p) = m.shape { p } else { nil } }
        // The margin is near in the one, far in the other.
        #expect(lines.count == (right == 1000 ? 1 : 0))
        for l in lines { #expect(l.allSatisfy { $0.y > words.maxY && $0.y < words.maxY + 8 }, "\(l)") }
    }

    @Test("A circle round words keeps off the words beside them, and something large gets a box")
    func tightCircle() throws {
        let words = CGRect(x: 400, y: 420, width: 90, height: 20), line = [CGRect(x: 0, y: 0, width: 90, height: 20)]
        let v = try #require(Self.marked(.mark(.circle, .pin(1), nil, nil), column: CGRect(x: 60, y: 60, width: 900, height: 740), words: words, lines: line).view)
        let ring = v.marks.compactMap { m -> CGRect? in if case .ring(let r) = m.shape { r } else { nil } }.first
        #expect(try #require(ring).insetBy(dx: 5, dy: 4).width <= words.width)
        let large = try #require(Self.marked(.mark(.circle, .pin(1), nil, nil), column: CGRect(x: 60, y: 60, width: 300, height: 100), words: CGRect(x: 400, y: 300, width: 260, height: 240), lines: []).view)
        #expect(!large.marks.contains { if case .ring = $0.shape { true } else { false } })
        #expect(large.marks.contains { if case .box = $0.shape { true } else { false } })
    }

    @Test("A part with a mark of its own gets no frame round it as well")
    func oneFrame() {
        #expect(Self.view([.spot([.pin(1)], nil)])?.openings.count == 1)
        #expect(Self.view([.spot([.pin(1)], nil), .mark(.circle, .pin(1), nil, nil)])?.openings.isEmpty == true)
    }

    @Test("What was told before is as white as the rest: nothing on the stage is grey")
    func noGrey() throws {
        let r = CGRect(x: 0, y: 0, width: 200, height: 80)
        let image = try #require(StageRenderer.image(StageMark(id: "m", shape: .node(r, StageText(lines: ["A"], size: 12)), tone: .plain, back: true), progress: 1, in: r.insetBy(dx: -10, dy: -10), scale: 2))
        let bits = NSBitmapImageRep(cgImage: image)
        var most = 0.0
        // Across its left edge.
        for x in 10..<30 { if let c = bits.colorAt(x: x, y: 100), c.alphaComponent > 0.9 { most = max(most, c.redComponent) } }
        #expect(most > 0.98)
    }
}

@Suite("Leading through a page and checking the pictures", .serialized)
struct GuidedSessionTests {
    static let words = "the exact words"
    static func page(_ c: Conversation) {
        c.ax.url = "https://www.example.org/plan"
        c.ax.elements.append(ElementSummary(id: ElementID(70), pid: 4242, role: "AXStaticText", label: "far down", frame: CGRect(x: 200, y: 2400, width: 400, height: 60)))
        c.ax.liveFrames[ElementID(70)] = CGRect(x: 200, y: 2400, width: 400, height: 60)
        c.ax.pageWords[words] = FoundWords(element: ElementID(70), frame: CGRect(x: 200, y: 2400, width: 400, height: 60), lines: [CGRect(x: 10, y: 20, width: 120, height: 18)],
                                           page: CGRect(x: 100, y: 150, width: 800, height: 550), url: "https://www.example.org/plan")
    }

    @Test("Words far down the page are brought into view when their beat begins, not before, and only they are marked")
    func broughtIntoView() async throws {
        let c = await Conversation(scripts: ["on o1\nspot e2\nbeat \"One.\"\nhighlight \"the exact words\"\nbeat \"Two.\"\ndone \"ok\""])
        Self.page(c)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { stageLines($0) == ["One."] })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(c.ax.brought.withLock { $0 }.isEmpty)
        #expect(await c.until { stageLines($0) == ["One.", "Two."] })
        #expect(c.ax.brought.withLock { $0 } == [ElementID(70)])
        #expect(await c.until { events in
            stages(events).last??.marks.contains { m in if case .highlight(let l) = m.shape { l.count == 1 && l[0].contains(CGPoint(x: 270, y: 429)) && l[0].width < 130 } else { false } } == true
        })
        // The page it leads through is named.
        #expect(stages(c.all).last??.marks.contains { m in if m.id == "site", case .tag(_, let t) = m.shape { t.lines == ["example.org"] } else { false } } == true)
        await c.session.stop()
    }

    @Test("A page under another window comes to the front when a beat points at it, and not before")
    func comesForward() async {
        let c = await Conversation(scripts: ["on o1\nopen app \"Notes\"\nnode A \"First\"\nbeat \"One.\"\nclear\nhighlight \"the exact words\"\nbeat \"Two.\"\ndone \"ok\""], withNotes: true, front: FakeScene.notes.pid)
        c.ax.liveFrames[ElementID(71)] = CGRect(x: 620, y: 200, width: 200, height: 40)
        c.ax.pageWords[Self.words] = FoundWords(element: ElementID(71), frame: CGRect(x: 620, y: 200, width: 200, height: 40), lines: [CGRect(x: 0, y: 0, width: 100, height: 18)],
                                                page: CGRect(x: 600, y: 150, width: 280, height: 500), url: "https://example.org")
        func raised() async -> Bool { await c.input.actions.contains { if case .raise(let w) = $0 { w.number == FakeScene.notes.number } else { false } } }
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { stageLines($0) == ["One."] })
        #expect(await !raised())
        #expect(await c.until { stageLines($0) == ["One.", "Two."] })
        #expect(await raised())
        await c.session.stop()
    }

    @Test("A task whose question was answered goes on in the app it worked in, not in the one the user looked at when they asked")
    func goesOnWhereItWorked() async {
        let c = await Conversation(scripts: ["on o1\nask \"Which one?\" \"A\" \"B\"", "on o3\ndone \"ok\""], withNotes: true)
        await c.session.handle(.task(TaskRequest(text: "find it", authority: .strong, source: .typed, snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        #expect(await c.until { _ in c.lastTasks().first?.status == .waiting })
        guard let id = c.lastTasks().first?.id, let run = await c.session.runs[id] else { Issue.record("no run"); return }
        // Meanwhile it had worked in Notes.
        await c.session.noteTaskApp(run, FakeScene.notes.pid)
        let brought = Mutex<[pid_t]>([])
        await c.input.setOnActivate { pid in brought.withLock { $0.append(pid) } }
        await c.session.handle(.answer(text: "A", authority: .strong, source: .typed))
        #expect(await c.until { answers($0).last == "ok" })
        #expect(await run.builder.targetPID == FakeScene.notes.pid)
        #expect(!brought.withLock { $0 }.contains(4242))
        await c.session.stop()
    }

    @Test("Words under a pop-up of their page are not marked, and the hands are told to close it")
    func underAPopUp() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One.\"\ndone \"ok\"", "on o2\ndone \"ok\""])
        Self.page(c)
        c.ax.coveredIDs.withLock { $0 = [ElementID(70)] }
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { _ in c.model.allRequests.count > 1 })
        #expect(!stages(c.all).contains { $0?.marks.contains { if case .highlight = $0.shape { true } else { false } } == true })
        #expect(c.model.allRequests.last.map { "\($0)".contains("under something else on the page") } == true)
        await c.session.stop()
    }

    @Test("A pop-up that comes over what is marked takes the marks away until it is closed, and the hands are told once")
    func popUpComes() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two three four five six seven eight nine ten eleven twelve.\"\ndone \"ok\"", "on o2\ndone \"ok\""])
        Self.page(c)
        func marked() -> Bool { stages(c.all).last??.marks.contains { if case .highlight = $0.shape { true } else { false } } == true }
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { _ in marked() })
        c.ax.coveredIDs.withLock { $0 = [ElementID(70)] }
        #expect(await c.until { _ in !marked() && c.model.allRequests.count > 1 })
        #expect(c.model.allRequests.last.map { "\($0)".contains("lies over what the explanation points at") } == true)
        c.ax.coveredIDs.withLock { $0 = [] }
        #expect(await c.until { _ in marked() })
        await c.session.stop()
    }

    @Test("A pop-up over what is marked does not let another page open before the explanation of this one was told")
    func popUpHoldsThePage() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two three four five six seven eight nine ten.\"\nhighlight \"the exact words\"\nbeat \"Two.\"\ndone \"ok\"",
                                             "on o2\nopen url \"https://example.com\"\ndone \"ok\""])
        Self.page(c)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { stageLines($0) == ["One two three four five six seven eight nine ten."] })
        c.ax.coveredIDs.withLock { $0 = [ElementID(70)] }
        func opened() async -> Bool { await c.input.actions.contains { if case .open = $0 { true } else { false } } }
        for _ in 0..<2000 {
            if await opened() { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await opened())
        #expect(stageLines(c.all).contains("Two."))
        await c.session.stop()
    }

    @Test("Words marked on a page are not looked for on the page of another site that took its place")
    func otherSite() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two three four five six seven eight nine ten eleven twelve.\"\ndone \"ok\""])
        Self.page(c)
        func marked() -> Bool { stages(c.all).last??.marks.contains { if case .highlight = $0.shape { true } else { false } } == true }
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { _ in marked() })
        // It stays on the screen: nothing but the page takes the marks away.
        #expect(await c.session.stageControl(.halt))
        c.ax.pageWords[Self.words]?.url = "https://example.net"
        c.ax.pageWords[Self.words]?.element = ElementID(75)
        c.ax.pageWords[Self.words]?.frame = CGRect(x: 200, y: 400, width: 400, height: 60)
        c.ax.elements.append(ElementSummary(id: ElementID(75), pid: 4242, role: "AXStaticText", label: "the same words", frame: CGRect(x: 200, y: 400, width: 400, height: 60)))
        c.ax.elements.removeAll { $0.id == ElementID(70) }
        #expect(await c.until { _ in !marked() })
        try? await Task.sleep(for: .milliseconds(700))
        #expect(!marked())
        #expect(await c.session.stage.shown != nil)
        await c.session.stop()
    }

    @Test("A part half scrolled away, of which the browser tells only the piece that shows, is brought into view")
    func halfAway() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two three four five six seven eight.\"\ndone \"ok\""])
        Self.page(c)
        c.ax.liveFrames[ElementID(70)] = CGRect(x: 200, y: 190, width: 400, height: 6)
        c.ax.pageWords[Self.words]?.frame = CGRect(x: 200, y: 190, width: 400, height: 6)
        c.ax.wholeFrames[ElementID(70)] = CGRect(x: 200, y: 136, width: 400, height: 60)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { !stageLines($0).isEmpty })
        #expect(c.ax.brought.withLock { $0 } == [ElementID(70)])
        await c.session.stop()
    }

    @Test("The check of a task that only cleared the stage knows that it is empty")
    func clearedIsAStep() async {
        let c = await Conversation(scripts: ["on o1\nclear\ndone \"Removed.\""])
        await c.session.submit("Remove the drawing", source: .typed)
        #expect(await c.until { answers($0).last == "Removed." })
        guard let id = c.lastTasks().first?.id else { Issue.record("no task"); return }
        #expect(await c.session.tasks[id]?.executedSteps.contains { $0.contains("nothing Fasty drew is on the screen now") } == true)
        await c.session.stop()
    }

    @Test("A page that makes itself anew keeps its marks: the same words are found as another element")
    func madeAnew() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two three four five six seven eight nine ten.\"\ndone \"ok\""])
        func words(_ id: Int, _ y: CGFloat) -> FoundWords {
            FoundWords(element: ElementID(id), frame: CGRect(x: 200, y: y, width: 400, height: 60), lines: [CGRect(x: 0, y: 0, width: 120, height: 18)], page: CGRect(x: 100, y: 150, width: 800, height: 550))
        }
        c.ax.pageWords[Self.words] = words(80, 200)
        c.ax.liveFrames[ElementID(80)] = CGRect(x: 200, y: 200, width: 400, height: 60)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { !stageLines($0).isEmpty })
        c.ax.pageWords[Self.words] = words(81, 300)
        c.ax.liveFrames[ElementID(81)] = CGRect(x: 200, y: 300, width: 400, height: 60)
        c.ax.liveFrames[ElementID(80)] = nil
        #expect(await c.until(.seconds(3)) { events in
            stages(events).last??.marks.contains { m in if case .highlight(let l) = m.shape { l.first.map { abs($0.minY - 300) < 12 } == true } else { false } } == true
        })
        await c.session.stop()
    }

    @Test("The two questions of a matrix are drawn before anything lies in its fields")
    func questionsFirst() {
        var s = Stage()
        let t = UUID()
        s.add(.picture(.matrix, "What to do first"), task: t, display: screen, usable: usable)
        s.add(.axis(.init(.x, low: "Can wait", high: "Urgent", name: "How soon?")), task: t, display: screen, usable: usable)
        s.add(.axis(.init(.y, low: "Small", high: "Large", name: "How much?")), task: t, display: screen, usable: usable)
        s.close("Two questions sort it.", task: t, display: screen, usable: usable)
        let v = s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: [])
        #expect(v?.shade == true)
        #expect(v?.marks.filter { if case .rule = $0.shape { true } else { false } }.count == 2)
        #expect(v?.isDrawn == true)
    }

    @Test("What a picture cannot show as it was meant is refused, with what to write instead")
    func refused() async {
        let bad = [
            ("picture matrix \"M\"\nnode A \"One\"", "in a matrix a part has its field"),
            ("picture table \"T\"\nnode A \"One\" in 1,1\nnode B \"Two\" in 1,1", "already holds A"),
            ("picture table \"T\"\nnode A \"One\" in 6,1", "at most 5 rows"),
            ("picture timeline \"T\"\nnode A \"One\"\nnode B \"Two\"\nlink A B", "draws no `link`"),
            ("picture cycle \"C\"\nnode A \"One\"\nvalue A 3", "only a chart shows a `value`"),
            ("picture tree \"T\"\naxis x \"low\" \"high\"", "only a matrix and a chart"),
            ("picture flow \"F\"\n" + (1...13).map { "node N\($0) \"Part \($0)\"" }.joined(separator: "\n"), "at most 12 parts"),
        ]
        for (script, why) in bad {
            let c = await Conversation(scripts: ["on o1\n\(script)\nbeat \"No.\"\nlook", "on o2\ndone \"ok\""])
            await c.session.submit("Explain it", source: .typed)
            #expect(await c.until { !answers($0).isEmpty })
            #expect(TaskWindowsTests.outputs(c.model).contains(why), "\(why)")
            await c.session.stop()
        }
    }

    @Test("A picture that follows a line about the page is not laid over that page")
    func notOverThePage() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"the exact words\"\nbeat \"One two.\"\npicture flow \"F\"\nnode a \"First\"\nbeat \"Three four.\"\ndone \"ok\""])
        c.ax.pageWords[Self.words] = FoundWords(element: ElementID(80), frame: CGRect(x: 200, y: 200, width: 400, height: 60), lines: [CGRect(x: 0, y: 0, width: 120, height: 18)], page: CGRect(x: 100, y: 150, width: 800, height: 550))
        c.ax.liveFrames[ElementID(80)] = CGRect(x: 200, y: 200, width: 400, height: 60)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until(.seconds(6)) { stages($0).contains { $0?.marks.contains { $0.id == "n:a" } == true } })
        let v = stages(c.all).last { $0?.marks.contains { $0.id == "n:a" } == true } ?? nil
        #expect(v?.marks.contains { if case .highlight = $0.shape { true } else { false } } == false)
        await c.session.stop()
    }

    @Test("An idea is drawn in the same shade as a page is shown in, with the line right under it")
    func onTheDark() {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        var idea = Stage(), page = Stage()
        for n in ["a", "b", "c"] { idea.add(.node(.init(name: n, text: "Part " + n)), task: t, display: screen, usable: usable) }
        idea.close("Three parts.", task: t, display: screen, usable: usable)
        page.add(.spot([.pin(1)], nil), pins: [1: StagePin(frame: CGRect(x: 300, y: 200, width: 400, height: 60))], task: t, display: screen, usable: usable)
        page.close("One part of it.", task: t, display: screen, usable: usable)
        guard let a = idea.view(displays: [display], own: []), let b = page.view(displays: [display], own: []) else { Issue.record("no view"); return }
        #expect(a.isDrawn && !b.isDrawn && a.depth == b.depth)
        func line(_ v: StageView) -> CGRect? { v.marks.lazy.compactMap { if case .caption(let r, _) = $0.shape { r } else { nil } }.first }
        let foot = a.marks.filter(\.isIdea).map(\.frame.maxY).max() ?? 0
        #expect(line(a).map { $0.minY > foot && $0.minY < foot + 60 } == true)
        #expect(line(b).map { $0.minY > 260 && $0.minY < 330 } == true)
    }

    @Test("The name of the page lies on nothing that is left clear, also where that ends low on the screen")
    func siteOffTheOpening() throws {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        for low in stride(from: usable.midY, to: usable.maxY - 20, by: 11) {
            var s = Stage(), pin = StagePin(frame: CGRect(x: 100, y: low - 60, width: 500, height: 60))
            pin.site = "example.org"
            s.add(.spot([.pin(0)], nil), pins: [0: pin], task: t, display: screen, usable: usable)
            s.close("One line about this part.", task: t, display: screen, usable: usable)
            for _ in 0..<40 { _ = s.advance(0.05, writing: { _ in true }) }
            let v = try #require(s.view(displays: [display], own: []))
            let site = try #require(v.marks.first { $0.id == "site" }).frame
            for m in v.marks { if case .opening(let r) = m.shape { #expect(!r.intersects(site), "\(low)") } }
            #expect(screen.contains(site))
        }
    }

    @Test("A note beside a part of a matrix lies on neither of its axes, and its line runs over no words")
    func noteOffTheAxes() throws {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        var s = Stage()
        s.add(.picture(.matrix, "Work"), task: t, display: screen, usable: usable)
        for (n, x, y) in [("a", "low", "low"), ("b", "high", "low"), ("c", "low", "high"), ("d", "high", "high")] {
            s.add(.node(.init(name: n, text: "Part \(n)", place: "\(x),\(y)")), task: t, display: screen, usable: usable)
        }
        s.add(.axis(.init(.x, low: "Can wait", high: "Urgent", name: "How soon")), task: t, display: screen, usable: usable)
        s.add(.axis(.init(.y, low: "Small", high: "Large", name: "How much")), task: t, display: screen, usable: usable)
        for n in ["a", "b", "c", "d"] { for _ in 0..<5 { s.add(.mark(.write, .node(n), "a few words on it", nil), task: t, display: screen, usable: usable) } }
        s.close("Drawn.", task: t, display: screen, usable: usable)
        for _ in 0..<600 where s.advance(0.05, writing: { _ in true }) != "Drawn." {}
        let v = try #require(s.view(displays: [display], own: []))
        let notes = v.marks.compactMap { m -> CGRect? in if case .note(let r, _) = m.shape { r } else { nil } }
        let axes = v.marks.compactMap { m -> [CGPoint]? in if case .rule(let p, _) = m.shape { p } else { nil } }
        #expect(notes.count == 20 && axes.count >= 2)
        for p in axes { for i in 0...100 {
            let at = CGPoint(x: p[0].x + (p[1].x - p[0].x) * CGFloat(i) / 100, y: p[0].y + (p[1].y - p[0].y) * CGFloat(i) / 100)
            #expect(!notes.contains { $0.contains(at) }, "a note lies on an axis")
        } }
        // The line from a note to its part runs over no words either.
        let leads = v.marks.compactMap { m -> [CGPoint]? in if m.id.hasSuffix(".l"), case .arrow(let p) = m.shape { p } else { nil } }
        #expect(!leads.isEmpty)
        for p in leads {
            for m in v.marks where m.shape.text != nil { #expect(!StageBoard.crosses(p[0], p[1], m.frame.insetBy(dx: 1, dy: 1)), "a note's line runs over \(m.id)") }
        }
    }

    @Test("A note beside a part lies on no line of the drawing")
    func noteOffTheLines() throws {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        var s = Stage()
        for n in ["a", "b", "c", "d", "e", "f"] { s.add(.node(.init(name: n, text: "Part \(n)")), task: t, display: screen, usable: usable) }
        for (a, b) in [("a", "b"), ("b", "c"), ("c", "d"), ("d", "e"), ("e", "f"), ("f", "a")] {
            s.add(.link(.init(from: a, to: b)), task: t, display: screen, usable: usable)
        }
        for n in ["a", "c", "d", "f"] { s.add(.mark(.write, .node(n), "a few words on it", nil), task: t, display: screen, usable: usable) }
        s.close("Drawn.", task: t, display: screen, usable: usable)
        for _ in 0..<600 where s.advance(0.05, writing: { _ in true }) != "Drawn." {}
        let v = try #require(s.view(displays: [display], own: []))
        let notes = v.marks.compactMap { m -> CGRect? in if case .note(let r, _) = m.shape { r } else { nil } }
        #expect(notes.count == 4)
        for case .line(let p, _) in v.marks.map(\.shape) {
            for (a, b) in zip(p, p.dropFirst()) {
                for i in 0...50 {
                    let at = CGPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 50, y: a.y + (b.y - a.y) * CGFloat(i) / 50)
                    #expect(!notes.contains { $0.contains(at) }, "a note lies on a line")
                }
            }
        }
    }

    @Test("A way back leaves its part on another side than the way that leads to it, and runs over no part")
    func wayBack() throws {
        // A fork makes it no simple row, and the last step leads back to the first.
        let links = [("a", "b"), ("b", "c"), ("b", "d"), ("c", "e"), ("d", "e"), ("e", "f"), ("f", "a")]
        let idea = StageIdea(nodes: ["a", "b", "c", "d", "e", "f"].map { .init(name: $0, text: "Part " + $0) },
                             links: links.map { .init(from: $0.0, to: $0.1, text: $0.0 == "f" ? "again" : nil) })
        let b = StageBoard.layout(idea, in: CGRect(x: 0, y: 0, width: 1400, height: 660))
        let back = try #require(b.links[6]), ahead = try #require(b.links[5]), f = try #require(b.nodes["f"])
        #expect(hypot(back[0].x - ahead.last!.x, back[0].y - ahead.last!.y) > min(f.width, f.height) * 0.4)
        for (p, q) in zip(back, back.dropFirst()) {
            for (n, r) in b.nodes { #expect(!StageBoard.crosses(p, q, r.insetBy(dx: 2, dy: 2)), "it runs over \(n)") }
        }
    }

    @Test("A timeline reaches as far as it is told, with no loose pieces for what comes later")
    func lineGrows() throws {
        var s = Stage()
        let t = UUID()
        s.add(.picture(.timeline, "Years"), task: t, display: screen, usable: usable)
        s.add(.node(.init(name: "a", text: "First", place: "1900")), task: t, display: screen, usable: usable)
        s.close("One.", task: t, display: screen, usable: usable)
        for n in ["b", "c", "d"] { s.add(.node(.init(name: n, text: "Then " + n, place: "19\(n)")), task: t, display: screen, usable: usable) }
        s.close("Two.", task: t, display: screen, usable: usable)
        func rules(_ line: String) throws -> Int {
            for _ in 0..<600 where s.advance(0.05, writing: { _ in true }) != line {}
            return try #require(s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: [])).marks.count { if case .rule = $0.shape { true } else { false } }
        }
        #expect(s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: [])?.marks.count { if case .rule = $0.shape { true } else { false } } == 1)
        #expect(try rules("Two.") == 5)
    }

    @Test("What was marked before is black on no drawing, and stays in colour on a page")
    func marksBefore() throws {
        #expect(StageTone.plain.strokeHex == StageInk.white)
        var s = Stage()
        let t = UUID(), pin = StagePin(frame: CGRect(x: 100, y: 100, width: 300, height: 30), windowFrame: CGRect(x: 0, y: 25, width: 1440, height: 800))
        s.add(.mark(.circle, .pin(1), nil, nil), pins: [1: pin], task: t, display: screen, usable: usable)
        s.close("One.", task: t, display: screen, usable: usable)
        s.add(.mark(.underline, .pin(1), nil, nil), task: t, display: screen, usable: usable)
        s.close("Two.", task: t, display: screen, usable: usable)
        for _ in 0..<600 where s.advance(0.05, writing: { _ in true }) != "Two." {}
        let v = try #require(s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: []))
        let ring = try #require(v.marks.first { if case .ring = $0.shape { true } else { false } })
        #expect(ring.back && ring.tone == .focus)
    }

    @Test("On a page only the part the line is about is framed: the frame of the line before it is gone")
    func oneFrameAtATime() throws {
        var s = Stage()
        let t = UUID(), window = CGRect(x: 0, y: 25, width: 1440, height: 800)
        s.add(.spot([.pin(1)], nil), pins: [1: StagePin(frame: CGRect(x: 100, y: 100, width: 300, height: 30), windowFrame: window)], task: t, display: screen, usable: usable)
        s.close("One.", task: t, display: screen, usable: usable)
        s.add(.mark(.underline, .pin(2), nil, nil), pins: [2: StagePin(frame: CGRect(x: 100, y: 300, width: 300, height: 30), windowFrame: window)], task: t, display: screen, usable: usable)
        s.close("Two.", task: t, display: screen, usable: usable)
        let d = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)
        #expect(s.view(displays: [d], own: [])?.openings.count == 1)
        for _ in 0..<600 where s.advance(0.05, writing: { _ in true }) != "Two." {}
        #expect(s.view(displays: [d], own: [])?.openings.isEmpty == true)
    }

    /// How often the connections of a drawing run over each other, told apart from the code that
    /// chooses it: straight pieces of two connections that cross inside both.
    func crossings(_ b: StageBoard) -> Int {
        let ways = b.links.sorted { $0.key < $1.key }.map(\.value)
        var n = 0
        for i in ways.indices { for j in ways.indices where j > i {
            for (p, q) in zip(ways[i], ways[i].dropFirst()) { for (r, s) in zip(ways[j], ways[j].dropFirst()) {
                let one = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
                let two = CGRect(x: min(r.x, s.x), y: min(r.y, s.y), width: abs(r.x - s.x), height: abs(r.y - s.y))
                let lies = one.width > one.height
                guard lies != (two.width > two.height) else { continue }
                let (h, v) = lies ? (one, two) : (two, one)
                if v.minX > h.minX + 1, v.minX < h.maxX - 1, h.minY > v.minY + 1, h.minY < v.maxY - 1 { n += 1 }
            } }
        } }
        return n
    }

    @Test("Connections do not cross where another arrangement keeps them apart")
    func apart() {
        var idea = StageIdea(kind: .flow, title: "A name")
        for (n, g) in [("A", "One"), ("B", "One"), ("C", "One"), ("W", nil), ("P", "Two"), ("T", "Two"), ("X", "Two"), ("N", "Two"), ("S", "Two"), ("K", nil)] as [(String, String?)] {
            idea.nodes.append(.init(name: n, text: "Part \(n)", place: g))
        }
        idea.links = [("A", "B", nil), ("B", "W", nil), ("W", "C", nil), ("C", "X", nil), ("P", "T", nil), ("T", "X", nil), ("X", "N", nil), ("N", "S", nil), ("S", "X", "again"), ("S", "K", nil)].map { StageIdea.Link(from: $0.0, to: $0.1, text: $0.2) }
        let b = StageBoard.layout(idea, in: CGRect(x: 0, y: 0, width: 1400, height: 660))
        #expect(crossings(b) == 0)
    }

    @Test("Words of a drawing do not grow with the room there is", arguments: [2, 6])
    func calmSizes(_ n: Int) throws {
        for frame in [screen, CGRect(x: 0, y: 0, width: 2560, height: 1440)] {
            var s = Stage()
            let t = UUID()
            s.add(.picture(.flow, "A name"), task: t, display: frame, usable: frame)
            for i in 0..<n { s.add(.node(.init(name: "N\(i)", text: "Part")), task: t, display: frame, usable: frame) }
            s.close("One line.", task: t, display: frame, usable: frame)
            let v = try #require(s.view(displays: [DisplayInfo(id: 1, frame: frame, scale: 2, isMain: true)], own: []))
            let sizes = v.marks.compactMap(\.shape.text?.size)
            #expect(!sizes.isEmpty && sizes.allSatisfy { $0 <= 34 }, "\(sizes)")
        }
    }

    @Test("A note lies neither on the frame of a group nor on its name")
    func noteOffTheGroup() throws {
        var s = Stage()
        let t = UUID()
        for n in ["a", "b"] { s.add(.node(.init(name: n, text: "Part " + n, place: "A group")), task: t, display: screen, usable: usable) }
        s.add(.node(.init(name: "c", text: "Part c")), task: t, display: screen, usable: usable)
        for (a, b) in [("a", "b"), ("b", "c")] { s.add(.link(.init(from: a, to: b)), task: t, display: screen, usable: usable) }
        for n in ["a", "b"] { s.add(.mark(.write, .node(n), "a few words on it", nil), task: t, display: screen, usable: usable) }
        s.close("Drawn.", task: t, display: screen, usable: usable)
        let v = try #require(s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: []))
        let group = try #require(v.marks.first { if case .group = $0.shape { true } else { false } })
        guard case .group(let r, let name) = group.shape else { return }
        let size = StageRenderer.size(name), label = CGRect(x: r.minX + 16, y: r.minY + 12, width: size.width, height: size.height)
        for m in v.marks { if case .note(let n, _) = m.shape {
            #expect(!n.intersects(label) && (r.contains(n) || !r.intersects(n)), "\(m.id) lies on the group")
        } }
    }

    @Test("A line that is only about the page has the page to itself, and the drawing is back with the next line about it")
    func pageAlone() {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        var s = Stage()
        s.add(.node(.init(name: "a", text: "Part a")), task: t, display: screen, usable: usable)
        s.close("Drawn.", task: t, display: screen, usable: usable)
        s.add(.spot([.pin(1)], nil), pins: [1: StagePin(frame: CGRect(x: 300, y: 200, width: 400, height: 60))], task: t, display: screen, usable: usable)
        s.close("On the page.", task: t, display: screen, usable: usable)
        s.add(.node(.init(name: "b", text: "Part b")), task: t, display: screen, usable: usable)
        s.close("Drawn again.", task: t, display: screen, usable: usable)
        func at(_ line: String) -> StageView? {
            for _ in 0..<600 { if s.advance(0.05, writing: { _ in true }) == line { return s.view(displays: [display], own: []) } }
            return nil
        }
        #expect(at("Drawn.")?.isDrawn == true)
        let page = at("On the page.")
        #expect(page?.isDrawn == false && page?.openings.count == 1)
        // The drawing has the screen to itself in turn: nothing of the page is lit beside it.
        let again = at("Drawn again.")
        #expect(again?.marks.filter { $0.id.hasPrefix("n:") }.count == 2)
        #expect(again?.openings.isEmpty == true && again?.depth == StageInk.shade)
    }

    @Test("While the screen under it is bright an idea has a ground of its own")
    func ownGround() {
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true), t = UUID()
        var s = Stage()
        for n in ["a", "b"] { s.add(.node(.init(name: n, text: "Part " + n)), task: t, display: screen, usable: usable) }
        s.close("Two parts.", task: t, display: screen, usable: usable)
        func ground() -> CGRect? { s.view(displays: [display], own: [])?.marks.lazy.compactMap { if case .ground(let r) = $0.shape { r } else { nil } }.first }
        #expect(ground() == nil)
        let lifted = s.lift()
        #expect(lifted)
        let nodes = s.view(displays: [display], own: [])?.marks.filter(\.isIdea).map(\.frame) ?? []
        #expect(!nodes.isEmpty && nodes.allSatisfy { ground()?.contains($0) == true })
    }

    @Test("Steps with a way back stand in straight lines, and the way back runs over none of them", arguments: [3, 5, 7, 9], [0, 1])
    func loops(_ count: Int, _ to: Int) {
        let names = (0..<count).map { "n\($0)" }
        let idea = StageIdea(nodes: names.map { .init(name: $0, text: "Step " + $0) },
                             links: (1..<count).map { .init(from: names[$0 - 1], to: names[$0]) } + [.init(from: names[count - 1], to: names[to], text: "again")])
        let b = StageBoard.layout(idea, in: CGRect(x: 0, y: 0, width: 1400, height: 660))
        // As many lines as columns of them, and no more: nothing stands askew.
        let rows = Set(b.nodes.values.map { ($0.midY * 2).rounded() }).count, columns = Set(b.nodes.values.map { ($0.midX * 2).rounded() }).count
        #expect(rows * columns >= count && rows * columns < count + max(rows, columns))
        guard let way = b.links[count - 1] else { Issue.record("no way back"); return }
        for (p, q) in zip(way, way.dropFirst()) {
            for (n, r) in b.nodes where n != names[count - 1] && n != names[to] { #expect(!StageBoard.crosses(p, q, r)) }
        }
        #expect((b.texts.values.map(\.size).min() ?? 0) >= 16)
    }

    @Test("Parts nothing leads to stand together under the rest")
    func alone() {
        let idea = StageIdea(nodes: ["a", "b", "x", "y"].map { .init(name: $0, text: "Part " + $0) }, links: [.init(from: "a", to: "b")])
        let b = StageBoard.layout(idea, in: CGRect(x: 0, y: 0, width: 1400, height: 660))
        guard let x = b.nodes["x"], let y = b.nodes["y"], let a = b.nodes["a"], let last = b.nodes["b"] else { Issue.record("missing"); return }
        #expect(x.midY == y.midY && x.minY > max(a.maxY, last.maxY))
    }

    @Test("A line in two rows leaves no word alone in the last one")
    func balanced() {
        let t = StageRenderer.balanced("Urgent work with a large gain is done at once; the rest of it goes to someone else.", size: 26, wide: 900)
        #expect(t.lines.count == 2 && t.lines[1].split(separator: " ").count > 3)
    }

    @Test("What is marked beside the part left clear is left clear too")
    func notInTheDark() {
        var s = Stage()
        let t = UUID()
        s.add(.spot([.pin(1)], nil), pins: [1: StagePin(frame: CGRect(x: 100, y: 100, width: 300, height: 30))], task: t, display: screen, usable: usable)
        s.add(.mark(.circle, .pin(2), nil, nil), pins: [2: StagePin(frame: CGRect(x: 100, y: 300, width: 80, height: 20))], task: t, display: screen, usable: usable)
        s.add(.mark(.underline, .pin(3), nil, nil), pins: [3: StagePin(frame: CGRect(x: 120, y: 105, width: 80, height: 20))], task: t, display: screen, usable: usable)
        s.close("one", task: t, display: screen, usable: usable)
        let v = s.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: [])
        #expect(v?.openings.count == 2 && v?.openings.contains { $0.contains(CGRect(x: 100, y: 300, width: 80, height: 20)) } == true)
        // Parts that touch are one, with no dark strip between them.
        var two = Stage()
        two.add(.spot([.pin(1), .pin(2)], nil), pins: [1: StagePin(frame: CGRect(x: 100, y: 100, width: 300, height: 30)), 2: StagePin(frame: CGRect(x: 100, y: 125, width: 200, height: 40))],
                task: t, display: screen, usable: usable)
        two.close("one", task: t, display: screen, usable: usable)
        #expect(two.view(displays: [DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)], own: [])?.openings.count == 1)
    }

    @Test("Words the page does not have are marked nowhere, and the hands are told")
    func notThere() async {
        let c = await Conversation(scripts: ["on o1\nhighlight \"other words\"\nbeat \"No.\"\nlook", "on o2\ndone \"ok\""])
        Self.page(c)
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { !answers($0).isEmpty })
        #expect(TaskWindowsTests.outputs(c.model).contains("the page does not have the words"))
        #expect(stageLines(c.all).isEmpty)
        await c.session.stop()
    }

    @Test("A step that moves the page waits until what is marked on it was shown")
    func thePageWaits() async {
        let c = await Conversation(scripts: ["on o1\nspot e2\nbeat \"One two three.\"\nscroll e5 down 3\ndone \"ok\""])
        await c.session.submit("Explain this page", source: .typed)
        #expect(await c.until { stageLines($0).count == 1 })
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(await c.input.actions.isEmpty)
        #expect(await c.until { _ in c.lastTasks().first?.status == .done })
        await c.session.stop()
    }

    static let draws = "on o1\npicture flow \"It\"\nnode A \"The phone\"\nbeat \"One.\"\nnode B \"The server\"\nlink A B\nbeat \"Two.\"\npicture tree \"Kinds\"\nnode C \"Kinds\"\nbeat \"Three.\"\ndone \"It is two parts.\""

    @Test("Every finished picture is looked at whole; what is wrong takes back what was not shown, and the task ends only after it was put right")
    func putRight() async throws {
        let c = await Conversation(scripts: [Self.draws, "on o2\nnode D \"The copy\"\nlink A D\nbeat \"Two, right.\"\ndone \"It is that.\""])
        c.model.pictureAnswers.withLock { $0 = [#"{"faults":[{"what":"The phone asks the copy, not the server.","untrue":true}]}"#] }
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until(.seconds(14)) { stageLines($0).last == "Two, right." })
        #expect(stageLines(c.all) == ["One.", "Two, right."])
        let told = TaskWindowsTests.outputs(c.model) + "\(c.model.allRequests.last ?? [])"
        #expect(told.contains("The phone asks the copy") && told.contains("Three."))
        let checks = c.model.pictureChecks.withLock { $0 }
        #expect(checks.count >= 2)
        guard case .material(let text, let images)? = checks.first?.first else { Issue.record("nothing was looked at"); return }
        #expect(images.count == 1 && text.contains("One.") && text.contains("Two.") && !text.contains("Three."))
        #expect(await c.until(.seconds(14)) { _ in c.lastTasks().first?.status == .done })
        #expect(await c.session.tasks.items.first?.executedSteps.contains { $0.contains("\"Three.\"") } == false)
        await c.expectSettled()
    }

    @Test("An answer about a picture that cannot be read is asked for once more; no second check of the result runs after an explanation")
    func askedAgain() async {
        let c = await Conversation(scripts: [Self.draws, "on o2\nnode D \"The copy\"\nlink A D\nbeat \"Two, right.\"\ndone \"It is that.\""])
        c.model.pictureAnswers.withLock { $0 = ["no", #"{"faults":[{"what":"The phone asks the copy, not the server.","untrue":true}]}"#] }
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until(.seconds(14)) { stageLines($0).last == "Two, right." })
        #expect(await c.until(.seconds(14)) { _ in c.lastTasks().first?.status == .done })
        #expect(c.model.doneCheckInputs.withLock { $0 }.isEmpty)
        await c.expectSettled()
    }

    @Test("Pictures that are right change nothing, and a fault of form in one that was all shown is left")
    func leftAlone() async {
        var s = Stage()
        let t = UUID()
        s.add(.node(.init(name: "A", text: "a")), task: t, display: screen, usable: usable)
        s.close("one", task: t, display: screen, usable: usable)
        s.clear(t)
        s.add(.node(.init(name: "B", text: "b")), task: t, display: screen, usable: usable)
        s.close("two", task: t, display: screen, usable: usable)
        let p = s.part(t)
        #expect(p?.drawings == [0..<1, 1..<2] && p?.whole(1..<2).names == ["B"])
        _ = s.advance(0.05, writing: { _ in true })
        #expect(s.cut(t, from: 1) == ["two"] && s.part(t)?.told == ["one"])
        let c = await Conversation(scripts: [Self.draws])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until(.seconds(20)) { _ in c.lastTasks().first?.status == .done })
        #expect(stageLines(c.all) == ["One.", "Two.", "Three."])
        await c.expectSettled()
    }

    @Test("An amount from a finding is one that finding gives; without a finding it is shown as an example")
    func amounts() async {
        #expect(Session.states("It costs 1,250 a year.", 1250) && Session.states("3.5 km", 3.5) && !Session.states("It costs 1,250 a year.", 125))
        let c = await Conversation(scripts: ["on o1\nnote cost \"12 a month\"\npicture chart \"Cost\"\nnode A \"Now\"\nvalue A 13 \"a month\" f1\nbeat \"No.\"\nlook", "on o2\ndone \"ok\""])
        await c.session.submit("Explain what it costs", source: .typed)
        #expect(await c.until { !answers($0).isEmpty })
        #expect(TaskWindowsTests.outputs(c.model).contains("finding f1 does not give 13"))
        await c.session.stop()
    }

    @Test("The planner's beats are known as beats, its picture is in the brief, and an explanation with nothing after it is all of its task")
    func beats() throws {
        let r = try #require(ThinkerReply.parse(#"{"brief":{"goal":"g","role":"teacher","deliverable":"d","done_test":"t","picture":"matrix, two questions cross"},"rows":[{"row":0,"text":"read it","beat":false},{"row":0,"text":"\"One.\"","beat":true,"steps":[{"text":"spot \"x\"","act":"none","names":[]}]}]}"#))
        #expect(r.brief?.render().contains("picture: matrix") == true && r.rows.map(\.beat) == [false, true])
        var t = TaskItem(id: UUID(), number: 1, text: "explain it", authority: .strong, source: .voice, createdAt: Date())
        var next = 1
        for row in r.rows { _ = t.thinkerWrite(row, next: &next) }
        #expect(t.liveRows.map { $0.beat == true } == [false, true] && t.onlyExplains)
        _ = t.thinkerWrite(.init(text: "write it down"), next: &next)
        #expect(!t.onlyExplains)
    }

    @Test("A window beside the one in front is looked at, waited for and read by its place; the one in front by its focus")
    func oneWindow() {
        let w = WindowInfo(number: 1, pid: 20, ownerName: "B", bundleID: "b", title: "", bounds: CGRect(x: 0, y: 0, width: 700, height: 600), layer: 0)
        func scene(_ front: pid_t) -> Scene { Scene(windows: [w], displays: [], frontmostPID: front, frontmostBundleID: nil, frontmostName: nil, displayGeneration: 0, spaceGeneration: 0) }
        if case .focusedWindow(20) = scene(20).scope(of: 20) {} else { Issue.record("in front") }
        if case .window(20, let b) = scene(9).scope(of: 20) { #expect(b == w.bounds) } else { Issue.record("beside") }
    }
}
