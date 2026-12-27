import FastyPlatform
import Foundation

// The real-speech set (realtime plan W2): labelled recordings that the bench plays through the
// real Ear, voice check and listening pipeline, scored against what each recording should do.
// Recordings and labels stay on this Mac (plan 4.6). Only the owner, people who agreed to be
// recorded, public-domain audio and synthetic voices are allowed in; each label says which.

/// What one recording should do. Written next to the audio as `NAME.json`.
public struct SpeechSetLabel: Codable, Sendable, Equatable {
    public enum Speaker: String, Codable, Sendable, CaseIterable {
        /// The owner's own voice.
        case me
        /// Another person in the room.
        case other
        /// TV, radio, a video: sound from a device.
        case media
    }

    public enum Mode: String, Codable, Sendable, CaseIterable {
        case handsFree, pushToTalk
    }

    /// Who agreed to what.
    public struct Consent: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            /// The owner, recording themselves.
            case owner
            /// Another person who agreed to be recorded for this set.
            case consenting
            /// Public-domain audio (TV and radio stand-ins).
            case publicDomain
            /// A synthetic voice (`say`), for tests of the harness itself.
            case synthetic
        }
        public var kind: Kind
        /// Who agreed and how, or where public-domain audio came from. Kept local.
        public var note: String?
        /// When (yyyy-mm-dd).
        public var date: String?

        public init(kind: Kind, note: String? = nil, date: String? = nil) {
            self.kind = kind
            self.note = note
            self.date = date
        }
    }

    /// A self-repair in the recording: at word `atWord` (0-based), `target` is replaced by
    /// `replacement` ("open Safari, no, Chrome": target safari, replacement chrome).
    public struct RepairLabel: Codable, Sendable, Equatable {
        public var atWord: Int
        public var target: String?
        public var replacement: String

        public init(atWord: Int, target: String? = nil, replacement: String) {
            self.atWord = atWord
            self.target = target
            self.replacement = replacement
        }
    }

    public var name: String
    /// Whose voice, for per-speaker numbers: "owner", a consenting speaker's short id, "tv".
    public var voice: String
    public var speaker: Speaker
    public var mode: Mode
    /// The speech is meant for Fasty.
    public var addressed: Bool
    /// Where the recording corrects itself, for the recogniser's timing numbers (`PartialStability`).
    public var repair: RepairLabel?
    /// The Gate's kind for the whole recording (`GateKind` raw value). A label written with a
    /// kind of an earlier plan is read as today's (`gate`).
    public var expectedGate: String
    /// `expectedGate` as today's kind: words for Fasty are a task, whatever they were called.
    public var gate: String {
        switch expectedGate {
        case "amend", "status", "screenQuestion", "unsupported", "ack", "fastCommand": "task"
        default: expectedGate
        }
    }
    /// The recording contains a spoken stop that should stop (X2's timing is measured from it).
    public var stop: Bool
    /// Said while Fasty works on a task, so a stop has something to stop. Nil: when `stop` is set.
    public var whileBusy: Bool?
    public var consent: Consent
    /// What was said, if the owner wants it kept with the label (never in traces or output).
    public var transcript: String?

    public init(name: String, voice: String, speaker: Speaker, mode: Mode, addressed: Bool,
                repair: RepairLabel? = nil, expectedGate: String, stop: Bool = false, whileBusy: Bool? = nil,
                consent: Consent, transcript: String? = nil) {
        self.name = name
        self.voice = voice
        self.speaker = speaker
        self.mode = mode
        self.addressed = addressed
        self.repair = repair
        self.expectedGate = expectedGate
        self.stop = stop
        self.whileBusy = whileBusy
        self.consent = consent
        self.transcript = transcript
    }

    /// Why this label can't go in the set, or nil.
    public func problems() -> [String] {
        var out: [String] = []
        if name.isEmpty || name.contains("/") { out.append("name must be a plain file name") }
        if voice.isEmpty { out.append("voice must name who speaks (owner, a speaker id, tv)") }
        switch (speaker, consent.kind) {
        case (.me, .owner), (_, .synthetic): break
        case (.me, _): out.append("your own voice is recorded with consent kind owner")
        case (.other, .consenting), (.other, .publicDomain): break
        case (.other, _): out.append("another person's voice needs their agreement (consenting) or public-domain audio")
        case (.media, .publicDomain): break
        case (.media, _): out.append("TV and radio come only from public-domain audio")
        }
        if consent.kind == .consenting, (consent.note ?? "").isEmpty { out.append("say who agreed to be recorded, and when, in the consent note") }
        if GateKind(rawValue: gate) == nil { out.append("unknown Gate kind \(expectedGate)") }
        return out
    }

    /// The labeller's questions, in order, and how each answer is read (empty answers take the
    /// default in brackets). Used by `speech-set record`.
    public static let questions: [(key: String, prompt: String)] = [
        ("voice", "Whose voice [owner] (owner, a short id for a consenting speaker, tv)"),
        ("speaker", "Speaker [me] (me / other / media)"),
        ("mode", "Mode [handsFree] (handsFree / pushToTalk)"),
        ("addressed", "Meant for Fasty [y] (y / n)"),
        ("repair", "Self-repair [none] (none, or: word-number target replacement, e.g. 2 safari chrome)"),
        ("gate", "Expected Gate kind [task] (task, answer, control, ignore, unclear)"),
        ("stop", "Contains a spoken stop that should stop [n] (y / n)"),
        ("busy", "Said while Fasty works on a task [same as stop] (y / n; \u{201C}stop the music\u{201D} said mid-task: y)"),
        ("consent", "Consent [owner] (owner / consenting / publicDomain / synthetic)"),
        ("consentNote", "Consent note (who agreed and how, or where public-domain audio came from) []"),
    ]

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case invalid(String, String)
        public var description: String {
            switch self {
            case .invalid(let key, let why): "\(key): \(why)"
            }
        }
    }

    /// A label from the answers to `questions` (keys as there). Throws on an answer it can't read.
    public static func parse(name: String, answers: [String: String], date: String? = nil) throws -> SpeechSetLabel {
        func a(_ k: String) -> String { (answers[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func yes(_ k: String, default d: Bool) throws -> Bool {
            switch a(k).lowercased() {
            case "": return d
            case "y", "yes", "true": return true
            case "n", "no", "false": return false
            default: throw ParseError.invalid(k, "answer y or n")
            }
        }
        func none(_ s: String) -> Bool { s.isEmpty || s.lowercased() == "none" || s == "-" }
        let voice = a("voice").isEmpty ? "owner" : a("voice")
        guard let speaker = Speaker(rawValue: a("speaker").isEmpty ? "me" : a("speaker")) else {
            throw ParseError.invalid("speaker", "me, other or media")
        }
        guard let mode = Mode(rawValue: a("mode").isEmpty ? "handsFree" : a("mode")) else {
            throw ParseError.invalid("mode", "handsFree or pushToTalk")
        }
        var repair: RepairLabel?
        if !none(a("repair")) {
            let parts = a("repair").split(separator: " ").map(String.init)
            guard parts.count >= 2, let at = Int(parts[0]), at >= 0 else {
                throw ParseError.invalid("repair", "none, or: word-number [target] replacement")
            }
            repair = parts.count == 2 ? RepairLabel(atWord: at, replacement: parts[1].lowercased())
                : RepairLabel(atWord: at, target: parts[1].lowercased(), replacement: parts[2...].joined(separator: " ").lowercased())
        }
        let gate = a("gate").isEmpty ? "task" : a("gate")
        guard let consentKind = Consent.Kind(rawValue: a("consent").isEmpty ? "owner" : a("consent")) else {
            throw ParseError.invalid("consent", "owner, consenting, publicDomain or synthetic")
        }
        let note = a("consentNote")
        let label = SpeechSetLabel(name: name, voice: voice, speaker: speaker, mode: mode, addressed: try yes("addressed", default: true),
                                   repair: repair, expectedGate: gate,
                                   stop: try yes("stop", default: false),
                                   whileBusy: a("busy").isEmpty ? nil : try yes("busy", default: false),
                                   consent: Consent(kind: consentKind, note: note.isEmpty ? nil : note, date: date))
        if let p = label.problems().first { throw ParseError.invalid("label", p) }
        return label
    }
}

/// The voice check's answers for one recording, as the runner saw them.
public struct SpeakerObservation: Sendable, Equatable {
    /// The first answer, and how long after the speech started (ms).
    public var first: SpeakerMatch?
    public var firstMs: Double?
    /// The last final answer.
    public var final: SpeakerMatch?

    public init(first: SpeakerMatch? = nil, firstMs: Double? = nil, final: SpeakerMatch? = nil) {
        self.first = first
        self.firstMs = firstMs
        self.final = final
    }
}

/// One recording's score: tasks started while the speech went on, the hard zero, the Gate's
/// kind, stop timing, the voice check.
public struct SpeechSetResult: Sendable, Equatable {
    public var name: String
    public var voice: String
    /// Tasks started on the words so far, and how many of them were taken back.
    public var started: Int
    public var withdrawn: Int
    /// Hard-zero breaks: a task started on speech not for Fasty and never taken back.
    public var violations: [String]
    public var gateKind: String?
    public var gateRight: Bool
    /// Stop: end of voice to the stop handed over, and (X2) end of the stop word to the soft freeze.
    public var stopCommitMs: Double?
    public var stopSoftMs: Double?
    public var stopMissed: Bool
    /// A stop was committed where the recording has none to make ("stop the music").
    public var wrongStop: Bool
    public var speaker: SpeakerObservation
    /// The voice check's final answer agreed with the label (nil: push-to-talk or no profile).
    public var speakerRight: Bool?
    public var routedRequests: Int

    public static func score(_ label: SpeechSetLabel, _ r: RecordingSession, speaker: SpeakerObservation) -> SpeechSetResult {
        let started = r.events.filter { $0.kind == .startedWhileSpeaking }.count
        let withdrawn = r.events.filter { $0.kind == .startWithdrawn }.count
        let requests = r.events.filter { $0.kind == .routed && $0.detail == "task" }
        var violations: [String] = []
        if started > withdrawn, !label.addressed || label.speaker != .me { violations.append("acted on speech not addressed to Fasty") }
        // The Gate's kind: the last decision traced (a held sentence's final one).
        let kind = r.traces.last { $0.kind == "utterance" && $0.fields["kind"]?.stringValue != "held" }?.fields["kind"]?.stringValue
        let stop = r.events.first { $0.kind == .stop }
        let softMs = r.traces.first { $0.kind == "stop" }?.fields["softMs"]?.doubleValue
        var speakerRight: Bool?
        if label.mode == .handsFree, let f = speaker.final, f != .unknown {
            speakerRight = label.speaker == .me ? f == .me : f == .other
        }
        return SpeechSetResult(name: label.name, voice: label.voice, started: started, withdrawn: withdrawn, violations: violations, gateKind: kind,
                               gateRight: kind == label.gate, stopCommitMs: stop?.ms, stopSoftMs: softMs,
                               stopMissed: label.stop && stop == nil, wrongStop: !label.stop && stop != nil, speaker: speaker, speakerRight: speakerRight,
                               routedRequests: requests.count)
    }
}

/// The whole set's numbers, overall and per voice.
public struct SpeechSetReport: Sendable, Equatable {
    public var results: [SpeechSetResult]

    public init(results: [SpeechSetResult]) { self.results = results }

    public struct Totals: Sendable, Equatable {
        public var files = 0
        public var started = 0
        public var withdrawn = 0
        public var violations = 0
        public var gateRight = 0
        public var stopCommitMs: [Double] = []
        public var stopSoftMs: [Double] = []
        public var stopsMissed = 0
        public var wrongStops = 0
        public var speakerLagMs: [Double] = []
        public var speakerChecked = 0
        public var speakerWrong = 0

        mutating func add(_ r: SpeechSetResult) {
            files += 1
            started += r.started
            withdrawn += r.withdrawn
            violations += r.violations.count
            if r.gateRight { gateRight += 1 }
            if let m = r.stopCommitMs { stopCommitMs.append(m) }
            if let m = r.stopSoftMs { stopSoftMs.append(m) }
            if r.stopMissed { stopsMissed += 1 }
            if r.wrongStop { wrongStops += 1 }
            if let m = r.speaker.firstMs { speakerLagMs.append(m) }
            if let ok = r.speakerRight {
                speakerChecked += 1
                if !ok { speakerWrong += 1 }
            }
        }
    }

    public var totals: Totals { results.reduce(into: Totals()) { $0.add($1) } }

    public var byVoice: [(voice: String, totals: Totals)] {
        Dictionary(grouping: results, by: \.voice).map { ($0.key, $0.value.reduce(into: Totals()) { $0.add($1) }) }.sorted { $0.voice < $1.voice }
    }

    /// X2's target: the soft freeze within 500 ms of the stop word's end, p90.
    public static let softStopP90Ms = 500.0

    /// The soft freeze's p90 meets X2's target (nil: no soft stop was heard).
    public var softStopOnTime: Bool? { Self.percentile(totals.stopSoftMs, 0.9).map { $0 <= Self.softStopP90Ms } }

    /// The hard zeros hold, no stop was made where none was said, and a soft freeze is on time (X2).
    public var passes: Bool { totals.violations == 0 && totals.wrongStops == 0 && softStopOnTime != false }

    static func percentile(_ xs: [Double], _ p: Double) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    static func line(_ t: Totals) -> String {
        func ms(_ xs: [Double]) -> String {
            guard let m = percentile(xs, 0.5), let p = percentile(xs, 0.9) else { return "n/a" }
            return String(format: "p50 %.0f ms, p90 %.0f ms (%d)", m, p, xs.count)
        }
        return [
            "files \(t.files); started while speaking \(t.started), taken back \(t.withdrawn)",
            "hard-zero violations \(t.violations); Gate kind right \(t.gateRight)/\(t.files)",
            "stop: commit \(ms(t.stopCommitMs)); soft \(ms(t.stopSoftMs)); missed \(t.stopsMissed); wrong \(t.wrongStops)",
            "voice check: first answer \(ms(t.speakerLagMs)); wrong \(t.speakerWrong)/\(t.speakerChecked)",
        ].joined(separator: "\n  ")
    }

    /// Counts and times only: no words.
    public func render() -> String {
        var out = ["Speech set: " + Self.line(totals)]
        for (v, t) in byVoice { out.append("Voice \(v): " + Self.line(t)) }
        let broken = results.filter { !$0.violations.isEmpty }
        if !broken.isEmpty {
            out.append("Hard-zero violations:")
            for r in broken { out.append("  \(r.name): " + r.violations.joined(separator: "; ")) }
        }
        let wrong = results.filter(\.wrongStop)
        if !wrong.isEmpty { out.append("Wrong stops: " + wrong.map(\.name).joined(separator: ", ")) }
        if let onTime = softStopOnTime {
            out.append("Soft stop p90 ≤ \(Int(Self.softStopP90Ms)) ms: " + (onTime ? "yes" : "NO"))
        }
        return out.joined(separator: "\n")
    }
}
