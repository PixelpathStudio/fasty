import CryptoKit
import FastyCore
import FastyPlatform
import Foundation
import Testing

// Realtime plan W2: the trace schema of 4.4, its counters, the repeat rate, and the speech-set
// harness's labels, recording session and scoring.

/// The records written to a trace so far.
private func records(_ w: TraceWriter) async -> [TraceRecord] {
    (try? TraceReader.read(await w.fileURL)) ?? []
}

private func waitFor(_ w: TraceWriter, _ kind: String, timeout: Duration = .seconds(10)) async -> [String: JSONValue]? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let r = await records(w).first(where: { $0.kind == kind }), case .object(let o) = r.data { return o }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return nil
}

private func traceDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("fasty-w2-\(UUID().uuidString)", isDirectory: true)
}

@Suite("First action timing (realtime plan W2)")
struct FirstActionTimingTests {
    @Test("A question in the middle doesn't move when the task first started; its time is the user's")
    func toTaskSurvivesResume() async throws {
        let w = try TraceWriter(directory: traceDir())
        let c = await Conversation(scripts: ["on o1\nask \"Which file?\" \"Q3 deck\" \"Q3 deck final\"", "on o3\nclick e2\ndone \"sent Q3 deck final\""],
                                   trace: w)
        await c.session.handle(.task(TaskRequest(text: "Email the Q3 deck to Ana", source: .voice, spokenAt: .now)))
        // The question waits for the user; they answer a moment later.
        #expect(await c.until { questions($0) == ["Which file?"] })
        try? await Task.sleep(for: .milliseconds(350))
        await c.session.handle(.answer(text: "Q3 deck final", authority: .strong, source: .voice))
        let f = try #require(await waitFor(w, "latency.first_action"))
        #expect(f["firstKind"]?.stringValue == "click")
        #expect(f["path"]?.stringValue == "command")
        let toTask = try #require(f["toTask"]?.doubleValue)
        let seconds = try #require(f["seconds"]?.doubleValue)
        let waited = try #require(f["userWaitMs"]?.doubleValue)
        // Started at once, not when it came back from the question.
        #expect(toTask < 0.3)
        #expect(waited >= 300)
        #expect(seconds >= toTask + waited / 1000 - 0.05)
        #expect(abs((f["systemSeconds"]?.doubleValue ?? -1) - (seconds - waited / 1000)) < 0.01)
        #expect(f["callsBefore"]?.doubleValue == 2)
        #expect(f["queuedMs"]?.doubleValue != nil)
        #expect(f["heldMs"]?.doubleValue == 0)
        // The scripted model can't say whether its connection was open.
        #expect(f["warm"] == .null)
        await c.expectSettled()
    }

    @Test("Keeping a note, looking and waiting are not first actions; the first thing done on screen is")
    func noteLookAndWaitAreNotFirstActions() async throws {
        let w = try TraceWriter(directory: traceDir())
        let c = await Conversation(scripts: ["on o1\n" + #"note name "the name on the page""# + "\nlook",
                                             "on o2\nwait ~200\nclick e2\ndone \"done\""], trace: w)
        await c.session.handle(.task(TaskRequest(text: "Make it bold", source: .voice, spokenAt: .now)))
        let f = try #require(await waitFor(w, "latency.first_action"))
        #expect(f["firstKind"]?.stringValue == "click")
        #expect(f["callsBefore"]?.doubleValue == 2)
        await c.expectSettled()
    }

    @Test("Typed tasks have no voice to time from")
    func typedTasksAreNotTimed() async throws {
        let w = try TraceWriter(directory: traceDir())
        let c = await Conversation(scripts: ["on o1\nclick e2\ndone \"done\""], trace: w)
        await c.session.submit("Make it bold", source: .typed)
        #expect(await c.until { answers($0) == ["done"] })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await records(w).contains { $0.kind == "latency.first_action" } == false)
        await c.expectSettled()
    }

    @Test("Stop by click, key or typing is traced with where it came from")
    func stopIsTracedWithItsSource() async throws {
        let w = try TraceWriter(directory: traceDir())
        let c = await Conversation(scripts: ["on o1\nwait ~3000\ndone \"late\""], trace: w)
        await c.session.submit("Slow task", source: .typed)
        #expect(await c.until { $0.contains { if case .state(let s, _) = $0 { s.isBusy } else { false } } })
        await c.session.stop(from: .click)
        let f = try #require(await waitFor(w, "stop"))
        #expect(f["from"]?.stringValue == "click")
        #expect(f["resumed"]?.boolValue == false)
        #expect(f["softMs"] == .null)
        await c.expectSettled(stopUsed: true)
    }
}

