@testable import FastyCore
import Testing

@Suite("The recogniser is given the rest of its step at a pause (START_PLAN 3.1)")
struct GivenSilenceTests {
    @Test("Times come back to the microphone's clock: before, inside and after each silence given")
    func times() {
        var g = GivenSilence()
        #expect(g.real(3) == 3 && g.pauseHeardOut(3) == nil)
        g.give(1, at: 2)
        g.give(1, at: 5)
        #expect(g.real(1.5) == 1.5)
        #expect(g.real(2.4) == 2)
        #expect(abs(g.real(4) - 3) < 1e-9)
        #expect(g.real(6.5) == 5)
        #expect(abs(g.real(8) - 6) < 1e-9)
        // A pause is heard out once a result reaches well into its silence.
        #expect(g.pauseHeardOut(2.1) == nil)
        #expect(g.pauseHeardOut(3) == 2)
        #expect(g.pauseHeardOut(5.9) == 2)
        #expect(g.pauseHeardOut(7) == 5)
    }

    @Test("Hours of pauses: old ones are let go and the clock stays right")
    func long() {
        var g = GivenSilence()
        for i in 1...500 { g.give(1, at: Double(i) * 10) }
        #expect(abs(g.real(5010 + 500) - 5010) < 1e-6)
        #expect(g.pauseHeardOut(5510) == 5000)
    }

    @Test("Heard out: the pause is told right after a breath, and the utterance ends at the pause, not at the recogniser's next step")
    func endsAtThePause() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(volatile: [TimedWord("open the", 0, 0.9)], through: 0.96)
        s.speechEnded(at: 1.5)
        #expect(s.pauseWords(now: 1.8) == nil, "words the recogniser has not given yet were taken for all of them")
        s.recognized(volatile: [TimedWord("open the mail", 0, 1.5)], through: 1.66, heardOut: 1.66)
        #expect(s.pauseWords(now: 1.7) == nil, "a breath was taken for a pause")
        #expect(s.pauseWords(now: 1.76) == "open the mail")
        #expect(s.tick(now: 1.85) == nil)
        let u = s.tick(now: 1.92)
        #expect(u?.text == "open the mail" && u?.catchUp ?? 1 < 0.05)
    }

    @Test("A pause heard out says nothing of the next one")
    func nextPause() {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.speechEnded(at: 1)
        s.recognized(volatile: [TimedWord("open", 0, 1)], through: 1.16, heardOut: 1.16)
        s.speechStarted(at: 1.2)
        s.speechEnded(at: 2)
        #expect(s.pauseWords(now: 2.3) == nil)
        #expect(s.tick(now: 2.5) == nil)
    }
}
