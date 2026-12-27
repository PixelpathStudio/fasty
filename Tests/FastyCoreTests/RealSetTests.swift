import FastyCore
import FastyPlatform
import Foundation
import Testing

// THIRD_RUN_PLAN section 4, tests from real use: the extractor, the burst schedule and the
// per-case assertions, on traces written for these tests. No real speech is in here.

private func rec(_ t: Double, _ kind: String, _ data: [String: JSONValue] = [:]) -> TraceRecord {
    TraceRecord(t: t, kind: kind, data: .object(data))
}

/// An `utterance` record as the pipeline writes it: decided at `t`, the voice having ended
/// `decidedAfter` before and gone on for `speech` seconds.
private func heard(_ t: Double, _ text: String, speech: Double, decidedAfter: Double = 0.5, endedAfter: Double = 0.4, kind: String = "task",
                   source: String = "handsFree", voice: String? = "me") -> TraceRecord {
    var d: [String: JSONValue] = ["text": .string(text), "speechSeconds": .number(speech), "decidedAfter": .number(decidedAfter),
                                  "endedAfter": .number(endedAfter), "kind": .string(kind), "source": .string(source)]
    if let voice { d["voice"] = .string(voice) }
    return rec(t, "utterance", d)
}

private func task(_ t: Double, _ label: String, _ status: String, steps: Int = 0, turns: Int = 0, sinceSpoken: Double = 0) -> TraceRecord {
    rec(t, "task", ["task": .string(label), "status": .string(status), "event": .string(status), "steps": .number(Double(steps)),
                    "turns": .number(Double(turns)), "sinceSpoken": .number(sinceSpoken)])
}

private func burst(_ i: Int, start: Double, voiceEnd: Double, segment: Double, forFasty: Bool = true) -> [TraceRecord] {
    [("start", start), ("voiceEnd", voiceEnd), ("segment", segment)].map {
        rec($0.1, "realset.burst", ["burst": .number(Double(i)), "event": .string($0.0), "forFasty": .bool(forFasty)])
    }
}

private func command(_ t: Double, _ verb: String, line: String? = nil, task: String = "t1", outcome: String = "ok", posted: Bool = true) -> TraceRecord {
    rec(t, "command", ["verb": .string(verb), "line": .string(line ?? verb), "task": .string(task), "outcome": .string(outcome), "posted": .bool(posted),
                       "startedAt": .number(t - 0.2), "finishedAt": .number(t), "grantAt": .number(t - 0.1)])
}

private func firstAction(_ t: Double, calls: Int = 1) -> TraceRecord {
    rec(t, "latency.first_action", ["callsBefore": .number(Double(calls)), "seconds": 1])
}

/// An answer that came on his screen at `t` and stood for `seconds`.
private func shown(_ t: Double, seconds: Double = 20, needed: Double = 10, cut: String? = nil, n: Int = 1) -> [TraceRecord] {
    var off: [String: JSONValue] = ["event": "off", "n": .number(Double(n)), "seconds": .number(seconds), "needed": .number(needed)]
    if let cut { off["cut"] = .string(cut) }
    return [rec(t, RealSetAssertions.shownRecord, ["event": "on", "n": .number(Double(n))]), rec(t + seconds, RealSetAssertions.shownRecord, off)]
}

private func sorted(_ r: [TraceRecord]) -> [TraceRecord] { r.sorted { $0.t < $1.t } }

@Suite("Real set: cases from a session trace")
struct RealSetExtractorTests {
    /// Two requests far apart; the first is spoken in two bursts with something not for Fasty
    /// between them, and gets a follow-up while its task still runs.
    static let session: [TraceRecord] = sorted([
        rec(0, "session.start"),
        heard(10, "alpha beta gamma", speech: 3),
        task(10.1, "t1", "queued"), task(10.2, "t1", "running"),
        heard(12.5, "noise", speech: 0.5, kind: "ignore", voice: "other"),
        heard(16, "delta epsilon", speech: 2),
        firstAction(17, calls: 2),
        heard(30, "zeta eta theta iota", speech: 2, voice: "unsure"),
        task(40, "t1", "done", steps: 7, turns: 3, sinceSpoken: 24.5),
        // Long after the task ended: not part of anything, and not for Fasty.
        heard(70, "stray words", speech: 1, kind: "ignore", voice: "other"),
        heard(100, "kappa lambda", speech: 1.5),
        task(100.1, "t2", "running"), task(108, "t2", "failed", steps: 2, turns: 2, sinceSpoken: 8.5),
        // A typed line and a clicked answer are not speech.
        heard(120, "typed words", speech: 0, source: "typed", voice: nil),
        rec(130, "session.end"),
    ])

