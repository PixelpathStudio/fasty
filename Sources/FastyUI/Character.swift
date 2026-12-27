import SwiftUI

/// Fasty's ten moods (docs/BRAND_PLAN.md §3). Only the eyes, the tilt and one small signal
/// change; the body never does.
public enum FastyMood: String, CaseIterable, Sendable {
    case ready, listening, thinking, working, waiting, asking, driving, attention, done, sleeping

    public var title: String {
        switch self {
        case .ready: "Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .working: "Working"
        case .waiting: "Waiting"
        case .asking: "Asking"
        case .driving: "You're driving"
        case .attention: "Needs attention"
        case .done: "Done"
        case .sleeping: "Mic off"
        }
    }

    /// Degrees, around the bolt's centre.
    var tilt: Double {
        switch self {
        case .listening: -4
        case .thinking: -3
        case .working: 10
        case .driving: -9
        case .done: 4
        case .attention: -2
        default: 0
        }
    }
}

/// Fasty's geometry, in the 300 × 240 drawing space of the brand masters (brand/fasty.svg).
enum Bolt {
    static let center = CGPoint(x: 152, y: 120)

    static var path: Path {
        var p = Path()
        p.move(to: CGPoint(x: 158, y: 24))
        p.addLine(to: CGPoint(x: 206, y: 24))
        p.addQuadCurve(to: CGPoint(x: 168, y: 96), control: CGPoint(x: 182, y: 62))
        p.addLine(to: CGPoint(x: 208, y: 96))
        p.addQuadCurve(to: CGPoint(x: 118, y: 216), control: CGPoint(x: 162, y: 160))
        p.addQuadCurve(to: CGPoint(x: 140, y: 132), control: CGPoint(x: 126, y: 170))
        p.addLine(to: CGPoint(x: 96, y: 132))
        p.addQuadCurve(to: CGPoint(x: 158, y: 24), control: CGPoint(x: 124, y: 72))
        p.closeSubpath()
        return p
    }

    /// The four speaking sparks: each grows from its inner end (the first point).
    static let sparks: [(CGPoint, CGPoint)] = [
        (CGPoint(x: 222, y: 30), CGPoint(x: 238, y: 16)),
        (CGPoint(x: 236, y: 64), CGPoint(x: 258, y: 58)),
        (CGPoint(x: 78, y: 182), CGPoint(x: 60, y: 196)),
        (CGPoint(x: 70, y: 146), CGPoint(x: 48, y: 150)),
    ]

    /// Where the flash echo sits: just behind and below-left of Fasty.
    static let echoOffset = CGSize(width: -16, height: 8)

    /// The logo's view box (38 6 228 228) and a tighter one for small sizes.
    static let markBox = CGRect(x: 38, y: 6, width: 228, height: 228)
    static let tightBox = CGRect(x: 51, y: 19, width: 202, height: 202)
}

/// Fasty, drawn with shapes and gradients (no bitmaps), crisp at any size.
///
/// - From 40 pt: full shading (graded body, silver rim, highlight) and the mood's signal.
/// - From 20 to 40 pt: a flat silhouette with larger eyes; no signal.
/// - Below 20 pt: the flat silhouette alone (as in the menu bar).
/// - On dark grounds Fasty turns white with ink eyes. The echo and sparks stay yellow-to-orange.
///
/// Decorative for VoiceOver: the state label next to it carries the meaning.
public struct CharacterView: View {
    public var mood: FastyMood
    public var size: CGFloat
    /// The yellow-to-orange flash echo behind Fasty (the logo lockup).
    public var echo: Bool
    /// Speaking sparks, four levels 0…1 (option B: they follow Fasty's voice). Empty: none.
    public var sparks: [Double]
    /// Forces the dark-ground version (white Fasty) whatever the appearance.
    public var onDark: Bool?
    /// Flat one-colour silhouette with no eyes (the menu bar).
    public var silhouetteOnly: Bool
    /// A flash of the echo for a reaction (0…1, realtime X5), drawn without changing Fasty's
    /// size or framing, unlike `echo`.
    public var flash: Double

    @Environment(\.colorScheme) private var scheme

    public init(mood: FastyMood = .ready, size: CGFloat, echo: Bool = false, sparks: [Double] = [],
                onDark: Bool? = nil, silhouetteOnly: Bool = false, flash: Double = 0) {
        self.mood = mood
        self.size = size
        self.echo = echo
        self.sparks = sparks
        self.onDark = onDark
        self.silhouetteOnly = silhouetteOnly
        self.flash = flash
    }

