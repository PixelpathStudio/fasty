import Foundation

/// Voice activity on the audio itself (conversation plan 4.3): 20 ms frames, energy against an
/// adaptive noise floor, with zero crossings to tell voice from hiss. Gives speech start, speech
/// end and pause length without waiting for text.
public struct VoiceActivityDetector: Sendable {
    public enum Event: Sendable, Equatable {
        case speechStarted(Double)
        case speechEnded(Double)
    }

    public let sampleRate: Double
    let frameLength: Int
    private var pending: [Float] = []
    private var samplesSeen = 0
    private var floorDB: Double = -60
    private var speaking = false
    private var voicedRun = 0
    private var silentRun = 0
    private var lastVoicedEnd: Double = 0
    /// Levels (dB) of the last 5 s of frames, for the noise floor.
    private var recent: [Double] = []
    private var floorAtStart: Double = -60
    private var speechStartedAt: Double = 0
    /// Level of the last frame, 0…1, for the speaking sparks and tests.
    public private(set) var level: Double = 0

    /// Frames above the floor by this much count as voice.
    public var onsetDB: Double = 9
    public var offsetDB: Double = 5
    public var onsetFrames = 3
    public var offsetFrames = 8

    public init(sampleRate: Double = 16000) {
        self.sampleRate = sampleRate
        frameLength = Int(sampleRate * 0.02)
    }

    /// Audio time in seconds of everything fed so far.
    public var now: Double { Double(samplesSeen) / sampleRate }
    public var isSpeaking: Bool { speaking }

    public mutating func feed(_ samples: [Float]) -> [Event] {
        pending.append(contentsOf: samples)
        var out: [Event] = []
        while pending.count >= frameLength {
            let frame = Array(pending.prefix(frameLength))
            pending.removeFirst(frameLength)
            samplesSeen += frameLength
            var sum: Float = 0
            var crossings = 0
            for i in 0..<frame.count {
                sum += frame[i] * frame[i]
                if i > 0, (frame[i] >= 0) != (frame[i - 1] >= 0) { crossings += 1 }
            }
            let rms = sqrt(Double(sum) / Double(frame.count))
            let db = 20 * log10(max(rms, 1e-7))
            level = max(0, min(1, (db + 60) / 50))
            let zcr = Double(crossings) / Double(frame.count)
            let frameEnd = Double(samplesSeen) / sampleRate
            // The room's noise floor: a low percentile of the last 5 s. Digital silence (the
            // microphone opening, a muted input) is not the room and is left out, so the floor
            // can never sit far below the real noise and make it count as voice for minutes.
            if db > -75 {
                recent.append(db)
                if recent.count > 250 { recent.removeFirst(recent.count - 250) }
            }
            if recent.count >= 5 {
                let sorted = recent.sorted()
                let noise = sorted[min(sorted.count - 1, sorted.count * 15 / 100)]
                if speaking {
                    // While voice goes on the window fills with it: the floor may rise only
                    // 3 dB a second from where it was when the voice started, so long speech is
                    // kept and a room that simply became louder is still let go within seconds.
                    floorDB = min(noise, floorAtStart + 3 * (frameEnd - speechStartedAt))
                } else {
                    floorDB += (noise - floorDB) * 0.3
                }
            }
            floorDB = max(floorDB, -80)
            let voiced = db > floorDB + (speaking ? offsetDB : onsetDB) && zcr < 0.45 && db > -55
            if voiced {
                voicedRun += 1
                silentRun = 0
                lastVoicedEnd = frameEnd
                if !speaking, voicedRun >= onsetFrames {
                    speaking = true
                    floorAtStart = floorDB
                    speechStartedAt = frameEnd
                    out.append(.speechStarted(frameEnd - Double(onsetFrames) * 0.02))
                }
            } else {
                silentRun += 1
                voicedRun = 0
                if speaking, silentRun >= offsetFrames {
                    speaking = false
                    out.append(.speechEnded(lastVoicedEnd))
                }
            }
        }
        return out
    }
}