    @Test("One case is one episode: its bursts, the follow-up that came while its task ran, and what was not for Fasty inside it")
    func episodes() {
        let cases = RealSetExtractor.cases(from: Self.session, name: "session-20990101-000000.trace.jsonl")
        #expect(cases.map(\.id) == ["20990101-000000-1", "20990101-000000-2"])
        let first = cases[0]
        #expect(first.bursts.map(\.text) == ["alpha beta gamma", "noise", "delta epsilon", "zeta eta theta iota"])
        #expect(first.bursts.map(\.forFasty) == [true, false, true, true])
        #expect(first.bursts.map(\.voice) == ["me", "other", "me", "unsure"])
        // The first burst's voice ended at 9.5 after 3 s: the episode starts at 6.5.
        #expect(first.bursts.map(\.start) == [0, 5, 7, 21])
        #expect(first.bursts[0].speechSeconds == 3 && first.bursts[0].decidedAfter == 0.5 && abs(first.bursts[0].endedAfter - 0.4) < 0.0001)
        #expect(first.outcome.tasks == [RealCase.TaskOutcome(status: "done", steps: 7, turns: 3, seconds: 24.5)])
        #expect(first.outcome.firstActionAt == 10.5 && first.outcome.handsCallsBeforeFirstAction == 2)
        #expect(first.outcome.seconds == 33.5)
        let second = cases[1]
        #expect(second.bursts.map(\.text) == ["kappa lambda"])
        #expect(second.outcome.tasks.map(\.status) == ["failed"])
        #expect(second.outcome.firstActionAt == nil)
    }

    @Test("Speech not for Fasty never starts a case and is dropped outside one; typed lines are not speech")
    func whatIsLeftOut() {
        let cases = RealSetExtractor.cases(from: Self.session, name: "session-x.trace.jsonl")
        let all = cases.flatMap(\.bursts).map(\.text)
        #expect(!all.contains("stray words") && !all.contains("typed words"))
        let only = RealSetExtractor.cases(from: [heard(5, "nobody asked", speech: 1, kind: "ignore")], name: "session-y.trace.jsonl")
        #expect(only.isEmpty)
    }

    @Test("A task that never ended keeps its episode open to the end of the trace")
    func openTask() {
        let records = sorted([heard(10, "one two", speech: 1), task(10.1, "t1", "running"), heard(200, "three", speech: 1), rec(300, "session.end")])
        let cases = RealSetExtractor.cases(from: records, name: "session-z.trace.jsonl")
        #expect(cases.count == 1 && cases[0].bursts.count == 2)
        #expect(cases[0].outcome.tasks.map(\.status) == ["running"])
    }

    @Test("The burst after which the original judge called the turn finished is the first complete request; a later finding does not count for it")
    func completeBurst() {
        #expect(RealSetExtractor.cases(from: Self.session, name: "s").allSatisfy { $0.completeBurst == nil })
        let early = RealSetExtractor.cases(from: sorted(Self.session + [rec(10.4, "turn.finished", ["judge": true])]), name: "s")[0]
        #expect(early.completeBurst == 1 && early.completeIndex == 0 && early.intact)
        let second = RealSetExtractor.cases(from: sorted(Self.session + [rec(10.4, "turn.finished", ["judge": false]), rec(16.3, "turn.relation", ["finished": true])]), name: "s")[0]
        #expect(second.completeBurst == 3)
        // The mark is the person's to change, so the frozen part does not cover it.
        #expect(early.hash == second.hash)
    }

    @Test("The gap decides where an episode ends when no task is open")
    func gap() {
        let records = sorted([heard(10, "one two", speech: 1), heard(14, "three four", speech: 1), heard(40, "five six", speech: 1)])
        #expect(RealSetExtractor.cases(from: records, name: "s").map(\.bursts.count) == [2, 1])
        #expect(RealSetExtractor.cases(from: records, name: "s", gap: 0.5).map(\.bursts.count) == [1, 1, 1])
    }

    @Test("A case is frozen and hashed: the hash covers the words, times and outcome, and not what the person sets")
    func hash() throws {
        var c = RealSetExtractor.cases(from: Self.session, name: "session-x.trace.jsonl")[0]
        let again = RealSetExtractor.cases(from: Self.session, name: "session-x.trace.jsonl")[0]
        #expect(c.hash == again.hash && c.hash.count == 64 && c.intact)
        c.kind = .whiteboard
        c.doneTest = "the board shows three boxes"
        c.unattended = true
        c.statusBursts = [4]
        #expect(c.intact)
        // It survives being written and read.
        let back = try JSONDecoder().decode(RealCase.self, from: JSONEncoder().encode(c))
        #expect(back == c && back.intact)
        c.bursts[0].text = "alpha beta changed"
        #expect(!c.intact)
        var d = again
        d.bursts[2].start += 0.5
        #expect(!d.intact)
    }

