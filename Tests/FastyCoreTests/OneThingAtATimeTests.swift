import CoreGraphics
@testable import FastyCore
import FastyPlatform
import Foundation
import Testing

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let usable = CGRect(x: 0, y: 25, width: 1440, height: 805)

/// First everything is collected, then it is explained: the browser and the stage never move at once.
@Suite("One thing at a time", .serialized)
struct OneThingAtATimeTests {
    /// Runs a script; at the first `open` reports: how many lines were shown, and whether a drawing was on the screen.
    func atOpen(_ script: String) async -> (lines: [String], drawn: Bool)? {
        let c = await Conversation(scripts: [script])
        await c.session.submit("Explain how it works", source: .typed)
        for _ in 0..<4000 {
            let opened = await c.input.actions.contains { if case .open = $0 { true } else { false } }
            if opened {
                let e = c.all
                let r = (stageLines(e), stages(e).last.flatMap { $0 }?.isDrawn == true)
                await c.session.stop()
                return r
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        await c.session.stop()
        return nil
    }

    @Test("The browser does not open while a drawing is still being told")
    func told() async throws {
        let r = try #require(await atOpen("on o1\npicture flow \"F\"\nnode a \"First\"\nbeat \"One.\"\nnode b \"Second\"\nbeat \"Two.\"\nopen url \"https://example.com\"\ndone \"ok\""))
        #expect(r.lines == ["One.", "Two."])
    }

    @Test("No drawing is on the screen when the browser opens")
    func gone() async throws {
        let r = try #require(await atOpen("on o1\npicture flow \"F\"\nnode a \"First\"\nbeat \"One.\"\nopen url \"https://example.com\"\ndone \"ok\""))
        #expect(!r.drawn)
    }

    @Test("Every text that begins an explanation says to collect first, and none asks for a sketch meanwhile")
    func texts() {
        #expect(Prompts.developer.contains("First collect, then explain, never both at once"))
        #expect(Prompts.developer.contains("`say` that you are collecting it first"))
        #expect(!Prompts.developer.contains("While a page is being found") && !Prompts.developer.contains("draw the first beat or two"))
        #expect(ThinkerPrompt.text.contains("first everything is collected, then it is told") && !ThinkerPrompt.text.contains("show its first beat at once"))
    }

    static func page(_ c: Conversation) {
        for (i, w) in ["alpha beta", "gamma delta"].enumerated() {
            let id = ElementID(80 + i), y = 200 + CGFloat(i) * 100
            c.ax.pageWords[w] = FoundWords(element: id, frame: CGRect(x: 200, y: y, width: 400, height: 60), lines: [CGRect(x: 0, y: 0, width: 120, height: 18)], page: CGRect(x: 100, y: 150, width: 800, height: 550))
            c.ax.liveFrames[id] = CGRect(x: 200, y: y, width: 400, height: 60)
        }
    }

    @Test("A sketch that was shown, then parts on the page: a fault of form in the sketch takes no page part back")
    func pagesStay() async {
        let c = await Conversation(scripts: ["on o1\npicture flow \"F\"\nnode a \"First\"\nbeat \"Sketch.\"\nlook", "on o2\nwait ~3500\nhighlight \"alpha beta\"\nbeat \"Page one.\"\nhighlight \"gamma delta\"\nbeat \"Page two.\"\ndone \"ok\"", "on o3\ndone \"ok\"", "on o4\ndone \"ok\""])
        Self.page(c)
        c.model.pictureAnswers.withLock { $0 = [#"{"faults":[{"what":"It lacks what the page shows.","untrue":false}]}"#] }
        await c.session.submit("Explain how it works", source: .typed)
        _ = await c.until(.seconds(20)) { _ in c.lastTasks().first?.status == .done }
        #expect(stageLines(c.all) == ["Sketch.", "Page one.", "Page two."])
        if case .material(let text, _)? = c.model.pictureChecks.withLock({ $0 }).first?.first { #expect(!text.contains("Page one.")) }
        await c.session.stop()
    }

    @Test("A drawing that goes on after a page part is still one drawing, and all of it is looked at")
    func goesOn() {
        var s = Stage()
        let t = UUID()
        s.add(.node(.init(name: "a", text: "a")), task: t, display: screen, usable: usable); s.close("one", task: t, display: screen, usable: usable)
        s.add(.spot([.pin(1)], nil), pins: [1: StagePin(frame: CGRect(x: 1, y: 1, width: 9, height: 9))], task: t, display: screen, usable: usable); s.close("page", task: t, display: screen, usable: usable)
        s.add(.node(.init(name: "b", text: "b")), task: t, display: screen, usable: usable); s.close("two", task: t, display: screen, usable: usable)
        let p = s.part(t)!
        #expect(p.drawings.count == 1 && p.whole(p.drawings[0]).names == ["a", "b"])
    }

    @Test("What is being collected is said before the first drawing")
    func line() async {
        let c = await Conversation(scripts: ["on o1\nsay \"Collecting.\"\nopen url \"https://example.com\"\npicture flow \"F\"\nnode a \"First\"\nbeat \"One.\"\ndone \"ok\""])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until(.seconds(15)) { _ in c.lastTasks().first?.status == .done })
        let e = c.all
        let say = e.firstIndex { if case .say("Collecting.") = $0 { true } else { false } }, drawn = e.firstIndex { if case .stage(let v?) = $0 { v.isDrawn } else { false } }
        #expect(say != nil && drawn != nil && say! < drawn!)
        await c.session.stop()
    }
}
