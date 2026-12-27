import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_6.md: the sixth verifier's findings, under VISIBLE_MULTITASK_PLAN 9
// (every window a task works in is on screen; nothing is acted in behind another window).

@Suite("Sixth verification fixes: the task's app comes to the front", .serialized)
struct SixthBehindTests {
    func target(of request: [InputEntry]?) -> String? {
        let text = "\(request ?? [])"
        guard let r = text.range(of: "target=\\\"") else { return nil }
        return String(text[r.upperBound...].prefix { $0 != "\\" })
    }

    /// Your full-screen window: the hands are withheld until you leave it, 500 ms in.
    func leavesFullScreen(_ scene: OpenBehindScene) {
        scene.fullScreen.withLock { $0 = true }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            scene.fullScreen.withLock { $0 = false }
        }
    }

    @Test("N1: `open app Notes` then `type` while you type in Terminal: both wait for you, then Notes is in front", arguments: [false, true])
    func aWindowThatShowsLater(running: Bool) async {
        let scene = OpenBehindScene()
        let h = await Harness(scripts: ["on o1\n" + #"open app "Notes""# + "\n" + #"type "hello""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        if running { await h.input.setRunning("Notes", 600) } else { await h.input.setLaunches("Notes", 600) }
        let typedAt = Mutex<ContinuousClock.Instant?>(nil)
        let openedAt = Mutex<ContinuousClock.Instant?>(nil)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, "Notes", _):
                openedAt.withLock { $0 = .now }
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    scene.launch(OpenBehindScene.notes)
                    scene.switchTo(600)
                }
            case .type: typedAt.withLock { $0 = .now }
            default: break
            }
        }
        let typingEnds = ContinuousClock.now + .seconds(2)
        let typing = Task {
            while ContinuousClock.now < typingEnds {
                h.user.simulateUser()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await h.heardYou()
        _ = await h.runFromFixture("open Notes and write hello", timeout: .seconds(12))
        typing.cancel()
        #expect(openedAt.withLock { $0 }.map { $0 >= typingEnds } == true, "the open came in front while you typed")
        #expect(typedAt.withLock { $0 }.map { $0 >= typingEnds } == true, "typed while you typed")
        let activations = await h.input.activations
        #expect(!activations.contains(999) && !activations.contains(4242))
        #expect(await h.input.inPlace.isEmpty, "nothing is acted in behind your window")
    }

    @Test("N2: an open that reports pid 0 is no app: the task keeps its app and is told to look")
    func pidZeroIsNoApp() async {
        let scene = OpenBehindScene(browserRunning: false)
        leavesFullScreen(scene)
        let h = await Harness(scripts: ["on o1\n" + #"open url "https://example.com/report""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        await h.input.setOpensIn("https://example.com/report", 0)
        _ = await h.runFromFixture("open the report page", timeout: .seconds(6))
        let second = s(h.model.allRequests.dropFirst().first)
        #expect(target(of: h.model.allRequests.dropFirst().first) == "Fixture")
        #expect(second.contains("which app it opened in is not known"))
        #expect(await !h.input.activations.contains(0))
    }

    @Test("N3: an app that brings itself forward when opened is the task's app in front")
    func aSelfActivatingApp() async {
        let scene = OpenBehindScene()
        leavesFullScreen(scene)
        let h = await Harness(scripts: ["on o1\n" + #"open app "Notes""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        await h.input.setLaunches("Notes", 600)
        await h.input.setOnPerform { a in
            if case .open(.app, "Notes", _) = a {
                scene.launch(OpenBehindScene.notes)
                scene.front.withLock { $0 = 600 }
            }
        }
        _ = await h.runFromFixture("open Notes", timeout: .seconds(6))
        #expect(target(of: h.model.allRequests.dropFirst().first) == "Notes")
        #expect(await h.input.actions.contains(.open(.app, "Notes", activate: true)))
    }

    func s(_ r: [InputEntry]?) -> String { "\(r ?? [])" }
}
