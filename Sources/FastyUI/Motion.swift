import FastyCore
import Foundation
import SwiftUI

// Personality through motion (realtime plan X5).
//
// Fasty reacts to what happens with the brand's two motions only (docs/BRAND_PLAN.md §6: a
// 120 ms snap and a 220 ms settle) and the brand's three levers only: the tilt, a small lift and
// the yellow-to-orange flash echo. The body is never stretched, squashed or recoloured, and no
// words are added: the chip already says what happened. With Reduce Motion nothing moves; the
// echo still shows for the moment, without a fade.

/// A one-shot reaction of Fasty in the puck.
public enum FastyReaction: String, CaseIterable, Sendable {
    /// Something opened while you talk ("Safari ready"), or a learned shortcut: a dart forward
    /// and a flash of the echo.
    case ready
    /// A change or an undo ("Switched to Chrome", "Went back to Notes"): a glance back.
    case changed
    /// Done: a small hop with a softer flash.
    case done

    /// The reaction to a chip, by its tone. "Left open" gets none: nothing was done for you,
    /// and the chip's own mark asks for a look.
    public init?(tone: OutcomeLine.Tone) {
        switch tone {
        case .ready, .learned: self = .ready
        case .changed: self = .changed
        case .done: self = .done
        case .attention: return nil
        }
    }

    /// How long the reaction lasts, from its start back to rest.
    public var duration: TimeInterval {
        switch self {
        case .ready: FastyMotion.snap + FastyMotion.echoHold + FastyMotion.echoFade
        case .changed, .done: FastyMotion.snap + 2 * FastyMotion.settle
        }
    }
}

/// When a reaction started.
public struct ReactionBeat: Equatable, Sendable {
    public var reaction: FastyReaction
    public var at: Date
    public init(_ reaction: FastyReaction, at: Date) {
        self.reaction = reaction
        self.at = at
    }
}

/// How Fasty is posed on top of its mood: an added tilt (degrees, positive leans forward), a lift
/// (points up) and the flash echo (0…1). Nothing else may change.
public struct FastyPose: Equatable, Sendable {
    public var tilt: Double
    public var lift: Double
    public var echo: Double

    public init(tilt: Double = 0, lift: Double = 0, echo: Double = 0) {
        self.tilt = tilt
        self.lift = lift
        self.echo = echo
    }

    public static let rest = FastyPose()

    public static func + (a: FastyPose, b: FastyPose) -> FastyPose {
        FastyPose(tilt: a.tilt + b.tilt, lift: a.lift + b.lift, echo: max(a.echo, b.echo))
    }
}

/// The pure rules behind Fasty's motion, so they can be tested without drawing.
public enum FastyMotion {
    static let snap = FastyTheme.Motion.snapSeconds
    static let settle = FastyTheme.Motion.settleSeconds
    /// The echo stays lit a moment before it fades.
    static let echoHold = 0.10
    static let echoFade = 0.40

    /// The largest tilt and lift a reaction adds: small, so Fasty never looks thrown about.
    public static let dartTilt = 6.0
    public static let glanceTilt = -8.0
    public static let hopLift = 3.0
    /// The echo's brightness when a reaction shows it with Reduce Motion (no fade).
    static let stillEcho = 0.85

    /// Fasty's pose `now` for a reaction that started at `beat.at`. At rest before it starts and
    /// once it is over. With Reduce Motion: no tilt, no lift; the echo shows, steady, for the
    /// reaction's length.
    public static func pose(_ beat: ReactionBeat?, now: Date, reduceMotion: Bool) -> FastyPose {
        guard let beat else { return .rest }
        let t = now.timeIntervalSince(beat.at)
        guard t >= 0, t < beat.reaction.duration else { return .rest }
        if reduceMotion {
            switch beat.reaction {
            case .ready: return FastyPose(echo: stillEcho)
            case .done: return FastyPose(echo: 0.6)
            case .changed: return .rest
            }
        }
        switch beat.reaction {
        case .ready:
            return FastyPose(tilt: dartTilt * swing(t, rise: snap, hold: 0, fall: 2 * settle),
                             echo: swing(t, rise: snap, hold: echoHold, fall: echoFade))
        case .changed:
            return FastyPose(tilt: glanceTilt * swing(t, rise: snap, hold: 0, fall: 2 * settle))
        case .done:
            return FastyPose(lift: hopLift * swing(t, rise: snap, hold: 0, fall: 2 * settle),
                             echo: 0.6 * swing(t, rise: snap, hold: 0, fall: echoFade))
        }
    }

