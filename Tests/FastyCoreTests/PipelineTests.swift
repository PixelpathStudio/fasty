import FastyCore
import FastyPlatform
import Foundation
import Testing

/// The listening pipeline, driven by scripted partials (realtime plan W0, W2.4).
@Suite("Listening pipeline", .serialized)
struct PipelineTests {
    /// "Open Safari and find": the word after "and" makes the clause stable (W6).
    let openSafariAnd = PartialScript("open@0.3 Safari@0.7 and@0.9 find@1.3")

    // MARK: Push-to-talk

    @Test func aReleasedPressWaitsForItsLastWords() async {
        var h = await PipelineHarness(handsFree: false)
        await h.send(.keyDown)
        await h.send(.partial(Partial(text: "open notes")))
        let up = await h.send(.keyUp)
        // Words still pending: up to 1.5 s.
        #expect(up.contains(.schedule(.drainLimit(press: 1), ms: 1500)))
        // At 150 ms the last piece hasn't come: keep waiting.
        #expect(await h.fire(.drainCheck(press: 1)).routes.isEmpty)
        // It comes: the press goes at once.
        let out = await h.send(.segment(PartialScript("open@0.3 notes@0.6").segment(), voiceEndedAt: h.clock))
        #expect(out.routes.map(\.utterance.text) == ["open notes"])
        // The limit is stale now.
        #expect(await h.fire(.drainLimit(press: 1)).isEmpty)
    }

    @Test func anEmptyPressIsCancelled() async {
        var h = await PipelineHarness(handsFree: false)
        await h.send(.keyDown)
        await h.send(.keyUp)
        let out = await h.fire(.drainCheck(press: 1))
        #expect(out.contains(.listeningCancelled))
        #expect(out.routes.isEmpty)
    }

    @Test func aTapMutesHandsFreeAndAHoldIsPushToTalk() async {
        var h = await PipelineHarness()
        await h.send(.keyDown)
        let tap = await h.send(.keyUp)
        #expect(tap.contains(.setMuted(true)))
        #expect(h.pipeline.microphone(h.context).handsFreeOn == false)
        await h.send(.keyDown)
        h.advance(0.35)
        let hold = await h.fire(.pushToTalkHold)
        #expect(hold.contains(.ensureMicrophone))
        #expect(h.pipeline.keyHeld)
    }

    // MARK: Hands-free, who is speaking

    @Test func deafWhileFastySpeaksWithoutEchoRemoval() async {
        var h = await PipelineHarness()
        h.context.fastySpeaking = true
        #expect(await h.send(.speechStarted).isEmpty)
        #expect(await h.send(.partial(openSafariAnd.partials.last!)).isEmpty)
        h.context.hearsWhileSpeaking = true
        h.context.hasVoiceProfile = true
        #expect(await h.send(.speechStarted).contains(.duckReply(true)))
    }

    // MARK: Dictation is sealed

    // MARK: Routing and the ledger

    @Test func typedLinesAreTheirOwnTurn() async {
        var h = await PipelineHarness()
        let a = await h.send(.typed("open Notes", clicked: false, snapshot: nil))
        let b = await h.send(.typed("open Safari", clicked: false, snapshot: nil))
        #expect(a.routes.first?.utterance.source == .typed)
        #expect(a.routes.first?.utterance.turn != b.routes.first?.utterance.turn)
    }

    // MARK: Repair

    // MARK: What the Listener shows

    @Test func wordsShowOnlyForYourVoiceAndLeaveAtTheEnd() async {
        var h = await PipelineHarness(model: ScriptedGateModel())
        let other = await h.startSaying(PartialScript("hello@0.3 there@0.6"), speaker: .other)
        #expect(!other.contains { if case .showWords = $0 { true } else { false } })
        var h2 = await PipelineHarness(model: ScriptedGateModel())
        let mine = await h2.speak(PartialScript("open@0.3 Notes@0.6"))
        #expect(mine.contains(.showWords("open Notes")))
        // Your decided words are kept as the line of what you said, not blanked (final plan 6).
        #expect(mine.contains(.keepWords))
        #expect(h2.pipeline.voiceState(h2.context) != .hearingYou)
    }