@Suite("Hands lease changes (realtime plan 4.4 `lease`)")
struct LeaseChangeTests {
    @Test func grantsAndReleasesAreReportedOnce() {
        var h = Leases()
        let task = Leases.Owner.task(UUID())
        let first = h.acquiring(task)
        #expect(first.granted)
        #expect(first.change == Leases.Change(event: .grant, owner: task))
        // Taking it again changes nothing.
        let again = h.acquiring(task)
        #expect(again.granted && again.change == nil)
        // Someone else can't, and nothing changed hands.
        let other = h.acquiring(.task(UUID()))
        #expect(!other.granted && other.change == nil)
        #expect(h.release(.task(UUID())) == nil)
        let released = h.release(task)
        #expect(released?.event == .release)
        #expect(released?.traceFields == ["resource": "hands", "event": "release", "owner": "task"])
        #expect(h.release(task) == nil)
    }
}

@Suite("Pipeline trace fields (realtime plan 4.4)")
struct PipelineTraceFieldTests {
    @Test("The utterance trace says how the speech was heard: counts and times only")
    func utteranceCarriesHearingStats() async throws {
        var h = await PipelineHarness(model: ScriptedGateModel())
        h.context.speechInTraces = false
        let out = await h.speak(PartialScript("Fasty@0.3 open@0.6 Safari@0.9 and@1.1 search@1.4 for@1.6 weather@1.9"))
        let u = try #require(out.traces("utterance").first)
        #expect(u["partials"]?.doubleValue == 7)
        #expect(u["revisions"]?.doubleValue == 0)
        #expect(u["catchUpMs"]?.doubleValue != nil)
        // The clause count and the early-action fields went with the rules that made them.
        for gone in ["closedClauses", "earlyFired", "multiClause"] { #expect(u[gone] == nil) }
        #expect(u["uid"] != nil && u["turn"] != nil)
    }

    @Test("With speech kept out of traces, no new event carries a word of it")
    func newEventsCarryNoSpeech() async {
        var h = await PipelineHarness(model: ScriptedGateModel())
        h.context.speechInTraces = false
        let script = PartialScript("Fasty@0.3 open@0.6 Safari@0.9 and@1.1 write@1.4 about@1.6 Zanzibar@1.9 holidays@2.2")
        var out = await h.speak(script)
        out += await h.speak(PartialScript("Fasty@0.3 stop@0.6", final: 2))
        // The words that could only come from the speech (short ones are also enum values).
        let words = ["safari", "write", "about", "zanzibar", "holidays"]
        let kinds = ["utterance", "gate.speculation", "spend.speculation", "stop", "early.action", "early.resolve"]
        for kind in kinds {
            for f in out.traces(kind) {
                for (key, value) in f {
                    guard let s = value.stringValue?.lowercased() else { continue }
                    #expect(!words.contains { s.contains($0) }, "\(kind).\(key) carries speech")
                }
            }
        }
    }

    @Test("A spoken stop is traced from the stop word, or from the end of the voice when no partial words came")
    func spokenStopIsTraced() async throws {
        var h = await PipelineHarness()
        h.session.taskRunning = true
        let out = await h.speak(PartialScript("stop@0.4", final: 1))
        let f = try #require(out.traces("stop").first)
        #expect(f["from"]?.stringValue == "partial")
        #expect(f["commitMs"]?.doubleValue != nil)
        #expect(f["softMs"]?.doubleValue != nil)

        var g = await PipelineHarness()
        g.session.taskRunning = true
        await g.send(.speechStarted)
        g.context.speaker = .me
        let late = await g.send(.segment(PartialScript("stop@0.4", final: 1).segment(), voiceEndedAt: g.clock))
        let u = try #require(late.traces("stop").first)
        #expect(u["from"]?.stringValue == "utterance")
        #expect(u["softMs"] == .null)
    }
}

@Suite("Realtime counters (realtime plan 1.2)")
struct RealtimeCountersTests {
    func r(_ kind: String, _ data: [String: JSONValue], t: Double = 0) -> TraceRecord {
        TraceRecord(t: t, kind: kind, data: .object(data))
    }

    @Test("Old traces' parked questions are still counted")
    func parkedQuestionsOldAndNew() {
        let records = [r("question.parked", [:]), r("question.park", [:])]
        #expect(ConversationCounters.compute(records).questionsParked == 2)
    }
}

@Suite("Repeat rate (realtime plan W2, decision 6.11)")
struct RepeatRateTests {
    @Test func repeatsAreTheSameRequestMadeAgain() {
        let r = RepeatRate.compute([("open Safari", true), ("open safari", true), ("email the deck to Ana", false),
                                    ("Open Safari.", false), ("write a note about lunch", true)])
        #expect(r.tasks == 5 && r.repeats == 2)
        #expect(r.spokenTasks == 3 && r.spokenRepeats == 1)
        #expect(r.repeatedRequests == 1 && r.mostRepeats == 3)
        #expect(r.rate == 0.4)
        #expect(r.justifiesShortcuts)
        #expect(!r.render(days: 7).lowercased().contains("safari"))
    }

