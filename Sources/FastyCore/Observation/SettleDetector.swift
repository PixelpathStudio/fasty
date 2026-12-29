import CoreGraphics
import FastyPlatform
import Foundation

/// Waits for the smallest gap between "the app finished responding" and "the next model call"
/// (plan 5.6): event-driven first, visual quiet second, hard ceiling third.
///
/// "The window changed" is one signal here (SECOND_RUN_PLAN A1): the picture of the window
/// differs between frames (`ScreenSource.changes`), or the app sent an accessibility event,
/// which is checked against the picture where there is one.
public actor SettleDetector {
    public struct Result: Sendable {
        public var settled: Bool
        public var waitedMs: Double
        public var sawChange: Bool
        public var reason: String
    }

    private let screen: (any ScreenSource)?
    private var lastAXActivity: MonoInstant?
    private var axEventsSeen: [AXEvent] = []
    private var listener: Task<Void, Never>?

    public static let defaultQuietMs: Double = 80
    public static let ceilingMs: Double = 2000
    public static let pollMs: Double = 12

    public init(screen: (any ScreenSource)?, axEvents: AsyncStream<AXEvent>) {
        self.screen = screen
        let stream = axEvents
        Task { await self.listen(stream) }
    }

    private func listen(_ stream: AsyncStream<AXEvent>) async {
        for await e in stream {
            lastAXActivity = e.at
            axEventsSeen.append(e)
            if axEventsSeen.count > 200 { axEventsSeen.removeFirst(100) }
        }
    }

    /// Events since an instant, optionally for one process.
    public func events(since: MonoInstant, pid: pid_t? = nil) -> [AXEvent] {
        axEventsSeen.filter { $0.at >= since && (pid == nil || $0.pid == pid) }
    }

    /// Kinds of accessibility event that mean a new window, sheet or menu appeared. Their changes
    /// count wherever they are on screen: open and save panels, permission prompts, menus and
    /// newly launched apps belong to other processes or windows than the target.
    public static let newWindowKinds: Set<AXEventKind> = [.windowCreated, .sheetShown, .menuOpened, .appActivated]

    /// Wait until the target app is quiet after an action posted at `since` (plan 5.6; S1 of the
    /// conversation plan).
    ///
    /// `pid`: the target app. Only its accessibility events, and events that open a window, sheet or
    /// menu anywhere, count as activity. `area`: the target window (global points). Screen changes
    /// count only inside it, unless a new window appeared since the action; a caret blinking, a
    /// video or an animation elsewhere no longer holds every action to the ceiling.
    /// `near`: the area the action targeted. A change counts as an effect of the action only if it
    /// is an accessibility event of the target app or a screen change that touches this area
    /// (plan 8.4), not any change anywhere on screen.
    public func waitForSettle(since: MonoInstant, quietMs: Double = defaultQuietMs, ceilingMs: Double = ceilingMs,
                              expect: Set<AXEventKind> = [], pid: pid_t? = nil, near: CGRect? = nil,
                              area: CGRect? = nil) async -> Result {
        let start = MonoInstant.now
        var sawChange = false
        var lastChange = since
        var screenPolledFrom = since
        // Areas of the window that were already changing just before the action (a video, an
        // animation) say nothing about the action: a change inside one of them is not waited
        // for. Everything else in the window still counts.
        var moving: [CGRect] = []
        if let screen, MonoInstant.now.duration(to: since) > .milliseconds(-150) {
            let before = await screen.changes(since: since.advanced(by: .milliseconds(-Int(Self.movingWindowMs))))
                .filter { $0.at <= since && !ScreenChange.isSmall($0.rect) }
            moving = Self.movingAreas(before.map(\.rect))
        }
        while true {
            let now = MonoInstant.now
            let waited = seconds(from: start, to: now) * 1000
            let recent = events(since: since)
            let ownEvents = recent.filter { pid == nil || $0.pid == pid }
            if !expect.isEmpty, ownEvents.contains(where: { expect.contains($0.kind) }) {
                // Expected consequence arrived; give the app one short quiet window to finish drawing.
                try? await Task.sleep(for: .milliseconds(min(quietMs, 40)))
                return Result(settled: true, waitedMs: waited, sawChange: true, reason: "expected event")
            }
            let opened = recent.contains { Self.newWindowKinds.contains($0.kind) }
            let relevant = recent.filter { pid == nil || $0.pid == pid || Self.newWindowKinds.contains($0.kind) }
            if let latest = relevant.map(\.at).max(), latest > lastChange { lastChange = latest }
            if let screen {
                let regions = await screen.changes(since: screenPolledFrom).map(\.rect).filter { r in !Self.inside(r, moving) }
                screenPolledFrom = now
                if ScreenChange.disturbs(regions, area: opened ? nil : area) { lastChange = max(lastChange, now) }
            }
            if !sawChange {
                if !ownEvents.isEmpty || opened {
                    sawChange = true
                } else if let screen, let near {
                    let zone = near.insetBy(dx: -Self.nearBy, dy: -Self.nearBy)
                    sawChange = await screen.changes(since: since).contains { $0.rect.intersects(zone) && !Self.inside($0.rect, moving) }
                } else if lastChange > since {
                    sawChange = true
                }
            }
            let quietFor = seconds(from: lastChange, to: now) * 1000
            if quietFor >= quietMs && waited >= min(quietMs, 30) {
                return Result(settled: true, waitedMs: waited, sawChange: sawChange, reason: "quiet")
            }
            if waited >= ceilingMs {
                return Result(settled: false, waitedMs: waited, sawChange: sawChange, reason: "ceiling")
            }
            try? await Task.sleep(for: .milliseconds(Self.pollMs))
            if Task.isCancelled { return Result(settled: false, waitedMs: waited, sawChange: sawChange, reason: "cancelled") }
        }
    }

    /// A change this close to where a step acted counts as beside it, in points.
    static let nearBy: CGFloat = 120

    /// What changed after a step that seemed to have no effect, up to `until`: for the trace.
    func aftermath(since: MonoInstant, until: MonoInstant, control: CGRect?, area: CGRect?, pid: pid_t?) async -> Aftermath {
        let seen = await screen?.changes(since: since.advanced(by: .milliseconds(-Int(Self.movingWindowMs)))) ?? []
        let moving = Self.movingAreas(seen.filter { $0.at <= since && !ScreenChange.isSmall($0.rect) }.map(\.rect))
        return Aftermath.of(changes: seen, events: events(since: since), since: since, until: until, control: control, area: area, moving: moving, pid: pid)
    }

    /// How far back before an action a part of the window must have been changing to count as
    /// moving by itself, and how many frames in that time must have changed there.
    static let movingWindowMs = 450
    static let movingFrames = 4

    /// The areas that kept changing: the box of each group of overlapping regions that changed
    /// on at least `movingFrames` frames.
    static func movingAreas(_ before: [CGRect]) -> [CGRect] {
        var groups: [(box: CGRect, n: Int)] = []
        for r in before {
            if let i = groups.firstIndex(where: { $0.box.intersects(r) }) {
                groups[i].box = groups[i].box.union(r)
                groups[i].n += 1
            } else {
                groups.append((r, 1))
            }
        }
        return groups.filter { $0.n >= movingFrames }.map { $0.box.insetBy(dx: -8, dy: -8) }
    }

    static func inside(_ r: CGRect, _ areas: [CGRect]) -> Bool { areas.contains { $0.contains(r) } }

    /// Faults the detector found in its own signals (SECOND_RUN_PLAN G3), for the trace.
    private var faults: [String] = []
    public func takeFaults() -> [String] {
        let f = faults
        faults = []
        return f
    }

    /// How long to wait at most after a verb before moving on (S2 of the conversation plan).
    /// Clicks and keys get 600 ms: past that Fasty reports "no change seen yet" and continues;
    /// opening apps and menus keep 2 s.
    public static func ceilingMs(for verb: Verb) -> Double {
        switch verb {
        case .click, .doubleClick, .rightClick, .key: 600
        default: ceilingMs
        }
    }

    /// How the one wait ended.
    public enum WaitOutcome: Sendable, Equatable {
        /// The window changed and then went still.
        case changedAndStill
        /// Nothing changed: the window was already still.
        case alreadyStill
        /// Still changing at the limit.
        case stillChanging
        case interrupted
    }

    /// The longest a wait lasts.
    public static let waitLimitMs: Double = 10_000
    /// How long the window must be unchanged to count as still, after a change.
    public static let waitQuietMs: Double = 300
    /// With no change this long, the window is "already still" and the wait returns.
    public static let waitStillMs: Double = 1000

    /// `wait change`: the change has gone quiet for this long. Short: what the hands wait for is
    /// there, and they look at it next.
    public static let changeQuietMs: Double = 80

    /// The one wait (`wait`, SMART_DESIGN_PLAN 5.12), without model calls: returns when the target
    /// window has changed and gone still, at once if it is already still, at `limitMs` at most.
    ///
    /// `pid` and `area`: the target app and its window (global points). Only that app's
    /// accessibility events, a new window, sheet or menu anywhere, and screen changes inside the
    /// window count: a video in another window is not a change. With no screen to watch, only the
    /// events count.
    /// `since`: where "has changed" counts from (the task's last step, or a moment ago). A window
    /// with no change for `stillMs` from there is already still.
    public func waitUntilStill(pid: pid_t?, area: CGRect?, since: MonoInstant, limitMs: Double = waitLimitMs,
                               quietMs: Double = waitQuietMs, stillMs: Double = waitStillMs,
                               interrupted: @Sendable () async -> Bool) async -> WaitOutcome {
        let start = MonoInstant.now
        var lastChange: MonoInstant?
        /// The last time the picture itself changed, and the last accessibility event.
        var lastPicture: MonoInstant?
        var lastEvent: MonoInstant?
        var polledFrom = since
        // Whether there is a picture to check the events against.
        let watching = await screen?.isRunning ?? false
        while true {
            let now = MonoInstant.now
            if let latest = events(since: since).filter({ pid == nil || $0.pid == pid || Self.newWindowKinds.contains($0.kind) }).map(\.at).max(),
               latest > (lastEvent ?? since) { lastEvent = latest }
            if let screen {
                let regions = await screen.changes(since: polledFrom).map(\.rect)
                polledFrom = now
                if ScreenChange.disturbs(regions, area: area) { lastPicture = now }
            }
            lastChange = [lastPicture, lastEvent].compactMap { $0 }.max()
            // Events are checked against the picture where there is one: an app that keeps
            // sending events while its window shows the same picture is still, and the events
            // were wrong about it.
            if watching, let e = lastEvent, seconds(from: lastPicture ?? max(start, since), to: now) * 1000 >= Self.eventsUnverifiedMs,
               seconds(from: e, to: now) * 1000 < quietMs {
                faults.append("accessibility events kept coming for \(Int(Self.eventsUnverifiedMs)) ms while the window's picture stayed the same")
                return .changedAndStill
            }
            if let lastChange {
                if seconds(from: lastChange, to: now) * 1000 >= quietMs { return .changedAndStill }
            } else if seconds(from: since, to: now) * 1000 >= stillMs {
                return .alreadyStill
            }
            if seconds(from: start, to: now) * 1000 >= limitMs {
                // Nothing changed at all: still, not a window that never went still.
                if lastChange == nil, stillMs > limitMs { return .alreadyStill }
                faults.append("a wait ran to its limit of \(Int(limitMs)) ms: the window never went still")
                return .stillChanging
            }
            if await interrupted() { return .interrupted }
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { return .interrupted }
        }
    }

    /// Accessibility events with no change of the picture for this long are not a change.
    public static let eventsUnverifiedMs: Double = 1500

    /// Expected accessibility consequences of a verb, used to settle on events.
    public static func expectedEvents(for verb: Verb) -> Set<AXEventKind> {
        switch verb {
        case .type, .set: [.valueChanged]
        case .open: [.windowCreated, .appActivated]
        case .menu: [.windowCreated, .sheetShown, .valueChanged, .menuClosed]
        default: []
        }
    }
}
