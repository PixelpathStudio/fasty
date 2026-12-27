import Foundation
import Testing
@testable import FastyCore

/// Speech goes through the Gate into the session, and the task really runs (a key is pressed),
/// for every way of talking to Fasty.
@Suite("Every way of talking runs the task")
struct EveryWayOfTalkingTests {
    static let script = "on o1\nkey cmd+s\ndone \"saved\""

    /// Decide, hand the directive to the session, and wait for the task to finish.
    func run(_ u: Utterance, _ g: Gate, _ ctx: GateContext) async -> (ran: Bool, rule: String) {
        let c = await Conversation(scripts: [Self.script])
        let d = await g.decide(u, context: ctx)
        guard case .directive(let dir) = d.outcome(for: u) else { return (false, d.rule) }
        await c.session.handle(dir)
        let done = await c.until { answers($0) == ["saved"] }
        let pressed = await c.input.actions.contains { if case .key = $0 { return true } else { return false } }
        return (done && pressed, d.rule)
    }

    /// Hands-free in your own voice.
    func mine() -> GateContext { GateContext(mode: .open, speaker: .me) }

    @Test func typed() async {
        let r = await run(Utterance(text: "save this file", source: .typed), Gate(), GateContext(mode: .pushToTalk))
        #expect(r.ran, "\(r.rule)")
    }

    @Test func holdToTalk() async {
        let r = await run(Utterance(text: "save this file", source: .pushToTalk), Gate(), GateContext(mode: .pushToTalk))
        #expect(r.ran, "\(r.rule)")
    }

    @Test func sayingTheNameChangesNothing() async {
        let r = await run(Utterance(text: "Fasty, save this file", source: .handsFree), Gate(classifier: ModelSays(.yes)), mine())
        #expect(r.ran, "\(r.rule)")
    }

    @Test func justTalkWithAModel() async {
        let r = await run(Utterance(text: "save this file please", source: .handsFree), Gate(classifier: ModelSays(.yes)), GateContext(mode: .open))
        #expect(r.ran, "\(r.rule)")
    }

    @Test func justTalkInTheEngagedWindow() async {
        let g = Gate()
        await g.noteAddressed()
        let r = await run(Utterance(text: "save this file please", source: .handsFree), g, mine())
        #expect(r.ran, "\(r.rule)")
    }

    @Test("No model reachable: hands-free speech without the name makes no task")
    func withoutAModelNothingRuns() async {
        let r = await run(Utterance(text: "save this file please", source: .handsFree), Gate(), mine())
        #expect(!r.ran)
        #expect(r.rule == "no model")
    }
}

@Suite("Saved task list and new speech")
struct SavedListTests {
    @Test("A request after a relaunch is not taken for a repeat of an old task at the same audio second")
    func oldAudioTimesAreForgotten() throws {
        var list = TaskList()
        var old = TaskRequest(text: "open the notes", authority: .weak, source: .voice)
        old.audioStart = 12.7
        old.audioEnd = 13.9
        guard case .added(let id) = list.add(old) else { Issue.record("not added"); return }
        list.update(id) { $0.status = .done }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-tasks-\(UUID().uuidString).json")
        try JSONEncoder().encode(list).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var loaded = try #require(TaskList.load(from: url))
        var new = TaskRequest(text: "open the browser and open YouTube", authority: .weak, source: .voice)
        new.audioStart = 12.0
        new.audioEnd = 15.0
        if case .added = loaded.add(new) {} else { Issue.record("a new request was merged into an old task") }
    }
}
