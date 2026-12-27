import CoreGraphics
import FastyPlatform
import Foundation

/// Navigation is a state with an end (SECOND_RUN_PLAN A2). When a step of Fasty's own sends a
/// window to another page, the harness itself waits for that page: its address or title differs
/// from before, it has content, and two reads of it in a row agree. The wait is bounded and ends
/// the moment the page has arrived. The model never has to write `wait` after a navigation, and
/// the look that follows is of the loaded page. Nothing here names an app or a site: any window
/// with web content is read the same way.
extension Session {
    /// How a wait for a page ended.
    struct PageWait: Sendable {
        var met: Bool
        var ms: Double
        var why: String
        var state: PageState?
    }

    static let addressUnchanged = "the address did not change"

    /// How often the page is read while it is waited for.
    static let pagePollMs = 100

    /// The page in the task's window of `pid` as it is now.
    func pageNow(_ run: TaskRun, _ pid: pid_t) async -> PageState? {
        await deps.ax.pageState(in: screenView(run).scope(of: pid))
    }

    /// The page this task last read in `pid`'s window.
    func lastPage(_ run: TaskRun, _ pid: pid_t) -> PageState? {
        run.lastPagePID == pid ? run.lastPage : nil
    }

    func keepPage(_ run: TaskRun, _ pid: pid_t, _ state: PageState?, settled: Bool) {
        run.lastPagePID = pid
        run.lastPage = state
        run.pageSettled = settled
    }

    /// Waits, `limit` seconds at most, for the page in `pid`'s window to arrive, and records
    /// `nav.wait {met, ms, why}`. A stop or a correction of the task ends it at once.
    ///
    /// `before`: the page before the action. `mustChange`: the action navigates, so the address
    /// or title must differ before content counts. `asked`: the address the action opened; the
    /// page is that one, or one it led to, and never the page that was there before (VISUAL_PLAN
    /// 3.6). `seed`: an earlier read to compare the first one with.
    /// `needsPage`: a page is certain to come (an address was opened); otherwise a window that
    /// shows no page ends the wait at the first read. `lends`: a page is watched without the
    /// hands, so another task that waits for them gets them; the caller's next step takes them again.
    /// `glance`: one look at a page that may still load for longer: that it is not ready yet is
    /// nothing that went wrong, and is not recorded.
    @discardableResult
    func awaitPage(_ run: TaskRun, pid: pid_t, before: PageState?, mustChange: Bool, asked: String? = nil, seed: PageState? = nil,
                   needsPage: Bool, since: MonoInstant, limit: Double, what: String, lends: Bool = false, glance: Bool = false) async -> PageWait {
        let from = MonoInstant.now
        var readiness = PageReadiness(before: before, mustChange: mustChange, since: since, asked: asked)
        if let seed { _ = readiness.feed(seed, at: from) }
        var out = PageWait(met: false, ms: 0, why: "no page yet", state: nil)
        while true {
            // Words that only add to the task stop no page load (THIRD_RUN_PLAN B, J).
            if run.interrupt != nil || run.corrected || Task.isCancelled {
                out.why = "interrupted"
                break
            }
            if lends, leases.othersWait(than: run.id) { giveBackHands(run) }
            let state = await pageNow(run, pid)
            out.state = state
            if state == nil, !needsPage {
                out.why = "the window shows no page"
                out.met = true
                break
            }
            switch readiness.feed(state, at: .now) {
            case .ready:
                out.met = true
                out.why = "ready"
            case .notNavigating:
                out.why = Self.addressUnchanged
            case .waiting(let why):
                out.why = why
                if seconds(from: from, to: .now) < limit {
                    try? await Task.sleep(for: .milliseconds(Self.pagePollMs))
                    continue
                }
            }
            break
        }
        out.ms = (seconds(from: from, to: .now) * 1000).rounded()
        // A page that did not navigate is as settled as it was; anything else that is not
        // "ready" is checked again at the next look.
        keepPage(run, pid, out.state, settled: out.met)
        if glance, !out.met { return out }
        var f: [String: JSONValue] = run.runningID.map(correlation) ?? [:]
        f["met"] = .bool(out.met)
        f["ms"] = .number(out.ms)
        f["why"] = .string(out.why)
        f["what"] = .string(what)
        f["content"] = .bool(out.state?.hasContent ?? false)
        if let asked { f["askedShown"] = .bool(PageState.sameAddress(out.state?.url, asked)) }
        await trace("nav.wait", .object(f))
        return out
    }