    @Test("The sealed task list is read with its key; without it nothing is read")
    func readsTheSealedList() throws {
        let key = SymmetricKey(size: .bits256)
        var list = TaskList()
        for (text, source) in [("open Notes", InstructionSource.voice), ("open Notes", .voice), ("check the weather", .typed)] {
            // Each done before the next is asked for (a waiting duplicate would be merged).
            if case .added(let id) = list.add(TaskRequest(text: text, source: source)) { list.setStatus(id, .done) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tasks-\(UUID()).json")
        list.save(to: url, key: key)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try #require(RepeatRate.compute(taskList: url, key: key))
        #expect(r.tasks == 3 && r.repeats == 1)
        #expect(RepeatRate.compute(taskList: url, key: SymmetricKey(size: .bits256)) == nil)
    }
}

@Suite("Speech set (realtime plan W2)")
struct SpeechSetTests {
    func answers(_ a: [String: String]) -> [String: String] { a }

    @Test("Other people's voices need their agreement; TV only from public-domain audio")
    func consentRules() throws {
        #expect(throws: SpeechSetLabel.ParseError.self) {
            try SpeechSetLabel.parse(name: "x", answers: ["speaker": "other", "addressed": "n", "gate": "ignore"])
        }
        #expect(throws: SpeechSetLabel.ParseError.self) {
            try SpeechSetLabel.parse(name: "x", answers: ["speaker": "other", "addressed": "n", "gate": "ignore", "consent": "consenting"])
        }
        let ok = try SpeechSetLabel.parse(name: "x", answers: ["voice": "ravi", "speaker": "other", "addressed": "n", "gate": "ignore",
                                                               "consent": "consenting", "consentNote": "Ravi, asked in person, 2026-12-20"])
        #expect(ok.problems().isEmpty)
        #expect(throws: SpeechSetLabel.ParseError.self) {
            try SpeechSetLabel.parse(name: "x", answers: ["voice": "tv", "speaker": "media", "addressed": "n", "gate": "ignore"])
        }
    }

    func label(_ name: String = "t", speaker: SpeechSetLabel.Speaker = .me, addressed: Bool = true,
               gate: String = "task", stop: Bool = false) -> SpeechSetLabel {
        SpeechSetLabel(name: name, voice: "owner", speaker: speaker, mode: .handsFree, addressed: addressed, expectedGate: gate, stop: stop, consent: .init(kind: .synthetic))
    }

    /// Speech through the real pipeline and Gate into the recording session, as the runner does
    /// with the Ear's events.
    func run(_ script: PartialScript, speaker: SpeakerMatch = .me, hasProfile: Bool = true, engaged: Bool = false,
             model: ScriptedGateModel? = ScriptedGateModel()) async -> RecordingSession {
        var h = await PipelineHarness(model: model)
        if engaged { await h.gate.noteAddressed(now: h.clock) }
        h.recorder = RecordingSession()
        h.context.hasVoiceProfile = hasProfile
        h.context.speechInTraces = false
        await h.speak(script, speaker: speaker)
        await h.settle(within: 15)
        return h.recorder!
    }

    @Test("Stops (X2): the soft freeze's time is scored, a stop where none was said fails the set")
    func softStopScoring() async throws {
        var h = await PipelineHarness(model: ScriptedGateModel())
        h.recorder = RecordingSession()
        h.session.taskRunning = true
        h.context.audioNow = 0.6
        await h.startSaying(PartialScript("stop@0.5"))
        await h.send(.voiceActivity(false))
        await h.settle(within: 1)
        await h.send(.segment(PartialScript("stop@0.5").segment(), voiceEndedAt: h.clock))
        let r = h.recorder!
        #expect(r.events.map(\.kind).contains(.softStop))
        let s = SpeechSetResult.score(label(gate: "control", stop: true), r, speaker: SpeakerObservation())
        #expect(s.stopSoftMs == 100)
        #expect(try #require(s.stopCommitMs) >= 250)
        #expect(!s.stopMissed && !s.wrongStop)
        #expect(s.gateRight)
        #expect(SpeechSetReport(results: [s]).softStopOnTime == true)
        #expect(SpeechSetReport(results: [s]).passes)
        var late = s
        late.stopSoftMs = 650
        #expect(SpeechSetReport(results: [late]).softStopOnTime == false)
        #expect(!SpeechSetReport(results: [late]).passes)
        #expect(SpeechSetReport(results: []).softStopOnTime == nil)
        // The same events where the label says no stop was meant ("stop the music"): wrong.
        let wrong = SpeechSetResult.score(label(gate: "task"), r, speaker: SpeakerObservation())
        #expect(wrong.wrongStop)
        #expect(SpeechSetReport(results: [wrong]).passes == false)
        // A stop label means a task was running unless it says otherwise.
        let busy = try SpeechSetLabel.parse(name: "music", answers: ["gate": "task", "busy": "y"])
        #expect(busy.whileBusy == true && !busy.stop)
        #expect(try SpeechSetLabel.parse(name: "s", answers: ["gate": "control", "stop": "y"]).whileBusy == nil)
    }

}
