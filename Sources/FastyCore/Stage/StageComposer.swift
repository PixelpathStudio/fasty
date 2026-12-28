import CoreGraphics
import FastyPlatform
import Foundation

/// Where everything on the stage goes (STAGE_PLAN 3.1): the openings, the marks on what they are
/// on, the drawn idea in the room that is left, and every word where it covers nothing that is
/// being explained and stays on the screen. Pure.
enum StageComposer {
    static let wordSize: CGFloat = 15
    static let noteSize: CGFloat = 17
    static let lineSize: CGFloat = 22
    /// Between a drawn idea and the line told with it.
    static let lineGap: CGFloat = 46
    /// Kept free at the foot of the display for the line being told.
    static let lineRoom: CGFloat = 150
    static let edge: CGFloat = 14
    /// Higher than this, what is to be circled gets a box.
    static let ringHeight: CGFloat = 90
    /// How far beside the words a note in the margin still belongs to them.
    static let marginReach: CGFloat = 240

    struct Placed: Equatable {
        var id: String
        var item: StageItem
        var order: Int
        /// It is of the beat being told.
        var now = false
    }

    /// What is on the stage at the beat being told: the drawn idea since the last `clear`, and
    /// the marks since the last beat that opened another part of the screen.
    static func scene(_ p: StagePart) -> [Placed] {
        guard !p.beats.isEmpty else { return [] }
        let now = min(p.now, p.beats.count - 1)
        let first = p.beats[...now].lastIndex(where: \.clears) ?? 0
        let opened = p.beats[first...now].lastIndex { $0.items.contains { if case .spot = $0 { true } else { false } } } ?? first
        var out: [Placed] = []
        for b in first...now {
            for (i, item) in p.beats[b].items.enumerated() {
                if item.isOnScreen, b < opened { continue }
                out.append(Placed(id: "\(b).\(i)", item: item, order: b == now ? i : 0, now: b == now))
            }
        }
        return out
    }

    /// The drawn idea of this scene as far as it is known, also what later beats add: a part
    /// keeps its place when the next ones come.
    static func idea(_ p: StagePart) -> StageIdea {
        guard !p.beats.isEmpty else { return StageIdea() }
        let now = min(p.now, p.beats.count - 1)
        let first = p.beats[...now].lastIndex(where: \.clears) ?? 0
        let last = p.beats.indices.dropFirst(now + 1).first { p.beats[$0].clears } ?? p.beats.count
        return idea(of: p.beats[first..<last].flatMap(\.items))
    }

    /// The idea these items make.
    static func idea(of items: [StageItem]) -> StageIdea {
        var idea = StageIdea()
        for item in items {
            switch item {
            case .node(let n):
                if let i = idea.nodes.firstIndex(where: { $0.name == n.name }) { idea.nodes[i] = n } else { idea.nodes.append(n) }
            case .link(let l):
                if let i = idea.links.firstIndex(where: { $0.from == l.from && $0.to == l.to }) { idea.links[i] = l } else { idea.links.append(l) }
            case .picture(let kind, let title):
                idea.kind = kind
                idea.title = title
            case .axis(let a):
                idea.axes.removeAll { $0.way == a.way }
                idea.axes.append(a)
            case .value(let v):
                idea.values.removeAll { $0.name == v.name }
                idea.values.append(v)
            default: break
            }
        }
        idea.links.removeAll { l in ![l.from, l.to].allSatisfy { n in idea.nodes.contains { $0.name == n } } }
        return idea
    }

    /// What the line being told is about, or, when it is about neither, the last one before it
    /// that was: the page under the shade, the drawn idea, or both.
    static func about(_ p: StagePart, _ pin: (StageEnd) -> CGRect?) -> (page: Bool, idea: Bool) {
        guard !p.beats.isEmpty else { return (false, false) }
        let now = min(p.now, p.beats.count - 1)
        let first = p.beats[...now].lastIndex(where: \.clears) ?? 0
        for b in (first...now).reversed() {
            let items = p.beats[b].items
            let page = items.contains { $0.ends.contains { pin($0) != nil } }
            let idea = items.contains { i in !i.isOnScreen || i.ends.contains { if case .node = $0 { true } else { false } } }
            if page || idea { return (page, idea) }
        }
        return (false, false)
    }

