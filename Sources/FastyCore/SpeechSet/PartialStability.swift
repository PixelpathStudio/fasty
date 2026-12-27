import Foundation

// Experiment E4 (realtime plan): how the recogniser's partial words behave on real speech, played
// through the real Ear. How often partials come, how often and how late words already shown
// change, how long words take to become final, how long after the object word a self-repair
// comes, and how soon the voice check gives its first answer. Its numbers set W6's stability
// window (a closed clause counts as stable once its words are N ms old with no change). Counts
// and times only: no words leave this type, in its report or its JSON.

/// One utterance as the Ear delivered it.
public struct PartialTimeline: Sendable, Equatable {
    /// Whose voice ("owner", a speaker id, "synthetic"), for per-voice numbers.
    public var voice: String
    /// The partials, in order of arrival.
    public var partials: [Partial]
    /// The Ear's audio clock when each partial arrived (the audio fed so far). A partial's own
    /// `audioTime` can run ahead of it to the recogniser's last result time, which some
    /// recognisers give in whole seconds, so arrival is timed here. Empty: `audioTime` is used.
    public var arrivals: [Double]
    /// The self-repair the label says the speech has, if any.
    public var repair: SpeechSetLabel.RepairLabel?
    /// From the start of speech to the voice check's first answer, if it gave one.
    public var speakerFirstMs: Double?
    /// The last time the voice stopped: how many partials had come by then, when it was, and
    /// when the recogniser had caught up with it (START_PLAN step 0).
    public var voiceStop: VoiceStop?

    public struct VoiceStop: Sendable, Equatable {
        public var partials: Int
        public var at: Double
        public var caughtUpAt: Double?

        public init(partials: Int, at: Double, caughtUpAt: Double? = nil) {
            self.partials = partials
            self.at = at
            self.caughtUpAt = caughtUpAt
        }
    }

    public init(voice: String, partials: [Partial], arrivals: [Double] = [], repair: SpeechSetLabel.RepairLabel? = nil, speakerFirstMs: Double? = nil,
                voiceStop: VoiceStop? = nil) {
        self.voice = voice
        self.partials = partials
        self.arrivals = arrivals.count == partials.count ? arrivals : partials.map(\.audioTime)
        self.repair = repair
        self.speakerFirstMs = speakerFirstMs
        self.voiceStop = voiceStop
    }

    /// The words shown when the voice stopped were already the utterance's words, and how long
    /// the recogniser took from there to catch up. Nil without a recorded stop.
    public var atVoiceStop: (same: Bool, waitMs: Double?)? {
        guard let s = voiceStop, let last = partials.last else { return nil }
        let then = s.partials > 0 && s.partials <= partials.count ? Self.words(partials[s.partials - 1]) : []
        return (then == Self.words(last), s.caughtUpAt.map { max(0, ($0 - s.at) * 1000) })
    }

    /// From the voice's stop to the partial that first showed the utterance's final words (and
    /// kept them). Nil without a recorded stop.
    public var wordsSettledMs: Double? {
        guard let s = voiceStop, let last = partials.last else { return nil }
        let words = Self.words(last)
        let first = (partials.lastIndex { Self.words($0) != words } ?? -1) + 1
        return max(0, (arrivals[first] - s.at) * 1000)
    }

    /// A word already shown changed: at which word, how many words from the end it reached
    /// back (1: only the newest word), how long the changed word had been shown, and how long
    /// after its audio ended (as the recogniser timed it).
    public struct Revision: Sendable, Equatable {
        public var index: Int
        public var depth: Int
        public var lateMs: Double
        public var afterWordEndMs: Double
    }

    /// A partial's words, lowercased, without punctuation (as the set's labels count them).
    public static func words(_ p: Partial) -> [String] {
        p.text.split(separator: " ").map { $0.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }
    }