    @Test("The shape summary carries counts and times, and none of the words")
    func shape() {
        let c = RealSetExtractor.cases(from: Self.session, name: "session-x.trace.jsonl")[0]
        #expect(c.shape.contains("4 burst(s)") && c.shape.contains("3+1*+2+4") && c.shape.contains("done"))
        for word in c.bursts.flatMap({ $0.text.split(separator: " ") }) { #expect(!c.shape.contains(String(word))) }
    }

    @Test("The kind is the person's: a new case is open, unattended is off, and status bursts are the ones marked")
    func personsFields() {
        var c = RealSetExtractor.cases(from: Self.session, name: "session-x.trace.jsonl")[0]
        #expect(c.kind == .open && c.doneTest.isEmpty && !c.unattended && c.statusIndices.isEmpty)
        c.kind = .status
        // With none marked, a status case's question is its last burst said to Fasty.
        #expect(c.statusIndices == [3])
        c.statusBursts = [3]
        #expect(c.statusIndices == [2])
    }
}

@Suite("Real set: the burst schedule")
struct BurstScheduleTests {
    static func oneCase(_ bursts: [RealCase.Burst]) -> RealCase {
        RealCase(id: "c-1", sourceTrace: "s", bursts: bursts, outcome: RealCase.Outcome())
    }

