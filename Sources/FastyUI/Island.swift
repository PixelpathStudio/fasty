import AppKit
import Combine
import FastyCore
import FastyPlatform
import SwiftUI

/// A panel that can take keyboard focus for the instruction field without activating Fasty's
/// other windows.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Which side the island lines up on: the puck stays put while the bubble grows from it.
enum IslandAlign: Equatable {
    case leading, center, trailing

    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// The island's own state, separate from the session's.
@MainActor
final class IslandState: ObservableObject {
    @Published var align: IslandAlign = .center
    /// The bubble sits above Fasty (bottom placements).
    @Published var bubbleAbove = false
    @Published var typing = false
    @Published var focusToken = 0
    /// Shown for a moment although there is nothing to say (at launch, "Show Fasty"): the bubble
    /// then shows how to talk to Fasty.
    @Published var pinned = false
    @Published var hovering = false
    /// The idle icon over full-screen video: drawn at 40 % (voice plan 4.1).
    @Published var dimmed = false
}

/// Fasty on screen: a small round puck with Fasty in it and, under it, one bubble of text: what
/// you are saying, what Fasty is doing, its question or its answer. Nothing else. When there is
/// nothing to say the island leaves the screen and only the menu bar icon stays.
///
/// Hover the puck while Fasty works to stop it; click it when idle to type. Esc Esc stops too.
///
/// A borderless, non-activating panel at status-bar level. It is excluded from Fasty's own
/// screenshots, and Fasty never acts on its own windows.
@MainActor
public final class IslandController {
    private let panel: KeyablePanel
    private let model: AppModel
    let state = IslandState()
    private var pinTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var passThroughTask: Task<Void, Never>?
    private var contentSize = CGSize(width: 60, height: 60)
    /// The app that was frontmost when the input field opened; focus goes back to it.
    private var previousApp: NSRunningApplication?
    private var observers: [AnyCancellable] = []
    private var lastAnnounced: String?
    private var lastAnnouncedState: String?
    /// The front app shows full-screen video (checked on app switches and every few seconds).
    private var overVideo = false
    private var videoCheck: Timer?
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var onScreen = false

    private static let spotsKey = "dev.fasty.island.spots.v1"
    /// Space between the menu bar and the top of the island's window.
    static let topGap: CGFloat = -6

