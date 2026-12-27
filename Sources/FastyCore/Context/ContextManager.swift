import FastyPlatform
import Foundation

/// Machine facts placed in the session-static developer message (plan 7.1).
public struct MachineFacts: Sendable, Equatable {
    public var displays: [DisplayInfo]
    public var keyboardLayout: String
    public var uiLanguage: String
    public var runningApps: [String]
    public var customInstructions: String
    public var operatingMode: OperatingMode
    public var date: String

    public init(displays: [DisplayInfo], keyboardLayout: String, uiLanguage: String, runningApps: [String],
                customInstructions: String, operatingMode: OperatingMode, date: String) {
        self.displays = displays
        self.keyboardLayout = keyboardLayout
        self.uiLanguage = uiLanguage
        self.runningApps = runningApps
        self.customInstructions = customInstructions
        self.operatingMode = operatingMode
        self.date = date
    }

    public func render() -> String {
        var lines = ["# This Mac"]
        lines.append("Date: \(date)")
        let ds = displays.enumerated().map { i, d in
            "display \(i + 1): \(Int(d.frame.width))x\(Int(d.frame.height)) points" + (d.isMain ? " (main)" : "")
        }
        lines.append("Displays: " + ds.joined(separator: "; "))
        lines.append("Keyboard layout: \(keyboardLayout). System language: \(uiLanguage).")
        lines.append("Running apps: " + runningApps.prefix(30).joined(separator: ", "))
        switch operatingMode {
        case .full: break
        case .accessibilityOnly:
            lines.append("Screen Recording is not granted: you get no screenshots, only accessibility observations. Apps without accessibility cannot be seen.")
        case .guideOnly:
            lines.append("Fasty cannot act on this Mac right now (missing permissions). Only explain and show, on the stage.")
        case .unavailable:
            lines.append("Fasty can neither see nor act on this Mac right now.")
        }
        if !customInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            lines.append("# The user's custom instructions")
            lines.append(customInstructions)
        }
        return lines.joined(separator: "\n")
    }
}

/// Builds the byte-stable prefix (plan 7.1).
public enum PrefixBuilder {
    public static func prefix(facts: MachineFacts) -> [InputEntry] {
        [.developer(Prompts.developer), .developer(facts.render())]
    }
}

/// The hands' memory from call to call (SECOND_RUN_PLAN 3.B).
///
/// A call to the hands holds three parts, each with its own room, in this order:
///
/// 1. **The fixed prompt** and this Mac's facts: about 5,200 tokens, the same bytes in every call.
/// 2. **The task's record**: the request, the brief, the rows, the findings and what was already
///    done, written once as the first thing after the prompt (`Session.record`). It is never
///    written again while the conversation lasts: a change to it (a plan, a finding, a change
///    of the user's) is added as lines of the result it arrives with, so everything before
///    those lines stays byte-identical and cached.
/// 3. **The working history**: every script with its outcomes in a short form
///    (`HistoryForm.short`), failures and refusals included, and one current screen: the newest
///    full look with the changes-only looks after it. A look older than the newest full one is
///    stale, and so is every picture but the newest. What is stale is dropped, down to a look's
///    first line, all at once when it reaches `HistoryForm.staleTokens`; until then every call
///    is the one before it with something added, which is what the prompt cache can read (L17).
///
/// The sizes this is set from: the prompt 5,100 tokens, a full look 3,000 to 4,000, a picture
/// about 1,500, a script with its short outcomes 100 to 250, and what is stale at most
/// `HistoryForm.staleTokens` and one more look. A call early in a task is about 11,000 tokens
/// and one after thirty scripts between 19,000 and 38,000, so a normal call stays under
/// `tokenBudget`. Only the short history grows; at 150 to 250 tokens a script it reaches the
/// budget after some eighty scripts or more. Then, and only then, the conversation is renewed:
/// the prompt, the record as it is now, the last `stepsCarried` steps and a new full look,
/// which is about 13,000 tokens, so a renewal is never followed by another.
public struct MemoryPolicy: Sendable, Equatable {
    /// The conversation is renewed when a call's input and output reach this.
    public var tokenBudget: Int = 48_000
    /// The room for changes-only looks since the last full look, in characters (about 3,000
    /// tokens), and how many of them there may be: past either, the next look is a full one,
    /// which makes every look before it stale.
    public var changesCharacters: Int = 12_000
    public var changesLooks: Int = 6
    /// How many of the task's steps a renewed conversation is told.
    public var stepsCarried: Int = 40
    /// Two renewals with fewer scripts than this between them are a fault of the memory
    /// itself: `signal.fault` records it.
    public var renewalsApart: Int = 6
    public init() {}

    public func mustRenew(contextTokens: Int) -> Bool { contextTokens >= tokenBudget }

    /// Whether the next look must be a full one.
    public func wantsFullLook(changesCharacters c: Int, looks: Int) -> Bool {
        c >= changesCharacters || looks >= changesLooks
    }
}

/// A plain-text log of what a run did, kept locally: for the risk judge, the task's summary
/// line and a restart after a failed request. Never sent as user content. What a task learned
/// is not kept here: that is the task's findings (`TaskItem.found`).
public struct TaskLog: Sendable {
    public private(set) var lines: [String] = []
    public private(set) var userRequests: [String] = []
    public init() {}

    public mutating func user(_ text: String) {
        userRequests.append(text)
        append("USER: \(text)")
    }

    public mutating func command(_ line: String, outcome: Outcome) {
        append("  \(line)  → \(outcome)")
    }

    public mutating func event(_ text: String) { append("· \(text)") }

    private mutating func append(_ s: String) {
        lines.append(s)
        if lines.count > 400 { lines.removeFirst(100) }
    }

    public var latestRequest: String { userRequests.last ?? "" }

    public func recent(_ n: Int) -> [String] { Array(lines.suffix(n)) }

    public func render(maxLines: Int = 200) -> String {
        lines.suffix(maxLines).joined(separator: "\n")
    }
}
