import FastyPlatform
import Foundation

/// The session's side of listening, recorded instead of done (realtime plan W2): which turns
/// were routed as what, stops, and tasks started on the words so far, each at the audio time
/// it happened. The bench's
/// speech-set runner scores this against a recording's labels. Nothing is acted on.
public struct RecordingSession: Sendable {
    public struct Event: Sendable, Equatable {
        public enum Kind: String, Sendable {
            /// The turn went to the session (`detail`: the directive's kind).
            case routed
            /// A stop was decided (`ms`: from the end of the voice, or of the stop word when it
            /// was heard while speaking).
            case stop
            /// "Stop" heard while speaking froze the session (X2); more words resumed it.
            case softStop, stopResumed
            /// A task started on the words so far at a pause (`detail` "beside the Gate": unseen
            /// until the Gate's yes), or was taken back.
            case startedWhileSpeaking, startWithdrawn
        }
        public var kind: Kind
        /// The audio clock when it happened.
        public var audioTime: Double
        public var turn: TurnID?
        public var detail: String
        public var ms: Double?
        /// For `routed` tasks: the words the task got.
        public var text: String?
    }

    public private(set) var events: [Event] = []
    /// Every `.trace` the pipeline wrote, with the audio time.
    public private(set) var traces: [(kind: String, fields: [String: JSONValue], audioTime: Double)] = []
    /// The pipeline's `stop` trace comes just before the stop it times.
    private var stopTiming: (ms: Double?, turn: TurnID?)?

    public init() {}

    /// Carries out one pipeline action, recording it. Returns events to send back to the
    /// pipeline (as the Listener does for the session's answers).
    public mutating func perform(_ a: PipelineAction, audioNow: Double, now: MonoInstant) -> [PipelineEvent] {
        func note(_ k: Event.Kind, _ turn: TurnID?, _ detail: String, ms: Double? = nil, text: String? = nil) {
            events.append(Event(kind: k, audioTime: audioNow, turn: turn, detail: detail, ms: ms, text: text))
        }
        switch a {
        case .perform(let d):
            switch d {
            case .task(let r):
                note(.routed, r.turn, "task", text: r.text)
            case .answer: note(.routed, nil, "answer")
            case .control(let c, _):
                if case .stop = c {
                    note(.stop, stopTiming?.turn, "stop", ms: stopTiming?.ms)
                    stopTiming = nil
                } else {
                    note(.routed, nil, "control")
                }
            }
        case .softStop:
            note(.softStop, nil, "frozen")
        case .resumeAfterStop:
            note(.stopResumed, nil, "resumed")
        case .heardSoFar(let h):
            note(.startedWhileSpeaking, h.request.turn, h.confirmed ? "" : "beside the Gate")
        case .withdrawHeard(let turn):
            note(.startWithdrawn, turn, "")
        case .trace(let kind, let f):
            traces.append((kind, f, audioNow))
            if kind == "stop" { stopTiming = (f["commitMs"]?.doubleValue, f["turn"]?.doubleValue.map { TurnID(UInt64($0)) }) }
        default:
            break
        }
        return []
    }
}