    /// What the model is told when the harness stopped waiting for a page that has nothing to
    /// read yet. Nil when the page has content (it is shown as it is) or there is no page.
    static func stillLoadingNote(_ w: PageWait) -> String? {
        guard !w.met, w.why != "interrupted", w.why != addressUnchanged, !(w.state?.hasContent ?? false) else { return nil }
        return "the page is still loading: Fasty waited \(String(format: "%.1f", w.ms / 1000)) s for it and it has nothing to read yet. `wait`, then `look`"
    }

    /// Whether a step is expected to send the window to another page: a press on a link, or
    /// return in a text field (an address field, a search field). Any other click or key is
    /// only checked afterwards for an address that changed.
    static func expectsNavigation(_ verb: Verb, target: ElementSummary?, focused: ElementSummary?) -> Bool {
        switch verb {
        case .click, .doubleClick:
            return target?.role == "AXLink"
        case .key(let chords):
            guard let f = focused, isTextRole(f.role) else { return false }
            return chords.contains { $0.modifiers.subtracting([.shift]).isEmpty && ["return", "enter"].contains($0.key.lowercased()) }
        default:
            return false
        }
    }

    /// After a step of Fasty's own in a window that may show a page: one read of the page, and a
    /// wait when the step navigated. Returns a note for the step's result when the page it went
    /// to has nothing to read yet.
    func pageAfterStep(_ run: TaskRun, pid: pid_t, verb: Verb, obs: Observation, target: ElementSummary?, focused: ElementSummary?,
                       since: MonoInstant) async -> String? {
        // What the window showed before: this task's last read of it, else the look's address.
        var before = lastPage(run, pid)
        if before == nil, obs.targetPID == pid, obs.url != nil { before = PageState(url: obs.url, title: nil, characters: 0, digest: 0) }
        let expected = Self.expectsNavigation(verb, target: target, focused: focused)
        guard before != nil || expected else { return nil }
        let now = await pageNow(run, pid)
        guard let now else {
            // No page in the window: nothing to wait for, unless one was there before.
            if before != nil { keepPage(run, pid, nil, settled: false) }
            return nil
        }
        let moved = before.map { now.url != $0.url } ?? true
        if expected || moved {
            let w = await awaitPage(run, pid: pid, before: before, mustChange: true, seed: now, needsPage: false, since: since,
                                    limit: config.navigationWaitSeconds, what: verb.name)
            return Self.stillLoadingNote(w)
        }
        // The same address. The page is settled when this read agrees with the one before it;
        // otherwise the next look reads it once more first.
        let same = before.map { $0.digest == now.digest && $0.characters == now.characters } ?? false
        keepPage(run, pid, now, settled: same && now.hasContent && now.loading != true)
        return nil
    }

    /// Before a look or a `readpage`: when the page in the task's window may still be arriving,
    /// wait for it (`lookPageWaitSeconds` at most). Costs nothing when the page is settled.
    @discardableResult
    func settlePage(_ run: TaskRun, what: String) async -> PageWait? {
        guard !run.pageSettled, let pid = await run.builder.targetPID, run.lastPagePID == pid else { return nil }
        let w = await awaitPage(run, pid: pid, before: nil, mustChange: false, seed: run.lastPage, needsPage: false, since: .now,
                                limit: config.lookPageWaitSeconds, what: what)
        await run.builder.notePage(Self.stillLoadingNote(w))
        return w
    }

    /// The faults the screen's signals found in themselves (SECOND_RUN_PLAN G3) go into the
    /// trace, each kind once for a task (`SelfCheck`).
    func recordSignalFaults() async {
        var faults = await deps.settle.takeFaults()
        if let screen = deps.screen { faults += await screen.takeFaults() }
        for line in faults {
            guard let f = selfCheck.raiseSignal(line) else { continue }
            await deps.trace?.write("signal.fault", f.record)
        }
    }
}
