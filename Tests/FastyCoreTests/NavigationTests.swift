import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

/// SECOND_RUN_PLAN A2: navigation is a state with an end. The harness waits for the page a step
/// leads to; the model does not.
@Suite("A page is arrived when its address changed, it has content and two reads agree")
struct PageReadinessTests {
    let old = PageState(url: "https://example.org/a", title: "A", loading: false, characters: 900, nodes: 60, digest: 1)
    func page(_ url: String = "https://example.org/b", title: String = "B", loading: Bool? = false, characters: Int = 700, nodes: Int = 50, digest: Int = 2) -> PageState {
        PageState(url: url, title: title, loading: loading, characters: characters, nodes: nodes, digest: digest)
    }
    func at(_ t0: MonoInstant, _ ms: Int) -> MonoInstant { t0.advanced(by: .milliseconds(ms)) }

    @Test("The old page, still shown and complete, is not the page: the address has to change first")
    func theOldPageIsNotThePage() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: old, mustChange: true, since: t0)
        #expect(r.feed(old, at: at(t0, 50)) == .waiting("the address has not changed yet"))
        #expect(r.feed(old, at: at(t0, 150)) == .waiting("the address has not changed yet"))
        // The new address with nothing on it yet.
        #expect(r.feed(page(loading: nil, characters: 0, nodes: 2, digest: 0), at: at(t0, 250)) == .waiting("the page has no content yet"))
        // Content, read for the first time.
        #expect(r.feed(page(), at: at(t0, 350)) == .waiting("the page is still changing"))
        // Still arriving: the two reads do not agree.
        #expect(r.feed(page(characters: 1400, digest: 3), at: at(t0, 450)) == .waiting("the page is still changing"))
        // Two reads in a row agree.
        #expect(r.feed(page(characters: 1400, digest: 3), at: at(t0, 550)) == .ready)
    }

    @Test("A window with no page yet is waited for")
    func noPageYet() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: nil, mustChange: true, since: t0)
        #expect(r.feed(nil, at: at(t0, 100)) == .waiting("no page yet"))
        #expect(r.feed(page(), at: at(t0, 200)) == .waiting("the page is still changing"))
        // A read of nothing in between starts the agreement again.
        #expect(r.feed(nil, at: at(t0, 300)) == .waiting("no page yet"))
        #expect(r.feed(page(), at: at(t0, 400)) == .waiting("the page is still changing"))
        #expect(r.feed(page(), at: at(t0, 500)) == .ready)
    }

    @Test("A page that says it is loading is ready only once its content has stayed the same for a while")
    func aPageThatSaysItIsLoading() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: old, mustChange: true, since: t0)
        _ = r.feed(page(loading: true), at: at(t0, 100))
        #expect(r.feed(page(loading: true), at: at(t0, 200)) == .waiting("the page says it is still loading"))
        #expect(r.feed(page(loading: true), at: at(t0, 700)) == .waiting("the page says it is still loading"))
        // A page that never stops saying so (something on it keeps loading) is not waited for forever.
        #expect(r.feed(page(loading: true), at: at(t0, 200 + Int(PageReadiness.agreeWhileLoadingMs))) == .ready)
        // One that says it has finished is ready at the second read that agrees.
        var done = PageReadiness(before: old, mustChange: true, since: t0)
        _ = done.feed(page(loading: true), at: at(t0, 100))
        #expect(done.feed(page(loading: false), at: at(t0, 200)) == .ready)
    }

    @Test("A step that did not navigate is known as such, quickly; unless the page says it is loading")
    func nothingNavigated() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: old, mustChange: true, since: t0)
        #expect(r.feed(old, at: at(t0, 100)) == .waiting("the address has not changed yet"))
        #expect(r.feed(old, at: at(t0, Int(PageReadiness.beginMs) + 10)) == .notNavigating)
        var loading = old
        loading.loading = true
        var slow = PageReadiness(before: old, mustChange: true, since: t0)
        #expect(slow.feed(loading, at: at(t0, Int(PageReadiness.beginMs) + 10)) == .waiting("the page says it is loading"))
        #expect(slow.feed(page(), at: at(t0, 2000)) == .waiting("the page is still changing"))
        #expect(slow.feed(page(), at: at(t0, 2100)) == .ready)
    }

    @Test("An address asked for that was there already is shown again; the old page never counts for another address")
    func theAddressAskedFor() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: old, mustChange: true, since: t0, asked: old.url)
        #expect(r.feed(old, at: at(t0, 100)) != .ready)
        _ = r.feed(old, at: at(t0, Int(PageReadiness.beginMs) + 10))
        #expect(r.feed(old, at: at(t0, Int(PageReadiness.beginMs) + 110)) == .ready)
        var other = PageReadiness(before: old, mustChange: true, since: t0, asked: "https://example.org/another")
        for ms in stride(from: 0, through: Int(PageReadiness.openMs) + 500, by: 100) { #expect(other.feed(old, at: at(t0, ms)) != .ready) }
    }

    @Test("A new title on the old address is not the page that was asked for")
    func aTitleIsNoPage() {
        let t0 = MonoInstant.now
        var counted = old
        counted.title = "(3) " + (old.title ?? "")
        var r = PageReadiness(before: old, mustChange: true, since: t0, asked: "https://example.org/another")
        for ms in stride(from: 0, through: 1000, by: 100) { #expect(r.feed(counted, at: at(t0, ms)) != .ready) }
    }

    @Test("A look at a page that may still be arriving waits for content and agreement only")
    func aLookWaitsForContentAndAgreement() {
        let t0 = MonoInstant.now
        var r = PageReadiness(before: nil, mustChange: false, since: t0)
        #expect(r.feed(page(loading: nil, characters: 0, nodes: 3, digest: 0), at: at(t0, 0)) == .waiting("the page has no content yet"))
        #expect(r.feed(page(), at: at(t0, 100)) == .waiting("the page is still changing"))
        #expect(r.feed(page(), at: at(t0, 200)) == .ready)
    }

    @Test("A page of pictures and controls with no text has content; so has one that says it has loaded")
    func contentIsNotOnlyText() {
        #expect(PageState(url: "u", title: nil, loading: nil, characters: 0, nodes: 40, digest: 5).hasContent)
        #expect(!PageState(url: "u", title: nil, loading: nil, characters: 0, nodes: 3, digest: 5).hasContent)
        #expect(!PageState(url: "u", title: nil, loading: true, characters: 0, nodes: 3, digest: 5).hasContent)
        #expect(PageState(url: "u", title: nil, loading: false, characters: 0, nodes: 3, digest: 5).hasContent)
    }

    @Test("A title counts only against a title read the same way; an address read from the look has none")
    func whatCountsAsAnotherPage() {
        let fromLook = PageState(url: "https://example.org/a", title: nil, characters: 0, digest: 0)
        let r = PageReadiness(before: fromLook, mustChange: true)
        #expect(!r.differs(old))
        #expect(r.differs(page()))
        // The same address with another title is another page (an app that swaps its content in place).
        #expect(PageReadiness(before: old, mustChange: true).differs(page("https://example.org/a", title: "Other")))
    }

    @Test("What sends a window to another page: a press on a link, return in a text field")
    func whatNavigates() {
        let link = ElementSummary(id: ElementID(1), pid: 1, role: "AXLink", label: "Pricing", frame: .zero)
        let button = ElementSummary(id: ElementID(2), pid: 1, role: "AXButton", label: "Bold", frame: .zero)
        let field = ElementSummary(id: ElementID(3), pid: 1, role: "AXTextField", label: "Address", frame: .zero)
        func verb(_ line: String) -> Verb {
            if case .command(let v) = FCLLineParser.parse(line) { return v }
            return .wait
        }
        #expect(Session.expectsNavigation(verb("click e1"), target: link, focused: nil))
        #expect(!Session.expectsNavigation(verb("click e2"), target: button, focused: nil))
        #expect(Session.expectsNavigation(verb("key return"), target: nil, focused: field))
        #expect(!Session.expectsNavigation(verb("key return"), target: nil, focused: button))
        #expect(!Session.expectsNavigation(verb("key cmd+return"), target: nil, focused: field))
        #expect(!Session.expectsNavigation(verb("key tab"), target: nil, focused: field))
    }
}

