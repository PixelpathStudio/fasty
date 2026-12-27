import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

/// The Fixture (4242) in front, Notes (5151) side by side once opened; the app brought forward
/// or opened in front becomes the front one.
final class TwoWindowScene: SceneSource, @unchecked Sendable {
    static let fixture = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: "dev.fasty.Fixture", title: "Fixture",
                                    bounds: CGRect(x: 100, y: 100, width: 600, height: 600), layer: 0)
    static let notes = WindowInfo(number: 9, pid: 5151, ownerName: "Notes", bundleID: "com.apple.Notes", title: "Notes",
                                  bounds: CGRect(x: 720, y: 120, width: 600, height: 600), layer: 0)
    let front = Mutex<pid_t>(4242)
    let notesOpen = Mutex(false)
    func scene() async -> Scene {
        let f = front.withLock { $0 }
        var windows = [Self.fixture] + (notesOpen.withLock { $0 } ? [Self.notes] : [])
        windows.sort { a, _ in a.pid == f }
        return Scene(windows: windows, displays: [DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)],
                     frontmostPID: f, frontmostBundleID: windows.first?.bundleID, frontmostName: windows.first?.ownerName,
                     displayGeneration: 0, spaceGeneration: 0)
    }
    func events() -> AsyncStream<SceneEvent> { AsyncStream { _ in } }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { await scene().windows.first { $0.bounds.contains(point) } }
    func frontWindowIsFullScreen() async -> Bool { false }
}

/// One task, several windows (VISIBLE_MULTITASK_PLAN 4): the look covers every window the task
/// opened or acted in, and steps through accessibility act in them where they are.
@Suite("One task, several windows", .serialized)
struct TaskWindowsTests {
    static func setUp(_ scripts: [String]) async -> (Harness, TwoWindowScene) {
        let scene = TwoWindowScene()
        let h = await Harness(scripts: scripts, scene: scene, configure: { $0.confirmations = .never })
        await h.input.setRunning("Notes", 5151)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.front.withLock { $0 = pid }
            case .open(.app, "Notes", let activate):
                scene.notesOpen.withLock { $0 = true }
                if activate { scene.front.withLock { $0 = 5151 } }
            default: break
            }
        }
        return (h, scene)
    }

    static func output(_ h: Harness, request i: Int) -> String {
        let r = h.model.allRequests
        guard i < r.count else { return "" }
        return r[i].compactMap { if case .toolOutput(_, let t, _) = $0 { t } else { nil } }.joined(separator: "\n")
    }

    @Test("Accessibility steps act in a second window of the task without bringing it forward")
    func actsInTheSecondWindowWhereItIs() async {
        let (h, scene) = await Self.setUp([
            "on o1\nclick e2\nopen app \"Notes\"\nlook",
            "on o2\nset e1 \"Ada\"\nclick e2\ndone \"done\"",
        ])
        let events = await h.run("Make it bold and start a note")
        #expect(answers(events) == ["done"])
        // The look after the open is at Notes, with the Fixture as a window of the task.
        let second = Self.output(h, request: 1)
        #expect(second.contains(#"target="Notes""#))
        #expect(second.contains(#"window of this task "Fixture""#))
        let inPlace = await h.input.inPlace
        #expect(inPlace.contains { $0.pid == 4242 && { if case .setValue(ElementID(1), "Ada") = $0.action { true } else { false } }($0) })
        #expect(inPlace.contains { $0.pid == 4242 && { if case .click(.element(ElementID(2), _), _, _) = $0.action { true } else { false } }($0) })
        // Notes stayed in front: nothing brought the Fixture forward.
        #expect(scene.front.withLock { $0 } == 5151)
        #expect(!(await h.input.activations).contains(4242))
    }

    @Test("A control that needs the pointer brings its window forward for that step; typing then goes there")
    func typingBringsItsWindowForward() async {
        let (h, scene) = await Self.setUp([
            "on o1\nclick e2\nopen app \"Notes\"\nlook",
            "on o2\nclick e1\ntype \"Ada\"\ndone \"typed\"",
            // The fake field never changes, so the typing check sends it back once.
            "on o3\ndone \"typed\"",
        ])
        await h.input.setElementClicksNeedPointer()
        let events = await h.run("Fill in the name and start a note")
        #expect(answers(events) == ["typed"])
        #expect((await h.input.activations).contains(4242), "the Fixture's window was not brought forward for the click")
        #expect(scene.front.withLock { $0 } == 4242)
        let acts = await h.input.actions
        #expect(acts.contains { a in if case .type("Ada", _) = a { true } else { false } })
    }

    @Test("A window the task never acted in is not one of its windows")
    func onlyTheTasksOwnWindows() async {
        let (h, _) = await Self.setUp(["on o1\nopen app \"Notes\"\nlook", "on o2\ndone \"looked\""])
        let events = await h.run("Open Notes")
        #expect(answers(events) == ["looked"])
        #expect(!Self.output(h, request: 1).contains("window of this task"))
    }
}
