import CoreGraphics
import Foundation

/// The kinds of picture besides the flow (VISUAL_PLAN 3.3). Each is one arrangement at a given
/// size of words; `StageBoard.layout` finds the largest that fits. Pure: nothing overlaps, and
/// the same idea in the same room is always the same drawing.
extension StageIdea {
    /// The most parts of one picture, and the most rows and columns of a table.
    static let mostParts = 12, mostCells = 5

    /// Why this part cannot be drawn in this picture, for who wrote it: what is accepted is drawn
    /// as it was meant, or it is not accepted.
    public func refuses(_ n: Node) -> String? {
        let others = nodes.filter { $0.name != n.name }
        switch kind {
        case .matrix:
            if StageBoard.field(n.place) == nil { return "in a matrix a part has its field: `node \(n.name) \"…\" in low|high,low|high`, the x end first" }
        case .table:
            guard let c = StageBoard.cell(n.place) else { return "in a table a part has its cell: `node \(n.name) \"…\" in ROW,COLUMN`, counted from 1" }
            if c.row > Self.mostCells || c.column > Self.mostCells { return "a table has at most \(Self.mostCells) rows and \(Self.mostCells) columns: leave out what matters least, or make two" }
            if let there = others.first(where: { StageBoard.cell($0.place).map { $0 == c } ?? false }) { return "the cell \(c.row),\(c.column) already holds \(there.name)" }
            return nil
        case .layers:
            if let p = n.place {
                guard let level = others.first(where: { $0.name == p }) else { return "there is no level named \(p): `node \(p) \"…\"` first" }
                if level.place != nil { return "\(p) lies inside a level itself: a picture of layers goes one step in. Show the inside of \(p) in a picture of its own" }
            }
        case .tree:
            if let p = n.place, !others.contains(where: { $0.name == p }) { return "there is no part named \(p): `node \(p) \"…\"` first" }
        case .flow, .timeline, .cycle, .chart: break
        }
        return others.count >= Self.mostParts ? "a picture has at most \(Self.mostParts) parts: put the rest in another `picture`" : nil
    }

    /// Why the picture has no connections, axes or amounts.
    public var refusesLink: String? {
        [.flow, .tree, .cycle].contains(kind) ? nil : "a \(kind.rawValue) shows how its parts belong together by their places, and draws no `link`: use another kind of picture, or `arrow` for this line only"
    }
    public var refusesAxis: String? { [.matrix, .chart].contains(kind) ? nil : "only a matrix and a chart have an `axis`; this is a \(kind.rawValue)" }
    public var refusesValue: String? { kind == .chart ? nil : "only a chart shows a `value`; this is a \(kind.rawValue)" }
}

extension StageBoard {
    private static func label(_ text: String, size: CGFloat, wide: CGFloat, face: StageText.Face = .plain, icon: String? = nil) -> (text: StageText, size: CGSize) {
        let t = StageRenderer.wrap(text, size: size, wide: wide, face: face, icon: icon)
        return (t, StageRenderer.size(t))
    }

