import Foundation
import Synchronization
import Testing
@testable import FastyCore
@testable import FastyPlatform

/// The cursor is something Fasty sees and checks: where typing will go, where it went, and whether
/// the keys that were to move it did.
@Suite("Text cursor")
struct TextCursorTests {
    static let text = "one two\nthree four\nfive"

    /// A document whose cursor moves by the keys `moves` knows, as an app decides for itself.
    final class Page: Sendable {
        let state: Mutex<(text: String, at: Int)>
        let moves: Set<String>
        let ax: FakeAX
        let lines: Bool
        init(_ text: String, at: Int, moves: Set<String>, lines: Bool = true, _ ax: FakeAX) {
            state = Mutex((text, at))
            self.moves = moves
            self.ax = ax
            self.lines = lines
            show()
        }
        func show() {
            let (t, at) = state.withLock { $0 }
            ax.cursorNow.withLock { $0 = TextCursor(element: ElementID(1), hasLines: lines, at: at, in: t) }
        }
        func took(_ a: PlatformAction) {
            state.withLock { s in
                switch a {
                case .key(let chords):
                    for c in chords where moves.contains(c.description) {
                        s.at = ["up", "home", "pageup"].contains(c.key) ? 0 : (s.text as NSString).length
                    }
                case .type(let t, _):
                    s.text = (s.text as NSString).replacingCharacters(in: NSRange(location: s.at, length: 0), with: t)
                    s.at += (t as NSString).length
                default: break
                }
            }
            show()
        }
    }

    static func run(_ scripts: [String], at: Int, moves: Set<String> = [], lines: Bool = true, text: String = text) async -> (page: Page, h: Harness) {
        let h = await Harness(scripts: scripts)
        let page = Page(text, at: at, moves: moves, lines: lines, h.ax)
        await h.input.setOnPerform { page.took($0) }
        _ = await h.run("Add a line")
        await h.session.shutdown()
        return (page, h)
    }
    static func typed(_ h: Harness) async -> Int { await h.input.actions.filter { if case .type = $0 { true } else { false } }.count }
    static func told(_ h: Harness) -> String { h.model.allRequests.map { "\($0)" }.joined(separator: "\n").replacingOccurrences(of: "\\\\", with: "\\") }

    @Test func thePlaceIsToldInWords() {
        func at(_ n: Int, _ selected: Int = 0, _ t: String = Self.text) -> String { TextCursor(element: ElementID(1), hasLines: true, at: n, selected: selected, in: t).place }
        #expect(at(0) == "at the very start, before \"one two\\nthree four\\nfive\"")
        #expect(at(23) == "at the very end, after \"one two\\nthree four\\nfive\"")
        #expect(at(7) == "after \"one two\", before \"\\nthree four\\nfive\"")
        #expect(at(4, 3) == "3 characters selected, after \"one \", before \"\\nthree four\\nfive\"")
        #expect(at(0, 23) == "23 characters selected, the whole text")
        #expect(at(0, 0, "") == "in an empty text")
        #expect(at(40, 0, String(repeating: "a", count: 80)).count < 80)
    }