    /// Every change to words already shown, comparing each partial with the one before. A change
    /// is counted once, at the first word that differs; dropped words count as a change too.
    public var revisions: [Revision] {
        var out: [Revision] = []
        guard let first = partials.first else { return out }
        // When each word position got the word it shows now.
        var since = Self.words(first).map { _ in arrivals[0] }
        for i in partials.indices.dropFirst() {
            let a = partials[i - 1], x = Self.words(a), y = Self.words(partials[i])
            if let k = x.indices.first(where: { $0 >= y.count || x[$0] != y[$0] }) {
                let end = a.wordEnds.indices.contains(k) ? a.wordEnds[k] : arrivals[i - 1]
                out.append(Revision(index: k, depth: x.count - k, lateMs: max(0, (arrivals[i] - since[k]) * 1000),
                                    afterWordEndMs: max(0, (arrivals[i] - end) * 1000)))
            }
            since = y.indices.map { j in j < x.count && x[j] == y[j] && j < since.count ? since[j] : arrivals[i] }
        }
        return out
    }

    /// Partials arrive in bursts (several within one piece of audio): the times of the bursts.
    public var bursts: [Double] {
        arrivals.reduce(into: [Double]()) { out, at in if out.last.map({ at - $0 > 0.05 }) ?? true { out.append(at) } }
    }

    /// Time between bursts of partials (ms of audio).
    public var gapsMs: [Double] {
        zip(bursts, bursts.dropFirst()).map { max(0, ($1 - $0) * 1000) }
    }

    /// Words in the last partial.
    public var wordsShown: Int { partials.last.map { Self.words($0).count } ?? 0 }

    /// For each word, from its audio end to the first partial that made it final. Empty when the
    /// recogniser makes no words final while speech goes on (the older recogniser).
    public var finalizeLagsMs: [Double] {
        var out: [Double] = []
        var done = 0
        for (p, at) in zip(partials, arrivals) where p.finalizedWords > done {
            for i in done..<min(p.finalizedWords, p.wordEnds.count) { out.append(max(0, (at - p.wordEnds[i]) * 1000)) }
            done = p.finalizedWords
        }
        return out
    }

    /// The self-repair: from the end of the replaced (object) word to the end of the replacement
    /// ("open Safari, no, Chrome": Safari to Chrome), as said; and from the end of the replacement
    /// to the first partial that showed it.
    public var repairTiming: (saidMs: Double?, shownMs: Double?)? {
        guard let r = repair else { return nil }
        guard let n = partials.firstIndex(where: { p in
            let w = Self.words(p)
            return w.indices.contains(r.atWord) && w[r.atWord] == r.replacement.lowercased() && p.wordEnds.indices.contains(r.atWord)
        }) else { return (nil, nil) }
        let shown = partials[n], w = Self.words(shown)
        let replacementEnd = shown.wordEnds[r.atWord]
        let shownMs = max(0, (arrivals[n] - replacementEnd) * 1000)
        guard let target = r.target?.lowercased(), let t = w[..<r.atWord].lastIndex(of: target) else { return (nil, shownMs) }
        return (max(0, (replacementEnd - shown.wordEnds[t]) * 1000), shownMs)
    }
}

/// The numbers over many timelines, overall and per voice.
public struct PartialStabilityReport: Sendable {
    public var timelines: [PartialTimeline]

    public init(timelines: [PartialTimeline]) { self.timelines = timelines }

    /// W6 starts with 250 ms; the measured window is never shorter.
    public static let startWindowMs = 250.0
    /// Below this many revisions the window is not set from the data.
    public static let minimumRevisions = 10

