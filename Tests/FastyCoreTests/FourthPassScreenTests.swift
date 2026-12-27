import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// THIRD_RUN_PLAN section 10, L8 to L12: acting on the screen. Each goes the way a real request
// does: a session, the hands' scripts, and a Mac (`Desk`) whose windows do what macOS's do.

/// A Mac with windows on one or two displays. A window put above the usable area of its display
/// lands below the menu bar, one asked to be smaller than it can be keeps its least size, and a
/// full screen's flag follows its frame late, as in the animation.
private final class Desk: SceneSource, @unchecked Sendable {
    struct Window {
        var number: Int
        var pid: pid_t
        var name: String
        var frame: CGRect
        var layer = 0
        var full = false
        var minimised = false
        var least = CGSize.zero
        var before: CGRect?
    }
    static let menuBar: CGFloat = 33
    static let main = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true,
                                  usable: CGRect(x: 0, y: menuBar, width: 1440, height: 900 - menuBar))
    static let side = DisplayInfo(id: 2, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 1, isMain: false,
                                  usable: CGRect(x: 1440, y: 30, width: 1920, height: 1050))
    static let fixture = CGRect(x: 100, y: 100, width: 800, height: 600)
    let displays = [main, side]
    /// Front first.
    let windows: Mutex<[Window]>
    let broadcaster = Broadcaster<SceneEvent>()

    init(_ more: [Window] = []) {
        windows = Mutex([Window(number: 7, pid: 4242, name: "Fixture", frame: Self.fixture)] + more)
    }

    static func notes(_ frame: CGRect) -> Window { Window(number: 9, pid: 5151, name: "Notes", frame: frame) }
    static func dialog(_ number: Int = 90, _ frame: CGRect = CGRect(x: 500, y: 300, width: 400, height: 200)) -> Window {
        Window(number: number, pid: 700, name: "UserNotificationCenter", frame: frame, layer: 8)
    }

    func scene() async -> Scene {
        let shown = windows.withLock { $0.filter { !$0.minimised } }.map {
            WindowInfo(number: $0.number, pid: $0.pid, ownerName: $0.name, bundleID: "test.\($0.name)", title: $0.name, bounds: $0.frame, layer: $0.layer)
        }
        let front = shown.first { $0.layer == 0 }
        return Scene(windows: shown, displays: displays, frontmostPID: front?.pid, frontmostBundleID: front?.bundleID, frontmostName: front?.ownerName,
                     displayGeneration: 0, spaceGeneration: 0)
    }
    func events() -> AsyncStream<SceneEvent> { broadcaster.stream() }
    func topmostWindow(at point: CGPoint) async -> WindowInfo? { await scene().windows.first { $0.bounds.contains(point) } }
    func frontWindowIsFullScreen() async -> Bool { windows.withLock { $0.first { $0.layer == 0 && !$0.minimised }?.full ?? false } }
    func windowFlags(pid: pid_t, frame: CGRect?) async -> WindowFlags? {
        windows.withLock { all in
            let its = all.filter { $0.pid == pid }
            let w = its.first { $0.frame == frame && !$0.minimised } ?? its.first { !$0.minimised }
            return WindowFlags(fullScreen: w?.full ?? false, minimised: its.filter(\.minimised).count)
        }
    }

    func change(_ pid: pid_t, _ body: (inout Window) -> Void) {
        windows.withLock { all in
            guard let i = all.firstIndex(where: { $0.pid == pid }) else { return }
            body(&all[i])
        }
    }
    func frame(_ pid: pid_t) -> CGRect? { windows.withLock { $0.first { $0.pid == pid }?.frame } }
    func show(_ w: Window) { windows.withLock { $0.insert(w, at: 0) } }
    func close(_ pid: pid_t) { windows.withLock { $0.removeAll { $0.pid == pid } } }

    /// As macOS moves a window.
    func place(_ pid: pid_t, _ to: CGRect) -> CGRect? {
        change(pid) { w in
            let usable = displays.first { $0.frame.intersects(to) }?.usable ?? Self.main.usable
            var f = to
            f.origin.y = max(f.minY, usable.minY)
            f.size = CGSize(width: max(f.width, w.least.width), height: max(min(f.height, usable.maxY - f.minY), w.least.height))
            w.frame = f
        }
        return frame(pid)
    }

    /// Into or out of full screen: the frame at once, the flag 400 ms later.
    func fullScreen(_ pid: pid_t, _ on: Bool) {
        change(pid) { w in
            if on { w.before = w.frame; w.frame = Self.main.frame } else { w.frame = w.before ?? w.frame }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            change(pid) { $0.full = on }
        }
    }

    func act(_ a: PlatformAction) {
        switch a {
        case .arrange(.fullScreen, let pid, _): fullScreen(pid, true)
        case .arrange(.exitFullScreen, let pid, _): fullScreen(pid, false)
        case .arrange(.minimise, let pid, _): change(pid) { $0.minimised = true }
        case .arrange(.restore, let pid, _): change(pid) { $0.minimised = false }
        case .arrange(.move(let r), let pid, _): _ = place(pid, r)
        case .activate(let pid):
            windows.withLock { all in
                guard let i = all.firstIndex(where: { $0.pid == pid }) else { return }
                all.insert(all.remove(at: i), at: 0)
            }
            broadcaster.yield(SceneEvent(kind: .appActivated, pid: pid))
        default: break
        }
    }
}

