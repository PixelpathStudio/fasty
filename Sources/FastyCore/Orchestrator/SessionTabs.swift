import CoreGraphics
import FastyPlatform
import Foundation

/// One tab Fasty opened (SPEED_PLAN 3.2), noted for the whole session.
struct OwnTab: Sendable {
    /// The tab's own control. Nil: its window does not tell its tabs apart, so it is known by
    /// its address alone and is never closed by `closetabs`.
    var id: ElementID?
    var pid: pid_t
    /// The address it was opened with and those that one led to.
    var addresses: [String]
    /// Its title when it was last seen.
    var title: String
    var task: UUID?
    /// Opened by a `readpage`, and by nothing else: it goes when its task is done.
    var reading: Bool
    /// The owner typed or clicked in it: it is theirs from then on.
    var owners = false
    var at = MonoInstant.now

    func shows(_ address: String?) -> Bool { addresses.contains { PageState.sameAddress($0, address) } }
}

/// The tabs Fasty opened: which they are, using one again instead of opening its page twice, and
/// closing them (SPEED_PLAN 3.2, 3.4, 3.5). A tab is known by its own control. It is closed only
/// when it is certain to be Fasty's: the same control with the title it had, or else, brought to
/// the front, with the address it had. In doubt it stays. Everything is pressed through the
/// tab's own controls: no pointer, no key, and nothing the owner presses can go astray with it.
extension Session {
    /// How a `open url` of a reading is done: it does not wait for the page (SPEED_PLAN 3.3).
    enum OpenFor: Sendable { case hands, reading, readingAhead }

    /// What closing tabs came to.
    struct Closing: Sendable {
        var closed = 0
        /// Tabs that stay, by why.
        var left: [String: Int] = [:]
        var stopped = false

