import CoreGraphics
import FastyPlatform
import Foundation

/// How sure Fasty is that a request came from the user, on purpose (conversation plan 4.1).
/// Strong: typed, clicked, push-to-talk, or speech with Fasty's name while nothing else is playing.
/// Weak: hands-free speech accepted without the name, or while the Mac plays audio or is in a call.
/// A weak task always asks before anything risky, whatever the confirmation setting (plan section 6).
public enum Authority: String, Sendable, Codable, Equatable {
    case strong, weak
}

/// Why a spoken request has limited rights (no sending, deleting or paying): said in the line
/// Fasty shows when it leaves such a step for the user.
public enum RightsLimit: String, Sendable, Codable, Equatable {
    /// No voice profile: Fasty can't tell you from a TV or another person.
    case noVoiceProfile
    /// The Mac was playing sound or another app was recording.
    case soundPlaying
    /// The voice check wasn't sure it was you.
    case voiceUnsure
    /// The words could as well have been said to a person (the Gate's "likely").
    case notSurelyForFasty

    /// What to tell the user.
    public var note: String {
        switch self {
        case .noVoiceProfile: return "Set up your voice in Settings so Fasty can do this for you."
        case .soundPlaying: return "Sound was playing, so Fasty couldn't be sure the request was yours."
        case .voiceUnsure: return "Fasty wasn't sure it was your voice."
        case .notSurelyForFasty: return "Fasty wasn't sure you were talking to it."
        }
    }
}

/// What the user was looking at when they started speaking (plan 4.3). "Close that" means this
/// window, not whatever is in front when the task finally runs.
public struct ContextSnapshot: Sendable, Codable, Equatable {
    public var pid: Int32?
    public var app: String?
    public var bundleID: String?
    public var windowTitle: String?
    public var focused: String?
    public var pointer: CGPoint?

    public init(pid: Int32? = nil, app: String? = nil, bundleID: String? = nil, windowTitle: String? = nil,
                focused: String? = nil, pointer: CGPoint? = nil) {
        self.pid = pid
        self.app = app
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.focused = focused
        self.pointer = pointer
    }

    public func render() -> String? {
        guard let app else { return nil }
        var s = app
        if let w = windowTitle, !w.isEmpty { s += " — window “\(ObservationRenderer.truncate(w, 80))”" }
        if let f = focused, !f.isEmpty { s += " — focused: \(ObservationRenderer.truncate(f, 60))" }
        if let p = pointer { s += " — pointer at \(Int(p.x)),\(Int(p.y)) (global points)" }
        return s
    }
}

/// A new task for the list.
public struct TaskRequest: Sendable, Equatable {
    public var text: String
    public var authority: Authority
    public var source: InstructionSource
    public var snapshot: ContextSnapshot?
    /// "Do this first", "before that", "urgent".
    /// Tasks this one comes after, by id: it runs when every one of them is done.
    public var after: [UUID]
    /// "…then send that file to Ana": depends on the previous task's result.
    public var dependsOnPrevious: Bool
    /// When the user stopped speaking (for the end-of-speech-to-first-action counter).
    public var spokenAt: MonoInstant?
    /// Audio time of the utterance, to merge the recogniser repeating itself.
    public var audioStart: Double?
    public var audioEnd: Double?
    /// The other version of the spoken words (the audio judge's or the Mac's), untrusted
    /// (voice plan 6.3).
    public var heardAs: String?
    /// Why the rights are limited, when `authority` is weak.
    public var limitedBecause: RightsLimit?
    /// The spoken turn (realtime plan 4.2): early actions of the turn are this task's.
    public var turn: TurnID?
    /// Which piece of the owner's words this is: the utterance's id. The judge's answer and a
    /// second transcript that come later name the words by it, and a task they became a part of
    /// can give exactly them back. Nil only until the session takes the words (`Session.take`).
    public var piece: UtteranceID?
    /// Everything said in the turn up to the end of `text`, when `text` is a part said after a
    /// pause (SMART_DESIGN_PLAN 5.11): the task model reads the part with the whole turn. Nil
    /// when `text` is the whole turn.
    public var turnText: String?
    /// These words continue a turn already taken (SECOND_RUN_PLAN 3.E): the user went on after a
    /// pause, and an earlier part of this same turn was accepted. The turn they continue (the
    /// same as `turn`); the task is the one that turn's earlier words went to. Nil: the words
    /// begin their turn. The mark is made by the listening pipeline and passed through as it is.
    public var continues: TurnID?
    /// The judge's reading of the turn, when it is known at the decision (THIRD_RUN_PLAN B):
    /// the thought is finished (typed lines and a released talk key always are); what the
    /// words are to the work in hand; the status sentence for a question about Fasty's work.
    /// Nil: not known, and the safe defaults stand until `Session.judged` brings it.
    public var finished: Bool?
    public var relation: TurnRelation?
    public var status = ""
    /// What the words want of the explanation on the screen, when the judge has said.
    public var explanation: ExplanationReading?
    /// The judge's answer is still on its way and will be brought by `Session.judged`.
    public var verdictDue = false
    /// A second transcript of these words was asked for (`PipelineAction.transcribe`): until it
    /// comes, the task they go to takes no step that needs the whole turn (`Session.turnHolds`).
    public var transcriptDue = false