/// A page in the Fixture's window that changes when a key is pressed, the way a page does when
/// an address is entered: first the old page, then the new address with nothing on it, then its
/// content.
final class ArrivingPage: Sendable {
    let pressed = Mutex<MonoInstant?>(nil)
    /// Milliseconds after the key at which the address changes, and at which content arrives
    /// (nil: it never does).
    let addressAfter: Double
    let contentAfter: Double?
    init(addressAfter: Double, contentAfter: Double?) {
        self.addressAfter = addressAfter
        self.contentAfter = contentAfter
    }
    var state: PageState {
        let old = PageState(url: "https://example.org/a", title: "A", loading: false, characters: 900, nodes: 60, digest: 1)
        guard let t = pressed.withLock({ $0 }) else { return old }
        let ms = seconds(from: t, to: .now) * 1000
        if ms < addressAfter { return old }
        if let contentAfter, ms >= contentAfter { return PageState(url: "https://example.org/b", title: "B", loading: false, characters: 700, nodes: 50, digest: 2) }
        return PageState(url: "https://example.org/b", title: "B", loading: true, characters: 0, nodes: 2, digest: 0)
    }
}

@Suite("The harness waits for the page a step leads to", .serialized)
struct NavigationWaitTests {
    @Test("Return in a field that leads to another page: the next command runs on the loaded page, with no `wait` written")
    func theHarnessWaitsForThePage() async {
        let c = await Conversation(scripts: ["on o1\nkey return\nclick e2\ndone \"there\""],
                                   configure: { $0.confirmations = .never; $0.navigationWaitSeconds = 4 })
        c.ax.url = "https://example.org/a"
        let page = ArrivingPage(addressAfter: 200, contentAfter: 500)
        c.ax.onPageState = { _ in page.state }
        let clicked = Mutex<MonoInstant?>(nil)
        await c.input.setOnPerform { a in
            switch a {
            case .key: page.pressed.withLock { $0 = .now }
            case .click: clicked.withLock { $0 = .now }
            default: break
            }
        }
        await c.session.submit("Go to the next page and press bold", source: .typed)
        #expect(await c.until(.seconds(8)) { answers($0) == ["there"] })
        let key = page.pressed.withLock { $0 }, click = clicked.withLock { $0 }
        #expect(key != nil && click != nil)
        if let key, let click {
            let ms = seconds(from: key, to: click) * 1000
            #expect(ms >= 500, "the click was posted \(Int(ms)) ms after the key, before the page had arrived")
            #expect(ms < 3000, "the wait did not end when the page arrived")
        }
        #expect(c.model.allRequests.count == 1)
        await c.expectSettled()
    }

