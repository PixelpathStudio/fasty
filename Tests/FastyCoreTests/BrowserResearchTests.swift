import FastyCore
import FastyPlatform
import Foundation
import Testing

/// Research happens on screen, in the user's browser (VISIBLE_MULTITASK_PLAN 3, 6).
@Suite("Research in the browser", .serialized)
struct BrowserResearchTests {
    @Test("A browser page's look includes its readable text")
    func browserLookIncludesPageText() async {
        let c = await Conversation(scripts: ["on o1\ndone \"read it\""], configure: { $0.confirmations = .never })
        c.ax.url = "https://example.org/films"
        c.ax.pages[4242] = "# Opening this week\nThree films open on Friday: a comedy, a thriller and a documentary."
        await c.session.submit("What opens this week?", source: .typed)
        #expect(await c.until { answers($0) == ["read it"] })
        let first = c.toolOutputs(request: 0)
        #expect(first.contains("page text:\n# Opening this week\nThree films open on Friday"))
        await c.expectSettled()
    }

    @Test("An app that shows no web page gets no page text")
    func noPageNoPageText() async {
        let c = await Conversation(scripts: ["on o1\ndone \"looked\""], configure: { $0.confirmations = .never })
        c.ax.pages[4242] = "should not be read"
        await c.session.submit("Look at the form", source: .typed)
        #expect(await c.until { answers($0) == ["looked"] })
        #expect(!c.toolOutputs(request: 0).contains("page text:"))
        await c.expectSettled()
    }

    @Test("There is no out-of-sight search command: `web` is not a verb")
    func noWebCommand() {
        #expect(!FCLLineParser.verbs.contains("web"))
        guard case .error = FCLLineParser.parse(#"web "this week's film releases""#) else {
            Issue.record("`web` still parses")
            return
        }
        #expect(!Prompts.developer.contains("web \""))
        #expect(Prompts.developer.contains("Look things up in the user's browser"))
    }
}

/// Prompts teach behaviour with neutral examples, never names, sites or tasks from real
/// sessions, and no rule names one app (VISIBLE_MULTITASK_PLAN 6).
@Suite("Neutral prompts")
struct NeutralPromptTests {
    static let fromSessions = ["Milan", "Martha", "Nora", "Anthropic", "Google Doc", "WhatsApp", "YouTube"]

    static func source(_ file: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    }

    @Test func promptsHoldNoNamesFromTheOwnersSessions() {
        let prompts = [Prompts.runToolDescription, Prompts.developer,
                       ThinkerPrompt.text, Prompts.judgeInstructions, Prompts.originInstructions, Prompts.injectionInstructions].joined(separator: "\n")
        for name in Self.fromSessions { #expect(!prompts.contains(name), "the prompt names \(name)") }
    }

    @Test func parserMessagesHoldNoNamesFromTheOwnersSessions() throws {
        let messages = try Self.source("Sources/FastyCore/FCL/FCLParser.swift").split(separator: "\n").filter { $0.contains("ParseError(message:") }
        #expect(!messages.isEmpty)
        for line in messages {
            for name in Self.fromSessions { #expect(!line.contains(name), "a parser message names \(name): \(line)") }
        }
        if case .error(let e) = FCLLineParser.parse("remember \"Sam\"") { #expect(e.contains("Samira Khan")) }
    }
}
