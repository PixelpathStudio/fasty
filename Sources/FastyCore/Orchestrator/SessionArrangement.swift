import CoreGraphics
import FastyPlatform
import Foundation

/// A window Fasty moved to place working tasks side by side (THIRD_RUN_PLAN E): whose it is,
/// the frame it had, and the frame it was put at.
struct PlacedWindow: Sendable, Equatable {
    var pid: pid_t
    var task: UUID
    var was: CGRect
    /// The frame it really took, which the system or the app may have made another than the
    /// one it was asked to take.
    var put: CGRect
}

/// How the window a task works in is arranged at one moment: which window it is, its frame as
/// the window server has it, and what Accessibility says of full screen and minimised windows.
public struct WindowArrangement: Sendable, Equatable {
    public var pid: pid_t
    /// The app's topmost ordinary window on screen. Nil: it shows none.
    public var number: Int?
    public var frame: CGRect?
    public var flags: WindowFlags?
    /// When it was read.
    public var at = MonoInstant.now

    public init(pid: pid_t, number: Int?, frame: CGRect?, flags: WindowFlags?) {
        self.pid = pid
        self.number = number
        self.frame = frame
        self.flags = flags
    }

    /// What a step did to the arrangement of the user's windows.
    public enum Change: String, Sendable, CaseIterable {
        case fullScreen, leftFullScreen, minimised, restored, moved, resized

        /// The change as the step's result says it.
        public var told: String {
            switch self {
            case .fullScreen: "the window went into full screen in this step"
            case .leftFullScreen: "the window left full screen in this step"
            case .minimised: "a window of the app was minimised in this step"
            case .restored: "a minimised window of the app came back in this step"
            case .moved: "the window moved in this step"
            case .resized: "the window changed size in this step"
            }
        }
    }

    /// A frame differs when it is off by more than this many points: apps round to their own steps.
    static let slack: CGFloat = 2

    /// What changed between `before` a step and `after` it. `now`: the frame, after the step, of
    /// the very window `before` describes (by its number), nil when it is no longer on screen.
    /// Full screen and minimising move the window too: they are named, not
    /// the move. A window that closed, and another window of the app coming to the top (a new
    /// document), change no arrangement.
    public static func change(before: WindowArrangement, after: WindowFlags?, now: CGRect?) -> Change? {
        // The very window: when it is gone, the flags are those of another window of the app.
        let there = before.frame == nil || now != nil
        if let a = before.flags, let b = after {
            if there, !a.fullScreen, b.fullScreen { return .fullScreen }
            if there, a.fullScreen, !b.fullScreen { return .leftFullScreen }
            if b.minimised > a.minimised { return .minimised }
            if b.minimised < a.minimised { return .restored }
        }
        guard let was = before.frame, let now else { return nil }
        if abs(now.width - was.width) > slack || abs(now.height - was.height) > slack { return .resized }
        if abs(now.minX - was.minX) > slack || abs(now.minY - was.minY) > slack { return .moved }
        return nil
    }
}

extension WindowArrangement {
    /// A window's own arrangement controls, by accessibility subrole, whatever the app: only a
    /// declared `window` command changes an arrangement, so no other step presses one.
    public static let controls: Set<String> = ["AXFullScreenButton", "AXZoomButton", "AXMinimizeButton"]

    /// How a change no step declared was put back.
    public enum PutBack: String, Sendable {
        /// The window is back as it was: read again, not assumed.
        case back
        /// The app gives its window that size itself and takes no other: it stands.
        case appsOwn
        /// It was asked to go back and did not.
        case failed
    }

    /// What the step's result says of a change the step did not declare (THIRD_RUN_PLAN L10).
    public static func told(_ change: Change, _ back: PutBack) -> String {
        let how = "`\(command(against: change))`"
        switch back {
        case .back:
            return "\(change.told), and this step was not a `window` command, so Fasty put the window back: it is as it was. The arrangement of the user's windows is theirs. Only when the user asked for it in their own words, write the `window` command for it; otherwise go on"
        case .appsOwn:
            return "\(change.told): the app gives its window that size itself, so it stays"
        case .failed:
            return "\(change.told), and this step was not a `window` command. Fasty tried to put the window back and it did not go back. Unless the user asked for this in their own words, put it back with \(how) before the next step"
        }
    }

