import CoreGraphics
import Foundation

/// What a colour on the stage means (VISUAL_PLAN 3.4). The model names the meaning and never
/// picks a colour. A tone never says something alone: the words or an icon say it too.
public enum StageTone: String, Sendable, Equatable, CaseIterable {
    case plain
    /// Kinds that belong together, the same all through one explanation.
    case one, two, three
    case good, risk
    /// What the line being told is about, and nothing else.
    case focus

    /// Its colour in a drawing: read through the shade also where a white page lies under it, and
    /// told from every other, also by colour-blind eyes.
    public var hex: Int {
        switch self {
        case .plain: StageInk.white
        case .one: 0x7CC0FF
        case .two: 0x4FD6B4
        case .three: 0xB48CFF
        case .good: 0xB6F284
        case .risk: 0xFF8078
        case .focus: StageInk.flash
        }
    }

    /// Its colour as a stroke on the page itself, which is lit and mostly white: deeper.
    public var strokeHex: Int {
        switch self {
        case .plain: StageInk.white
        case .one: 0x5E86D7
        case .two: 0x40B095
        case .three: 0x9771FD
        case .good: 0x5DAA2E
        case .risk: 0xFF5C5C
        case .focus: StageInk.flash
        }
    }
}

/// One thing drawn on the stage (STAGE_PLAN 3.1), in global points with y running down. The
/// places are final: whoever draws it, the overlay on the screen or the picture the model reads,
/// draws it with `StageRenderer` and works nothing out.
public struct StageMark: Sendable, Equatable, Identifiable {
    public enum Shape: Sendable, Equatable {
        /// A window that is explained: all of it stays as bright as it is, and is written on.
        case page(CGRect)
        /// The edge of a part left clear in the shade, or framed on a page.
        case opening(CGRect)
        /// What a drawn idea lies on while the screen under it is bright.
        case ground(CGRect)
        /// The edge of a level, which other parts lie in.
        case area(CGRect)
        /// A thin line of a picture's ground: a rule of a table, an axis.
        case rule([CGPoint], head: Bool)
        /// An amount.
        case bar(CGRect)
        /// A moment on a line of time, a value on a curve.
        case dot(CGRect)
        /// Words of a picture with nothing round them: its name, a date, a cell.
        case label(CGRect, StageText)
        case ring(CGRect)
        case box(CGRect)
        case underline(CGRect)
        /// A see-through marker over words, one place for each line of them.
        case highlight([CGRect])
        case cross(CGRect)
        /// A line through these points, with a head at its end or without.
        case line([CGPoint], head: Bool)
        /// The same, drawn as by hand.
        case arrow([CGPoint])
        case pen([CGPoint])
        /// A part of a drawn idea.
        case node(CGRect, StageText)
        /// The frame around parts that belong together, with its name.
        case group(CGRect, StageText)
        /// Words beside a mark.
        case words(CGRect, StageText)
        /// Words written beside a part, as by hand.
        case note(CGRect, StageText)
        /// Words on a connection.
        case tag(CGRect, StageText)
        /// The line being told.
        case caption(CGRect, StageText)

        /// The same shape elsewhere: each point through `f`, each length times `k`.
        func mapped(_ f: (CGPoint) -> CGPoint, _ k: CGFloat = 1) -> Shape {
            func r(_ r: CGRect) -> CGRect { CGRect(origin: f(r.origin), size: CGSize(width: r.width * k, height: r.height * k)) }
            func t(_ t: StageText) -> StageText {
                var t = t
                t.size *= k
                return t
            }
            return switch self {
            case .page(let a): .page(r(a))
            case .opening(let a): .opening(r(a))
            case .ground(let a): .ground(r(a))
            case .area(let a): .area(r(a))
            case .rule(let p, let head): .rule(p.map(f), head: head)
            case .bar(let a): .bar(r(a))
            case .dot(let a): .dot(r(a))
            case .label(let a, let x): .label(r(a), t(x))
            case .ring(let a): .ring(r(a))
            case .box(let a): .box(r(a))
            case .underline(let a): .underline(r(a))
            case .highlight(let a): .highlight(a.map(r))
            case .cross(let a): .cross(r(a))
            case .line(let p, let head): .line(p.map(f), head: head)
            case .arrow(let p): .arrow(p.map(f))
            case .pen(let p): .pen(p.map(f))
            case .node(let a, let x): .node(r(a), t(x))
            case .group(let a, let x): .group(r(a), t(x))
            case .words(let a, let x): .words(r(a), t(x))
            case .note(let a, let x): .note(r(a), t(x))
            case .tag(let a, let x): .tag(r(a), t(x))
            case .caption(let a, let x): .caption(r(a), t(x))
            }
        }

        public var frame: CGRect {
            switch self {
            case .page(let r), .opening(let r), .ground(let r), .area(let r), .bar(let r), .dot(let r), .label(let r, _), .ring(let r), .box(let r), .underline(let r),
                 .cross(let r), .node(let r, _), .group(let r, _), .words(let r, _), .note(let r, _), .tag(let r, _), .caption(let r, _): return r
            case .highlight(let r): return r.dropFirst().reduce(r.first ?? .null) { $0.union($1) }
            case .line(let p, _), .rule(let p, _), .arrow(let p), .pen(let p):
                guard let first = p.first else { return .null }
                return p.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
            }
        }

        /// The words it shows.
        public var text: StageText? {
            switch self {
            case .label(_, let t), .node(_, let t), .group(_, let t), .words(_, let t), .note(_, let t), .tag(_, let t), .caption(_, let t): t
            default: nil
            }
        }

