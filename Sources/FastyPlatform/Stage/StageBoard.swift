import CoreGraphics
import Foundation

/// A drawn idea as it is told (STAGE_PLAN 3.2, VISUAL_PLAN 3.3): what kind of picture it is, what
/// the parts are, which belong together and what connects to what. Never where anything goes:
/// `StageBoard` works that out.
public struct StageIdea: Sendable, Equatable {
    /// There is something to draw: its parts, or the two questions of a matrix, whose fields
    /// say something before anything lies in them.
    public var stands: Bool { !nodes.isEmpty || (kind == .matrix && !axes.isEmpty) }

    public enum Kind: String, Sendable, Equatable, CaseIterable {
        /// Steps and causes.
        case flow
        /// Two questions asked of the same thing.
        case matrix
        /// Several things compared on the same points.
        case table
        /// What happened when.
        case timeline
        /// What comes round again.
        case cycle
        /// What rests on or lies inside what.
        case layers
        /// Amounts.
        case chart
        /// Kinds, and kinds of kinds.
        case tree
    }

    public struct Node: Sendable, Equatable {
        public var name: String
        public var text: String
        /// Where it belongs, as its kind of picture says it: a group, a field, a cell, a date, a
        /// level, the kind above it.
        public var place: String?
        public var tone: StageTone
        public var icon: String?
        public init(name: String, text: String, place: String? = nil, tone: StageTone = .plain, icon: String? = nil) {
            self.name = name
            self.text = text
            self.place = place
            self.tone = tone
            self.icon = icon
        }
    }

    public struct Link: Sendable, Equatable {
        public var from: String
        public var to: String
        public var text: String?
        public var tone: StageTone
        public init(from: String, to: String, text: String? = nil, tone: StageTone = .plain) {
            self.from = from
            self.to = to
            self.text = text
            self.tone = tone
        }
    }

    /// One direction of a matrix or a chart: what its two ends are, and what it asks.
    public struct Axis: Sendable, Equatable {
        public enum Way: String, Sendable, Equatable { case x, y }
        public var way: Way
        public var low: String
        public var high: String
        public var name: String?
        public init(_ way: Way, low: String, high: String, name: String? = nil) {
            self.way = way
            self.low = low
            self.high = high
            self.name = name
        }
    }

    /// An amount, and where it is from. Nil: it is an example.
    public struct Value: Sendable, Equatable {
        public var name: String
        public var number: Double
        public var unit: String?
        public var source: String?
        public init(name: String, number: Double, unit: String? = nil, source: String? = nil) {
            self.name = name
            self.number = number
            self.unit = unit
            self.source = source
        }

        /// As it is written: no more digits than it has.
        public var written: String {
            let n = number.formatted(.number.precision(.fractionLength(0...2)))
            guard let unit, !unit.isEmpty else { return n }
            if ["$", "€", "£", "¥", "₹"].contains(unit) { return unit + n }
            return unit.count == 1 && !unit.first!.isLetter ? n + unit : n + " " + unit
        }
    }

    public var kind: Kind
    public var title: String?
    public var axes: [Axis]
    public var values: [Value]
    public var nodes: [Node]
    public var links: [Link]
    public init(kind: Kind = .flow, title: String? = nil, axes: [Axis] = [], values: [Value] = [], nodes: [Node] = [], links: [Link] = []) {
        self.kind = kind
        self.title = title
        self.axes = axes
        self.values = values
        self.nodes = nodes
        self.links = links
    }

    /// What stands under a chart: where its amounts are from, or that they are examples.
    var footing: String? {
        guard kind == .chart, !values.isEmpty else { return nil }
        let from = values.compactMap(\.source).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let made = values.contains { $0.source == nil }
        if from.isEmpty { return "Example amounts" }
        return "Source: " + from.joined(separator: ", ") + (made ? "; the rest are examples" : "")
    }
}

