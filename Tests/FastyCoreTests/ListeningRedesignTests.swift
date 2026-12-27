import CoreGraphics
import Testing
@testable import FastyCore
import FastyPlatform

/// The safety half of the listening redesign (docs/LISTENING_REDESIGN.md 3.5): what a step does
/// is judged from the element's role, and an outward step needs the request to have asked for it.
@Suite("Safety by role and by what was asked")
struct SafetyByRoleTests {
    func click(_ label: String, role: String) -> RiskVerdict {
        var ctx = RiskContext(appBundleID: "com.google.Chrome", appName: "Chrome", urlHost: "docs.google.com")
        ctx.element = ElementSummary(id: ElementID(1), role: role, label: label, frame: CGRect(x: 0, y: 0, width: 80, height: 24))
        return RiskClassifier.classify(.click(.element(ElementID(1))), context: ctx)
    }

    @Test func aTabOrATitleNeverSends() {
        // 20 Dec: clicking a tab with "post" in its title was taken for a post.
        #expect(click("Spring garden post – Documents", role: "AXRadioButton").outbound.isEmpty)
        #expect(click("Spring garden post – Documents", role: "AXStaticText").outbound.isEmpty)
        #expect(click("Post", role: "AXTab").outbound.isEmpty)
        // A long label is a title or a sentence, not a command.
        #expect(click("Send feedback about our new post editor for documents", role: "AXButton").outbound.isEmpty)
        // A real button still does what it says.
        #expect(click("Post", role: "AXButton").outbound == [.send])
        #expect(click("Delete", role: "AXButton").outbound == [.delete])
    }

    @Test func theRequestSaysWhichOutwardStepsItAllows() {
        #expect(Session.requestAllows("send a message to Martha on WhatsApp").contains(.send))
        #expect(Session.requestAllows("reply to Ana that I'm late").contains(.send))
        #expect(Session.requestAllows("delete the old drafts").contains(.delete))
        // Word forms, and a control the request names.
        #expect(Session.requestAllows("turn on the newsletter subscription").contains(.pay))
        #expect(Session.requestAllows("then choose Reset Fields from the menu").contains(.delete))
        #expect(Session.requestNames("choose Reset Fields from the Fixture menu", label: "Reset Fields"))
        #expect(!Session.requestNames("put these in my doc", label: "Post"))
        // Near words are not the same word.
        #expect(!Session.requestAllows("postpone the meeting and delegate the notes").contains(.send))
        #expect(!Session.requestAllows("postpone the meeting and delegate the notes").contains(.delete))
        #expect(Session.requestAllows("book the cheapest flight to Goa").contains(.pay))
        #expect(Session.requestAllows("open the Google Doc and write a post about AI").isEmpty)
        #expect(Session.requestAllows("click it").isEmpty)
        // Speech mostly in another script: Fasty cannot read the words, so nothing is held back.
        #expect(Session.requestAllows("पार्थ को मैसेज भेजो") == Set(OutboundKind.allCases))
    }

    @Test func anOutwardStepTheRequestDidNotAskForIsNotTaken() async {
        // e3 is "Send": the request asked only to click, so the step is not taken.
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"clicked\"", "on o2\ndone \"left it\""], configure: { $0.confirmations = .never })
        await c.session.submit("Click it", source: .typed)
        #expect(await c.until { answers($0) == ["left it"] })
        #expect(c.toolOutputs(request: 1).contains("did not ask"))
        await c.expectSettled()
    }

    @Test("Without a voice profile a send is left, and the line says to set up your voice")
    func noVoiceProfileLeavesTheSendAndSaysWhy() async {
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"sent\"", "on o2\ndone \"left the send\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(TaskRequest(text: "Press send", authority: .weak, source: .voice, limitedBecause: .noVoiceProfile)))
        #expect(await c.until { answers($0) == ["left the send"] })
        #expect(c.briefs().contains { $0.hasPrefix("Left for you") && $0.contains("Set up your voice") })
        let actions = await c.input.actions
        #expect(!actions.contains { if case .click = $0 { return true } else { return false } })
        await c.expectSettled()
    }

    /// Whether an action of `kind` ran while the model's script was still arriving: its first
    /// command line is complete and the rest is held back. Then the rest arrives, and whether
    /// the action is there when the task has ended.
    func action(script: String, request: String, kind: @escaping (PlatformAction) -> Bool) async -> (early: Bool, atTheEnd: Bool) {
        let c = await Conversation(scripts: [script], configure: { $0.confirmations = .never })
        c.model.holdAfter.withLock { $0 = "type " }
        await c.session.submit(request, source: .typed)
        // The script is held from its first model call on: an action that waits for the whole
        // script cannot happen now, however long this takes.
        var early = false
        let deadline = ContinuousClock.now + .seconds(1.5)
        while !early, ContinuousClock.now < deadline {
            early = await c.input.actions.contains(where: kind)
            if !early { try? await Task.sleep(for: .milliseconds(10)) }
        }
        c.model.holdAfter.withLock { $0 = nil }
        _ = await c.until { answers($0) == ["ok"] }
        return (early, await c.input.actions.contains(where: kind))
    }

    @Test("Return in a form box runs as soon as its line is complete; a send waits for the whole script")
    func onlyOutwardStepsWaitForTheWholeScript() async {
        let isKey: @Sendable (PlatformAction) -> Bool = { if case .key = $0 { return true } else { return false } }
        let isClick: @Sendable (PlatformAction) -> Bool = { if case .click = $0 { return true } else { return false } }
        // e1 is a single-line "Name" box: Return there is R2, but sends nothing on its own.
        let key = await action(script: "on o1\nkey return\ntype \"more\"\ndone \"ok\"", request: "Press return", kind: isKey)
        #expect(key.early, "Return waited for the rest of the script")
        // e3 is "Send": an outward step waits until the script is complete.
        let send = await action(script: "on o1\nclick e3\ntype \"more\"\ndone \"ok\"", request: "Press send", kind: isClick)
        #expect(!send.early, "the send ran before the script was complete")
        #expect(send.atTheEnd)
    }

    @Test func anAnswerCanAllowIt() async {
        let c = await Conversation(scripts: ["on o1\nclick e3\ndone \"sent\""], configure: { $0.confirmations = .never })
        await c.session.submit("Click the send button", source: .typed)
        #expect(await c.until { answers($0) == ["sent"] })
        await c.expectSettled()
    }
}
