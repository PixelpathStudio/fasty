import CoreGraphics
@testable import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// What the stage showed, newest last.
func stages(_ events: [SessionEvent]) -> [StageView?] {
    events.compactMap { if case .stage(let v) = $0 { return .some(v) } else { return nil } }
}

@Suite("Explaining on the stage", .serialized)
struct StageSessionTests {
    static let explains = """
    on o1
    spot e2 "bold"
    beat "One."
    node A "The phone"
    node B "The server"
    link A B "asks"
    beat "Two."
    done "It is two parts."
    """

    @Test("An explanation shows part by part with its lines, the answer is there meanwhile, and the task ends when it was told")
    func endToEnd() async throws {
        let c = await Conversation(scripts: [Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stageLines($0).count == 1 })
        let first = try #require(stages(c.all).compactMap { $0 }.last)
        #expect(first.shade && first.openings.count == 1)
        // The opening is on the element, the parts of the later beat are not there yet.
        #expect(first.openings[0].contains(CGPoint(x: 240, y: 272)) && !first.marks.contains { $0.id == "n:A" })
        #expect(await c.until { $0.contains(.answerReady(task: c.lastTasks()[0].id, text: "It is two parts.")) })
        #expect(c.lastTasks().first?.status == .running)
        #expect(await c.until { stageLines($0) == ["One.", "Two."] })
        #expect(await c.until { stages($0).last??.marks.contains { $0.id == "n:B" } == true })
        #expect(await c.until(.seconds(14)) { _ in c.lastTasks().first?.status == .done })
        #expect(await c.until { stages($0).last == .some(nil) })
        // It took nothing: no app, no pointer, no keyboard; and what was told is in the record.
        #expect(await c.input.actions.isEmpty)
        #expect(await c.session.tasks.items.first?.executedSteps.filter { $0.contains("told on the stage") }.count == 2)
        #expect(await c.session.tasks.items.first?.executedSteps.contains { $0.contains("One. (drawn with it: 1 mark on the screen)") } == true)
        #expect(await c.session.tasks.items.first?.executedSteps.contains { $0.contains("parts \"The phone\", \"The server\"; connections A to B") } == true)
        #expect(await c.session.stage.parts.isEmpty)
        await c.expectSettled()
    }

    @Test("A click in the dark lifts the shade at once and pauses nothing; Escape ends the explanation, and the task with it")
    func outOfTheWay() async throws {
        let c = await Conversation(scripts: [Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stages($0).last??.shade == true && stageLines($0).count == 1 })
        // In the opening nothing changes.
        c.user.touch(.mouseDown, at: CGPoint(x: 240, y: 272))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(stages(c.all).last??.shade == true)
        let from = ContinuousClock.now
        c.user.touch(.mouseDown, at: CGPoint(x: 1000, y: 700))
        c.user.simulateUser(.mouseDown)
        #expect(await c.until { stages($0).last??.shade == false })
        #expect(ContinuousClock.now - from < .milliseconds(100))
        #expect(c.lastTasks().first?.status == .running)
        // One key, on both streams, in either order: it ends the explanation and takes over nothing.
        let escape = PhysicalInputEvent(kind: .keyDown, keyCode: 53)
        c.user.touched.yield(escape)
        #expect(await c.until { stages($0).last == .some(nil) })
        c.user.physical.yield(escape)
        #expect(await c.until { stages($0).last == .some(nil) })
        #expect(await c.until { _ in c.lastTasks().first?.status == .done })
        await c.expectSettled()
    }

    @Test("A stop heard over one explanation does not keep the next one off the screen")
    func fadeEnds() async {
        let c = await Conversation(scripts: [Self.explains, Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stageLines($0).count == 1 })
        await c.session.softFreeze()
        await c.session.closeStage()
        await c.session.resumeAfterSoftStop()
        #expect(await c.until { stages($0).last == .some(nil) })
        #expect(await c.session.stageFadedAt == nil)
        await c.session.stop()
    }