    public struct Numbers: Sendable, Equatable {
        public var utterances = 0
        public var partials = 0
        public var bursts = 0
        public var words = 0
        public var gapsMs: [Double] = []
        public var revisions: [PartialTimeline.Revision] = []
        public var finalizeLagsMs: [Double] = []
        public var repairs = 0
        public var repairSaidMs: [Double] = []
        public var repairShownMs: [Double] = []
        public var repairsNeverShown = 0
        public var speakerFirstMs: [Double] = []
        /// How long the recogniser took to catch up after the voice stopped, where the words were
        /// already the final ones, and where they were not.
        public var stopSameMs: [Double] = []
        public var stopChangedMs: [Double] = []
        /// From the voice's stop to the utterance's final words.
        public var wordsSettledMs: [Double] = []

        /// Of the stops the recogniser was at least `ms` late for: how many, and in how many the
        /// words were already the final ones.
        public func lateStops(over ms: Double) -> (all: Int, same: Int) {
            let same = stopSameMs.filter { $0 >= ms }.count
            return (same + stopChangedMs.filter { $0 >= ms }.count, same)
        }

        mutating func add(_ t: PartialTimeline) {
            utterances += 1
            partials += t.partials.count
            bursts += t.bursts.count
            words += t.wordsShown
            gapsMs += t.gapsMs
            revisions += t.revisions
            finalizeLagsMs += t.finalizeLagsMs
            if let r = t.repairTiming {
                repairs += 1
                if let s = r.saidMs { repairSaidMs.append(s) }
                if let s = r.shownMs { repairShownMs.append(s) } else { repairsNeverShown += 1 }
            }
            if let s = t.speakerFirstMs { speakerFirstMs.append(s) }
            if let s = t.wordsSettledMs { wordsSettledMs.append(s) }
            if let s = t.atVoiceStop, let wait = s.waitMs {
                if s.same { stopSameMs.append(wait) } else { stopChangedMs.append(wait) }
            }
        }

        /// Revisions per 100 words shown.
        public var revisionsPer100Words: Double? { words > 0 ? Double(revisions.count) * 100 / Double(words) : nil }
        /// Share of revisions that reached back past the newest word: the ones that can change a
        /// clause that already looked finished.
        public var deepShare: Double? {
            revisions.isEmpty ? nil : Double(revisions.filter { $0.depth >= 2 }.count) / Double(revisions.count)
        }

        /// W6's stability window: the 95th percentile of how long a word had been shown when it
        /// changed, rounded up to 50 ms and never under 250 ms. Nil with too few revisions to say.
        public var stabilityWindowMs: Double? {
            guard revisions.count >= PartialStabilityReport.minimumRevisions,
                  let p95 = SpeechSetReport.percentile(revisions.map(\.lateMs), 0.95) else { return nil }
            return max(PartialStabilityReport.startWindowMs, (p95 / 50).rounded(.up) * 50)
        }
    }

    public var totals: Numbers { timelines.reduce(into: Numbers()) { $0.add($1) } }

    public var byVoice: [(voice: String, numbers: Numbers)] {
        Dictionary(grouping: timelines, by: \.voice).map { ($0.key, $0.value.reduce(into: Numbers()) { $0.add($1) }) }.sorted { $0.voice < $1.voice }
    }

    static func ms(_ xs: [Double]) -> String {
        guard let m = SpeechSetReport.percentile(xs, 0.5), let p = SpeechSetReport.percentile(xs, 0.9) else { return "n/a" }
        return String(format: "p50 %.0f ms, p90 %.0f ms (%d)", m, p, xs.count)
    }