    public init(model: AppModel) {
        self.model = model
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The puck and bubble draw their own soft shadows.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = IslandView(model: model, island: state, actions: IslandActions(
            puck: { [weak self] in self?.puckClicked() },
            bubble: { [weak self] in self?.bubbleClicked() },
            endInput: { [weak self] in self?.resignInput() },
            hover: { [weak self] in self?.hoverChanged($0) },
            dragChanged: { [weak self] in self?.dragChanged() },
            dragEnded: { [weak self] in self?.dragEnded() },
            sizeChanged: { [weak self] in self?.sizeChanged($0) }))
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        resolvePlacement()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.workingScreen = nil
                self?.resolvePlacement()
                // Displays changed: find the screen you work on again rather than the notch screen.
                self?.frontAppChanged()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontAppChanged() }
        }
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) { mouseMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { moved($0); return $0 }) { mouseMonitors.append(m) }
        observers.append(model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.modelChanged() } }
        })
        // A window going full screen sends no app switch, so look again every few seconds.
        videoCheck = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFullScreenVideo() }
        }
    }

    // MARK: Showing

    /// At launch: show Fasty for a moment, with how to talk to it, so you know where it lives.
    public func present() {
        resolvePlacement()
        pin(for: .seconds(10))
    }

    /// Bring Fasty on screen for a moment ("Show Fasty", or something you should see).
    /// `reading`: text to leave time to read.
    public func show(reading: String? = nil) {
        pin(for: .seconds(reading.map { AppModel.readingTime($0, base: 8, max: 30) } ?? 8))
    }

    public func hide() {
        pinTask?.cancel()
        state.pinned = false
        updateVisibility()
    }

    public var isVisible: Bool { panel.isVisible }

    /// The island's frame on screen, for cards that should appear next to it.
    public var frame: NSRect? { onScreen ? panel.frame : nil }
    /// Whether the user is typing into Fasty's own field.
    public var isTyping: Bool { state.typing }

    /// The bubble opens upwards (bottom placements); cards go above the island then.
    public var opensUp: Bool { state.bubbleAbove }

    /// Open the instruction field in the bubble (⌥⇧Space).
    public func showInput() {
        if !panel.isKeyWindow {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        state.typing = true
        updateVisibility()
        panel.makeKey()
        state.focusToken += 1
        model.inputOpened()
    }

    /// Give focus back to the app the user was in, after the field is submitted or dismissed.
    public func resignInput() {
        state.typing = false
        let own = ProcessInfo.processInfo.processIdentifier
        var target = previousApp
        if target == nil || target?.isTerminated == true {
            let front = NSWorkspace.shared.frontmostApplication
            target = front?.processIdentifier == own ? nil : front
        }
        previousApp = nil
        defer { updateVisibility() }
        guard panel.isKeyWindow else {
            if let target, NSWorkspace.shared.frontmostApplication?.processIdentifier == own { target.activate() }
            return
        }
        panel.makeFirstResponder(nil)
        // A non-activating panel keeps key focus until it leaves the screen; ordering it out
        // and back hands key focus to the active app's window without hiding the island.
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        target?.activate()
    }

    private func pin(for duration: Duration) {
        state.pinned = true
        updateVisibility()
        pinTask?.cancel()
        pinTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            self.state.pinned = false
            self.updateVisibility()
        }
    }

    /// Click on the puck: stop while Fasty works; otherwise open the field to type.
    private func puckClicked() {
        if model.state.isBusy && model.state != .listening || model.speech.speaking {
            // Also silences Fasty when it is only talking (plan 4.9).
            model.stop()
        } else if state.typing {
            resignInput()
        } else {
            showInput()
        }
    }

    /// Click on the bubble: setup problems open setup; answers and problems go away.
    private func bubbleClicked() {
        // The click is on Fasty's line when both show; your own words have nothing to dismiss.
        guard let line = model.fastyLine ?? model.islandLine else {
            if state.pinned { showInput() }
            return
        }
        switch line.kind {
        case .setup: model.openSetup()
        case .voiceSetup: model.openEnrolment()
        case .notice where model.brief == line.text, .outcome where model.brief == line.text: model.dismissBrief()
        case .stage: model.closeStage()
        case .reply: model.dismissReply()
        case .problem where model.state != .degraded: model.lastError = nil
        default: break
        }
    }

    /// On screen while there is something to show, and (by default) always while Fasty is
    /// ready: the icon alone, under the notch or at the top centre. Not while the screen is
    /// locked or the Mac sleeps; idle in a full-screen app it steps aside (`updateSpaces`).
    private var wanted: Bool {
        model.islandLine != nil || state.typing || state.pinned || state.hovering || model.state == .confirming
            || model.settings.alwaysShowFasty && model.systemPauseReason == nil && !model.setupShowing
    }

    /// Fasty's own clicks, scrolls and drags must reach the app under the island, never the
    /// island itself: when one lands inside it, the island lets the pointer through briefly.
    /// `p` is in global display coordinates (top-left origin), as CGEvents use.
    public func letPointerThrough(at p: CGPoint) {
        guard onScreen else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
        guard cg.insetBy(dx: -4, dy: -4).contains(p) else { return }
        passingThrough = true
        updateMouse()
        passThroughTask?.cancel()
        passThroughTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled else { return }
            self.passingThrough = false
            self.updateMouse()
        }
    }

    /// Fasty is clicking under the island right now.
    private var passingThrough = false
    /// The pointer has rested on the idle icon long enough to wake it (300 ms).
    private var hoverArmed = false
    private var hoverTask: Task<Void, Never>?
    private var mouseMonitors: [Any] = []

    /// Only the icon is showing: no line, no typing, no card.
    private var idleIcon: Bool {
        model.islandLine == nil && !state.typing && !state.pinned && model.state != .confirming
    }

    /// The idle icon lets clicks through to what is underneath (browser tabs, title bars), so
    /// it never gets in your way; resting the pointer on it for 300 ms wakes it for a click.
    private func updateMouse() {
        let ignore = passingThrough || (idleIcon && !hoverArmed)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        let dim = overVideo && idleIcon && !hoverArmed
        if state.dimmed != dim { state.dimmed = dim }
    }

    // MARK: Full-screen video (voice plan 4.1)

    /// Apps that play video full screen: players, and browsers (a browser counts only when its
    /// window fills the whole screen, which in practice is a full-screen video or slideshow).
    static let videoApps: Set<String> = [
        "com.apple.QuickTimePlayerX", "com.apple.TV", "org.videolan.vlc", "com.colliderli.iina", "io.mpv",
        "com.netflix.Netflix", "com.firecore.infuse", "tv.plex.desktop", "com.apple.Safari", "com.google.Chrome",
        "org.mozilla.firefox", "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "app.zen-browser.zen", "com.apple.Photos", "com.apple.Keynote",
    ]

    /// The simple heuristic: the front app is a video player or a browser, and its frontmost
    /// normal window covers the whole of its screen (menu bar included), as full-screen video does.
    static func isFullScreenVideo(bundleID: String?, window: CGRect?, screens: [CGRect]) -> Bool {
        guard let bundleID, videoApps.contains(bundleID), let window else { return false }
        return screens.contains { s in
            window.minX <= s.minX + 1 && window.minY <= s.minY + 1 && window.maxX >= s.maxX - 1 && window.maxY >= s.maxY - 1
        }
    }

    private func checkFullScreenVideo() {
        guard onScreen || overVideo else { return }
        let front = NSWorkspace.shared.frontmostApplication
        var rect: CGRect?
        if let pid = front?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            if let w = list.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
               let b = w[kCGWindowBounds as String] as? [String: CGFloat] {
                rect = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            }
        }
        // Window bounds are top-left based; so are these screen rectangles.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let screens = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primaryHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        let video = Self.isFullScreenVideo(bundleID: front?.bundleIdentifier, window: rect, screens: screens)
        guard video != overVideo else { return }
        overVideo = video
        updateMouse()
    }

    /// The puck's own rectangle (without the shadow room), in screen coordinates.
    private var puckRect: NSRect {
        panel.frame.insetBy(dx: islandShadowRoom, dy: islandShadowRoom)
    }

    private func pointerMoved() {
        guard onScreen else { return }
        let inside = puckRect.contains(NSEvent.mouseLocation)
        if inside, !hoverArmed, hoverTask == nil {
            hoverTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                self.hoverTask = nil
                if self.puckRect.contains(NSEvent.mouseLocation) {
                    self.hoverArmed = true
                    self.updateMouse()
                }
            }
        } else if !inside {
            hoverTask?.cancel()
            hoverTask = nil
            if hoverArmed {
                hoverArmed = false
                updateMouse()
            }
        }
    }

    private func updateVisibility() {
        updateSpaces()
        updateMouse()
        if wanted {
            hideTask?.cancel()
            hideTask = nil
            guard !onScreen else { return }
            onScreen = true
            place()
            panel.alphaValue = reduceMotion ? 1 : 0
            panel.orderFrontRegardless()
            if !reduceMotion {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    panel.animator().alphaValue = 1
                }
            }
        } else if onScreen, hideTask == nil {
            // A short grace period, so the island doesn't flicker between steps.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, !Task.isCancelled, !self.wanted else { return }
                self.hideTask = nil
                self.onScreen = false
                if self.reduceMotion {
                    self.panel.orderOut(nil)
                    return
                }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    self.panel.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.onScreen else { return }
                        self.panel.orderOut(nil)
                        if self.state.hovering { self.state.hovering = false; self.model.resumeMessages() }
                    }
                })
            }
        }
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func hoverChanged(_ inside: Bool) {
        state.hovering = inside
        // Hovering holds the line where it is (voice plan 4.1).
        if inside { model.pauseMessages() } else { model.resumeMessages() }
        if !inside { updateVisibility() }
    }

    private func modelChanged() {
        updateVisibility()
        announce()
        // A task ended: the island may follow you to the screen you are on now.
        let busy = model.state.isBusy && model.state != .listening
        if wasBusy, !busy { frontAppChanged() }
        wasBusy = busy
    }

    private var wasBusy = false

    /// Over full-screen apps: always when "Always show Fasty" is on; otherwise only while
    /// something needs you (listening, working, a question).
    private func updateSpaces() {
        var b: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let active = model.state.isBusy || model.listening || model.pendingQuestion != nil || state.typing
            || model.settings.alwaysShowFasty
        if active { b.insert(.fullScreenAuxiliary) }
        if panel.collectionBehavior != b { panel.collectionBehavior = b }
    }

    /// VoiceOver announces state changes ("Fasty, working"), not every line (voice plan 4.2).
    /// Questions and problems are announced too: they wait for you. The bubble's text stays
    /// readable with VoiceOver at any time.
    private func announce() {
        let stateLabel = model.iconAccessibilityLabel
        let line = model.islandLine
        let urgent = line.flatMap { [.question, .problem, .setup].contains($0.kind) ? $0.text : nil } ?? ""
        let first = lastAnnouncedState == nil
        defer { lastAnnouncedState = stateLabel; lastAnnounced = urgent }
        guard !first, NSWorkspace.shared.isVoiceOverEnabled else { return }
        var says: [String] = []
        if stateLabel != lastAnnouncedState { says.append(stateLabel) }
        if !urgent.isEmpty, urgent != lastAnnounced { says.append(urgent) }
        guard !says.isEmpty else { return }
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: says.joined(separator: ". "), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Placement

    /// The screen the island sits on. Top centre: the screen you are working on (the one with
    /// the frontmost app's window), under its notch if it has one, else at its top centre.
    /// It moves only when you switch to an app on another screen, never mid-task.
    private var screen: NSScreen? {
        let placement = model.settings.islandPlacement
        if placement == .automatic || placement == .notch {
            if let s = workingScreen { return s }
            if let s = NSScreen.screens.first(where: { Self.notch(of: $0) != nil }) { return s }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// The screen holding the frontmost app's top window, remembered between app switches.
    private var workingScreen: NSScreen?

    /// Re-pick the working screen when the user switches apps. Kept while Fasty works, so the
    /// island never jumps away from what it is doing.
    private func frontAppChanged() {
        checkFullScreenVideo()
        guard !model.state.isBusy || model.state == .listening else { return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let w = list.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return }
        // Window bounds are top-left based; screens are bottom-left based.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let rect = CGRect(x: b["X"] ?? 0, y: primaryHeight - (b["Y"] ?? 0) - (b["Height"] ?? 0), width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.screens.first(where: { $0.frame.intersects(rect) }),
              s != workingScreen else { return }
        workingScreen = s
        resolvePlacement()
    }

    /// The notch's rectangle in screen coordinates, if the screen has one.
    static func notch(of screen: NSScreen) -> CGRect? {
        guard screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        let f = screen.frame
        let minX = f.minX + left.width
        let maxX = f.maxX - right.width
        guard maxX > minX else { return nil }
        return CGRect(x: minX, y: f.maxY - screen.safeAreaInsets.top, width: maxX - minX, height: screen.safeAreaInsets.top)
    }

    private func resolvePlacement() {
        guard let screen else { return }
        switch model.settings.islandPlacement {
        case .automatic, .notch:
            state.align = .center
            state.bubbleAbove = false
        case .topRight:
            state.align = .trailing
            state.bubbleAbove = false
        case .bottomCenter:
            state.align = .center
            state.bubbleAbove = true
        case .dragged:
            let spot = Self.spot(for: screen)
            state.align = Self.align(spot: spot)
            state.bubbleAbove = spot >= 3
        }
        place()
    }

    /// Re-read the placement setting (Settings › Where Fasty sits).
    public func placementChanged() { resolvePlacement() }

    private func sizeChanged(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        contentSize = CGSize(width: ceil(size.width), height: ceil(size.height))
        place()
    }

    /// The puck stays where it is while the bubble changes size: the window is anchored at the
    /// puck's edge (top for top placements, bottom for bottom ones) and side.
    private func place() {
        guard dragStart == nil, let screen else { return }
        let frame = NSRect(origin: Self.origin(placement: model.settings.islandPlacement, size: contentSize, screen: screen,
                                               spot: Self.spot(for: screen)), size: contentSize)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    static func origin(placement: IslandPlacement, size: CGSize, screen: NSScreen, spot: Int) -> NSPoint {
        let vf = screen.visibleFrame
        switch placement {
        case .automatic, .notch:
            // Under the notch (or the middle of the menu bar), just below the menu bar.
            let midX = notch(of: screen)?.midX ?? screen.frame.midX
            return NSPoint(x: (midX - size.width / 2).rounded(), y: vf.maxY - topGap - size.height)
        case .topRight:
            return NSPoint(x: vf.maxX - size.width, y: vf.maxY - topGap - size.height)
        case .bottomCenter:
            return NSPoint(x: (vf.midX - size.width / 2).rounded(), y: vf.minY)
        case .dragged:
            return origin(spot: spot, size: size, in: vf, margin: 0)
        }
    }

    /// Six spots: top left, top centre, top right, bottom left, bottom centre, bottom right.
    static func origin(spot: Int, size: CGSize, in vf: CGRect, margin: CGFloat) -> NSPoint {
        let col = spot % 3
        let x: CGFloat = col == 0 ? vf.minX + margin : (col == 1 ? vf.midX - size.width / 2 : vf.maxX - size.width - margin)
        let y: CGFloat = spot < 3 ? vf.maxY - size.height - topGap : vf.minY + margin
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    static func align(spot: Int) -> IslandAlign {
        switch spot % 3 {
        case 0: .leading
        case 1: .center
        default: .trailing
        }
    }

    /// The nearest of the six spots to a point (AppKit coordinates).
    static func nearestSpot(to p: NSPoint, in vf: CGRect) -> Int {
        let col = p.x < vf.minX + vf.width / 3 ? 0 : (p.x < vf.minX + 2 * vf.width / 3 ? 1 : 2)
        let row = p.y > vf.midY ? 0 : 1
        return row * 3 + col
    }

    private static func displayKey(_ screen: NSScreen) -> String {
        if let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return "\(CGDisplayVendorNumber(n.uint32Value))-\(CGDisplayModelNumber(n.uint32Value))-\(CGDisplaySerialNumber(n.uint32Value))"
        }
        return screen.localizedName
    }

    static func spot(for screen: NSScreen) -> Int {
        let spots = UserDefaults.standard.dictionary(forKey: spotsKey) as? [String: Int] ?? [:]
        return spots[displayKey(screen)] ?? 2
    }

    private static func save(spot: Int, for screen: NSScreen) {
        var spots = UserDefaults.standard.dictionary(forKey: spotsKey) as? [String: Int] ?? [:]
        spots[displayKey(screen)] = spot
        UserDefaults.standard.set(spots, forKey: spotsKey)
    }

    /// For `fasty-gallery --placement-check`: where the island would sit on this Mac's screens in
    /// each placement, with a short and a long bubble. Lays the island out without showing it.
    public static func placementReport(model: AppModel) -> [String] {
        let c = IslandController(model: model)
        var lines: [String] = []
        func settle() {
            c.panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            c.panel.contentView?.layoutSubtreeIfNeeded()
        }
        for p in IslandPlacement.allCases {
            model.settings.islandPlacement = p
            c.placementChanged()
            for (name, text) in [("short", "Opening Mail"), ("long", "Attaching Q3-review.key from Downloads, then writing a short note to Martha Shah.")] {
                model.state = .acting
                model.thought = text
                settle()
                let f = c.panel.frame
                let screen = NSScreen.screens.first { $0.frame.intersects(f) }
                var line = "\(p.rawValue) \(name): x \(Int(f.minX))…\(Int(f.maxX)), y \(Int(f.minY))…\(Int(f.maxY)), \(Int(f.width))×\(Int(f.height)) on \(screen?.localizedName ?? "no screen")"
                if p == .automatic || p == .notch, let screen, let n = notch(of: screen) {
                    line += String(format: " · notch %d…%d, centred %@, below the menu bar %@", Int(n.minX), Int(n.maxX),
                                   abs(f.midX - n.midX) < 1 ? "yes" : "NO", f.maxY - islandShadowRoom <= screen.visibleFrame.maxY ? "yes" : "NO")
                }
                if let screen, !screen.frame.contains(f) { line += " · OFF SCREEN" }
                lines.append(line)
            }
        }
        model.state = .idle
        model.thought = nil
        c.panel.orderOut(nil)
        return lines
    }

    // MARK: Dragging ("Where I drag it")

    private func dragChanged() {
        guard model.settings.islandPlacement == .dragged else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart else { return }
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x, y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        guard model.settings.islandPlacement == .dragged, dragStart != nil else { return }
        dragStart = nil
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let target = NSScreen.screens.first { $0.frame.contains(center) } ?? screen
        guard let target else { return }
        let spot = Self.nearestSpot(to: center, in: target.visibleFrame)
        Self.save(spot: spot, for: target)
        state.align = Self.align(spot: spot)
        state.bubbleAbove = spot >= 3
        let origin = Self.origin(spot: spot, size: contentSize, in: target.visibleFrame, margin: 0)
        if reduceMotion {
            panel.setFrameOrigin(origin)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                panel.animator().setFrameOrigin(origin)
            }
        }
    }
}


struct IslandActions {
    var puck: () -> Void
    var bubble: () -> Void
    var endInput: () -> Void
    var hover: (Bool) -> Void
    var dragChanged: () -> Void
    var dragEnded: () -> Void
    var sizeChanged: (CGSize) -> Void

    @MainActor static var none: IslandActions { IslandActions(puck: {}, bubble: {}, endInput: {}, hover: { _ in }, dragChanged: {}, dragEnded: {}, sizeChanged: { _ in }) }
}

// MARK: - Views

/// Room around the puck and bubble for their shadows.
let islandShadowRoom: CGFloat = 10

struct IslandView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var island: IslandState
    let actions: IslandActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: island.align.horizontal, spacing: 6) {
            if island.bubbleAbove { bubble }
            FastyPuck(model: model, hovering: island.hovering)
                .opacity(island.dimmed ? 0.4 : 1)
                .onTapGesture { actions.puck() }
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { _ in actions.dragChanged() }
                    .onEnded { _ in actions.dragEnded() })
            if !island.bubbleAbove { bubble }
        }
        .padding(islandShadowRoom)
        .fixedSize()
        .animation(reduceMotion ? nil : FastyTheme.Motion.settle, value: line)
        .animation(reduceMotion ? nil : FastyTheme.Motion.settle, value: island.typing)
        .onHover { actions.hover($0) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { actions.sizeChanged($0) }
    }

    /// The bubble's line: the session's, else (when shown on purpose) how to talk to Fasty.
    private var line: IslandLine? {
        model.islandLine ?? (island.pinned ? IslandBubble.hint(model) : nil)
    }

    @ViewBuilder
    private var bubble: some View {
        if island.typing {
            InputBubble(model: model, focusToken: island.focusToken, done: actions.endInput)
                .transition(.opacity)
        } else if model.capsuleLines.count > 1 {
            // The lines together: what you said, an answer a question or a problem comes before,
            // and what Fasty says now, last.
            let lines = model.capsuleLines
            VStack(spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    if i == lines.count - 1 {
                        IslandBubble(line: l, learning: model.voiceState == .shadow, answer: answer, tap: actions.bubble)
                    } else if l.kind == .reply {
                        IslandBubble(line: l, tap: { model.dismissReply() })
                    } else {
                        IslandBubble(line: l, listening: model.listening)
                    }
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: island.bubbleAbove ? .bottom : .top)))
        } else if let line {
            IslandBubble(line: line, listening: model.listening, learning: model.voiceState == .shadow, answer: answer, tap: actions.bubble)
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: island.bubbleAbove ? .bottom : .top)))
        }
    }

    private func answer(_ a: String) {
        model.answerQuestion(a)
    }
}

