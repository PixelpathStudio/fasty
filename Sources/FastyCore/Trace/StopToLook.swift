import FastyPlatform
import Foundation

/// A script that acted and then ended to look (WATCH_AND_ACT_PLAN step 1). The next step of the
/// task says whether that look was needed: `need` says what the step took from it.
struct StopToLook: Sendable {
    /// What the next step needed. A raw value is what the trace says.
    enum Need: String, Sendable, CaseIterable {
        /// A key, a menu-bar command, or text and an address that the look did not bring.
        case key, menu, typed, address
        /// A control that was the same in the look the script before was written from.
        case known
        /// The same, after a scroll: the look was to see where the page is now.
        case afterScroll
        /// Text or an address that came with the look.
        case fromLook
        /// A control that was not there before, or that reads differently now.
        case new
        /// A place on the screen: what is there is known from the look alone.
        case point
        /// It did not act: it read, waited, looked again or ended.
        case none

        /// The step could have been written without the look.
        var avoidable: Bool {
            switch self {
            case .key, .menu, .typed, .address, .known: true
            case .afterScroll, .fromLook, .new, .point, .none: false
            }
        }
    }

    /// The look the script was written from, and the look it ended for.
    let planned: Observation?
    let shown: Observation
    /// The last thing it did, and when that was over.
    let after: String
    let from: MonoInstant

    /// Nil when the script did not both act and end to look.
    init?(results: [CommandResult], terminal: Verb?, planned: Observation?, shown: Observation) {
        guard case .look? = terminal else { return nil }
        let acted = results.compactMap { r -> (name: String, end: MonoInstant)? in
            guard r.outcome.isOK, case .command(let v) = FCLLineParser.parse(r.line), !v.isReadOnly else { return nil }
            return (v.name, r.finishedAt)
        }
        guard let last = acted.last else { return nil }
        self.planned = planned
        self.shown = shown
        after = last.name
        from = last.end
    }

    /// What `next` needed of the look. Nil: it is only a word to the user or to the task's own
    /// list, and the step after it decides.
    func need(of next: Verb) -> Need? {
        switch next {
        case .say, .note, .tick, .drop, .step, .skipStep, .think, .remember, .forget, .later, .queue: return nil
        case .key: return .key
        case .menu: return .menu
        case .type(let text): return brought(text) ? .fromLook : .typed
        case .open(_, let what): return brought(what) ? .fromLook : .address
        case .set(let id, let text): return brought(text) ? .fromLook : control(id)
        default: break
        }
        if next.isReadOnly { return Need.none }
        switch next.primaryTarget {
        case .element(let id)?: return control(id)
        case .point?: return .point
        case nil: return .key
        }
    }

    private func control(_ id: ElementID) -> Need {
        guard let was = planned?.elements[id], let now = shown.elements[id],
              was.role == now.role, was.label == now.label, was.enabled == now.enabled else { return .new }
        return after == "scroll" ? .afterScroll : .known
    }

    /// The text stands in this look and did not stand in the one before.
    private func brought(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, shown.text.localizedCaseInsensitiveContains(t), let planned else { return false }
        return !planned.text.localizedCaseInsensitiveContains(t)
            && !planned.elements.values.contains { $0.label.localizedCaseInsensitiveContains(t) || ($0.value ?? "").localizedCaseInsensitiveContains(t) }
    }
}

/// What changed on the screen after a step that was called `no effect` (WATCH_AND_ACT_PLAN step 1),
/// each as milliseconds after the press; nil: nothing there. Areas that were changing before the
/// press say nothing about it and are left out.
public struct Aftermath: Sendable, Equatable {
    /// On the control itself, beside it, elsewhere in its window, and outside the window.
    public var control, near, window, outside: Double?
    /// The first accessibility event of the app, and which it was.
    public var event: Double?
    public var eventKind: String?

    static func of(changes: [ChangedRegion], events: [AXEvent], since: MonoInstant, until: MonoInstant, control: CGRect?, area: CGRect?,
                   moving: [CGRect], pid: pid_t?) -> Aftermath {
        var a = Aftermath()
        func ms(_ at: MonoInstant) -> Double { (seconds(from: since, to: at) * 1000).rounded() }
        for c in changes where c.at > since && c.at <= until && !SettleDetector.inside(c.rect, moving) {
            let at = ms(c.at)
            if let control, c.rect.intersects(control) { a.control = min(a.control ?? at, at) }
            else if let control, c.rect.intersects(control.insetBy(dx: -SettleDetector.nearBy, dy: -SettleDetector.nearBy)) { a.near = min(a.near ?? at, at) }
            else if area.map({ $0.intersects(c.rect) }) ?? true { a.window = min(a.window ?? at, at) }
            else { a.outside = min(a.outside ?? at, at) }
        }
        if let e = events.filter({ $0.at > since && $0.at <= until && (pid == nil || $0.pid == pid) }).min(by: { $0.at < $1.at }) {
            a.event = ms(e.at)
            a.eventKind = e.kind.rawValue
        }
        return a
    }
}