/// A recognised word with its audio time.
public struct TimedWord: Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(_ text: String, _ start: Double, _ end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// One utterance as the Ear hands it to the Gate.
public struct SegmentedUtterance: Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    /// Seconds the end waited, past the pause it needed, for the recogniser to catch up with the
    /// end of speech (the `utterance` trace's `catchUpMs`).
    public var catchUp: Double
    /// The Ear's number for this utterance's audio (final plan 4.2): a second transcription asks
    /// for the audio by it. 0: no audio kept (tests, a split piece).
    public var audio: UInt64
    /// When the recogniser's results for this utterance came.
    public var results = RecogniserTiming()

    public init(text: String, start: Double, end: Double, catchUp: Double = 0, audio: UInt64 = 0) {
        self.catchUp = catchUp
        self.audio = audio
        self.text = text
        self.start = start
        self.end = end
    }
}

/// When the recogniser's results for one utterance came, on the clock of the audio given to it
/// (STAGE_PLAN fault G): whether late live words were late from the recogniser, or came and were
/// not shown. Counts and seconds, never words.
public struct RecogniserTiming: Sendable, Equatable {
    /// Results that came while the utterance was open, and how many of them had words.
    public var count = 0
    public var withWords = 0
    /// Seconds from the start of the voice to the first result with words, and the longest time
    /// the audio ran on without a result.
    public var firstWords: Double?
    public var longestGap = 0.0
    /// When the voice began: an utterance's own `start` may lie in the silence before it.
    public private(set) var voice: Double?
    private var last: Double?

    public init() {}

    public mutating func came(words: Bool, at now: Double, since start: Double) {
        count += 1
        if voice == nil { voice = start }
        longestGap = max(longestGap, now - (last ?? start))
        last = now
        guard words else { return }
        withWords += 1
        if firstWords == nil { firstWords = now - start }
    }
}

/// Turns voice activity and timed words into utterances (conversation plan 4.3).
///
/// An utterance ends at the short pause (400 ms), 2,500 ms at most (`PauseTiming.today`, final
/// plan 4.3): how finished the words look decides nothing, since later words reach the running
/// task as a change. No kind of speech waits longer: no test of the words decides the pause.
/// Length of speech is not limited.
public struct UtteranceSegmenter: Sendable {
    /// The pauses in use.
    public var timing = PauseTiming.today
    /// How long to wait at most for the recogniser to catch up with the end of speech.
    public var catchUp = 0.6

    private var finals: [TimedWord] = []
    private var volatile: [TimedWord] = []
    private var recognizedThrough: Double = 0
    /// The recogniser has heard out the pause that began before this moment (`GivenSilence`).
    private var pauseHeardOut: Double = 0
    private var inSpeech = false
    private var utteranceStart: Double?
    private var voiceEnd: Double?
    private var consumedUntil: Double = 0
    /// Pauses inside the open utterance that ended before the recogniser had caught up. Decided
    /// later, by time, once the words before them are final.
    private var pendingPauses: [(end: Double, resume: Double)] = []
    private var finalThrough: Double = 0
    private var ready: [SegmentedUtterance] = []
    /// The talk key was released: end the utterance as soon as the recogniser has the words.
    private var flushing = false
    /// The words at the head of the recogniser's running (not yet final) text that have already
    /// gone out in an utterance, as they were written then (letters and digits, lower case). The
    /// running text arrives as one piece timed from where the recogniser last finalised, so after
    /// a pause inside it time cannot tell what is new. The words themselves can, and a count
    /// cannot: the recogniser rewrites the running text as it hears more ("the mail" becomes one
    /// word), and a count then eats the first words of the next sentence (SMART_DESIGN_PLAN 5.11).
    private var runningUsed: [String] = []
    /// The current pause's words went out for the guess made on it.
    private var pauseReported = false

    public init() {}

    /// The recogniser has heard silence after the voice, so the last word is in: the silence it
    /// was given at the pause, or as much of the room's.
    private func caughtUp(with vEnd: Double) -> Bool { pauseHeardOut >= vEnd - 0.02 || recognizedThrough >= vEnd + Self.breath }

    /// A stop shorter than this is a breath between two words, not a pause.
    public static let breath = 0.25