    /// The command that takes a change back.
    static func command(against change: Change) -> String {
        switch change {
        case .fullScreen: "window exitfullscreen"
        case .leftFullScreen: "window fullscreen"
        case .minimised: "window restore"
        case .restored: "window minimise"
        case .moved, .resized: "window move X1,Y1 X2,Y2"
        }
    }

    /// Why a step on a window's own arrangement control is not done.
    static let controlRefused = "that is a window's own control for full screen, zoom or minimising, and no step but the `window` command changes how a window is arranged. Nothing was pressed. When the user asked for it in their own words, write `window fullscreen`, `window exitfullscreen`, `window minimise` or `window zoom`; otherwise leave the window as it is and go on"
}

/// The owner's window arrangement is theirs (THIRD_RUN_PLAN E, L9, L10). It changes by one
/// declared command (`window`), whose effect is read back. The harness reads the arrangement
/// around every other step that acts, right before it posts, puts a change back and reads that it is back, places
/// windows side by side only for tasks that work at the same time, and puts back what it moved.
extension Session {
    /// The longest a window is watched until it stands still, its flags too (a full-screen
    /// animation, whose flag may change only at its end).
    static let arrangementSettleSeconds = 3.0

    /// The longest a window is off the screen in the middle of a full-screen animation.
    static let animationSeconds = 1.2

    /// The arrangement of the task's target window now: the topmost ordinary window `pid`
    /// shows, with the flags of that very window.
    /// `at`: a point the step acts at (global), for an app with several windows.
    func arrangement(_ run: TaskRun, of pid: pid_t?, at point: CGPoint? = nil) async -> WindowArrangement? {
        guard let pid, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let windows = await screenView(run).windows(of: pid)
        let window = point.flatMap { p in windows.first { $0.bounds.contains(p) } } ?? windows.first
        return WindowArrangement(pid: pid, number: window?.number, frame: window?.bounds, flags: await deps.scene.windowFlags(pid: pid, frame: window?.bounds))
    }

    // MARK: Windows Fasty moves

    /// Moves a window for Fasty (side by side, or back). A step of a task that is under way
    /// meanwhile did not move it (`movedByFasty`). Returns the frame the window really has then.
    func place(_ number: Int, pid: pid_t, from: CGRect, to: CGRect) async -> CGRect? {
        placing[number, default: 0] += 1
        defer {
            placing[number] = placing[number].flatMap { $0 > 1 ? $0 - 1 : nil }
            fastyMovedAt = fastyMovedAt.filter { seconds(from: $0.value, to: .now) < 60 }
            fastyMovedAt[number] = .now
        }
        return await deps.input?.placeWindow(pid: pid, from: from, to: to)
    }

    /// Fasty itself is moving window `number`, or moved it since `at`.
    func movedByFasty(_ number: Int, since at: MonoInstant) -> Bool {
        placing[number] != nil || fastyMovedAt[number].map { $0 >= at } == true
    }

    // MARK: Around a step

    /// The window `b` describes as it is now: its frame (nil: not on screen) and the flags.
    private func now(of b: WindowArrangement) async -> (frame: CGRect?, flags: WindowFlags?) {
        let scene = await deps.scene.scene()
        let frame = b.number.flatMap { n in scene.windows.first { $0.number == n }?.bounds }
        return (frame, await deps.scene.windowFlags(pid: b.pid, frame: frame))
    }

    /// What differs from `b` now, Fasty's own moves of the window left out.
    private func change(since b: WindowArrangement, _ now: (frame: CGRect?, flags: WindowFlags?)) -> WindowArrangement.Change? {
        let own = b.number.map { movedByFasty($0, since: b.at) } ?? false
        return WindowArrangement.change(before: b, after: now.flags, now: now.frame.map { own ? b.frame ?? $0 : $0 })
    }

    /// The window is not on screen and the app's full-screen flag is another: either it closed,
    /// or it is in the middle of a full-screen animation and comes back in a moment.
    private func between(_ b: WindowArrangement, _ now: (frame: CGRect?, flags: WindowFlags?)) -> Bool {
        b.frame != nil && now.frame == nil && now.flags != nil && b.flags != nil && now.flags?.fullScreen != b.flags?.fullScreen
    }

