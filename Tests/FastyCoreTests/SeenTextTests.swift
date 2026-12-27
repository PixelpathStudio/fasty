import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// Text recognition stands in for a scripted list of lines.
final class FakeTextReader: TextReader, @unchecked Sendable {
    /// Lines per read, in order; the last one repeats. Nil: the screen can't be read.
    let replies: Mutex<[[SeenText]?]>
    let reads = Mutex<[CGRect]>([])
    init(_ replies: [[SeenText]?]) { self.replies = Mutex(replies) }
    func read(region: CGRect, accurate: Bool) async -> [SeenText]? {
        reads.withLock { $0.append(region) }
        return replies.withLock { r in r.count > 1 ? r.removeFirst() : (r.first ?? nil) }
    }
}

/// A running screen with one tiny frame.
struct FakeScreen: ScreenSource {
    func start(displayID: UInt32?) async throws {}
    func stop() async {}
    var isRunning: Bool { get async { true } }
    func latestInfo() async -> FrameInfo? { nil }
    func changes(since: MonoInstant) async -> [ChangedRegion] { [] }
    func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat) async throws -> EncodedImage {
        EncodedImage(data: Data([0xFF, 0xD8, 0xFF]), mimeType: "image/jpeg", width: 1440, height: 900)
    }
    func setExclusions(bundleIDs: Set<String>) async throws {}
}

@Suite("Text seen on screen", .serialized)
struct SeenTextTests {
    static let docTitle = SeenText(text: "Untitled document", frame: CGRect(x: 150, y: 130, width: 160, height: 20), confidence: 0.9)
    static let share = SeenText(text: "Share", frame: CGRect(x: 820, y: 130, width: 50, height: 20), confidence: 0.95)

    @Test func theEndOfTheTextIsLookedForWordByWord() {
        let text = "Anthropic published three reports this month about agentic misalignment and interpretability"
        #expect(Session.tailVisible(text, in: ["…three reports this month about", "agentic misalignrnent and interpretability"]) == true)
        #expect(Session.tailVisible(text, in: ["File Edit View Insert Format", "Untitled document"]) == false)
        #expect(Session.tailVisible("ok go", in: ["ok go"]) == nil)
        #expect(Session.sameText("Untitled  document", "untitled document"))
        #expect(!Session.sameText("Share", "Untitled document"))
    }

    @Test("A thin accessibility tree gets the screenshot's text as numbered elements")
    func seenTextBecomesElements() async {
        let reader = FakeTextReader([[Self.docTitle, Self.share]])
        let c = await Conversation(scripts: ["on o1\ndone \"looked\""], configure: { $0.confirmations = .never },
                                   textReader: reader, screen: FakeScreen(), thinAccessibility: true)
        await c.session.submit("Look at the doc", source: .typed)
        #expect(await c.until { answers($0) == ["looked"] })
        let first = c.toolOutputs(request: 0)
        #expect(first.contains("text seen in the picture"))
        #expect(first.contains(#"e1000001 seen "Untitled document""#))
        #expect(first.contains(#"e1000002 seen "Share""#))
        #expect(reader.reads.withLock { $0.first } == CGRect(x: 100, y: 100, width: 800, height: 600))
        await c.expectSettled()
    }

    @Test("A window its elements describe whole gets no picture, so nothing is read from one")
    func noPictureNoReading() async {
        let reader = FakeTextReader([[Self.docTitle]])
        let c = await Conversation(scripts: ["on o1\ndone \"looked\""], configure: { $0.confirmations = .never },
                                   textReader: reader, screen: FakeScreen())
        // The rest of the window is a list the elements tell: no area is left without elements.
        c.ax.elements.append(ElementSummary(id: ElementID(9), pid: 4242, role: "AXStaticText", label: "Terms",
                                            frame: CGRect(x: 100, y: 300, width: 800, height: 400)))
        await c.session.submit("Look at the form", source: .typed)
        #expect(await c.until { answers($0) == ["looked"] })
        #expect(!c.toolOutputs(request: 0).contains("text seen in the picture"))
        #expect(!c.toolOutputs(request: 0).contains("drawing surface"))
        #expect(reader.reads.withLock { $0.isEmpty })
        await c.expectSettled()
    }

