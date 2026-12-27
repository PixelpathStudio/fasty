import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// The owner invariants of a task's app, over every place it can be after an open
// (docs/REVIEW_FIXES_VERIFIED_7.md, _8.md), with the task in one window or in two placed side by
// side (VISIBLE_MULTITASK_PLAN 9). A representative subset runs by default; the whole matrix runs
// with FASTY_FULL_MATRIX=1 (README, "Tests").

extension Tag {
    /// Long-running tests: the whole invariant matrix.
    @Tag static var slow: Tag
}

final class InstantBox: Sendable { let m = Mutex<ContinuousClock.Instant?>(nil) }

struct TaskAppMatrix {
    enum AppCase: String, CaseIterable, Sendable {
        case launched, alreadyRunning, selfActivating, windowLater, minimised, fullScreenFront, openedFullScreen, file, url, pidZero
        /// Notes is already in front, and that is where you type: the task's app is your app.
        case alreadyInFront
    }
    /// You, in Terminal (in Notes for `alreadyInFront`): typing for 1.5 s; typing until the open is made, then stopping (P1);
    /// one click 200 ms before the request, then nothing (VERIFIED_8 Q1); idle; idle and Fasty
    /// stopped right after the open; typing, and Fasty stopped while a step waits for you.
    enum User: String, CaseIterable, Sendable { case typing, typesUntilOpen, inputBeforeRequest, idle, stopsAfterOpen, stopsWhileTyping }
    /// `card`: ⌘Return, which shows a card with a countdown that approves after 1 s, while you
    /// go on as the user mode says (VERIFIED_9 R1). `twoWindows`: a task with two windows
    /// (VISIBLE_MULTITASK_PLAN 4): it acts in the Fixture first, opens, then sets a field in the
    /// Fixture, which is now its other window.
    enum Next: String, CaseIterable, Sendable { case type, key, click, wait, look, open, card, twoWindows }

    /// `placed`: the task acts in the Fixture first, so after the open it works in two windows,
    /// placed side by side; else the open's app is its only window.
    struct Case: Sendable, Hashable, CustomTestStringConvertible {
        var app: AppCase
        var placed: Bool
        var user: User
        var next: Next
        var testDescription: String { "\(app.rawValue) placed=\(placed) \(user.rawValue) then \(next.rawValue)" }
    }

    static let all: [Case] = AppCase.allCases.flatMap { a in
        [false, true].flatMap { p in User.allCases.flatMap { u in Next.allCases.map { Case(app: a, placed: p, user: u, next: $0) } } }
    }

    /// 24 spread over the whole matrix (every app, user and step, one window and two), plus the
    /// cases each verifier's finding needed.
    static let representative: [Case] = {
        var out: [Case] = (0..<24).map { all[($0 * 31) % all.count] }
        out += [Case(app: .selfActivating, placed: false, user: .typesUntilOpen, next: .type),
                Case(app: .selfActivating, placed: true, user: .typesUntilOpen, next: .key),
                Case(app: .launched, placed: false, user: .inputBeforeRequest, next: .type),
                Case(app: .openedFullScreen, placed: true, user: .inputBeforeRequest, next: .key),
                Case(app: .windowLater, placed: true, user: .typing, next: .type),
                Case(app: .launched, placed: false, user: .stopsWhileTyping, next: .type),
                Case(app: .alreadyInFront, placed: false, user: .typing, next: .card),
                Case(app: .alreadyInFront, placed: true, user: .typing, next: .type),
                Case(app: .alreadyInFront, placed: false, user: .inputBeforeRequest, next: .type),
                Case(app: .launched, placed: false, user: .typing, next: .card),
                Case(app: .launched, placed: true, user: .idle, next: .look),
                Case(app: .alreadyRunning, placed: true, user: .idle, next: .twoWindows),
                Case(app: .launched, placed: true, user: .typing, next: .twoWindows),
                Case(app: .url, placed: true, user: .inputBeforeRequest, next: .twoWindows),
                Case(app: .launched, placed: true, user: .stopsAfterOpen, next: .twoWindows)]
        var seen = Set<Case>()
        return out.filter { seen.insert($0).inserted }
    }()

    static let url = "https://example.com/report"
    static let file = "~/Documents/q3.pdf"

    struct Post: Sendable {
        var action: PlatformAction
        /// The task window it was acted in where it is, beside the front one; nil: the front app.
        var inPlacePID: pid_t?
        var front: pid_t
        var frontFullScreen: Bool
        var at: ContinuousClock.Instant
    }