    @Test("Wait holds it and go on lets it go on; go back tells the beat before again")
    func held() async throws {
        let c = await Conversation(scripts: [Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stageLines($0).count == 1 })
        await c.session.handle(.control(.halt, source: .voice))
        try? await Task.sleep(for: .milliseconds(2600))
        #expect(stageLines(c.all).count == 1 && c.lastTasks().first?.status == .running)
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { stageLines($0).count == 2 })
        await c.session.handle(.control(.back, source: .voice))
        #expect(await c.until { stageLines($0).prefix(3) == ["One.", "Two.", "One."] })
        await c.session.handle(.control(.stop, source: .voice))
        #expect(await c.until { stages($0).last == .some(nil) })
        await c.session.stop()
    }

    @Test("After a wait the task does nothing more in an app until it may go on")
    func heldSteps() async throws {
        let c = await Conversation(scripts: ["on o1\nspot e2\nbeat \"One.\"\nwait ~700\nclick e2\ndone \"ok\""])
        await c.session.submit("Explain it and press it", source: .typed)
        #expect(await c.until { stageLines($0).count == 1 })
        await c.session.handle(.control(.halt, source: .voice))
        try? await Task.sleep(for: .milliseconds(1500))
        #expect(clicks(on: 2, in: await c.input.actions) == 0 && c.lastTasks().first?.status == .running)
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { _ in c.lastTasks().first?.status == .done })
        #expect(clicks(on: 2, in: await c.input.actions) == 1)
    }

    @Test("The owner goes to another app: the drawing goes; an app a task brings up leaves it")
    func anotherApp() async throws {
        let c = await Conversation(scripts: [Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stages($0).last??.shade == true })
        await c.session.inside { $0.stageFront = 4242 }
        await c.session.stageFrontChanged(to: 777)
        #expect(await c.session.explanationNow != nil)
        c.user.touch(.keyDown, key: 48)
        try? await Task.sleep(for: .milliseconds(60))
        await c.session.stageFrontChanged(to: 777)
        #expect(await c.session.explanationNow != nil)
        await c.session.stageFrontChanged(to: 4242)
        #expect(await c.until { stages($0).last == .some(nil) })
        await c.session.stop()
    }

    @Test("A question while it is explained is answered on the same stage by the same task")
    func aQuestion() async throws {
        let c = await Conversation(scripts: [Self.explains, "on o2\nnode C \"A copy near you\"\nlink C A\nbeat \"Three.\"\ndone \"Because a copy is near.\""])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stageLines($0).count == 2 })
        let id = try #require(c.lastTasks().first?.id)
        await c.session.inside { s in
            s.runs[id]?.pendingAmendments = [Amendment(text: "why is it so quick", authority: .strong)]
        }
        #expect(await c.until { stageLines($0).last == "Three." })
        #expect(await c.until { stages($0).last??.marks.contains { $0.id == "n:C" } == true })
        #expect(stages(c.all).last??.marks.contains { $0.id == "n:A" } == true)
        let told = c.model.allRequests.last.map { "\($0)" } ?? ""
        #expect(told.contains("the last line said was"))
        #expect(await c.until(.seconds(14)) { answers($0).last == "Because a copy is near." })
        #expect(await c.session.tasks.items.count == 1)
        await c.expectSettled()
    }

    @Test("A mark follows its element, and is gone while the element is")
    func follows() async throws {
        let c = await Conversation(scripts: [Self.explains])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { stages($0).last??.openings.count == 1 })
        c.ax.liveFrames[ElementID(2)] = CGRect(x: 200, y: 460, width: 80, height: 24)
        #expect(await c.until { stages($0).last??.openings.first?.contains(CGPoint(x: 240, y: 472)) == true })
        c.ax.liveFrames[ElementID(2)] = .zero
        #expect(await c.until { stages($0).last??.openings.isEmpty == true && stages($0).last??.shade == false })
        await c.session.stop()
    }

    @Test("A part that is not there is said with the way to make it; nothing after it runs")
    func unknownPart() async {
        let c = await Conversation(scripts: ["on o1\nnode A \"x\"\nlink A B\nbeat \"No.\"\nlook", "on o2\ndone \"ok\""])
        await c.session.submit("Explain how it works", source: .typed)
        #expect(await c.until { !answers($0).isEmpty })
        let out = TaskWindowsTests.outputs(c.model)
        #expect(out.contains("there is no part named B on the stage"))
        #expect(stageLines(c.all).isEmpty)
        await c.session.stop()
    }
}