/// A capture that follows the display it is told to, its first picture a little later.
private final class MovingScreen: ScreenSource, @unchecked Sendable {
    let on = Mutex<(id: UInt32, from: ContinuousClock.Instant)>((1, .now - .seconds(9)))
    let moves = Mutex<[UInt32]>([])
    func start(displayID: UInt32?) async throws {
        moves.withLock { $0.append(displayID ?? 0) }
        on.withLock { $0 = (displayID ?? 1, .now + .milliseconds(150)) }
    }
    func stop() async {}
    var isRunning: Bool { get async { true } }
    func latestInfo() async -> FrameInfo? {
        let (id, from) = on.withLock { $0 }
        guard ContinuousClock.now >= from, let d = [Desk.main, Desk.side].first(where: { $0.id == id }) else { return nil }
        return FrameInfo(sequence: 1, displayID: id, capturedAt: .now, displayFrame: d.frame, pixelWidth: Int(d.frame.width), pixelHeight: Int(d.frame.height))
    }
    func changes(since: MonoInstant) async -> [ChangedRegion] { [] }
    func encodeLatest(region: CGRect?, fit: CGSize, format: ImageFormat) async throws -> EncodedImage {
        EncodedImage(data: Data([1]), mimeType: "image/jpeg", width: 10, height: 10)
    }
    func setExclusions(bundleIDs: Set<String>) async throws {}
}

private func harness(_ scripts: [String], _ desk: Desk, screen: (any ScreenSource)? = nil, trace: TraceWriter? = nil,
                     configure: @Sendable (inout SessionConfig) -> Void = { _ in }) async -> Harness {
    let h = await Harness(scripts: scripts, scene: desk, screen: screen, trace: trace, configure: {
        $0.confirmations = .never
        configure(&$0)
    })
    await h.input.setOnPerform { desk.act($0) }
    await h.input.setOnPlace { desk.place($0, $1) }
    return h
}

private func told(_ h: Harness, _ request: Int) -> String {
    let r = h.model.allRequests
    return r.indices.contains(request) ? entriesText(r[request]) : ""
}

private func briefs(_ events: [SessionEvent]) -> [String] {
    events.compactMap { if case .brief(let t) = $0 { return t } else { return nil } }
}