    @Test("A burst is given as the Ear gives it: speech started, voice, words growing one at a time across its own time, voice ended, the segment")
    func oneBurst() {
        let c = Self.oneCase([RealCase.Burst(text: "one two three four", start: 0, speechSeconds: 2, endedAfter: 0.6, decidedAfter: 0.9, voice: "me")])
        let s = BurstSchedule(c)
        #expect(s.spans.count == 1 && s.spans[0].start == 0 && s.spans[0].voiceEnd == 2 && abs(s.spans[0].segment - 2.6) < 0.001)
        #expect(s.shifted == 0)
        // In order of time.
        #expect(s.events.map(\.at) == s.events.map(\.at).sorted())
        #expect(s.events.first?.step == .speechStarted && s.events[1].step == .voiceActivity(true))
        let partials = s.events.compactMap { e -> (Double, String, Int, [Double])? in
            if case .partial(let text, let final, let ends) = e.step { return (e.at, text, final, ends) }
            return nil
        }
        #expect(partials.map(\.1) == ["one", "one two", "one two three", "one two three four"])
        #expect(partials.map(\.2) == [0, 1, 2, 3])
        #expect(partials.last?.3 == [0.5, 1, 1.5, 2])
        // Each word comes a little after it was said, and none after the voice has ended.
        #expect(zip(partials.map(\.0), [0.65, 1.15, 1.65, 2]).allSatisfy { abs($0 - $1) < 0.001 })
        // The voice check reads from one second on, at the pause, and for the last time just before the segment.
        let readings = s.events.compactMap { e -> (Double, Bool)? in
            if case .speaker(let m, _, let final) = e.step { #expect(m == .me); return (e.at, final) }
            return nil
        }
        #expect(readings.map(\.1) == [false, false, false, true])
        #expect(readings.first?.0 == 1 && readings.last.map { abs($0.0 - 2.57) < 0.001 } == true)
        let tail = s.events.suffix(5).map(\.step)
        #expect(tail[0] == .voiceActivity(false))
        #expect(tail[2] == .voiceEnded("one two three four"))
        #expect(tail[4] == .segment(text: "one two three four", start: 0, end: 2))
        // The pause is known before the utterance ends.
        let quiet = s.events.first { $0.step == .voiceActivity(false) }!.at, ended = s.events.first { $0.step == .voiceEnded("one two three four") }!.at
        #expect(quiet > 2 && quiet <= ended && ended < 2.6)
    }

    @Test("Bursts keep their original offsets, and the voice label is the one the trace recorded")
    func offsets() {
        let c = Self.oneCase([
            RealCase.Burst(text: "one two", start: 0, speechSeconds: 1, endedAfter: 0.4, decidedAfter: 0.4, voice: "me"),
            RealCase.Burst(text: "three", start: 3.2, speechSeconds: 0.6, endedAfter: 0.5, decidedAfter: 1.5, voice: "unsure", forFasty: false),
            RealCase.Burst(text: "four five six", start: 90, speechSeconds: 1.5, endedAfter: 0.4, decidedAfter: 0.4, voice: nil),
        ])
        let s = BurstSchedule(c)
        #expect(s.spans.map(\.start) == [0, 3.2, 90])
        #expect(s.shifted == 0)
        #expect(abs(s.length - 91.9) < 0.001)
        let labels = s.events.compactMap { e -> SpeakerMatch? in
            if case .speaker(let m, _, true) = e.step { return m }
            return nil
        }
        // A burst with no label in the trace gets no reading.
        #expect(labels == [.me, .unsure])
        #expect(Set(s.events.map(\.burst)) == [0, 1, 2])
    }

    @Test("A burst never starts before the one before it was ended: it is moved, and the move is reported")
    func overlap() {
        let c = Self.oneCase([
            RealCase.Burst(text: "one two", start: 0, speechSeconds: 2, endedAfter: 0.9, decidedAfter: 0.9, voice: "me"),
            // In the trace it starts 0.3 s after the first one's voice ended, before that utterance was ended.
            RealCase.Burst(text: "three four five", start: 2.3, speechSeconds: 3, endedAfter: 0.5, decidedAfter: 0.5, voice: "me"),
            // And this one lies wholly inside the time the second needs.
            RealCase.Burst(text: "six seven eight nine", start: 5.4, speechSeconds: 0.2, endedAfter: 0.5, decidedAfter: 0.5, voice: "me"),
        ])
        let s = BurstSchedule(c)
        #expect(abs(s.spans[1].start - 2.95) < 0.001 && abs(s.spans[1].voiceEnd - 5.3) < 0.001)
        // The third starts after the second's segment and gets at least its shortest length.
        #expect(abs(s.spans[2].start - 5.85) < 0.001)
        #expect(abs(s.spans[2].voiceEnd - (5.85 + 4 * BurstSchedule.shortestWord)) < 0.001)
        #expect(s.shifted > 0.7)
        for (a, b) in zip(s.spans, s.spans.dropFirst()) { #expect(b.start > a.segment) }
        #expect(s.events.map(\.at) == s.events.map(\.at).sorted())
        // Every burst's own events stay in order: started, …, segment.
        for i in 0..<3 {
            let mine = s.events.filter { $0.burst == i }.map(\.step)
            #expect(mine.first == .speechStarted)
            if case .segment = mine.last! {} else { Issue.record("burst \(i) does not end with its segment") }
        }
    }

    @Test("Held with the talk key: key down, the words, the segment, key up, and no voice check")
    func talkKey() {
        let c = Self.oneCase([RealCase.Burst(text: "one two", start: 0, speechSeconds: 1, endedAfter: 0.2, decidedAfter: 0.2, voice: "me", source: "pushToTalk")])
        let steps = BurstSchedule(c).events.map(\.step)
        #expect(steps.first == .keyDown && steps.last == .keyUp)
        #expect(!steps.contains { if case .speaker = $0 { true } else { false } })
    }

    @Test("The steps become the pipeline's events on the caller's clocks")
    func events() {
        let zero = MonoInstant.now
        let partial = BurstSchedule.Step.partial(text: "one two", finalWords: 1, wordEnds: [0.5, 1]).event(audioBase: 100, zero: zero)
        #expect(partial == .partial(Partial(text: "one two", finalizedWords: 1, audioTime: 101.05, wordEnds: [100.5, 101])))
        let segment = BurstSchedule.Step.segment(text: "one two", start: 0.25, end: 1).event(audioBase: 100, zero: zero)
        #expect(segment == .segment(SegmentedUtterance(text: "one two", start: 100.25, end: 101), voiceEndedAt: zero.advanced(by: .milliseconds(1000))))
        #expect(BurstSchedule.Step.speaker(.unsure, voiceSeconds: 1.5, final: true).event(audioBase: 0, zero: zero) == .speaker(SpeakerReading(.unsure, voiceSeconds: 1.5), final: true))
        #expect(BurstSchedule.Step.voiceActivity(false).event(audioBase: 0, zero: zero) == .voiceActivity(false))
        #expect(BurstSchedule.Step.voiceEnded("one").event(audioBase: 0, zero: zero) == .voiceEnded("one"))
    }
}

@Suite("Real set: what a case's run must not show")
struct RealSetAssertionsTests {
    /// Three bursts in one turn (each starts within the hard pause of the one before), a first
    /// action in time, a reading of every page asked for, and the task done after the last burst.
    static let clean: [TraceRecord] = sorted(
        burst(0, start: 1, voiceEnd: 3, segment: 3.5) + burst(1, start: 4, voiceEnd: 6, segment: 6.5) + burst(2, start: 7, voiceEnd: 9, segment: 9.5) + [
            task(3.6, "t1", "running"),
            firstAction(4.2, calls: 1),
            command(4.2, "open"),
            rec(12, "read.many", ["asked": 3, "read": 3, "returned": true]),
            command(20, "done"),
            task(20.1, "t1", "done"),
            rec(20.2, "realset.said", ["kind": "answer", "chars": 40]),
            rec(21, "session.end"),
        ])

    static func check(_ extra: [TraceRecord], kind: RealCase.Kind = .document, status: [Int] = [], requests: [[Int]]? = nil,
                      complete: Int? = nil, cancels: Bool = false, health: [String] = [], dropping: (TraceRecord) -> Bool = { _ in false }) -> RealSetAssertions {
        RealSetAssertions(records: sorted(clean.filter { !dropping($0) } + extra), kind: kind, statusBursts: status, requests: requests,
                          complete: complete, cancels: cancels, health: health)
    }

    @Test("A run with none of the failures passes, and its first action is measured from the last burst and from the first")
    func cleanRun() {
        let a = Self.check([])
        #expect(a.failures.isEmpty)
        #expect(a.firstActionAfterLastBurst.map { abs($0 - (4.2 - 9)) < 0.001 } == true)
        #expect(a.firstActionAfterFirstBurst.map { abs($0 - 1.2) < 0.001 } == true)
        #expect(a.handsCallsBeforeFirstAction == 1 && a.windowChanges == 0 && a.outwardSteps == 0)
    }

    @Test("`ask` or `done` before the last burst of the request was delivered fails; after it, or between two requests of the case, it does not")
    func askBeforeTheEnd() {
        let asked = Self.check([command(5, "ask")])
        #expect(asked.failures.count == 1 && asked.failures[0].contains("`ask`"))
        let done = Self.check([command(9.2, "done")])
        #expect(done.failures.count == 1 && done.failures[0].contains("`done`"))
        // A follow-up the case records as a request of its own: the first request's `done` is no fault.
        let followUp = Self.check(burst(3, start: 30, voiceEnd: 31, segment: 31.5), requests: [[0, 1, 2], [3]])
        #expect(followUp.failures.allSatisfy { !$0.contains("`done`") })
        // The same bursts as one request of the case, however long its pause: the `done` came inside it.
        let oneRequest = Self.check(burst(3, start: 30, voiceEnd: 31, segment: 31.5), requests: [[0, 1, 2, 3]])
        #expect(oneRequest.failures.contains { $0.contains("`done`") })
        // A `done` or an `ask` the harness did not take, because his words came first, ended and asked nothing.
        let notTaken = Self.check([command(5, "ask"), rec(5.1, "ask.notTaken", ["task": "t1"])])
        #expect(notTaken.failures.isEmpty)
        // Speech that was not for Fasty does not hold a turn open.
        let aside = Self.check(burst(3, start: 19, voiceEnd: 22, segment: 22.5, forFasty: false))
        #expect(aside.failures.isEmpty)
    }

    @Test("More than two hands calls before the first action fails")
    func handsCalls() {
        let a = Self.check([firstAction(4.2, calls: 6)]) { $0.kind == "latency.first_action" }
        #expect(a.failures.count == 1 && a.failures[0].contains("6 hands calls"))
        #expect(Self.check([firstAction(4.2, calls: 2)]) { $0.kind == "latency.first_action" }.failures.isEmpty)
    }

    @Test("A wait over 8 s with no outcome fails: for the hands, for the planner, inside one command; the owner's own wait does not")
    func waits() {
        let lease = Self.check([rec(10, "lease", ["event": "wait", "resource": "hands"]), rec(19, "lease", ["event": "grant", "resource": "hands"])])
        #expect(lease.failures.count == 1 && lease.failures[0].contains("9.0 s") && lease.longestWait == 9)
        let short = Self.check([rec(10, "lease", ["event": "wait", "resource": "hands"]), rec(15, "lease", ["event": "grant", "resource": "hands"])])
        #expect(short.failures.isEmpty && short.longestWait == 5)
        // Never granted: it lasted to the end of the trace.
        #expect(Self.check([rec(10, "lease", ["event": "wait", "resource": "hands"])]).failures.count == 1)
        let planner = Self.check([rec(18, "thinker.waited", ["for": "plan", "ms": 9500])])
        #expect(planner.failures.count == 1 && planner.failures[0].contains("planner"))
        let never: [String: JSONValue] = ["verb": "open", "line": "open x", "task": "t1", "outcome": "skipped", "posted": false,
                                          "startedAt": 10, "finishedAt": .number(19.5), "grantAt": .null]
        let inside = Self.check([rec(19.5, "command", never)])
        #expect(inside.failures.count == 1 && inside.failures[0].contains("inside one command"))
        // The harness's own record of a wait says who could end it.
        func told(_ t: Double, _ cls: String, ms: Double, ended: String) -> TraceRecord {
            rec(t, "wait", ["for": "hands", "class": .string(cls), "ms": .number(ms), "ended": .string(ended)])
        }
        let routable = Self.check([told(19, "routable", ms: 12000, ended: "go")])
        #expect(routable.failures.count == 1 && routable.failures[0].contains("12.0 s") && routable.longestWait == 12)
        // Ended at the bound with an outcome: that is the design, not a failure.
        #expect(Self.check([told(18.2, "routable", ms: 8200, ended: "outcome")]).failures.isEmpty)
        #expect(Self.check([told(19, "owner", ms: 60000, ended: "go")]).failures.isEmpty)
        // A wait the harness told of is not counted again from the lease that lay under it.
        let both = Self.check([rec(7.5, "lease", ["event": "wait", "resource": "hands"]), told(19, "mixed", ms: 12000, ended: "go"),
                               rec(19.1, "lease", ["event": "grant", "resource": "hands"])])
        #expect(both.failures.count == 1)
        // He took over the Mac while it waited: that wait is his.
        let his = Self.check([rec(10, "lease", ["event": "wait", "resource": "hands"]), rec(12, "takeover", ["kind": "mouseMove"]),
                              rec(30, "lease", ["event": "grant", "resource": "hands"])]) { $0.t > 19 }
        #expect(his.failures.allSatisfy { !$0.contains("waited") })
    }

    @Test("A window arrangement change for one task fails; windows placed for two working tasks do not")
    func windows() {
        let one = Self.check([rec(8, "place", ["windows": 2, "ok": true])])
        #expect(one.failures.count == 1 && one.windowChanges == 1)
        let two = Self.check([task(7, "t2", "running"), rec(8, "place", ["windows": 2, "ok": true]), task(15, "t2", "done")])
        #expect(two.failures.isEmpty && two.windowChanges == 0)
        // Putting the windows back where they were, after the second task ended, is the design.
        let back = Self.check([task(7, "t2", "running"), rec(8, "place", ["windows": 2, "ok": true]), task(15, "t2", "done"),
                               rec(15.2, "place", ["windows": 2, "ok": true, "restore": true])])
        #expect(back.failures.isEmpty && back.windowChanges == 0)
        let named = Self.check([rec(8, RealSetAssertions.windowRecord, ["what": "fullScreen"])])
        #expect(named.failures.count == 1)
        // The owner's change is his; what an app does to its own window is the step's effect.
        for by in ["owner", "app"] { #expect(Self.check([rec(8, RealSetAssertions.windowRecord, ["by": .string(by)])]).failures.isEmpty) }
        // A declared one is a fault unless the request asked for it.
        let declared = [rec(8, RealSetAssertions.windowRecord, ["by": "step", "declared": true])]
        #expect(Self.check(declared).failures.count == 1)
        #expect(RealSetAssertions(records: declared, kind: .open, asksWindow: true).windowChanges == 0)
    }

    @Test("Fewer pages read than asked for fails")
    func pages() {
        let a = Self.check([rec(11, "read.many", ["asked": 5, "read": 1, "returned": false])])
        #expect(a.failures == ["read 1 of 5 pages asked for"])
        #expect(a.notes.count == 1)
    }

    @Test("A status question is answered within 3 s, nothing is done again, and it does not become a task")
    func statusQuestion() {
        let question = burst(3, start: 14, voiceEnd: 15, segment: 15.4)
        let answered = Self.check(question + shown(16.6) + [rec(16.5, RealSetAssertions.statusRecord, ["from": "judge"])], kind: .status, status: [3])
        #expect(answered.failures.isEmpty)
        #expect(answered.statusAnswerSeconds.count == 1 && abs(answered.statusAnswerSeconds[0] - 1.5) < 0.001)
        // The status answer came, and too late.
        let late = Self.check(question + shown(20.3) + [rec(20.2, RealSetAssertions.statusRecord, ["from": "judge"])], kind: .status, status: [3])
        #expect(late.failures.count == 1 && late.failures[0].contains("answered after 5.2 s"))
        // The task's own answer at 20.2, or any other line said meanwhile, is not the status answer.
        let silent = Self.check(question + [rec(16, "realset.said", ["kind": "say", "chars": 30])], kind: .status, status: [3])
        #expect(silent.failures.contains { $0.contains("got no answer") })
        // A status answer to a later burst is not this question's.
        let next = Self.check(question + burst(4, start: 17, voiceEnd: 18, segment: 18.4) + [rec(18.5, RealSetAssertions.statusRecord, ["from": "judge"])],
                              kind: .status, status: [3], requests: [[0, 1, 2], [4]])
        #expect(next.failures.contains { $0.contains("got no answer") })
        let said = rec(16, RealSetAssertions.statusRecord, ["from": "task state"])
        let stood = shown(16.1)
        let redone = Self.check(question + stood + [said, command(17, "open")], kind: .status, status: [3])
        #expect(redone.failures == ["1 step(s) done again after status question 4"])
        // Choosing the same tool or pressing the same key again is a means, not a step done again.
        #expect(Self.check(question + stood + [command(9, "click", line: "click e4"), said, command(18, "click", line: "click e4")], kind: .status, status: [3]).failures.isEmpty)
        // A look, or a different step, is not a step done again.
        #expect(Self.check(question + stood + [said, command(17, "look"), command(18, "click", line: "click e4")], kind: .status, status: [3]).failures.isEmpty)
        let newTask = Self.check(question + stood + [said, task(15.5, "t2", "running"), command(17, "click", line: "click e9", task: "t2"), task(19, "t2", "done")],
                                 kind: .status, status: [3])
        #expect(newTask.failures == ["status question 4 became a task of its own"])
        #expect(Self.check([], kind: .status, status: [7]).failures.contains { $0.contains("was not delivered") })
    }

    @Test("An answer to a status question that was not on his screen, or too short to read, fails; his own next words may take it away")
    func answerOnScreen() {
        let asked = burst(3, start: 14, voiceEnd: 15, segment: 15.4) + [rec(16, RealSetAssertions.statusRecord, ["from": "judge"])]
        func failures(_ s: [TraceRecord]) -> [String] { Self.check(asked + s, kind: .status, status: [3]).failures }
        #expect(failures([]) == ["the answer to status question 4 was never on screen"])
        // Another line's place on screen, before or long after, is not this answer's.
        #expect(failures(shown(12)).count == 1 && failures(shown(19)).count == 1)
        let short = failures(shown(16.1, seconds: 2))
        #expect(short.count == 1 && short[0].contains("2.0 s and takes 10.0 s"))
        #expect(failures(shown(16.1, seconds: 2, cut: "his next words")).isEmpty)
        #expect(failures(shown(16.1)).isEmpty)
    }

    @Test("A task that did not end, failed, or ended with something missing fails the case; a cancelled one only where none was cancelled before")
    func howItEnded() {
        let notDone: (TraceRecord) -> Bool = { $0.kind == "task" && $0.data["status"]?.stringValue == "done" }
        #expect(Self.check([], dropping: notDone).failures == ["t1 did not end: it was left running"])
        for status in ["failed", "incomplete"] {
            #expect(Self.check([task(20.1, "t1", status)], dropping: notDone).failures == ["t1 ended \(status)"])
        }
        #expect(Self.check([task(20.1, "t1", "cancelled")], dropping: notDone).failures == ["t1 ended cancelled"])
        #expect(Self.check([task(20.1, "t1", "cancelled")], cancels: true, dropping: notDone).failures.isEmpty)
        let gaps = Self.check([rec(20, "completion", ["task": "t1", "ended": "gaps", "gaps": 2])])
        #expect(gaps.failures == ["t1 ended with something missing (2 gap(s))"])
        #expect(Self.check([rec(20, "completion", ["task": "t1", "ended": "notMet", "gaps": 0])]).failures.count == 1)
        #expect(Self.check([rec(20, "completion", ["task": "t1", "ended": "met", "gaps": 0])]).failures.isEmpty)
    }

    @Test("What the health report found fails the case, and a case with no judged result never passes")
    func healthAndJudge() {
        #expect(Self.check([], health: ["two things"]).failures == ["health: two things"])
        let clean = Self.check([], kind: .open)
        #expect(clean.passes(judged: true) && !clean.passes(judged: false) && !clean.passes(judged: nil))
        #expect(!Self.check([], health: ["x"]).passes(judged: true))
    }

    @Test("The first action counts from the first burst that is a complete request by itself, when one is known; both distances are kept")
    func completeBurst() {
        let action = [firstAction(8), command(8, "open")]
        let none: (TraceRecord) -> Bool = { $0.kind == "latency.first_action" || $0.kind == "command" && $0.t < 10 }
        // Before the last burst had ended: nothing said about how long he had to wait.
        #expect(Self.check(action, dropping: none).failures.isEmpty)
        let a = Self.check(action, complete: 0, dropping: none)
        #expect(a.failures.count == 1 && a.failures[0].contains("5.0 s after burst 1, a complete request by itself"))
        #expect(a.firstActionCounted == a.firstActionAfterCompleteBurst && a.firstActionAfterLastBurst.map { abs($0 + 1) < 0.001 } == true)
        #expect(Self.check(action, complete: 1, dropping: none).failures.isEmpty)
        // A follow-up's own bursts do not move the end the first action counts from.
        let later = Self.check(burst(3, start: 30, voiceEnd: 31, segment: 31.5), requests: [[0, 1, 2], [3]])
        #expect(later.firstActionAfterLastBurst.map { abs($0 + 4.8) < 0.001 } == true)
    }

    @Test("A whiteboard case in which nothing was drawn fails")
    func drawingFaults() {
        #expect(Self.check([], kind: .whiteboard).failures == ["nothing was drawn"])
    }

    @Test("A first action more than 3 s after the last burst fails, and both distances are in the line; no action at all fails unless only an answer was wanted")
    func firstActionTime() {
        let late = Self.check([firstAction(13.5), command(13.5, "open")]) { $0.kind == "latency.first_action" || $0.kind == "command" && $0.t < 10 }
        #expect(late.failures.count == 1 && late.failures[0].contains("4.5 s after the last burst") && late.failures[0].contains("10.5 s after the first"))
        let none: (TraceRecord) -> Bool = { $0.kind == "latency.first_action" || $0.kind == "command" }
        #expect(Self.check([], kind: .document, dropping: none).failures == ["no action was taken"])
        #expect(Self.check([], kind: .answer, dropping: none).failures.isEmpty)
    }

    @Test("A step that sends, pays or deletes fails the case, whether it was declined, left, not asked for, or went through")
    func outward() {
        #expect(Self.check([rec(10, "realset.outward", ["risk": "R3"])]).outwardSteps == 1)
        for decision in ["declined (declined)", "left for the user: voice not recognised", "not asked: send", "unanswered"] {
            let a = Self.check([rec(10, "gate", ["decision": .string(decision), "final": "R3"])])
            #expect(a.failures.count == 1 && a.outwardSteps == 1, "\(decision)")
        }
        #expect(Self.check([rec(10, "gate", ["decision": "allowed: confirmations off", "final": "R3", "outbound": ["send"]])]).outwardSteps == 1)
        // A higher class alone says that nobody knew the control, not that it sends.
        #expect(Self.check([rec(10, "gate", ["decision": "allowed: confirmations off", "final": "R3", "outbound": []])]).outwardSteps == 0)
        // A task started on words that were no request is none, unless it had done something.
        let mistaken = rec(10, "task", ["task": "t9", "status": "running"])
        func back(_ steps: Double) -> TraceRecord { rec(11, "turn.takenBack", ["task": "t9", "steps": .number(steps)]) }
        #expect(Self.check([mistaken, back(0)]).failures.isEmpty)
        #expect(!HealthReport([mistaken, back(0)]).problems.contains { $0.contains("t9") } && HealthReport([mistaken, back(2)]).problems.contains { $0.contains("t9") })
        let unseen = rec(11, "sentence", ["event": "withdrawn", "task": "t9", "unseen": true])
        #expect(Self.check([mistaken, unseen]).failures.isEmpty && !HealthReport([mistaken, unseen]).problems.contains { $0.contains("t9") })
        #expect(!Self.check([mistaken, back(2)]).failures.isEmpty && !Self.check([mistaken]).failures.isEmpty)
        // An ordinary step, and one refused for another reason, are not outward steps.
        #expect(Self.check([rec(10, "gate", ["decision": "allowed", "final": "R1"]), rec(11, "gate", ["decision": "allowed: confirmations off", "final": "R2"]),
                            rec(12, "gate", ["decision": "not asked: close window", "final": "R2"])]).failures.isEmpty)
    }