    static func view(_ p: StagePart, displays: [DisplayInfo], own: [CGRect]) -> StageView {
        var scene = scene(p)
        func pin(_ e: StageEnd) -> CGRect? {
            guard case .pin(let n) = e, let q = p.pins[n], q.shows else { return nil }
            return q.place
        }
        // The display of what is being shown on the screen, else the one the idea is drawn on.
        let seen = scene.last { $0.item.ends.contains { pin($0) != nil } }?.item.ends.compactMap(pin).first
        let on = seen.flatMap { r in displays.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) } }
        let display = on?.frame ?? p.display
        let usable = (on?.usable ?? p.usable).insetBy(dx: edge, dy: edge)
        let mine = own.filter { $0.intersects(display) }
        var marks: [StageMark] = []

        // One thing at a time: a line that is only about the page has the page to itself, and one
        // that is only about the drawing has the drawing to itself. The other is away meanwhile,
        // and is back with the next line about it. A line about neither leaves it as it is.
        let subject = about(p, pin)
        if subject.idea, !subject.page { scene.removeAll { s in s.item.ends.contains { if case .pin = $0 { true } else { false } } } }

        // The page that is explained stays bright, all of it: it is written on like a board. Only
        // with a drawing beside it does the rest go dark, for the drawing to be read.
        var pages: [CGRect] = []
        if !subject.idea {
            for q in scene.flatMap(\.item.ends).compactMap({ if case .pin(let n) = $0 { p.pins[n] } else { nil } }) where q.shows {
                if let w = q.windowFrame?.intersection(display), !w.isNull, !pages.contains(w) { pages.append(w) }
            }
        }
        for (i, r) in pages.enumerated() { marks.append(StageMark(id: "p\(i)", shape: .page(r))) }
        /// Words here lie on something bright, and need a card of their own.
        let bright = p.lifted || !pages.isEmpty

        // The openings, each cut to the display.
        var openings: [CGRect] = []
        // On a page only the part the line is about is framed: frames of lines before it would
        // cross each other and the words.
        let framed = !pages.isEmpty && scene.contains { $0.now && !$0.item.ends.compactMap(pin).isEmpty }
        for s in scene where s.now || !framed {
            guard case .spot(let ends, _) = s.item else { continue }
            for r in ends.compactMap(pin) where r.intersects(display) {
                openings.append(r.insetBy(dx: -10, dy: -8).intersection(display.insetBy(dx: 3, dy: 3)))
            }
        }
        // What is marked now is never in the dark beside the part that is left clear.
        if !openings.isEmpty, pages.isEmpty {
            for s in scene where s.now {
                for r in s.item.ends.compactMap(pin) where r.intersects(display) && !openings.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(r) }) {
                    openings.append(r.insetBy(dx: -10, dy: -8).intersection(display.insetBy(dx: 3, dy: 3)))
                }
            }
        }
        // Parts that touch are one: no edge runs through what is to be read.
        var i = 0
        while i < openings.count {
            if let j = openings.indices.first(where: { $0 > i && openings[$0].intersects(openings[i]) }) {
                openings[i] = openings[i].union(openings.remove(at: j))
                i = 0
            } else { i += 1 }
        }
        // On a page a part that has a mark of its own needs no frame round it as well.
        let marked: [CGRect] = pages.isEmpty ? [] : scene.filter(\.now).flatMap { s -> [CGRect] in
            guard case .mark(let kind, _, _, _) = s.item, kind != .write else { return [] }
            return s.item.ends.compactMap(pin)
        }
        for (i, r) in openings.enumerated() where !marked.contains(where: { $0.insetBy(dx: -30, dy: -30).contains(r) }) {
            marks.append(StageMark(id: "o\(i)", shape: .opening(r)))
        }

        // The drawn idea, in the largest room the openings and Fasty's own windows leave.
        let idea = idea(p)
        var board = StageBoard()
        var nodes: [String: CGRect] = [:]
        var drawn = false
        if idea.stands, subject.idea || !subject.page {
            var room = usable
            room.size.height -= lineRoom
            room = largest(in: room, without: (openings + mine).map { $0.insetBy(dx: -edge, dy: -edge) })
            board = StageBoard.layout(idea, in: room)
            // What was told so far: a part by its name, an amount by "=" and the part's name.
            var known: [String: Int] = [:], lit = Set<String>()
            for s in scene {
                var names: [String] = []
                switch s.item {
                case .node(let n): names = [n.name]
                case .value(let v): names = ["=" + v.name]
                default: break
                }
                for n in names { known[n] = max(known[n] ?? 0, s.order) }
                guard s.now else { continue }
                // What the line is about: what comes with it, and what it points at.
                if case .value(let v) = s.item { lit.insert(v.name) }
                if case .link(let l) = s.item { lit.formUnion([l.from, l.to]) }
                lit.formUnion(names)
                for case .node(let n) in s.item.ends { lit.insert(n) }
            }
            let there = idea.nodes.filter { known[$0.name] != nil }
            // The questions of a matrix are asked before anything lies in its fields.
            drawn = !there.isEmpty || (idea.kind == .matrix && scene.contains { if case .axis = $0.item { true } else { false } })
            // The rest steps back, when there is a rest and something else is meant.
            let some = there.contains { lit.contains($0.name) } && there.contains { !lit.contains($0.name) }
            /// A part keeps the colour of its kind; one without a kind has Fasty's while it is told.
            func look(_ name: String) -> (tone: StageTone, back: Bool) {
                let own = idea.nodes.first { $0.name == name }?.tone ?? .plain
                guard some else { return (own, false) }
                return lit.contains(name) ? (own == .plain ? .focus : own, false) : (own, true)
            }
            for e in board.extras where drawn && e.needs.allSatisfy({ known[$0] != nil }) {
                let l = e.of.map(look) ?? (.plain, some && !e.needs.isEmpty && !e.needs.contains(where: lit.contains))
                marks.append(StageMark(id: "e:" + e.id, shape: e.shape, order: e.needs.compactMap { known[$0] }.max() ?? 0, tone: l.0, back: l.1))
            }
            let standing = Set(board.extras.filter(\.stands).compactMap(\.of))
            for n in there {
                guard let r = board.nodes[n.name], let t = board.texts[n.name] else { continue }
                nodes[n.name] = r
                let l = look(n.name)
                if !standing.contains(n.name) { marks.append(StageMark(id: "n:" + n.name, shape: .node(r, t), order: known[n.name] ?? 0, tone: l.tone, back: l.back)) }
            }
            for g in board.groups where there.contains(where: { $0.place == g.name }) {
                marks.append(StageMark(id: "g:" + g.name, shape: .group(g.rect, g.text), tone: .plain))
            }
            for s in scene {
                guard case .link(let l) = s.item, nodes[l.from] != nil, nodes[l.to] != nil,
                      let i = idea.links.firstIndex(where: { $0.from == l.from && $0.to == l.to }), let points = board.links[i] else { continue }
                let id = "k:\(l.from)>\(l.to)", tone = l.tone == .plain && s.now && some ? .focus : l.tone, back = some && !s.now
                marks.removeAll { $0.id == id || $0.id == id + ".t" }
                marks.append(StageMark(id: id, shape: .line(points, head: idea.kind != .tree), order: s.order, tone: tone, back: back))
                if let t = board.tags[i] { marks.append(StageMark(id: id + ".t", shape: .tag(t.rect, t.text), order: s.order, tone: tone, back: back)) }
            }
        }
        func place(_ e: StageEnd) -> CGRect? {
            if case .node(let n) = e { return nodes[n] }
            return pin(e)
        }

        // The marks, and then their words, which go round all of them.
        var words: [(mark: StageMark, text: String, near: CGRect, tied: Bool)] = []
        for s in scene {
            /// A mark is in Fasty's colours while its line is told, and white after it; on a page,
            /// where white is not seen, it keeps them.
            func mark(_ id: String, _ shape: StageMark.Shape, _ tone: StageTone?) -> StageMark {
                StageMark(id: id, shape: shape, order: s.order, tone: tone ?? (s.now || !pages.isEmpty ? .focus : .plain), back: !s.now)
            }
            switch s.item {
            case .spot(let ends, let text):
                // A part of the drawing is lit itself (`look`): nothing is drawn round it.
                if let text, let r = ends.compactMap(place).first { words.append((mark(s.id, .opening(r), nil), text, r, false)) }
            case .mark(let kind, let end, let text, let tone):
                guard let r = place(end) else { continue }
                var lines = [r]
                if case .pin(let n) = end, let q = p.pins[n] { lines = q.places }
                let shape: StageMark.Shape
                switch kind {
                case .circle:
                    // Round a few words it stays between them and the ones beside them; round
                    // something large a ring would cut its corners and what stands next to it.
                    if case .pin(let n) = end, p.pins[n]?.lines.isEmpty == false {
                        shape = r.height > Self.ringHeight ? .box(r.insetBy(dx: -4, dy: -3)) : .ring(r.insetBy(dx: -4, dy: -3))
                    } else {
                        shape = r.height > Self.ringHeight ? .box(r.insetBy(dx: -7, dy: -6)) : .ring(r.insetBy(dx: -(r.width * 0.06 + 9), dy: -(r.height * 0.16 + 6)))
                    }
                case .box: shape = .box(r.insetBy(dx: -7, dy: -6))
                case .underline: shape = .underline(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height + 4))
                case .highlight: shape = .highlight(lines.map { $0.insetBy(dx: -2, dy: -1) })
                case .cross:
                    // As high as what it is on, and no wider than it is high: the words show beside it.
                    let side = min(90, max(30, r.height * 1.1))
                    shape = .cross(CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side))
                case .write:
                    if let text { words.append((mark(s.id, .note(r, StageText(lines: [], size: 0)), tone), text, r, true)) }
                    continue
                }
                // A box round a part of the drawing says no more than that it is lit, which it is.
                var said = false
                if kind == .box, case .node(let n) = end { said = nodes[n] != nil }
                if !said { marks.append(mark(s.id, shape, tone)) }
                if let text { words.append((mark(s.id, shape, tone), text, r, true)) }
            case .arrow(let a, let b, let text, let tone):
                guard let from = place(a), let to = place(b) else { continue }
                let start = StageBoard.edge(of: from.insetBy(dx: -8, dy: -8), toward: CGPoint(x: to.midX, y: to.midY))
                let end = StageBoard.edge(of: to.insetBy(dx: -10, dy: -10), toward: CGPoint(x: from.midX, y: from.midY))
                marks.append(mark(s.id, .arrow([start, end]), tone))
                if let text {
                    let m = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    words.append((mark(s.id, .arrow([]), tone), text, CGRect(x: m.x - 4, y: m.y - 4, width: 8, height: 8), false))
                }
            case .pen(let n, let points):
                guard let r = pin(.pin(n)) else { continue }
                marks.append(mark(s.id, .pen(points.map { CGPoint(x: r.minX + $0.x, y: r.minY + $0.y) }), nil))
            case .node, .link, .picture, .axis, .value: break
            }
        }

        // What of the idea shows so far: the line stands under that, not under the room kept for
        // what comes later.
        let told = marks.filter { m in if case .tag = m.shape { true } else { m.isIdea } }.map(\.frame).reduce(CGRect.null) { $0.isNull ? $1 : $0.union($1) }
        // The screen is bright under it (its owner, or the task, works there): it has its own ground.
        if p.lifted, !told.isNull { marks.append(StageMark(id: "ground", shape: .ground(told.insetBy(dx: -26, dy: -22).intersection(display)), tone: .plain)) }

        // Dark only while something is open in it or drawn on it: never over nothing.
        let shaded = !p.lifted && !(openings.isEmpty && pages.isEmpty && !drawn)
        // The line being told: at the foot of the display, or where there is room.
        var taken = openings + mine + nodes.values + marks.filter(\.isPutOver).map(\.frame)
        /// On a page the empty places are taken first, and near ones before far ones.
        func onPage(_ near: CGRect) -> (CGRect) -> CGFloat {
            guard bright, let room = p.room else { return { _ in 0 } }
            return { r in room.covered(by: r) + max(0, hypot(r.midX - near.midX, r.midY - near.midY) - near.width / 2 - 360) * 6 }
        }
        let beat = p.beats.indices.contains(p.now) ? p.beats[p.now] : nil
        if let line = beat?.line {
            // The page it leads through is named right under it: the two have one place.
            let site = scene.filter(\.now).flatMap(\.item.ends).lazy.compactMap({ if case .pin(let n) = $0 { p.pins[n]?.site } else { nil } }).first
                .map { s in
                    var t = StageRenderer.wrap(s, size: 12, wide: 360, face: .quiet)
                    t.card = bright
                    return t
                }
            let name = site.map(StageRenderer.size).map { bright ? CGSize(width: $0.width + 20, height: $0.height + 8) : $0 }, below = name.map { $0.height + 8 } ?? 0
            // As wide as it reads well; narrower where only a narrow place is free.
            var best: (rect: CGRect, text: StageText, covers: CGFloat)?
            for wide in [680, 520, 400, 300] as [CGFloat] {
                var text = StageRenderer.balanced(line, size: bright ? 17 : lineSize, wide: min(wide, usable.width - 60), face: .plain)
                text.card = bright
                let s = StageRenderer.size(text)
                let size = CGSize(width: s.width + 44, height: s.height + 26 + below)
                // Right under the idea or the part left clear, so the two are read as one.
                let idea = openings.isEmpty ? (drawn ? CGRect(x: board.middle, y: told.minY, width: 0, height: told.height) : .null) : openings.dropFirst().reduce(openings[0]) { $0.union($1) }
                let foot = CGRect(x: (idea.isNull ? usable.midX : idea.midX) - size.width / 2,
                                  y: idea.isNull ? usable.maxY - size.height : min(usable.maxY - size.height, idea.maxY + Self.lineGap), width: size.width, height: size.height)
                let r = free(size, near: foot, keep: true, taken: taken, openings: openings, in: usable, also: onPage(foot))
                if best.map({ r.covers < $0.covers }) ?? true { best = (r.rect, text, r.covers) }
                if r.covers == 0 { break }
            }
            if var best {
                best.rect.size.height -= below
                marks.append(StageMark(id: "line", shape: .caption(best.rect, best.text), tone: .focus))
                taken.append(best.rect)
                if let site, let name {
                    let r = CGRect(x: best.rect.midX - name.width / 2, y: best.rect.maxY + 8, width: name.width, height: name.height)
                    marks.append(StageMark(id: "site", shape: .tag(r, site), order: 1, tone: .plain))
                    taken.append(r)
                }
            }
        }
        // No word lies on a line of the drawing: each is kept clear along its whole length.
        func keepClear(_ a: CGPoint, _ b: CGPoint) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / 12))
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n)
                taken.append(CGRect(x: a.x + (b.x - a.x) * t - 6, y: a.y + (b.y - a.y) * t - 6, width: 12, height: 12))
            }
        }
        if !words.isEmpty {
            for m in marks {
                let points: [CGPoint]
                switch m.shape {
                case .line(let p, _), .rule(let p, _): points = p
                case .group(let r, let name):
                    // Nor on the frame of a group or on its name.
                    let s = StageRenderer.size(name)
                    taken.append(CGRect(x: r.minX + 16, y: r.minY + 12, width: s.width, height: s.height))
                    points = [r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), r.origin]
                default: continue
                }
                for (a, b) in zip(points, points.dropFirst()) { keepClear(a, b) }
            }
        }
        for w in words {
            let hand = if case .note = w.mark.shape { true } else { false }
            var text = StageRenderer.wrap(w.text, size: hand ? noteSize : wordSize, wide: 260, face: hand ? .hand : .plain)
            text.card = bright
            let s = StageRenderer.size(text)
            // Far from what they are about, a line leads there.
            func way(_ r: CGRect) -> (CGPoint, CGPoint)? {
                let a = StageBoard.edge(of: r, toward: CGPoint(x: w.near.midX, y: w.near.midY))
                let b = StageBoard.edge(of: w.near.insetBy(dx: -8, dy: -8), toward: CGPoint(x: r.midX, y: r.midY))
                return w.tied && hypot(a.x - b.x, a.y - b.y) > (hand || bright ? 24 : 60) ? (a, b) : nil
            }
            // Their place is one from which that line runs over no other words.
            let read = marks.filter { $0.shape.text != nil }.map { $0.frame.insetBy(dx: -2, dy: -2) }.filter { !$0.contains(CGPoint(x: w.near.midX, y: w.near.midY)) }
            /// How much of the page's own words a line runs over.
            func over(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
                guard bright, let room = p.room else { return 0 }
                return stride(from: 0.0, through: 1, by: 0.1).reduce(CGFloat(0)) { sum, t in
                    sum + room.covered(by: CGRect(x: a.x + (b.x - a.x) * t - 4, y: a.y + (b.y - a.y) * t - 4, width: 8, height: 8))
                }
            }
            let size = CGSize(width: s.width + 26, height: s.height + (bright ? 14 : 10))
            var r = free(size, near: w.near, keep: false, taken: taken + [w.near], openings: openings, in: usable) { r in
                let page = onPage(w.near)(r)
                guard let (a, b) = way(r) else { return page }
                // Nor over the page's own words, as far as there is another way.
                return page + over(a, b) * 0.5 + CGFloat(read.count { StageBoard.crosses(a, b, $0) }) * 4000
            }.rect
            var lead = way(r)
            // The page's words are never struck through. A note whose line would do that stands in
            // the margin, its line in the gap under the words' own line; with no margin near, the
            // note has no line.
            if let l = lead, over(l.0, l.1) > Self.lineTouches {
                let beside = margin(size, near: w.near, taken: taken + openings, room: p.room, in: usable)
                if let beside { r = beside.rect }
                lead = beside.map { ($0.from, $0.to) }
            }
            var m = w.mark
            m.id += ".w"
            m.shape = hand ? .note(r, text) : .words(r, text)
            marks.append(m)
            taken.append(r)
            if let (a, b) = lead {
                m = w.mark
                m.id += ".l"
                m.shape = .arrow([a, b])
                marks.append(m)
                keepClear(a, b)
            }
        }
        return StageView(display: display, shade: shaded, marks: marks)
    }

    // MARK: - Room

    /// What a line may touch of a page's words: the end of the ones it leads to.
    static let lineTouches: CGFloat = 300

    /// The nearest empty place level with the foot of `near`, right or left of its text, and the
    /// line from there to it.
    static func margin(_ size: CGSize, near: CGRect, taken: [CGRect], room: StageRoom?, in bounds: CGRect) -> (rect: CGRect, from: CGPoint, to: CGPoint)? {
        guard let room else { return nil }
        let y = near.maxY + 4
        for gap in stride(from: CGFloat(30), through: marginReach, by: 12) {
            for right in [true, false] {
                let r = CGRect(x: right ? near.maxX + gap : near.minX - gap - size.width, y: y - size.height / 2, width: size.width, height: size.height)
                guard bounds.contains(r), room.covered(by: r) == 0, !taken.contains(where: { $0.insetBy(dx: -4, dy: -4).intersects(r) }) else { continue }
                let from = CGPoint(x: right ? r.minX : r.maxX, y: y), to = CGPoint(x: right ? near.maxX + 4 : near.minX - 4, y: y)
                // Nor over what else was written there.
                guard !taken.contains(where: { !$0.insetBy(dx: -8, dy: -8).intersects(near) && StageBoard.crosses(from, to, $0) }) else { continue }
                return (r, from, to)
            }
        }
        return nil
    }

    /// The largest part of `room` that none of `taken` is in: above, below or beside them.
    static func largest(in room: CGRect, without taken: [CGRect]) -> CGRect {
        let blocks = taken.map { $0.intersection(room) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        guard !blocks.isEmpty else { return room }
        var best = CGRect.zero
        let lefts = [room.minX] + blocks.map(\.maxX), rights = [room.maxX] + blocks.map(\.minX)
        let tops = [room.minY] + blocks.map(\.maxY), feet = [room.maxY] + blocks.map(\.minY)
        for l in lefts { for r in rights where r > l { for t in tops { for f in feet where f > t {
            let c = CGRect(x: l, y: t, width: r - l, height: f - t)
            // As wide as it is useful: a thin strip draws nothing that can be read.
            func worth(_ c: CGRect) -> CGFloat { c.width * c.height * min(1, min(c.width, c.height) / 220) }
            if worth(c) > worth(best), !blocks.contains(where: { $0.insetBy(dx: 0.5, dy: 0.5).intersects(c) }) { best = c }
        } } } }
        return best.width > 80 && best.height > 60 ? best : room
    }

    /// Where something of this size goes: beside `near` (or at it, `keep`), over nothing in
    /// `taken`, inside `bounds`. With no such place, the one that covers least, and an opening
    /// weighs most. `also`: what else speaks against a place. Returned with how much it covers.
    static func free(_ size: CGSize, near: CGRect, keep: Bool, taken: [CGRect], openings: [CGRect], in bounds: CGRect, also: (CGRect) -> CGFloat = { _ in 0 }) -> (rect: CGRect, covers: CGFloat) {
        func inside(_ r: CGRect) -> CGRect {
            CGRect(x: max(bounds.minX, min(r.minX, bounds.maxX - size.width)), y: max(bounds.minY, min(r.minY, bounds.maxY - size.height)),
                   width: size.width, height: size.height)
        }
        func covers(_ r: CGRect) -> CGFloat {
            func area(_ list: [CGRect]) -> CGFloat {
                list.reduce(0) { sum, t in
                    let c = t.insetBy(dx: -4, dy: -4).intersection(r)
                    return sum + (c.isNull ? 0 : c.width * c.height)
                }
            }
            return area(taken) + 20 * area(openings) + also(r)
        }
        var least: (rect: CGRect, covers: CGFloat)?
        func fits(_ r: CGRect) -> Bool {
            let r = inside(r), c = covers(r)
            if least.map({ c < $0.covers }) ?? true { least = (r, c) }
            return c == 0
        }
        if keep, fits(near) { return least! }
        // Round it, a little farther each time.
        var gap: CGFloat = 12
        while gap < max(bounds.width, bounds.height) {
            let xs = [near.minX, near.midX - size.width / 2, near.maxX - size.width], ys = [near.midY - size.height / 2, near.minY, near.maxY - size.height]
            var tries = xs.map { CGPoint(x: $0, y: near.minY - gap - size.height) }
            tries += xs.map { CGPoint(x: $0, y: near.maxY + gap) }
            tries += ys.map { CGPoint(x: near.maxX + gap, y: $0) }
            tries += ys.map { CGPoint(x: near.minX - gap - size.width, y: $0) }
            for t in tries where fits(CGRect(origin: t, size: size)) { return least! }
            gap += 16
        }
        // Anywhere there is room, the nearest first.
        var spots: [CGRect] = []
        for y in stride(from: bounds.minY, through: max(bounds.minY, bounds.maxY - size.height), by: 24) {
            for x in stride(from: bounds.minX, through: max(bounds.minX, bounds.maxX - size.width), by: 24) {
                spots.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            }
        }
        for r in spots.sorted(by: { hypot($0.midX - near.midX, $0.midY - near.midY) < hypot($1.midX - near.midX, $1.midY - near.midY) }) where fits(r) { return least! }
        return least!
    }
}

private extension StageMark {
    /// It lies over what is explained: words keep clear of it.
    var isPutOver: Bool {
        switch shape {
        case .ring, .box, .underline, .highlight, .cross, .arrow, .tag, .words, .note, .label: true
        default: false
        }
    }
}