    @Test("A page that has nothing to read when the wait ends is reported as still loading, never as empty")
    func aPageStillLoadingIsSaidToBe() async {
        let c = await Conversation(scripts: ["on o1\nkey return\nlook", "on o2\ndone \"waited\""],
                                   configure: { $0.confirmations = .never; $0.navigationWaitSeconds = 0.5 })
        c.ax.url = "https://example.org/a"
        let page = ArrivingPage(addressAfter: 100, contentAfter: nil)
        c.ax.onPageState = { _ in page.state }
        await c.input.setOnPerform { a in if case .key = a { page.pressed.withLock { $0 = .now } } }
        await c.session.submit("Go to the next page", source: .typed)
        #expect(await c.until(.seconds(8)) { answers($0) == ["waited"] })
        #expect(c.toolOutputs(request: 1).contains("the page is still loading"))
        await c.expectSettled()
    }

    @Test("A key that leads nowhere costs one read of the page, not a wait")
    func aStepThatDoesNotNavigateIsNotWaitedFor() async {
        let c = await Conversation(scripts: ["on o1\nkey tab\nkey tab\ndone \"moved\""],
                                   configure: { $0.confirmations = .never; $0.navigationWaitSeconds = 4 })
        c.ax.url = "https://example.org/a"
        c.ax.pages[4242] = "# A page\nWith some text on it."
        let start = MonoInstant.now
        await c.session.submit("Move the focus on twice", source: .typed)
        #expect(await c.until(.seconds(8)) { answers($0) == ["moved"] })
        #expect(seconds(from: start, to: .now) < 3)
        await c.expectSettled()
    }

    @Test("readpage on a page with no text yet says the page is still loading")
    func readpageOnALoadingPage() async {
        let c = await Conversation(scripts: ["on o1\nreadpage", "on o2\ndone \"later\""], configure: { $0.confirmations = .never })
        c.ax.url = "https://example.org/a"
        c.ax.pages[4242] = ""
        c.ax.onPageState = { _ in PageState(url: "https://example.org/a", title: "A", loading: true, characters: 0, nodes: 2, digest: 0) }
        await c.session.submit("Read the page", source: .typed)
        #expect(await c.until(.seconds(8)) { answers($0) == ["later"] })
        let out = c.toolOutputs(request: 1)
        #expect(out.contains("the page is still loading"))
        #expect(!out.contains("no page text"))
        await c.expectSettled()
    }
}