    static func lines(_ n: Numbers) -> [String] {
        let late = n.revisions.map(\.lateMs)
        return [
            "utterances \(n.utterances), partials \(n.partials) in \(n.bursts) bursts, words \(n.words)",
            "partial cadence (between bursts): \(ms(n.gapsMs))",
            "revisions: \(n.revisions.count)" + (n.revisionsPer100Words.map { String(format: " (%.1f per 100 words", $0) + (n.deepShare.map { String(format: ", %.0f%% past the newest word)", $0 * 100) } ?? ")") } ?? "")
                + "; changed after being shown \(ms(late))" + (SpeechSetReport.percentile(late, 0.95).map { String(format: ", p95 %.0f ms", $0) } ?? "")
                + (late.max().map { String(format: ", max %.0f ms", $0) } ?? "") + "; after the word's end \(ms(n.revisions.map(\.afterWordEndMs)))",
            "finalized words: " + (n.finalizeLagsMs.isEmpty ? "none while speaking (this recogniser gives none)" : ms(n.finalizeLagsMs)),
            "repairs \(n.repairs): object word to replacement \(ms(n.repairSaidMs)); shown \(ms(n.repairShownMs))"
                + (n.repairsNeverShown > 0 ? "; never shown \(n.repairsNeverShown)" : ""),
            "voice check first answer: \(ms(n.speakerFirstMs))",
            "when the voice stopped: words already final in \(n.stopSameMs.count) of \(n.stopSameMs.count + n.stopChangedMs.count); the final words came after \(ms(n.wordsSettledMs)); caught up after \(ms(n.stopSameMs + n.stopChangedMs)); "
                + "of the \(n.lateStops(over: 240).all) late ones \(n.lateStops(over: 240).same) had them",
            "W6 stability window: " + (n.stabilityWindowMs.map { String(format: "%.0f ms", $0) }
                ?? "not set (fewer than \(PartialStabilityReport.minimumRevisions) revisions; W6 keeps \(Int(PartialStabilityReport.startWindowMs)) ms)"),
        ]
    }

    /// Counts and times only.
    public func render() -> String {
        var out = ["Partial stability (E4): " + Self.lines(totals).joined(separator: "\n  ")]
        for (v, n) in byVoice where byVoice.count > 1 { out.append("Voice \(v): " + Self.lines(n).joined(separator: "\n  ")) }
        return out.joined(separator: "\n")
    }

    static func summary(_ xs: [Double]) -> JSONValue {
        guard !xs.isEmpty else { return ["count": 0] }
        return ["count": .number(Double(xs.count)), "p50": .number(SpeechSetReport.percentile(xs, 0.5)!.rounded()),
                "p90": .number(SpeechSetReport.percentile(xs, 0.9)!.rounded()), "p95": .number(SpeechSetReport.percentile(xs, 0.95)!.rounded()),
                "max": .number(xs.max()!.rounded())]
    }

    static func json(_ n: Numbers) -> JSONValue {
        [
            "utterances": .number(Double(n.utterances)), "partials": .number(Double(n.partials)), "bursts": .number(Double(n.bursts)),
            "words": .number(Double(n.words)),
            "cadenceMs": summary(n.gapsMs), "revisions": .number(Double(n.revisions.count)),
            "revisionsPer100Words": n.revisionsPer100Words.map { .number(($0 * 10).rounded() / 10) } ?? .null,
            "deepShare": n.deepShare.map { .number(($0 * 100).rounded() / 100) } ?? .null,
            "revisionLateMs": summary(n.revisions.map(\.lateMs)), "revisionAfterWordEndMs": summary(n.revisions.map(\.afterWordEndMs)),
            "finalizeLagMs": summary(n.finalizeLagsMs),
            "repairs": .number(Double(n.repairs)), "repairSaidMs": summary(n.repairSaidMs), "repairShownMs": summary(n.repairShownMs),
            "repairsNeverShown": .number(Double(n.repairsNeverShown)), "speakerFirstMs": summary(n.speakerFirstMs),
            "stopSameMs": summary(n.stopSameMs), "stopChangedMs": summary(n.stopChangedMs), "wordsSettledMs": summary(n.wordsSettledMs),
            "stabilityWindowMs": n.stabilityWindowMs.map(JSONValue.number) ?? .null,
        ]
    }

    /// No words: counts and times, overall and per voice.
    public var json: JSONValue {
        ["totals": Self.json(totals), "byVoice": .object(Dictionary(uniqueKeysWithValues: byVoice.map { ($0.voice, Self.json($0.numbers)) }))]
    }
}
