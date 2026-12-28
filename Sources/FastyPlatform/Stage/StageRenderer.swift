import AppKit
import CoreGraphics
import CoreText
import Foundation

/// The one drawing of the stage's marks (STAGE_PLAN 3.1). The overlay draws each mark with it
/// while the mark grows; the capturer draws all of them with it onto the picture the model
/// reads. So both show the same thing, and there is no second drawing to keep in step.
public enum StageRenderer {
    /// A stroke on the screen itself; a line of a drawing, and the same while it is told; a line
    /// that only orders the ground. Fine: the words are what is read.
    static let line: CGFloat = 2.25, thin: CGFloat = 1.25, told: CGFloat = 2, faint: CGFloat = 0.38
    /// How far a mark's lines and heads reach past its points.
    public static let margin: CGFloat = 36

    // MARK: - Words

    static func font(_ size: CGFloat, _ face: StageText.Face = .strong) -> CTFont {
        switch face {
        case .hand: note(size) as CTFont
        case .plain, .quiet: NSFont.systemFont(ofSize: size, weight: .regular) as CTFont
        case .strong, .title: NSFont.systemFont(ofSize: size, weight: .medium) as CTFont
        }
    }

    /// The face of notes: the system's serif, slanted, as a remark in a margin (VISUAL_PLAN 3.4).
    private static func note(_ size: CGFloat) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: .regular)
        guard let serif = plain.fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.italic) else { return plain }
        return NSFont(descriptor: serif, size: size) ?? plain
    }

    private static func set(_ s: String, _ size: CGFloat, _ face: StageText.Face, _ colour: CGColor) -> CTLine {
        var a: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size, face),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
        ]
        if face == .title { a[NSAttributedString.Key(kCTKernAttributeName as String)] = -0.012 * size }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: a))
    }

    public static func width(_ s: String, size: CGFloat, face: StageText.Face = .strong) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(set(s, size, face, StageInk.colour(0)), nil, nil, nil)).rounded(.up)
    }

    public static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.36).rounded(.up) }

    /// The room an icon takes before words of this size.
    static func iconRoom(_ size: CGFloat) -> CGFloat { size * 1.6 }

    /// The room before the first word, for its icon.
    static func lead(_ t: StageText) -> CGFloat { t.icon != nil ? iconRoom(t.size) : 0 }

    /// The room lines of text take, without padding.
    public static func size(_ t: StageText) -> CGSize {
        CGSize(width: (t.lines.map { width($0, size: t.size, face: t.face) }.max() ?? 0) + lead(t),
               height: CGFloat(t.lines.count) * lineHeight(t.size))
    }

    /// The system has a symbol of this name.
    public static func knows(icon name: String) -> Bool { NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil }

    /// `text` broken into lines no wider than `wide`. A single word wider than that is cut
    /// between its letters: nothing ever runs out of its box.
    public static func wrap(_ text: String, size: CGFloat, wide: CGFloat, face: StageText.Face = .strong, icon: String? = nil) -> StageText {
        var lines: [String] = []
        for paragraph in text.split(whereSeparator: \.isNewline) {
            var now = ""
            for word in paragraph.split(separator: " ").map(String.init) {
                let with = now.isEmpty ? word : now + " " + word
                if width(with, size: size, face: face) <= wide {
                    now = with
                    continue
                }
                if !now.isEmpty { lines.append(now) }
                now = word
                while width(now, size: size, face: face) > wide, now.count > 1 {
                    var n = now.count - 1
                    while n > 1, width(String(now.prefix(n)), size: size, face: face) > wide { n -= 1 }
                    lines.append(String(now.prefix(n)))
                    now = String(now.dropFirst(n))
                }
            }
            if !now.isEmpty { lines.append(now) }
        }
        return StageText(lines: lines.isEmpty ? [""] : lines, size: size, face: face, icon: icon)
    }

    /// The same, its lines about as long as each other: no word stands alone in the last one.
    public static func balanced(_ text: String, size: CGFloat, wide: CGFloat, face: StageText.Face = .strong) -> StageText {
        let widest = wrap(text, size: size, wide: wide, face: face)
        guard widest.lines.count > 1 else { return widest }
        var best = widest, low = wide / 2, high = wide
        while high - low > 8 {
            let middle = (low + high) / 2, t = wrap(text, size: size, wide: middle, face: face)
            if t.lines.count == widest.lines.count { (best, high) = (t, middle) } else { low = middle }
        }
        return best
    }

    // MARK: - Drawing

    /// Where `mark` may put colour, in global points.
    public static func bounds(_ mark: StageMark) -> CGRect { mark.frame.insetBy(dx: -margin, dy: -margin) }

    /// Draws one mark. `ctx` runs in global points, y down. `progress`: how far it has grown,
    /// 0…1: a stroke is drawn along its length, words and boxes come up out of clear.
    public static func draw(_ mark: StageMark, progress: CGFloat = 1, in ctx: CGContext) {
        let p = min(1, max(0, progress))
        guard p > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // What was marked before stays to be seen, and steps back behind what is told now.
        let past = mark.back && mark.isPutOnPage
        if past {
            ctx.setAlpha(0.4)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if past { ctx.endTransparencyLayer() } }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        /// A line of a mark on the screen: Fasty's colours for what is told now, else its tone.
        func hand(_ points: [CGPoint], closed: Bool = false, head: Bool = false) {
            stroke(trimmed(points, p), closed: closed && p == 1, head: head && p > 0.15, tone: mark.tone, in: ctx)
        }
        switch mark.shape {
        case .opening(let r):
            // Framed in the flash, as Fasty itself.
            ctx.setAlpha(p)
            gradientStroke(clear(r), width: line, across: r, in: ctx)
        case .page: break
        case .ground(let r):
            ctx.setAlpha(p)
            veil(r, radius: 20, in: ctx)
        case .area(let r):
            ctx.setAlpha(p)
            edge(r, mark, in: ctx)
        case .rule(let points, let head):
            ctx.setStrokeColor(StageInk.colour(StageInk.white, faint))
            ctx.setLineWidth(1)
            ctx.addPath(path(trimmed(points, p), closed: false, head: head ? 7 : 0))
            ctx.strokePath()
        case .bar(let r):
            // Grown from its foot, or from the left when it lies.
            let grown = r.width > r.height ? CGRect(x: r.minX, y: r.minY, width: r.width * p, height: r.height)
                : CGRect(x: r.minX, y: r.maxY - r.height * p, width: r.width, height: r.height * p)
            guard grown.width > 0.5, grown.height > 0.5 else { return }
            let k = min(4, grown.width / 2, grown.height / 2)
            outline(CGPath(roundedRect: grown, cornerWidth: k, cornerHeight: k, transform: nil), mark, across: r, in: ctx)
        case .dot(let r):
            ctx.setAlpha(p)
            outline(CGPath(ellipseIn: r, transform: nil), mark, across: r, in: ctx)
        case .label(let r, let text):
            ctx.setAlpha(p)
            // Words with nothing round them have the colour of their kind themselves.
            let own = mark.tone != .plain && mark.tone != .focus
            write(text, in: r, colour: own ? StageInk.colour(mark.tone.hex) : white, icon: StageInk.colour(mark.tone.hex), centred: !text.left, ctx)
        case .ring(let r): hand(StageSketch.ring(r, seed: mark.id))
        case .box(let r): hand(StageSketch.path(outline(box: r, radius: 8), seed: mark.id, closed: true))
        case .underline(let r):
            hand(StageSketch.path([CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)], seed: mark.id))
        case .highlight(let rects):
            // A marker pen: along one line of words after the other, and the words show through.
            var left = rects.reduce(0) { $0 + $1.width } * p
            for (i, r) in rects.enumerated() where left > 0 {
                let run = min(left, r.width)
                left -= r.width
                ctx.addPath(StageSketch.marker(CGRect(x: r.minX, y: r.minY, width: run, height: r.height), seed: mark.id + "\(i)"))
                ctx.setFillColor(StageInk.colour(mark.tone == .focus || mark.tone == .plain ? StageInk.marker : mark.tone.strokeHex, 0.28))
                ctx.fillPath()
                // Drawn under as well: the light alone must stay weak, or it dulls the words.
                stroke([CGPoint(x: r.minX + 2, y: r.maxY + 1), CGPoint(x: r.minX + run - 2, y: r.maxY + 1)], closed: false, tone: mark.tone, in: ctx)
            }
        case .cross(let r):
            // One stroke, then the other.
            let a = StageSketch.path([r.origin, CGPoint(x: r.maxX, y: r.maxY)], seed: mark.id + "a")
            let b = StageSketch.path([CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY)], seed: mark.id + "b")
            stroke(trimmed(a, min(1, p * 2)), closed: false, tone: mark.tone, in: ctx)
            if p > 0.5 { stroke(trimmed(b, p * 2 - 1), closed: false, tone: mark.tone, in: ctx) }
        case .pen(let points): hand(points)
        case .arrow(let points): hand(StageSketch.path(points, seed: mark.id), head: true)
        case .line(let points, let head):
            let shown = path(trimmed(points, p), closed: false, head: head && p > 0.15 ? 8 : 0)
            if mark.tone == .focus { gradientStroke(shown, width: told, across: shown.boundingBoxOfPath, in: ctx) } else {
                ctx.addPath(shown)
                ctx.setStrokeColor(StageInk.colour(mark.tone.hex, mark.tone == .plain ? 0.7 : 1))
                ctx.setLineWidth(thin)
                ctx.strokePath()
            }
        case .node(let r, let text):
            ctx.setAlpha(p)
            edge(r, mark, in: ctx)
            write(text, in: r, colour: white, icon: StageInk.colour(mark.tone.hex), centred: true, ctx)
        case .group(let r, let text):
            // A fine frame with its name in the corner.
            ctx.setAlpha(p)
            ctx.addPath(rounded(r, 16))
            ctx.setStrokeColor(StageInk.colour(StageInk.white, faint))
            ctx.setLineWidth(1)
            ctx.strokePath()
            let s = size(text)
            write(text, in: CGRect(x: r.minX + 16, y: r.minY + 12, width: s.width, height: s.height), colour: white, centred: false, ctx)
        case .words(let r, let text), .note(let r, let text):
            ctx.setAlpha(p)
            let own = mark.tone != .plain && mark.tone != .focus
            if text.card {
                // A small slip of white paper on the page, its edge in the colour of its kind.
                card(r, white, edge: own ? StageInk.colour(mark.tone.strokeHex) : StageInk.colour(StageInk.ink, 0.1), in: ctx)
                write(text, in: r, colour: StageInk.colour(StageInk.ink), centred: true, ctx)
            } else {
                write(text, in: r, colour: StageInk.colour(own ? mark.tone.hex : StageInk.marker), centred: true, ctx)
            }
        case .tag(let r, let text), .caption(let r, let text):
            ctx.setAlpha(p)
            if text.card { card(r, StageInk.colour(StageInk.raised), edge: StageInk.colour(StageInk.white, 0.16), in: ctx) }
            write(text, in: r, colour: white, centred: true, ctx)
        }
    }

    /// The marks drawn onto a picture that shows `shown` (global points), after it was taken.
    /// `ground`: the picture is not dark, so an idea gets the ground it is drawn on.
    public static func draw(_ marks: [StageMark], on image: CGImage, showing shown: CGRect, ground: Bool = true) -> CGImage {
        let visible = marks.filter { bounds($0).intersects(shown) }
        let w = image.width, h = image.height
        guard !visible.isEmpty, shown.width > 0, w > 0, h > 0, let ctx = canvas(w, h) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        turn(ctx, height: h, scale: CGFloat(w) / shown.width, origin: shown.origin)
        let idea = visible.filter(\.isIdea).reduce(CGRect.null) { $0.union($1.frame) }
        if ground, !idea.isNull { veil(idea.insetBy(dx: -24, dy: -24), radius: 20, in: ctx) }
        for m in visible.sorted(by: { ($0.layer, $0.order) < ($1.layer, $1.order) }) { draw(m, in: ctx) }
        return ctx.makeImage() ?? image
    }

    /// The whole stage as a picture, one pixel a point, without what is under it: a part of the
    /// screen it leaves clear is white.
    public static func photo(of v: StageView, over page: (image: CGImage, frame: CGRect)? = nil) -> EncodedImage? {
        let size = v.display.size
        guard size.width > 0, size.height > 0, let ctx = canvas(Int(size.width), Int(size.height)) else { return nil }
        // Something light, and the shade over it as dark as it is on the screen.
        ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        func turned(_ r: CGRect) -> CGRect { CGRect(x: r.minX - v.display.minX, y: v.display.maxY - r.maxY, width: r.width, height: r.height) }
        for o in v.pages + v.openings { ctx.fill(turned(o)) }
        if let page { ctx.draw(page.image, in: turned(page.frame)) }
        if v.shade {
            ctx.addPath(shade(of: v, turned))
            ctx.setFillColor(StageInk.colour(StageInk.ground, v.depth))
            ctx.fillPath()
        }
        guard let back = ctx.makeImage() else { return nil }
        let image = draw(v.marks, on: back, showing: v.display, ground: false)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return nil }
        return EncodedImage(data: data, mimeType: "image/jpeg", width: image.width, height: image.height)
    }

    /// One mark alone on clear ground: `rect` (global points) at `scale` pixels a point.
    public static func image(_ mark: StageMark, progress: CGFloat, in rect: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int((rect.width * scale).rounded(.up)), h = Int((rect.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = canvas(w, h) else { return nil }
        turn(ctx, height: h, scale: scale, origin: rect.origin)
        draw(mark, progress: progress, in: ctx)
        return ctx.makeImage()
    }

    /// The part of the display an opening leaves clear.
    public static func clear(_ r: CGRect) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: openingRadius(r), cornerHeight: openingRadius(r), transform: nil)
    }

    /// All of the display that is dark: without the pages and the parts left clear, which may lie
    /// in each other.
    public static func shade(of v: StageView, _ place: (CGRect) -> CGRect) -> CGPath {
        dark(CGRect(origin: .zero, size: v.display.size), clear: v.pages.map { clear(place($0)) } + v.openings.map { clear(place($0)) })
    }

    public static func dark(_ all: CGRect, clear: [CGPath]) -> CGPath {
        clear.reduce(CGPath(rect: all, transform: nil)) { $0.subtracting($1) }
    }

    // MARK: - Pieces

    private static let white = StageInk.colour(0xFFFFFF)

    private static func openingRadius(_ r: CGRect) -> CGFloat { min(10, r.width / 2, r.height / 2) }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// From here on `ctx` runs in global points with y down, `origin` at its upper left.
    private static func turn(_ ctx: CGContext, height: Int, scale: CGFloat, origin: CGPoint) {
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -origin.x, y: -origin.y)
    }

    /// A card's corners: the brand's medium radius, less on a small one.
    private static func rounded(_ r: CGRect, _ radius: CGFloat = 12) -> CGPath {
        let k = min(radius, r.width / 2, r.height * 0.26)
        return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
    }

    /// A solid card, with a soft shadow that lifts it off the page.
    private static func card(_ r: CGRect, _ colour: CGColor, edge: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * abs(ctx.ctm.a)), blur: 18 * abs(ctx.ctm.a), color: StageInk.colour(StageInk.ink, 0.2))
        ctx.addPath(rounded(r, 12))
        ctx.setFillColor(colour)
        ctx.fillPath()
        ctx.restoreGState()
        // Seen on a dark page too.
        ctx.addPath(rounded(r, 12))
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// The shade under one thing alone, where the screen is bright.
    private static func veil(_ r: CGRect, radius: CGFloat, in ctx: CGContext) {
        ctx.addPath(rounded(r, radius))
        ctx.setFillColor(StageInk.colour(StageInk.ground, StageInk.shade))
        ctx.fillPath()
    }

    /// The edge of a part, and nothing in it: the screen is seen through every part. In the
    /// colour of its kind; from yellow to orange and stronger while it is told.
    private static func edge(_ r: CGRect, _ mark: StageMark, in ctx: CGContext) { outline(rounded(r), mark, across: r, in: ctx) }

    private static func outline(_ shape: CGPath, _ mark: StageMark, across r: CGRect, in ctx: CGContext) {
        if mark.tone == .focus, !mark.back { return gradientStroke(shape, width: told, across: r, in: ctx) }
        ctx.addPath(shape)
        ctx.setStrokeColor(StageInk.colour(mark.tone.hex))
        ctx.setLineWidth(thin)
        ctx.strokePath()
    }

    private static func gradient() -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [StageInk.colour(StageInk.flash), StageInk.colour(StageInk.ember)] as CFArray,
                   locations: [0, 1])
    }

    private static func fillGradient(_ path: CGPath, across r: CGRect, in ctx: CGContext) {
        guard let g = gradient() else { return }
        ctx.saveGState()
        // A shadow comes from the shape; its colours are cut to it.
        ctx.addPath(path)
        ctx.setFillColor(StageInk.colour(StageInk.ember))
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(g, start: r.origin, end: CGPoint(x: r.maxX, y: r.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func gradientStroke(_ path: CGPath, width: CGFloat, across r: CGRect, in ctx: CGContext) {
        fillGradient(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2), across: r, in: ctx)
    }

    private static func path(_ points: [CGPoint], closed: Bool, head: CGFloat = 0) -> CGMutablePath {
        let path = CGMutablePath()
        if let first = points.first { path.move(to: first) }
        for (i, q) in points.enumerated().dropFirst() {
            // A corner between two long stretches is round.
            if i + 1 < points.count {
                let a = points[i - 1], b = points[i + 1], room = min(hypot(q.x - a.x, q.y - a.y), hypot(b.x - q.x, b.y - q.y)) / 2
                if room > 8 {
                    path.addArc(tangent1End: q, tangent2End: b, radius: min(10, room))
                    continue
                }
            }
            path.addLine(to: q)
        }
        if closed { path.closeSubpath() }
        if head > 0, let tip = points.last, let before = points.last(where: { hypot($0.x - tip.x, $0.y - tip.y) > 6 }) {
            let angle = atan2(tip.y - before.y, tip.x - before.x)
            for side in [CGFloat.pi - 0.5, CGFloat.pi + 0.5] {
                path.move(to: tip)
                path.addLine(to: CGPoint(x: tip.x + head * cos(angle + side), y: tip.y + head * sin(angle + side)))
            }
        }
        return path
    }

    /// A stroke on the screen itself, with a soft dark edge so it reads on any ground.
    private static func stroke(_ points: [CGPoint], closed: Bool, head: Bool = false, tone: StageTone, in ctx: CGContext) {
        guard points.count > 1 else { return }
        let path = path(points, closed: closed, head: head ? 12 : 0)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3 * abs(ctx.ctm.a), color: StageInk.colour(StageInk.ink, 0.25))
        if tone == .focus { gradientStroke(path, width: line, across: path.boundingBoxOfPath, in: ctx) } else {
            ctx.addPath(path)
            ctx.setStrokeColor(StageInk.colour(tone.strokeHex))
            ctx.setLineWidth(line)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func write(_ t: StageText, in r: CGRect, colour: CGColor, icon: CGColor? = nil, centred: Bool, _ ctx: CGContext) {
        let step = lineHeight(t.size)
        var y = r.midY - step * CGFloat(t.lines.count) / 2
        var r = r
        let room = lead(t)
        if room > 0 {
            let wide = size(t).width, left = centred ? r.midX - wide / 2 : r.minX
            if let name = t.icon {
                draw(icon: name, in: CGRect(x: left, y: r.midY - t.size * 0.6, width: t.size * 1.2, height: t.size * 1.2), colour: icon ?? colour, ctx)
            }
            r = CGRect(x: left + room, y: r.minY, width: wide - room, height: r.height)
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for s in t.lines {
            let x = centred ? r.midX - width(s, size: t.size, face: t.face) / 2 : r.minX
            let at = CGPoint(x: x, y: y + step / 2 + t.size * 0.35)
            ctx.textPosition = at
            CTLineDraw(set(s, t.size, t.face, colour), ctx)
            y += step
        }
    }

    /// A symbol of the system's in one colour, as large as it fits.
    private static func draw(icon name: String, in r: CGRect, colour: CGColor, _ ctx: CGContext) {
        guard let c = NSColor(cgColor: colour),
              let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
              .withSymbolConfiguration(.init(pointSize: r.height, weight: .medium).applying(.init(paletteColors: [c]))) else { return }
        let k = min(r.width / max(1, symbol.size.width), r.height / max(1, symbol.size.height))
        let size = CGSize(width: symbol.size.width * k, height: symbol.size.height * k)
        ctx.saveGState()
        // The picture is made with y up.
        ctx.translateBy(x: r.midX - size.width / 2, y: r.midY + size.height / 2)
        ctx.scaleBy(x: 1, y: -1)
        let g = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        symbol.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    // MARK: - Outlines

    static func outline(box r: CGRect, radius: CGFloat) -> [CGPoint] {
        let k = min(radius, r.width / 2, r.height / 2)
        var out = [CGPoint(x: r.minX + k, y: r.minY)]
        func corner(_ cx: CGFloat, _ cy: CGFloat, from: CGFloat) {
            for i in 0...8 {
                let a = from + CGFloat(i) / 8 * .pi / 2
                out.append(CGPoint(x: cx + k * cos(a), y: cy + k * sin(a)))
            }
        }
        corner(r.maxX - k, r.minY + k, from: -.pi / 2)
        corner(r.maxX - k, r.maxY - k, from: 0)
        corner(r.minX + k, r.maxY - k, from: .pi / 2)
        corner(r.minX + k, r.minY + k, from: .pi)
        return out
    }

    /// The first `share` of the way along these points.
    static func trimmed(_ points: [CGPoint], _ share: CGFloat) -> [CGPoint] {
        guard share < 1, points.count > 1 else { return points }
        let lengths = zip(points, points.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var left = lengths.reduce(0, +) * share
        var out = [points[0]]
        for (i, l) in lengths.enumerated() {
            if left >= l {
                out.append(points[i + 1])
                left -= l
            } else {
                let t = l > 0 ? left / l : 0
                out.append(CGPoint(x: points[i].x + (points[i + 1].x - points[i].x) * t, y: points[i].y + (points[i + 1].y - points[i].y) * t))
                break
            }
        }
        return out
    }
}
