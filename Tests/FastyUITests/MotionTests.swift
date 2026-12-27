import FastyCore
import Foundation
import Testing
@testable import FastyUI

/// Personality through motion (realtime X5): the pure rules behind Fasty's reactions, the stop
/// freeze and the shared ring clock, and how the app's model drives them.
@Suite("Fasty's motion")
struct FastyMotionTests {
    let start = Date(timeIntervalSinceReferenceDate: 1000)

    func samples(_ r: FastyReaction, reduceMotion: Bool = false) -> [FastyPose] {
        stride(from: 0.0, through: r.duration + 0.05, by: 0.005).map {
            FastyMotion.pose(ReactionBeat(r, at: start), now: start.addingTimeInterval($0), reduceMotion: reduceMotion)
        }
    }

    @Test("Each reaction is built from the brand's snap and settle")
    func durationsFromTokens() {
        #expect(abs(FastyReaction.ready.duration - (0.12 + 0.10 + 0.40)) < 1e-9)
        #expect(abs(FastyReaction.changed.duration - (0.12 + 0.44)) < 1e-9)
        #expect(abs(FastyReaction.done.duration - (0.12 + 0.44)) < 1e-9)
        #expect(FastyMotion.snap == FastyTheme.Motion.snapSeconds && FastyMotion.settle == FastyTheme.Motion.settleSeconds)
    }

    @Test("At rest before a reaction, after it, and with none")
    func restOutside() {
        for r in FastyReaction.allCases {
            let beat = ReactionBeat(r, at: start)
            #expect(FastyMotion.pose(beat, now: start.addingTimeInterval(-0.01), reduceMotion: false) == .rest)
            #expect(FastyMotion.pose(beat, now: start.addingTimeInterval(r.duration + 0.001), reduceMotion: false) == .rest)
            #expect(FastyMotion.pose(beat, now: start.addingTimeInterval(5), reduceMotion: true) == .rest)
            #expect(!FastyMotion.isActive(beat, now: start.addingTimeInterval(r.duration + 0.001)))
            #expect(FastyMotion.isActive(beat, now: start.addingTimeInterval(0.05)))
        }
        #expect(FastyMotion.pose(nil, now: start, reduceMotion: false) == .rest)
    }

    @Test("Small and in character: a dart forward, a glance back, a hop; never more")
    func shapes() throws {
        let ready = samples(.ready)
        #expect(ready.allSatisfy { $0.tilt >= 0 && $0.tilt <= FastyMotion.dartTilt + 1e-9 && $0.lift == 0 && $0.echo <= 1 })
        let peak = try #require(ready.map(\.tilt).max())
        #expect(abs(peak - FastyMotion.dartTilt) < 0.01)
        #expect(ready.contains { $0.echo > 0.99 }, "the echo flashes fully")

        let changed = samples(.changed)
        #expect(changed.allSatisfy { $0.tilt <= 0 && $0.tilt >= FastyMotion.glanceTilt - 1e-9 && $0.lift == 0 && $0.echo == 0 })
        #expect(changed.contains { $0.tilt < FastyMotion.glanceTilt + 0.01 })

        let done = samples(.done)
        #expect(done.allSatisfy { $0.tilt == 0 && $0.lift >= 0 && $0.lift <= FastyMotion.hopLift + 1e-9 && $0.echo <= 0.6 + 1e-9 })
        #expect(done.contains { $0.lift > FastyMotion.hopLift - 0.01 })
    }

    @Test("Motion is continuous: no frame jumps")
    func continuous() {
        for r in FastyReaction.allCases {
            let s = samples(r)
            for (a, b) in zip(s, s.dropFirst()) {
                #expect(abs(a.tilt - b.tilt) < 1.0 && abs(a.lift - b.lift) < 0.5, "\(r)")
            }
        }
    }