    /// The longest a step that may act right away takes, from the request to its post, when your
    /// input is not recent or came before the request. The fake model answers at once, so this is
    /// the harness's own time: the first look, the open, its settle and the step's checks.
    static let promptBound: Duration = .milliseconds(1200)

    /// The cases of one shard, "2/4" (every fourth case, from the second), so several processes
    /// can share the matrix. Anything else is all of them.
    static func shard(_ value: String) -> [Case] {
        let p = value.split(separator: "/").compactMap { Int($0) }
        guard p.count == 2, p[1] > 0, (1...p[1]).contains(p[0]) else { return all }
        return all.enumerated().filter { $0.offset % p[1] == p[0] - 1 }.map(\.element)
    }

    /// Runs the cases at most 8 at a time: they watch real time (your input's 2 s recency).
    static func run(_ cases: [Case]) async -> [Duration] {
        await withTaskGroup(of: Duration?.self) { group in
            var next = cases.makeIterator()
            for _ in 0..<8 { if let c = next.next() { group.addTask { await check(c) } } }
            var latencies: [Duration] = []
            while let r = await group.next() {
                if let r { latencies.append(r) }
                if let c = next.next() { group.addTask { await check(c) } }
            }
            return latencies
        }
    }

    /// One case; returns the latency of a step that had to be prompt, if any.
    static func check(_ c: Case) async -> Duration? {
        let scene = OpenBehindScene(browserRunning: false)
        if c.app == .alreadyRunning { scene.launch(OpenBehindScene.notes) }
        if c.app == .alreadyInFront {
            scene.launch(OpenBehindScene.notes)
            scene.switchTo(600)
        }
        if c.app == .fullScreenFront { scene.fullScreen.withLock { $0 = true } }
        if c.app == .openedFullScreen { scene.fullScreenApps.withLock { $0.insert(600) } }
        let openLine: String
        let expected: String
        switch c.app {
        case .file: openLine = "open file \"\(Self.file)\""; expected = "Preview"
        case .url: openLine = "open url \"\(Self.url)\""; expected = "Safari"
        case .pidZero: openLine = "open url \"\(Self.url)\""; expected = "Fixture"
        default: openLine = #"open app "Notes""#; expected = "Notes"
        }
        let nextLine: String
        switch c.next {
        case .type: nextLine = #"type "hello""#
        case .key: nextLine = "key tab"
        case .click: nextLine = "click e2"
        case .wait: nextLine = "wait"
        case .look: nextLine = "look"
        case .open: nextLine = openLine
        case .card: nextLine = "key cmd+return"
        case .twoWindows: nextLine = #"set e1 "hello""#
        }
        let firstLine = c.placed || c.next == .twoWindows ? "click e2\n" : ""
        let card = c.next == .card
        let h = await Harness(scripts: ["on o1\n" + firstLine + openLine + "\n" + nextLine, #"done "ok""#, #"done "ok""#],
                              approval: card ? .timedOut : .approved, scene: scene, configure: {
                                  $0.confirmations = card ? .ask : .never
                                  $0.approveOnTimeout = card
                              })
        if card { h.approvals.upFor.withLock { $0 = .seconds(1) } }
        switch c.app {
        case .alreadyRunning, .minimised, .alreadyInFront: await h.input.setRunning("Notes", 600)
        case .file: await h.input.setOpensIn(Self.file, 700)
        case .url: await h.input.setOpensIn(Self.url, 777)
        case .pidZero: await h.input.setOpensIn(Self.url, 0)
        default: await h.input.setLaunches("Notes", 600)
        }
        let posts = Mutex<[Post]>([])
        let inputs = Mutex<[ContinuousClock.Instant]>([])
        // The last-moment check reads your input as the actuator reads InputArbiter's (R2).
        await h.input.setYourInputClock { inputs.withLock { $0.last } }
        let opened = Mutex(false)
        let stopDone = InstantBox()
        let stopAsked = Mutex(false)
        let session = h.session
        let app = c.app, user = c.user
        @Sendable func stop(after delay: Duration) {
            guard !stopAsked.withLock({ let was = $0; $0 = true; return was }) else { return }
            Task {
                try? await Task.sleep(for: delay)
                await session.stop()
                stopDone.m.withLock { $0 = .now }
            }
        }
        await h.input.setOnPost { a, inPlace in
            let front = scene.front.withLock { $0 }
            let full = (front == 999 && scene.fullScreen.withLock { $0 }) || scene.fullScreenApps.withLock { $0.contains(front) }
            posts.withLock { $0.append(Post(action: a, inPlacePID: inPlace, front: front, frontFullScreen: full, at: .now)) }
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(let kind, _, let activate):
                opened.withLock { $0 = true }
                switch app {
                case .file where kind == .file: scene.launch(OpenBehindScene.preview)
                case .url, .pidZero: scene.launch(OpenBehindScene.safari)
                case .selfActivating:
                    scene.launch(OpenBehindScene.notes)
                    scene.switchTo(600)
                case .windowLater, .minimised:
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        scene.launch(OpenBehindScene.notes)
                    }
                default: scene.launch(OpenBehindScene.notes)
                }
                if activate, app != .selfActivating {
                    scene.switchTo(app == .file ? 700 : app == .url || app == .pidZero ? 777 : 600)
                }
                if user == .stopsAfterOpen { stop(after: .zero) }
                if user == .stopsWhileTyping { stop(after: .milliseconds(600)) }
            default: break
            }
        }
        // You leave full screen after a while, so a step that waits for that ends.
        if c.app == .fullScreenFront {
            Task {
                try? await Task.sleep(for: .milliseconds(1500))
                scene.fullScreen.withLock { $0 = false }
            }
        }
        var typing: Task<Void, Never>?
        switch c.user {
        case .typing, .typesUntilOpen, .stopsWhileTyping:
            let untilOpen = c.user == .typesUntilOpen
            let length: Duration = c.user == .typing ? .milliseconds(1500) : .seconds(4)
            typing = Task {
                let end = ContinuousClock.now + length
                while ContinuousClock.now < end, !(untilOpen && opened.withLock { $0 }) {
                    inputs.withLock { $0.append(.now) }
                    h.user.simulateUser()
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            // Your typing has reached the session before the request does. Keys fall 50 ms either
            // side of it, never on it: a key at the very moment of the handover is before it or
            // after it only by the harness's own few milliseconds (input before the request
            // never holds a step, Q1; input after it does, R1).
            try? await Task.sleep(for: .milliseconds(350))
        case .inputBeforeRequest:
            try? await Task.sleep(for: .milliseconds(50))
            inputs.withLock { $0.append(.now) }
            h.user.simulateUser()
            try? await Task.sleep(for: .milliseconds(200))
        case .idle, .stopsAfterOpen:
            try? await Task.sleep(for: .milliseconds(50))
        }
        let requestAt = ContinuousClock.now
        _ = await h.runFromFixture("open it and carry on", timeout: .seconds(8))
        typing?.cancel()
        let recency = Duration.seconds(Leases.userRecency)
        let all = posts.withLock { $0 }
        let ins = inputs.withLock { $0 }
        func recent(_ t: ContinuousClock.Instant) -> Bool {
            ins.contains { $0 <= t && $0.duration(to: t) < recency }
        }
        let firstOpen = all.firstIndex { if case .open = $0.action { true } else { false } }
        let openedInFront: Bool = firstOpen.map { i in if case .open(_, _, let a) = all[i].action { a } else { false } } ?? false
        let want = c.app == .pidZero && openedInFront ? "Safari" : expected
        let d = c.testDescription
        // `click e2` and `set e1` act in the Fixture, one of the task's windows: it comes to the
        // front for that step when it doesn't show beside the opened app (this scene draws no
        // window beside another), and the look after is there.
        let actsInFixture = [.click, .twoWindows].contains(c.next)
        for (i, p) in all.enumerated() {
            let activates: Bool
            switch p.action {
            case .activate: activates = true
            case .open(_, _, let a), .openURL(_, _, let a): activates = a
            default: activates = false
            }
            if Session.postsInput(p.action) {
                let goesTo = p.inPlacePID ?? p.front
                // (a) Never into your own app; never while your input since the request is
                // recent, in front or beside it (input before it is the request's own: Q1).
                if c.app != .alreadyInFront { #expect(goesTo != 999, "\(d): \(p.action) posted into your Terminal") }
                #expect(!(recent(p.at) && ins.contains { $0 > requestAt && $0 <= p.at }), "\(d): \(p.action) posted while you typed")
            }
            if activates {
                // (b) Nothing comes forward while you type, or over your full-screen window.
                #expect(!recent(p.at), "\(d): \(p.action) activated while you typed")
                #expect(!(p.frontFullScreen && p.front == 999), "\(d): \(p.action) activated over your full-screen window")
            }
            if case .activate(let pid) = p.action {
                #expect(pid != 999, "\(d): activated your Terminal")
                if let o = firstOpen, i > o, !actsInFixture { #expect(pid != 4242 || want == "Fixture", "\(d): activated the stale Fixture") }
            }
        }
        // (a) for the task's other windows: a step acted in where it is never goes to your Terminal.
        for b in await h.input.inPlace { #expect(b.pid != 999, "\(d): \(b.action) acted in your Terminal") }
        // (f) One task alone moves no window, its own or yours (THIRD_RUN_PLAN E): windows
        // are placed side by side only for tasks that work at the same time.
        let placed = await h.input.placed
        #expect(placed.isEmpty, "\(d): a task working alone moved a window")
        // (c) Every look is at the task's app: never your Terminal; after the open, the opened app.
        for r in h.model.allRequests { #expect(targetOf(r) != "Terminal", "\(d): looked at your Terminal") }
        let stops = c.user == .stopsAfterOpen || c.user == .stopsWhileTyping
        if !stops, !actsInFixture, h.model.allRequests.count >= 2 {
            #expect(targetOf(h.model.allRequests[1]) == want, "\(d): looked at \(targetOf(h.model.allRequests[1]) ?? "nothing")")
        }
        // (d) A stop: nothing is posted or activated after it.
        if stops {
            for _ in 0..<100 where stopDone.m.withLock({ $0 }) == nil { try? await Task.sleep(for: .milliseconds(20)) }
            if let s = stopDone.m.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(300))
                let after = posts.withLock { $0 }.filter { $0.at > s }
                #expect(after.isEmpty, "\(d): posted after the stop: \(after.map(\.action))")
            } else if firstOpen != nil {
                Issue.record("\(d): the stop never finished")
            }
        }
        // (e) Latency: a step that may act at once posts promptly. You are idle (nothing withholds
        // the hands but your full-screen window). Bringing an app over your window after your
        // click still waits out the 2 s (X3: you may still be typing when the request starts); a
        // click before the request never holds a step in the app already in front (Q1,
        // `clickThenType`).
        let mayActAtOnce: Bool = {
            guard [.type, .key].contains(c.next) else { return false }
            switch c.user {
            case .idle: return c.app != .fullScreenFront
            // An app you had in front yourself is the request's own: it acts at once (R3). With
            // two windows the first step is in the Fixture, which comes over your window: it
            // waits out the 2 s like any app brought forward after your click.
            case .inputBeforeRequest: return c.app == .alreadyInFront && !c.placed
            default: return false
            }
        }()
        if mayActAtOnce {
            let step = all.first { p in
                switch p.action { case .type, .key: true; default: false }
            }
            #expect(step != nil, "\(d): the step never posted")
            if let step {
                let latency = requestAt.duration(to: step.at)
                #expect(latency < promptBound, "\(d): the step took \(latency)")
                await h.session.stop()
                return latency
            }
        }
        await h.session.stop()
        return nil
    }
}

@Suite("The task's app invariant matrix")
struct TaskAppInvariantMatrixTests {
    @Test("invariants: a representative subset")
    func representative() async {
        let latencies = await TaskAppMatrix.run(TaskAppMatrix.representative)
        #expect(!latencies.isEmpty)
    }

    @Test("invariants: the whole matrix (1,056 cases)", .tags(.slow),
          .enabled(if: ProcessInfo.processInfo.environment["FASTY_FULL_MATRIX"] != nil, "set FASTY_FULL_MATRIX=1"))
    func whole() async {
        let cases = TaskAppMatrix.shard(ProcessInfo.processInfo.environment["FASTY_FULL_MATRIX"] ?? "1")
        #expect(!cases.isEmpty)
        print("matrix: \(cases.count) of \(TaskAppMatrix.all.count) cases")
        let latencies = await TaskAppMatrix.run(cases).sorted()
        if !latencies.isEmpty {
            print("matrix latency: \(latencies.count) prompt steps, median \(latencies[latencies.count / 2]), max \(latencies.last!)")
        }
    }

    /// VERIFIED_8 Q1: you click into the app in front, then ask: the first key isn't held back
    /// by that click, made before the request.
    @Test("Q1: a click, then an immediate type in the front app, posts within 300 ms")
    func clickThenType() async {
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\n" + #"type "thanks""#, #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        let typedAt = InstantBox()
        await h.input.setOnPerform { a in if case .type = a { typedAt.m.withLock { $0 = .now } } }
        try? await Task.sleep(for: .milliseconds(50))
        h.user.simulateUser()
        try? await Task.sleep(for: .milliseconds(200))
        let asked = ContinuousClock.now
        _ = await h.runFromFixture("type thanks", timeout: .seconds(5))
        let t = typedAt.m.withLock { $0 }
        #expect(t != nil)
        if let t {
            print("click then type: typed \(asked.duration(to: t)) after the request")
            #expect(asked.duration(to: t) < .milliseconds(300), "typed \(asked.duration(to: t)) after the request")
        }
        #expect(await !h.session.taskSummaries.contains { $0.step == Session.waitingTyping })
    }
}
