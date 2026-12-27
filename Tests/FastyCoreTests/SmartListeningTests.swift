import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

private func say(_ t: String) -> Utterance { Utterance(text: t, source: .handsFree) }
private func voice(_ speaker: SpeakerMatch = .me, running: Bool = false, question: OpenQuestion? = nil, tasks: [String] = [],
                   conversation: Bool = false) -> GateContext {
    GateContext(mode: .open, taskRunning: running, openQuestion: question, tasks: tasks, speaker: speaker, conversation: conversation)
}
@Suite("Smart listening: decision stream")
struct DecisionStreamTests {
    @Test func firstFieldArrivesBeforeTheRest() {
        var p = DecisionStreamParser()
        let r1 = p.feed("{\"for_fa")
        #expect(r1 == nil)
        let r2 = p.feed("sty\": \"ye")
        #expect(r2 == nil)
        let r3 = p.feed("s\", \"kind\": \"ta")
        #expect(r3 == .yes)
        let r4 = p.feed("sk\"")
        #expect(r4 == nil)
        _ = p.feed(", \"target_task\": 0, \"transcript_ok\": false, \"front\": false, \"cue\": \"imperative\", \"request\": \"open the Q3 deck\"}")
        #expect(p.transcriptOK == false)
        let d = p.finish()
        #expect(d.forFasty == .yes && d.kind == .task && d.request == "open the Q3 deck" && d.transcriptOK == false && d.complete)
        #expect(d.targetTask == nil)
    }

    @Test func malformedIsNo() {
        #expect(DecisionStreamParser.validate("{\"for_fasty\": \"maybe\", \"kind\": \"task\"}") == .malformed)
        #expect(DecisionStreamParser.validate("not json") == .malformed)
        #expect(DecisionStreamParser.validate("{\"for_fasty\": \"yes\", \"kind\": \"task\", \"request\": \"  \"}") == .malformed)
        let no = DecisionStreamParser.validate("{\"for_fasty\": \"no\", \"kind\": \"chat\"}")
        #expect(no.forFasty == .no && no.complete)
    }
}

@Suite("Smart listening: audio bookkeeping")
struct AudioBookkeepingTests {
    @Test func commitsFirstChunkThenPausesThenEnd() {
        var c = CommitPlanner()
        let r5 = c.appended(seconds: 0.3, voiced: false)
        #expect(!r5)
        let r6 = c.appended(seconds: 1.0, voiced: true)
        #expect(!r6)
        let r7 = c.appended(seconds: 0.3, voiced: true)
        #expect(r7)
        let r8 = c.paused()
        #expect(!r8)
        let r9 = c.appended(seconds: 0.5, voiced: true)
        #expect(!r9)
        let r10 = c.paused()
        #expect(r10)
        let r11 = c.ended()
        #expect(!r11)
        _ = c.appended(seconds: 0.2, voiced: true)
        let r12 = c.ended()
        #expect(r12)
        #expect(c.chunks == 3)
        var short = CommitPlanner()
        _ = short.appended(seconds: 0.6, voiced: true)
        let r13 = short.ended()
        #expect(r13 && short.chunks == 1)
    }

    @Test func itemsAreDeletedAfterDecisionOrByTheTimer() {
        var l = JudgeItemLedger()
        let a = UUID(), b = UUID(), c = UUID()
        l.begin(a, at: 0); l.committed(a, item: "i1"); l.committed(a, item: "i2")
        l.begin(b, at: 0); l.committed(b, item: "i3"); l.decided(b, at: 1)
        l.begin(c, at: 0); l.committed(c, item: "i4")
        #expect(l.close(a) == ["i1", "i2"])
        #expect(l.expired(now: 5).isEmpty)
        #expect(l.expired(now: 12) == ["i3"])
        #expect(l.expired(now: 61) == ["i4"])
        #expect(l.entries.isEmpty)
    }

    @Test func dailyCapAndNewDay() {
        var s = SpendLedger(day: "2026-12-19", cap: 3)
        s.add(2.5, today: "2026-12-19")
        #expect(!s.capped(today: "2026-12-19"))
        s.add(0.6, today: "2026-12-19")
        #expect(s.capped(today: "2026-12-19"))
        #expect(!s.capped(today: "2026-12-20"))
        s.add(0.1, today: "2026-12-20")
        #expect(abs(s.spentToday("2026-12-20") - 0.1) < 1e-9)
    }

    @Test func costFromUsage() {
        // 1,000 audio tokens (100 s of speech) on mini: $0.01.
        let c = RealtimePrices.mini.cost(audioIn: 1000, audioCached: 0, textIn: 0, textCached: 0, textOut: 0)
        #expect(abs(c - 0.01) < 1e-9)
        #expect(RealtimePrices.forModel("gpt-realtime-2.1-mini") == .mini)
    }
}

@Suite("Smart listening: fast commands")
struct FastCommandTests {

    @Test func heardCheckFindsNameAndNumberDifferences() {
        #expect(HeardCheck.differs("send it to Martha Sharma", "send it to Martha Verma"))
        #expect(HeardCheck.differs("call 98100 22334", "call 98100 22344"))
        #expect(!HeardCheck.differs("Send it to Martha", "send it to Martha"))
        #expect(!HeardCheck.differs("open the deck", "open the slides"))
    }
}

@Suite("Smart listening: review fixes")
struct ReviewFixTests {

    @Test func aDifferentFirstNameCounts() {
        #expect(HeardCheck.differs("Ravi needs the file", "Robbie needs the file"))
        #expect(!HeardCheck.differs("Ravi needs the file", "ravi needs the file"))
    }

}