    @Test("Reduce Motion: nothing turns or lifts; the echo shows steady, then goes")
    func reduceMotion() {
        for r in FastyReaction.allCases {
            let s = samples(r, reduceMotion: true)
            #expect(s.allSatisfy { $0.tilt == 0 && $0.lift == 0 })
        }
        let ready = samples(.ready, reduceMotion: true).filter { $0.echo > 0 }
        #expect(!ready.isEmpty && Set(ready.map(\.echo)).count == 1, "steady, no fade")
        #expect(samples(.changed, reduceMotion: true).allSatisfy { $0 == .rest })
    }

    @Test("The chip's tone picks the reaction; left open gets none")
    func fromTone() {
        #expect(FastyReaction(tone: OutcomeLine.ready("Safari").tone) == .ready)
        #expect(FastyReaction(tone: OutcomeLine.learnedShortcut.tone) == .ready)
        #expect(FastyReaction(tone: OutcomeLine.switched(to: "Chrome").tone) == .changed)
        #expect(FastyReaction(tone: OutcomeLine.wentBack(to: "Notes").tone) == .changed)
        #expect(FastyReaction(tone: OutcomeLine.opened("youtube.com").tone) == .done)
        #expect(FastyReaction(tone: OutcomeLine.leftOpen("Safari").tone) == nil)
    }

    @Test("A pending stop stands Fasty up straight, whatever its mood")
    func frozenPose() {
        for m in FastyMood.allCases {
            #expect(m.tilt + FastyMotion.frozen(m).tilt == 0)
            #expect(FastyMotion.frozen(m).lift == 0 && FastyMotion.frozen(m).echo == 0)
        }
    }

    @Test("Between moods Fasty leans across from where it was")
    func carriedLean() {
        #expect(FastyMood.working.tilt + FastyMotion.carriedLean(from: .listening, to: .working) == FastyMood.listening.tilt)
        #expect(FastyMotion.carriedLean(from: .ready, to: .ready) == 0)
    }

    @Test("The ring clock turns, holds while frozen, and turns on from where it held")
    func ringClock() {
        var c = RingClock()
        let a0 = c.angle(at: start, reduceMotion: false)
        let a1 = c.angle(at: start.addingTimeInterval(0.35), reduceMotion: false)
        #expect(abs(((a1 - a0 + 360).truncatingRemainder(dividingBy: 360)) - 90) < 1e-6, "a quarter turn in a quarter period")
        c.freeze(at: start)
        c.freeze(at: start.addingTimeInterval(1))  // the first freeze counts
        #expect(c.frozen)
        #expect(c.angle(at: start.addingTimeInterval(3), reduceMotion: false) == a0)
        c.thaw(at: start.addingTimeInterval(3))
        #expect(!c.frozen)
        #expect(abs(c.angle(at: start.addingTimeInterval(3), reduceMotion: false) - a0) < 1e-6, "no jump on thaw")
        #expect(abs(c.angle(at: start.addingTimeInterval(3.35), reduceMotion: false) - a1) < 1e-6)
        #expect(c.angle(at: start.addingTimeInterval(7), reduceMotion: true) == 0)
        for t in stride(from: 0.0, to: 5, by: 0.13) {
            let a = c.angle(at: start.addingTimeInterval(t), reduceMotion: false)
            #expect(a >= 0 && a < 360)
        }
    }
}

@Suite("The model drives Fasty's motion")
@MainActor
struct MotionModelTests {
    func model() -> AppModel {
        let m = AppModel(settings: AppSettings())
        m.messageTimeScale = 0.001
        return m
    }

    @Test("A chip makes Fasty react when it shows, not when it is queued")
    func reactsWithTheChip() {
        let m = model()
        m.showBrief("Next: add lunch with Rao")
        m.showOutcome(.ready("Safari"))
        #expect(m.reaction == nil, "the chip waits behind a line")
        m.advanceBrief()
        #expect(m.brief == "Safari ready")
        #expect(m.reaction?.reaction == .ready)
        m.showOutcome(.switched(to: "Chrome"))
        m.advanceBrief()
        #expect(m.reaction?.reaction == .changed)
    }

    @Test("Left open: the chip shows, Fasty does not react")
    func leftOpenNoReaction() {
        let m = model()
        m.showOutcome(.leftOpen("Safari"))
        #expect(m.brief == "Safari left open")
        #expect(m.reaction == nil)
    }