    /// The words of a pause, for the guess made on it (VISIBLE_MULTITASK_PLAN 8): once per pause,
    /// when it is longer than a breath and the recogniser has caught up with the end of the
    /// voice, the rule an utterance ends by, or `catchUp` seconds into the pause. So the guess is on the final words, not on
    /// words the recogniser had not written yet.
    public mutating func pauseWords(now: Double) -> String? {
        guard utteranceStart != nil, !inSpeech, let vEnd = voiceEnd, !pauseReported,
              now - vEnd >= Self.breath && caughtUp(with: vEnd) || now - vEnd >= catchUp else { return nil }
        pauseReported = true
        let text = currentText
        return text.isEmpty ? nil : text
    }

    /// When the open utterance's voice began, on the audio clock.
    public var started: Double? { utteranceStart }

    /// Speech is going on, or a pause has not ended the utterance yet.
    public var active: Bool { utteranceStart != nil }

    public mutating func speechStarted(at t: Double) {
        if utteranceStart != nil, !inSpeech, let vEnd = voiceEnd {
            if t - vEnd >= timing.pause { pendingPauses.append((vEnd, t)) }
        }
        inSpeech = true
        voiceEnd = nil
        pauseReported = false
        if utteranceStart == nil { utteranceStart = t }
    }

    public mutating func speechEnded(at t: Double) {
        inSpeech = false
        voiceEnd = t
    }

    static func plain(_ t: some StringProtocol) -> String { String(t.lowercased().filter { $0.isLetter || $0.isNumber }) }