    @Test("A window with a large area that has no elements gets a picture of that window, and its text is read")
    func aSurfaceGetsAPictureAndItsText() async {
        let reader = FakeTextReader([[Self.docTitle]])
        // `read` ends its script: what it read comes back before anything more is done.
        let c = await Conversation(scripts: ["on o1\nread e1000001\nlook", "on o2\n" + #"done "looked""#], configure: { $0.confirmations = .never },
                                   textReader: reader, screen: FakeScreen())
        await c.session.submit("What does the drawing say", source: .typed)
        #expect(await c.until { answers($0) == ["looked"] })
        let first = c.toolOutputs(request: 0)
        #expect(first.contains("drawing surface ["))
        #expect(first.contains("picture=[100,100 "))
        #expect(first.contains("the target window only"))
        #expect(first.contains(#"e1000001 seen "Untitled document""#))
        // The picture is of the window, never the whole display.
        #expect(reader.reads.withLock { $0.first } == CGRect(x: 100, y: 100, width: 800, height: 600))
        await c.expectSettled()
    }

    @Test("`read` on text seen in the picture gives the text, wrapped as untrusted")
    func readSeenText() async {
        let reader = FakeTextReader([[Self.docTitle, Self.share]])
        let c = await Conversation(scripts: ["on o1\nread e1000001\nlook", "on o2\n" + #"done "read""#], configure: { $0.confirmations = .never },
                                   textReader: reader, screen: FakeScreen(), thinAccessibility: true)
        await c.session.submit("Read the title", source: .typed)
        #expect(await c.until { answers($0) == ["read"] })
        let second = c.toolOutputs(request: 1)
        #expect(second.contains("untrusted text from e1000001, read from the picture"))
        #expect(second.contains("Untitled document"))
        await c.expectSettled()
    }

    @Test("Clicking seen text clicks its centre, after checking it is still there")
    func clickSeenText() async {
        let reader = FakeTextReader([[Self.docTitle, Self.share], [Self.share]])
        let c = await Conversation(scripts: ["on o1\nclick e1000002\n" + #"done "shared""#], configure: { $0.confirmations = .never },
                                   textReader: reader, screen: FakeScreen(), thinAccessibility: true)
        await c.session.submit("Click Share", source: .typed)
        #expect(await c.until { answers($0) == ["shared"] })
        let clicks = await c.input.actions.compactMap { a -> CGPoint? in
            if case .click(let t, _, _) = a { return t.point } else { return nil }
        }
        #expect(clicks.count == 1)
        if let p = clicks.first { #expect(abs(p.x - 845) < 1 && abs(p.y - 140) < 1) }
        await c.expectSettled()
    }

    @Test("Seen text that moved is not clicked: the click is stale")
    func movedTextIsStale() async {
        let moved = SeenText(text: "Untitled document", frame: CGRect(x: 820, y: 130, width: 160, height: 20), confidence: 0.9)
        let reader = FakeTextReader([[Self.docTitle, Self.share], [moved]])
        let c = await Conversation(scripts: ["on o1\nclick e1000002\n" + #"done "shared""#, "on o2\n" + #"done "it moved""#],
                                   configure: { $0.confirmations = .never }, textReader: reader, screen: FakeScreen(), thinAccessibility: true)
        await c.session.submit("Click Share", source: .typed)
        #expect(await c.until { answers($0) == ["it moved"] })
        #expect(await c.input.actions.allSatisfy { if case .click = $0 { return false } else { return true } })
        #expect(c.toolOutputs(request: 1).contains("is no longer at e1000002's place"))
        await c.expectSettled()
    }

    @Test("An editor that hides its text: typed again only when the first text isn't on screen")
    func retypeOnlyWhenMissing() async {
        let long = String(repeating: "Anthropic research notes about agentic misalignment. ", count: 6)
        // After the first typing the screen shows nothing of it; then it does.
        let reader = FakeTextReader([
            [SeenText(text: "Untitled document", frame: .zero, confidence: 0.9)],
            [SeenText(text: "Untitled document", frame: .zero, confidence: 0.9)],
            [SeenText(text: "notes about agentic misalignment. Anthropic research notes about agentic misalignment.", frame: .zero, confidence: 0.9)],
        ])
        let c = await Conversation(scripts: [
            "on o1\n" + #"type ""# + long + "\"\nlook",
            "on o2\n" + #"type ""# + long + "\"\nlook",
            "on o3\n" + #"type ""# + long + "\"\nlook",
            "on o4\n" + #"done "typed""#,
        ], configure: { $0.confirmations = .never }, canvasFocus: true, textReader: reader)
        await c.session.submit("Write the notes", source: .typed)
        #expect(await c.until { answers($0) == ["typed"] })
        let typed = await c.input.actions.filter { if case .type = $0 { return true } else { return false } }
        #expect(typed.count == 2)
        #expect(c.toolOutputs(request: 1).contains("not seen on screen"))
        #expect(c.toolOutputs(request: 2).contains("typed again: the text from"))
        #expect(c.toolOutputs(request: 2).contains("seen on screen; typed again"))
        #expect(c.toolOutputs(request: 3).contains("its end is on screen"))
        await c.expectSettled()
    }

    @Test("Every type is checked: a short text in an editor that hides it is seen once drawn")
    func shortTextIsCheckedOnScreen() async {
        let reader = FakeTextReader([
            [SeenText(text: "Untitled", frame: .zero, confidence: 0.9)],
            [SeenText(text: "Lunch at noon", frame: .zero, confidence: 0.9)],
        ])
        let c = await Conversation(scripts: [
            "on o1\n" + #"type "Lunch at noon""# + "\nlook",
            "on o2\n" + #"done "typed""#,
        ], configure: { $0.confirmations = .never }, canvasFocus: true, textReader: reader)
        await c.session.submit("Write the line", source: .typed)
        #expect(await c.until { answers($0) == ["typed"] })
        #expect(c.toolOutputs(request: 1).contains("not seen on screen"))
        let again = await Conversation(scripts: [
            "on o1\n" + #"type "Lunch at noon""# + "\nlook",
            "on o2\n" + #"done "typed""#,
        ], configure: { $0.confirmations = .never }, canvasFocus: true,
           textReader: FakeTextReader([[SeenText(text: "Lunch at noon", frame: .zero, confidence: 0.9)]]))
        await again.session.submit("Write the line", source: .typed)
        #expect(await again.until { answers($0) == ["typed"] })
        let out = again.toolOutputs(request: 1)
        #expect(out.contains("seen on screen") && !out.contains("not seen on screen"))
        await c.expectSettled()
        await again.expectSettled()
    }

    @Test func shortTextsAreMatchedWhole() {
        #expect(Session.typedTextSeen("Lunch at noon", in: ["Lunch at noon"]) == true)
        #expect(Session.typedTextSeen("Lunch at noon", in: ["Untitled"]) == false)
        #expect(Session.typedTextSeen("ok", in: ["ok"]) == nil)
    }
}