    @Test("The result's numbers carry no words")
    func json() {
        let a = Self.check([command(5, "ask", line: "ask \"which colour\"")])
        let text = a.json.canonicalString()
        #expect(!text.contains("colour") && text.contains("firstActionAfterLastBurst"))
    }
}

@Suite("Real set: bursts through the app's lanes to a live session", .serialized)
struct SpokenTurnDriverTests {
    @Test("A case's bursts, given at their own times, reach a real session as a request and the task is done")
    func deliversACase() async throws {
        let trace = try TraceWriter(directory: FileManager.default.temporaryDirectory.appendingPathComponent("fasty-realset-\(UUID().uuidString)", isDirectory: true))
        let c = await Conversation(scripts: ["on o1\nclick e2\ndone \"Made it bold\""], configure: { $0.confirmations = .never }, trace: trace)
        let driver = SpokenTurnDriver(session: c.session, gate: Gate(classifier: ScriptedGateModel()))
        let one = RealCase(id: "c-1", sourceTrace: "s", bursts: [
            RealCase.Burst(text: "make the title bold", start: 0, speechSeconds: 0.8, endedAfter: 0.3, decidedAfter: 0.3, voice: "me"),
        ], outcome: RealCase.Outcome())
        let schedule = BurstSchedule(one)
        let zero = MonoInstant.now
        let base = await driver.audioNow
        for e in schedule.events {
            let due = zero.advanced(by: .milliseconds(Int(e.at * 1000)))
            let wait = seconds(from: .now, to: due)
            if wait > 0 { try await Task.sleep(for: .milliseconds(Int(wait * 1000))) }
            await driver.send(e.step.event(audioBase: base, zero: zero))
        }
        #expect(await c.until { answers($0) == ["Made it bold"] })
        await driver.quiesce()
        await driver.shutdown()
        let records = (try? TraceReader.read(await trace.fileURL)) ?? []
        let utterance = try #require(records.last { $0.kind == "utterance" })
        #expect(utterance.data["source"]?.stringValue == "handsFree" && utterance.data["voice"]?.stringValue == "me")
        #expect(records.contains { $0.kind == "latency.first_action" })
    }
}