private func until(_ limit: Duration = .seconds(8), _ ok: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if await ok() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

/// A task that is running, with a run of its own and the apps it works in.
private func aRun(_ h: Harness, _ text: String, apps: [pid_t]) async -> TaskRun {
    await h.session.inside { s in
        guard case .added(let id) = s.tasks.add(TaskRequest(text: text)), let t = s.tasks[id] else { fatalError("not added") }
        let run = s.admit(t)
        s.setStatus(id, .running)
        s.markRunning(run)
        run.starting = true
        run.taskApps = apps
        return run
    }
}

@Suite("Fourth pass, L8: a wait is never a cancel the owner did not make", .serialized)
struct WaitsFourthPassTests {
    @Test("The same blocker again: the task waits past its time limit, says once what for, and goes on by itself when it goes")
    func waitedOutPastTheLimit() async throws {
        let scene = TwoAppScene(fullScreen: true)
        let trace = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "l8-\(UUID())")
        let h = await Harness(scripts: ["on o1\nkey cmd+b", "on o2\nkey cmd+b", "on o3\n" + #"done "made it bold""#], scene: scene, trace: trace, configure: {
            $0.confirmations = .never
            $0.routableWaitSeconds = 0.3
            $0.limits.maxDuration = .seconds(4)
        })
        await h.input.setOnActivate { scene.switchTo($0) }
        let running = Task { await h.runFromFixture("Make it bold", timeout: .seconds(20)) }
        #expect(await until { h.model.allRequests.count == 2 })
        // Longer than the whole time limit.
        try await Task.sleep(for: .milliseconds(5000))
        #expect(h.model.allRequests.count == 2, "waiting cost a model call")
        #expect(await h.session.routableWaits.values.contains { $0.out }, "the self-check does not see the wait")
        scene.fullScreen.withLock { $0 = false }
        let events = await running.value
        #expect(answers(events) == ["made it bold"])
        #expect(told(h, 1).contains("busy"))
        #expect(!told(h, 2).contains("cancelled"))
        #expect(briefs(events).filter { $0.contains("is waiting for") }.count == 1)
        await h.session.shutdown()
        let records = try TraceReader.read(await trace.fileURL)
        #expect(!records.contains { $0.kind.hasPrefix("limit.") })
        #expect(records.contains { $0.kind == "wait" && $0.data["out"]?.boolValue == true && $0.data["ended"]?.stringValue == "go" })
    }
}

@Suite("Fourth pass, L9: side by side, and back", .serialized)
struct SideBySideFourthPassTests {
    @Test("Two tasks are placed below the menu bar, the frame each window took is kept, and the end of the session puts both back")
    func placedAndBack() async {
        let was = CGRect(x: 500, y: 200, width: 850, height: 500)
        var notes = Desk.notes(was)
        // An app that will not be as narrow as half the display.
        notes.least = CGSize(width: 800, height: 300)
        let desk = Desk([notes])
        let h = await harness([], desk)
        let one = await aRun(h, "Tidy the page", apps: [4242])
        _ = await aRun(h, "Write a note", apps: [5151])
        #expect(await h.session.placeTaskWindows(one))
        #expect(await h.input.placed.allSatisfy { Desk.main.usable.contains($0.to) }, "asked for a place under the menu bar")
        #expect(desk.frame(5151)?.width == 800)
        #expect(await h.session.placedWindows[9]?.put == desk.frame(5151))
        await h.session.shutdown()
        #expect(desk.frame(4242) == Desk.fixture && desk.frame(5151) == was)
    }

    @Test("Two tasks on two displays: nothing needs tiling, and nothing moves")
    func eachOnItsOwnDisplay() async {
        let desk = Desk([Desk.notes(CGRect(x: 1600, y: 200, width: 700, height: 500))])
        let h = await harness([], desk)
        let one = await aRun(h, "Tidy the page", apps: [4242])
        _ = await aRun(h, "Write a note", apps: [5151])
        #expect(await !h.session.placeTaskWindows(one))
        #expect(await h.input.placed.isEmpty)
        await h.session.shutdown()
    }
}