    @Test func theMicrophoneFollowsTheSetting() async {
        let h = await PipelineHarness()
        var c = h.context
        c.micRunning = false
        #expect(h.pipeline.microphone(c).start)
        c.systemPaused = "the screen is locked"
        c.micRunning = true
        let paused = h.pipeline.microphone(c)
        #expect(paused.stop && paused.forget)
        c.systemPaused = nil
        c.handsFree = false
        #expect(h.pipeline.microphone(c).stop)
    }
}

/// "Stop" on partial words (realtime plan X2): a soft freeze at once, committed after ~250 ms of
/// quiet, resumed when more words follow. One classifier (`ControlWords`) decides it.
@Suite("Stop while speaking", .serialized)
struct SoftStopTests {
    /// A harness with a task running; the audio clock 0.1 s past the last word.
    func busy(handsFree: Bool = true) async -> PipelineHarness {
        var h = await PipelineHarness(model: ScriptedGateModel(), handsFree: handsFree)
        h.session.taskRunning = true
        return h
    }

    func stops(_ out: [PipelineAction]) -> Int { out.directives.filter { $0 == .control(.stop, source: .voice) }.count }

    @Test func stopFreezesAtOnceAndCommitsAfterQuiet() async {
        var h = await busy()
        h.context.audioNow = 0.6
        let out = await h.startSaying(PartialScript("stop@0.5"))
        // Frozen on the partial, before the end of the speech; nothing stopped yet.
        #expect(out.contains(.softStop))
        #expect(h.pipeline.softStopped)
        #expect(stops(out) == 0)
        // 100 ms of quiet already passed since the word: the commit is 150 ms away.
        #expect(out.contains(.schedule(.stopCommit, ms: 150)))
        // Voice still going (no new words yet): not committed, looked at again shortly.
        #expect(await h.fire(.stopCommit) == [.schedule(.stopCommit, ms: 50)])
        await h.send(.voiceActivity(false))
        h.advance(0.15)
        let commit = await h.fire(.stopCommit)
        #expect(stops(commit) == 1)
        #expect(commit.contains(.stopReply))
        let trace = commit.traces("stop").first
        #expect(trace?["from"] == .string("partial"))
        #expect(trace?["softMs"] == .number(100))
        #expect(trace?["commitMs"] == .number(250))
        #expect(trace?["resumed"] == .bool(false))
        #expect(trace?["turn"] != nil)
        // The end of the speech is that stop: not asked of the Gate, not stopped twice.
        let end = await h.send(.segment(PartialScript("stop@0.5").segment(), voiceEndedAt: h.clock))
        #expect(end.routes.isEmpty)
        #expect(stops(end) == 0)
        #expect(end.contains(.logUser("stop")))
        #expect(end.traces("utterance").first?["rule"] == .string("stop while speaking"))
        #expect(!h.pipeline.softStopped)
    }

    @Test func stopTheMusicResumesAndStaysARequest() async {
        var h = await busy()
        let out = await h.speak(PartialScript("stop@0.5 the@0.7 music@1.0"))
        #expect(out.contains(.softStop))
        #expect(out.contains(.resumeAfterStop))
        #expect(stops(out) == 0)
        let trace = out.traces("stop").first
        #expect(trace?["resumed"] == .bool(true))
        #expect(trace?["commitMs"] == .null)
        #expect(out.routes.map(\.utterance.text) == ["stop the music"])
        #expect(await h.fire(.stopCommit).isEmpty)
    }

    @Test func theEndOfSpeechBeforeTheQuietCommitsAtOnce() async {
        var h = await busy()
        await h.startSaying(PartialScript("hold@0.3 on,@0.5 stop@0.8"))
        #expect(h.pipeline.softStopped)
        let end = await h.send(.segment(PartialScript("hold@0.3 on,@0.5 stop@0.8").segment(), voiceEndedAt: h.clock))
        #expect(stops(end) == 1)
        #expect(end.routes.isEmpty)
        #expect(end.traces("stop").first?["from"] == .string("partial"))
    }

