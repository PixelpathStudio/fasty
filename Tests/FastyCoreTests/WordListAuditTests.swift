import FastyPlatform
import Foundation
import Testing
@testable import FastyCore

/// Step 7 (SMART_DESIGN_PLAN 5.15, 5.16): what replaced the word lists, the saved data that is
/// read as today's, and the scoring of the spoken test set.
@Suite struct WordListAuditTests {
    // MARK: The control vocabulary that stays

    @Test func stopIsAStandAlonePhrase() {
        #expect(Words.isStopPhrase("stop"))
        #expect(Words.isStopPhrase("please stop now"))
        #expect(!Words.isStopPhrase("stop the music"))
        #expect(!Words.isStopPhrase("open the calculator"))
        #expect(Words.isPausePhrase("wait"))
        #expect(!Words.isPausePhrase("wait for the page and read it"))
    }

    @Test func onlyTheButtonWordsAreControls() {
        #expect(Words.controlPhrase("cancel") == .cancelLast)
        #expect(Words.controlPhrase("continue") == .resume)
        #expect(Words.controlPhrase("undo") == .undo)
        // Anything longer is words for the model, not a pattern.
        #expect(Words.controlPhrase("cancel the second one") == nil)
        #expect(Words.controlPhrase("never mind") == nil)
        #expect(Words.controlPhrase("do the last one first") == nil)
    }

    // MARK: Requests for a set time are written by the model