    public var body: some View {
        let dark = onDark ?? (scheme == .dark)
        Canvas { ctx, canvasSize in
            FastyDrawing(mood: mood, dark: dark, small: size < 40, echo: echo, sparks: sparks,
                         silhouetteOnly: silhouetteOnly || (size < 20 && !echo && sparks.isEmpty),
                         flash: flash).draw(in: &ctx, size: canvasSize)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The drawing behind `CharacterView`, also used for the menu bar and app icon images.
struct FastyDrawing {
    var mood: FastyMood
    var dark: Bool
    var small: Bool
    var echo: Bool
    var sparks: [Double]
    var silhouetteOnly = false
    /// Overrides the silhouette colour (menu bar template images).
    var silhouetteColor: Color?
    /// The echo flashing for a reaction (0…1); the framing stays that of Fasty without it.
    var flash: Double = 0

    private static let eyeLight = Color(hex: 0xE9EBEF)
    private static let inkEye = Color(hex: 0x111214)

    var box: CGRect {
        if echo || !sparks.isEmpty { return Bolt.markBox }
        if small || silhouetteOnly { return Bolt.tightBox }
        return Bolt.markBox
    }

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let b = box
        let scale = min(size.width / b.width, size.height / b.height)
        ctx.translateBy(x: (size.width - b.width * scale) / 2, y: (size.height - b.height * scale) / 2)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)

        let bolt = Bolt.path
        let round = StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round)

        if silhouetteOnly {
            let c = silhouetteColor ?? (dark ? Color.white : Color(hex: 0x16181D))
            ctx.fill(bolt, with: .color(c))
            ctx.stroke(bolt, with: .color(c), style: StrokeStyle(lineWidth: 12, lineJoin: .round))
            return
        }

        let echoOpacity = max(echo ? (sparks.contains(where: { $0 > 0.02 }) ? 1 : 0.85) : 0, min(1, flash))
        if echoOpacity > 0.01 {
            let e = bolt.offsetBy(dx: Bolt.echoOffset.width, dy: Bolt.echoOffset.height)
            let shade = Self.flashShading(e.boundingRect.insetBy(dx: -5, dy: -5))
            // One layer, so the fill and the rounded stroke don't double up where they overlap.
            let opacity = echoOpacity
            ctx.drawLayer { layer in
                layer.opacity = opacity
                layer.fill(e, with: shade)
                layer.stroke(e, with: shade, style: round)
            }
        }
        drawSparks(&ctx)
        if mood == .working || mood == .driving, !small { drawSignal(&ctx) }

        var body = ctx
        body.translateBy(x: Bolt.center.x, y: Bolt.center.y)
        body.rotate(by: .degrees(mood.tilt))
        body.translateBy(x: -Bolt.center.x, y: -Bolt.center.y)

        let bounds = CGRect(x: 91, y: 19, width: 122, height: 202)
        if small {
            let c: Color = dark ? .white : Color(hex: 0x16181D)
            body.fill(bolt, with: .color(c))
            body.stroke(bolt, with: .color(c), style: StrokeStyle(lineWidth: 12, lineJoin: .round))
        } else if dark {
            let g = Gradient(colors: [.white, Color(hex: 0xD5D8DE)])
            let shade = GraphicsContext.Shading.linearGradient(g, startPoint: CGPoint(x: 0, y: bounds.minY), endPoint: CGPoint(x: 0, y: bounds.maxY))
            body.fill(bolt, with: shade)
            body.stroke(bolt, with: shade, style: round)
        } else {
            // Silver rim, bright at the top left and fading down.
            let rim = Gradient(stops: [
                .init(color: Color(hex: 0xD0D4DA, opacity: 0.9), location: 0),
                .init(color: Color(hex: 0x8E939C, opacity: 0.3), location: 0.5),
                .init(color: Color(hex: 0x8E939C, opacity: 0.05), location: 1),
            ])
            body.stroke(bolt, with: .linearGradient(rim, startPoint: CGPoint(x: bounds.minX, y: bounds.minY),
                                                    endPoint: CGPoint(x: bounds.minX + 0.4 * bounds.width, y: bounds.maxY)),
                        style: StrokeStyle(lineWidth: 13, lineJoin: .round))
            let g = Gradient(colors: [Color(hex: 0x3C3F47), Color(hex: 0x0E0F12)])
            let shade = GraphicsContext.Shading.linearGradient(g, startPoint: CGPoint(x: 0, y: bounds.minY), endPoint: CGPoint(x: 0, y: bounds.maxY))
            body.fill(bolt, with: shade)
            body.stroke(bolt, with: shade, style: round)
            var shine = Path()
            shine.move(to: CGPoint(x: 150, y: 42))
            shine.addQuadCurve(to: CGPoint(x: 116, y: 100), control: CGPoint(x: 128, y: 70))
            body.stroke(shine, with: .color(Color(hex: 0xD3D7DE, opacity: 0.4)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
        drawEyes(&body)

        if mood != .working, mood != .driving, !small { drawSignal(&ctx) }
    }

    static func flashShading(_ r: CGRect) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [FastyTheme.flash, FastyTheme.ember]),
                        startPoint: CGPoint(x: r.minX, y: r.minY), endPoint: CGPoint(x: r.minX + 0.6 * r.width, y: r.maxY))
    }

