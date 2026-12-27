import FastyPlatform
import Foundation

extension PageState {
    /// Two addresses of the same page: equal but for letter case, a fragment and a closing slash.
    public static func sameAddress(_ a: String?, _ b: String?) -> Bool {
        func key(_ s: String?) -> String? {
            guard var s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
            while s.hasSuffix("/") { s.removeLast() }
            return s.lowercased()
        }
        guard let x = key(a), let y = key(b) else { return false }
        return x == y
    }
}

/// Navigation is a state with an end (SECOND_RUN_PLAN A2). After Fasty opens an address, or a
/// click or key of its own changes the page's address, the page is "arriving" until: its address
/// or title differs from before, it has content, and two reads of it in a row agree. The harness
/// feeds this each read of the page; it says when the page has arrived, or why not yet.
///
/// Pure: it is given the reads and their times, and decides. It names no app and no site; any
/// window with web content is read the same way (`AXSource.pageState`).
public struct PageReadiness: Sendable {
    public enum Verdict: Sendable, Equatable {
        /// The page has arrived.
        case ready
        /// Not yet, and why (a few plain words, for the trace and for the model).
        case waiting(String)
        /// Nothing navigated: the address and title stayed as they were past the time a
        /// navigation takes to begin.
        case notNavigating
    }

    /// What the page was before the action (nil: the window showed no page).
    public let before: PageState?
    /// The address must differ from `before` to count as arrived: an `open` of an address, a
    /// press on a link, return in a field. False: only content and agreement are waited for
    /// (a look at a page that may still be arriving).
    public let mustChange: Bool
    public let since: MonoInstant

    /// How long a navigation may take to begin. Past it, with the address and title unchanged,
    /// nothing navigated.
    public static let beginMs = 1500.0
    /// How long an address that was opened may take to show at all. It goes through the system
    /// and the browser first, so it is longer.
    public static let openMs = 3000.0
    /// A page that says it is still loading has arrived once its content has agreed this long.
    public static let agreeWhileLoadingMs = 1000.0

    private var last: PageState?
    private var agreedSince: MonoInstant?
    private var changed = false

    /// The address that was opened, when the action opened one.
    private let asked: String?

    public init(before: PageState?, mustChange: Bool, since: MonoInstant = .now, asked: String? = nil) {
        self.asked = asked
        self.before = before
        self.mustChange = mustChange
        self.since = since
    }

    /// Whether the address or title of `state` differs from before the action.
    public func differs(_ state: PageState) -> Bool {
        guard let before else { return true }
        if state.url != before.url { return true }
        // An address was opened, and the page has another one: a new title on it (a count of
        // unread messages) is the old page still.
        if asked != nil, state.url != nil { return false }
        // A title counts only against a title read the same way before.
        if let title = before.title { return state.title != title }
        return false
    }

    /// One read of the page (nil: the window shows no page yet), taken at `now`.
    public mutating func feed(_ state: PageState?, at now: MonoInstant) -> Verdict {
        guard let state else {
            last = nil
            agreedSince = nil
            return .waiting("no page yet")
        }
        if mustChange, !changed {
            let waited = seconds(from: since, to: now) * 1000
            if differs(state) {
                changed = true
            } else if let asked, PageState.sameAddress(state.url, asked), waited >= Self.beginMs {
                // The address asked for is the one that was there: it is shown again.
                changed = true
            } else if state.loading == true {
                // The page itself says something is arriving: the address will follow.
                last = state
                return .waiting("the page says it is loading")
            } else if waited >= (asked == nil ? Self.beginMs : Self.openMs) {
                return .notNavigating
            } else {
                last = state
                return .waiting("the address has not changed yet")
            }
        }
        defer { last = state }
        guard state.hasContent else {
            agreedSince = nil
            return .waiting("the page has no content yet")
        }
        guard let last, last.url == state.url, last.digest == state.digest else {
            agreedSince = nil
            return .waiting("the page is still changing")
        }
        let from = agreedSince ?? now
        agreedSince = from
        if state.loading == true, seconds(from: from, to: now) * 1000 < Self.agreeWhileLoadingMs {
            return .waiting("the page says it is still loading")
        }
        return .ready
    }
}
