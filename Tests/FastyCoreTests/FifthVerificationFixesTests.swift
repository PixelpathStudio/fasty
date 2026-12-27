import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_5.md: the fifth verifier's problems: an open's app is the one the
// system reports. Under VISIBLE_MULTITASK_PLAN 9 an open comes to the front, so it waits for you.

/// You work in Terminal (pid 999, in front); the task was asked for in the Fixture (4242). Apps
/// the task opens show a window once opened: Notes (600), Preview (700), Safari (777, the
/// default browser), unless already running.
final class OpenBehindScene: SceneSource, @unchecked Sendable {
    struct App { var pid: pid_t; var name: String; var bundle: String }
    static let terminal = App(pid: 999, name: "Terminal", bundle: "com.apple.Terminal")
    static let fixture = App(pid: 4242, name: "Fixture", bundle: "dev.fasty.Fixture")
    static let notes = App(pid: 600, name: "Notes", bundle: "com.apple.Notes")
    static let preview = App(pid: 700, name: "Preview", bundle: "com.apple.Preview")
    static let safari = App(pid: 777, name: "Safari", bundle: "com.apple.Safari")

    let front = Mutex<pid_t>(999)
    let fullScreen = Mutex(false)
    /// Apps with a window, topmost first after the front one.
    let open: Mutex<[App]>
    let broadcaster = Broadcaster<SceneEvent>()

    init(browserRunning: Bool = true) {
        open = Mutex([Self.terminal, Self.fixture] + (browserRunning ? [Self.safari] : []))
    }

    func launch(_ app: App) { open.withLock { if !$0.contains(where: { $0.pid == app.pid }) { $0.append(app) } } }

    func scene() async -> Scene {
        let f = front.withLock { $0 }
        // A window keeps its place whichever app is in front, as a real one does.
        let places = Dictionary(uniqueKeysWithValues: open.withLock { $0 }.enumerated().map { ($1.pid, $0) })
        let apps = open.withLock { $0 }.sorted { a, _ in a.pid == f }
        let windows = apps.map { a in
            WindowInfo(number: Int(a.pid), pid: a.pid, ownerName: a.name, bundleID: a.bundle, title: a.name,
                       bounds: a.pid == 999 ? CGRect(x: 0, y: 25, width: 1440, height: 875) : CGRect(x: 100 + CGFloat(places[a.pid] ?? 0) * 10, y: 100, width: 800, height: 600), layer: 0)
        }
        let fa = apps.first { $0.pid == f }
        return Scene(windows: windows, displays: [DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)],
                     frontmostPID: f, frontmostBundleID: fa?.bundle, frontmostName: fa?.name, displayGeneration: 0, spaceGeneration: 0)
    }
    /// Apps whose own window is full screen once in front.
    let fullScreenApps = Mutex<Set<pid_t>>([])
    func frontWindowIsFullScreen() async -> Bool {
        let f = front.withLock { $0 }
        return (fullScreen.withLock { $0 } && f == 999) || fullScreenApps.withLock { $0.contains(f) }
    }
    func events() -> AsyncStream<SceneEvent> { broadcaster.stream() }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { await scene().windows.first }
    func switchTo(_ pid: pid_t) {
        front.withLock { $0 = pid }
        broadcaster.yield(SceneEvent(kind: .appActivated, pid: pid))
    }
}

@Suite("Fifth verification fixes: the app an open went to is the task's app", .serialized)
struct FifthOpenTests {
    struct Setup {
        let h: Harness
        let scene: OpenBehindScene
    }

