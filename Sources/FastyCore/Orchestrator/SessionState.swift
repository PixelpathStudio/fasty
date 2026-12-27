import FastyPlatform
import Foundation

/// Session states (plan 3.2).
public enum SessionState: String, Sendable, Codable, CaseIterable {
    case idle, listening, planning, acting, settling, watching, confirming, paused, degraded

    /// Transitions the state machine allows. Anything else is a bug and is logged.
    public static let allowed: [SessionState: Set<SessionState>] = [
        .idle: [.listening, .planning, .degraded],
        .listening: [.planning, .idle, .degraded],
        .planning: [.acting, .idle, .paused, .degraded, .listening, .planning],
        .acting: [.settling, .watching, .confirming, .paused, .idle, .degraded, .planning, .acting],
        .settling: [.planning, .idle, .paused, .degraded, .acting],
        .watching: [.planning, .paused, .idle, .degraded, .acting],
        .confirming: [.acting, .planning, .idle, .paused, .degraded],
        .paused: [.planning, .idle, .degraded, .listening],
        .degraded: [.idle],
    ]

    public func canMove(to next: SessionState) -> Bool {
        Self.allowed[self]?.contains(next) ?? false
    }

    /// States in which Fasty may post input to apps.
    public var mayActuate: Bool { self == .acting }

    /// States in which the user's physical input means "take over".
    public var userInputPauses: Bool { [.planning, .acting, .settling, .watching].contains(self) }

    /// States in which Escape-Escape must stop the task (plan 8.3).
    public var needsEscapeGuard: Bool { [.planning, .acting, .settling, .watching, .confirming].contains(self) }

    public var isBusy: Bool { ![.idle, .degraded].contains(self) }
}

/// Where an instruction came from.
public enum InstructionSource: String, Sendable, Codable {
    case voice, typed
    /// An answer chip or button clicked in Fasty's own window.
    case clicked
}

/// Where a stop came from (the `stop` trace, realtime plan 4.4).
public enum StopSource: String, Sendable, Equatable {
    /// "Stop" heard in the words while you were still speaking (X2).
    case partial
    /// "Stop" decided at the end of what you said.
    case utterance
    /// Escape twice or the Stop key.
    case key
    /// The Stop button in Fasty's window.
    case click
    /// Typed in Fasty's field.
    case typed
}

/// Everything the UI needs to show (plan 8.5).
public enum SessionEvent: Sendable, Equatable {
    case state(SessionState, String?)
    case say(String)
    case answer(String)
    /// A task's answer is ready while the owner is still speaking (STAGE_PLAN 8.6): shown now and
    /// never spoken over them. The task's end follows as `answer` or `explanation`, or the words
    /// turn out to be for it and it goes on.
    case answerReady(task: UUID, text: String)
    /// A question for the user, with answers they can pick (may be empty).
    case question(String, options: [String] = [])
    /// Fasty is about to act at a global point or element frame, in this window (its window
    /// number; nil when not known): each of a task's windows has its own drawn cursor
    /// (VISIBLE_MULTITASK_PLAN 9).
    case willAct(rect: CGRectBox, verb: String, window: Int?)
    /// What Fasty shows over the screen while it explains (STAGE_PLAN). Nil: nothing.
    case stage(StageView?)
    /// A line of an explanation begins to show, for the log: it is on the stage in words.
    case stageLine(String)
    case spend(dollars: Double, tier: String?)
    case notice(String)
    case error(String)
    case modeChanged(OperatingMode)
    case transcript(String, isFinal: Bool)
    /// Steps taken and seconds spent in the current task (plan 8.5, 9.6).
    case progress(steps: Int, elapsedSeconds: Double)
    /// The service tier the API used, and whether it differs from the one requested (plan 11).
    case serviceTier(requested: String?, used: String?)
    /// A short record of the task that just ended, kept so it can be shown after a relaunch (plan 11).
    case taskSummary(String)
    /// The task list changed (conversation plan 4.5): for the "+N" count and the menu bar list.
    case tasks([TaskSummary])
    /// A short line for the bubble ("Next: …", "Got it: …", "Stopped. 2 more waiting").
    case brief(String)
    /// What happened on screen, as a chip in the island ("Safari ready", "Switched to Chrome",
    /// "Safari left open"; realtime X1), on the island's display.
    case outcome(OutcomeLine)
    /// A line that stays until cleared (nil): "Got it" for a change that widens the task stays
    /// until the step it affects (conversation plan 4.9).
    case heldBrief(String?)
    /// The final answer of a task, longer than the capsule holds (SMART_DESIGN_PLAN 5.8): it
    /// opens in the reading panel beside the task list, and the capsule keeps one line of it.
    case explanation(task: UUID, text: String)
    /// A fact was kept or forgotten, or a routine learned: Settings' memory list is out of date.
    case memoryChanged
    /// "Stop" heard in words still being said froze the session (true: Fasty and its rings hold
    /// still), or the freeze ended (false: the words went on, the stop was committed, or nothing
    /// settled it in `Session.softStopLimit`). The one source of the freeze the UI shows (X2, X5).
    case softStop(Bool)
}

/// Equatable, Sendable wrapper for CGRect in events.
public struct CGRectBox: Sendable, Equatable {
    public var x, y, width, height: Double
    public init(_ r: CGRect) {
        x = r.minX
        y = r.minY
        width = r.width
        height = r.height
    }
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

import CoreGraphics
