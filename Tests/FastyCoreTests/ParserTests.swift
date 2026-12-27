import FastyCore
import FastyPlatform
import Foundation
import Testing

@Suite("FCL parser")
struct ParserTests {
    func command(_ line: String) -> Verb? {
        if case .command(let v) = FCLLineParser.parse(line) { return v }
        return nil
    }

    func isError(_ line: String) -> Bool {
        if case .error = FCLLineParser.parse(line) { return true }
        return false
    }

    @Test func header() {
        #expect(FCLLineParser.parse("on o12") == .header(ObservationID(12)))
    }

    @Test func clickElementAndPoint() {
        #expect(command("click e17") == .click(.element(ElementID(17))))
        guard case .click(.point(let p, let label))? = command("click 640,312 \"Save\"") else {
            Issue.record("expected a point click")
            return
        }
        #expect(p == CGPoint(x: 640, y: 312))
        #expect(label == "Save")
    }

    @Test func typeWithEscapes() {
        #expect(command(#"type "Hello, \"world\"\n""#) == .type("Hello, \"world\"\n"))
    }

    @Test func keyChords() {
        guard case .key(let chords)? = command("key cmd+shift+t tab") else {
            Issue.record("expected key")
            return
        }
        #expect(chords.count == 2)
        #expect(chords[0].modifiers == [.command, .shift])
        #expect(chords[0].key == "t")
        #expect(chords[1].key == "tab")
    }

    @Test func menuPath() {
        #expect(command(#"menu "File" > "Export…""#) == .menu(["File", "Export…"]))
    }

    @Test func waitAndLook() {
        #expect(command("wait") == .wait)
        #expect(command("look full") == .look(.full))
        #expect(command("look") == .look(.normal))
    }

    @Test func errorsHaveRemediation() {
        #expect(isError("frobnicate e1"))
        #expect(isError("click"))
        #expect(isError("type"))
        #expect(isError("click e1 e2 e3 e4"))
        if case .error(let msg) = FCLLineParser.parse("frobnicate e1") {
            #expect(msg.contains("valid verbs"))
        }
    }

    @Test func terminalVerbsEndBatch() {
        #expect(command("look")?.endsBatch == true)
        #expect(command(#"done "ok""#)?.endsBatch == true)
        #expect(command("click e1")?.endsBatch == false)
    }

    static let script = """
    on o3
    click e12
    type "Grüße 👋 \\"quoted\\"\\n"
    key cmd+s
    set e9 "a@b.com"
    menu "File" > "Export…"
    done "ok"
    """

    @Test func streamingSplitsAgreeWithWholeScript() throws {
        let whole = FCLStreamParser.parseScript(Self.script)
        let json = JSONValue.object(["commands": .string(Self.script)]).canonicalString()
        // Every possible two-way split, then random multi-way splits.
        let chars = Array(json)
        for cut in 1..<chars.count {
            var p = FCLStreamParser()
            var got = try p.feedArguments(String(chars[..<cut]))
            got += try p.feedArguments(String(chars[cut...]))
            got += p.finish()
            #expect(got.map(\.text) == whole.map(\.text), "split at \(cut)")
        }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            var p = FCLStreamParser()
            var got: [ParsedItem] = []
            var i = 0
            while i < chars.count {
                let n = Int.random(in: 1...6, using: &rng)
                got += try p.feedArguments(String(chars[i..<min(i + n, chars.count)]))
                i += n
            }
            got += p.finish()
            #expect(got.map(\.text) == whole.map(\.text))
        }
    }

    @Test func linesAreReleasedAsSoonAsComplete() throws {
        var p = FCLStreamParser()
        let first = try p.feedArguments(#"{"commands":"on o1\nclick e1\ncli"#)
        #expect(first.map(\.text) == ["on o1", "click e1"])
        let rest = try p.feedArguments(#"ck e2"}"#)
        #expect(rest.isEmpty)
        #expect(p.finish().map(\.text) == ["click e2"])
    }

    @Test func decoderHandlesSplitUnicodeEscapes() throws {
        var d = ArgumentStreamDecoder()
        var out = ""
        for piece in [#"{"other":"x\"y","commands":"a\u00"#, #"e9b\ud83d"#, #"\udc4b c"}"#] {
            out += try d.feed(piece)
        }
        #expect(out == "aéb👋 c")
        #expect(d.isComplete)
    }

    @Test func askWithAnswers() {
        #expect(command("ask \"Which Martha?\" \"Martha Chess\" \"Martha Sharma\"") == .ask("Which Martha?", options: ["Martha Chess", "Martha Sharma"]))
        #expect(command("ask \"Which file?\"") == .ask("Which file?"))
    }
}