    @Test("Done hops; the reaction clears itself when it is over")
    func doneAndClear() async throws {
        let m = model()
        m.markDone()
        #expect(m.reaction?.reaction == .done)
        // The main actor may be busy with other suites' drawing: wait for the clear, not a fixed time.
        let deadline = Date().addingTimeInterval(30)
        while m.reaction != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(m.reaction == nil)
    }

    @Test("The session's freeze holds the ring; its end thaws it; nothing else does")
    func stopFreeze() {
        let m = model()
        m.state = .acting
        let t = Date()
        m.softStop(true, at: t)
        #expect(m.stopPending && m.ringClock.frozen)
        m.softStop(true, at: t.addingTimeInterval(1))
        #expect(m.ringClock.frozenAt == t, "a second freeze keeps the first")
        m.softStop(false, at: t.addingTimeInterval(0.5))
        #expect(!m.stopPending && !m.ringClock.frozen && m.ringClock.held == 0.5)

        m.softStop(true)
        m.state = .settling
        m.state = .idle
        #expect(m.stopPending, "only the session's event ends the freeze")
        m.softStop(false)
        #expect(!m.stopPending)
    }

    @Test("The puck's ring: needs-you first, then a pending stop, then working")
    func ringKind() {
        let m = model()
        m.state = .acting
        #expect(FastyPuck(model: m, hovering: false).ringKind == .working)
        m.softStop(true)
        #expect(FastyPuck(model: m, hovering: false).ringKind == .held)
        m.pendingQuestion = PendingQuestion(text: "Which Martha?", options: [])
        #expect(FastyPuck(model: m, hovering: false).ringKind == .asking)
    }
}

@Suite("First run: say it all in one breath (X4 part 2)")
struct BreathDemoTests {
    /// The first time in the scene a frame matches, stepping 10 ms.
    func firstTime(_ s: BreathDemo.Scene, _ i: Int, _ match: (BreathDemo.Frame) -> Bool) -> TimeInterval? {
        stride(from: 0.0, through: s.length, by: 0.01).first { match(BreathDemo.frame(s, index: i, at: $0)) }
    }

    @Test("One breath comes after the voice step and before Done, in both modes")
    func step() {
        #expect(OnboardingStep.allCases.suffix(2) == [.breath, .done])
        #expect(OnboardingStep.breath.title == "One breath")
        #expect(OnboardingStep.voice.moved(by: 1, justTalk: true) == .breath)
        #expect(OnboardingStep.setup.moved(by: 1, justTalk: false) == .breath)
        #expect(OnboardingStep.breath.moved(by: -1, justTalk: false) == .setup)
        #expect(OnboardingStep.breath.moved(by: -1, justTalk: true) == .voice)
        #expect(OnboardingStep.breath.moved(by: 1, justTalk: true) == .done)
    }

    @Test("Something is ready while you are still talking")
    func readyWhileTalking() throws {
        let s = BreathDemo.standard.scenes[0]
        let t = try #require(firstTime(s, 0) { $0.chip == .ready("Safari") })
        #expect(t < s.speechEnd)
        #expect(BreathDemo.frame(s, index: 0, at: t).listening)
        #expect(BreathDemo.frame(s, index: 0, at: t).beat?.reaction == .ready)
        let done = BreathDemo.frame(s, index: 0, at: s.length - 0.01)
        #expect(done.done && done.chip == .opened("youtube.com") && done.mood == .done)
    }

    @Test("“No, Chrome” switches while you talk")
    func switching() throws {
        let on = BreathDemo.standard.scenes[1]
        let t = try #require(firstTime(on, 1) { $0.chip == .switched(to: "Chrome") })
        #expect(t > on.wordEnd(3) && t < on.speechEnd)
        #expect(BreathDemo.frame(on, index: 1, at: t).beat?.reaction == .changed)
    }