/// Fasty in a small round puck. A thin ring says what is happening: a soft pulse while it hears
/// you, the yellow-to-orange gradient turning while it works, held still in silver while a "stop" is pending, steady when Fasty asks, red for a
/// problem. Fasty itself reacts to what happens (realtime X5, `FastyMotion`). Hovering it while
/// Fasty works turns it into a Stop button.
struct FastyPuck: View {
    @ObservedObject var model: AppModel
    var hovering: Bool
    /// A fixed moment to draw (the gallery and tests); nil draws live.
    var moment: Date? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    /// A little bigger than the first 44 pt (21 Dec request); what sits on it scales with it.
    static let size: CGFloat = 52
    static let scale: CGFloat = size / 44

    /// The round icon is the opposite of the appearance: black with a white Fasty in light mode,
    /// white with a dark Fasty in dark mode, so it stands out on either.
    static func faceScheme(for scheme: ColorScheme) -> ColorScheme { scheme == .dark ? .light : .dark }

    private var canStop: Bool { model.state.isBusy && model.state != .listening }

    var body: some View {
        ZStack {
            PuckDisc()
            ring
            if hovering && canStop {
                RoundedRectangle(cornerRadius: 3).fill(FastyTheme.stop).frame(width: 14 * Self.scale, height: 14 * Self.scale)
                    .transition(.opacity)
            } else {
                ReactingCharacter(mood: model.mood, size: (31 * Self.scale).rounded(), beat: model.reaction,
                                  frozen: model.stopPending, activity: model.speech, moment: moment)
                    .offset(x: 0.5)
                    .opacity(model.iconState == .notListening ? 0.55 : 1)
                    .environment(\.colorScheme, Self.faceScheme(for: scheme))
            }
            if model.iconState == .notListening && !(hovering && canStop) {
                MicOffSlash()
                    .environment(\.colorScheme, Self.faceScheme(for: scheme))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Circle())
        .help(canStop ? "Stop Fasty (Esc Esc)" : "\(model.iconAccessibilityLabel) · click to type (⌥⇧Space)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.iconAccessibilityLabel)
        .accessibilityHint(canStop ? "Stops Fasty" : "Type an instruction")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var ring: some View {
        switch ringKind {
        case .working:
            MomentView(moment: moment, paused: reduceMotion) { now in
                PuckRing(kind: .working, angle: model.ringClock.angle(at: now, reduceMotion: reduceMotion))
            }
        case let kind:
            PuckRing(kind: kind)
        }
    }

    enum RingKind { case none, hearing, working, held, asking, attention }

    static let ringGradient = AngularGradient(colors: [FastyTheme.flash, FastyTheme.ember, FastyTheme.flash], center: .center)

    /// What needs you comes first, then a pending stop, then the listening state (voice plan 4.2).
    var ringKind: RingKind {
        switch model.mood {
        case .attention: return .attention
        case .asking, .driving: return .asking
        default: break
        }
        if model.stopPending { return .held }
        switch model.mood {
        case .working, .thinking, .waiting: return .working
        default: break
        }
        switch model.iconState {
        case .working: return .working
        case .hearingYou: return .hearing
        default: return .none
        }
    }
}

/// The puck's round ground, in the opposite of the appearance.
struct PuckDisc: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            Circle()
                .fill(FastyTheme.ground)
                .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
            Circle().strokeBorder(contrast == .increased ? FastyTheme.text : FastyTheme.line, lineWidth: 1)
        }
        .modifier(PuckFaceScheme())
    }
}