    @Test func wordsAfterACommittedStopStillGoToTheGate() async {
        var h = await busy()
        await h.startSaying(PartialScript("stop@0.5"))
        await h.send(.voiceActivity(false))
        #expect(stops(await h.fire(.stopCommit)) == 1)
        // The recogniser was late with the rest: the stop stays made, the request still runs.
        let end = await h.send(.segment(PartialScript("stop@0.5 the@0.9 music@1.2").segment(), voiceEndedAt: h.clock))
        #expect(stops(end) == 0)
        #expect(end.routes.map(\.utterance.text) == ["stop the music"])
    }

    @Test func theTVSayingStopDoesNothing() async {
        var h = await busy()
        h.context.playingThroughSpeakers = true
        h.context.tellsMediaApart = false
        let out = await h.startSaying(PartialScript("stop@0.5"))
        #expect(!out.contains(.softStop))
    }

    @Test func anotherVoiceMayStopOnlyWhileBusy() async {
        var h = await busy()
        #expect(await h.startSaying(PartialScript("stop@0.5"), speaker: .other).contains(.softStop))
        var idle = await PipelineHarness(model: ScriptedGateModel())
        #expect(!(await idle.startSaying(PartialScript("stop@0.5"), speaker: .other)).contains(.softStop))
    }

    @Test func nothingToStopMeansNoFreeze() async {
        var idle = await PipelineHarness(model: ScriptedGateModel())
        #expect(!(await idle.startSaying(PartialScript("stop@0.5"))).contains(.softStop))
        // With the talk key and nothing running, a pause after "stop" commits nothing ("stop … by
        // the bank"): the stop is settled when the press's speech ends.
        var press = await PipelineHarness(model: ScriptedGateModel(), handsFree: false)
        await press.send(.keyDown)
        let out = await press.send(.partial(PartialScript("stop@0.5").partials[0]))
        #expect(!out.contains(.softStop))
        #expect(!out.contains { if case .schedule(.stopCommit, _) = $0 { true } else { false } })
        let quiet = await press.send(.voiceActivity(false))
        #expect(stops(quiet) == 0)
        var rest = await press.send(.segment(PartialScript("stop@0.5").segment(), voiceEndedAt: press.clock))
        rest += await press.send(.keyUp)
        rest += await press.fire(.drainCheck(press: 1))
        #expect(rest.routes.isEmpty)
        #expect(stops(rest) == 1)
    }

    @Test func aPauseInsideAPressDoesNotStopNothing() async {
        var press = await PipelineHarness(model: ScriptedGateModel(), handsFree: false)
        await press.send(.keyDown)
        let script = PartialScript("stop@0.4 by@1.2 the@1.4 bank@1.6")
        var out: [PipelineAction] = []
        for p in script.partials { out += await press.send(.partial(p)) }
        out += await press.send(.voiceActivity(false))
        #expect(stops(out) == 0)
        #expect(!out.contains(.softStop))
    }

    @Test func haltWordsNeverFreeze() async {
        var h = await busy()
        for words in ["wait@0.4", "no@0.4", "not@0.3 that@0.5"] {
            #expect(!(await h.startSaying(PartialScript(words))).contains(.softStop))
        }
    }

    @Test func deafWhileFastySpeaksWithoutEchoRemoval() async {
        var h = await busy()
        h.context.fastySpeaking = true
        h.context.hearsWhileSpeaking = false
        #expect(!(await h.startSaying(PartialScript("stop@0.5"))).contains(.softStop))
        // With echo removal Fasty's own speech counts as something to stop.
        var e = await PipelineHarness(model: ScriptedGateModel())
        e.context.fastySpeaking = true
        e.context.hearsWhileSpeaking = true
        #expect(await e.startSaying(PartialScript("stop@0.5")).contains(.softStop))
    }

    @Test func theMicrophoneStoppingLetsAFreezeGo() async {
        var h = await busy()
        await h.startSaying(PartialScript("stop@0.5"))
        let out = await h.send(.microphoneStopped)
        #expect(out.contains(.resumeAfterStop))
        #expect(!h.pipeline.softStopped)
    }
}