/// The places of a drawn idea's parts: in layers along the connections, so what follows from
/// what reads in one direction; parts that belong together stay together. As large as the room
/// allows. Pure: the same idea in the same room is always the same drawing.
public struct StageBoard: Sendable, Equatable {
    public var nodes: [String: CGRect] = [:]
    public var texts: [String: StageText] = [:]
    public var groups: [(name: String, rect: CGRect, text: StageText)] = []
    /// By the link's place in the idea: the points it runs through, and its words' place.
    public var links: [Int: [CGPoint]] = [:]
    public var tags: [Int: (rect: CGRect, text: StageText)] = [:]
    /// What else a kind of picture draws, each thing with the parts it needs: it shows when
    /// they were told. With none it is the picture's ground, there from its beginning.
    public struct Extra: Equatable, Sendable {
        public var id: String
        public var shape: StageMark.Shape
        public var needs: [String] = []
        /// It has the tone of this part.
        public var of: String?
        /// It stands for the part: the part has no panel of its own.
        public var stands = false
    }
    public var extras: [Extra] = []
    /// A label had no place on its own line.
    var loose = false

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.nodes == b.nodes && a.texts == b.texts && a.links == b.links && a.groups.map(\.rect) == b.groups.map(\.rect) && a.extras == b.extras
            && a.tags.mapValues(\.rect) == b.tags.mapValues(\.rect)
    }

    /// The sizes the words are tried at, the largest first.
    static let sizes: [CGFloat] = [28, 26, 24, 22, 21, 20, 19, 18, 17, 16, 15, 14, 13, 12, 10.5, 9]
    /// Words are as large as they read well from where one sits, and no larger where there is more
    /// room: that stays empty, between the parts and round the whole.
    static func largest(in room: CGRect) -> CGFloat { min(28, max(16, room.height / 24)) }
    /// Kept free between the edge of the board and what is on it.
    static let border: CGFloat = 40

    /// The whole picture in `room`: its name over it, where its amounts are from under it, its
    /// parts between.
    public static func layout(_ idea: StageIdea, in room: CGRect) -> StageBoard {
        guard idea.stands, room.width > 0, room.height > 0 else { return StageBoard() }
        let border = min(border, room.width / 12, room.height / 12)
        var inner = room.insetBy(dx: border, dy: border)
        var name: StageText?, foot: StageText?
        if let title = idea.title, !title.isEmpty {
            let t = StageRenderer.balanced(title, size: largest(in: room) * 1.2, wide: inner.width, face: .title)
            let h = StageRenderer.size(t).height + t.size * 1.7
            inner = CGRect(x: inner.minX, y: inner.minY + h, width: inner.width, height: inner.height - h)
            name = t
        }
        if let source = idea.footing {
            let t = StageRenderer.wrap(source, size: 14, wide: inner.width, face: .quiet)
            inner.size.height -= StageRenderer.size(t).height + 24
            foot = t
        }
        guard inner.width > 0, inner.height > 0 else { return StageBoard() }
        var board = parts(idea, in: inner)
        let all = board.extent, middle = board.middle
        // Its name and its source stand with it, not at the edges of the room.
        if let name {
            let s = StageRenderer.size(name)
            board.extras.append(Extra(id: "title", shape: .label(CGRect(x: middle - s.width / 2, y: all.minY - name.size * 1.7 - s.height, width: s.width, height: s.height), name)))
        }
        if let foot {
            let s = StageRenderer.size(foot)
            board.extras.append(Extra(id: "source", shape: .label(CGRect(x: middle - s.width / 2, y: all.maxY + 24, width: s.width, height: s.height), foot)))
        }
        return board
    }

    /// All it draws lies in here.
    public var extent: CGRect {
        // By their edges: a union rounds, and would come out another way in another order.
        let all = Array(nodes.values) + groups.map(\.rect) + tags.values.map(\.rect) + links.values.joined().map { CGRect(origin: $0, size: .zero) }
            + extras.map(\.shape.frame).filter { !$0.isNull }
        guard let left = all.map(\.minX).min(), let top = all.map(\.minY).min(), let right = all.map(\.maxX).max(), let foot = all.map(\.maxY).max() else { return .null }
        return CGRect(x: left, y: top, width: right - left, height: foot - top)
    }

    /// What stands over and under it is centred on this: the cross of a matrix, else its middle.
    public var middle: CGFloat { extras.first { $0.id == "h1" }?.shape.frame.midX ?? extent.midX }

    private static func parts(_ idea: StageIdea, in room: CGRect) -> StageBoard {
        switch idea.kind {
        case .flow: return flow(idea, in: room)
        case .tree: return fitted(in: room) { size in [true, false].map { tree(idea, size: size, across: $0) } }
        case .matrix: return fitted(in: room) { [matrix(idea, size: $0, room: room.size)] }
        case .table: return fitted(in: room) { [table(idea, size: $0, room: room.size)] }
        case .timeline:
            // Along the screen, as time is read; down it only when the words need the width.
            return fitted(in: room) { size in
                let along = timeline(idea, size: size, room: room.size)
                return [along.extent.width <= room.width ? along : timelineDown(idea, size: size)]
            }
        case .cycle: return fitted(in: room) { [cycle(idea, size: $0, room: room.size)] }
        case .layers: return fitted(in: room) { [layers(idea, size: $0, room: room.size)] }
        case .chart: return fitted(in: room) { [chart(idea, size: $0, room: room.size)] }
        }
    }

    /// How often connections run over each other: crossing, or one along another they have no
    /// part in common with.
    static func tangles(_ board: StageBoard, _ links: [StageIdea.Link]) -> Int {
        let ways = board.links.sorted { $0.key < $1.key }
        var n = 0
        for (k, (i, a)) in ways.enumerated() {
            for (j, b) in ways[(k + 1)...] where links.indices.contains(i) && links.indices.contains(j) {
                let apart = Set([links[i].from, links[i].to]).isDisjoint(with: [links[j].from, links[j].to])
                for (p, q) in zip(a, a.dropFirst()) { for (r, s) in zip(b, b.dropFirst()) where meet(p, q, r, s, along: apart) { n += 1 } }
            }
        }
        return n
    }

    private static func meet(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint, _ s: CGPoint, along: Bool) -> Bool {
        func side(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        let long = max(0.001, hypot(q.x - p.x, q.y - p.y)), other = max(0.001, hypot(s.x - r.x, s.y - r.y))
        // How far each end is from the other's line.
        let d = [side(p, q, r) / long, side(p, q, s) / long, side(r, s, p) / other, side(r, s, q) / other]
        if d[0] * d[1] < 0, d[2] * d[3] < 0 { return d.allSatisfy { abs($0) > 0.5 } }
        guard along, abs(d[0]) < 2, abs(d[1]) < 2 else { return false }
        func at(_ c: CGPoint) -> CGFloat { ((c.x - p.x) * (q.x - p.x) + (c.y - p.y) * (q.y - p.y)) / long }
        return min(long, max(at(r), at(s))) - max(0, min(at(r), at(s))) > 4
    }

    /// Of the arrangements `make` gives at each size of words, the largest that fits, and of
    /// those the one whose shape is nearest to the room's. One whose connections run over each
    /// other gives way to one with fewer such places, also when its words are a little smaller.
    /// None fits: the one that is least too large, drawn smaller.
    private static func fitted(in room: CGRect, links: [StageIdea.Link] = [], _ make: (CGFloat) -> [StageBoard]) -> StageBoard {
        func over(_ s: CGSize) -> CGFloat { max(s.width / room.width, s.height / room.height) }
        var least: StageBoard?
        var chosen: (board: StageBoard, size: CGFloat, tangles: Int)?, first: CGFloat = 0
        for size in sizes where size <= largest(in: room) && size >= first * 0.7 {
            var best: (board: StageBoard, off: CGFloat, tangles: Int)?
            for b in make(size) {
                let s = b.extent.size
                if least.map({ (b.loose ? 1 : 0, over(s)) < ($0.loose ? 1 : 0, over($0.extent.size)) }) ?? true { least = b }
                guard !b.loose, over(s) <= 1 else { continue }
                let off = abs(log((s.width / max(1, s.height)) / (room.width / room.height)))
                let tangles = links.isEmpty ? 0 : tangles(b, links)
                if best.map({ (tangles, off) < ($0.tangles, $0.off) }) ?? true { best = (b, off, tangles) }
            }
            guard let best else { continue }
            if first == 0 { first = size }
            if chosen.map({ best.tangles < $0.tangles }) ?? true { chosen = (best.board, size, best.tangles) }
            if chosen?.tangles == 0 { break }
        }
        if let chosen {
            // What is left of the room is used too, as far as the words read well.
            let k = min(1 / over(chosen.board.extent.size), largest(in: room) / chosen.size)
            return (k > 1.01 ? chosen.board.scaled(k) : chosen.board).centred(in: room)
        }
        guard let least else { return StageBoard() }
        let k = over(least.extent.size)
        return (k > 1 ? least.scaled(1 / k) : least).centred(in: room)
    }

    private func centred(in room: CGRect) -> StageBoard {
        let e = extent
        // By its cross, where it has one and there is room for that: its name stands over it.
        let x = min(room.maxX - e.maxX, max(room.minX - e.minX, room.midX - middle))
        return moved(CGPoint(x: x, y: room.midY - e.midY))
    }

    private static func flow(_ idea: StageIdea, in room: CGRect) -> StageBoard {
        // A long row of steps, one after the other, also goes in lines, there and back.
        let folds = [0] + (3...6).filter { $0 < idea.nodes.count }
        let ways = (idea.nodes.contains { $0.place != nil } ? [true, false] : [true]).flatMap { inner in folds.map { (inner, $0) } }
        // Along or down, for the whole and inside the groups.
        return fitted(in: room, links: idea.links) { size in
            [true, false].flatMap { across in ways.map { arrange(idea, size: size, across: across, innerAcross: $0.0, fold: $0.1) } }
        }
    }

    private func moved(_ d: CGPoint) -> StageBoard { mapped { CGPoint(x: $0.x + d.x, y: $0.y + d.y) } size: { $0 } }
    private func scaled(_ k: CGFloat) -> StageBoard { mapped { CGPoint(x: $0.x * k, y: $0.y * k) } size: { $0 * k } }

    private func mapped(_ f: @escaping (CGPoint) -> CGPoint, size: (CGFloat) -> CGFloat) -> StageBoard {
        func r(_ r: CGRect) -> CGRect {
            let a = f(r.origin)
            return CGRect(x: a.x, y: a.y, width: size(r.width), height: size(r.height))
        }
        func t(_ t: StageText) -> StageText {
            var t = t
            t.size = size(t.size)
            return t
        }
        var b = self
        b.nodes = nodes.mapValues(r)
        b.texts = texts.mapValues(t)
        b.groups = groups.map { ($0.name, r($0.rect), t($0.text)) }
        b.links = links.mapValues { $0.map(f) }
        b.tags = tags.mapValues { (r($0.rect), t($0.text)) }
        b.extras = extras.map { e in
            var e = e
            e.shape = e.shape.mapped(f, size(1))
            return e
        }
        return b
    }

    // MARK: - Groups first, then the whole

    /// The space inside a card.
    static func pad(_ size: CGFloat) -> CGSize { CGSize(width: size * 1.3, height: size * 0.8) }

    /// A part's words and the size of its card.
    static func panel(_ n: StageIdea.Node, size: CGFloat, wide: CGFloat) -> (StageText, CGSize) {
        let t = StageRenderer.wrap(n.text, size: size, wide: wide, face: .plain, icon: n.icon)
        let s = StageRenderer.size(t), pad = pad(size)
        return (t, CGSize(width: max(s.width + 2 * pad.width, size * 4.5), height: s.height + 2 * pad.height))
    }

    /// The cards of parts that stand as equals: all as wide as the widest, and as high as the
    /// highest while none is long.
    static func panels(_ nodes: [StageIdea.Node], size: CGFloat, wide: CGFloat) -> [String: (text: StageText, size: CGSize)] {
        let own = nodes.map { ($0.name, panel($0, size: size, wide: wide)) }
        let width = own.map(\.1.1.width).max() ?? 0, height = own.map(\.1.1.height).max() ?? 0
        let short = own.allSatisfy { $0.1.0.lines.count < 3 }
        return Dictionary(own.map { ($0.0, ($0.1.0, CGSize(width: width, height: short ? height : $0.1.1.height))) }, uniquingKeysWith: { a, _ in a })
    }

    /// Words on a connection.
    static func tag(_ l: StageIdea.Link, size: CGFloat, wide: CGFloat = 11) -> (StageText, CGSize)? {
        guard let text = l.text, !text.isEmpty else { return nil }
        let small = max(size * 0.8, 9), t = StageRenderer.wrap(text, size: small, wide: small * wide, face: .quiet)
        return (t, StageRenderer.size(t))
    }

    /// The whole at one text size, its upper left at zero.
    private static func arrange(_ idea: StageIdea, size: CGFloat, across: Bool, innerAcross: Bool, fold: Int) -> StageBoard {
        var board = StageBoard()
        let cards = panels(idea.nodes, size: size, wide: size * 10)
        board.texts = cards.mapValues(\.text)
        let sizes = cards.mapValues(\.size)
        let groupOf = Dictionary(idea.nodes.map { ($0.name, $0.place) }, uniquingKeysWith: { a, _ in a })
        func tag(_ l: StageIdea.Link) -> (StageText, CGSize)? { Self.tag(l, size: size) }
        // The things of the whole: a part alone, or a group as one thing. In the order they were told.
        var things: [String] = [], inside: [String: [String]] = [:]
        for n in idea.nodes {
            let key = n.place.map { "g:" + $0 } ?? "n:" + n.name
            if inside[key] == nil { things.append(key) }
            inside[key, default: []].append(n.name)
        }
        func key(_ name: String) -> String { (groupOf[name] ?? nil).map { "g:" + $0 } ?? "n:" + name }
        var innerOf: [String: Layers] = [:]
        var thingSize: [String: CGSize] = [:]
        let gap = size * 2.6
        for t in things {
            guard t.hasPrefix("g:"), let members = inside[t] else {
                thingSize[t] = sizes[inside[t]![0]]
                continue
            }
            let edges = idea.links.enumerated().filter { members.contains($0.element.from) && members.contains($0.element.to) }
                .map { Layers.Edge(id: $0.offset, from: $0.element.from, to: $0.element.to, tag: tag($0.element)?.1) }
            let inner = Layers.make(members, sizes, edges, across: innerAcross, gap: gap, fold: fold)
            innerOf[t] = inner
            let name = StageRenderer.wrap(String(t.dropFirst(2)), size: size * 0.78, wide: max(inner.size.width, size * 8), face: .quiet)
            let named = StageRenderer.size(name)
            thingSize[t] = CGSize(width: max(inner.size.width, named.width) + 2 * 16, height: inner.size.height + named.height + 12 + 12 + 16)
            board.groups.append((String(t.dropFirst(2)), .zero, name))
        }
        /// How far a part stands beside the middle of its group: its connections leave there.
        func beside(_ n: String) -> CGFloat {
            guard let inner = innerOf[key(n)], let r = inner.places[n] else { return 0 }
            return across ? r.midY - inner.size.height / 2 + (thingSize[key(n)]!.height / 2 - 16 - inner.size.height / 2) : r.midX - inner.size.width / 2
        }
        let edges = idea.links.enumerated().filter { key($0.element.from) != key($0.element.to) && groupOf[$0.element.from] != nil && groupOf[$0.element.to] != nil }
            .map { i, l in Layers.Edge(id: i, from: key(l.from), to: key(l.to), tag: tag(l)?.1, out: beside(l.from), into: beside(l.to), grouped: innerOf[key(l.from)] != nil || innerOf[key(l.to)] != nil) }
        let outer = Layers.make(things, thingSize, edges, across: across, gap: gap * 1.25, fold: fold)
        var via = outer.via, whole = outer.whole
        for t in things {
            let r = outer.places[t]!
            guard let inner = innerOf[t], let g = board.groups.firstIndex(where: { "g:" + $0.name == t }) else {
                board.nodes[inside[t]![0]] = r
                continue
            }
            board.groups[g].rect = r
            let named = StageRenderer.size(board.groups[g].text)
            let at = CGPoint(x: r.midX - inner.size.width / 2, y: r.minY + 12 + named.height + 12)
            for (n, p) in inner.places { board.nodes[n] = p.offsetBy(dx: at.x, dy: at.y) }
            whole.formUnion(inner.whole)
            for (id, points) in inner.via { via[id] = points.map { CGPoint(x: $0.x + at.x, y: $0.y + at.y) } }
        }
        // The connections, from edge to edge.
        var used = Set<String>()
        for (i, l) in idea.links.enumerated() {
            guard let a = board.nodes[l.from], let b = board.nodes[l.to], l.from != l.to else { continue }
            func others(_ mine: String) -> [CGRect] { board.nodes.filter { $0.key != mine }.map(\.value) }
            var between = via[i] ?? []
            // Its way is known from edge to edge; only a part inside a group is a little farther.
            if whole.contains(i), between.count > 1 {
                func reach(_ name: String, _ r: CGRect, from p: CGPoint) -> CGPoint {
                    let q = across ? CGPoint(x: p.x < r.midX ? r.minX : r.maxX, y: p.y) : CGPoint(x: p.x, y: p.y < r.midY ? r.minY : r.maxY)
                    return others(name).contains { crosses(p, q, $0) } ? p : q
                }
                if key(l.from) != key(l.to), !outer.round.contains(i) {
                    between[0] = reach(l.from, a, from: between[0])
                    between[between.count - 1] = reach(l.to, b, from: between[between.count - 1])
                }
                board.links[i] = short(between, size)
                continue
            }
            // An end that would run over another part of its group begins at the group's edge.
            func end(_ name: String, _ r: CGRect, toward p: CGPoint) -> CGRect {
                guard key(l.from) != key(l.to), let g = board.groups.first(where: { "g:" + $0.name == key(name) })?.rect else { return r }
                let from = edge(of: r, toward: p), out = edge(of: g, toward: p)
                return others(name).contains { crosses(from, out, $0) } ? g : r
            }
            let first = between.first ?? CGPoint(x: b.midX, y: b.midY), last = between.last ?? CGPoint(x: a.midX, y: a.midY)
            let ra = end(l.from, a, toward: first), rb = end(l.to, b, toward: last)
            // Two connections between the same two parts run side by side.
            let pair = [l.from, l.to].sorted().joined(separator: "\u{1}")
            let beside: CGFloat = used.insert(pair).inserted ? 0 : size * 0.8
            var points = [edge(of: ra, toward: between.first ?? CGPoint(x: rb.midX, y: rb.midY))] + between
                + [edge(of: rb, toward: between.last ?? CGPoint(x: ra.midX, y: ra.midY))]
            if beside > 0 { points = points.map { across ? CGPoint(x: $0.x, y: $0.y + beside) : CGPoint(x: $0.x + beside, y: $0.y) } }
            board.links[i] = short(points, size)
        }
        tagged(&board, idea.links) { tag($0) }
        return board
    }

    /// A way ends just before what it leads to.
    static func short(_ points: [CGPoint], _ size: CGFloat) -> [CGPoint] {
        var out = points.reduce(into: [CGPoint]()) { if let l = $0.last, hypot(l.x - $1.x, l.y - $1.y) < 0.5 { return } else { $0.append($1) } }
        guard out.count > 1 else { return points }
        let a = out[out.count - 2], b = out[out.count - 1], long = hypot(b.x - a.x, b.y - a.y), back = min(size * 0.28, long / 3)
        out[out.count - 1] = CGPoint(x: b.x - (b.x - a.x) / long * back, y: b.y - (b.y - a.y) / long * back)
        return out
    }

    /// Words on the connections: close beside their own line, over no part, no line and no other
    /// words. The same words on several connections of one part are written once, where these
    /// begin (or end).
    static func tagged(_ board: inout StageBoard, _ links: [StageIdea.Link], _ tag: (StageIdea.Link) -> (StageText, CGSize)?) {
        var written = Set<String>()
        var lines = Array(board.links.values)
        for e in board.extras { if case .line(let p, _) = e.shape { lines.append(p) } }
        // Nor on the frame of a group.
        for r in board.groups.map(\.rect) {
            lines.append([r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), r.origin])
        }
        let pieces = lines.flatMap { zip($0, $0.dropFirst()) }
        for (i, l) in links.enumerated() {
            guard let points = board.links[i], points.count > 1, let (text, s) = tag(l) else { continue }
            let same = links.filter { $0.text == l.text }
            let out = same.filter { $0.from == l.from }.count > 1, into = same.filter { $0.to == l.to }.count > 1
            if out || into, !written.insert((l.text ?? "") + "\u{1}" + (out ? l.from : "\u{1}" + l.to)).inserted { continue }
            let taken = Array(board.nodes.values) + board.tags.values.map(\.rect)
            // Where the way is its own: at the middle of its straight pieces, the longest first,
            // and one that shares its beginning with others at its end.
            typealias Spot = (at: CGPoint, along: CGPoint)
            let straight = zip(points, points.dropFirst()).map { a, b -> (Spot, CGFloat) in
                let long = max(0.001, hypot(b.x - a.x, b.y - a.y))
                return ((CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), CGPoint(x: (b.x - a.x) / long, y: (b.y - a.y) / long)), long)
            }
            let fans = !out && links.filter { $0.from == l.from }.count > 1
            var spots: [Spot] = []
            if points.count < 8 {
                if fans, let last = straight.last { spots.append(last.0) }
                if out, let first = straight.first { spots.append(first.0) }
                spots += straight.sorted { $0.1 > $1.1 }.map(\.0)
            }
            for t in stride(from: 0.0, through: 0.42, by: 0.07).flatMap({ [0.5 + $0, 0.5 - $0] }) {
                let way = StageRenderer.trimmed(points, t)
                guard let p = way.last, let q = way.dropLast().last(where: { hypot($0.x - p.x, $0.y - p.y) > 0.5 }) else { continue }
                let long = hypot(p.x - q.x, p.y - q.y)
                spots.append((p, CGPoint(x: (p.x - q.x) / long, y: (p.y - q.y) / long)))
            }
            var place: CGRect?
            var least = CGFloat.infinity
            search: for spot in spots {
                // Over a line that lies, right of one that stands; else on its other side.
                var n = CGPoint(x: -spot.along.y, y: spot.along.x)
                if abs(n.y) > abs(n.x) ? n.y > 0 : n.x < 0 { n = CGPoint(x: -n.x, y: -n.y) }
                let off = abs(n.x) * s.width / 2 + abs(n.y) * s.height / 2 + text.size * (abs(n.x) > abs(n.y) ? 0.6 : 0.3)
                for side in [CGFloat(1), -1] {
                    let r = CGRect(x: spot.at.x + n.x * off * side - s.width / 2, y: spot.at.y + n.y * off * side - s.height / 2, width: s.width, height: s.height)
                    var covers = taken.reduce(CGFloat(0)) { sum, t in
                        let c = t.insetBy(dx: -5, dy: -3).intersection(r)
                        return sum + (c.isNull ? 0 : c.width * c.height)
                    }
                    covers += CGFloat(pieces.filter { crosses($0.0, $0.1, r.insetBy(dx: -2, dy: 0)) }.count) * s.width * s.height
                    if covers < least {
                        least = covers
                        place = r
                    }
                    if covers == 0 { break search }
                }
            }
            if least > 0 { board.loose = true }
            if let place { board.tags[i] = (place, text) }
        }
    }

    /// Where the way from the middle of `r` to `p` leaves `r`.
    public static func edge(of r: CGRect, toward p: CGPoint) -> CGPoint {
        let c = CGPoint(x: r.midX, y: r.midY)
        let dx = p.x - c.x, dy = p.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let k = min(dx == 0 ? .infinity : r.width / 2 / abs(dx), dy == 0 ? .infinity : r.height / 2 / abs(dy))
        return CGPoint(x: c.x + dx * min(k, 1), y: c.y + dy * min(k, 1))
    }

    /// Whether the way from `a` to `b` runs over `r`.
    public static func crosses(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
        var from: CGFloat = 0, to: CGFloat = 1
        for (p, d, low, high) in [(a.x, b.x - a.x, r.minX, r.maxX), (a.y, b.y - a.y, r.minY, r.maxY)] {
            if abs(d) < 0.001 {
                if p <= low || p >= high { return false }
                continue
            }
            let t1 = (low - p) / d, t2 = (high - p) / d
            from = max(from, min(t1, t2))
            to = min(to, max(t1, t2))
        }
        return from < to
    }
}