/// What sits on the puck uses the opposite of the appearance (`FastyPuck.faceScheme`).
struct PuckFaceScheme: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, FastyPuck.faceScheme(for: scheme))
    }
}

/// The puck's ring at one moment. The gradient always goes all the way round (never an arc on
/// one side); the working ring is turned to `angle`.
struct PuckRing: View {
    var kind: FastyPuck.RingKind
    var angle: Double = 0

    static let inset: CGFloat = 1.5

    var body: some View {
        switch kind {
        case .hearing:
            HearingPulse(inset: Self.inset)
        case .working:
            Circle().inset(by: Self.inset).stroke(FastyPuck.ringGradient, lineWidth: 2.5)
                .rotationEffect(.degrees(angle))
        case .held:
            // A stop is pending: no energy, held where it was.
            Circle().inset(by: Self.inset).stroke(FastyTheme.silver, lineWidth: 2.5)
        case .asking:
            Circle().inset(by: Self.inset).stroke(FastyPuck.ringGradient, lineWidth: 2.5)
        case .attention:
            Circle().inset(by: Self.inset).stroke(FastyTheme.stop, lineWidth: 2.5)
        case .none:
            EmptyView()
        }
    }
}

/// "Hearing you": a soft pulse of the yellow-orange gradient all the way round. Still, with reduced motion.
struct HearingPulse: View {
    var inset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            ring(0.85)
        } else {
            TimelineView(.animation) { t in
                let phase = (sin(t.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.6) + 1) / 2
                ring(0.35 + 0.55 * phase)
            }
        }
    }

    private func ring(_ opacity: Double) -> some View {
        Circle().inset(by: inset).stroke(FastyPuck.ringGradient, lineWidth: 2.5).opacity(opacity)
    }
}

