import FastyCore
import Foundation
import Testing

@Suite("Ear logic")
struct SegmenterTests {
    func tone(_ seconds: Double, amp: Float = 0.3, rate: Double = 16000) -> [Float] {
        (0..<Int(seconds * rate)).map { i -> Float in
            let x = Float(i)
            let carrier: Float = sin(x * 2 * Float.pi * 180 / Float(rate))
            let envelope: Float = 0.6 + 0.4 * sin(x * 0.002)
            return amp * carrier * envelope
        }
    }
    func silence(_ seconds: Double, rate: Double = 16000) -> [Float] {
        (0..<Int(seconds * rate)).map { i -> Float in 0.0008 * sin(Float(i) * 1.3) }
    }

    @Test func voiceActivityFindsSpeechAndPauses() {
        var v = VoiceActivityDetector()
        var events: [VoiceActivityDetector.Event] = []
        events += v.feed(silence(1))
        events += v.feed(tone(1.2))
        events += v.feed(silence(0.8))
        events += v.feed(tone(0.5))
        events += v.feed(silence(0.5))
        let starts = events.compactMap { if case .speechStarted(let t) = $0 { return t } else { return nil } }
        let ends = events.compactMap { if case .speechEnded(let t) = $0 { return t } else { return nil } }
        #expect(starts.count == 2)
        #expect(ends.count == 2)
        #expect(abs(starts[0] - 1.0) < 0.1)
        #expect(abs(ends[0] - 2.2) < 0.1)
    }

    func run(_ s: inout UtteranceSegmenter, until end: Double) -> [SegmentedUtterance] {
        var out: [SegmentedUtterance] = []
        var t = 0.0
        while t <= end {
            if let u = s.tick(now: t) { out.append(u) }
            t += 0.05
        }
        return out
    }

    /// STAGE_PLAN fault G: a word the recogniser first wrote partly inside what was already sent.
    @Test func aWordThatBeginsBeforeWhatWasSentStillShows() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("open", 0, 0.4), TimedWord("it", 0.4, 0.7)], through: 0.8)
        s.speechEnded(at: 0.8)
        let first = run(&s, until: 4)
        #expect(first.map(\.text) == ["open it"])
        // The next speech: its first word starts a little before the end of what went out.
        s.speechStarted(at: 5)
        s.recognized(volatile: [TimedWord("then", 0.6, 5.3), TimedWord("close", 5.3, 5.7)], through: 5.8)
        #expect(s.currentText.contains("close"))
        #expect(s.currentText.contains("then"))
    }

    /// VISIBLE_MULTITASK_PLAN 8: the pause's guess waits until the recogniser has the last word.
    @Test func thePauseGuessWaitsForTheRecogniser() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("send", 0, 0.3), TimedWord("the", 0.3, 0.5)], through: 0.5)
        s.speechEnded(at: 1.0)
        // The voice stopped, but the recogniser has written only up to 0.5 s: no guess yet.
        #expect(s.pauseWords(now: 1.05) == nil)
        s.recognized(volatile: [TimedWord("send", 0, 0.3), TimedWord("the", 0.3, 0.5), TimedWord("report", 0.5, 1.0)], through: 1.3)
        #expect(s.pauseWords(now: 1.3) == "send the report")
        // Once per pause.
        #expect(s.pauseWords(now: 1.4) == nil)
        // A recogniser that never catches up: the guess goes `catchUp` seconds in.
        s.speechStarted(at: 1.6)
        s.speechEnded(at: 2.0)
        #expect(s.pauseWords(now: 2.2) == nil)
        #expect(s.pauseWords(now: 2.0 + s.catchUp) != nil)
    }

    @Test func completeTextEndsAfterAShortPause() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Safari", 0.3, 0.8)], through: 1.1)
        s.speechEnded(at: 0.8)
        var t = 0.8
        var got: SegmentedUtterance?
        while got == nil, t < 3 { got = s.tick(now: t); t += 0.05 }
        #expect(got?.text == "open Safari")
        #expect(t - 0.8 < 0.6)
    }

    @Test func unfinishedTextEndsAtTheShortPauseAndTheRestFollows() {
        // How finished the words look decides nothing (final plan 4.3): the rest reaches the
        // running task as a change.
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("the", 0.3, 0.4), TimedWord("report", 0.4, 0.7), TimedWord("in", 0.7, 0.9)], through: 1.2)
        s.speechEnded(at: 0.9)
        #expect(s.tick(now: 1.2) == nil)
        #expect(s.tick(now: 1.35)?.text == "open the report in")
        s.speechStarted(at: 2.1)
        s.recognized(final: [TimedWord("Preview", 2.1, 2.5)], through: 2.8)
        s.speechEnded(at: 2.5)
        #expect(s.tick(now: 3.0)?.text == "Preview")
    }

    @Test func connectorAfterAPauseContinuesThePrevious() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Notes", 0.3, 0.7)], through: 1.0)
        s.speechEnded(at: 0.7)
        let first = s.tick(now: 1.3)
        #expect(first?.text == "open Notes")
        s.speechStarted(at: 2.0)
        s.recognized(final: [TimedWord("and", 2.0, 2.2), TimedWord("close", 2.2, 2.4), TimedWord("Safari", 2.4, 2.7)], through: 3.0)
        s.speechEnded(at: 2.7)
        let second = s.tick(now: 3.3)
        #expect(second?.text == "and close Safari")
    }

    @Test func waitsForTheRecogniserToCatchUp() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("open", 0, 0.3)], through: 0.3)
        s.speechEnded(at: 1.0)
        // Words up to 0.3 s only: past the 400 ms pause it still waits for the rest.
        #expect(s.tick(now: 1.5) == nil)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Safari", 0.4, 1.0)], through: 1.3)
        #expect(s.tick(now: 1.55)?.text == "open Safari")
    }

    @Test func releasingTheKeyEndsAnUnfinishedUtteranceAtOnce() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("type", 0, 0.3), TimedWord("stop", 0.3, 0.6), TimedWord("and", 0.6, 0.8)], through: 1.2)
        s.speechEnded(at: 0.8)
        #expect(s.tick(now: 1.0) == nil)  // unfinished: would wait 1.4 s
        s.flush(at: 1.0)
        #expect(s.tick(now: 1.05)?.text == "type stop and")
    }

    @Test func noiseWithoutWordsIsDropped() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.speechEnded(at: 0.4)
        #expect(run(&s, until: 4).isEmpty)
    }
}