    /// Whether `verb` moves or sizes a window by itself: a drag of its frame does. The size a
    /// window takes from any other command is that command's own effect in the app (larger
    /// text, actual size), unless the window then fills the display or a half or quarter of
    /// it: that is an arrangement.
    private func arranges(_ verb: Verb, to frame: CGRect?) async -> Bool {
        if case .drag = verb { return true }
        guard let frame, let display = await deps.scene.scene().display(showing: frame) else { return false }
        return WindowLayout.tiles(frame, display.usable) || WindowLayout.tiles(frame, display.frame)
    }

    /// The window once it stands still: two reads 100 ms apart that agree, frame and flags. A
    /// window in the middle of a full-screen animation has a frame that is neither the old
    /// nor the new one, and its flag may change only at the end: a frame that came to fill the
    /// display with no flag yet, or left it with the flag still up, is waited for.
    private func atRest(_ b: WindowArrangement) async -> (frame: CGRect?, flags: WindowFlags?) {
        let displays = await deps.scene.scene().displays.map(\.frame)
        func fills(_ r: CGRect?) -> Bool { r.map { r in displays.contains { WindowLayout.near(r, $0, within: WindowArrangement.slack) } } ?? false }
        let filled = fills(b.frame)
        var last = await now(of: b)
        let from = MonoInstant.now
        while seconds(from: from, to: .now) < Self.arrangementSettleSeconds {
            try? await Task.sleep(for: .milliseconds(100))
            let next = await now(of: b)
            let still = next.frame == last.frame && next.flags == last.flags
            last = next
            let was = b.flags?.fullScreen ?? false, isFull = next.flags?.fullScreen ?? false
            let flagDue = next.frame != nil && was == isFull && fills(next.frame) != filled
            if still, !flagDue, !(between(b, next) && seconds(from: from, to: .now) < Self.animationSeconds) { break }
        }
        return last
    }

    /// After a step that posted input. A declared `window` command: whether the window did what
    /// was asked is read from the window, and is the result. Any other step: the target
    /// window's full-screen, minimised and frame attributes are compared with what they were
    /// before it. A change is put back at once and that is read back too, and the result says
    /// how it went (THIRD_RUN_PLAN L10); a change made while the owner was at work in the
    /// window is theirs. Each is classed in the trace (`window.changed`).
    func arrangementChecked(_ run: TaskRun, before: WindowArrangement?, verb: Verb, _ result: CommandResult,
                            baseline: inout FreshnessFingerprint?) async -> CommandResult {
        guard let before, run.commandPosted else { return result }
        if case .window(let act, let target) = verb {
            guard result.outcome.isOK, run.interrupt == nil else { return result }
            let r = await declared(run, act, target, before, result)
            await arrangementAcknowledged(run, &baseline)
            return r
        }
        let first = await now(of: before)
        guard change(since: before, first) != nil || between(before, first) else { return result }
        // A stop or a takeover ends the script, not this: what the step did to the window is
        // still settled, in a task of its own that no cancellation reaches.
        let settled = await Task { () -> (what: WindowArrangement.Change, back: WindowArrangement.PutBack?)? in
            // Classed from the window at rest, not in the middle of its move.
            let rest = await self.atRest(before)
            guard let what = self.change(since: before, rest) else { return nil }
            // An `open` is asked to show the app: a minimised window of it that comes back is that.
            if what == .restored, case .open = verb { return nil }
            var by = self.leases.lastUserInput.map { $0 > before.at } == true ? "owner" : "step"
            if by == "step", what == .moved || what == .resized, await !self.arranges(verb, to: rest.frame) { by = "app" }
            let back: WindowArrangement.PutBack? = by == "step" ? await self.putBack(what, before, at: rest.frame) : nil
            await self.trace("window.changed", .object(self.correlation(run.id).merging([
                "class": .string(what.rawValue), "verb": .string(verb.name), "by": .string(by),
                "declared": false, "undone": .bool(back == .back), "putBack": back.map { .string($0.rawValue) } ?? .null,
            ]) { a, _ in a }))
            return (what, back)
        }.value
        guard let (what, back) = settled else { return result }
        await arrangementAcknowledged(run, &baseline)
        guard let back else { return result }
        var r = result
        r.detail = (r.detail.map { $0 + "; " } ?? "") + WindowArrangement.told(what, back)
        return r
    }