        mutating func leave(_ why: String, _ n: Int = 1) { if n > 0 { left[why, default: 0] += n } }
        var told: String {
            let kept = left.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: "; ")
            return "closed \(closed) tab(s) of Fasty's" + (kept.isEmpty ? "" : "; left open: \(kept)")
        }
    }

    static let ownersTab = "the user used"
    static let lastTab = "is the last tab of its window"
    static let doubtfulTab = "shows another page now, so it may not be Fasty's"
    static let untoldTab = "is in a window that does not show it now or does not tell its tabs"
    static let refusedTab = "did not close"

    // MARK: - Knowing them

    /// Notes the tab an `open url` led to, once its page was waited for. A window that does not
    /// tell its tabs apart: the address alone is noted. Returns the tab's control.
    @discardableResult
    func noteOpenedTab(_ run: TaskRun, _ pid: pid_t, _ scope: AXScope, address: String, before: [TabControl]) async -> ElementID? {
        guard !before.isEmpty else {
            keepOwn(OwnTab(id: nil, pid: pid, addresses: [address], title: "", task: run.runningID, reading: run.openFor != .hands))
            return nil
        }
        guard let id = await newTab(run, pid, scope, address: address, before: before) else { return nil }
        if await deps.ax.tab(id)?.front == true { await noteShown(id, url: await deps.ax.pageAddress(in: scope)) }
        return id
    }

    /// The tab that was not there before (`before`: the tabs of the window then), noted as
    /// Fasty's. Several new ones: the one in front, when it shows the address, else none. Nil too
    /// when it has not come yet.
    func newTab(_ run: TaskRun, _ pid: pid_t, _ scope: AXScope, address: String, before: [TabControl]) async -> ElementID? {
        let known = Set(before.map(\.id))
        let new = await deps.ax.tabs(in: scope).filter { !known.contains($0.id) }
        guard var tab = new.first else { return nil }
        if new.count > 1 {
            guard let front = new.first(where: \.front), PageState.sameAddress(await deps.ax.pageAddress(in: scope), address) else { return nil }
            tab = front
        }
        keepOwn(OwnTab(id: tab.id, pid: pid, addresses: [address], title: tab.title, task: run.runningID, reading: run.openFor != .hands))
        return tab.id
    }

    private func keepOwn(_ tab: OwnTab) {
        ownTabs.removeAll { $0.pid == tab.pid && (tab.id == nil ? $0.id == nil && $0.addresses == tab.addresses : $0.id == tab.id) }
        ownTabs.append(tab)
    }

    /// The tab in front was read or went on to `url` by a step of Fasty's: it is known by that too.
    /// `moved`: it left the page it had.
    func noteShown(_ id: ElementID, url: String?, moved: Bool = false) async {
        let title = await deps.ax.tab(id)?.title
        guard let i = ownTabs.firstIndex(where: { $0.id == id }) else { return }
        if let url {
            if moved { ownTabs[i].addresses = [url] } else if !ownTabs[i].shows(url) { ownTabs[i].addresses.append(url) }
        }
        if let title, !title.isEmpty { ownTabs[i].title = title }
    }

    /// A step of Fasty's sent the page in front of `pid` to another address.
    func followOwnTab(_ run: TaskRun, _ pid: pid_t, to url: String) async {
        guard ownTabs.contains(where: { $0.pid == pid && $0.id != nil }), let front = await deps.ax.frontTab(in: screenView(run).scope(of: pid)) else { return }
        await noteShown(front.id, url: url, moved: true)
    }

    /// The owner pressed or typed. In the page of one of Fasty's tabs, that tab is theirs now. A
    /// press on the row of tabs only looks at one, and cmd+tab leaves the app.
    func noteOwnersUse(_ e: PhysicalInputEvent) async {
        guard e.kind == .mouseDown || e.kind == .keyDown, !(e.command && e.keyCode == 48), let pid = frontPID,
              ownTabs.contains(where: { $0.pid == pid && $0.id != nil && !$0.owners }) else { return }
        // Typing on is one use.
        if e.kind == .keyDown, let t = ownersUseLooked, seconds(from: t, to: .now) < 0.3 { return }
        ownersUseLooked = .now
        let scene = await deps.scene.scene()
        if e.kind == .mouseDown, let at = e.location, let w = scene.windows(of: pid).first, !w.bounds.contains(at) { return }
        guard let front = await deps.ax.frontTab(in: scene.scope(of: pid)), let i = ownTabs.firstIndex(where: { $0.id == front.id }) else { return }
        if e.kind == .mouseDown, let at = e.location, let f = await deps.ax.resolve(front.id)?.frame, (f.minY...max(f.minY, f.maxY)).contains(at.y) { return }
        guard ownTabs.indices.contains(i), ownTabs[i].id == front.id else { return }
        ownTabs[i].owners = true
    }

    /// Tabs that are gone are forgotten.
    func pruneOwnTabs() async {
        var gone: Set<ElementID> = []
        for t in ownTabs { if let id = t.id, await deps.ax.tab(id) == nil { gone.insert(id) } }
        ownTabs.removeAll { t in t.id.map(gone.contains) ?? (seconds(from: t.at, to: .now) > 1800) }
    }

    /// What a task is told of them, with its record.
    func ownTabsLine() -> String? {
        let own = ownTabs.filter { !$0.owners }
        guard !own.isEmpty else { return nil }
        let byTask = Dictionary(grouping: own) { $0.task.flatMap { tasks[$0]?.number } }.compactMap { n, t in n.map { ($0, t.count) } }
            .sorted { $0.0 < $1.0 }.map { "t\($0.0): \($0.1)" }.joined(separator: ", ")
        let last = own.suffix(8).map { ObservationRenderer.truncate($0.addresses[0], 120) }.joined(separator: ", ")
        return "Pages Fasty opened, each in a tab that is still there: \(own.count)" + (byTask.isEmpty ? "" : " (\(byTask))")
            + ", the newest last: \(last). \"These tabs\", \"the ones you opened\" mean these: `closetabs` closes them all together and no tab of the user's. Never close a whole window of the user's tabs unless the user says so."
    }

    // MARK: - Using one again

    /// Fasty's own tab that has this address open, among the tabs of the window.
    func ownTab(showing address: String, pid: pid_t, among tabs: [TabControl]) -> ElementID? {
        ownTabs.last { t in !t.owners && t.pid == pid && t.shows(address) && tabs.contains { $0.id == t.id } }?.id
    }

    /// Waits until a tab that was pressed is in front and its page is the window's. False: it
    /// is not, or it shows another page than it is known by.
    func tabShows(_ id: ElementID, _ scope: AXScope, limit: Double = 0.6) async -> Bool {
        let from = MonoInstant.now
        while true {
            if await deps.ax.tab(id)?.front == true, let t = ownTabs.first(where: { $0.id == id }) {
                // A page that tells no address is not known to be the one it had.
                if t.shows(await deps.ax.pageAddress(in: scope)) { return true }
            }
            guard seconds(from: from, to: .now) < limit, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Presses a tab's own control, or the one that closes it. Never the pointer: a control that
    /// takes no press is left. `since`: anything the owner pressed after it holds the press back.
    func pressTabControl(_ id: ElementID, run: TaskRun?, since: MonoInstant) async -> ActionOutcome {
        guard let input = deps.input else { return .failed("Fasty cannot act") }
        let press = PlatformAction.click(.element(id, center: nil), button: .left, count: 1)
        guard let run else { return await input.perform(press, refusingInputAfter: since) }
        guard run.interrupt == nil, !Task.isCancelled, unseenID != run.id, tasks[run.id] != nil else { return .failed("withdrawn") }
        stepSerial += 1
        let grant = InputGrant(task: run.id, revision: tasks[run.id]?.amendments.count ?? 0, run: run.number, step: stepSerial)
        run.permit.give(grant)
        defer { run.permit.revoke() }
        return await InputPermit.$bound.withValue((grant: grant, permit: run.permit)) { await input.perform(press, refusingInputAfter: since) }
    }

    // MARK: - Closing them

    /// `closetabs`: the tabs of Fasty's that the hands name, all together.
    func closeOwnTabs(_ run: TaskRun, task: Int?, except: [String]) async -> (Outcome, String?) {
        guard unseenID != run.id else { return (.cancelledByUser, nil) }
        await pruneOwnTabs()
        var picked = ownTabs
        if let n = task {
            guard let id = tasks.items.first(where: { $0.number == n })?.id else { return (.failed("there is no task t\(n)"), nil) }
            picked = picked.filter { $0.task == id }
        }
        guard !picked.isEmpty else { return (.failed("no tab Fasty opened is still open" + (task.map { " of t\($0)" } ?? "") + ": there is nothing of its own to close"), nil) }
        for name in except {
            let kept = picked.filter { $0.shows(Self.webAddress(name) ?? name) || !$0.title.isEmpty && $0.title.localizedCaseInsensitiveContains(name) }
            guard !kept.isEmpty else {
                let list = picked.suffix(40).map { ($0.title.isEmpty ? "" : ObservationRenderer.truncate($0.title, 60) + " ") + ObservationRenderer.truncate($0.addresses[0], 100) }
                return (.failed("no tab of Fasty's is \"\(ObservationRenderer.truncate(name, 80))\", so nothing was closed. Its tabs: " + list.joined(separator: "; ")), nil)
            }
            picked.removeAll { p in kept.contains { $0.id == p.id && $0.addresses == p.addresses } }
        }
        guard !picked.isEmpty else { return (.ok, "every tab of Fasty's was named to stay: nothing was closed") }
        let c = await closeTabs(picked, keepFront: false, run: run)
        run.notePosted()
        await trace("tabs.closed", .object(correlation(run.id).merging(Self.closingFigures(c)) { a, _ in a }))
        if run.interrupt != nil { return (.cancelledByUser, c.told) }
        return c.left.isEmpty && !c.stopped ? (.ok, c.told) : (.failed(c.told + (c.stopped ? "; the closing was cut short" : "")), nil)
    }

    static func closingFigures(_ c: Closing) -> [String: JSONValue] {
        ["closed": .number(Double(c.closed)), "left": .object(c.left.mapValues { .number(Double($0)) }), "stopped": .bool(c.stopped)]
    }

    /// Closes `picked`, window by window, and puts the tab that was in front back there. The
    /// last tab of a window stays: the window would go with it. `keepFront`: so does the tab in
    /// front. With no `run` it goes on only while no task works and the owner presses nothing.
    func closeTabs(_ picked: [OwnTab], keepFront: Bool, run: TaskRun?) async -> Closing {
        var out = Closing()
        let since = MonoInstant.now
        out.leave(Self.ownersTab, picked.count { $0.owners })
        let mine = picked.filter { !$0.owners }
        var due = Set(mine.compactMap(\.id))
        out.leave(Self.untoldTab, mine.count - due.count)
        func goesOn() -> Bool {
            if Task.isCancelled { return false }
            if let run { return run.interrupt == nil && !run.corrected }
            return !working && (lastTouch.map { $0 <= since } ?? true)
        }
        var pressed: [ElementID: (tab: OwnTab, scope: AXScope)] = [:]
        let scene = await deps.scene.scene()
        windows: for pid in Set(mine.map(\.pid)).sorted() {
            for w in scene.windows(of: pid) {
                guard !due.isEmpty else { break windows }
                let scope = AXScope.window(pid: pid, bounds: w.bounds)
                let shown = await deps.ax.tabs(in: scope)
                var remaining = shown.count
                let start = shown.first(where: \.front)?.id
                // The one in front last: until then the owner sees it stay.
                let order = shown.filter { due.contains($0.id) && $0.id != start } + shown.filter { due.contains($0.id) && $0.id == start && !keepFront }
                if keepFront, let start { due.remove(start) }
                for control in order {
                    guard goesOn() else { out.stopped = true; break windows }
                    due.remove(control.id)
                    guard let own = ownTabs.first(where: { $0.id == control.id }) else { continue }
                    guard !own.owners else { out.leave(Self.ownersTab); continue }
                    guard remaining > 1 else { out.leave(Self.lastTab); continue }
                    let same = !own.title.isEmpty && control.title == own.title
                    var button = same ? await deps.ax.closeControl(ofTab: control.id) : nil
                    if button == nil {
                        // It is brought to the front: there it tells its address, and has the
                        // control that closes it.
                        if await deps.ax.tab(control.id)?.front != true {
                            let r = await pressTabControl(control.id, run: run, since: since)
                            if case .yourInput = r { out.stopped = true; break windows }
                            guard r.isOK else { out.leave(Self.refusedTab); continue }
                        }
                        guard await tabShows(control.id, scope) else { out.leave(Self.doubtfulTab); continue }
                        let from = MonoInstant.now
                        while button == nil, seconds(from: from, to: .now) < 0.3 {
                            button = await deps.ax.closeControl(ofTab: control.id)
                            if button == nil { try? await Task.sleep(for: .milliseconds(10)) }
                        }
                    }
                    guard goesOn() else { out.stopped = true; break windows }
                    var closed = false
                    if let button {
                        let r = await pressTabControl(button, run: run, since: since)
                        if case .yourInput = r { out.stopped = true; break windows }
                        closed = r.isOK
                    } else if let run, let input = deps.input, await screenView(run).frontmostPID == pid, await deps.ax.tab(control.id)?.front == true {
                        // It has no control for that: it is in front and known, so the keyboard's
                        // own "close this tab" closes it and no other.
                        stepSerial += 1
                        let grant = InputGrant(task: run.id, revision: tasks[run.id]?.amendments.count ?? 0, run: run.number, step: stepSerial)
                        run.permit.give(grant)
                        run.keysTo = pid
                        let r = await InputPermit.$bound.withValue((grant: grant, permit: run.permit)) {
                            await input.perform(.key([KeyChord(modifiers: [.command], key: "w")]), refusingInputAfter: since)
                        }
                        run.keysTo = nil
                        run.permit.revoke()
                        if case .yourInput = r { out.stopped = true; break windows }
                        closed = r.isOK
                        // The next one is judged by what is in front then.
                        let from = MonoInstant.now
                        while await deps.ax.tab(control.id) != nil, seconds(from: from, to: .now) < 0.5 { try? await Task.sleep(for: .milliseconds(10)) }
                    }
                    guard closed else { out.leave(Self.refusedTab); continue }
                    remaining -= 1
                    pressed[control.id] = (own, scope)
                }
                // Back to the tab that was in front.
                if let start, pressed[start] == nil, let t = await deps.ax.tab(start), !t.front, goesOn() {
                    _ = await pressTabControl(start, run: run, since: since)
                }
            }
        }
        if !out.stopped { out.leave(Self.untoldTab, due.count) }
        // What really went is what the windows show now: a page may have asked something first.
        let from = MonoInstant.now
        var still = Set(pressed.keys)
        while !still.isEmpty {
            for id in still { if await deps.ax.tab(id) == nil { still.remove(id) } }
            guard !still.isEmpty, seconds(from: from, to: .now) < 1 else { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        out.closed = pressed.count - still.count
        out.leave(Self.refusedTab, still.count)
        ownTabs.removeAll { t in t.id.map { pressed[$0] != nil && !still.contains($0) } ?? false }
        return out
    }

    /// A task is done: the tabs its readings opened are closed once the owner leaves the mouse and
    /// the keys alone and nothing is explained any more (SPEED_PLAN 3.5). What was opened with
    /// `open`, and the tab in front, stay.
    func tidyReadings() {
        guard ownTabs.contains(where: { $0.reading && $0.id != nil }) else { return }
        tidying?.cancel()
        tidying = Task { [weak self] in await self?.tidyWhenQuiet() }
    }

    private func tidyWhenQuiet() async {
        var waited = 0.0
        while true {
            if Task.isCancelled || shuttingDown || waited > 30 { return }
            // The task that just ended is still being put away, or another one works: it may use
            // these tabs.
            if working {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let quiet = lastTouch.map { seconds(from: $0, to: .now) } ?? .infinity
            if stage.shown == nil, !voiceHolds(), quiet >= config.tidyQuietSeconds, !leases.userActive() { break }
            try? await Task.sleep(for: .milliseconds(100))
            if stage.shown == nil { waited += 0.1 }
        }
        let over = ownTabs.filter { t in t.reading && !t.owners && t.id != nil && t.task.map { tasks[$0].map { $0.status == .done } ?? true } == true }
        guard !over.isEmpty else { return }
        let c = await closeTabs(over, keepFront: true, run: nil)
        await trace("tabs.tidied", .object(Self.closingFigures(c)))
    }
}