    /// By where a key goes, in any combination: no combination and no app is singled out.
    @Test func aKeyHasRoomByWhereItGoes() throws {
        // At the start, inside a line, at a line's end, at a line's start, at the end.
        let places = [0, 5, 7, 8, 23].map { TextCursor(element: ElementID(1), hasLines: true, at: $0, in: Self.text) }
        func room(_ key: String) throws -> [Bool] {
            guard case .command(.key(let c)) = FCLLineParser.parse("key \(key)") else { throw CancellationError() }
            return places.map { $0.hasRoom(for: c[0]) }
        }
        for k in ["up", "cmd+up", "opt+up", "pageup", "cmd+home", "ctrl+home"] { #expect(try room(k) == [false, true, true, true, true]) }
        for k in ["down", "cmd+down", "pagedown", "cmd+end", "ctrl+end"] { #expect(try room(k) == [true, true, true, true, false]) }
        #expect(try room("home") == [false, true, true, false, true])
        #expect(try room("shift+end") == [true, true, false, true, false])
        #expect(try room("opt+left") == [false, true, true, true, false])
        #expect(try room("cmd+right") == [false, true, false, false, false])
        func keys(_ line: String) -> Int? {
            guard case .command(let v) = FCLLineParser.parse(line) else { return nil }
            return Session.cursorKeys(v)?.count
        }
        #expect(keys("key down down end") == 3 && keys("key cmd+b") == nil && keys("key cmd+up cmd+v") == nil && keys("click e1") == nil)
    }

    /// Each key counts, not each step: one that did nothing is not hidden by those beside it.
    @Test(arguments: ["key cmd+down up end", "key cmd+down up\nkey end", "key cmd+down\nkey cmd+home\nkey right", "key cmd+home cmd+up down"])
    func aKeyThatDidNothingIsNotHiddenByOthers(_ keys: String) async {
        let (page, h) = await Self.run(["on o1\n\(keys)\ntype \"six\"\ndone \"added\"", "on o2\ndone notmet \"no\""], at: 5, moves: ["cmd+down", "up", "right", "cmd+up", "down"])
        #expect(await Self.typed(h) == 0)
        #expect(page.state.withLock { $0.text } == Self.text)
    }

    @Test(arguments: ["cmd+end", "end", "cmd+down", "pagedown"])
    func nothingIsTypedWhereTheKeysDidNotReach(_ key: String) async {
        let (page, h) = await Self.run(["on o1\nkey \(key)\ntype \"\\nsix\"\ndone \"added\"", "on o2\ndone notmet \"not there\""], at: 0)
        #expect(await Self.typed(h) == 0)
        #expect(page.state.withLock { $0.text } == Self.text)
        #expect(Self.told(h).contains("did not move the cursor. It is at the very start"))
    }

    @Test func aKeyThatMovedItIsBuiltUpon() async {
        let (page, h) = await Self.run(["on o1\nkey cmd+down\ntype \"\\nsix\"\ndone \"added\""], at: 0, moves: ["cmd+down"])
        #expect(await Self.typed(h) == 1)
        #expect(page.state.withLock { $0.text } == Self.text + "\nsix")
    }

    /// Already where the key goes: there was nothing to move.
    @Test func aCursorAlreadyThereIsNoFault() async {
        let (_, h) = await Self.run(["on o1\nkey cmd+down\ntype \"!\"\ndone \"added\""], at: 23)
        #expect(await Self.typed(h) == 1)
        let empty = await Self.run(["on o1\nkey cmd+down\ntype \"!\"\ndone \"added\""], at: 0, text: "")
        #expect(await Self.typed(empty.h) == 1)
    }

    /// Return and delete change the text as typing does. In a box, Return takes what it holds: keys
    /// that go through the box's suggestions leave its cursor alone.
    @Test func returnCountsWhereItStartsALine() async {
        func returns(_ h: Harness) async -> Bool { await h.input.actions.contains { if case .key(let c) = $0 { c.contains { $0.key == "return" } } else { false } } }
        let script = ["on o1\nkey up\nkey return\ndone \"ok\"", "on o2\ndone notmet \"no\""]
        #expect(await !returns(Self.run(script, at: 5).h))
        #expect(await returns(Self.run(script, at: 5, lines: false).h))
    }

    /// The next script was written knowing where the cursor is; and other steps are not held up.
    @Test func onlyTheScriptThatDidNotKnowIsStopped() async {
        let known = await Self.run(["on o1\nkey end\nlook", "on o2\ntype \"zero \"\ndone \"added\""], at: 0)
        #expect(await Self.typed(known.h) == 1)
        let bold = await Self.run(["on o1\nkey cmd+b\ntype \"zero \"\ndone \"added\""], at: 5)
        #expect(await Self.typed(bold.h) == 1)
        let silent = await Harness(scripts: ["on o1\nkey end\ntype \"zero\"\ndone \"added\""])
        _ = await silent.run("Add a line")
        await silent.session.shutdown()
        #expect(await Self.typed(silent) == 1)
    }

    @Test func theLookAndTheResultsSayWhereItIs() async {
        let (_, h) = await Self.run(["on o1\ntype \"X\"\nlook", "on o2\ndone \"ok\""], at: 7)
        let told = Self.told(h)
        #expect(told.contains("cursor in e1: after"))
        #expect(told.contains("one twoX"))
    }
}
