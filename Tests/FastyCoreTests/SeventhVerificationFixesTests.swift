import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

// docs/REVIEW_FIXES_VERIFIED_7.md: the seventh verifier's probes, and one invariant matrix over
// where a task's app can be after an open, so this class of bug is caught as a whole.

func targetOf(_ request: [InputEntry]?) -> String? {
    let text = "\(request ?? [])"
    guard let r = text.range(of: "target=\\\"") else { return nil }
    return String(text[r.upperBound...].prefix { $0 != "\\" })
}

@Suite("Seventh verification fixes: the verifier's probes", .serialized)
struct SeventhProbeTests {
    /// Notes brings itself forward when opened; you were typing; the script's next step types.
    /// It waits for the hands: at least 2 s after your last input.
    @Test("P1: a self-activating app opened while you type: the next type waits for the hands")
    func selfActivatingWhileTyping() async {
        let scene = OpenBehindScene()
        let h = await Harness(scripts: ["on o1\n" + #"open app "Notes""# + "\n" + #"type "hello""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        await h.input.setLaunches("Notes", 600)
        let typedAt = Mutex<ContinuousClock.Instant?>(nil)
        let opened = Mutex(false)
        let lastInput = Mutex(ContinuousClock.now)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, "Notes", _):
                opened.withLock { $0 = true }
                scene.launch(OpenBehindScene.notes)
                scene.switchTo(600)
            case .type: typedAt.withLock { $0 = .now }
            default: break
            }
        }
        // You type for 1.5 s: the open waits for you, then Notes brings itself forward.
        let typingEnds = ContinuousClock.now + .milliseconds(1650)
        let typing = Task {
            while !opened.withLock({ $0 }), ContinuousClock.now < typingEnds {
                lastInput.withLock { $0 = .now }
                h.user.simulateUser()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await h.heardYou()
        _ = await h.runFromFixture("open Notes and write hello", timeout: .seconds(12))
        typing.cancel()
        let t = typedAt.withLock { $0 }
        let gap = t.map { lastInput.withLock { $0 }.duration(to: $0) }
        #expect(gap.map { $0 >= .seconds(Leases.userRecency) } == true, "typed \(gap as Any) after your last input")
        #expect(targetOf(h.model.allRequests.dropFirst().first) == "Notes")
    }

    /// An open in front (granted, or the app brought itself forward) and then `type`: the task
    /// stays in the opened app, never moved back behind to the app it was asked in.
    @Test("P2: open in front, then type: the task stays in the opened app", arguments: [false, true])
    func frontOpenThenType(selfActivating: Bool) async {
        let scene = OpenBehindScene()
        let h = await Harness(scripts: ["on o1\n" + #"open app "Notes""# + "\n" + #"type "hello""#, "on o2\n" + #"done "ok""#],
                              scene: scene, configure: { $0.confirmations = .never })
        await h.input.setLaunches("Notes", 600)
        await h.input.setOnPerform { a in
            switch a {
            case .activate(let pid): scene.switchTo(pid)
            case .open(.app, "Notes", let activate):
                scene.launch(OpenBehindScene.notes)
                if activate || selfActivating { scene.switchTo(600) }
            default: break
            }
        }
        _ = await h.runFromFixture("open Notes and write hello", timeout: .seconds(8))
        let second = "\(h.model.allRequests.dropFirst().first ?? [])"
        #expect(targetOf(h.model.allRequests.dropFirst().first) == "Notes")
        #expect(!second.contains("stale"), "the type was refused as stale: \(second.prefix(400))")
        #expect(await h.input.actions.contains(.type("hello", sensitive: false)))
    }
}