    @Test("“Stop” holds Fasty still within half a second")
    func stop() throws {
        let on = BreathDemo.standard.scenes[2]
        #expect(BreathDemo.frame(on, index: 2, at: 0).working, "a task is running when the scene starts")
        let frozen = try #require(firstTime(on, 2) { $0.frozen })
        #expect(frozen - on.wordEnd(0) <= 0.5)
        let stopped = try #require(firstTime(on, 2) { $0.stopped })
        #expect(stopped > frozen)
        let end = BreathDemo.frame(on, index: 2, at: on.length - 0.01)
        #expect(!end.working && !end.frozen && end.fastyLine == "Stopped.")
    }

    @Test("The demo only ever shows what Fasty does mid-sentence: opens and switches, never a send")
    func onlySafeChips() {
        for s in BreathDemo.standard.scenes {
            for (_, e) in s.timeline {
                guard case .chip(let c) = e else { continue }
                #expect(c.tone != .attention)
                switch c {
                case .ready, .switched, .opened: break
                default: Issue.record("unexpected chip \(c)")
                }
            }
        }
    }

    @Test("The loop repeats, scene by scene")
    func loop() {
        let demo = BreathDemo.standard
        #expect(demo.frame(at: 1.3) == demo.frame(at: 1.3 + demo.length))
        #expect(demo.frame(at: demo.start(of: 1) + 0.01).scene == 1)
        #expect(demo.frame(at: demo.start(of: 2) + 0.01).scene == 2)
        #expect(demo.frame(at: demo.length - 0.01).scene == 2)
    }

    @Test("Reduce Motion stills show each scene's point")
    func stills() {
        let s = BreathDemo.standard.stills
        #expect(s.count == 3)
        #expect(s[0].listening && s[0].chip == .ready("Safari"))
        #expect(s[1].listening && s[1].chip == .switched(to: "Chrome"))
        #expect(s[2].frozen && s[2].heard == "Stop")
    }

    @Test("The teaching says when this setup starts at the end instead")
    func note() {
        #expect(BreathDemo.note(mode: .holdToTalk, hasVoice: false, actWhileSpeaking: true) == nil)
        #expect(BreathDemo.note(mode: .handsFree, hasVoice: true, actWhileSpeaking: true) == nil)
        #expect(BreathDemo.note(mode: .handsFree, hasVoice: false, actWhileSpeaking: true)?.contains("voice is set up") == true)
        #expect(BreathDemo.note(mode: .handsFree, hasVoice: true, actWhileSpeaking: false)?.contains("is off") == true)
    }

    @Test("VoiceOver reads the scene")
    func voiceOver() {
        let demo = BreathDemo.standard
        let text = BreathStill.describe(demo.stills[0], caption: demo.scenes[0].caption)
        #expect(text.hasPrefix("Example."))
        #expect(text.contains("Safari ready"))
        #expect(BreathStill.describe(demo.stills[2], caption: demo.scenes[2].caption).contains("holds still"))
    }
}

/// One Fasty cursor per window a task acts in (VISIBLE_MULTITASK_PLAN 9).
@Suite("Fasty's cursors")
struct FastyCursorsTests {
    @Test("Each window's cursor moves to its own target and fades after a few seconds without action")
    func aCursorPerWindow() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var c = FastyCursors()
        c.move(window: 7, to: CGPoint(x: 10, y: 10), at: t0)
        c.move(window: 9, to: CGPoint(x: 900, y: 10), at: t0.addingTimeInterval(2))
        #expect(c.points == [7: CGPoint(x: 10, y: 10), 9: CGPoint(x: 900, y: 10)])
        // The next action in window 7 moves only its cursor.
        c.move(window: 7, to: CGPoint(x: 40, y: 50), at: t0.addingTimeInterval(2.5))
        #expect(c.points[9] == CGPoint(x: 900, y: 10))
        #expect(c.points[7] == CGPoint(x: 40, y: 50))
        c.fade(at: t0.addingTimeInterval(4.9))
        #expect(c.points.count == 2)
        c.fade(at: t0.addingTimeInterval(5.0))
        #expect(c.points.keys.sorted() == [7])
        c.fade(at: t0.addingTimeInterval(5.5))
        #expect(c.points.isEmpty)
        c.move(window: nil, to: .zero, at: t0)
        c.clear()
        #expect(c.points.isEmpty)
    }
}