@Suite("Ear logic with a slow recogniser")
struct SlowRecogniserTests {
    @Test func aLaggingRecogniserStillSplitsByTime() {
        var s = UtteranceSegmenter()
        // Voice: "open Safari" 0-1.2, pause 2.2 s, "then open Mail" 3.4-4.6; no words yet.
        s.speechStarted(at: 0)
        s.speechEnded(at: 1.2)
        #expect(s.tick(now: 3.3) == nil)
        s.speechStarted(at: 3.4)
        s.speechEnded(at: 4.6)
        // The words arrive late, all at once.
        s.recognized(final: [TimedWord("Open", 0, 0.3), TimedWord("Safari.", 0.3, 1.2)], through: 1.3)
        let first = s.tick(now: 4.7)
        #expect(first?.text == "Open Safari.")
        s.recognized(final: [TimedWord("Then", 3.4, 3.7), TimedWord("open", 3.7, 4.0), TimedWord("Mail.", 4.0, 4.6)], through: 4.7)
        var second: SegmentedUtterance?
        var t = 4.75
        while second == nil, t < 8 { second = s.tick(now: t); t += 0.05 }
        #expect(second?.text == "Then open Mail.")
    }
}

@Suite("Speech after a pause inside the recogniser's running text")
struct RunningTextTests {
    @Test("Words said after a pause are a second utterance, not lost")
    func wordsAfterAPauseAreKept() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        // The recogniser sends its running text as one piece timed from the start.
        s.recognized(volatile: [TimedWord("Open the browser", 0, 1.5)], through: 1.5)
        s.speechEnded(at: 1.4)
        s.recognized(volatile: [TimedWord("Open the browser", 0, 2.0)], through: 2.0)
        var first: SegmentedUtterance?
        var t = 1.4
        while first == nil, t < 3 { t += 0.05; first = s.tick(now: t) }
        #expect(first?.text == "Open the browser")
        s.speechStarted(at: t + 0.1)
        s.recognized(volatile: [TimedWord("Open the browser and open WhatsApp", 0, 4.0)], through: 4.0)
        s.speechEnded(at: 3.8)
        s.recognized(volatile: [TimedWord("Open the browser and open WhatsApp", 0, 4.5)], through: 4.5)
        var second: SegmentedUtterance?
        t = 3.8
        while second == nil, t < 7 { t += 0.05; second = s.tick(now: t) }
        #expect(second?.text == "and open WhatsApp")
        // The final words for the whole stretch arrive late: nothing is said twice.
        s.recognized(final: [TimedWord("Open", 0, 0.3), TimedWord("the", 0.3, 0.5), TimedWord("browser", 0.5, 1.3),
                             TimedWord("and", 2.6, 2.9), TimedWord("open", 2.9, 3.2), TimedWord("WhatsApp", 3.2, 3.8)], through: 4.9)
        #expect(s.currentText.isEmpty)
        for _ in 0..<60 { t += 0.05; #expect(s.tick(now: t) == nil) }
    }