    private static func at(_ s: CGSize, _ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x - s.width / 2, y: y - s.height / 2, width: s.width, height: s.height) }

    // MARK: Matrix

    /// The fields a part's place names: along x, then along y, each `low`, `mid` or `high`.
    static func field(_ place: String?) -> (x: Int, y: Int)? {
        let p = (place ?? "").lowercased().split(whereSeparator: { ",/ ".contains($0) }).map(String.init)
        let ends = ["low": 0, "mid": 1, "high": 2]
        guard p.count == 2, let x = ends[p[0]], let y = ends[p[1]] else { return nil }
        return (x, y)
    }

    /// Two questions, each with its two ends: a field for every pair of answers, and the parts
    /// in their fields.
    static func matrix(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        // One with no field of its own is in none: it is not drawn as if it had one.
        let placed = idea.nodes.compactMap { n in field(n.place).map { (n, $0) } }, fields = placed.map(\.1)
        let columns = fields.contains { $0.x == 1 } ? [0, 1, 2] : [0, 2], rows = fields.contains { $0.y == 1 } ? [2, 1, 0] : [2, 0]
        let x = idea.axes.first { $0.way == .x }, y = idea.axes.first { $0.way == .y }
        let small = max(9, size * 0.8), gap = size * 0.5, inside = size * 1.5
        let ends = y.map { a in [a.low, a.high].map { label($0, size: small, wide: small * 8) } } ?? []
        let across = ends.isEmpty ? 0 : (ends.map(\.size.width).max() ?? 0) + size * 1.2
        // What the axes say takes its room first; the fields share the rest, up to what their
        // parts need to stand free.
        let wide = min(size * 17, max(size * 9, (room.width - across) / CGFloat(columns.count)))
        let cards = panels(placed.map(\.0), size: size, wide: wide - 2 * inside - size * 1.8)
        func members(_ c: Int, _ r: Int) -> [StageIdea.Node] { placed.filter { $0.1.x == c && $0.1.y == r }.map(\.0) }
        func high(_ list: [StageIdea.Node]) -> CGFloat { list.reduce(-gap) { $0 + cards[$1.name]!.size.height + gap } }
        // All fields are as high as the fullest one: none seems to weigh more.
        let tall = max(size * 7.5, 2 * inside + (rows.flatMap { r in columns.map { high(members($0, r)) } }.max() ?? 0))
        for (ri, r) in rows.enumerated() {
            for (ci, c) in columns.enumerated() {
                let f = CGRect(x: across + CGFloat(ci) * wide, y: CGFloat(ri) * tall, width: wide, height: tall), all = members(c, r)
                var top = f.midY - high(all) / 2
                for n in all {
                    let (t, s) = cards[n.name]!
                    b.texts[n.name] = t
                    b.nodes[n.name] = CGRect(x: f.midX - s.width / 2, y: top, width: s.width, height: s.height)
                    top += s.height + gap
                }
            }
        }
        let left = across, right = across + CGFloat(columns.count) * wide, foot = CGFloat(rows.count) * tall
        // Fine lines part the fields, and nothing lies under them.
        for i in 1..<columns.count {
            let at = left + CGFloat(i) * wide
            b.extras.append(Extra(id: "v\(i)", shape: .rule([CGPoint(x: at, y: 0), CGPoint(x: at, y: foot)], head: false)))
        }
        for i in 1..<rows.count {
            let at = CGFloat(i) * tall
            b.extras.append(Extra(id: "h\(i)", shape: .rule([CGPoint(x: left, y: at), CGPoint(x: right, y: at)], head: false)))
        }
        if let x {
            // Under the fields: its two ends, and between them what it asks.
            for (id, words, middle) in [("xl", x.low, left + wide / 2), ("xh", x.high, right - wide / 2)] {
                let (t, s) = label(words, size: small, wide: wide - gap)
                b.extras.append(Extra(id: id, shape: .label(CGRect(x: middle - s.width / 2, y: foot + size * 0.6, width: s.width, height: s.height), t)))
            }
            if let name = x.name, !name.isEmpty {
                let (t, s) = label(name, size: small, wide: right - left, face: .quiet)
                b.extras.append(Extra(id: "xn", shape: .label(CGRect(x: (left + right - s.width) / 2, y: foot + size * 0.6 + lineRoom(x, small, wide - gap), width: s.width, height: s.height), t)))
            }
        }
        if let y {
            for (id, end, middle) in [("yl", ends[0], foot - tall / 2), ("yh", ends[1], tall / 2)] {
                b.extras.append(Extra(id: id, shape: .label(CGRect(x: across - size * 1.2 - end.size.width, y: middle - end.size.height / 2, width: end.size.width, height: end.size.height), end.text)))
            }
            if let name = y.name, !name.isEmpty {
                let (t, s) = label(name, size: small, wide: right, face: .quiet)
                b.extras.append(Extra(id: "yn", shape: .label(CGRect(x: (left + right - s.width) / 2, y: -size * 0.6 - s.height, width: s.width, height: s.height), t)))
            }
        }
        return b
    }

    /// How high the words at an axis's ends are.
    private static func lineRoom(_ a: StageIdea.Axis, _ size: CGFloat, _ wide: CGFloat) -> CGFloat {
        [a.low, a.high].map { label($0, size: size, wide: wide).size.height }.max()! + size * 0.9
    }

    // MARK: Table

    /// The cell a part's place names: its row and its column, from 1. The first row and the
    /// first column are headings.
    static func cell(_ place: String?) -> (row: Int, column: Int)? {
        let p = (place ?? "").split(whereSeparator: { ",/ ".contains($0) }).compactMap { Int($0) }
        return p.count == 2 && p[0] > 0 && p[1] > 0 ? (p[0], p[1]) : nil
    }

    static func table(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        // One with no cell of its own is in none.
        var cells: [String: (row: Int, column: Int)] = [:]
        for n in idea.nodes { cells[n.name] = cell(n.place) }
        let nodes = idea.nodes.filter { cells[$0.name] != nil }
        let columns = cells.values.map(\.column).max() ?? 1, rows = cells.values.map(\.row).max() ?? 1
        let pad = CGSize(width: size * 1.5, height: size * 0.95)
        let most = max(size * 6, min(size * 15, room.width / CGFloat(columns) - 2 * pad.width))
        var texts: [String: (StageText, CGSize)] = [:]
        var wide = [CGFloat](repeating: size * 4, count: columns), high = [CGFloat](repeating: size * 2.4, count: rows)
        for n in nodes {
            let c = cells[n.name]!
            var t = StageRenderer.wrap(n.text, size: c.row == 1 ? max(9, size * 0.8) : size, wide: most, face: c.row == 1 ? .quiet : c.column == 1 ? .strong : .plain,
                                       icon: n.icon)
            t.left = true
            let s = StageRenderer.size(t)
            texts[n.name] = (t, s)
            wide[c.column - 1] = max(wide[c.column - 1], s.width + 2 * pad.width)
            high[c.row - 1] = max(high[c.row - 1], s.height + 2 * pad.height)
        }
        // The columns that are compared are equally wide.
        if columns > 2, let most = wide.dropFirst().max() { for c in 1..<columns { wide[c] = most } }
        func x(_ c: Int) -> CGFloat { wide[..<c].reduce(0, +) }
        func y(_ r: Int) -> CGFloat { high[..<r].reduce(0, +) }
        let all = x(columns)
        for r in 1..<max(rows, 1) { b.extras.append(Extra(id: "r\(r)", shape: .rule([CGPoint(x: 0, y: y(r)), CGPoint(x: all, y: y(r))], head: false))) }
        for n in nodes {
            let c = cells[n.name]!, (t, s) = texts[n.name]!
            let r = CGRect(x: x(c.column - 1), y: y(c.row - 1), width: wide[c.column - 1], height: high[c.row - 1])
            b.nodes[n.name] = r.insetBy(dx: 3, dy: 3)
            b.texts[n.name] = t
            // All of a column begin on one line.
            b.extras.append(Extra(id: "t:" + n.name, shape: .label(CGRect(x: r.minX + pad.width, y: r.midY - s.height / 2, width: s.width, height: s.height), t), needs: [n.name], of: n.name, stands: true))
        }
        return b
    }

    // MARK: Timeline

    /// The pieces of a line that stops for each point on it: a point is a ring, and nothing runs
    /// through it.
    private static func between(_ points: [CGFloat], _ dot: CGFloat, from: CGFloat, to: CGFloat) -> [(CGFloat, CGFloat)] {
        zip([from] + points.map { $0 + dot / 2 + 3 }, points.map { $0 - dot / 2 - 3 } + [to]).map { ($0, $1) }
    }

    /// One after the other along a line, evenly: over it the time, under it what happened.
    static func timeline(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        let gap = size * 2.4, dot = size * 0.45, n = CGFloat(max(1, idea.nodes.count))
        let most = max(size * 5, min(size * 9, room.width / n - gap))
        let texts = idea.nodes.map { label($0.text, size: size, wide: most, icon: $0.icon) }
        let times = idea.nodes.map { n in n.place.map { label($0, size: max(9, size * 0.8), wide: most, face: .quiet) } }
        let step = (texts.map(\.size.width) + times.map { $0?.size.width ?? 0 }).max().map { $0 + gap } ?? gap
        for (i, n) in idea.nodes.enumerated() {
            let x = (CGFloat(i) + 0.5) * step, t = texts[i]
            let words = CGRect(x: x - t.size.width / 2, y: dot / 2 + size * 0.8, width: t.size.width, height: t.size.height)
            b.nodes[n.name] = words
            b.texts[n.name] = t.text
            b.extras.append(Extra(id: "t:" + n.name, shape: .label(words, t.text), needs: [n.name], of: n.name, stands: true))
            b.extras.append(Extra(id: "d:" + n.name, shape: .dot(at(CGSize(width: dot, height: dot), x, 0)), needs: [n.name], of: n.name))
            if let when = times[i] { b.extras.append(Extra(id: "w:" + n.name, shape: .label(at(when.size, x, -dot / 2 - size * 0.7 - when.size.height / 2), when.text), needs: [n.name], of: n.name)) }
        }
        // The line grows with what is told: it never waits in pieces for what comes later.
        for (i, (a, c)) in between(idea.nodes.indices.map { (CGFloat($0) + 0.5) * step }, dot, from: 0, to: step * n).enumerated() {
            b.extras.append(Extra(id: "line\(i)", shape: .rule([CGPoint(x: a, y: 0), CGPoint(x: c, y: 0)], head: false), needs: [idea.nodes[min(i, idea.nodes.count - 1)].name]))
        }
        return b
    }

    /// The same downwards: the time on the left of the line, what happened on its right.
    static func timelineDown(_ idea: StageIdea, size: CGFloat) -> StageBoard {
        var b = StageBoard()
        let gap = size * 1.4, dot = size * 0.45
        var y: CGFloat = 0, moments: [CGFloat] = []
        for n in idea.nodes {
            let t = label(n.text, size: size, wide: size * 18, icon: n.icon), when = n.place.map { label($0, size: max(9, size * 0.8), wide: size * 9, face: .quiet) }
            let h = max(t.size.height, when?.size.height ?? 0), middle = y + h / 2
            moments.append(middle)
            let words = CGRect(x: dot / 2 + size * 1.1, y: middle - t.size.height / 2, width: t.size.width, height: t.size.height)
            b.nodes[n.name] = words
            b.texts[n.name] = t.text
            b.extras.append(Extra(id: "t:" + n.name, shape: .label(words, t.text), needs: [n.name], of: n.name, stands: true))
            b.extras.append(Extra(id: "d:" + n.name, shape: .dot(at(CGSize(width: dot, height: dot), 0, middle)), needs: [n.name], of: n.name))
            if let when { b.extras.append(Extra(id: "w:" + n.name, shape: .label(CGRect(x: -dot / 2 - size * 1.1 - when.size.width, y: middle - when.size.height / 2, width: when.size.width, height: when.size.height), when.text), needs: [n.name], of: n.name)) }
            y += h + gap
        }
        for (i, (a, c)) in between(moments, dot, from: -size * 0.3, to: y - gap + size * 0.3).enumerated() where c > a {
            b.extras.append(Extra(id: "line\(i)", shape: .rule([CGPoint(x: 0, y: a), CGPoint(x: 0, y: c)], head: false), needs: [idea.nodes[min(i, idea.nodes.count - 1)].name]))
        }
        return b
    }

    // MARK: Cycle

    /// Round a ring in the order told, each leading to the next and the last to the first.
    static func cycle(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        let n = idea.nodes.count
        let cards = panels(idea.nodes, size: size, wide: size * 8)
        b.texts = cards.mapValues(\.text)
        let boxes = idea.nodes.map { cards[$0.name]!.size }
        func turn(_ i: CGFloat) -> CGFloat { -.pi / 2 + i / CGFloat(max(n, 1)) * 2 * .pi }
        // The smallest ring, as wide against its height as the room, on which all have room
        // between them for the way to the next.
        let flat = min(1.9, max(0.8, room.width / max(1, room.height)))
        var ry = size * 3
        func box(_ i: Int) -> CGRect { at(boxes[i], ry * flat * cos(turn(CGFloat(i))), ry * sin(turn(CGFloat(i)))) }
        let room = size * (idea.links.contains { $0.text != nil } ? 4.6 : 3.4)
        while n > 1, ry < size * 60, (0..<n).contains(where: { i in
            let a = box(i), c = box((i + 1) % n)
            return a.insetBy(dx: -room / 2, dy: -room / 2).intersects(c.insetBy(dx: -room / 2, dy: -room / 2))
        }) { ry += size * 0.5 }
        for (i, node) in idea.nodes.enumerated() { b.nodes[node.name] = box(i) }
        guard n > 1 else { return b }
        for i in 0..<n {
            let next = (i + 1) % n, from = idea.nodes[i].name, to = idea.nodes[next].name
            // Along the ring, the part of the way that lies in neither box.
            let points = (0...200).map { k -> CGPoint in
                let a = turn(CGFloat(i) + CGFloat(k) / 200)
                return CGPoint(x: ry * flat * cos(a), y: ry * sin(a))
            }
            let a = box(i).insetBy(dx: -1, dy: -1), c = box(next).insetBy(dx: -4, dy: -4)
            let free = points.filter { !a.contains($0) && !c.contains($0) }
            guard free.count > 1 else { continue }
            if let told = idea.links.firstIndex(where: { $0.from == from && $0.to == to }) { b.links[told] = free } else {
                b.extras.append(Extra(id: "k:\(from)>\(to)", shape: .line(free, head: true), needs: [from, to]))
            }
        }
        // One that leads somewhere else than to the next goes straight across the ring.
        for (i, l) in idea.links.enumerated() where b.links[i] == nil {
            guard let a = b.nodes[l.from], let c = b.nodes[l.to], l.from != l.to else { continue }
            b.links[i] = short([edge(of: a, toward: CGPoint(x: c.midX, y: c.midY)), edge(of: c, toward: CGPoint(x: a.midX, y: a.midY))], size)
        }
        tagged(&b, idea.links) { tag($0, size: size, wide: 9) }
        return b
    }

    // MARK: Layers

    /// Levels, the first told at the top, each as wide as the whole; a part whose place is a
    /// level lies inside it.
    static func layers(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        let names = Set(idea.nodes.map(\.name))
        let levels = idea.nodes.filter { $0.place.map { !names.contains($0) } ?? true }
        func inside(_ l: StageIdea.Node) -> [StageIdea.Node] {
            // What lies in something that lies in it is shown in the level too.
            var found: [StageIdea.Node] = [], look = [l.name]
            while !look.isEmpty {
                let next = idea.nodes.filter { n in n.name != l.name && n.place.map(look.contains) ?? false && !found.contains { $0.name == n.name } }
                found += next
                look = next.map(\.name)
            }
            return found
        }
        let pad = size * 1.4, gap = size * 0.7, most = max(size * 14, min(room.width, size * 40))
        // The names of the levels stand on the left under each other, what lies in them beside.
        let parts: [[StageIdea.Node]] = levels.map { inside($0) }, bare = parts.allSatisfy { $0.isEmpty }
        // With nothing beside them they have the whole level.
        let widest = size * (bare ? 18 : 10)
        let titles = levels.map { l in
            var t = StageRenderer.wrap(l.text, size: size, wide: widest, face: .plain, icon: l.icon)
            t.left = true
            return t
        }
        let named = titles.map { StageRenderer.size($0) }
        let column = pad + (named.map(\.width).max() ?? 0) + (bare ? 0 : size * 1.8)
        let small = panels(parts.flatMap { $0 }, size: size * 0.88, wide: size * 8)
        let one = small.values.map(\.size.width).max() ?? 0
        let fit = max(1, min(parts.map(\.count).max() ?? 1, Int((most - column - pad + gap) / (one + gap))))
        let wide = max(size * 14, column + pad + (bare ? 0 : CGFloat(fit) * (one + gap) - gap))
        func rows(_ list: [StageIdea.Node]) -> [[StageIdea.Node]] { stride(from: 0, to: list.count, by: fit).map { Array(list[$0..<min(list.count, $0 + fit)]) } }
        func high(_ row: [StageIdea.Node]) -> CGFloat { row.map { small[$0.name]!.size.height }.max() ?? 0 }
        // Every level is as high as the fullest one.
        func filled(_ lines: [[StageIdea.Node]]) -> CGFloat { lines.reduce(-gap) { $0 + high($1) + gap } }
        let tall = (levels.indices.map { max(named[$0].height, filled(rows(parts[$0]))) }.max() ?? 0) + 2 * size * 1.1
        for (i, l) in levels.enumerated() {
            let r = CGRect(x: 0, y: CGFloat(i) * (tall + gap), width: wide, height: tall), s = named[i]
            b.nodes[l.name] = r
            b.texts[l.name] = titles[i]
            b.extras.append(Extra(id: "a:" + l.name, shape: .area(r), needs: [l.name], of: l.name))
            b.extras.append(Extra(id: "t:" + l.name, shape: .label(CGRect(x: pad, y: r.midY - s.height / 2, width: s.width, height: s.height), titles[i]), needs: [l.name], of: l.name, stands: true))
            let lines = rows(parts[i])
            var top = r.midY - filled(lines) / 2
            for row in lines {
                for (k, n) in row.enumerated() {
                    let (t, s) = small[n.name]!
                    b.nodes[n.name] = CGRect(x: column + CGFloat(k) * (one + gap), y: top + (high(row) - s.height) / 2, width: s.width, height: s.height)
                    b.texts[n.name] = t
                }
                top += high(row) + gap
            }
        }
        return b
    }

    // MARK: Tree

    /// Each under (or beside) the kind it belongs to.
    static func tree(_ idea: StageIdea, size: CGFloat, across: Bool) -> StageBoard {
        var b = StageBoard()
        let names = idea.nodes.map(\.name)
        var over: [String: String] = [:]
        func leads(_ a: String, _ up: String) -> Bool {
            var n: String? = up
            while let m = n {
                if m == a { return true }
                n = over[m]
            }
            return false
        }
        for n in idea.nodes { if let p = n.place, names.contains(p), !leads(n.name, p) { over[n.name] = p } }
        for l in idea.links where over[l.to] == nil && !leads(l.to, l.from) { over[l.to] = l.from }
        let cards = panels(idea.nodes, size: size, wide: size * 9)
        b.texts = cards.mapValues(\.text)
        // Under each other their cards are flat, so the words in them can be large.
        let sizes = cards.mapValues { CGSize(width: $0.size.width, height: $0.size.height - (across ? size * 0.5 : 0)) }
        func deep(_ s: CGSize) -> CGFloat { across ? s.width : s.height }
        func wide(_ s: CGSize) -> CGFloat { across ? s.height : s.width }
        func level(_ n: String) -> Int { over[n].map { level($0) + 1 } ?? 0 }
        let count = (names.map(level).max() ?? 0) + 1
        let depths = (0..<count).map { l in names.filter { level($0) == l }.map { deep(sizes[$0]!) }.max() ?? 0 }
        let tags = idea.links.compactMap { l in tag(l, size: size, wide: 9).map { deep($0.1) + size } }.max() ?? 0
        let between = max(size * 2.8, tags + size * 0.9)
        // Under each other they stand closer than side by side: more fit at a size that reads well.
        let beside = size * (across ? 0.5 : 1.3)
        /// Places what is under `n` from `start` on; returns where it ends.
        func put(_ n: String, _ l: Int, _ start: CGFloat) -> CGFloat {
            let under = names.filter { over[$0] == n }, mine = wide(sizes[n]!)
            var end = start
            for (i, u) in under.enumerated() { end = put(u, l + 1, end + (i == 0 ? 0 : beside)) }
            let first = under.first.flatMap { b.nodes[$0] }, last = under.last.flatMap { b.nodes[$0] }
            var middle = start + mine / 2
            if let first, let last { middle = across ? (first.midY + last.midY) / 2 : (first.midX + last.midX) / 2 }
            if middle - mine / 2 < start {
                // Wider than all that is under it: that moves to its middle.
                let d = start + mine / 2 - middle
                func shift(_ n: String) {
                    b.nodes[n] = b.nodes[n]!.offsetBy(dx: across ? 0 : d, dy: across ? d : 0)
                    for u in names where over[u] == n { shift(u) }
                }
                under.forEach(shift)
                middle += d
                end += d
            }
            let at = depths[..<l].reduce(0, +) + CGFloat(l) * between + (across ? 0 : depths[l] / 2)
            let s = sizes[n]!
            b.nodes[n] = across ? CGRect(x: at, y: middle - s.height / 2, width: s.width, height: s.height)
                : CGRect(x: middle - s.width / 2, y: at - s.height / 2, width: s.width, height: s.height)
            return max(end, middle + mine / 2)
        }
        var start: CGFloat = 0
        for root in names where over[root] == nil { start = put(root, 0, start) + beside * 2 }
        for n in names {
            guard let p = over[n], let a = b.nodes[p], let c = b.nodes[n] else { continue }
            // Out of the middle of the upper one, along a shared line, to this one.
            let points: [CGPoint]
            if across {
                let turn = c.minX - between * 0.4
                points = [CGPoint(x: a.maxX, y: a.midY), CGPoint(x: turn, y: a.midY), CGPoint(x: turn, y: c.midY), CGPoint(x: c.minX, y: c.midY)]
            } else {
                let turn = depths[..<level(n)].reduce(0, +) + (CGFloat(level(n)) - 0.4) * between
                points = [CGPoint(x: a.midX, y: a.maxY), CGPoint(x: a.midX, y: turn), CGPoint(x: c.midX, y: turn), CGPoint(x: c.midX, y: c.minY)]
            }
            if let told = idea.links.firstIndex(where: { $0.from == p && $0.to == n }) { b.links[told] = points } else {
                b.extras.append(Extra(id: "k:\(p)>\(n)", shape: .line(points, head: false), needs: [p, n]))
            }
        }
        // A connection that makes no kind of another: straight from edge to edge.
        for (i, l) in idea.links.enumerated() where b.links[i] == nil {
            guard let a = b.nodes[l.from], let c = b.nodes[l.to], l.from != l.to else { continue }
            b.links[i] = [edge(of: a, toward: CGPoint(x: c.midX, y: c.midY)), edge(of: c, toward: CGPoint(x: a.midX, y: a.midY))]
        }
        tagged(&b, idea.links) { tag($0, size: size, wide: 9) }
        return b
    }

    // MARK: Chart

    /// Amounts as bars; with an x axis, as one line through them in the order told.
    static func chart(_ idea: StageIdea, size: CGFloat, room: CGSize) -> StageBoard {
        let amounts = idea.nodes.compactMap { n in idea.values.last { $0.name == n.name }.map { (n, $0) } }
        let x = idea.axes.first { $0.way == .x }, y = idea.axes.first { $0.way == .y }
        return x == nil ? bars(idea, amounts, y, size: size, room: room) : curve(idea, amounts, x!, y, size: size, room: room)
    }

    /// Each lying bar has its words before it and its amount after it, so long names are read.
    private static func bars(_ idea: StageIdea, _ amounts: [(StageIdea.Node, StageIdea.Value)], _ y: StageIdea.Axis?, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        let texts = idea.nodes.map { n in label(n.text, size: size, wide: size * 11, icon: n.icon) }
        let names = (texts.map(\.size.width).max() ?? 0) + size
        let written = amounts.map { StageRenderer.width($0.1.written, size: size) }.max() ?? 0
        let least = min(0, amounts.map(\.1.number).min() ?? 0), most = max(0, amounts.map(\.1.number).max() ?? 0)
        let long = min(size * 30, max(size * 9, room.width - names - written - size * 1.2))
        let unit = most - least > 0 ? long / CGFloat(most - least) : 0
        let zero = names - CGFloat(least) * unit
        var top: CGFloat = 0
        for (n, t) in zip(idea.nodes, texts) {
            let h = max(size * 1.5, t.size.height)
            let words = CGRect(x: names - size - t.size.width, y: top + (h - t.size.height) / 2, width: t.size.width, height: t.size.height)
            b.extras.append(Extra(id: "t:" + n.name, shape: .label(words, t.text), needs: [n.name], of: n.name, stands: true))
            b.texts[n.name] = t.text
            b.nodes[n.name] = words
            if let v = amounts.first(where: { $0.0.name == n.name })?.1 {
                let w = max(2, abs(CGFloat(v.number)) * unit), high = max(6, size * 0.5)
                let bar = CGRect(x: v.number < 0 ? zero - w : zero, y: top + (h - high) / 2, width: w, height: high)
                b.extras.append(Extra(id: "b:" + n.name, shape: .bar(bar), needs: [n.name, "=" + n.name], of: n.name))
                let (vt, vs) = label(v.written, size: size, wide: size * 14)
                let place = CGRect(x: v.number < 0 ? zero + size * 0.4 : bar.maxX + size * 0.4, y: top + (h - vs.height) / 2, width: vs.width, height: vs.height)
                b.extras.append(Extra(id: "v:" + n.name, shape: .label(place, vt), needs: [n.name, "=" + n.name], of: n.name))
                b.nodes[n.name] = words.union(bar)
            }
            top += h + size
        }
        top -= size
        // Where some are less than nothing, a line shows where nothing is.
        if least < 0 { b.extras.append(Extra(id: "zero", shape: .rule([CGPoint(x: zero, y: -size * 0.3), CGPoint(x: zero, y: top + size * 0.3)], head: false))) }
        if let name = y?.name, !name.isEmpty {
            let (t, s) = label(name, size: max(9, size * 0.8), wide: long, face: .quiet)
            b.extras.append(Extra(id: "yn", shape: .label(CGRect(x: zero, y: -size * 0.6 - s.height, width: s.width, height: s.height), t)))
        }
        return b
    }

    private static func curve(_ idea: StageIdea, _ amounts: [(StageIdea.Node, StageIdea.Value)], _ x: StageIdea.Axis, _ y: StageIdea.Axis?, size: CGFloat, room: CGSize) -> StageBoard {
        var b = StageBoard()
        let small = max(9, size * 0.8), dot = size * 0.45
        let texts = idea.nodes.map { label($0.text, size: small, wide: size * 6, face: .quiet, icon: $0.icon) }
        let values = idea.nodes.map { n in amounts.first { $0.0.name == n.name }.map { ($0.1, label($0.1.written, size: small, wide: size * 12)) } }
        // Every point has room for its words and its amount.
        let cell = zip(texts, values).map { max($0.size.width, $1?.1.size.width ?? 0) }.max().map { $0 + size * 0.7 } ?? size
        let step = max(cell, min(size * 7, room.width / CGFloat(max(1, idea.nodes.count))))
        let high = min(size * 14, max(size * 6, room.height - size * 7))
        // From zero: an amount twice as large stands twice as high.
        let least = min(0, amounts.map(\.1.number).min() ?? 0), most = max(0, amounts.map(\.1.number).max() ?? 0)
        let unit = most - least > 0 ? high / CGFloat(most - least) : 0
        func up(_ v: Double) -> CGFloat { high - CGFloat(v - least) * unit }
        let wide = step * CGFloat(idea.nodes.count)
        var before: (String, CGPoint)?
        for (i, n) in idea.nodes.enumerated() {
            let at0 = step * (CGFloat(i) + 0.5), t = texts[i]
            let words = CGRect(x: at0 - t.size.width / 2, y: high + size * 0.4, width: t.size.width, height: t.size.height)
            b.extras.append(Extra(id: "t:" + n.name, shape: .label(words, t.text), needs: [n.name], of: n.name, stands: true))
            b.texts[n.name] = t.text
            b.nodes[n.name] = words
            guard let (v, vt) = values[i] else { continue }
            let p = CGPoint(x: at0, y: up(v.number))
            b.nodes[n.name] = at(CGSize(width: dot, height: dot), p.x, p.y)
            if let before {
                // From the edge of one ring to the edge of the next.
                let long = max(1, hypot(p.x - before.1.x, p.y - before.1.y)), k = min(0.4, (dot / 2 + 3) / long)
                let d = CGPoint(x: (p.x - before.1.x) * k, y: (p.y - before.1.y) * k)
                b.extras.append(Extra(id: "k:" + n.name, shape: .line([CGPoint(x: before.1.x + d.x, y: before.1.y + d.y), CGPoint(x: p.x - d.x, y: p.y - d.y)], head: false), needs: [before.0, "=" + before.0, n.name, "=" + n.name]))
            }
            b.extras.append(Extra(id: "d:" + n.name, shape: .dot(at(CGSize(width: dot, height: dot), p.x, p.y)), needs: [n.name, "=" + n.name], of: n.name))
            // Over the point, or under it where the line comes down from the left.
            let next = values.indices.contains(i + 1) ? values[i + 1].map { up($0.0.number) } : nil
            let dips = (before?.1.y ?? p.y) < p.y && (next ?? p.y) < p.y && p.y + dot + vt.size.height < high
            let place = at(vt.size, p.x, dips ? p.y + dot / 2 + vt.size.height / 2 + size * 0.3 : p.y - dot / 2 - vt.size.height / 2 - size * 0.3)
            b.extras.append(Extra(id: "v:" + n.name, shape: .label(place, vt.text), needs: [n.name, "=" + n.name], of: n.name))
            before = (n.name, p)
        }
        b.extras.append(Extra(id: "x", shape: .rule([CGPoint(x: 0, y: up(0)), CGPoint(x: wide, y: up(0))], head: false)))
        let foot = high + size * 0.4 + (texts.map(\.size.height).max() ?? 0) + size * 0.3
        // Its ends are said only when the points do not say them.
        let ends = [x.low, x.high].filter { e in !e.isEmpty && !idea.nodes.contains { $0.text == e } }
        let words = ([x.name].compactMap { $0 } + (ends.isEmpty ? [] : [ends.joined(separator: " to ")])).filter { !$0.isEmpty }.joined(separator: ": ")
        if !words.isEmpty {
            let (t, s) = label(words, size: small, wide: wide, face: .quiet)
            b.extras.append(Extra(id: "xn", shape: .label(CGRect(x: wide / 2 - s.width / 2, y: foot, width: s.width, height: s.height), t)))
        }
        if let name = y?.name, !name.isEmpty {
            let (t, s) = label(name, size: small, wide: wide, face: .quiet)
            b.extras.append(Extra(id: "yn", shape: .label(CGRect(x: 0, y: -size * 2 - s.height, width: s.width, height: s.height), t)))
        }
        return b
    }
}