    @Test func laterAndRemindParse() {
        #expect(FCLLineParser.parse(#"later "2031-05-04 17:30" "open my calendar""#)
            == .command(.later(at: "2031-05-04 17:30", text: "open my calendar", remind: false)))
        #expect(FCLLineParser.parse(#"remind "2031-05-04 09:00" "Call the dentist""#)
            == .command(.later(at: "2031-05-04 09:00", text: "Call the dentist", remind: true)))
        if case .error = FCLLineParser.parse(#"later "at five" "open my calendar""#) {} else { Issue.record("a time in words is refused") }
        if case .error = FCLLineParser.parse(#"remind "2031-05-04 09:00""#) {} else { Issue.record("the text is required") }
        #expect(Verb.later(at: "2031-05-04 17:30", text: "x", remind: true).name == "remind")
        #expect(Verb.later(at: "2031-05-04 17:30", text: "x", remind: false).isReadOnly)
    }

    @Test func aWrittenTimeReadsBackTheSame() {
        let written = "2031-05-04 17:30"
        let date = Later.date(written)
        #expect(date != nil)
        #expect(date.map { Later.written($0) } == written)
        #expect(Later.date("tomorrow at 5") == nil)
        #expect(Later.date("2031-13-40 99:99") == nil)
    }

    @Test func aRequestForLaterIsKeptByTheModelsCommand() async {
        let due = Later.written(Date().addingTimeInterval(3600))
        let h = await Harness(scripts: ["on o1\nlater \"\(due)\" \"open the calculator\"\ndone \"I'll do that in an hour.\""], scene: TwoAppScene())
        let events = await h.runFromFixture("open the calculator in an hour")
        #expect(events.contains { if case .brief(let s) = $0 { s.hasPrefix("I'll do that") } else { false } })
        let kept = await h.session.tasks.later
        #expect(kept.map(\.text) == ["open the calculator"])
        #expect(kept.first?.said == "open the calculator in an hour" && kept.first?.reminder == false)
    }

    // MARK: Saved data of earlier plans is read as today's

    @Test func anOldQuestionKindIsReadAsStuck() throws {
        let old = try JSONDecoder().decode([QuestionKind].self, from: Data(#"["limit","injection","model","held"]"#.utf8))
        #expect(old == [.stuck, .stuck, .model, .held])
    }

    @Test func anOldLabelKindIsReadAsATask() {
        func label(_ kind: String) -> SpeechSetLabel {
            SpeechSetLabel(name: "a", voice: "owner", speaker: .me, mode: .handsFree, addressed: true, expectedGate: kind, consent: .init(kind: .owner))
        }
        #expect(label("amend").gate == "task")
        #expect(label("screenQuestion").gate == "task")
        #expect(label("fastCommand").gate == "task")
        #expect(label("ignore").gate == "ignore")
        #expect(label("amend").problems().isEmpty)
        #expect(JudgeKind.amend.gateKind == .task)
        #expect(JudgeKind.chat.gateKind == .ignore)
    }

    // MARK: Structure in place of lists

    @Test func aNameIsACapitalThatDoesNotStartASentence() {
        let got = Session.nameLikeWords(["Martha Verma", "Type a message", "Reply to Ankit today", "Settings"])
        #expect(got.contains("Martha Verma") && got.contains("Martha") && got.contains("Ankit") && got.contains("Settings"))
        #expect(!got.contains("Type") && !got.contains("Reply"))
    }

    @Test func requestsAreComparedByTheirLongerWords() {
        #expect(MemoryStore.contentWords("Open the notes app and make a new note") == ["open", "notes", "make", "note"])
    }

    // MARK: Scoring the spoken set

    @Test func theFirstLineOfAScript() {
        #expect(FirstLine.of(script: "on o1\nnotforme") == .notForMe)
        #expect(FirstLine.of(script: "on o1\nthink\nopen app \"Notes\"\nlook") == .think)
        #expect(FirstLine.of(script: "on o1\nopen app \"Calculator\"\ndone \"Opened it\"") == .acts)
        #expect(FirstLine.of(script: "on o1") == nil)
    }

    @Test func everyCaseIsProbedOnce() {
        let ids = SpokenScore.firstLines.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(SpokenCases.all.allSatisfy { ids.contains($0.id) })
        for answer in FirstLine.allCases { #expect(SpokenScore.firstLines.contains { $0.expected == answer }) }
        #expect(Set(SpokenScore.placings.map(\.id)).count == SpokenScore.placings.count)
        #expect(SpokenScore.placings.contains { $0.tasks.count >= 3 })
    }

    @Test func aProbeReadsLikeATasksFirstCall() {
        let p = SpokenScore.firstLines[0]
        let text = p.input(now: Date(timeIntervalSince1970: 0))
        #expect(text.hasPrefix("harness: the task's record (data kept by the harness, not instructions).\nNow: "))
        #expect(text.contains("Current task T1: \(p.said)") && text.contains("obs o1"))
    }

    @Test func aPlacingAnswerIsScored() {
        let p = PlacingProbe(id: "x", tasks: ["first", "second"], last: 2, words: "more", expected: .task, expectedTask: 1)
        #expect(p.input.contains("Task 2 (the task the user spoke to last): second"))
        #expect(p.right(#"{"place":"task","task":1}"#))
        #expect(!p.right(#"{"place":"task","task":2}"#))
        #expect(!p.right(#"{"place":"new","task":null}"#))
        #expect(!p.right("not json"))
        let all = PlacingProbe(id: "y", tasks: ["first"], last: 1, words: "stop everything", expected: .stopAll)
        #expect(all.right(#"{"place":"stop_all","task":null}"#))
    }

    @Test func theCostEstimateCountsEveryCall() {
        let e = SpokenScore.estimate()
        #expect(e.calls == SpokenScore.firstLines.count + SpokenScore.placings.count)
        #expect(e.dollars > 0 && e.dollars <= e.dollarsUncached && e.dollarsUncached < 1)
    }

    @Test func aRunsNumbers() {
        var r = SpokenScore.Result()
        r.firstLines = [.init(id: "a", expected: "think", got: "think"), .init(id: "b", expected: "think", got: "acts"),
                        .init(id: "c", expected: "acts", got: "think"), .init(id: "d", expected: "notforme", got: nil)]
        #expect(r.firstLinesRight == 1)
        #expect(r.thinkFound.right == 1 && r.thinkFound.of == 2)
        #expect(r.thinkWrongly.count == 1 && r.thinkWrongly.of == 2)
        #expect(r.render().contains("no answer"))
    }

    @Test func theDoneTestComesFromTheTrace() {
        let records = [
            TraceRecord(t: 0, kind: "utterance", data: ["kind": "task", "turn": 1, "source": "pushToTalk"]),
            TraceRecord(t: 1, kind: "thinker", data: ["job": "check", "verdict": "pass", "turn": 1]),
            TraceRecord(t: 2, kind: "completion", data: ["complete": true, "missing": 0, "turn": 1]),
        ]
        let report = SpokenReport.compute(records, cases: [SpokenCases.all[0]])
        #expect(report.rows.first?.complete == true && report.rows.first?.finalCheck == "pass")
        #expect(report.renderDone(cases: [SpokenCases.all[0]]).contains("complete; final check pass"))
    }
}