/// Things in layers along their connections: every connection leads from one layer to a later
/// one, and one that passes a layer has a lane of its own through it, so it runs over nothing.
struct Layers {
    struct Edge {
        var id: Int
        var from: String
        var to: String
        var tag: CGSize?
        /// Beside the middle of its two ends, across the layers.
        var out: CGFloat = 0
        var into: CGFloat = 0
        /// It begins or ends at a part inside a group.
        var grouped = false
    }

    var places: [String: CGRect] = [:]
    /// The points a connection passes between its two ends.
    var via: [Int: [CGPoint]] = [:]
    /// Those whose points are their whole way, from edge to edge.
    var whole = Set<Int>()
    /// Those that lead back round the outside, from under one part to under the other.
    var round = Set<Int>()
    var size = CGSize.zero

    private struct Cell {
        var name: String?
        var edge: Int?
        /// Along the layers, and across them.
        var deep: CGFloat
        var wide: CGFloat
        var at: CGFloat = 0
    }

    static func make(_ names: [String], _ sizes: [String: CGSize], _ edges: [Edge], across: Bool, gap: CGFloat, fold: Int = 0, rounds: Bool = true) -> Layers {
        let edges = edges.filter { $0.from != $0.to }
        if edges.isEmpty { return grid(names, sizes, across: across, gap: gap * 0.75) }
        // What nothing leads to or from stands together under the rest.
        let tied = Set(edges.flatMap { [$0.from, $0.to] })
        if tied.count < names.count {
            var main = make(names.filter(tied.contains), sizes, edges, across: across, gap: gap, fold: fold)
            let rest = grid(names.filter { !tied.contains($0) }, sizes, across: true, gap: gap * 0.75)
            let wide = max(main.size.width, rest.size.width), left = (wide - main.size.width) / 2, foot = main.size.height + gap
            main.places = main.places.mapValues { $0.offsetBy(dx: left, dy: 0) }
            main.via = main.via.mapValues { $0.map { CGPoint(x: $0.x + left, y: $0.y) } }
            for (n, r) in rest.places { main.places[n] = r.offsetBy(dx: (wide - rest.size.width) / 2, dy: foot) }
            main.size = CGSize(width: wide, height: foot + rest.size.height)
            return main
        }
        func deep(_ s: CGSize) -> CGFloat { across ? s.width : s.height }
        func wide(_ s: CGSize) -> CGFloat { across ? s.height : s.width }
        // A connection that leads back to where its way began is followed the other way round.
        var next: [String: [String]] = [:]
        for e in edges { next[e.from, default: []].append(e.to) }
        var state: [String: Int] = [:], back = Set<String>()
        func walk(_ n: String) {
            state[n] = 1
            for m in next[n] ?? [] {
                if state[m] == 1 { back.insert(n + "\u{1}" + m) } else if state[m] == nil { walk(m) }
            }
            state[n] = 2
        }
        for n in names where state[n] == nil { walk(n) }
        // One step after the other, and at most one way back: in straight lines, the way back round them.
        let ahead = edges.filter { !back.contains($0.from + "\u{1}" + $0.to) }
        if edges.count - ahead.count <= 1, let row = row(names, ahead) {
            let again = edges.first { back.contains($0.from + "\u{1}" + $0.to) }
            let by = fold > 0 && fold < names.count ? fold : names.count
            if again != nil || by < names.count, let out = folded(row, sizes, ahead, by: by, across: across, gap: gap, again: again) { return out }
        }
        // A way back goes round the outside: beside the arrows that lead ahead it would seem to
        // begin before the part it leaves. One between two that are joined already runs beside
        // that connection, and one of a part inside a group between the layers.
        let round = !rounds ? [] : edges.filter { e in
            back.contains(e.from + "\u{1}" + e.to) && !e.grouped && !ahead.contains { $0.from == e.to && $0.to == e.from }
        }
        let ways = edges.filter { e in !round.contains { $0.id == e.id } }.map { e in back.contains(e.from + "\u{1}" + e.to) ? (e, e.to, e.from) : (e, e.from, e.to) }
        var layer = Dictionary(uniqueKeysWithValues: names.map { ($0, 0) })
        for _ in names { for (_, a, b) in ways where layer[b]! < layer[a]! + 1 { layer[b] = layer[a]! + 1 } }
        // What leads somewhere stands just before the first thing it leads to.
        for n in names where !ways.contains(where: { $0.2 == n }) {
            if let first = ways.filter({ $0.1 == n }).map({ layer[$0.2]! }).min() { layer[n] = first - 1 }
        }
        let count = (layer.values.max() ?? 0) + 1
        var rows = [[Cell]](repeating: [], count: count)
        for n in names {
            // Room beside its line for the words on it.
            let tag = edges.filter { $0.from == n || $0.to == n }.compactMap { $0.tag.map(wide) }.max().map { $0 + gap * (across ? 0.1 : 0.4) } ?? 0
            rows[layer[n]!].append(Cell(name: n, deep: deep(sizes[n]!), wide: max(wide(sizes[n]!), tag)))
        }
        for (e, a, b) in ways where layer[b]! - layer[a]! > 1 {
            for k in (layer[a]! + 1)..<layer[b]! { rows[k].append(Cell(edge: e.id, deep: 0, wide: gap * 0.4)) }
        }
        /// The neighbours of a cell in the layer before or after it.
        func beside(_ c: Cell, _ k: Int, _ step: Int) -> [Int] {
            let there = k + step
            guard rows.indices.contains(there) else { return [] }
            func find(_ name: String, _ id: Int) -> Int? { rows[there].firstIndex { $0.name == name || $0.edge == id } }
            return ways.compactMap { e, a, b in
                let mine = c.name.map { $0 == (step > 0 ? a : b) } ?? (c.edge == e.id)
                guard mine else { return nil }
                // The other end, when it is in that layer; else the lane of this connection there.
                let other = step > 0 ? b : a
                return layer[other] == there ? find(other, -1) : rows[there].firstIndex { $0.edge == e.id }
            }
        }
        // Each layer in the order of what it is connected to: fewer lines cross.
        for round in 0..<6 {
            let down = round % 2 == 0
            for k in down ? Array(rows.indices) : rows.indices.reversed() {
                let keys = rows[k].enumerated().map { i, c -> (CGFloat, Int) in
                    let n = beside(c, k, down ? -1 : 1)
                    return (n.isEmpty ? CGFloat(i) : CGFloat(n.reduce(0, +)) / CGFloat(n.count), i)
                }
                rows[k] = keys.sorted { $0 < $1 }.map { rows[k][$0.1] }
            }
        }
        // Across the layers: each thing near the middle of what it is connected to, none nearer
        // to the next than the gap.
        func settle(_ k: Int, _ wanted: [CGFloat]) {
            guard !rows[k].isEmpty else { return }
            var at = wanted
            for i in at.indices.dropFirst() { at[i] = max(at[i], at[i - 1] + (rows[k][i - 1].wide + rows[k][i].wide) / 2 + gap * 0.6) }
            let shift = zip(wanted, at).map { $0 - $1 }.reduce(0, +) / CGFloat(at.count)
            for i in at.indices { rows[k][i].at = at[i] + shift }
        }
        for k in rows.indices { settle(k, rows[k].map { _ in 0 }) }
        for round in 0..<8 {
            let down = round % 2 == 0
            for k in down ? Array(rows.indices) : rows.indices.reversed() {
                settle(k, rows[k].map { c in
                    let n = beside(c, k, down ? -1 : 1)
                    let there = k + (down ? -1 : 1)
                    return n.isEmpty ? c.at : n.map { rows[there][$0].at }.reduce(0, +) / CGFloat(n.count)
                })
            }
        }
        // Along the layers: room between two for the words on the connections between them.
        var out = Layers()
        var start: CGFloat = 0
        var bands: [(from: CGFloat, to: CGFloat)] = []
        let low = rows.flatMap { $0 }.map { $0.at - $0.wide / 2 }.min() ?? 0
        let high = rows.flatMap { $0 }.map { $0.at + $0.wide / 2 }.max() ?? 0
        for k in rows.indices {
            let depth = rows[k].map(\.deep).max() ?? 0
            for c in rows[k] {
                guard let n = c.name else { continue }
                let s = sizes[n]!, middle = CGPoint(x: across ? start + depth / 2 : c.at - low, y: across ? c.at - low : start + depth / 2)
                out.places[n] = CGRect(x: middle.x - s.width / 2, y: middle.y - s.height / 2, width: s.width, height: s.height)
            }
            bands.append((start, start + depth))
            let tags = ways.filter { layer[$0.1]! == k || layer[$0.2]! == k + 1 }.compactMap { $0.0.tag.map(deep) }.max() ?? 0
            start += depth + (k == rows.count - 1 ? 0 : max(gap * 1.5, tags + gap * 1.3))
        }
        out.size = across ? CGSize(width: start, height: high - low) : CGSize(width: high - low, height: start)

        // The ways, in straight pieces: out of the middle of one, turned between the layers, and
        // into the middle of the next. Two between the same two parts run side by side.
        struct Way { var id: Int; var from: String; var to: String; var first: Int; var at: [CGFloat]; var twin: Bool; var back: Bool }
        func middle(_ n: String) -> CGFloat { across ? out.places[n]!.midY : out.places[n]!.midX }
        var drawn: [Way] = []
        for (e, a, b) in ways {
            // Where each of them leaves `n`: in a group, at its own part.
            func port(_ e: Edge, _ n: String) -> CGFloat { e.from == n ? e.out : e.into }
            let twins = ways.map(\.0).filter { Set([$0.from, $0.to]) == Set([a, b]) }.sorted { (port($0, a), port($0, b), $0.id) < (port($1, a), port($1, b), $1.id) }
            let step = (CGFloat(twins.firstIndex { $0.id == e.id } ?? 0) - CGFloat(twins.count - 1) / 2) * gap * 0.55
            /// Those that leave at parts of their own are apart already.
            func aside(_ n: String) -> CGFloat {
                let ports = twins.map { port($0, n) }.sorted()
                return twins.count > 1 && zip(ports, ports.dropFirst()).allSatisfy { $1 - $0 > gap * 0.5 } ? 0 : step
            }
            let turned = e.from != a
            var at = [middle(a) + port(e, a) + aside(a)]
            for k in (layer[a]! + 1)..<max(layer[a]! + 1, layer[b]!) { at.append((rows[k].first { $0.edge == e.id }?.at ?? low) - low) }
            at.append(middle(b) + port(e, b) + aside(b))
            drawn.append(Way(id: e.id, from: a, to: b, first: layer[a]!, at: at, twin: twins.count > 1, back: turned))
        }
        // What comes to a part and what leaves it on the same side do so at two places, each on
        // the side it goes to: at one place, or the other way round, they would cross.
        for start in [true, false] {
            func end(_ w: Way) -> CGFloat { start ? w.at[0] : w.at[w.at.count - 1] }
            func next(_ w: Way) -> CGFloat { start ? w.at[1] : w.at[w.at.count - 2] }
            for i in drawn.indices where !drawn[i].back {
                let same = drawn.indices.filter { j in (start ? drawn[j].from == drawn[i].from : drawn[j].to == drawn[i].to) && abs(end(drawn[j]) - end(drawn[i])) < 1 }
                let back = same.filter { drawn[$0].back }, ahead = same.filter { !drawn[$0].back }
                guard !back.isEmpty else { continue }
                func mean(_ l: [Int]) -> CGFloat { l.map { next(drawn[$0]) }.reduce(0, +) / CGFloat(l.count) }
                let up = mean(back) <= mean(ahead)
                for j in same {
                    let d = (drawn[j].back == up ? -1 : 1) * gap * 0.16
                    drawn[j].at[start ? 0 : drawn[j].at.count - 1] += d
                }
            }
        }
        /// Where each way turns between layer `k` and the next. Ways of one part share a line;
        /// ways that have nothing to do with each other never lie on one another.
        var turns: [Int: [Int: CGFloat]] = [:]
        for k in rows.indices.dropLast() {
            let here = drawn.filter { $0.first <= k && k < $0.first + $0.at.count - 1 }
            let bend = here.filter { abs($0.at[k - $0.first] - $0.at[k + 1 - $0.first]) > 0.5 }
            guard !bend.isEmpty else { continue }
            func begin(_ w: Way) -> String { k == w.first ? w.from : "\(w.id)" }
            func end(_ w: Way) -> String { k + 1 == w.first + w.at.count - 1 ? w.to : "\(w.id)" }
            // Those that meet, through a beginning or an end.
            var sets: [[Way]] = []
            for w in bend {
                let meet = sets.indices.filter { sets[$0].contains { begin($0) == begin(w) || end($0) == end(w) } }
                let one = meet.flatMap { sets[$0] } + [w]
                sets = sets.enumerated().filter { !meet.contains($0.offset) }.map(\.element) + [one]
            }
            var lanes: [[Way]] = []
            for set in sets {
                if !set.contains(where: \.twin), Set(set.map(begin)).count == 1 || Set(set.map(end)).count == 1 { lanes.append(set) } else {
                    for b in Set(set.map(begin)).sorted() {
                        let mine = set.filter { begin($0) == b }
                        if mine.contains(where: \.twin) { lanes += mine.map { [$0] } } else { lanes.append(mine) }
                    }
                }
            }
            lanes.sort { $0.map { $0.at[k - $0.first] }.min()! < $1.map { $0.at[k - $0.first] }.min()! }
            let from = bands[k].to, room = bands[k + 1].from - bands[k].to
            for (i, lane) in lanes.enumerated() {
                // The words stand on the piece that is one way's own: after the turn when they
                // share their beginning, before it when they share their end.
                let shares = lanes.count == 1 && lane.count > 1 && lane.contains { w in edges.contains { $0.id == w.id && $0.tag != nil } }
                let share = shares ? (Set(lane.map(begin)).count == 1 ? min(0.5, gap * 0.6 / room) : max(0.5, 1 - gap * 0.6 / room)) : CGFloat(i + 1) / CGFloat(lanes.count + 1)
                for w in lane { turns[w.id, default: [:]][k] = from + room * share }
            }
        }
        for w in drawn {
            let a = out.places[w.from]!, b = out.places[w.to]!
            var way: [(deep: CGFloat, wide: CGFloat)] = [(across ? a.maxX : a.maxY, w.at[0])]
            for i in 0..<(w.at.count - 1) {
                guard let t = turns[w.id]?[w.first + i] else { continue }
                way += [(t, w.at[i]), (t, w.at[i + 1])]
            }
            way.append((across ? b.minX : b.minY, w.at[w.at.count - 1]))
            let points = way.map { across ? CGPoint(x: $0.deep, y: $0.wide) : CGPoint(x: $0.wide, y: $0.deep) }
            out.via[w.id] = w.back ? points.reversed() : points
            out.whole.insert(w.id)
        }
        return round.isEmpty ? out : led(round, round: out, across: across, gap: gap) ?? make(names, sizes, edges, across: across, gap: gap, fold: fold, rounds: false)
    }