        /// A stroke that is drawn along its length.
        public var isStroke: Bool {
            switch self {
            case .ring, .box, .underline, .highlight, .cross, .line, .arrow, .pen, .rule, .bar: true
            default: false
            }
        }
    }

    public var id: String
    public var shape: Shape
    /// Its place in the order the marks of one beat are drawn in.
    public var order: Int
    public var tone: StageTone
    /// It was told before and is not what the line is about now: it steps back.
    public var back: Bool

    public init(id: String, shape: Shape, order: Int = 0, tone: StageTone = .focus, back: Bool = false) {
        self.id = id
        self.shape = shape
        self.order = order
        self.tone = tone
        self.back = back
    }

    /// What lies over what: openings, the board and its ground below, words above, the line
    /// being told on top.
    public var layer: Int {
        switch shape {
        case .page, .opening: 0
        case .ground: 1
        case .area: 2
        case .group: 3
        case .rule: 4
        case .line, .pen, .bar: 5
        case .node, .dot, .label: 6
        case .highlight: 7
        case .ring, .box, .underline, .cross, .arrow: 8
        case .words, .note: 9
        case .tag: 9
        case .caption: 10
        }
    }

    /// A piece of a drawn idea, and not a mark on what the screen shows.
    public var isIdea: Bool {
        switch shape {
        case .area, .group, .rule, .line, .bar, .node, .dot, .label: true
        default: false
        }
    }

    /// A stroke on what the screen shows, without words.
    public var isPutOnPage: Bool {
        switch shape {
        case .ring, .box, .underline, .highlight, .cross, .arrow, .pen: true
        default: false
        }
    }

    /// The same mark somewhere else.
    public func moved(by d: CGPoint) -> StageMark {
        var m = self
        m.shape = shape.mapped { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }
        return m
    }

    /// The points it covers, without the width of its lines.
    public var frame: CGRect { shape.frame }
}

/// Words as they are set: broken into lines at one size.
public struct StageText: Sendable, Equatable {
    /// The name of a picture; its parts; running words; words that only explain (an axis, a
    /// connection, where something is from); and what is written as by hand.
    public enum Face: Sendable, Equatable { case title, strong, plain, quiet, hand }
    public var lines: [String]
    public var size: CGFloat
    public var face: Face
    /// A symbol of the system's before the words, by its name.
    public var icon: String?
    /// Its lines begin under each other (a list, a table), and are not centred.
    public var left = false
    /// It lies on a bright screen: it has a solid card of its own, so it is read on anything.
    public var card = false
    public init(lines: [String], size: CGFloat, face: Face = .strong, icon: String? = nil) {
        self.lines = lines
        self.size = size
        self.face = face
        self.icon = icon
    }
}

/// What the stage shows at one moment, on one display. The core owns it (`Session`); the overlay
/// draws all of it, the pictures the model reads show its marks and never its shade.
public struct StageView: Sendable, Equatable {
    /// The display it is on, in global points.
    public var display: CGRect
    /// The rest of the display is dark.
    public var shade: Bool
    public var marks: [StageMark]
    /// Goes up when what is shown changes. The same number with marks in other places: what they
    /// are on moved (a scroll, a window moved), and they are put there at once, not slid.
    public var step: Int

    public init(display: CGRect, shade: Bool, marks: [StageMark], step: Int = 0) {
        self.display = display
        self.shade = shade
        self.marks = marks
        self.step = step
    }

    /// What the pictures show of it: the drawing. Never the shade, and not the line being said.
    public var drawing: [StageMark] {
        marks.filter { if case .caption = $0.shape { false } else { true } }
    }

    /// The parts left clear.
    public var openings: [CGRect] {
        marks.compactMap { if case .opening(let r) = $0.shape { r } else { nil } }
    }

    /// The windows left bright as a whole, and written on.
    public var pages: [CGRect] {
        marks.compactMap { if case .page(let r) = $0.shape { r } else { nil } }
    }

    /// An idea is drawn on it.
    public var isDrawn: Bool { marks.contains(where: \.isIdea) }

    /// How dark the shade is now.
    public var depth: CGFloat { shade ? StageInk.shade : 0 }

    /// Whether a point lies in the shade: a click there is a click on what is dark.
    public func shades(_ p: CGPoint) -> Bool {
        shade && display.contains(p) && !(openings + pages).contains { $0.contains(p) }
    }
}

/// Fasty's colours, for everything that draws: the overlay, the pictures and the app's theme.
public enum StageInk {
    public static let ink: Int = 0x111214
    public static let flash: Int = 0xF5B301
    public static let ember: Int = 0xF0661A
    /// The brand's dark surfaces: what the screen goes to in the shade, a card on it, a hairline.
    public static let ground: Int = ink
    public static let raised: Int = 0x1C1E22
    public static let hairline: Int = 0x2E3136
    /// Words on them, and words that only explain.
    public static let text: Int = 0xF2F3F5
    public static let quiet: Int = 0xA3A8B0
    /// Every word and every line on the stage that has no colour of its own. Never a grey: grey
    /// goes under in what shows through the shade.
    public static let white: Int = 0xFFFFFF
    /// The marker's yellow.
    public static let marker: Int = 0xFFE14D
    /// How dark the shade is: hardly anything of the owner's windows comes through it, so no word
    /// of theirs is read together with the drawing, and one that scrolls does not move behind it.
    public static let shade: CGFloat = 0.985

    public static func colour(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
