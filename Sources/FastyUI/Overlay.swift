import AppKit
import FastyCore
import FastyPlatform
import SwiftUI

/// Converts global Quartz points (origin top-left of the main display) to AppKit screen
/// coordinates (origin bottom-left).
@MainActor
func appKitRect(_ quartz: CGRect) -> CGRect {
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGRect(x: quartz.minX, y: mainHeight - quartz.maxY, width: quartz.width, height: quartz.height)
}

/// Fasty's drawn cursors, one per window a task acts in (VISIBLE_MULTITASK_PLAN 9). There is
/// one real pointer and one keyboard focus; these show where each action lands. Each moves to
/// its own window's target just before the action and fades once that window has had no action
/// for `fadeAfter`. Pure, so it is tested without drawing.
public struct FastyCursors: Equatable, Sendable {
    /// How long a window's cursor stays after its last action.
    public static let fadeAfter: TimeInterval = 3
    /// Where each window's cursor is, by window number (0: a window not known), in the
    /// coordinates it was given.
    public private(set) var points: [Int: CGPoint] = [:]
    private var lastAction: [Int: Date] = [:]

    public init() {}

    /// The cursor of `window` moves to `point` for an action now.
    public mutating func move(window: Int?, to point: CGPoint, at now: Date) {
        let k = window ?? 0
        points[k] = point
        lastAction[k] = now
    }

    /// Cursors whose window has had no action for `fadeAfter` go.
    public mutating func fade(at now: Date) {
        for (k, t) in lastAction where now.timeIntervalSince(t) >= Self.fadeAfter {
            points[k] = nil
            lastAction[k] = nil
        }
    }

    public mutating func clear() {
        points = [:]
        lastAction = [:]
    }
}

/// What the overlay currently shows.
@MainActor
final class OverlayState: ObservableObject {
    @Published var target: CGRect?
    @Published var targetVerb = ""
    /// Fasty's own pointers, one per window it acts in, drawn where the actions land (AppKit
    /// screen coordinates).
    @Published var cursors = FastyCursors()
    @Published var working = false
}

/// A transparent, click-through panel over every display (plan 8.5). Never takes focus and is
/// excluded from Fasty's own screen capture.
@MainActor
public final class OverlayController {
    private var panels: [NSPanel] = []
    private let state = OverlayState()
    private var clearTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?

    public init() {
        rebuild()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels = NSScreen.screens.map { screen in
            let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.sharingType = .none
            p.setFrame(screen.frame, display: false)
            let view = OverlayView(state: state, screenFrame: screen.frame)
            p.contentView = NSHostingView(rootView: view)
            p.orderFrontRegardless()
            return p
        }
    }

    public func setWorking(_ working: Bool) {
        state.working = working
        if !working {
            state.target = nil
            state.cursors.clear()
        }
    }

    /// Highlight the target and move the cursor of the window acted in (`window`, its number) to
    /// it just before an action (plan 8.5, VISIBLE_MULTITASK_PLAN 9). Other windows' cursors stay
    /// where they last acted until they fade.
    public func showTarget(_ quartzRect: CGRect, verb: String, window: Int?) {
        let r = appKitRect(quartzRect)
        state.target = r
        state.targetVerb = verb
        withAnimation(.easeOut(duration: 0.12)) { state.cursors.move(window: window, to: CGPoint(x: r.midX, y: r.midY), at: Date()) }
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { self?.state.target = nil }
        }
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            while !Task.isCancelled, self?.state.cursors.points.isEmpty == false {
                try? await Task.sleep(for: .milliseconds(500))
                withAnimation(.easeOut(duration: 0.3)) { self?.state.cursors.fade(at: Date()) }
            }
        }
    }
}

struct OverlayView: View {
    @ObservedObject var state: OverlayState
    let screenFrame: CGRect

    /// AppKit screen rect → SwiftUI coordinates inside this screen's panel (origin top-left).
    func local(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX, y: screenFrame.maxY - r.maxY, width: r.width, height: r.height)
    }

    func local(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                if state.working {
                    // A thin yellow-to-orange edge while Fasty works.
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(FastyTheme.energy, lineWidth: 2.5)
                        .opacity(0.7)
                        .ignoresSafeArea()
                }
                if let t = state.target, screenFrame.intersects(t) {
                    TargetRing(rect: local(t), label: state.targetVerb, bounds: screenFrame.size)
                }
                ForEach(state.cursors.points.keys.sorted(), id: \.self) { k in
                    if let c = state.cursors.points[k], screenFrame.insetBy(dx: -1, dy: -1).contains(c) {
                        FastyCursor().offset(x: local(c).x, y: local(c).y)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The orange ring that marks what Fasty is about to touch, with a white halo so it reads on
/// any background, and a small ink label ("click · Send").
struct TargetRing: View {
    let rect: CGRect
    let label: String
    let bounds: CGSize

    var body: some View {
        let r = rect.insetBy(dx: -5, dy: -5)
        let labelWidth = CGFloat(label.count) * 7.2 + 18
        // Above the ring if there is room, else to its left (Fasty's pointer sits to the lower
        // right of the target), else below.
        let pos: CGPoint = {
            if r.minY > 30 { return CGPoint(x: min(max(r.minX, 4), bounds.width - labelWidth - 4), y: r.minY - 26) }
            if r.minX - labelWidth - 8 > 4 { return CGPoint(x: r.minX - labelWidth - 8, y: r.midY - 10) }
            return CGPoint(x: min(max(r.minX, 4), bounds.width - labelWidth - 4), y: r.maxY + 6)
        }()
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white, lineWidth: 6)
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
            RoundedRectangle(cornerRadius: 8)
                .stroke(FastyTheme.energy, lineWidth: 3)
                .background(RoundedRectangle(cornerRadius: 8).fill(FastyTheme.flash.opacity(0.08)))
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(FastyTheme.ink).overlay(Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 1)))
                    .offset(x: pos.x, y: pos.y)
            }
        }
    }
}

/// Fasty's pointer: an ink arrow with a white edge and a small yellow-to-orange bolt, distinct
/// from the system cursor. The arrow's tip sits on the point being acted on.
struct FastyCursor: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var p = Path()
                p.move(to: CGPoint(x: 2, y: 2))
                p.addLine(to: CGPoint(x: 2, y: 22))
                p.addLine(to: CGPoint(x: 7.5, y: 17))
                p.addLine(to: CGPoint(x: 11.5, y: 25.5))
                p.addLine(to: CGPoint(x: 15, y: 24))
                p.addLine(to: CGPoint(x: 11, y: 15.5))
                p.addLine(to: CGPoint(x: 18, y: 15.5))
                p.closeSubpath()
                ctx.fill(p, with: .color(FastyTheme.ink))
                ctx.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
            }
            .frame(width: 22, height: 28)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            Canvas { ctx, size in
                var d = FastyDrawing(mood: .ready, dark: false, small: true, echo: false, sparks: [], silhouetteOnly: true)
                d.silhouetteColor = FastyTheme.flash
                d.draw(in: &ctx, size: size)
            }
            .frame(width: 13, height: 13)
            .frame(width: 20, height: 20)
            .background(Circle().fill(FastyTheme.ink))
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.2))
                .offset(x: 16, y: 18)
        }
        .offset(x: -2, y: -2)
    }
}
