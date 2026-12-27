import AppKit
import Combine
import FastyCore
import SwiftUI

/// The menu bar item (docs/BRAND_PLAN.md §5.1): Fasty's flat silhouette as a template image, a
/// small state dot (blue listening, yellow working, orange needs you) and a slash when the
/// microphone is off.
public enum MenuBarIcon {
    public enum Dot: Sendable { case listening, working, needsYou }

    static let size = NSSize(width: 18, height: 18)

    /// The icon for a state. Without a dot it is a template image that macOS tints; with a dot
    /// the silhouette follows the menu bar's appearance and the dot keeps its colour.
    @MainActor
    public static func image(dot: Dot?, micOff: Bool) -> NSImage {
        let image = NSImage(size: size, flipped: true) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map {
                $0 == .darkAqua || $0 == .vibrantDark
            } ?? false
            let fg = dot == nil ? NSColor.black : (dark ? NSColor.white : NSColor.black)
            draw(in: cg, rect: rect, color: fg.cgColor, micOff: micOff)
            if let dot {
                let d: CGFloat = 7
                let r = CGRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)
                // A ring in the bar's colour separates the dot from the bolt.
                cg.setBlendMode(.clear)
                cg.fillEllipse(in: r.insetBy(dx: -1.5, dy: -1.5))
                cg.setBlendMode(.normal)
                cg.setFillColor(color(dot).cgColor)
                cg.fillEllipse(in: r)
            }
            return true
        }
        image.isTemplate = dot == nil
        return image
    }

    static func color(_ dot: Dot) -> NSColor {
        switch dot {
        case .listening: NSColor(hex: 0x3E8BD8)
        case .working: NSColor(hex: 0xF5B301)
        case .needsYou: NSColor(hex: 0xF0661A)
        }
    }

    /// Fasty's silhouette, fitted to `rect` (a flipped context).
    static func draw(in cg: CGContext, rect: CGRect, color: CGColor, micOff: Bool) {
        let box = Bolt.tightBox
        let scale = min(rect.width / box.width, rect.height / box.height)
        cg.saveGState()
        cg.translateBy(x: rect.minX + (rect.width - box.width * scale) / 2, y: rect.minY + (rect.height - box.height * scale) / 2)
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -box.minX, y: -box.minY)
        let path = Bolt.path.cgPath
        cg.setFillColor(color)
        cg.setStrokeColor(color)
        cg.setLineJoin(.round)
        cg.setLineWidth(12)
        cg.addPath(path)
        cg.drawPath(using: .fillStroke)
        if micOff {
            // A slash, with a gap cut either side so it reads against the bolt.
            cg.setLineCap(.round)
            cg.setBlendMode(.clear)
            cg.setLineWidth(40)
            cg.move(to: CGPoint(x: 70, y: 40)); cg.addLine(to: CGPoint(x: 236, y: 206)); cg.strokePath()
            cg.setBlendMode(.normal)
            cg.setLineWidth(18)
            cg.move(to: CGPoint(x: 70, y: 40)); cg.addLine(to: CGPoint(x: 236, y: 206)); cg.strokePath()
        }
        cg.restoreGState()
    }
}

/// Keeps the status item's icon and description in step with Fasty's state.
@MainActor
public final class MenuBarStatus {
    private let item: NSStatusItem
    private let model: AppModel
    private var observer: AnyCancellable?
    private var last: (MenuBarIcon.Dot?, Bool)?

    public init(item: NSStatusItem, model: AppModel) {
        self.item = item
        self.model = model
        update()
        observer = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
        }
    }

    public static func dot(for mood: FastyMood) -> MenuBarIcon.Dot? {
        switch mood {
        case .listening: .listening
        case .thinking, .working, .waiting: .working
        case .asking, .attention, .driving: .needsYou
        case .ready, .done, .sleeping: nil
        }
    }

    /// The menu bar mirrors the island's icon (voice plan 4.2): what needs you first, then the
    /// listening state. Ignoring and shadow look like listening: a plain bolt.
    public static func dot(mood: FastyMood, icon: VoiceState) -> MenuBarIcon.Dot? {
        switch mood {
        case .asking, .attention, .driving: return .needsYou
        case .thinking, .working, .waiting: return .working
        default: break
        }
        switch icon {
        case .hearingYou: return .listening
        case .working: return .working
        case .listening, .ignoring, .notListening, .shadow: return nil
        }
    }

    private func update() {
        let dot = Self.dot(mood: model.mood, icon: model.iconState)
        let micOff = model.iconState == .notListening
        let label = model.iconAccessibilityLabel
        item.button?.toolTip = label + (model.listeningNote.map { " · \($0)" } ?? "")
        item.button?.setAccessibilityLabel(label)
        if let last, last.0 == dot, last.1 == micOff { return }
        last = (dot, micOff)
        item.button?.image = MenuBarIcon.image(dot: dot, micOff: micOff)
    }
}
