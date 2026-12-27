import AppKit
import FastyCore
import SwiftUI

/// The reading panel (SMART_DESIGN_PLAN 5.8): an answer that is longer than the capsule holds
/// opens here, beside the task list, as headings and paragraphs. It scrolls, its text can be
/// selected and copied, nothing is cut, and it stays until it is dismissed or its task's row is
/// cleared; the row's "Read" opens it again. Never captured in screenshots and never in the tree
/// Fasty reads.
public enum AnswerPanel {
    public static let width: CGFloat = 420
    public static let headerHeight: CGFloat = 34
    public static let minTextHeight: CGFloat = 120
    public static let maxTextHeight: CGFloat = 560
    static let textPadding: CGFloat = 14
    static let blockSpacing: CGFloat = 10
    static let lineHeight: CGFloat = 18
    /// About how many characters of the body's type fit on one line of the panel.
    static let charactersPerLine = 58

    /// The height the text needs, by count of lines: a little generous, so a short answer shows
    /// whole without scrolling. Held between the smallest and the largest the panel is; a longer
    /// answer scrolls. `available`: the height of the display the panel is on.
    public static func textHeight(_ text: String, available: CGFloat = .infinity) -> CGFloat {
        var h = 2 * textPadding
        for b in LongAnswer.blocks(text) {
            let (words, perLine, line): (String, Int, CGFloat) = switch b {
            case .heading(let s): (s, charactersPerLine - 8, lineHeight + 3)
            case .paragraph(let s): (s, charactersPerLine, lineHeight)
            case .item(let s): (s, charactersPerLine - 4, lineHeight)
            }
            h += CGFloat(max(1, (words.count + perLine - 1) / perLine)) * line + blockSpacing
        }
        let most = min(maxTextHeight, max(minTextHeight, available * 0.7 - headerHeight))
        return min(most, max(minTextHeight, h))
    }
}

struct AnswerPanelView: View {
    var answer: OpenAnswer
    var textHeight: CGFloat
    var close: () -> Void = {}
    var copy: () -> Void = {}

    var body: some View {
        let blocks = LongAnswer.blocks(answer.text)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(TaskPanel.capitalized(answer.title))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FastyTheme.text)
                    .lineLimit(1).truncationMode(.tail)
                    .help(answer.title)
                Spacer(minLength: 4)
                Button(action: copy) {
                    Text("Copy").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(FastyTheme.flashText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy the answer")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(FastyTheme.secondary)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close the answer")
            }
            .padding(.horizontal, 12)
            .frame(height: AnswerPanel.headerHeight)
            Rectangle().fill(FastyTheme.line.opacity(0.6)).frame(height: 0.5)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: AnswerPanel.blockSpacing) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                        switch b {
                        case .heading(let s):
                            Text(s).font(.system(size: 14, weight: .semibold)).foregroundStyle(FastyTheme.text)
                                .padding(.top, 2)
                                .accessibilityAddTraits(.isHeader)
                        case .paragraph(let s):
                            Text(s).font(.system(size: 13)).foregroundStyle(FastyTheme.text).lineSpacing(2)
                        case .item(let s):
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("•").font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                                Text(s).font(.system(size: 13)).foregroundStyle(FastyTheme.text).lineSpacing(2)
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AnswerPanel.textPadding)
                .textSelection(.enabled)
            }
            .frame(height: textHeight)
        }
        .frame(width: AnswerPanel.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line.opacity(0.7), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        )
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fasty's answer: \(answer.title)")
    }
}

/// The reading panel's window: to the left of the task list, its foot level with the list's.
@MainActor
public final class AnswerPanelController {
    private let panel: NSPanel
    private let model: AppModel
    private var shown: OpenAnswer?
    private var shownHeight: CGFloat = 0
    private var clearUntil: Date?

    public init(model: AppModel) {
        self.model = model
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: AnswerPanel.width + 20, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Never in screenshots, screen sharing, or what Fasty sees.
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setAccessibilityLabel("Fasty's answer")
    }

    public var isShowing: Bool { panel.isVisible }

    /// Shows `answer` to the left of the task list's frame, or hides the panel (nil).
    public func show(_ answer: OpenAnswer?, beside list: NSRect?) {
        guard let answer, let list else {
            if panel.isVisible { panel.orderOut(nil) }
            shown = nil
            return
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(list) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? list
        let textHeight = AnswerPanel.textHeight(answer.text, available: visible.height)
        if answer != shown || shownHeight != textHeight {
            shown = answer
            shownHeight = textHeight
            let text = answer.text
            let model = self.model
            panel.contentView = NSHostingView(rootView: AnswerPanelView(answer: answer, textHeight: textHeight, close: {
                model.dismissAnswer()
            }, copy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(LongAnswer.plain(text), forType: .string)
            }))
        }
        let size = CGSize(width: AnswerPanel.width + 20, height: textHeight + AnswerPanel.headerHeight + 20.5)
        // Beside the list; on a display too narrow for both, above it.
        var origin = CGPoint(x: list.minX - size.width + 10, y: visible.minY)
        if origin.x < visible.minX {
            origin = CGPoint(x: max(visible.minX, visible.maxX - size.width), y: min(list.maxY, visible.maxY - size.height))
        }
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Fasty is about to act at `p` (global, top-left origin). If the panel covers it, the panel
    /// goes see-through and lets the click pass to the app under it, then comes back.
    public func keepClear(of p: CGPoint) {
        guard panel.isVisible else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
        guard TaskPanel.covers(cg, p) else { return }
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0.25
        let until = Date().addingTimeInterval(1.2)
        clearUntil = until
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let u = self.clearUntil, u <= until else { return }
                self.clearUntil = nil
                self.panel.ignoresMouseEvents = false
                self.panel.alphaValue = 1
            }
        }
    }
}