/// "Not listening": a slash across the bolt, cut out from it so it reads at a glance.
struct MicOffSlash: View {
    var body: some View {
        ZStack {
            Capsule().fill(FastyTheme.ground).frame(width: 4.5 * FastyPuck.scale, height: 26 * FastyPuck.scale)
            Capsule().fill(FastyTheme.secondary).frame(width: 1.8 * FastyPuck.scale, height: 24 * FastyPuck.scale)
        }
        .rotationEffect(.degrees(-45))
        .accessibilityHidden(true)
    }
}

/// The one bubble under Fasty.
struct IslandBubble: View {
    let line: IslandLine
    var listening = false
    /// The learning days (voice plan 11): a small "Learning" mark, so nothing seems broken.
    var learning = false
    var answer: (String) -> Void = { _ in }
    var tap: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var contrast

    static let maxWidth: CGFloat = 340

    /// How to talk to Fasty, for when it is shown with nothing to say.
    @MainActor
    static func hint(_ model: AppModel) -> IslandLine {
        if model.settings.listeningMode.alwaysOn {
            if model.microphoneMuted { return IslandLine(.notice, "Mic off. Press ⌥Space to listen.") }
            return IslandLine(.notice, model.listeningNote ?? "Just talk · tap ⌥Space to mute")
        }
        return IslandLine(.notice, "Hold ⌥Space to talk · ⌥⇧Space to type")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let icon {
                    Image(systemName: icon.name)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(icon.color)
                }
                if line.kind == .user {
                    // Your live words: one line of a fixed width that never grows. The newest
                    // words stay in view; older ones leave at the left.
                    Text(text)
                        .font(font)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(width: Self.maxWidth - 28 - 14 - (learning ? 62 : 0), alignment: .leading)
                } else {
                    MaxWidth(max: Self.maxWidth - 28 - (icon == nil ? 0 : 17) - (learning ? 62 : 0)) {
                        Text(text)
                            .font(font)
                            .foregroundStyle(color)
                            .lineLimit(lineLimit)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if line.kind == .user && listening {
                    ListeningCaret()
                }
                if learning {
                    Text("Learning")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(FastyTheme.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .overlay(Capsule().strokeBorder(FastyTheme.line))
                        .fixedSize()
                        .accessibilityLabel("Fasty is learning: it decides, and nothing runs from its decisions yet")
                }
            }
            if !line.options.isEmpty {
                AnswerChips(options: line.options, maxWidth: Self.maxWidth - 28, action: answer)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(FastyTheme.ground)
                .shadow(color: .black.opacity(0.13), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(contrast == .increased ? AnyShapeStyle(FastyTheme.text) : edge, lineWidth: line.kind == .question ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .onTapGesture(perform: tap)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private var text: String {
        switch line.kind {
        case .user: line.text
        case .setup: line.text + "  Open setup ›"
        case .voiceSetup: line.text + "  · 30 s ›"
        default: line.text
        }
    }

    private var accessibilityText: String {
        line.kind == .user ? "You said: \(line.text)" : line.text
    }

    private var font: Font {
        switch line.kind {
        case .question: .system(size: 13, weight: .semibold)
        case .thought, .done, .outcome: .system(size: 13, weight: .medium)
        default: .system(size: 13)
        }
    }

    private var color: Color {
        switch line.kind {
        case .user: line.text == "Listening…" ? FastyTheme.secondary : FastyTheme.text
        case .notice: FastyTheme.secondary
        default: FastyTheme.text
        }
    }

    private var lineLimit: Int {
        switch line.kind {
        case .reply: 7
        case .user: 1
        case .question, .problem, .setup: 4
        default: 2
        }
    }

    /// The bubble's edge, all the way round: the yellow-to-orange highlight when Fasty needs
    /// you, blue while it listens, red for a problem.
    private var edge: AnyShapeStyle {
        switch line.kind {
        case .user: AnyShapeStyle(FastyTheme.listening.opacity(0.45))
        case .question: AnyShapeStyle(FastyTheme.energy)
        case .problem: AnyShapeStyle(FastyTheme.stop.opacity(0.5))
        case .outcome(.learned): AnyShapeStyle(FastyTheme.energy)
        default: AnyShapeStyle(FastyTheme.line)
        }
    }

    private var icon: (name: String, color: Color)? {
        switch line.kind {
        case .done: ("checkmark", FastyTheme.done)
        case .problem: ("exclamationmark.circle.fill", FastyTheme.stop)
        case .setup: ("exclamationmark.triangle.fill", FastyTheme.emberText)
        case .voiceSetup: ("person.wave.2.fill", FastyTheme.flashText)
        // What happened on screen: the chip's mark says what kind of thing it was.
        case .outcome(.done): ("checkmark", FastyTheme.done)
        case .outcome(.ready): ("bolt.fill", FastyTheme.flashText)
        case .outcome(.changed): ("arrow.uturn.backward", FastyTheme.secondary)
        case .outcome(.attention): ("exclamationmark.circle", FastyTheme.emberText)
        case .outcome(.learned): ("bolt.fill", FastyTheme.flashText)
        default: nil
        }
    }
}

/// The caret after your words while Fasty listens.
struct ListeningCaret: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if reduceMotion {
            caret
        } else {
            TimelineView(.periodic(from: .now, by: 0.5)) { t in
                caret.opacity(Int(t.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 1 : 0.2)
            }
        }
    }

    private var caret: some View {
        RoundedRectangle(cornerRadius: 1).fill(FastyTheme.listening).frame(width: 2, height: 14).offset(y: 2)
    }
}

/// Answers to a question, as small chips; the first is Fasty's suggestion.
struct AnswerChips: View {
    let options: [String]
    let maxWidth: CGFloat
    let action: (String) -> Void

    var body: some View {
        ChipFlow(spacing: 6, maxWidth: maxWidth) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                Button(o) { action(o) }
                    .buttonStyle(ChipStyle(suggested: i == 0))
            }
        }
    }
}

struct ChipStyle: ButtonStyle {
    var suggested: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .foregroundStyle(suggested ? FastyTheme.ink : FastyTheme.text)
            .background(Capsule().fill(suggested ? AnyShapeStyle(FastyTheme.energy) : AnyShapeStyle(FastyTheme.raised)))
            .overlay(Capsule().strokeBorder(suggested ? Color.clear : FastyTheme.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Lays chips out in rows no wider than `maxWidth`.
struct ChipFlow: Layout {
    var spacing: CGFloat
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(_ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let w = min(s.width, maxWidth)
            if !current.items.isEmpty, current.width + spacing + w > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width += (current.items.isEmpty ? 0 : spacing) + w
            current.height = max(current.height, s.height)
            current.items.append(i)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// Wraps its content at `max` points, and is only as wide as the content needs below that.
struct MaxWidth<Content: View>: View {
    var max: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        MaxWidthLayout(max: max) { content }
    }
}

private struct MaxWidthLayout: Layout {
    var max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let ideal = v.sizeThatFits(.unspecified)
        return v.sizeThatFits(ProposedViewSize(width: min(ideal.width, max), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The instruction field, in the bubble's place. Above it, the last few lines Fasty showed
/// (voice plan 4.1: clicking the icon shows the last 5 lines), so a missed line can be read.
struct InputBubble: View {
    @ObservedObject var model: AppModel
    let focusToken: Int
    let done: () -> Void
    var now: Date? = nil
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.recentLines.isEmpty {
                RecentLinesList(lines: model.recentLines, now: now ?? Date())
                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
                Rectangle().fill(FastyTheme.line).frame(height: 1)
            }
            HStack(spacing: 8) {
                TextField("Tell Fasty what to do", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit(send)
                    .onExitCommand { text = ""; done() }
                    .frame(width: 270)
                Text("↩")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FastyTheme.secondary.opacity(text.isEmpty ? 0.5 : 1))
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
        }
        .frame(width: 314, alignment: .leading)
        // You started speaking instead of typing: the empty field makes way for your words.
        .onChange(of: model.transcript) { _, spoken in
            if text.isEmpty, !spoken.isEmpty { done() }
        }
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(FastyTheme.ground)
                .shadow(color: .black.opacity(0.13), radius: 8, y: 3)
        )
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(FastyTheme.listening.opacity(0.6), lineWidth: 1))
        .onAppear { focused = true }
        .onChange(of: focusToken) { focused = true }
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        guard !t.isEmpty else { return done() }
        model.submit(t)
        done()
    }
}

/// The last lines, oldest first, the newest nearest the field. What you said is in quotes.
struct RecentLinesList: View {
    let lines: [AppModel.RecentLine]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recently").font(.system(size: 10, weight: .semibold)).foregroundStyle(FastyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(l.kind == .user ? "“\(l.text)”" : l.text)
                        .font(.system(size: 12, weight: l.kind == .question ? .semibold : .regular))
                        .foregroundStyle(i == lines.count - 1 ? FastyTheme.text : FastyTheme.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Self.ago(l.time, now: now))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(FastyTheme.secondary.opacity(0.8))
                        .fixedSize()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// "now", "3 min", "1 h".
    static func ago(_ t: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(t))
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60)) min" }
        return "\(Int(s / 3600)) h"
    }
}

// MARK: - Shared text

enum PermissionText {
    static func consequence(_ p: PermissionKind) -> String {
        switch p {
        case .accessibility: "Fasty cannot read or press controls."
        case .postEvents: "Fasty cannot click or type."
        case .inputMonitoring: "Fasty cannot notice you taking over, so it will not act."
        case .screenRecording: "Fasty cannot see apps without accessibility."
        case .microphone: "voice is off; type with ⌥⇧Space."
        case .speechRecognition: "voice is off; type with ⌥⇧Space."
        }
    }

    static func why(_ p: PermissionKind) -> String {
        switch p {
        case .screenRecording: "See apps that have no accessibility information."
        case .accessibility: "Read controls and press buttons for you."
        case .inputMonitoring: "Notice when you take over the mouse or keyboard."
        case .postEvents: "Click and type for you."
        case .microphone: "Hear you when you talk to it."
        case .speechRecognition: "Recognise speech on this Mac."
        }
    }

    /// What breaks without it, in one line.
    static func without(_ p: PermissionKind) -> String {
        switch p {
        case .screenRecording: "Without it: Fasty works only with apps that support accessibility."
        case .accessibility: "Without it: Fasty can't act at all."
        case .inputMonitoring: "Without it: Fasty can't tell when you take over, so it won't act."
        case .postEvents: "Without it: Fasty can't click or type."
        case .microphone: "Without it: no voice; you can still type."
        case .speechRecognition: "Without it: no voice; you can still type."
        }
    }
}