    /// The ways back, each on a line of its own under (or over) all parts, the shortest nearest.
    /// Nil when a part stands in the way of one on both sides.
    private static func led(_ ways: [Edge], round all: Layers, across: Bool, gap: CGFloat) -> Layers? {
        // `u` along the layers, `v` across them.
        func spot(_ u: CGFloat, _ v: CGFloat) -> CGPoint { across ? CGPoint(x: u, y: v) : CGPoint(x: v, y: u) }
        func u(_ n: String) -> CGFloat { across ? all.places[n]!.midX : all.places[n]!.midY }
        func span(_ e: Edge) -> CGFloat { abs(u(e.from) - u(e.to)) }
        let foot = across ? all.size.height : all.size.width
        var out = all, under: CGFloat = foot, over: CGFloat = 0
        for e in ways.sorted(by: { (span($0), $0.id) < (span($1), $1.id) }) {
            let room = gap * 0.7 + (e.tag.map { across ? $0.height : $0.width } ?? 0)
            var led = false
            for below in [true, false] {
                let v = below ? under + room : over - room
                func side(_ n: String) -> CGFloat {
                    let r = all.places[n]!
                    return across ? (below ? r.maxY : r.minY) : (below ? r.maxX : r.minX)
                }
                let points = [spot(u(e.from), side(e.from)), spot(u(e.from), v), spot(u(e.to), v), spot(u(e.to), side(e.to))]
                let free = all.places.allSatisfy { n, r in
                    (n == e.from || !StageBoard.crosses(points[0], points[1], r)) && (n == e.to || !StageBoard.crosses(points[2], points[3], r))
                }
                guard free else { continue }
                if below { under = v } else { over = v }
                out.via[e.id] = points
                out.whole.insert(e.id)
                out.round.insert(e.id)
                led = true
                break
            }
            if !led { return nil }
        }
        let d = spot(0, -over)
        out.places = out.places.mapValues { $0.offsetBy(dx: d.x, dy: d.y) }
        out.via = out.via.mapValues { $0.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) } }
        out.size = across ? CGSize(width: all.size.width, height: under - over) : CGSize(width: under - over, height: all.size.height)
        return out
    }

    /// The things in order, when each only leads to the next one.
    private static func row(_ names: [String], _ edges: [Edge]) -> [String]? {
        guard edges.count == names.count - 1, Set(edges.map(\.from)).count == edges.count, Set(edges.map(\.to)).count == edges.count,
              let first = names.first(where: { n in !edges.contains { $0.to == n } }) else { return nil }
        let next = Dictionary(edges.map { ($0.from, $0.to) }, uniquingKeysWith: { a, _ in a })
        var out = [first]
        while let n = next[out[out.count - 1]], !out.contains(n) { out.append(n) }
        return out.count == names.count ? out : nil
    }

    /// A row of things in lines of `count`, every second line going back: each stands beside,
    /// or right under, the one before it.
    private static func folded(_ row: [String], _ sizes: [String: CGSize], _ edges: [Edge], by count: Int, across: Bool, gap: CGFloat, again: Edge?) -> Layers? {
        func deep(_ s: CGSize) -> CGFloat { across ? s.width : s.height }
        func wide(_ s: CGSize) -> CGFloat { across ? s.height : s.width }
        func cell(_ i: Int) -> (line: Int, column: Int) { (i / count, (i / count) % 2 == 0 ? i % count : count - 1 - i % count) }
        let lines = (row.count + count - 1) / count
        var columns = [CGFloat](repeating: 0, count: count), rows = [CGFloat](repeating: 0, count: lines)
        for (i, n) in row.enumerated() {
            let c = cell(i)
            columns[c.column] = max(columns[c.column], deep(sizes[n]!))
            rows[c.line] = max(rows[c.line], wide(sizes[n]!))
        }
        // Room for the words of a connection only where that connection runs.
        var between = [CGFloat](repeating: gap, count: count), under = [CGFloat](repeating: gap, count: lines)
        for (i, n) in row.enumerated().dropLast() {
            guard let t = edges.first(where: { $0.from == n })?.tag else { continue }
            let a = cell(i), b = cell(i + 1)
            if a.line == b.line { between[min(a.column, b.column)] = max(between[min(a.column, b.column)], deep(t) + gap) }
            else { under[a.line] = max(under[a.line], wide(t) + gap) }
        }
        // One distance everywhere: the steps stand in an even rhythm.
        between = between.map { _ in between.max() ?? gap }
        under = under.map { _ in under.max() ?? gap }
        var out = Layers()
        for (i, n) in row.enumerated() {
            // All of a line or column are as large as its largest: the steps stand in order.
            let c = cell(i)
            let x = columns[..<c.column].reduce(0, +) + between[..<c.column].reduce(0, +)
            let y = rows[..<c.line].reduce(0, +) + under[..<c.line].reduce(0, +)
            let whole = across ? CGRect(x: x, y: y, width: columns[c.column], height: rows[c.line])
                : CGRect(x: y, y: x, width: rows[c.line], height: columns[c.column])
            // Beside a group, which is much larger, a part keeps its own size in the middle.
            let s = sizes[n]!, w = s.width < whole.width * 0.6 ? s.width : whole.width, h = s.height < whole.height * 0.6 ? s.height : whole.height
            out.places[n] = CGRect(x: whole.midX - w / 2, y: whole.midY - h / 2, width: w, height: h)
        }
        let along = columns.reduce(0, +) + between.dropLast().reduce(0, +), down = rows.reduce(0, +) + under.dropLast().reduce(0, +)
        out.size = across ? CGSize(width: along, height: down) : CGSize(width: down, height: along)
        guard let again, row.count > 2, let a = row.firstIndex(of: again.from), let b = row.firstIndex(of: again.to) else { return again == nil ? out : nil }
        // The way back runs outside all of them. Along the lines `u`, across them `v`.
        let from = cell(a), to = cell(b), end = count - 1
        func u(_ n: String) -> CGFloat { across ? out.places[n]!.midX : out.places[n]!.midY }
        func v(_ n: String) -> CGFloat { across ? out.places[n]!.midY : out.places[n]!.midX }
        let past = gap * 0.7 + (again.tag.map(wide) ?? 0) / 2, side = gap * 0.7 + (again.tag.map(deep) ?? 0) / 2
        var way: [(u: CGFloat, v: CGFloat)]
        if from.line == to.line, from.line == lines - 1 {
            way = [(u(again.from), down + past), (u(again.to), down + past)]
        } else if from.line == to.line, from.line == 0 {
            way = [(u(again.from), -past), (u(again.to), -past)]
        } else if to.column == 0 || to.column == end {
            let out = to.column == 0 ? -side : along + side
            if from.column == to.column { way = [(out, v(again.from)), (out, v(again.to))] }
            else if from.line == lines - 1 { way = [(u(again.from), down + past), (out, down + past), (out, v(again.to))] } else { return nil }
        } else if from.line == lines - 1, to.line == 0 {
            let out = u(again.to) < along / 2 ? -side : along + side
            way = [(u(again.from), down + past), (out, down + past), (out, -past), (u(again.to), -past)]
        } else { return nil }
        let left = min(0, way.map(\.u).min()!), top = min(0, way.map(\.v).min()!)
        let right = max(along, way.map(\.u).max()!), foot = max(down, way.map(\.v).max()!)
        out.places = out.places.mapValues { across ? $0.offsetBy(dx: -left, dy: -top) : $0.offsetBy(dx: -top, dy: -left) }
        out.via[again.id] = way.map { across ? CGPoint(x: $0.u - left, y: $0.v - top) : CGPoint(x: $0.v - top, y: $0.u - left) }
        out.size = across ? CGSize(width: right - left, height: foot - top) : CGSize(width: foot - top, height: right - left)
        return out
    }

    /// Things with nothing between them: rows of about as many as there are rows.
    private static func grid(_ names: [String], _ sizes: [String: CGSize], across: Bool, gap: CGFloat) -> Layers {
        var out = Layers()
        let n = names.count
        let columns = across ? max(1, Int((Double(n) * 1.6).squareRoot().rounded(.up))) : max(1, Int(Double(n).squareRoot().rounded(.down)))
        let wide = names.map { sizes[$0]!.width }.max() ?? 0
        var y: CGFloat = 0
        for from in stride(from: 0, to: n, by: columns) {
            let row = names[from..<min(n, from + columns)]
            let high = row.map { sizes[$0]!.height }.max() ?? 0
            for (i, name) in row.enumerated() {
                let s = sizes[name]!
                out.places[name] = CGRect(x: CGFloat(i) * (wide + gap) + (wide - s.width) / 2, y: y + (high - s.height) / 2, width: s.width, height: s.height)
            }
            y += high + gap
        }
        out.size = CGSize(width: CGFloat(min(columns, n)) * (wide + gap) - gap, height: y - gap)
        return out
    }
}