    public init(text: String, authority: Authority = .strong, source: InstructionSource = .typed, snapshot: ContextSnapshot? = nil,
                after: [UUID] = [], dependsOnPrevious: Bool = false, spokenAt: MonoInstant? = nil,
                audioStart: Double? = nil, audioEnd: Double? = nil, heardAs: String? = nil, limitedBecause: RightsLimit? = nil,
                turn: TurnID? = nil, piece: UtteranceID? = nil, turnText: String? = nil, finished: Bool? = nil, relation: TurnRelation? = nil,
                status: String = "", explanation: ExplanationReading? = nil) {
        self.explanation = explanation
        self.piece = piece
        self.finished = finished
        self.relation = relation
        self.status = status
        self.turn = turn
        self.turnText = turnText
        self.heardAs = heardAs
        self.limitedBecause = limitedBecause
        self.text = text
        self.authority = authority
        self.source = source
        self.snapshot = snapshot
        self.after = after
        self.dependsOnPrevious = dependsOnPrevious
        self.spokenAt = spokenAt
        self.audioStart = audioStart
        self.audioEnd = audioEnd
    }

    /// The same words as a request of their own: read alone, a part of no earlier request.
    var asOwn: TaskRequest {
        var r = self
        r.relation = .newRequest
        r.continues = nil
        r.turnText = nil
        return r
    }
}

/// Spoken, typed and clicked controls (plan 4.5).
public enum Control: Sendable, Equatable {
    /// Stop the running task now; the list holds.
    case stop
    /// "No", "not that", "wait": pause at once and ask what to change.
    case halt
    /// "Continue": resolve the single blocker shown to the user.
    case resume
    /// "Next", while something is explained on the stage: what shows was read, on to the next.
    case next
    /// "Go back", "again", while something is explained on the stage: the part before, or this
    /// one, is told again.
    case back
    case again
    /// "Cancel that", "never mind": the most recent task.
    case cancelLast
    /// Cancel the running task and start the next.
    case skip
    /// Reverse the last task, as a new task for the model.
    case undo
    /// Cancel every queued task.
    case clear
    /// One task, by its id (the capsule's Stop button).
    case cancelTask(UUID)
    /// One row of a task's to-do list is not wanted any more (its Cancel, or "cancel 3").
    case cancelRow(task: UUID, number: Int)
    /// Try an incomplete or failed task again, from its first row that is not done.
    case retry(UUID)
    /// "Clear finished": tasks that are over leave the list.
    case clearFinished
    /// "No", "don't send" while a confirmation card shows.
    case declineCard
}

/// What the session is handed (final plan 4.2): words for Fasty are a `task`, and the task
/// model says whether they are new work or a change to the work in hand.
public enum Directive: Sendable, Equatable {
    case task(TaskRequest)
    /// Answers the open question.
    /// `verdictDue`: the words were taken as the answer on the default while the judge's reading
    /// of them was on its way (`Session.judged` brings it). `piece`, `turn`: which words they are.
    case answer(text: String, authority: Authority, source: InstructionSource, heardAs: String? = nil, verdictDue: Bool = false,
                piece: UtteranceID? = nil, turn: TurnID? = nil)
    case control(Control, source: InstructionSource)
}
