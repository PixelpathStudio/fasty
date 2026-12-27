import FastyCore
import Foundation
import SwiftUI

/// "Say it all in one breath" (realtime plan X4 part 2): first run's teaching. Three short scenes
/// play on a loop, drawn with the island's own puck, bubble and chips, so what you learn is what
/// you will see: something opens while you are still talking, "no, Chrome" switches, and "stop"
/// holds Fasty still at once. With Reduce Motion the scenes are shown as stills.
///
/// The script is pure data, so the teaching is tested against the behaviour it describes.
struct BreathDemo: Sendable {
    enum Event: Equatable, Sendable {
        /// What happened on screen, as the island's chip says it; Fasty reacts by its tone.
        case chip(OutcomeLine)
        /// Fasty starts working on the request (at the end of speech).
        case working
        /// "Stop" heard: everything holds still.
        case freeze
        /// The stop is committed: the work ends.
        case stopped
        /// The request is done.
        case done
    }

    struct Scene: Sendable {
        var caption: String
        var words: [String]
        /// Fasty is already working when the scene starts (the stop scene), with this line.
        var workingLine: String?
        /// Each event comes `delay` seconds after the end of word `after` (its index).
        var events: [(after: Int, delay: TimeInterval, event: Event)]
        /// When the first word starts.
        var lead: TimeInterval = 0.5
        /// The moment shown as a still with Reduce Motion, after the end of word `stillAfter`.
        var stillAfter: (word: Int, delay: TimeInterval)
        /// How long the scene stays after its last event.
        var tail: TimeInterval = 1.6

        /// Seconds from one word's start to the next: an easy speaking pace.
        static let wordGap: TimeInterval = 0.32

        func wordEnd(_ i: Int) -> TimeInterval { lead + Double(i + 1) * Self.wordGap }
        var speechEnd: TimeInterval { wordEnd(words.count - 1) }

        /// Events with their times, in order.
        var timeline: [(at: TimeInterval, event: Event)] {
            events.map { (wordEnd($0.after) + $0.delay, $0.event) }.sorted { $0.at < $1.at }
        }

        var length: TimeInterval { max(speechEnd, timeline.last?.at ?? 0) + tail }
        var stillMoment: TimeInterval { wordEnd(stillAfter.word) + stillAfter.delay }
    }

    /// What the stage shows at one moment.
    struct Frame: Equatable, Sendable {
        var scene: Int
        /// Your words so far.
        var heard: String
        /// You are still talking.
        var listening: Bool
        /// The latest chip.
        var chip: OutcomeLine?
        var working: Bool
        var frozen: Bool
        var stopped: Bool
        var done: Bool
        /// Fasty's line when it is not your words ("Filling in the form", "Stopped.").
        var fastyLine: String?
        /// Fasty's latest reaction, on the scene's own clock (seconds since its start).
        var beat: ReactionBeat?
        /// The working ring's clock, on the same clock.
        var ring: RingClock

        var mood: FastyMood {
            if done { return .done }
            if working { return .working }
            if listening { return .listening }
            return .ready
        }
    }

    var scenes: [Scene]

    /// The three scenes, as Fasty behaves: something is ready before you finish; "no, Chrome"
    /// switches while you talk; "stop" holds Fasty still on the word and commits when you go quiet.
    static var standard: BreathDemo {
        BreathDemo(scenes: [
            Scene(caption: "Safari is ready before you finish.",
                  words: ["Open", "Safari", "and", "find", "lo-fi", "on", "YouTube"],
                  events: [(2, 0.15, .chip(.ready("Safari"))),
                           (6, 0.5, .working),
                           (6, 1.7, .chip(.opened("youtube.com"))),
                           (6, 1.7, .done)],
                  stillAfter: (4, 0.1)),
            Scene(caption: "Changed your mind? Say “no, Chrome” to switch.",
                  words: ["Open", "Safari,", "no,", "Chrome,", "and", "play", "lo-fi"],
                  events: [(1, 0.35, .chip(.ready("Safari"))), (6, 0.5, .working), (6, 1.7, .done),
                           (3, 0.25, .chip(.switched(to: "Chrome"))), (6, 1.7, .chip(.opened("youtube.com")))],
                  stillAfter: (4, 0.1)),
            Scene(caption: "Say stop anytime. I hold still at once.",
                  words: ["Stop"],
                  workingLine: "Filling in the form",
                  events: [(0, 0.12, .freeze), (0, 0.4, .stopped)],
                  lead: 1.4,
                  stillAfter: (0, 0.2),
                  tail: 2),
        ])
    }

    /// One pass through every scene.
    var length: TimeInterval { scenes.reduce(0) { $0 + $1.length } }

    /// The stage `t` seconds into the loop.
    func frame(at t: TimeInterval) -> Frame {
        var local = t.truncatingRemainder(dividingBy: length)
        if local < 0 { local += length }
        for (i, s) in scenes.enumerated() {
            if local < s.length || i == scenes.count - 1 { return Self.frame(s, index: i, at: local) }
            local -= s.length
        }
        return Self.frame(scenes[0], index: 0, at: 0)
    }

    /// Each scene's still (Reduce Motion), in order.
    var stills: [Frame] {
        scenes.enumerated().map { Self.frame($1, index: $0, at: $1.stillMoment) }
    }

    /// Where scene `index` starts in the loop.
    func start(of index: Int) -> TimeInterval {
        scenes.prefix(index).reduce(0) { $0 + $1.length }
    }