    private func drawSparks(_ ctx: inout GraphicsContext) {
        guard !sparks.isEmpty else { return }
        let width: CGFloat = small ? 13 : 7
        for (i, seg) in Bolt.sparks.enumerated() {
            let v = i < sparks.count ? max(0, min(1, sparks[i])) : 0
            guard v > 0.01 else { continue }
            let s = 0.2 + 0.8 * v
            let end = CGPoint(x: seg.0.x + (seg.1.x - seg.0.x) * s, y: seg.0.y + (seg.1.y - seg.0.y) * s)
            var p = Path()
            p.move(to: seg.0)
            p.addLine(to: end)
            var c = ctx
            c.opacity = min(1, 0.25 + v) * min(1, v * 5)
            let r = CGRect(x: min(seg.0.x, seg.1.x), y: min(seg.0.y, seg.1.y),
                           width: abs(seg.1.x - seg.0.x), height: abs(seg.1.y - seg.0.y))
            c.stroke(p, with: Self.flashShading(r), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    private var eyeColor: Color { dark ? Self.inkEye : (small ? .white : Self.eyeLight) }

    /// Eyes are drawn larger below 40 pt so they stay readable (at least ~2 px at 24 pt).
    private func drawEyes(_ ctx: inout GraphicsContext) {
        var c = ctx
        if small {
            c.translateBy(x: 157, y: 63)
            c.scaleBy(x: 1.45, y: 1.45)
            c.translateBy(x: -157, y: -63)
        }
        let fill = GraphicsContext.Shading.color(eyeColor)
        func capsules(_ x1: CGFloat, _ x2: CGFloat, _ y: CGFloat, _ w: CGFloat = 9, _ h: CGFloat = 18) {
            for x in [x1, x2] {
                c.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: w / 2), with: fill)
            }
        }
        func arcs(down: Bool) {
            let lift: CGFloat = down ? 5 : -9
            for x in [CGFloat(141), 161] {
                var p = Path()
                p.move(to: CGPoint(x: x, y: 64))
                p.addQuadCurve(to: CGPoint(x: x + 13, y: 64), control: CGPoint(x: x + 6.5, y: 64 + lift))
                c.stroke(p, with: fill, style: StrokeStyle(lineWidth: small ? 4.4 : 3.6, lineCap: .round))
            }
        }
        switch mood {
        case .listening: capsules(143, 163, 50)
        case .thinking: capsules(139, 159, 50)
        case .working: capsules(149, 169, 56)
        case .waiting: capsules(143, 163, 63, 9, 10)
        case .asking:
            c.fill(Path(roundedRect: CGRect(x: 143, y: 57, width: 9, height: 15), cornerRadius: 4.5), with: fill)
            c.fill(Path(roundedRect: CGRect(x: 163, y: 49, width: 9, height: 22), cornerRadius: 4.5), with: fill)
        case .driving: capsules(138, 158, 60)
        case .attention: capsules(141, 162, 56, 11, 11)
        case .done: arcs(down: false)
        case .sleeping: arcs(down: true)
        case .ready: capsules(143, 163, 54)
        }
    }

    /// The mood's one small signal: silver marks, orange "?", yellow-to-orange speed lines.
    private func drawSignal(_ ctx: inout GraphicsContext) {
        let sig = dark ? Color(hex: 0x9EA3AB) : Color(hex: 0x8E939C)
        let s = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
        func stroke(_ build: (inout Path) -> Void, color: Color? = nil, style: StrokeStyle = s, opacity: Double = 1) {
            var p = Path()
            build(&p)
            var c = ctx
            c.opacity = opacity
            c.stroke(p, with: .color(color ?? sig), style: style)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color? = nil) {
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(color ?? sig))
        }
        switch mood {
        case .listening:
            stroke { $0.addArc(center: CGPoint(x: 224, y: 72), radius: 16, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false) }
            stroke({ $0.addArc(center: CGPoint(x: 238, y: 72), radius: 28, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false) }, opacity: 0.55)
        case .thinking:
            dot(214, 48, 4); dot(229, 35, 5); dot(246, 21, 6.5)
        case .working:
            for (y, x1, x2) in [(CGFloat(104), CGFloat(28), CGFloat(72)), (128, 40, 80), (152, 54, 88)] {
                var p = Path()
                p.move(to: CGPoint(x: x1, y: y))
                p.addLine(to: CGPoint(x: x2, y: y))
                ctx.stroke(p, with: .linearGradient(Gradient(colors: [FastyTheme.flash, FastyTheme.ember]),
                                                     startPoint: CGPoint(x: 28, y: 0), endPoint: CGPoint(x: 90, y: 0)),
                           style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        case .waiting:
            stroke { $0.addEllipse(in: CGRect(x: 222, y: 42, width: 28, height: 28)) }
            stroke {
                $0.move(to: CGPoint(x: 236, y: 56)); $0.addLine(to: CGPoint(x: 236, y: 47))
                $0.move(to: CGPoint(x: 236, y: 56)); $0.addLine(to: CGPoint(x: 243, y: 60))
            }
        case .asking:
            stroke({
                $0.move(to: CGPoint(x: 226, y: 42))
                $0.addQuadCurve(to: CGPoint(x: 237, y: 30), control: CGPoint(x: 226, y: 30))
                $0.addQuadCurve(to: CGPoint(x: 248, y: 41), control: CGPoint(x: 248, y: 30))
                $0.addQuadCurve(to: CGPoint(x: 237, y: 52), control: CGPoint(x: 248, y: 49))
                $0.addLine(to: CGPoint(x: 237, y: 58))
            }, color: FastyTheme.ember)
            dot(237, 68, 3.2, FastyTheme.ember)
        case .driving:
            var p = Path()
            p.move(to: CGPoint(x: 42, y: 140))
            for pt in [(42, 182), (52, 173), (59, 189), (66, 186), (59, 170), (72, 170)] {
                p.addLine(to: CGPoint(x: pt.0, y: pt.1))
            }
            p.closeSubpath()
            ctx.fill(p, with: .color(.white))
            ctx.stroke(p, with: .color(Color(hex: 0x16181D)), style: StrokeStyle(lineWidth: 2.6, lineJoin: .round))
        case .attention:
            stroke { $0.move(to: CGPoint(x: 237, y: 30)); $0.addLine(to: CGPoint(x: 237, y: 56)) }
            dot(237, 67, 3.4)
        case .done:
            stroke { $0.move(to: CGPoint(x: 224, y: 50)); $0.addLine(to: CGPoint(x: 234, y: 61)); $0.addLine(to: CGPoint(x: 252, y: 38)) }
        case .sleeping:
            stroke({ $0.move(to: CGPoint(x: 216, y: 52)); $0.addLine(to: CGPoint(x: 228, y: 52)); $0.addLine(to: CGPoint(x: 216, y: 64)); $0.addLine(to: CGPoint(x: 228, y: 64)) },
                   style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
            stroke({ $0.move(to: CGPoint(x: 236, y: 30)); $0.addLine(to: CGPoint(x: 246, y: 30)); $0.addLine(to: CGPoint(x: 236, y: 40)); $0.addLine(to: CGPoint(x: 246, y: 40)) },
                   style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round), opacity: 0.6)
        case .ready:
            break
        }
    }
}

/// The lockup: Fasty with its flash echo, followed by the lower-case wordmark.
public struct FastyLockup: View {
    var size: CGFloat
    public init(size: CGFloat = 28) { self.size = size }
    public var body: some View {
        HStack(spacing: size * 0.18) {
            CharacterView(size: size * 1.05, echo: true)
            Text("fasty")
                .font(.system(size: size * 0.86, weight: .semibold))
                .tracking(-size * 0.04)
                .foregroundStyle(FastyTheme.text)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fasty")
    }
}