@Suite("Fourth pass, L10: the arrangement changes by its own command", .serialized)
struct ArrangementFourthPassTests {
    @Test("The command: its forms, its risk, and what it is not")
    func theGrammar() {
        func verb(_ line: String) -> Verb? { if case .command(let v) = FCLLineParser.parse(line) { return v } else { return nil } }
        #expect(verb("window fullscreen") == .window(.fullScreen, nil))
        #expect(verb("window exitfullscreen e12") == .window(.exitFullScreen, .element(ElementID(12))))
        #expect(verb("window minimise") == .window(.minimise, nil) && verb("window restore") == .window(.restore, nil) && verb("window zoom") == .window(.zoom, nil))
        #expect(verb("window move 0,40 720,900") == .window(.move(CGRect(x: 0, y: 40, width: 720, height: 860)), nil))
        for no in ["window", "window close", "window move 0,40", "window move 700,40 0,900", "window minimise e3"] { #expect(verb(no) == nil, "\(no)") }
        let v = RiskClassifier.classify(.window(.fullScreen, nil), context: RiskContext(appBundleID: "com.apple.TextEdit", appName: "TextEdit"))
        #expect(v.risk < .r3)
        #expect(Prompts.developer.contains("window fullscreen|exitfullscreen [T]"))
    }

    @Test("Declared, a full screen stands, and the result is what the window shows")
    func declaredStands() async {
        let desk = Desk()
        let h = await harness(["on o1\nwindow fullscreen\nlook", "on o2\n" + #"done "full screen""#], desk)
        let events = await h.run("Make this window full screen")
        #expect(answers(events) == ["full screen"])
        #expect(await h.input.arranged == [.fullScreen])
        #expect(desk.frame(4242) == Desk.main.frame)
        #expect(told(h, 1).contains("the window is in full screen now"))
        await h.session.shutdown()
    }

    @Test("A full screen that comes from any other step is put back, also when its flag changes late, and the next step still runs")
    func undeclaredIsPutBack() async {
        let desk = Desk()
        let h = await harness(["on o1\nkey ctrl+cmd+f\nclick e2\nlook", "on o2\n" + #"done "bold""#], desk)
        await h.input.setOnPerform { a in
            if case .key = a { desk.fullScreen(4242, true) } else { desk.act(a) }
        }
        let events = await h.run("Make it bold")
        #expect(answers(events) == ["bold"])
        #expect(await h.input.arranged == [.exitFullScreen], "classed as a full screen, not as a resize")
        #expect(desk.frame(4242) == Desk.fixture)
        #expect(told(h, 1).contains("it is as it was"))
        #expect(!told(h, 1).contains("stale"))
        await h.session.shutdown()
    }

    @Test("A window's own controls are pressed by no step, by element or by point")
    func theControlsAreRefused() async {
        let desk = Desk()
        let h = await harness(["on o1\nclick e9", "on o2\nclick 130,112", "on o3\n" + #"done "left it""#], desk)
        h.ax.elements.append(ElementSummary(id: ElementID(9), pid: 4242, role: "AXButton", subrole: "AXFullScreenButton", label: "", frame: CGRect(x: 120, y: 104, width: 20, height: 16)))
        let events = await h.run("Tidy this")
        #expect(answers(events) == ["left it"])
        #expect(told(h, 1).contains("no step but the `window` command"))
        #expect(told(h, 2).contains("no step but the `window` command"))
        let pressed = await h.input.actions.contains { if case .click = $0 { return true } else { return false } }
        #expect(!pressed)
        await h.session.shutdown()
    }
}

@Suite("The review of the fourth pass, L8 to L10", .serialized)
struct ScreenReviewTests {
    private static let second = Desk.Window(number: 8, pid: 4242, name: "Fixture", frame: CGRect(x: 300, y: 200, width: 700, height: 500))

    @Test("A full-screen window that a step closed is no change of the window that shows after it")
    func aClosedWindowIsNoChange() async {
        let desk = Desk([Self.second])
        desk.change(4242) { $0.full = true; $0.frame = Desk.main.frame }
        let h = await harness(["on o1\nkey cmd+w\nlook", "on o2\n" + #"done "closed""#], desk)
        await h.input.setOnPerform { a in
            if case .key = a { desk.windows.withLock { $0.removeAll { $0.number == 7 } } } else { desk.act(a) }
        }
        #expect(answers(await h.run("Close this window")) == ["closed"])
        #expect(await h.input.arranged.isEmpty)
        #expect(!told(h, 1).contains("full screen"))
        await h.session.shutdown()
    }

    @Test("The size an app gives its window by a command of its own stands; a window dragged elsewhere, or tiled, goes back")
    func anAppsOwnSize() async {
        for (line, to, back) in [("key cmd+0", CGRect(x: 100, y: 100, width: 900, height: 640), false),
                                 ("drag 300,110 -> 500,210", CGRect(x: 300, y: 200, width: 800, height: 600), true),
                                 ("key ctrl+alt+left", CGRect(x: 0, y: 33, width: 720, height: 867), true)] {
            let desk = Desk()
            let h = await harness(["on o1\n" + line + "\nlook", "on o2\n" + #"done "ok""#], desk)
            await h.input.setOnPerform { a in
                switch a {
                case .key, .drag: desk.change(4242) { $0.frame = to }
                default: desk.act(a)
                }
            }
            _ = await h.run("Set it to its actual size")
            #expect(told(h, 1).contains("in this step") == back, "\(line): \(told(h, 1).prefix(300))")
            await h.session.shutdown()
        }
    }

    @Test("While the user types, that is what every waiting task says, also the second in the line, and no step ends busy")
    func typingHoldsAll() async {
        let desk = Desk([Desk.notes(CGRect(x: 950, y: 100, width: 400, height: 600))])
        let h = await harness([], desk) { $0.routableWaitSeconds = 0.6 }
        let a = await aRun(h, "Tidy the page", apps: [4242]), b = await aRun(h, "Write the note", apps: [5151])
        let typing = Task { while !Task.isCancelled { h.user.simulateUser(.keyDown); await h.session.inside { _ = $0.leases.userInput(.keyDown, at: .now, frontPID: 1) }; try? await Task.sleep(for: .milliseconds(100)) } }
        try? await Task.sleep(for: .milliseconds(150))
        let first = Task { await h.session.takeHands(a) }
        try? await Task.sleep(for: .milliseconds(150))
        let second = Task { await h.session.takeHands(b) }
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(await h.session.tasks[a.id]?.busyWith == Session.waitingTyping)
        #expect(await h.session.tasks[b.id]?.busyWith == Session.waitingTyping)
        typing.cancel()
        #expect(await first.value == .go)
        await h.session.giveBackHands(a)
        #expect(await second.value == .go)
        await h.session.shutdown()
    }

    @Test("While a script has the hands no window is moved; the windows go back when it gives them back")
    func noWindowMovesUnderAScript() async {
        let put = CGRect(x: 0, y: 33, width: 720, height: 867)
        let desk = Desk([Desk.notes(put)])
        let h = await harness([], desk)
        await h.input.setOnPlace { pid, to in desk.place(pid, to) }
        let ids = await h.session.inside { s -> (UUID, TaskRun) in
            guard case .added(let id) = s.tasks.add(TaskRequest(text: "Tidy the page")), let t = s.tasks[id] else { fatalError("not added") }
            let run = s.admit(t)
            s.setStatus(id, .running)
            s.markRunning(run)
            _ = s.leases.acquire(.task(id))
            run.tookHands = true
            let gone = UUID()
            s.placedWindows[9] = PlacedWindow(pid: 5151, task: gone, was: CGRect(x: 600, y: 200, width: 500, height: 500), put: put)
            return (gone, run)
        }
        await h.session.restoreWindows(leaving: ids.0)
        #expect(desk.frame(5151) == put, "moved under a script")
        await h.session.giveBackHands(ids.1)
        #expect(await until { desk.frame(5151) == CGRect(x: 600, y: 200, width: 500, height: 500) })
        await h.session.shutdown()
    }

    @Test("A task the user took over says on its row what it waits for")
    func aTakeoverIsSaid() async {
        let desk = Desk()
        let h = await harness(["on o1\nclick e2\nkey cmd+b\nlook", "on o2\n" + #"done "ok""#], desk)
        let user = h.user
        await h.input.setOnPerform { a in if case .click = a { user.simulateUser(.mouseDown) } else { desk.act(a) } }
        let running = Task { await h.run("Tidy this") }
        #expect(await until { await h.session.tasks.items.first?.waitingFor == "you to finish at the mouse and keyboard" })
        #expect(answers(await running.value) == ["ok"])
        #expect(await h.session.tasks.items.first?.waitingFor == nil)
        await h.session.shutdown()
    }
}

@Suite("Fourth pass, L11: reading keeps what it read, and comes back", .serialized)
struct ReadingFourthPassTests {
    /// A window of tabs: an opened address comes last and in front; the keys go round them.
    final class Tabs: Sendable {
        let state: Mutex<(tabs: [String], front: Int, opened: [String])>
        let late = Mutex<Set<String>>([])
        init(_ tabs: [String]) { state = Mutex((tabs, 0, [])) }
        var front: Int { state.withLock { $0.front } }
        var address: String { state.withLock { $0.tabs[$0.front] } }
        var opened: [String] { state.withLock { $0.opened } }
        func act(_ a: PlatformAction) {
            switch a {
            case .open(.url, let u, _), .openURL(let u, _, _):
                state.withLock { $0.tabs.append(u); $0.opened.append(u); $0.front = $0.tabs.count - 1 }
            case .key(let chords):
                for c in chords where c.key == "tab" && c.modifiers.contains(.control) {
                    let by = c.modifiers.contains(.shift) ? -1 : 1
                    state.withLock { $0.front = ($0.front + by + $0.tabs.count) % $0.tabs.count }
                }
            default: break
            }
        }
        func page() -> PageState? {
            let u = address
            if late.withLock({ $0.contains(u) }) { return PageState(url: u, title: u, loading: true, characters: 0, nodes: 2, digest: 0) }
            return PageState(url: u, title: u, loading: false, characters: 40, nodes: 20, digest: u.hashValue)
        }
        func text() -> String { late.withLock { $0.contains(address) } ? "" : "The words of \(address)." }
    }

    func reading(_ scripts: [String], _ tabs: Tabs, known: Bool = false) async -> Harness {
        let desk = Desk()
        let h = await harness(scripts, desk) {
            $0.lookPageWaitSeconds = 3
            $0.resumeAfterIdleSeconds = 0.3
        }
        let ax = h.ax
        ax.url = tabs.address
        ax.pages[4242] = tabs.text()
        ax.onPageState = { _ in tabs.page() }
        if known { ax.onFrontTab = { _ in WindowTab(id: ElementID(900 + tabs.front), index: tabs.front) } }
        await h.input.setOnPerform { a in
            tabs.act(a)
            ax.url = tabs.address
            ax.pages[4242] = tabs.text()
        }
        return h
    }

    @Test("Interrupted, a reading says what it has and keeps it; the same `readpage` opens only the rest")
    func goesOnWithTheRest() async {
        let read = #"readpage "https://example.org/a" "https://example.org/b""#
        let tabs = Tabs(["https://example.org/start"])
        // The second page has not loaded when the user comes.
        tabs.late.withLock { $0 = ["https://example.org/b"] }
        let h = await reading(["on o1\n" + read, "on o2\n" + read, "on o3\n" + #"done "read both""#], tabs)
        let running = Task { await h.run("Read these two", timeout: .seconds(25)) }
        #expect(await until { tabs.opened.count == 2 })
        h.user.simulateUser(.keyDown)
        #expect(await until { await h.session.runs.values.first?.interrupt != nil || h.model.allRequests.count > 1 })
        tabs.late.withLock { $0 = [] }
        let events = await running.value
        #expect(answers(events) == ["read both"])
        #expect(told(h, 1).contains("1 of 2 page(s) were read and are kept"))
        #expect(tabs.opened.filter { $0.hasSuffix("/a") }.count == 1, "a page that was read is opened again")
        #expect(told(h, 2).contains("read 2 of 2 page(s)"))
        await h.session.shutdown()
    }

    @Test("A tab the reading opened may show the page it started from: the way back ends on the tab it started from")
    func theSamePageInAnotherTab() async {
        let tabs = Tabs(["https://example.org/start"])
        let h = await reading(["on o1\n" + #"readpage "https://example.org/start""#, "on o2\n" + #"done "ok""#], tabs)
        _ = await h.run("Read this page again", timeout: .seconds(15))
        #expect(tabs.opened.count == 1 && tabs.front == 0)
        await h.session.shutdown()
    }

    @Test("Tabs of the user's between: known by its own control the start is found; otherwise the search stops and stays on its own tab")
    func neverLeftOnTheUsersTab() async {
        let script = ["on o1\n" + #"readpage "https://example.org/a""#, "on o2\n" + #"done "ok""#]
        let known = Tabs(["https://example.org/start", "https://example.org/theirs"])
        var h = await reading(script, known, known: true)
        _ = await h.run("Read this one", timeout: .seconds(15))
        #expect(known.front == 0 && told(h, 1).contains("back on the page it started from"))
        await h.session.shutdown()
        let unknown = Tabs(["https://example.org/start", "https://example.org/theirs"])
        h = await reading(script, unknown)
        _ = await h.run("Read this one", timeout: .seconds(15))
        #expect(unknown.front == 2 && told(h, 1).contains("did not get back"))
        await h.session.shutdown()
    }

    @Test("A page cut short by the bound on scrolling says so")
    func theScrollBoundIsSaid() async {
        let grown = Mutex(String(repeating: "A line of a long page.\n", count: 300))
        let h = await harness(["on o1\nreadpage", "on o2\n" + #"done "ok""#], Desk())
        let ax = h.ax
        ax.url = "https://example.org/long"
        ax.pages[4242] = grown.withLock { $0 }
        await h.input.setOnPost { a, _ in
            guard case .scroll = a else { return }
            ax.pages[4242] = grown.withLock { t in
                t += "More of it, number \(t.count).\n"
                return t
            }
        }
        _ = await h.run("Read this page", timeout: .seconds(40))
        #expect(told(h, 1).contains("the reading stops after \(Session.maxReadScreens) screens and the page goes on"))
        await h.session.shutdown()
    }
}

@Suite("Fourth pass, L12: a dialog only the owner can answer", .serialized)
struct OwnersDialogTests {
    @Test("It comes mid-script: the rest is not done, no call is made while it is there, it is said once, and the task goes on by itself")
    func heldAndResumed() async {
        let desk = Desk()
        let h = await harness(["on o1\nclick e2\nkey cmd+b\n" + #"done "bold""#, "on o2\nkey cmd+b\n" + #"done "bold""#], desk)
        await h.input.setOnPost { a, _ in if case .click = a { desk.show(Desk.dialog()) } }
        let running = Task { await h.run("Make it bold", timeout: .seconds(20)) }
        #expect(await until { await h.session.taskSummaries.first?.waitingFor == "you to answer the macOS dialog" })
        try? await Task.sleep(for: .milliseconds(600))
        #expect(h.model.allRequests.count == 1, "the hands were called with the dialog in front")
        #expect(await !h.input.actions.contains { if case .key = $0 { return true } else { return false } })
        // The owner's answer is what is waited for, not a takeover.
        h.user.simulateUser(.mouseDown)
        desk.close(700)
        let events = await running.value
        #expect(answers(events) == ["bold"])
        #expect(briefs(events).filter { $0.contains("only you can answer") }.count == 1)
        #expect(told(h, 1).contains("it is gone now") && told(h, 1).contains("this was not done"))
        #expect(await h.session.taskSummaries.first?.waitingFor == nil)
        await h.session.shutdown()
    }

    @Test("One that was there before the task, on another display, holds nothing; one on top of its window does")
    func onlyWhatIsInTheWay() async {
        var desk = Desk()
        desk.show(Desk.dialog(91, CGRect(x: 2000, y: 300, width: 400, height: 200)))
        var h = await harness(["on o1\nclick e2\n" + #"done "bold""#], desk)
        #expect(answers(await h.run("Make it bold")) == ["bold"])
        await h.session.shutdown()
        desk = Desk()
        desk.show(Desk.dialog())
        h = await harness(["on o1\n" + #"done "ok""#], desk)
        let asked = h
        let running = Task { await asked.run("Say ok", timeout: .seconds(20)) }
        #expect(await until { await asked.session.taskSummaries.first?.waitingFor != nil })
        #expect(h.model.allRequests.isEmpty)
        desk.close(700)
        #expect(answers(await running.value) == ["ok"])
        await h.session.shutdown()
    }

    @Test("Fasty never acts on one, by any verb, and the prompt has one rule for it")
    func neverPressed() {
        let c = RiskContext(appBundleID: nil, appName: "UserNotificationCenter", targetIsSystemDialog: true)
        for v: Verb in [.click(.element(ElementID(1))), .key([KeyChord(modifiers: [], key: "return")]), .type("x"), .set(ElementID(1), "x"), .window(.minimise, nil)] {
            #expect(RiskClassifier.classify(v, context: c).risk == .r4, "\(v.name)")
        }
        #expect(!Prompts.developer.contains("security warnings and system permission or password dialogs are the user's: leave them and end"))
        #expect(Prompts.developer.contains("The harness waits until they have answered"))
    }
}

@Suite("Fourth pass: two displays", .serialized)
struct TwoDisplaysTests {
    @Test("The task's window on another display is printed without points in this look's frame")
    func noPointsOfAnotherDisplay() async {
        let desk = Desk([Desk.notes(CGRect(x: 1600, y: 200, width: 700, height: 500))])
        let h = await harness([], desk)
        h.ax.notesElements = [ElementSummary(id: ElementID(51), pid: 5151, role: "AXButton", label: "New Note", frame: CGRect(x: 1620, y: 240, width: 80, height: 24))]
        await h.builder.setTarget(pid: 4242)
        await h.builder.setTaskApps([4242, 5151])
        let lines = await h.builder.build().text.split(separator: "\n").map(String.init)
        let window = lines.first { $0.contains("window of this task") }
        #expect(window?.contains("on another display") == true)
        let element = lines.first { $0.contains("e51") }
        #expect(element != nil && element?.contains("[") == false)
        await h.session.shutdown()
    }

    @Test("An `open` that moves to a window on another display takes the capture there before the script's next step")
    func theCaptureFollowsTheOpen() async {
        let desk = Desk()
        let screen = MovingScreen()
        let h = await harness(["on o1\nopen app \"Notes\"\nkey cmd+n\nlook", "on o2\n" + #"done "ok""#], desk, screen: screen)
        await h.input.setLaunches("Notes", 5151)
        let movedAtKey = Mutex<[UInt32]?>(nil)
        await h.input.setOnPerform { a in
            switch a {
            case .open: desk.show(Desk.notes(CGRect(x: 1600, y: 200, width: 700, height: 500)))
            case .key: movedAtKey.withLock { $0 = $0 ?? screen.moves.withLock { $0 } }
            default: desk.act(a)
            }
        }
        _ = await h.run("Start a note")
        #expect(movedAtKey.withLock { $0 }?.contains(2) == true)
        await h.session.shutdown()
    }
}