    @Test("A final covering sent words in one piece does not eat the next sentence")
    func finalInOnePieceKeepsTheNextSentence() {
        // Review P1.3.
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("Open the browser", 0, 1.5)], through: 1.5)
        s.speechEnded(at: 1.4)
        s.recognized(volatile: [TimedWord("Open the browser", 0, 2.0)], through: 2.0)
        var first: SegmentedUtterance?
        var t = 1.4
        while first == nil, t < 3 { t += 0.05; first = s.tick(now: t) }
        #expect(first?.text == "Open the browser")
        // The final for that stretch comes as one piece for three words.
        s.recognized(final: [TimedWord("Open the browser", 0, 1.3)], through: 2.2)
        s.speechStarted(at: t + 0.2)
        s.recognized(final: [TimedWord("mute", t + 0.2, t + 0.5), TimedWord("notifications", t + 0.5, t + 1.0)], through: t + 1.1)
        s.speechEnded(at: t + 1.0)
        var second: SegmentedUtterance?
        let end = t + 4
        while second == nil, t < end { t += 0.05; second = s.tick(now: t) }
        #expect(second?.text == "mute notifications")
    }
}

/// Partials carry timing (realtime plan W2a).
@Suite("Timed partials")
struct TimedPartialTests {
    @Test func wordsCarryTheirEndsAndHowManyAreFinal() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Safari", 0.3, 0.8)], through: 0.9)
        s.recognized(volatile: [TimedWord("and", 0.9, 1.0), TimedWord("find", 1.1, 1.4)], through: 1.4)
        let p = s.currentPartial(audioTime: 1.5)
        #expect(p.text == "open Safari and find")
        #expect(p.finalizedWords == 2)
        #expect(p.wordEnds == [0.3, 0.8, 1.0, 1.4])
        #expect(p.audioTime == 1.5)
        // Audio time never trails what the recogniser has heard.
        #expect(s.currentPartial(audioTime: 1.0).audioTime == 1.4)
    }

    @Test func aPieceWithSeveralWordsIsSpreadOverItsTime() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("open Safari", 0, 1.0)], through: 1.0)
        let p = s.currentPartial(audioTime: 1.0)
        #expect(p.wordEnds == [0.5, 1.0])
        #expect(p.finalizedWords == 0)
    }

    @Test func punctuationJoinsTheWordBefore() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("Safari", 0, 0.5), TimedWord(",", 0.5, 0.6), TimedWord("no", 0.7, 0.9)], through: 0.9)
        let p = s.currentPartial(audioTime: 1)
        #expect(p.text == "Safari, no")
        #expect(p.wordEnds == [0.6, 0.9])
        #expect(p.finalizedWords == 2)
    }

    @Test func shiftingMovesEveryTime() {
        let p = Partial(text: "open Safari", finalizedWords: 1, audioTime: 1, wordEnds: [0.3, 0.8]).shifted(by: 100)
        #expect(p.audioTime == 101)
        #expect(p.wordEnds == [100.3, 100.8])
    }

    @Test func aNewUtteranceStartsAFreshPartial() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Notes", 0.3, 0.7)], through: 0.8)
        s.speechEnded(at: 0.7)
        var t = 0.7
        while s.tick(now: t) == nil, t < 3 { t += 0.05 }
        s.speechStarted(at: 4)
        s.recognized(volatile: [TimedWord("close", 4, 4.3)], through: 4.3)
        let p = s.currentPartial(audioTime: 4.4)
        #expect(p.text == "close")
        #expect(p.wordEnds == [4.3])
    }
}
