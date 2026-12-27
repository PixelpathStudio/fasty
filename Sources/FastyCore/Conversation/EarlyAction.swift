import FastyPlatform
import Foundation

// Acting while the user is still speaking (realtime plan 4.1, W1): one policy, one context
// with every input it reads, one verdict. The listening pipeline fills in what it knows about
// the speech; the session asks the policy for each open the task model writes while the
// sentence is still being said (`Session.harmless`).

/// What an early step does.
public enum EarlyKind: String, Sendable, Equatable, Codable {
    /// Open or switch to an app.
    case app
    /// Open an address.
    case url
}

/// Everything the early-action policy reads.
public struct EarlyContext: Sendable, Equatable {
    // From the listening pipeline.
    /// The talk key is held (or its press is still draining).
    public var pushToTalk = false
    /// "Act while I speak" is on and the microphone is not muted.
    public var actWhileSpeaking = true
    /// Locked, asleep or switched user.
    public var systemPaused = false
    public var hasVoiceProfile = false
    /// The voice check's interim answer for the speech in progress.
    public var speaker: SpeakerMatch = .unknown
    /// Another voice in the last 10 s, a call, or another app recording.
    public var conversation = false
    /// The Mac plays sound that is not taken out of the microphone.
    public var unfilteredMedia = false
    /// He spoke to Fasty in the last 20 s. Hands-free, nothing acts before the Gate's yes
    /// outside that window, harmless steps included (final plan 4.2).
    public var engaged = false
    public init() {}
}

public enum EarlyVerdict: Sendable, Equatable {
    case act
    case refuse

    public var allows: Bool { self == .act }
}

/// The one early-action policy (realtime plan 4.1).
public enum EarlyActionPolicy {
    public static func decide(_ kind: EarlyKind, _ c: EarlyContext) -> EarlyVerdict {
        guard c.actWhileSpeaking, !c.systemPaused else { return .refuse }
        if !c.pushToTalk {
            // Hands-free: only his matched voice, inside the engaged window, with nobody else
            // talking and none of the Mac's own sound in the microphone; and only apps, since an
            // address heard hands-free may still be changed by the words to come.
            guard c.hasVoiceProfile, c.speaker == .me, c.engaged, !c.conversation, !c.unfilteredMedia, kind == .app else { return .refuse }
        }
        return .act
    }
}
