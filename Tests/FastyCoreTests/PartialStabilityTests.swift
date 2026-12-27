import Foundation
import Testing
@testable import FastyCore

/// Experiment E4: what the partial words did, measured from timed partials.
@Suite("Partial stability (E4)")
struct PartialStabilityTests {
    /// "open Safari, no, Chrome", with "no" shown as "know" later.
    func timeline(voice: String = "owner") -> PartialTimeline {
        let partials = [
            Partial(text: "open", audioTime: 0.5, wordEnds: [0.4]),
            Partial(text: "open Safari", audioTime: 1.0, wordEnds: [0.4, 0.9]),
            Partial(text: "open Safari, no", audioTime: 1.0, wordEnds: [0.4, 0.9, 1.0]),
            Partial(text: "open Safari, no, Chrome", finalizedWords: 2, audioTime: 2.0, wordEnds: [0.4, 0.9, 1.3, 1.9]),
            Partial(text: "open Safari know Chrome", finalizedWords: 2, audioTime: 2.5, wordEnds: [0.4, 0.9, 1.3, 1.9]),
        ]
        return PartialTimeline(voice: voice, partials: partials, arrivals: [0.5, 1.0, 1.0, 2.0, 2.5],
                               repair: .init(atWord: 3, target: "safari", replacement: "chrome"), speakerFirstMs: 950)
    }

    @Test func aChangeIsTimedFromWhenTheWordWasShown() {
        let r = timeline().revisions
        #expect(r.count == 1)
        #expect(r.first?.index == 2)
        // It reached back past the newest word: it could change a clause that looked finished.
        #expect(r.first?.depth == 2)
        #expect(r.first.map { abs($0.lateMs - 1500) < 0.5 } == true)
        #expect(r.first.map { abs($0.afterWordEndMs - 1200) < 0.5 } == true)
    }

    @Test func burstsCadenceFinalWordsAndRepair() {
        let t = timeline()
        #expect(t.bursts == [0.5, 1.0, 2.0, 2.5])
        #expect(t.gapsMs.map { $0.rounded() } == [500, 1000, 500])
        #expect(t.finalizeLagsMs.map { $0.rounded() } == [1600, 1100])
        #expect(t.wordsShown == 4)
        let rep = t.repairTiming
        #expect(rep?.saidMs.map { $0.rounded() } == 1000)
        #expect(rep?.shownMs.map { $0.rounded() } == 100)
    }

    @Test func aRepairThatNeverShowsIsCounted() {
        var t = timeline()
        t.repair = .init(atWord: 3, target: "safari", replacement: "firefox")
        let n = PartialStabilityReport(timelines: [t]).totals
        #expect(n.repairs == 1 && n.repairsNeverShown == 1)
    }

    @Test func theWindowNeedsEnoughRevisionsAndNeverGoesUnder250() {
        #expect(PartialStabilityReport(timelines: [timeline()]).totals.stabilityWindowMs == nil)
        let many = PartialStabilityReport(timelines: Array(repeating: timeline(), count: 10)).totals
        #expect(many.revisions.count == 10)
        #expect(many.stabilityWindowMs == 1500)
        // Changes within a burst (0 ms after being shown) keep W6's starting window.
        let quick = PartialTimeline(voice: "owner", partials: [Partial(text: "open the", audioTime: 1), Partial(text: "open a", audioTime: 1)],
                                    arrivals: [1, 1])
        #expect(PartialStabilityReport(timelines: Array(repeating: quick, count: 10)).totals.stabilityWindowMs == 250)
    }

    @Test func numbersPerVoiceAndNoWordsInTheOutput() {
        let report = PartialStabilityReport(timelines: [timeline(voice: "owner"), timeline(voice: "say:Daniel")])
        #expect(report.byVoice.map(\.voice) == ["owner", "say:Daniel"])
        #expect(report.totals.speakerFirstMs == [950, 950])
        let text = report.render() + report.json.canonicalString()
        for w in ["safari", "Safari", "chrome", "Chrome", "know"] { #expect(!text.contains(w)) }
        #expect(text.contains("W6 stability window"))
    }

    @Test func withoutArrivalsTheirOwnAudioTimeIsUsed() {
        let t = PartialTimeline(voice: "v", partials: [Partial(text: "a", audioTime: 1), Partial(text: "a b", audioTime: 1.4)])
        #expect(t.arrivals == [1, 1.4])
    }
}