extension TaskWindowsTests {
    static func outputs(_ m: ScriptedModel) -> String {
        m.allRequests.flatMap { $0 }.compactMap { if case .toolOutput(_, let t, _) = $0 { t } else { nil } }.joined(separator: "\n")
    }
}

@Suite("The faults of the 26 December session", .serialized)
struct DecemberFaultTests {
    let a = UUID(), b = UUID(), d = UUID()

    @Test("A: two tasks in one app each have a window of their own, and each sees only its own")
    func ownWindows() {
        var l = Leases()
        #expect(l.claim(20, for: a) == .yours)
        l.share(20, with: b, window: 2, first: [1], present: [1])
        #expect(l.claim(20, for: b) == .yours && l.claim(20, for: a) == .yours)
        #expect(l.ownWindows(of: a)[20] == [1] && l.ownWindows(of: b)[20] == [2])
        #expect(l.othersWindows(than: a).contains(2) && !l.othersWindows(than: a).contains(1))
        // One leaves: the app is whole the other's again.
        l.leave(a)
        #expect(!l.othersWindows(than: b).contains(2))
    }

    @Test("A: a window is the task's whose step opened it; one no step opened is nobody's, and one being made waits")
    func newWindows() {
        func w(_ n: Int) -> WindowInfo { WindowInfo(number: n, pid: 20, ownerName: "B", bundleID: "b", title: "", bounds: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 0) }
        func scene(_ n: [Int]) -> Scene { Scene(windows: n.map(w), displays: [], frontmostPID: 20, frontmostBundleID: "b", frontmostName: "B", displayGeneration: 0, spaceGeneration: 0) }
        let now = MonoInstant.now
        var l = Leases()
        _ = l.claim(20, for: a)
        l.share(20, with: b, window: 2, first: [1, 4], present: [1, 4])
        #expect(l.ownWindows(of: a)[20] == [1, 4])
        l.making = 20
        l.note(scene([1, 2, 4, 5]), acted: [a: now], now: now)
        #expect(!l.ownWindows(of: a)[20]!.contains(5))
        l.making = nil
        l.note(scene([1, 2, 4, 5]), acted: [a: now, b: now.advanced(by: .seconds(-2))], now: now)
        #expect(l.ownWindows(of: a)[20] == [1, 4, 5])
        l.note(scene([1, 2, 4, 5, 6]), acted: [a: now.advanced(by: .seconds(-60))], now: now)
        #expect(l.ownWindows(of: a)[20] == [1, 4, 5] && l.ownWindows(of: b)[20] == [2])
        // Its work done, only the app it points at stays its own.
        l.releaseApps(of: a, keeping: [])
        #expect(l.apps(of: a).isEmpty && l.apps(of: b) == [20])
    }

    @Test("C: words that widened a task and left it take their cards with them")
    func cards() {
        var t = TaskItem(id: a, number: 1, text: "write it", authority: .strong, source: .voice, createdAt: Date())
        t.begins(with: "write it", piece: UtteranceID(1), authority: .strong)
        t.continueTurn("and send it", piece: UtteranceID(2), whole: "write it and send it", authority: .strong)
        t.widened(by: UtteranceID(2))
        #expect(t.forceCards)
        _ = t.takeBack(piece: UtteranceID(2))
        #expect(!t.forceCards)
    }

    @Test("Words that left a task are in its record as no part of it, however they came to it")
    func leftWords() {
        var t = TaskItem(id: a, number: 1, text: "write it", authority: .strong, source: .voice, createdAt: Date())
        t.begins(with: "write it", piece: UtteranceID(1), authority: .strong)
        t.continueTurn("find the news", piece: UtteranceID(2), whole: "write it find the news", authority: .strong)
        t.amendments.append(Amendment(text: "in blue", authority: .strong, piece: UtteranceID(3)))
        #expect(t.leftWords == nil)
        _ = t.takeBack(piece: UtteranceID(2))
        _ = t.takeBack(piece: UtteranceID(3))
        #expect(t.leftWords == ["find the news", "in blue"])
        #expect(t.fullText == "write it")
    }

