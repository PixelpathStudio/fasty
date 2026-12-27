import AppKit
import FastyPlatform
import SwiftUI

/// Fasty's design tokens (docs/BRAND_PLAN.md §4 and §6). Cool whites and greys carry every
/// surface, Fasty brings black and silver, and yellow-to-orange appears only where there is
/// energy. Every colour adapts to light and dark mode; the island and windows follow the mode.
public enum FastyTheme {
    // MARK: Brand colours (fixed)

    public static let inkHex = StageInk.ink
    public static let ink = Color(hex: StageInk.ink)
    public static let graphite = Color(hex: 0x26282C)
    public static let steel = Color(hex: 0x5E636B)
    public static let silver = Color(hex: 0xB3B7BE)
    public static let mist = Color(hex: 0xE4E6EA)
    public static let frost = Color(hex: 0xF7F8FA)
    /// Yellow: working, progress, the suggested answer. Text on it is always ink.
    public static let flash = Color(hex: StageInk.flash)
    /// Orange: questions, the target ring. Text on it is always ink.
    public static let ember = Color(hex: StageInk.ember)
    /// Yellow-to-orange, for the flash echo, sparks and speed lines.
    public static let energy = LinearGradient(colors: [flash, ember], startPoint: .topLeading, endPoint: .bottomTrailing)

    // MARK: Adaptive colours

    /// Window and panel ground.
    public static let ground = Color(light: 0xFFFFFF, dark: StageInk.ground)
    /// Raised fills inside a panel (cards, fields, the command box).
    public static let raised = Color(light: 0xF7F8FA, dark: StageInk.raised)
    /// Hairlines and borders.
    public static let line = Color(light: 0xE4E6EA, dark: StageInk.hairline)
    public static let text = Color(light: StageInk.ink, dark: StageInk.text)
    /// Second text: steel on white (6:1), light grey on ink.
    public static let secondary = Color(light: 0x5E636B, dark: StageInk.quiet)
    /// Yellow as text or a thin mark on the ground: deep amber on white (4.9:1), flash on ink.
    public static let flashText = Color(light: 0x9A6700, dark: 0xF5B301)
    /// Orange as text on the ground: deep orange on white (5.2:1), ember on ink.
    public static let emberText = Color(light: 0xC2410C, dark: 0xF58A4E)
    /// Listening (sky). Also focus rings.
    public static let listening = Color(light: 0x2F78C4, dark: 0x5AA2E6)
    /// Stop and problems. White text on it (5.6:1).
    public static let stop = Color(hex: 0xC62828)
    public static let stopText = Color(light: 0xC62828, dark: 0xFF7A70)
    public static let done = Color(light: 0x2E7D52, dark: 0x5CC08A)
    /// Primary button fill (ink on light, white on dark) and its label.
    public static let primary = Color(light: 0x111214, dark: 0xF2F3F5)
    public static let onPrimary = Color(light: 0xFFFFFF, dark: 0x111214)
    /// The island's wings: white in light mode, black in dark mode. The notch stays black.
    public static let islandWing = Color(light: 0xFFFFFF, dark: 0x000000)
    public static let islandText = Color(light: 0x111214, dark: 0xF2F3F5)

    // MARK: Shape, spacing, motion

    public enum Radius {
        public static let small: CGFloat = 8
        public static let medium: CGFloat = 12
        public static let large: CGFloat = 16
        /// The expanded island's bottom corners.
        public static let island: CGFloat = 24
    }

    /// 4-point spacing grid.
    public static func space(_ n: CGFloat) -> CGFloat { 4 * n }

    /// Brand motion (docs/BRAND_PLAN.md §6): 120 ms snap, 220 ms settle; all motion off with
    /// Reduce Motion. Fasty's own reactions are built from these two (`FastyMotion`).
    public enum Motion {
        public static let snapSeconds = 0.12
        public static let settleSeconds = 0.22
        public static let snap = Animation.easeOut(duration: snapSeconds)
        public static let settle = Animation.easeInOut(duration: settleSeconds)
    }

    /// Minimum hit target in the island (plan §7).
    public static let islandHitTarget: CGFloat = 28

    // MARK: Type (SF Pro inside the app; mono for the steps Fasty takes)

    public static func title(_ size: CGFloat = 15) -> Font { .system(size: size, weight: .semibold) }
    public static func body(_ size: CGFloat = 13) -> Font { .system(size: size) }
    public static func mono(_ size: CGFloat = 12) -> Font { .system(size: size, design: .monospaced) }
}

extension Color {
    init(hex: Int, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    /// A colour that follows the view's light or dark appearance.
    init(light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: Buttons

/// Fasty's button styles: primary (ink, or white on dark), secondary (outlined), stop (red),
/// and quiet (text only). All have a sky focus ring and at least a 28-pt hit target.
public struct FastyButtonStyle: ButtonStyle {
    public enum Kind: Sendable { case primary, secondary, stop, quiet, suggested }
    var kind: Kind
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    public init(_ kind: Kind, compact: Bool = false) {
        self.kind = kind
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(minHeight: compact ? 26 : 30)
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.small, style: .continuous)
                .strokeBorder(border, lineWidth: 1))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(Rectangle())
    }

    private var foreground: Color {
        switch kind {
        case .primary: FastyTheme.onPrimary
        case .stop: .white
        case .suggested: FastyTheme.ink
        case .secondary, .quiet: FastyTheme.text
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: FastyTheme.primary
        case .stop: FastyTheme.stop
        case .suggested: FastyTheme.flash
        case .secondary: FastyTheme.raised
        case .quiet: .clear
        }
    }

    private var border: Color {
        switch kind {
        case .secondary: FastyTheme.line
        case .primary, .stop, .suggested: contrast == .increased ? FastyTheme.text : .clear
        case .quiet: .clear
        }
    }
}

extension ButtonStyle where Self == FastyButtonStyle {
    public static func fasty(_ kind: FastyButtonStyle.Kind, compact: Bool = false) -> FastyButtonStyle {
        FastyButtonStyle(kind, compact: compact)
    }
}

/// A small round label for a state: a coloured dot and a word (colour is never the only signal).
struct StatePill: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(FastyTheme.text)
        }
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(FastyTheme.raised))
        .overlay(Capsule().strokeBorder(FastyTheme.line, lineWidth: 1))
    }
}