    static func frame(_ s: Scene, index: Int, at t: TimeInterval) -> Frame {
        let spoken = s.words.indices.filter { s.lead + Double($0) * Scene.wordGap <= t }.count
        var f = Frame(scene: index, heard: s.words.prefix(spoken).joined(separator: " "),
                      listening: t >= s.lead && t < s.speechEnd, chip: nil,
                      working: s.workingLine != nil, frozen: false, stopped: false, done: false,
                      fastyLine: s.workingLine, beat: nil, ring: RingClock())
        for (at, e) in s.timeline where at <= t {
            switch e {
            case .chip(let c):
                f.chip = c
                if let r = FastyReaction(tone: c.tone) { f.beat = ReactionBeat(r, at: clock(at)) }
            case .working:
                f.working = true
            case .freeze:
                f.frozen = true
                f.ring.freeze(at: clock(at))
            case .stopped:
                f.frozen = false
                f.stopped = true
                f.working = false
                f.fastyLine = "Stopped."
            case .done:
                f.working = false
                f.done = true
            }
        }
        return f
    }

    /// A scene's seconds as a date, for the motion rules.
    static func clock(_ t: TimeInterval) -> Date { Date(timeIntervalSinceReferenceDate: t) }

    /// What the teaching must add for this setup, so it never promises what Fasty won't do.
    static func note(mode: ListeningMode, hasVoice: Bool, actWhileSpeaking: Bool) -> String? {
        if !actWhileSpeaking {
            return "“Open apps while I'm still talking” is off, so I start when you finish. Turn it on in Settings › How Fasty works for you."
        }
        if mode == .handsFree, !hasVoice {
            return "Until your voice is set up, I start when you finish each sentence. Hold ⌥Space and I start while you talk."
        }
        return nil
    }
}

/// The demo's stage: a strip of desktop with Fasty's puck and its bubble, as under the notch.
struct BreathStage: View {
    var demo: BreathDemo
    /// A fixed point in the loop (the gallery); nil plays live.
    var moment: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        if reduceMotion {
            // Stills, one per scene: nothing moves.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(demo.stills.enumerated()), id: \.offset) { i, f in
                    BreathStill(frame: f, caption: demo.scenes[i].caption, at: demo.scenes[i].stillMoment, compact: true)
                }
            }
        } else if let moment {
            scene(at: moment)
        } else {
            TimelineView(.animation) { t in scene(at: t.date.timeIntervalSince(started)) }
        }
    }

    private func scene(at t: TimeInterval) -> some View {
        let f = demo.frame(at: t)
        let local = t.truncatingRemainder(dividingBy: demo.length) - demo.start(of: f.scene)
        return BreathStill(frame: f, caption: demo.scenes[f.scene].caption, at: local, compact: false, sceneCount: demo.scenes.count)
    }
}

/// One moment of a scene, with its caption.
struct BreathStill: View {
    var frame: BreathDemo.Frame
    var caption: String
    /// Seconds into the scene, for Fasty's reaction and the ring.
    var at: TimeInterval
    var compact: Bool
    var sceneCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: FastyTheme.Radius.medium, style: .continuous)
                    .fill(FastyTheme.raised)
                    .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium, style: .continuous).strokeBorder(FastyTheme.line))
                VStack(spacing: 6) {
                    puck
                    if let line {
                        IslandBubble(line: line, listening: frame.listening)
                    }
                    if let chip = frame.chip {
                        IslandBubble(line: IslandLine(.outcome(chip.tone), chip.text))
                            .id(chip.text)
                            .transition(.opacity)
                    }
                }
                .padding(.top, 12)
            }
            .frame(height: compact ? 150 : 176)
            HStack(alignment: .firstTextBaseline) {
                Text(caption).font(.system(size: 13, weight: .semibold))
                Spacer()
                if sceneCount > 1 {
                    HStack(spacing: 4) {
                        ForEach(0..<sceneCount, id: \.self) { i in
                            Circle().fill(i == frame.scene ? FastyTheme.primary : FastyTheme.line).frame(width: 5, height: 5)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.describe(frame, caption: caption))
    }

    /// The bubble: your words while you talk (and while a "stop" holds), else Fasty's line, else what you just said
    /// until the request is done.
    private var line: IslandLine? {
        if frame.listening { return IslandLine(.user, frame.heard.isEmpty ? "Listening…" : frame.heard) }
        if frame.frozen, !frame.heard.isEmpty { return IslandLine(.user, frame.heard) }
        if let l = frame.fastyLine { return IslandLine(frame.stopped ? .notice : .thought, l) }
        if !frame.done, !frame.heard.isEmpty { return IslandLine(.user, frame.heard) }
        return nil
    }

    private var puck: some View {
        let now = BreathDemo.clock(at)
        let pose = FastyMotion.pose(frame.beat, now: now, reduceMotion: reduceMotion)
            + (frame.frozen ? FastyMotion.frozen(frame.mood) : .rest)
        let ring: FastyPuck.RingKind = frame.frozen ? .held : frame.working ? .working : frame.listening ? .hearing : .none
        return ZStack {
            PuckDisc()
            PuckRing(kind: ring, angle: frame.ring.angle(at: now, reduceMotion: reduceMotion))
            PosedCharacter(mood: frame.mood, size: (31 * FastyPuck.scale).rounded(), pose: pose, activity: SpeechActivity())
                .offset(x: 0.5)
                .modifier(PuckFaceScheme())
        }
        .frame(width: FastyPuck.size, height: FastyPuck.size)
    }

    /// What VoiceOver reads for the scene.
    static func describe(_ f: BreathDemo.Frame, caption: String) -> String {
        var parts = ["Example. " + caption]
        if !f.heard.isEmpty { parts.append("You say: \(f.heard).") }
        if let c = f.chip { parts.append("Fasty: \(c.text).") }
        if f.frozen { parts.append("Fasty holds still.") }
        if let l = f.fastyLine, f.stopped { parts.append(l) }
        return parts.joined(separator: " ")
    }
}
