import FastyCore
import FastyPlatform
import Foundation

/// Hand-written speech for the listening pipeline (realtime plan W2.4): words with the audio time
/// each ends at, turned into the partials the Ear would send, one more word at a time.
///
///     PartialScript("open@0.3 Safari@0.7 and@0.9", final: 2)
///
/// gives "open", "open Safari", "open Safari and", the first two words final once spoken.
struct PartialScript {
    var words: [(text: String, end: Double)]
    /// Words that become final once heard (from the start).
    var final: Int

    init(_ script: String, final: Int = 0) {
        words = script.split(separator: " ").map { piece in
            let parts = piece.split(separator: "@")
            return (String(parts[0]), Double(parts[1]) ?? 0)
        }
        self.final = final
    }

    /// Every partial, in order.
    var partials: [Partial] {
        (1...words.count).map { n in
            let ws = words.prefix(n)
            return Partial(text: ws.map(\.text).joined(separator: " "), finalizedWords: min(final, n), audioTime: ws.last!.end + 0.05,
                           wordEnds: ws.map(\.end))
        }
    }

    var text: String { words.map(\.text).joined(separator: " ") }

    /// The utterance the segmenter would end with these words.
    func segment(audio: UInt64 = 0) -> SegmentedUtterance {
        SegmentedUtterance(text: text, start: max(0, (words.first?.end ?? 0) - 0.3), end: words.last?.end ?? 0, audio: audio)
    }
}

/// The Gate's one question, scripted: words → answer (default: yes, for Fasty).
struct ScriptedGateModel: GateClassifier {
    var answers: [String: ForFasty] = [:]
    func classify(_ input: GateModelInput) async -> ForFasty? {
        answers[Words.normalized(input.utterance)] ?? .yes
    }
}

/// The tests drive the pipeline with the same driver the bench's speech-set runner uses
/// (FastyCore's `PipelineDriver`), scripting the speaker themselves.
typealias PipelineHarness = PipelineDriver

extension PipelineDriver {
    init(model: ScriptedGateModel? = nil, handsFree: Bool = true) async {
        self.init(classifier: model, handsFree: handsFree)
    }

    /// Speech in the user's voice: start, the script's partials, then its utterance.
    @discardableResult
    mutating func speak(_ script: PartialScript, speaker: SpeakerMatch = .me) async -> [PipelineAction] {
        var out = await send(.speechStarted)
        context.speaker = speaker
        for p in script.partials { out += await send(.partial(p)) }
        // As the Ear reports it: the voice goes quiet, and the pause after it ends the utterance.
        out += await send(.voiceActivity(false))
        out += await send(.voiceEnded(script.text))
        out += await send(.segment(script.segment(), voiceEndedAt: clock))
        return out
    }

    /// Speech in progress only: start and partials.
    @discardableResult
    mutating func startSaying(_ script: PartialScript, speaker: SpeakerMatch = .me) async -> [PipelineAction] {
        var out = await send(.speechStarted)
        context.speaker = speaker
        for p in script.partials { out += await send(.partial(p)) }
        return out
    }
}

extension Array where Element == PipelineAction {
    var routes: [RouteRequest] { compactMap { if case .route(let r) = $0 { r } else { nil } } }
    var asksAtPause: [RouteRequest] { compactMap { if case .askGate(let r) = $0 { r } else { nil } } }
    /// Tasks started on the words so far at a pause, and starts taken back.
    var startsWhileSpeaking: [TaskRequest] { compactMap { if case .heardSoFar(let h) = $0 { h.request } else { nil } } }
    /// The same, with whether each was surely for Fasty (false: unseen beside the Gate's question).
    var starts: [HeardSoFar] { compactMap { if case .heardSoFar(let h) = $0 { h } else { nil } } }
    var withdrawals: [TurnID] { compactMap { if case .withdrawHeard(let t) = $0 { t } else { nil } } }
    var directives: [Directive] { compactMap { if case .perform(let d) = $0 { d } else { nil } } }
    func traces(_ kind: String) -> [[String: JSONValue]] { compactMap { if case .trace(kind, let f) = $0 { f } else { nil } } }
}