    @Test("Next ends the time of what shows, and the one after it comes")
    func next() {
        var s = Stage()
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        s.close("One two three four five six.", task: a, display: screen, usable: screen)
        s.close("Two.", task: a, display: screen, usable: screen)
        #expect(s.advance(0.1, writing: { _ in false }) != nil)
        s.held = true
        s.next()
        #expect(!s.held)
        _ = s.advance(0.1, writing: { _ in false })
        #expect(s.advance(0.1, writing: { _ in false }) == "Two.")
    }

    @Test("The check of the result reads every line that was told, and none that was taken back")
    func toldLines() {
        var t = TaskItem(id: a, number: 1, text: "explain it", authority: .strong, source: .voice, createdAt: Date())
        t.didStep(TaskItem.told("First.") + " (drawn with it: 1 mark on the screen)")
        for n in 1...20 { t.didStep("step \(n)") }
        t.didStep(TaskItem.told("Last."))
        #expect(t.stepsToCheck(16).count == 17 && t.stepsToCheck(16).first?.contains("First.") == true)
        t.untold("Last.")
        t.untold("First.")
        #expect(t.executedSteps.count == 20 && !t.executedSteps.contains { $0.contains("stage") })
    }

    @Test("A strip an app draws at the level of its windows is no window of the app")
    func strips() {
        let page = WindowInfo(number: 1, pid: 20, ownerName: "Browser", bundleID: nil, title: "Page", bounds: CGRect(x: 0, y: 33, width: 756, height: 949), layer: 0)
        let link = WindowInfo(number: 2, pid: 20, ownerName: "Browser", bundleID: nil, title: nil, bounds: CGRect(x: 1, y: 960, width: 252, height: 22), layer: 0)
        #expect(Scene(windows: [link, page], displays: [], frontmostPID: 20, frontmostBundleID: nil, frontmostName: nil, displayGeneration: 0, spaceGeneration: 0).windows(of: 20).map(\.number) == [1])
    }

    @Test("A task that has the hands knows when another waits for them")
    func waiting() {
        var l = Leases()
        _ = l.acquiring(.task(a))
        #expect(!l.othersWait(than: a))
        l.queue(b)
        #expect(l.othersWait(than: a) && !l.othersWait(than: b))
    }

    @Test("B: tasks that wait for an app get it in the order they first asked")
    func inOrder() {
        var l = Leases()
        let t = MonoInstant.now
        _ = l.claim(20, for: a, now: t)
        #expect(l.claim(20, for: b, now: t.advanced(by: .seconds(1))) == .wait(a))
        #expect(l.claim(20, for: d, now: t.advanced(by: .seconds(2))) == .wait(a))
        l.leave(a)
        #expect(l.claim(20, for: d, now: t.advanced(by: .seconds(3))) != .yours)
        #expect(l.claim(20, for: b, now: t.advanced(by: .seconds(4))) == .yours)
    }

    @Test("C: unsure words weaken a task only while they are in it, and sure words make it sure")
    func rights() {
        var t = TaskItem(id: a, number: 1, text: "explain the page", authority: .strong, source: .voice, createdAt: Date())
        t.begins(with: "explain the page", piece: UtteranceID(1), authority: .strong)
        #expect(t.rights == .strong)
        t.continueTurn("and send it to them", piece: UtteranceID(2), whole: "explain the page and send it to them", authority: .weak)
        #expect(t.rights == .weak)
        _ = t.takeBack(piece: UtteranceID(2))
        #expect(t.rights == .strong)
    }

    @Test("E: a step that can take text out makes the record of typed text unsure")
    func typedRecord() {
        #expect(Session.mayRemoveText(.key([KeyChord(modifiers: [.command], key: "z")])))
        #expect(Session.mayRemoveText(.key([KeyChord(modifiers: [.command], key: "x")])))
        #expect(Session.mayRemoveText(.set(ElementID(1), "x")))
        #expect(!Session.mayRemoveText(.key([KeyChord(modifiers: [.command], key: "c")])))
        #expect(!Session.mayRemoveText(.type("x")))
    }
}