    /// Whether a reaction is still moving `now` (the puck redraws only then).
    public static func isActive(_ beat: ReactionBeat?, now: Date) -> Bool {
        guard let beat else { return false }
        let t = now.timeIntervalSince(beat.at)
        return t >= 0 && t < beat.reaction.duration
    }

    /// A pending stop ("stop" heard, not yet committed): Fasty stands up straight and holds
    /// still, whatever its mood leaned. The working ring holds too (`RingClock`).
    public static func frozen(_ mood: FastyMood) -> FastyPose {
        FastyPose(tilt: -mood.tilt)
    }

    /// Moving from one mood to the next, Fasty leans across instead of jumping: the new mood's
    /// tilt starts from the old one's, offset by this much, and settles to it.
    public static func carriedLean(from old: FastyMood, to new: FastyMood) -> Double {
        old.tilt - new.tilt
    }

    /// 0 → 1 with an ease-out over `rise`, holds, then 1 → 0 with an ease-in-out over `fall`.
    static func swing(_ t: TimeInterval, rise: TimeInterval, hold: TimeInterval, fall: TimeInterval) -> Double {
        if t <= 0 { return 0 }
        if t < rise {
            let x = t / rise
            return 1 - (1 - x) * (1 - x)
        }
        if t < rise + hold { return 1 }
        let x = (t - rise - hold) / fall
        if x >= 1 { return 0 }
        let e = x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2
        return 1 - e
    }
}

/// The working ring's clock. The ring turns once every `period` while Fasty works, stops where
/// it is while a stop is pending, and turns on from there if the words go on ("stop the
/// music"). The puck and the capsules read the same clock, so they hold together.
public struct RingClock: Equatable, Sendable {
    public static let period: TimeInterval = 1.4
    public private(set) var frozenAt: Date?
    /// Time spent held, taken out of the turning.
    public private(set) var held: TimeInterval = 0

    public init() {}

    public var frozen: Bool { frozenAt != nil }

    public mutating func freeze(at t: Date) {
        guard frozenAt == nil else { return }
        frozenAt = t
    }

    public mutating func thaw(at t: Date) {
        guard let f = frozenAt else { return }
        held += max(0, t.timeIntervalSince(f))
        frozenAt = nil
    }

    /// Degrees, 0 ..< 360. Still (0) with Reduce Motion.
    public func angle(at now: Date, reduceMotion: Bool) -> Double {
        if reduceMotion { return 0 }
        let t = (frozenAt ?? now).timeIntervalSinceReferenceDate - held
        let turn = t.truncatingRemainder(dividingBy: Self.period) / Self.period
        return (turn < 0 ? turn + 1 : turn) * 360
    }
}

/// Draws `content` live (every frame while not paused), or once at a fixed moment (the gallery,
/// tests and the onboarding demo's stills).
struct MomentView<Content: View>: View {
    var moment: Date?
    var paused: Bool
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        if let moment {
            content(moment)
        } else {
            TimelineView(.animation(paused: paused)) { t in content(t.date) }
        }
    }
}

/// Fasty in a pose: the mood's drawing turned and lifted, with the echo's flash. Rotation is
/// about the bolt's centre (the drawing's frame is centred on it).
struct PosedCharacter: View {
    var mood: FastyMood
    var size: CGFloat
    var pose: FastyPose
    var activity: SpeechActivity

    var body: some View {
        SpeakingCharacter(mood: mood, size: size, echo: false, activity: activity, flash: pose.echo)
            .rotationEffect(.degrees(pose.tilt))
            .offset(y: -pose.lift)
    }
}

/// The puck's Fasty, live: reactions, the stop freeze and the lean between moods.
struct ReactingCharacter: View {
    var mood: FastyMood
    var size: CGFloat
    var beat: ReactionBeat?
    var frozen: Bool
    var activity: SpeechActivity
    var moment: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What is left of the lean carried over from the last mood.
    @State private var lean = 0.0

    var body: some View {
        MomentView(moment: moment, paused: !FastyMotion.isActive(beat, now: moment ?? Date())) { now in
            PosedCharacter(mood: mood, size: size,
                           pose: FastyMotion.pose(beat, now: now, reduceMotion: reduceMotion)
                               + (frozen ? FastyMotion.frozen(mood) : .rest)
                               + FastyPose(tilt: lean),
                           activity: activity)
        }
        .animation(reduceMotion ? nil : FastyTheme.Motion.snap, value: frozen)
        .onChange(of: mood) { old, new in
            guard !reduceMotion, moment == nil else { return }
            lean = FastyMotion.carriedLean(from: old, to: new)
            withAnimation(FastyTheme.Motion.settle) { lean = 0 }
        }
    }
}
