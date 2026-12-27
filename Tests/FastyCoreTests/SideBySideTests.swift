import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

/// The Fixture app (pid 4242) behind the app the user works in (pid 999), as on 21 Dec when the
/// task's app was covered while the user went on typing elsewhere. `fullScreen`: Notes is in
/// macOS full screen (a full-screen front window withholds the hands: X3).
final class TwoAppScene: SceneSource, @unchecked Sendable {
    let fixture: WindowInfo
    let mine: WindowInfo
    let front = Mutex<pid_t>(999)
    /// Notes fills the display (a full-screen window).
    let fullScreen: Mutex<Bool>
    let broadcaster = Broadcaster<SceneEvent>()
    init(frontBundle: String = "com.apple.Notes", targetBundle: String = "dev.fasty.Fixture", fullScreen: Bool = false) {
        fixture = WindowInfo(number: 7, pid: 4242, ownerName: "Fixture", bundleID: targetBundle, title: "Fixture",
                             bounds: CGRect(x: 100, y: 100, width: 800, height: 600), layer: 0)
        mine = WindowInfo(number: 9, pid: 999, ownerName: "Notes", bundleID: frontBundle, title: "Notes",
                          bounds: CGRect(x: 0, y: 25, width: 1440, height: 875), layer: 0)
        self.fullScreen = Mutex(fullScreen)
    }
    func scene() async -> Scene {
        let f = front.withLock { $0 }
        var mine = mine
        let full = fullScreen.withLock { $0 }
        if full { mine.bounds = CGRect(x: 0, y: 0, width: 1440, height: 900) }
        let windows = f == 999 ? [mine, fixture] : [fixture, mine]
        var scene = Scene(windows: windows, displays: [DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)],
                     frontmostPID: f, frontmostBundleID: f == 999 ? mine.bundleID : fixture.bundleID, frontmostName: f == 999 ? "Notes" : "Fixture",
                     displayGeneration: 0, spaceGeneration: 0)
        return scene
    }
    func frontWindowIsFullScreen() async -> Bool { fullScreen.withLock { $0 } && front.withLock { $0 } == 999 }
    func events() -> AsyncStream<SceneEvent> { broadcaster.stream() }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { front.withLock { $0 } == 999 ? mine : fixture }
    func switchTo(_ pid: pid_t) {
        front.withLock { $0 = pid }
        broadcaster.yield(SceneEvent(kind: .appActivated, pid: pid))
    }
}

extension Harness {
    /// A task the user asked for while in the Fixture app, run after they moved to Notes.
    /// Waits until the session has heard a key or click of yours (`simulateUser`): a request
    /// made "while you type" is made after this, not after a guessed time.
    func heardYou(within: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + within
        while await session.lastPhysicalInput == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func runFromFixture(_ text: String, timeout: Duration = .seconds(10)) async -> [SessionEvent] {
        let events = session.events
        let collector = Task { () -> [SessionEvent] in
            var out: [SessionEvent] = []
            var busy = false
            for await e in events {
                out.append(e)
                if case .state(let s, _) = e {
                    if s.isBusy { busy = true }
                    if busy && (s == .idle || s == .degraded) { break }
                }
            }
            return out
        }
        await session.handle(.task(TaskRequest(text: text, snapshot: ContextSnapshot(pid: 4242, app: "Fixture"))))
        let timer = Task { try? await Task.sleep(for: timeout); collector.cancel() }
        let out = await collector.value
        timer.cancel()
        return out
    }
}

/// Your Terminal (999) fills the display behind; the task was asked for in the Fixture (4242, in
/// front); Notes (5151) shows a window once opened (in front if opened in front).
final class SideScene: SceneSource, @unchecked Sendable {
    static let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
    let frames = Mutex<[pid_t: CGRect]>([
        999: CGRect(x: 0, y: 25, width: 1440, height: 875),
        4242: CGRect(x: 100, y: 100, width: 600, height: 600),
    ])
    /// Front first.
    let order = Mutex<[pid_t]>([4242, 999])
    let broadcaster = Broadcaster<SceneEvent>()
    static let names: [pid_t: (String, String, Int)] = [999: ("Terminal", "com.apple.Terminal", 3), 4242: ("Fixture", "dev.fasty.Fixture", 7),
                                                       5151: ("Notes", "com.apple.Notes", 9)]

    func openNotes(front: Bool) {
        frames.withLock { $0[5151] = CGRect(x: 720, y: 120, width: 600, height: 600) }
        order.withLock { o in
            o.removeAll { $0 == 5151 }
            o.insert(5151, at: front ? 0 : 1)
        }
    }
    func switchTo(_ pid: pid_t) {
        order.withLock { o in
            o.removeAll { $0 == pid }
            o.insert(pid, at: 0)
        }
        broadcaster.yield(SceneEvent(kind: .appActivated, pid: pid))
    }
    var front: pid_t { order.withLock { $0[0] } }

