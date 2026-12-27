import AppKit
import FastyPlatform
import QuartzCore

/// How smoothly one movement of the stage was drawn (STAGE_PLAN 5).
public struct StageFrames: Sendable, Equatable {
    public var count = 0
    /// Frames that came after the screen had already shown the one before twice.
    public var late = 0
    /// The longest one frame took to draw.
    public var slowestMs = 0.0
}

/// The stage on the screen (STAGE_PLAN 3.2): the shade with its openings and the drawing over
/// it, in one click-through panel on the display that is being explained. It lies under Fasty's
/// own island, never takes the focus, and is not in Fasty's own pictures (the drawing is put
/// onto those by the same renderer).
@MainActor
public final class StageOverlay {
    private var panel: NSPanel?
    private let view = StageLayerView()

    public init() {}

    /// Called after each movement with how it was drawn.
    public var onFrames: ((StageFrames) -> Void)? {
        get { view.onFrames }
        set { view.onFrames = newValue }
    }

    public func show(_ stage: StageView?) {
        if let stage, panel == nil || view.motion.display != stage.display { open(on: stage.display) }
        view.motion.still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.motion.show(stage, at: CACurrentMediaTime())
        view.run { [weak self] in self?.panel?.orderOut(nil) }
        if stage != nil { panel?.orderFrontRegardless() }
    }

    private func open(on display: CGRect) {
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            // Below the island, the task panel and the answers.
            p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.sharingType = .none
            p.contentView = view
            return p
        }()
        panel = p
        p.setFrame(appKitRect(display), display: false)
    }
}

/// Draws the stage with one layer for the shade and one for each mark.
@MainActor
final class StageLayerView: NSView {
    var motion = StageMotion()
    private let shade = CAShapeLayer()
    private var layers: [String: CALayer] = [:]
    /// What a layer's picture was made of.
    private var made: [String: (mark: StageMark, progress: Double)] = [:]
    private var link: CADisplayLink?
    private var onEmpty: () -> Void = {}
    var onFrames: ((StageFrames) -> Void)?
    private var frames = StageFrames()
    private var lastFrame: CFTimeInterval?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        shade.fillColor = StageInk.colour(StageInk.ground)
        shade.fillRule = .evenOdd
        shade.opacity = 0
        layer?.addSublayer(shade)
    }

    required init?(coder: NSCoder) { nil }

    /// Draws until nothing moves. `empty`: nothing is left to show.
    func run(empty: @escaping () -> Void) {
        onEmpty = empty
        draw()
        guard link == nil, !motion.settled(at: CACurrentMediaTime()) else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick() {
        let began = CACurrentMediaTime()
        draw()
        frames.count += 1
        frames.slowestMs = max(frames.slowestMs, ((CACurrentMediaTime() - began) * 10_000).rounded() / 10)
        if let link {
            if let lastFrame, link.timestamp - lastFrame > link.duration * 1.5 { frames.late += 1 }
            lastFrame = link.timestamp
        }
        guard motion.settled(at: CACurrentMediaTime()) else { return }
        link?.invalidate()
        link = nil
        lastFrame = nil
        draw()
        onFrames?(frames)
        frames = StageFrames()
    }

    /// The same drawing, wherever it is.
    private static func same(_ a: StageMark, _ b: StageMark) -> Bool {
        a.tone == b.tone && a.back == b.back && a.moved(by: CGPoint(x: b.frame.minX - a.frame.minX, y: b.frame.minY - a.frame.minY)).shape == b.shape
    }

    /// Global points (y down) to the view's own (y up).
    private func local(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - motion.display.minX, y: motion.display.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func draw() {
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let drawn = motion.drawn(at: now)
        shade.frame = CGRect(origin: .zero, size: motion.display.isNull ? .zero : motion.display.size)
        shade.opacity = Float(motion.shade(at: now))
        if shade.opacity > 0 {
            shade.path = StageRenderer.dark(shade.bounds, clear: drawn.compactMap { d in
                switch d.mark.shape { case .opening, .page: StageRenderer.clear(local(d.frame)); default: nil }
            })
        }
        let ids = Set(drawn.map(\.mark.id))
        for (id, l) in layers where !ids.contains(id) {
            l.removeFromSuperlayer()
            layers[id] = nil
            made[id] = nil
        }
        let scale = window?.backingScaleFactor ?? 2
        for (z, d) in drawn.enumerated() {
            let l = layers[d.mark.id] ?? {
                let l = CALayer()
                layers[d.mark.id] = l
                layer?.addSublayer(l)
                return l
            }()
            // The same drawing in another place is moved, not drawn again.
            let own = StageRenderer.bounds(d.mark), was = made[d.mark.id]
            let same = was.map { $0.progress == d.progress && Self.same($0.mark, d.mark) } ?? false
            if !same {
                l.contents = StageRenderer.image(d.mark, progress: d.progress, in: own, scale: scale)
                l.contentsScale = scale
                made[d.mark.id] = (d.mark, d.progress)
            }
            var place = d.frame.insetBy(dx: -StageRenderer.margin, dy: -StageRenderer.margin)
            if case .opening = d.mark.shape {
                // Its corners keep their form while it changes size.
                l.contentsCenter = CGRect(x: 0.45, y: 0.45, width: 0.1, height: 0.1)
            } else {
                place = own.offsetBy(dx: d.frame.midX - d.mark.frame.midX, dy: d.frame.midY - d.mark.frame.midY)
            }
            l.frame = local(place)
            l.opacity = Float(d.opacity)
            l.zPosition = CGFloat(z + 1)
        }
        if drawn.isEmpty, motion.isEmpty, motion.settled(at: now) { onEmpty() }
    }
}
