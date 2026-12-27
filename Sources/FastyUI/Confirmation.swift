import AppKit
import FastyCore
import FastyPlatform
import SwiftUI

/// The confirmation card (plan 9.4). Approval counts only from a physical click on the card's
/// button (an event without Fasty's tag) or the Approve hotkey; nothing the model can produce.
public final class ConfirmationPresenter: ApprovalPresenter, @unchecked Sendable {
    public let eventTag: Int64
    @MainActor private var panel: KeyablePanel?
    /// The card's frame while it shows (AppKit coordinates).
    @MainActor public var frame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }
    @MainActor private var pending: (request: ApprovalRequest, cont: CheckedContinuation<ApprovalDecision, Never>)?
    @MainActor private var timeoutTask: Task<Void, Never>?
    /// Where Fasty's island is, so the card appears right under it (or above it when the island
    /// sits at the bottom). Nil: the card goes to the top centre of the screen.
    @MainActor public var anchor: () -> (frame: NSRect, above: Bool)? = { nil }

    public init(eventTag: Int64) {
        self.eventTag = eventTag
    }

    public func present(_ request: ApprovalRequest) async -> ApprovalDecision {
        await withCheckedContinuation { cont in
            Task { @MainActor in
                self.finish(.declined)
                self.pending = (request, cont)
                self.show(request)
            }
        }
    }

    public func dismissAll() async {
        await MainActor.run { self.finish(.declined) }
    }

    /// From the Approve / Decline hotkeys.
    @MainActor
    public func hotkey(approve: Bool) {
        finish(approve ? .approved : .declined)
    }

    @MainActor
    public var isShowing: Bool { pending != nil }

    @MainActor
    private func finish(_ d: ApprovalDecision) {
        timeoutTask?.cancel()
        timeoutTask = nil
        panel?.orderOut(nil)
        panel = nil
        if let p = pending {
            pending = nil
            p.cont.resume(returning: d)
        }
    }

    /// Button handler. Approve counts only from a physical left click on the card itself: a
    /// mouse event without Fasty's tag, delivered to this panel. A key press (Space or Return on a
    /// focused button) is refused, because keys can come from anything typed into the panel; the
    /// keyboard route is the Approve hotkey, which the system delivers (plan 9.4).
    @MainActor
    private func clicked(approve: Bool) {
        if approve {
            guard Self.isPhysicalClick(NSApp.currentEvent, in: panel, tag: eventTag) else {
                NSSound.beep()
                return
            }
        }
        finish(approve ? .approved : .declined)
    }

    @MainActor
    static func isPhysicalClick(_ ev: NSEvent?, in panel: NSWindow?, tag: Int64) -> Bool {
        guard let ev, ev.type == .leftMouseUp || ev.type == .leftMouseDown else { return false }
        guard let cg = ev.cgEvent, cg.getIntegerValueField(.eventSourceUserData) != tag else { return false }
        if let panel, ev.window !== panel { return false }
        return true
    }

    @MainActor
    private func show(_ r: ApprovalRequest) {
        let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .modalPanel
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.sharingType = .none
        let view = ConfirmationView(request: r, approve: { [weak self] in self?.clicked(approve: true) },
                                    decline: { [weak self] in self?.clicked(approve: false) })
        let host = NSHostingView(rootView: view)
        p.contentView = host
        let size = host.fittingSize
        p.setContentSize(size)
        if let (island, above) = anchor() {
            let screen = NSScreen.screens.first { $0.frame.intersects(island) } ?? NSScreen.main
            let vf = screen?.visibleFrame ?? island
            var x = island.midX - size.width / 2
            x = min(max(x, vf.minX + 8), vf.maxX - size.width - 8)
            // The island's window has room for shadows around the puck; sit close to it.
            let y = above ? island.maxY - 4 : island.minY - size.height + 4
            p.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
        } else if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: (f.midX - size.width / 2).rounded(), y: f.maxY - size.height - 48))
        }
        p.orderFrontRegardless()
        panel = p
        if let seconds = r.countdownSeconds {
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                self?.finish(.timedOut)
            }
        }
    }
}

/// The card that asks before Fasty sends, deletes or pays (when "Ask before sending" is on). It
/// appears right under Fasty's island: what Fasty wants to do, where, the exact text, and Allow.
struct ConfirmationView: View {
    let request: ApprovalRequest
    let approve: () -> Void
    let decline: () -> Void
    @State private var remaining: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.title)
                        .font(.system(size: 14, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if !request.appName.isEmpty {
                        Text(request.countdownSeconds == nil ? request.appName : "\(request.appName) · higher-risk action")
                            .font(.system(size: 11))
                            .foregroundStyle(FastyTheme.secondary)
                    }
                }
                if !request.detail.isEmpty {
                    Text(request.detail)
                        .font(FastyTheme.mono(11.5))
                        .lineLimit(5)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.raised))
                        .textSelection(.enabled)
                }
                if !request.reasons.isEmpty || (!request.commandLine.isEmpty && request.commandLine != request.detail) {
                    DisclosureGroup("Why Fasty is asking") {
                        VStack(alignment: .leading, spacing: 4) {
                            if !request.reasons.isEmpty {
                                Text(request.reasons.prefix(3).joined(separator: "; "))
                            }
                            if !request.commandLine.isEmpty, request.commandLine != request.detail {
                                Text(request.commandLine).font(FastyTheme.mono(10.5)).textSelection(.enabled)
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(FastyTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                    .tint(FastyTheme.secondary)
                }
                HStack(spacing: 8) {
                    if request.countdownSeconds != nil {
                        Text(request.approveOnTimeout ? "Continues in \(Int(remaining.rounded(.up))) s" : "Skips in \(Int(remaining.rounded(.up))) s")
                            .font(FastyTheme.mono(11)).foregroundStyle(FastyTheme.secondary)
                    } else {
                        Text("⌃⌥↩ allows")
                            .font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary)
                    }
                    Spacer()
                    Button("Don't allow", action: decline).buttonStyle(.fasty(.secondary, compact: true))
                    Button("Allow", action: approve).buttonStyle(.fasty(.primary, compact: true))
                }
        }
        .padding(14)
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(FastyTheme.ground))
        // The highlight goes all the way round, never down one side.
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FastyTheme.energy, lineWidth: 1.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .foregroundStyle(FastyTheme.text)
        .task {
            guard let total = request.countdownSeconds else { return }
            remaining = total
            while remaining > 0 {
                try? await Task.sleep(for: .milliseconds(200))
                remaining -= 0.2
            }
        }
    }
}