    /// Puts a change back and reads that it is back.
    private func putBack(_ change: WindowArrangement.Change, _ before: WindowArrangement, at now: CGRect?) async -> WindowArrangement.PutBack {
        guard let input = deps.input else { return .failed }
        let near = now ?? before.frame ?? .zero
        var act: WindowAct?
        switch change {
        case .fullScreen: act = .exitFullScreen
        case .leftFullScreen: act = .fullScreen
        case .minimised: act = .restore
        case .restored: act = .minimise
        case .moved, .resized: act = nil
        }
        if let act {
            var at = near
            if change == .minimised { at = before.frame ?? near }
            if change == .restored { at = await deps.scene.scene().windows(of: before.pid).first?.bounds ?? near }
            guard (await input.perform(.arrange(act, pid: before.pid, near: at))).isOK else { return .failed }
        } else {
            guard let was = before.frame, let number = before.number else { return .failed }
            guard let landed = await place(number, pid: before.pid, from: near, to: was) else { return .appsOwn }
            if WindowLayout.near(landed, near, within: WindowArrangement.slack) { return .appsOwn }
        }
        let from = MonoInstant.now
        while seconds(from: from, to: .now) < Self.arrangementSettleSeconds {
            let n = await self.now(of: before)
            if n.frame != nil || before.frame == nil, WindowArrangement.change(before: before, after: n.flags, now: n.frame) == nil { return .back }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .failed
    }

    /// The result of a declared `window` command: what the window shows, not that it was asked.
    private func declared(_ run: TaskRun, _ act: WindowAct, _ target: Target?, _ before: WindowArrangement, _ result: CommandResult) async -> CommandResult {
        let wasFull = before.flags?.fullScreen ?? false
        /// Whether the window did it, and in what words; nil: not (yet).
        func done() async -> String? {
            let n = await now(of: before)
            // A page's own full screen may be another window of the app.
            let main = await deps.scene.windowFlags(pid: before.pid, frame: nil)
            let full = n.flags?.fullScreen == true || main?.fullScreen == true
            switch act {
            case .fullScreen: return full ? (wasFull ? "the window was in full screen already" : "the window is in full screen now") : nil
            case .exitFullScreen: return full ? nil : (wasFull ? "the window is out of full screen now" : "the window was not in full screen")
            case .minimise: return (main?.minimised ?? 0) > (before.flags?.minimised ?? 0) ? "the window is minimised now" : nil
            case .restore: return (main?.minimised ?? 0) < (before.flags?.minimised ?? 0) ? "the window is back on screen" : nil
            case .zoom, .move:
                guard let frame = n.frame, let was = before.frame, !WindowLayout.near(frame, was, within: WindowArrangement.slack) else { return nil }
                return "the window's frame changed"
            }
        }
        var said: String?
        let from = MonoInstant.now
        while said == nil, seconds(from: from, to: .now) < Self.arrangementSettleSeconds, run.interrupt == nil {
            said = await done()
            if said == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        if said != nil { _ = await atRest(before) }
        await trace("window.changed", .object(correlation(run.id).merging([
            "class": .string(act.word), "verb": "window", "by": "step", "declared": true, "undone": false, "done": .bool(said != nil),
        ]) { a, _ in a }))
        var r = result
        if let said {
            r.outcome = .ok
            r.detail = said + (target != nil && wasFull ? "; look to see what the control did" : "")
        } else {
            r.outcome = .failed("the window did not change: it does not take `window \(act.word)`" + (target == nil ? "" : " from that control"))
        }
        return r
    }

    /// The arrangement changed by a step of Fasty's, or was put back: the next command of the
    /// script is not stale for the Space or the window this left in front.
    private func arrangementAcknowledged(_ run: TaskRun, _ baseline: inout FreshnessFingerprint?) async {
        guard let pid = baseline?.targetPID else { return }
        let scene = await screenView(run)
        baseline?.spaceGeneration = scene.spaceGeneration
        baseline?.targetWindowNumber = scene.windows(of: pid).first?.number
        baseline?.childWindows = scene.windows(of: pid).first.map { ObservationBuilder.childWindows(of: $0, in: scene) }
        if scene.frontmostPID == pid { baseline?.frontPID = pid }
    }

    // MARK: Putting back what Fasty moved

    /// A task stopped working (it ended, paused, or waits for the user): the windows Fasty moved
    /// for it go back to the frames they had. When fewer than two tasks are left working side
    /// by side, every window Fasty moved goes back; so they all do when the session ends
    /// (`leaving` nil). A window goes back only while it still sits at the frame it took when
    /// Fasty moved it (`WindowLayout.sits`): one the owner moved since is theirs, and stays.
    /// Each is traced (`place`, `restore`).
    func restoreWindows(leaving id: UUID?) async {
        guard !placedWindows.isEmpty else { return }
        // Only under the hands: another task's script has them now, and works by points of the
        // screen. The windows go back when it gives them back (`giveBackHands`).
        var mine = false
        if let id {
            guard let m = handsToMove(for: id) else {
                if !restoresOwed.contains(id) { restoresOwed.append(id) }
                return
            }
            mine = m
        }
        defer { if let id { handsMoved(for: id, mine) } }
        let scene = await deps.scene.scene()
        let beside = workingRuns.filter { r in
            r.id != id && r.runningID != nil && r.taskApps.contains { pid in !scene.windows(of: pid).isEmpty }
        }
        let all = id == nil || beside.count < 2
        let due = placedWindows.filter { all || $0.value.task == id }
        for number in due.keys { placedWindows[number] = nil }
        if let id { runs[id]?.placedWindows = [] }
        if all { for r in beside { r.placedWindows = [] } }
        // All of them are on their way from here: a session that ends meanwhile waits for them.
        for number in due.keys { placing[number, default: 0] += 1 }
        for (number, p) in due {
            defer { placing[number] = placing[number].flatMap { $0 > 1 ? $0 - 1 : nil } }
            guard let w = scene.windows.first(where: { $0.number == number }) else {
                await trace("place", ["restore": true, "ok": false, "why": "the window is gone"])
                continue
            }
            guard WindowLayout.sits(w.bounds, at: p.put) else {
                await trace("place", ["restore": true, "ok": false, "why": "it no longer sits where Fasty put it", "from": Self.box(w.bounds)])
                continue
            }
            let landed = await place(number, pid: p.pid, from: w.bounds, to: p.was)
            await trace("place", ["restore": true, "from": Self.box(w.bounds), "to": Self.box(p.was), "took": landed.map(Self.box) ?? .null,
                                  "ok": .bool(landed.map { WindowLayout.sits($0, at: p.was) } ?? false)])
        }
    }

    /// Takes the hands for a move of windows: true when they were taken for it (`handsMoved`
    /// gives them back), false when `id` had them, nil when another task has them.
    func handsToMove(for id: UUID) -> Bool? {
        if leases.handsTask == id { return false }
        return leases.acquire(.task(id)) ? true : nil
    }

    func handsMoved(for id: UUID, _ taken: Bool) {
        if taken { leases.release(.task(id)) }
    }

    /// The windows that could not go back while a script had the hands. A task that works again
    /// keeps its places.
    func restoreOwed() async {
        let owed = restoresOwed
        restoresOwed = []
        for id in owed where runs[id]?.working != true { await restoreWindows(leaving: id) }
    }

    /// The session ends: every window Fasty moved is back before it does, also one that is on
    /// its way now. Bounded: an app that does not answer does not hold the end back.
    func restoreEveryWindow() async {
        func settled() async {
            let from = MonoInstant.now
            while !placing.isEmpty, seconds(from: from, to: .now) < 0.5 { try? await Task.sleep(for: .milliseconds(20)) }
        }
        await settled()
        await restoreWindows(leaving: nil)
        await settled()
    }

    static func box(_ r: CGRect) -> JSONValue { .array([r.minX, r.minY, r.width, r.height].map { .number(Double($0.rounded())) }) }
}