    func scene() async -> Scene {
        let f = frames.withLock { $0 }
        let windows = order.withLock { $0 }.compactMap { pid -> WindowInfo? in
            guard let b = f[pid], let n = Self.names[pid] else { return nil }
            return WindowInfo(number: n.2, pid: pid, ownerName: n.0, bundleID: n.1, title: n.0, bounds: b, layer: 0)
        }
        return Scene(windows: windows, displays: [Self.display], frontmostPID: front, frontmostBundleID: windows.first?.bundleID,
                     frontmostName: windows.first?.ownerName, displayGeneration: 0, spaceGeneration: 0)
    }
    func events() -> AsyncStream<SceneEvent> { broadcaster.stream() }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { await scene().windows.first { $0.bounds.contains(point) } }
    func frontWindowIsFullScreen() async -> Bool { false }
}

/// Everything in front, side by side, one Fasty cursor per window (VISIBLE_MULTITASK_PLAN 9).
@Suite("Side by side: every window a task works in is on screen", .serialized)
struct SideBySideTests {
    static func setUp(_ scripts: [String], configure: @escaping @Sendable (inout SessionConfig) -> Void = { $0.confirmations = .never }) async -> (Harness, SideScene) {
        let scene = SideScene()
        let h = await Harness(scripts: scripts, scene: scene, configure: configure)
        await h.input.setLaunches("Notes", 5151)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, let name, let activate) where name.lowercased() == "notes": scene.openNotes(front: activate)
            default: break
            }
        }
        return (h, scene)
    }

    @Test("Layout: one window keeps its frame, two take halves, three or four a grid, never more than four")
    func layout() {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(WindowLayout.frames(count: 1, in: area).isEmpty)
        #expect(WindowLayout.frames(count: 2, in: area) == [CGRect(x: 0, y: 0, width: 720, height: 900), CGRect(x: 720, y: 0, width: 720, height: 900)])
        let three = WindowLayout.frames(count: 3, in: area)
        #expect(three == [CGRect(x: 0, y: 0, width: 720, height: 450), CGRect(x: 720, y: 0, width: 720, height: 450), CGRect(x: 0, y: 450, width: 720, height: 450)])
        #expect(WindowLayout.frames(count: 4, in: area).count == 4)
        #expect(WindowLayout.frames(count: 6, in: area).count == 4)
        // A second display to the left: the frames stay on it.
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(WindowLayout.frames(count: 2, in: left).allSatisfy { left.contains($0) })
        #expect(WindowLayout.sits(CGRect(x: 2, y: 1, width: 710, height: 890), at: CGRect(x: 0, y: 0, width: 720, height: 900)))
    }

    @Test("One task alone moves no window, however many apps it works in: the arrangement is the user's")
    func oneTaskMovesNoWindow() async {
        let (h, _) = await Self.setUp(["on o1\nclick e2\nopen app \"Notes\"\nlook", "on o2\ndone \"ok\""])
        let events = await h.run("Make it bold and start a note")
        #expect(answers(events) == ["ok"])
        #expect(await h.input.placed.isEmpty, "a task working alone moved a window")
    }

    @Test("A task in one window leaves it where it is")
    func oneWindowKeepsItsFrame() async {
        let (h, _) = await Self.setUp(["on o1\nclick e2\ndone \"bold\""])
        let events = await h.run("Make it bold")
        #expect(answers(events) == ["bold"])
        #expect(await h.input.placed.isEmpty)
    }

    @Test("Each window has its own cursor: a step in a window side by side acts there, a step in the window in front acts there")
    func aCursorPerWindow() async {
        let (h, scene) = await Self.setUp([
            "on o1\nclick e2\nopen app \"Notes\"\nlook",
            "on o2\nclick e51\nset e1 \"Ada\"\ndone \"ok\"",
        ])
        let events = await h.run("Make it bold, start a note and fill in the name")
        #expect(answers(events) == ["ok"])
        let windows = events.compactMap { e -> Int?? in if case .willAct(_, _, let w) = e { .some(w) } else { nil } }
        #expect(windows.contains(7) && windows.contains(9), "cursors for the Fixture (7) and Notes (9): \(windows)")
        // The Fixture's field is set where it is, beside Notes, without coming forward.
        let inPlace = await h.input.inPlace
        #expect(inPlace.contains { $0.pid == 4242 && { if case .setValue(ElementID(1), "Ada") = $0.action { true } else { false } }($0) })
        #expect(scene.front == 5151)
    }

    @Test("Typing goes to its window only once that window is in front")
    func typingBringsItsWindowForward() async {
        let scene = TwoAppScene()
        let h = await Harness(scripts: ["on o1\nclick e1\n" + #"type "hello""# + "\ndone \"typed\""], scene: scene)
        let order = Mutex<[String]>([])
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid):
                scene.switchTo(pid)
                order.withLock { $0.append("front \(pid)") }
            case .type: order.withLock { $0.append("type in \(scene.front.withLock { $0 })") }
            default: break
            }
        }
        _ = await h.runFromFixture("type hello into the name")
        #expect(order.withLock { $0 } == ["front 4242", "type in 4242"])
        #expect(await h.input.inPlace.isEmpty)
    }

    @Test("Your key in the task's window is a takeover: the task pauses and gives way")
    func yourInputInItsWindowIsATakeover() async {
        let scene = TwoAppScene()
        scene.switchTo(4242)
        let h = await Harness(scripts: ["on o1\nwait ~1500\nclick e2\ndone \"ok\""], scene: scene)
        let run = Task { await h.runFromFixture("make it bold", timeout: .seconds(8)) }
        try? await Task.sleep(for: .milliseconds(300))
        h.user.simulateUser()
        let events = await run.value
        #expect(events.contains { if case .state(.paused, _) = $0 { true } else { false } })
    }

    @Test("Your typing in your own app is no takeover: the task's step waits for you, then its window comes forward")
    func yourTypingElsewhereWaits() async {
        let scene = TwoAppScene()
        // He types in his own app, not where the step is going: the task's window beside it is
        // as the look saw it. The step waits for him, its window comes forward, the harness
        // resolves the target again there, and the click lands with no second model turn. (A
        // step that meets his typing in its own window goes back for a second look: R1 in
        // NinthVerificationFixesTests.)
        let h = await Harness(scripts: ["on o1\nwait ~600\nclick e2\ndone \"ok\""], scene: scene)
        await h.input.setOnActivate { scene.switchTo($0) }
        let lastKey = Mutex(ContinuousClock.now)
        let said = Mutex(false)
        let watch = Task {
            for _ in 0..<80 {
                if await h.session.taskSummaries.contains(where: { $0.step == Session.waitingTyping }) { said.withLock { $0 = true }; return }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        let clickedAt = Mutex<ContinuousClock.Instant?>(nil)
        await h.input.setOnPerform { a in if case .click = a { clickedAt.withLock { $0 = .now } } }
        let typing = Task {
            for _ in 0..<12 {
                lastKey.withLock { $0 = .now }
                h.user.simulateUser()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await h.heardYou()
        let events = await h.runFromFixture("make it bold", timeout: .seconds(10))
        typing.cancel()
        #expect(!events.contains { if case .state(.paused, _) = $0 { true } else { false } })
        let gap = clickedAt.withLock { $0 }.map { lastKey.withLock { $0 }.duration(to: $0) }
        #expect(gap.map { $0 >= .seconds(Leases.userRecency) } == true, "clicked \(gap as Any) after your last key")
        #expect(await h.input.activations == [4242])
        // The row said why it waited, and the click was posted once.
        await watch.value
        #expect(said.withLock { $0 }, "the row never said \(Session.waitingTyping)")
        #expect(h.model.allRequests.count == 1)
        #expect(answers(events) == ["ok"])
        #expect(await h.input.actions.filter { if case .click = $0 { true } else { false } }.count == 1)
    }

    @Test("Freshness: a plan goes stale when the app in front changes or you act in the task's windows, not because its target is beside the front one")
    func freshness() {
        let gate = FreshnessGate()
        let b = FreshnessFingerprint(physicalInputCount: 5, displayGeneration: 1, spaceGeneration: 1, targetPID: 4242, targetWindowNumber: 7,
                                     capturedAt: .now, frontPID: 5151)
        let same = LiveState(physicalInputCount: 5, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 5151, targetWindowNumber: 7)
        #expect(gate.check(baseline: b, live: same) == nil)
        let switched = LiveState(physicalInputCount: 5, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 999, targetWindowNumber: 7)
        #expect(gate.check(baseline: b, live: switched) != nil)
        let typed = LiveState(physicalInputCount: 6, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 5151, targetWindowNumber: 7)
        #expect(gate.check(baseline: b, live: typed) != nil)
        // Your typing in your own app, in front at the look and still: the task's windows beside
        // it are as they were.
        let yours = FreshnessFingerprint(physicalInputCount: 5, displayGeneration: 1, spaceGeneration: 1, targetPID: 4242, targetWindowNumber: 7,
                                         capturedAt: .now, frontPID: 999)
        let typedInYours = LiveState(physicalInputCount: 9, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 999, targetWindowNumber: 7, frontIsTasks: false)
        #expect(gate.check(baseline: yours, live: typedInYours) == nil)
        // You clicked into the task's window: it came to the front, so the plan is stale.
        let clickedIn = LiveState(physicalInputCount: 9, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 4242, targetWindowNumber: 7)
        #expect(gate.check(baseline: yours, live: clickedIn) != nil)
        // An app Fasty just opened comes to the front a moment after its window: no other app.
        let cameUp = LiveState(physicalInputCount: 5, displayGeneration: 1, spaceGeneration: 1, frontmostPID: 4242, targetWindowNumber: 7)
        #expect(gate.check(baseline: yours, live: cameUp) == nil)
    }

}