    /// Where the words already sent (`used`) end in the recogniser's text now (`tokens`), by
    /// what they spell, so a rewrite of the same sounds (words joined, split or respelled) is
    /// still found. `skip`: how many leading tokens are words already sent. `left`: how many of
    /// the sent words at the end are not in this text yet (a final that covers only part of
    /// them). Nil when the text does not begin with them at all: nothing is then taken as sent.
    /// The match may differ in up to a third of its letters; of equal matches the one that
    /// skips fewest words wins, so words are repeated before they are lost.
    static func alreadySent(_ used: [String], in tokens: [String]) -> (skip: Int, left: Int)? {
        guard !used.isEmpty else { return (0, 0) }
        var u: [Character] = [], usedEnds: [Int] = []
        for w in used { u += Array(w); usedEnds.append(u.count) }
        var t: [Character] = [], tokenEnds: [Int] = [0]
        for w in tokens { t += Array(plain(w)); tokenEnds.append(t.count) }
        guard !u.isEmpty else { return (0, 0) }
        // Edit distance of every prefix of the sent letters against every prefix of the text.
        var d = [[Int]](repeating: [Int](repeating: 0, count: t.count + 1), count: u.count + 1)
        for j in 0...t.count { d[0][j] = j }
        for i in 1...u.count {
            d[i][0] = i
            guard !t.isEmpty else { continue }
            for j in 1...t.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (u[i - 1] == t[j - 1] ? 0 : 1))
            }
        }
        var best: (cost: Int, skip: Int, left: Int)?
        func offer(_ cost: Int, length: Int, skip: Int, left: Int) {
            guard length > 0, cost * 3 <= length, cost < (best?.cost ?? .max) else { return }
            best = (cost, skip, left)
        }
        // All the sent words, as some leading tokens of the text.
        for k in 1..<tokenEnds.count { offer(d[u.count][tokenEnds[k]], length: max(u.count, tokenEnds[k]), skip: k, left: 0) }
        // The whole text, as the first of the sent words: the rest of them is still to come.
        for j in 1..<used.count where !tokens.isEmpty {
            offer(d[usedEnds[j - 1]][t.count], length: max(usedEnds[j - 1], t.count), skip: tokens.count, left: used.count - j)
        }
        return best.map { ($0.skip, $0.left) }
    }

    /// A recogniser result: final words replace nothing; volatile words replace the last volatile set.
    /// `heardOut`: the pause it has heard out (`GivenSilence.pauseHeardOut`).
    public mutating func recognized(final words: [TimedWord], through: Double, heardOut: Double? = nil) {
        pauseHeardOut = max(pauseHeardOut, heardOut ?? 0)
        // Words that already went out from the running text are not taken again. They are found
        // by what they spell, across the timed pieces (a final may hold three words in one piece).
        var fresh: [TimedWord] = []
        let tokens = words.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
        let sent = Self.alreadySent(runningUsed, in: tokens)
        var toSkip = sent?.skip ?? 0
        let skipped = toSkip
        // Sent words this final did not cover yet are looked for in the next final. A final that
        // does not begin with the sent words at all was rewritten: its own times decide what is
        // new (`consumedUntil`), and nothing is skipped by words.
        runningUsed = sent.map { Array(runningUsed.suffix($0.left)) } ?? []
        for w in words {
            let pieces = w.text.split(whereSeparator: \.isWhitespace)
            if toSkip >= pieces.count {
                toSkip -= pieces.count
                continue
            }
            if toSkip > 0 {
                fresh.append(TimedWord(pieces.dropFirst(toSkip).joined(separator: " "), max(w.start, consumedUntil), max(w.end, consumedUntil)))
                toSkip = 0
            } else {
                fresh.append(w)
            }
        }
        if skipped > 0 {
            for i in fresh.indices where fresh[i].start < consumedUntil {
                fresh[i].start = consumedUntil
                fresh[i].end = max(fresh[i].end, consumedUntil)
            }
        } else {
            // Nothing sent was found at its head, or nothing sent is still to be made final: a
            // piece that reaches past what went out holds new words, and is kept whole (some of
            // it perhaps said twice) rather than dropped by its start time.
            for i in fresh.indices where fresh[i].start < consumedUntil && fresh[i].end > consumedUntil {
                fresh[i].start = consumedUntil
            }
        }
        finals.append(contentsOf: fresh)
        volatile.removeAll { v in words.contains { $0.end >= v.start } }
        recognizedThrough = max(recognizedThrough, through)
        finalThrough = max(finalThrough, through)
        trim()
    }

    public mutating func recognized(volatile words: [TimedWord], through: Double, heardOut: Double? = nil) {
        pauseHeardOut = max(pauseHeardOut, heardOut ?? 0)
        let lastFinal = finals.last?.end ?? 0
        volatile = words.filter { $0.start >= lastFinal - 0.01 }
        if !runningUsed.isEmpty {
            let tokens = volatile.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }
            // Rewritten past recognition: every word counts as new. A word may then be said
            // twice to the model; none is lost.
            let skip = Self.alreadySent(runningUsed, in: tokens)?.skip ?? 0
            let rest = tokens.dropFirst(skip).joined(separator: " ")
            let end = max(volatile.last?.end ?? through, consumedUntil)
            volatile = rest.isEmpty ? [] : [TimedWord(rest, consumedUntil, end)]
        } else {
            // Every word that went out is final by now, so the running text is new. It arrives
            // as one piece timed from where the recogniser last finalised, which can lie before
            // the end of the voice the last utterance ended at. Judged by that start time the
            // whole text was dropped, and nothing showed until it became final: live words came
            // seconds late (STAGE_PLAN fault G).
            for i in volatile.indices where volatile[i].start < consumedUntil && volatile[i].end > consumedUntil {
                volatile[i].start = consumedUntil
            }
        }
        recognizedThrough = max(recognizedThrough, through)
    }

    /// The words of the current utterance so far (for live text in the bubble).
    public var currentText: String {
        let words = (finals + volatile).filter { $0.start >= consumedUntil - 0.05 }
        return Self.join(words)
    }

    /// The words of the current utterance with their timing (realtime plan W2a): how many are
    /// final, and the audio end of each word. A recogniser piece with several words is spread
    /// evenly over its time range. `audioTime` is the audio clock now.
    public func currentPartial(audioTime: Double) -> Partial {
        let finalWords = finals.filter { $0.start >= consumedUntil - 0.05 }
        let volatileWords = volatile.filter { $0.start >= consumedUntil - 0.05 }
        var text = ""
        var ends: [Double] = []
        var finalized = 0
        for (i, w) in (finalWords + volatileWords).enumerated() {
            let tokens = w.text.split(whereSeparator: \.isWhitespace).map(String.init)
            for (k, t) in tokens.enumerated() {
                let end = w.start + (w.end - w.start) * Double(k + 1) / Double(tokens.count)
                if text.isEmpty || k > 0 || !(t.first.map { ",.!?;:'".contains($0) } ?? false) {
                    text += text.isEmpty ? t : " " + t
                    ends.append(end)
                } else {
                    // Punctuation joins the word before it, as in `currentText`.
                    text += t
                    ends[ends.count - 1] = max(ends[ends.count - 1], end)
                }
            }
            if i == finalWords.count - 1 { finalized = ends.count }
        }
        return Partial(text: text, finalizedWords: finalized, audioTime: max(audioTime, recognizedThrough), wordEnds: ends)
    }

    static func join(_ words: [TimedWord]) -> String {
        var s = ""
        for w in words {
            let t = w.text.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            if s.isEmpty || t.first.map({ ",.!?;:'".contains($0) }) == true { s += t } else { s += " " + t }
        }
        return s
    }

    /// End the current utterance now (push-to-talk released): no pause is needed, only the
    /// recogniser catching up, at most `catchUp` seconds.
    public mutating func flush(at now: Double) {
        guard utteranceStart != nil else { return }
        if inSpeech || voiceEnd == nil {
            inSpeech = false
            voiceEnd = now
        }
        flushing = true
    }

    /// Call often (every 50 ms or on every audio buffer) with the audio clock. Returns an utterance
    /// when one has ended.
    public mutating func tick(now: Double) -> SegmentedUtterance? {
        splitAtKnownPauses()
        if !ready.isEmpty { return ready.removeFirst() }
        guard let start = utteranceStart, !inSpeech, let vEnd = voiceEnd else { return nil }
        let pause = now - vEnd
        let text = currentText
        let hardPause = timing.hardPause
        let needed = flushing ? 0 : timing.pause
        let caughtUp = caughtUp(with: vEnd)
        // With no words yet, wait for the recogniser rather than drop the speech as noise.
        let ends = flushing
            ? caughtUp || pause >= catchUp
            : text.isEmpty
            ? caughtUp && pause >= needed || pause >= hardPause + catchUp
            : pause >= hardPause || pause >= needed && (caughtUp || pause >= needed + catchUp)
        guard ends else { return nil }
        flushing = false
        utteranceStart = nil
        voiceEnd = nil
        let words = (finals + volatile).filter { $0.start >= consumedUntil - 0.05 }
        // Only final words have reliable times; volatile ones may span the whole result.
        let finalEnd = finals.filter { $0.start >= consumedUntil - 0.05 }.map(\.end).max() ?? vEnd
        consumedUntil = max(vEnd, finalEnd)
        runningUsed += volatile.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map { Self.plain($0) } }.filter { !$0.isEmpty }
        volatile = []
        guard !text.isEmpty else { return nil }  // noise: no words
        var u = make(text: text, start: words.first?.start ?? start, end: vEnd)
        u.catchUp = pause >= hardPause ? 0 : max(0, pause - needed)
        return u
    }

    /// A pause recorded while the recogniser lagged: once final words cover it, split there if
    /// the pause was long enough for the text before it.
    private mutating func splitAtKnownPauses() {
        while let p = pendingPauses.first, finalThrough >= p.end - 0.1 || recognizedThrough - p.end > timing.hardPause {
            pendingPauses.removeFirst()
            let before = finals.filter { $0.start >= consumedUntil - 0.05 && $0.end <= p.end + 0.15 }
            let text = Self.join(before)
            guard !text.isEmpty else { continue }
            guard p.resume - p.end >= timing.pause else { continue }  // one sentence with a pause inside
            consumedUntil = max(p.end, before.map(\.end).max() ?? p.end)
            volatile.removeAll { $0.start < consumedUntil }
            utteranceStart = p.resume
            ready.append(make(text: text, start: before.first?.start ?? p.end, end: p.end))
        }
    }

    private mutating func make(text: String, start: Double, end vEnd: Double) -> SegmentedUtterance {
        trim()
        return SegmentedUtterance(text: text, start: start, end: vEnd)
    }

    private mutating func trim() {
        finals.removeAll { $0.end < consumedUntil - 5 }
    }
}