    /// Your window is full screen (the hands are withheld) for 500 ms: the open waits, then
    /// comes to the front.
    func setup(_ script: [String], browserRunning: Bool = true) async -> Setup {
        let scene = OpenBehindScene(browserRunning: browserRunning)
        scene.fullScreen.withLock { $0 = true }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            scene.fullScreen.withLock { $0 = false }
        }
        let h = await Harness(scripts: script, scene: scene, configure: { $0.confirmations = .never })
        if browserRunning { await h.input.setRunning("browser", 777) }
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.file, let v, _) where v.hasSuffix(".pdf"): scene.launch(OpenBehindScene.preview)
            case .open(.url, _, _): scene.launch(OpenBehindScene.safari)
            case .open(.app, "Notes", _): scene.launch(OpenBehindScene.notes)
            default: break
            }
        }
        return Setup(h: h, scene: scene)
    }

    func target(of request: [InputEntry]?) -> String? {
        let text = "\(request ?? [])"
        guard let r = text.range(of: "target=\\\"") else { return nil }
        return String(text[r.upperBound...].prefix { $0 != "\\" })
    }

    @Test("Problem 1: \"open q3.pdf\" from full screen: it waits for you, and Preview is the task's app, not the browser, not your window")
    func aFileOpensInItsOwnApp() async {
        let s = await setup(["on o1\n" + #"open file "~/Documents/q3.pdf""#, "on o2\n" + #"done "ok""#])
        await s.h.input.setOpensIn("~/Documents/q3.pdf", 700)
        _ = await s.h.runFromFixture("open q3.pdf", timeout: .seconds(6))
        #expect(await s.h.input.actions.contains(.open(.file, "~/Documents/q3.pdf", activate: true)))
        #expect(await !s.h.input.activations.contains(999))
        #expect(target(of: s.h.model.allRequests.dropFirst().first) == "Preview")
    }

    @Test("Problem 1: a page opened with no browser running: the browser it launched is the task's app")
    func aPageWithNoBrowserRunning() async {
        let s = await setup(["on o1\n" + #"open url "https://example.com/report""#, "on o2\n" + #"done "ok""#], browserRunning: false)
        await s.h.input.setOpensIn("https://example.com/report", 777)
        _ = await s.h.runFromFixture("open the report page", timeout: .seconds(6))
        #expect(await !s.h.input.activations.contains(999))
        #expect(target(of: s.h.model.allRequests.dropFirst().first) == "Safari")
    }

    @Test("Problem 1: an open whose app isn't reported never moves the task to your window")
    func anUnknownAppKeepsTheTarget() async {
        let s = await setup(["on o1\n" + #"open url "https://example.com/report""#, "on o2\n" + #"done "ok""#], browserRunning: false)
        _ = await s.h.runFromFixture("open the report page", timeout: .seconds(6))
        let second = "\(s.h.model.allRequests.dropFirst().first ?? [])"
        #expect(target(of: s.h.model.allRequests.dropFirst().first) == "Fixture", "never Terminal, the app you are in")
        #expect(second.contains("which app it opened in is not known"))
    }
}

@Suite("Fifth verification fixes: a wait watches the task's app", .serialized)
struct FifthWaitTests {
    /// `open app Notes`, `wait`, `type` while you type in Terminal.
    @Test("Problem 2: the open waits for you; the wait watches Notes and ends at once; the typing goes to Notes, never to your window")
    func openWaitType() async {
        let scene = OpenBehindScene()
        let h = await Harness(scripts: ["on o1\n" + #"open app "Notes""# + "\nwait\n" + #"type "hello""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        await h.input.setLaunches("Notes", 600)
        let opened = Mutex<ContinuousClock.Instant?>(nil)
        let typedAt = Mutex<ContinuousClock.Instant?>(nil)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, "Notes", _):
                scene.launch(OpenBehindScene.notes)
                opened.withLock { $0 = .now }
            case .type: typedAt.withLock { $0 = .now }
            default: break
            }
        }
        // You type in Terminal for about 1.2 s.
        let typing = Task {
            for _ in 0..<12 {
                h.user.simulateUser()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await h.heardYou()
        _ = await h.runFromFixture("open Notes and write hello", timeout: .seconds(10))
        typing.cancel()
        let o = opened.withLock { $0 }, t = typedAt.withLock { $0 }
        #expect(await h.input.actions.contains(.open(.app, "Notes", activate: true)))
        #expect(o != nil && t != nil)
        if let o, let t {
            // The wait's limit is 5 s; the hands come back about 2 s after your last key.
            #expect(t - o < .milliseconds(4000), "the wait for Notes ran to its limit: \(t - o)")
        }
        let activations = await h.input.activations
        #expect(!activations.contains(999) && !activations.contains(4242), "never your window, never the old app: \(activations)")
        // Every look watched Notes once it was open, never Terminal.
        for r in h.model.allRequests { #expect(!"\(r)".contains("target=\\\"Terminal\\\"")) }
        // Notes comes forward with the hands, then the typing.
        #expect(activations == [600])
    }
}

@Suite("Fifth verification fixes: a fresh restart works its note out again", .serialized)
struct FifthRestartTests {
    func count(_ s: String, _ of: String) -> Int { s.components(separatedBy: of).count - 1 }

}
