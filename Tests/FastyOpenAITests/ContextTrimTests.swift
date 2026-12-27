import FastyCore
import Foundation
import Testing
@testable import FastyOpenAI

@Suite("Context trim")
struct ContextTrimTests {
    func output(_ id: String, _ text: String, images: Int = 0) -> JSONValue {
        if images == 0 { return ["type": "function_call_output", "call_id": .string(id), "output": .string(text)] }
        var parts: [JSONValue] = [["type": "input_text", "text": .string(text)]]
        parts += (0..<images).map { _ in ["type": "input_image", "image_url": .string("data:image/png;base64," + String(repeating: "A", count: 5000)), "detail": "high"] }
        return ["type": "function_call_output", "call_id": .string(id), "output": .array(parts)]
    }

    func turn(_ n: Int, images: Int = 0) -> [JSONValue] {
        let obs = "results:\n  click e2 → ok\n  read e5 → ok\n    the email says lunch at one\nobs o\(n) target=\"Mail\"\n" + String(repeating: "e9 button \"Reply\" [1,2 3x4]\n", count: 80)
        return [
            ["type": "reasoning", "id": .string("rs_\(n)"), "encrypted_content": .string(String(repeating: "x", count: 900))],
            ["type": "function_call", "id": .string("fc_\(n)"), "call_id": .string("c\(n)"), "name": "run", "arguments": "{}"],
            output("c\(n)", obs, images: images),
        ]
    }

    var chain: [JSONValue] {
        [["role": "developer", "content": [["type": "input_text", "text": "You are Fasty."]]],
         ["role": "user", "content": [["type": "input_text", "text": "reply to the lunch email"]]]]
            + turn(1, images: 1) + turn(2) + turn(3) + turn(4)
    }

    var head: Int { 2 }

    @Test func oldTurnsGoTheHeadStaysByteIdentical() {
        let (items, r) = ContextTrim.trim(chain, head: head, keepShare: 0.5)
        #expect(r.turnsDropped >= 1)
        #expect(r.imagesRemoved == 1)
        #expect(r.keptShare <= 0.6)
        // The prefix is untouched, so the cached prefix survives.
        #expect(Array(items.prefix(head)) == Array(chain.prefix(head)))
        // One note follows the head, with what ran and its results, not the screens.
        let note = items[head].canonicalString()
        #expect(note.contains(ContextTrim.notePrefix))
        #expect(note.contains("the email says lunch at one"))
        #expect(!note.contains("e9 button"))
        // The latest two turns stay whole, with their reasoning and ids.
        let tail = Array(chain.suffix(6))
        #expect(Array(items.suffix(6)) == tail)
    }

    @Test func aSecondTrimKeepsTheFirstNote() {
        let once = ContextTrim.trim(chain, head: head, keepShare: 0.7).items
        let longer = once + turn(5) + turn(6)
        let (twice, r) = ContextTrim.trim(longer, head: head + 1, keepShare: 0.5)
        #expect(r.turnsDropped >= 1)
        // The prefix and the first note are byte-identical; the second note comes after them.
        #expect(Array(twice.prefix(head + 1)) == Array(once.prefix(head + 1)))
        #expect(twice[head + 1].canonicalString().contains(ContextTrim.notePrefix))
        // Every call left still has its output.
        let calls = Set(twice.compactMap { $0["type"]?.stringValue == "function_call" ? $0["call_id"]?.stringValue : nil })
        let outputs = Set(twice.compactMap { $0["type"]?.stringValue == "function_call_output" ? $0["call_id"]?.stringValue : nil })
        #expect(calls == outputs)
    }

    @Test func theLatestTurnsAreNeverDropped() {
        let short = Array(chain.prefix(head)) + turn(1) + turn(2)
        let (items, r) = ContextTrim.trim(short, head: head, keepShare: 0.1)
        #expect(r.turnsDropped == 0)
        #expect(items == short)
    }

    @Test func aLinkWithNoChainHasNothingToTrim() async {
        let link = ResponsesLink(apiKey: "test", config: OpenAIConfig())
        #expect(await link.trim(lane: .act, keepShare: 0.5) == nil)
    }

    @Test("A lane's conversation moves with it to a task's own lane, and back")
    func aConversationMovesWithItsLane() async {
        let link = ResponsesLink(apiKey: "test", config: OpenAIConfig())
        let own = Lane.act.of(UUID())
        await link.reset(lane: .act, prefix: [.developer("instructions")])
        #expect(await link.trim(lane: .act, keepShare: 0.5) != nil)
        await link.move(lane: .act, to: own)
        #expect(await link.trim(lane: .act, keepShare: 0.5) == nil)
        #expect(await link.trim(lane: own, keepShare: 0.5) != nil)
        // A lane nothing was asked of has nothing to hand over: the other keeps what it has.
        await link.move(lane: .act, to: own)
        #expect(await link.trim(lane: own, keepShare: 0.5) != nil)
        await link.move(lane: own, to: .act)
        #expect(await link.trim(lane: own, keepShare: 0.5) == nil)
        #expect(await link.trim(lane: .act, keepShare: 0.5) != nil)
    }
}
