@testable import FastyCore
import FastyPlatform
import Foundation
import Synchronization
import Testing

// Final plan, step 1: the fast path on push-to-talk and the name. No Gate model call; the task
// model starts on the words so far; only harmless steps run before the sentence ends; and one
// grant, checked right before every post, keeps a stopped or replaced step from posting.

private func isClick(_ a: PlatformAction) -> Bool { if case .click = a { true } else { false } }
private func isKey(_ a: PlatformAction) -> Bool { if case .key = a { true } else { false } }
private func isOpen(_ a: PlatformAction) -> Bool { if case .open = a { true } else { false } }

/// Waits until the condition holds (up to `seconds`).
@discardableResult
private func eventually(_ seconds: Double = 5, _ ok: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await ok() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Suite("The barrier: a step whose grant went posts nothing (final plan 5.4)", .serialized)
struct InputGrantBarrierTests {
    /// The old task's click is held at the dispatch point: handed over, not yet posted.
    func heldClick(_ scripts: [String], configure: @escaping (inout SessionConfig) -> Void = { _ in }) async -> Conversation {
        let c = await Conversation(scripts: scripts, configure: { $0.confirmations = .never; configure(&$0) })
        await c.input.holdAtDispatch(isClick)
        await c.session.handle(.task(TaskRequest(text: "press the Send button", authority: .strong, source: .voice, turn: TurnID(1))))
        #expect(await eventually { await c.input.holding })
        return c
    }

    @Test("Replaced by a change while the click is on its way: no old click, no old completion, the changed task succeeds")
    func replacedByAChange() async {
        let c = await heldClick(["on o1\nclick e3\ndone \"old done\"", "on o2\nclick e2\ndone \"new done\""])
        await c.session.amend("no, press Bold instead", authority: .strong, source: .voice, target: nil)
        await c.input.releaseHeld()
        #expect(await c.until { answers($0) == ["new done"] })
        let clicks = await c.input.actions.filter(isClick)
        #expect(clicks.count == 1, "the old click was posted: \(clicks)")
        #expect(await c.input.withdrawn.count == 1)
        #expect(!c.answersSoFar().contains("old done"))
        // The model is told the old step did not happen, not that it did.
        #expect(c.toolOutputs(request: 1).contains("withdrawn"))
        #expect(c.statuses().values.allSatisfy { $0 == .done })
        await c.expectSettled()
    }

    @Test("Stop while the click is on its way: nothing is posted, nothing completes, and the next task succeeds")
    func stopped() async {
        let c = await heldClick(["on o1\nclick e3\ndone \"old done\"", "on o2\nclick e2\ndone \"new done\""])
        await c.session.stop()
        await c.input.releaseHeld()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await c.input.actions.filter(isClick).isEmpty)
        #expect(await c.input.withdrawn.count == 1)
        #expect(c.answersSoFar().isEmpty)
        await c.session.handle(.task(TaskRequest(text: "press the Bold button", authority: .strong, source: .voice, turn: TurnID(2))))
        #expect(await c.until { answers($0) == ["new done"] })
        #expect(await c.input.actions.filter(isClick).count == 1)
        #expect(c.statuses()["press the Send button"] != .done)
        await c.expectSettled(stopUsed: true)
    }

    @Test("Paused while the click is on its way: nothing is posted while paused, and the work goes on only when told to")
    func paused() async {
        let c = await heldClick(["on o1\nclick e3\ndone \"old done\"", "on o2\nclick e2\ndone \"new done\""])
        await c.session.handle(.control(.halt, source: .voice))
        await c.input.releaseHeld()
        #expect(await eventually { await c.session.state == .paused })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await c.input.actions.filter(isClick).isEmpty)
        #expect(await c.input.withdrawn.count == 1)
        #expect(c.answersSoFar().isEmpty)
        await c.session.handle(.control(.resume, source: .voice))
        #expect(await c.until { answers($0) == ["new done"] })
        #expect(await c.input.actions.filter(isClick).count == 1)
        #expect(!c.answersSoFar().contains("old done"))
        await c.expectSettled(stopUsed: true)
    }

    @Test("A late result: the app answers after the step's deadline, when the task has moved on; the late click is not posted")
    func delayedResult() async {
        let c = await heldClick(["on o1\nclick e3\ndone \"old done\"", "on o2\nkey cmd+b\ndone \"new done\""],
                                configure: { $0.actionTimeoutSeconds = 0.3 })
        // The deadline passes with the click still held; the task hears of it and goes on. A send
        // whose result is not known is said with the answer (SMART_DESIGN_PLAN 5.13).
        #expect(await c.until { answers($0).count == 1 })
        #expect(c.answersSoFar().first?.hasPrefix("new done") == true)
        #expect(c.answersSoFar().first?.contains("Not known whether it went out: click · Send") == true)
        await c.input.releaseHeld()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await c.input.actions.filter(isClick).isEmpty, "the late click was posted")
        #expect(await c.input.withdrawn.count == 1)
        #expect(await c.input.actions.filter(isKey).count == 1)
        #expect(c.toolOutputs(request: 1).contains("did not respond"))
        #expect(!c.answersSoFar().contains("old done"))
    }

    @Test("A grant is one step's: the same task, revision and run with another step is another grant")
    func grantIsPerStep() {
        let permit = InputPermit()
        let id = UUID()
        let first = InputGrant(task: id, revision: 0, run: 1, step: 1)
        permit.give(first)
        #expect(permit.holds(first))
        #expect(InputPermit.$bound.withValue((first, permit)) { InputPermit.stillGranted })
        permit.give(InputGrant(task: id, revision: 0, run: 1, step: 2))
        #expect(!permit.holds(first))
        #expect(InputPermit.$bound.withValue((first, permit)) { !InputPermit.stillGranted })
        permit.revoke()
        #expect(!permit.holds(InputGrant(task: id, revision: 0, run: 1, step: 2)))
        // An action with no grant bound (an activation, a bench tool) is not a step.
        #expect(InputPermit.stillGranted)
    }
}

@Suite("Push-to-talk and the name go straight to the task model (final plan 4.1)", .serialized)
struct NoGateCallTests {
    final class Counting: GateClassifier, @unchecked Sendable {
        let calls = Counter()
        func classify(_ input: GateModelInput) async -> ForFasty? {
            calls.add()
            return .yes
        }
    }

    func tasks(_ out: [PipelineAction]) -> [TaskRequest] {
        out.directives.compactMap { if case .task(let r) = $0 { r } else { nil } }
    }

    @Test("Push-to-talk: no Gate model call at the pause or at the release, and the request has full rights")
    func pushToTalk() async {
        let c = Counting()
        var h = PipelineDriver(classifier: c, handsFree: false)
        let script = PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6")
        var out = await h.send(.keyDown)
        for p in script.partials { out += await h.send(.partial(p)) }
        out += await h.send(.voiceEnded(script.text))
        out += await h.send(.segment(script.segment(), voiceEndedAt: h.clock))
        out += await h.send(.keyUp)
        out += await h.settle(within: 3)
        #expect(c.calls.value == 0)
        #expect(out.asksAtPause.isEmpty)
        // Started on the words so far, at the pause, while the key was still held.
        #expect(out.startsWhileSpeaking.map(\.text) == ["find the cheapest flight to Goa"])
        #expect(out.startsWhileSpeaking.first?.authority == .strong)
        let taken = tasks(out)
        #expect(taken.map(\.text) == ["find the cheapest flight to Goa"])
        #expect(taken.first?.authority == .strong)
        #expect(taken.first?.turn == out.startsWhileSpeaking.first?.turn)
        #expect(out.withdrawals.isEmpty)
    }

    @Test("Speech that starts with Fasty's name is decided like any other: one Gate model call, and no rule takes the name out of the words")
    func theName() async {
        let c = Counting()
        var h = PipelineDriver(classifier: c, handsFree: true)
        h.context.hasVoiceProfile = true
        var out = await h.speak(PartialScript("Fasty@0.3 find@0.6 the@0.7 cheapest@1.1 flight@1.4 to@1.5 Goa@1.9"))
        out += await h.settle(within: 3)
        // No list of the name's spellings decides who was addressed (SMART_DESIGN_PLAN 5.16): the
        // Gate's model is asked once, at the pause, and its answer is the decision.
        #expect(c.calls.value == 1)
        #expect(out.asksAtPause.count == 1)
        let taken = tasks(out)
        #expect(taken.map { $0.text.lowercased() } == ["fasty find the cheapest flight to goa"])
        #expect(taken.first?.authority == .strong)
    }

    @Test("Hands-free outside the engaged window: the Gate's question and the task model start together at the pause, the task unseen")
    func handsFreeAsksAndStartsTogether() async {
        let c = Counting()
        var h = PipelineDriver(classifier: c, handsFree: true)
        h.context.hasVoiceProfile = true
        var out = await h.speak(PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6"))
        out += await h.settle(within: 3)
        // One Gate call: the one started at the pause answers the decision.
        #expect(c.calls.value == 1)
        #expect(out.asksAtPause.count == 1)
        #expect(out.starts.map(\.confirmed) == [false])
        #expect(out.starts.first?.request.authority == .weak)
        // The Gate's yes is the request handed over, with the rights the Gate gave.
        #expect(tasks(out).count == 1)
        #expect(tasks(out).first?.authority == .strong)
        #expect(tasks(out).first?.turn == out.starts.first?.request.turn)
        #expect(out.withdrawals.isEmpty)
        // The words show only after the yes.
        let firstShown = out.firstIndex { if case .showWords = $0 { true } else { false } }
        let asked = out.firstIndex { if case .route = $0 { true } else { false } }
        #expect(firstShown != nil && asked != nil && firstShown! > asked!)
    }

    @Test("The Gate says no: the task started beside it is taken back, and nothing was shown")
    func aNoTakesTheStartBack() async {
        var h = await PipelineDriver(model: ScriptedGateModel(answers: ["open the door for the delivery please": .no]), handsFree: true)
        h.context.hasVoiceProfile = true
        var out = await h.speak(PartialScript("open@0.3 the@0.4 door@0.8 for@1.0 the@1.1 delivery@1.5 please@1.8"))
        out += await h.settle(within: 3)
        #expect(out.starts.map(\.confirmed) == [false])
        #expect(out.withdrawals.count == 1)
        #expect(tasks(out).isEmpty)
        #expect(!out.contains { if case .showWords = $0 { true } else { false } })
        #expect(!out.contains { if case .logUser = $0 { true } else { false } })
    }

    @Test("Inside the engaged window, in his matched voice: the task starts as a row at the pause, and the judge is asked beside it, once, with nothing waiting for it")
    func theEngagedWindowWaitsForNoGate() async {
        let c = Counting()
        var h = PipelineDriver(classifier: c, handsFree: true)
        h.context.hasVoiceProfile = true
        await h.gate.noteAddressed(now: h.clock)
        var out = await h.speak(PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6"))
        out += await h.settle(within: 3)
        // Asked at the pause, in parallel with the start (THIRD_RUN_PLAN B): one call, used for
        // the decision's reading of the turn.
        #expect(out.asksAtPause.count == 1)
        #expect(c.calls.value == 1)
        #expect(out.starts.map(\.confirmed) == [true])
        #expect(tasks(out).first?.authority == .strong)
    }

    @Test("Someone else is talking, or a voice not matched yet: only the Gate is asked, and no task starts beside it. No test of the wording keeps a start back")
    func otherSpeechReachesOnlyTheGate() async {
        let script = PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6")
        var talking = PipelineDriver(classifier: Counting(), handsFree: true)
        talking.context.hasVoiceProfile = true
        talking.context.otherVoiceRecently = true
        let a = await talking.speak(script)
        #expect(a.starts.isEmpty && a.asksAtPause.count == 1)
        var unsure = PipelineDriver(classifier: Counting(), handsFree: true)
        unsure.context.hasVoiceProfile = true
        let b = await unsure.speak(script, speaker: .unsure)
        // Not clearly someone else: the Gate's question is on its way at the pause, and nothing
        // of the screen is prepared for a voice that is not matched (SECOND_RUN_PLAN 3.E, D7).
        #expect(b.starts.isEmpty && b.asksAtPause.count == 1)
        var chat = PipelineDriver(classifier: Counting(), handsFree: true)
        chat.context.hasVoiceProfile = true
        let d = await chat.speak(PartialScript("that@0.3 was@0.5 a@0.6 long@0.9 meeting@1.3"))
        // In his matched voice with nobody else talking the task model starts beside the Gate's
        // question whatever the words are, unseen and with no rights until the Gate's yes.
        #expect(d.starts.map(\.confirmed) == [false] && d.asksAtPause.count == 1)
        #expect(d.starts.first?.request.authority == .weak)
    }

    @Test("Another person's voice reaches neither model, and none of its words are traced")
    func anotherVoiceGoesNowhere() async {
        let c = Counting()
        var h = PipelineDriver(classifier: c, handsFree: true)
        h.context.hasVoiceProfile = true
        h.context.speechInTraces = true
        var out = await h.speak(PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6"), speaker: .other)
        out += await h.settle(within: 3)
        #expect(c.calls.value == 0)
        #expect(out.starts.isEmpty && out.asksAtPause.isEmpty && tasks(out).isEmpty)
        for t in out.traces("utterance") { #expect(t["text"] == nil) }
    }

    @Test("No model reachable hands-free: request-like words make no row and no task")
    func noModelNoTask() async {
        var h = PipelineDriver(classifier: nil, handsFree: true)
        h.context.hasVoiceProfile = true
        var out = await h.speak(PartialScript("find@0.3 the@0.4 cheapest@0.8 flight@1.1 to@1.2 Goa@1.6"))
        out += await h.settle(within: 3)
        #expect(out.starts.isEmpty && tasks(out).isEmpty)
    }

    @Test("Every accepted request gets a cloud transcript of its own audio, named by number, after the yes and beside the request")
    func secondTranscriptByUtterance() async {
        var h = PipelineDriver(classifier: Counting(), handsFree: true)
        h.context.hasVoiceProfile = true
        h.context.secondTranscript = true
        let script = PartialScript("Fasty@0.3 open@0.6 my@0.7 email@1.0")
        var out = await h.send(.speechStarted)
        h.context.speaker = .me
        for p in script.partials { out += await h.send(.partial(p)) }
        out += await h.send(.voiceEnded(script.text))
        out += await h.send(.segment(script.segment(audio: 7), voiceEndedAt: h.clock))
        out += await h.settle(within: 3)
        let asked = out.compactMap { a -> SecondWords? in if case .transcribe(let s) = a { s } else { nil } }
        #expect(asked.map(\.audio) == [7])
        // Never waited for: the request is handed over before the transcript is asked for.
        let performed = out.firstIndex { if case .perform(.task) = $0 { true } else { false } }
        let transcribed = out.firstIndex { if case .transcribe = $0 { true } else { false } }
        #expect(performed != nil && transcribed != nil && performed! < transcribed!)
        #expect(asked.first.map { PipelineAction.transcribe($0).path } == .immediate)
    }

    @Test("No cloud transcript in a call, with another voice in the audio, or for a voice that is not matched")
    func noTranscriptOfOtherPeoplesAudio() async {
        for change in ["call", "otherVoice", "unsure", "off"] {
            var h = PipelineDriver(classifier: Counting(), handsFree: true)
            h.context.hasVoiceProfile = true
            h.context.secondTranscript = change != "off"
            let script = PartialScript("Fasty@0.3 open@0.6 my@0.7 email@1.0")
            var out = await h.send(.speechStarted)
            h.context.speaker = change == "unsure" ? .unsure : .me
            if change == "call" { h.context.inCall = true }
            if change == "otherVoice" { h.context.otherVoiceRecently = true }
            for p in script.partials { out += await h.send(.partial(p)) }
            out += await h.send(.voiceEnded(script.text))
            out += await h.send(.segment(script.segment(audio: 7), voiceEndedAt: h.clock))
            out += await h.settle(within: 3)
            #expect(!out.contains { if case .transcribe = $0 { true } else { false } }, "\(change)")
        }
    }

    @Test("One start a press: it starts on the words so far, however few, and more words at a later pause go to the same start")
    func oneStartAPress() async {
        var h = PipelineDriver(classifier: nil, handsFree: false)
        var out = await h.send(.keyDown)
        // No count of words decides it: whether more is coming is the task model's to say.
        out += await h.send(.voiceEnded("open the"))
        #expect(out.startsWhileSpeaking.map(\.text) == ["open the"])
        out += await h.send(.voiceEnded("open the quarterly report"))
        out += await h.send(.voiceEnded("open the quarterly report"))
        out += await h.send(.voiceEnded("open the quarterly report and scroll to the end"))
        let starts = out.startsWhileSpeaking
        #expect(starts.map(\.text) == ["open the", "open the quarterly report", "open the quarterly report and scroll to the end"])
        #expect(Set(starts.map(\.turn)).count == 1)
        #expect(h.pipeline.startedWhileSpeaking)
        // The press ends with nothing said that counts: the start is taken back.
        var empty = PipelineDriver(classifier: nil, handsFree: false)
        var o = await empty.send(.keyDown)
        o += await empty.send(.voiceEnded("open the quarterly report"))
        o += await empty.send(.keyUp)
        o += await empty.settle(within: 3)
        #expect(o.startsWhileSpeaking.count == 1)
        #expect(o.withdrawals.count == 1 || !o.directives.isEmpty)
    }
}

@Suite("Harmless-first: what may run before the sentence ends (final plan 4.3)", .serialized)
struct OpenSentenceTests {
    var press: EarlyContext {
        var c = EarlyContext()
        c.pushToTalk = true
        return c
    }

    /// A Mac where Safari (77) and Notes (88) come to the front when opened.
    func harness(_ scripts: [String]) async -> (Harness, MovableScene) {
        let scene = MovableScene()
        let h = await Harness(scripts: scripts, scene: scene, configure: { $0.confirmations = .never })
        await h.input.setLaunches("Safari", 77)
        await h.input.setLaunches("Notes", 88)
        await h.input.setOnPerform { a in
            switch a {
            case .open(.app, let name, true): scene.front.withLock { $0 = name.lowercased() == "safari" ? 77 : 88 }
            case .activate(let pid): scene.front.withLock { $0 = pid }
            default: break
            }
        }
        return (h, scene)
    }

    func said(_ text: String, turn: UInt64 = 1) -> TaskRequest {
        TaskRequest(text: text, authority: .strong, source: .voice, spokenAt: .now, turn: TurnID(turn))
    }

    @Test("A named app opens before the sentence ends; nothing else acts until it ends; then the rest runs, with one model call")
    func theAppOpensAndTheRestWaits() async {
        let (h, scene) = await harness(["on o1\n" + #"open app "Notes""# + "\nkey cmd+b\n" + #"done "Made it bold""#])
        await h.session.heardSoFar(HeardSoFar(request: said("open Notes and make the title bold"), context: press, speech: 0, confirmed: true))
        #expect(await h.session.sentenceOpen)
        // On the list from the first moment: nothing that starts early is hidden.
        #expect(await h.session.taskSummaries.map(\.text) == ["open Notes and make the title bold"])
        #expect(await eventually { await h.input.actions.contains(where: isOpen) })
        #expect(scene.front.withLock { $0 } == 88)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await h.input.actions.filter(isKey).isEmpty, "a key was posted before the sentence ended")
        #expect(await h.session.taskSummaries.first?.status == .running)
        // The key is released: the sentence is the same words.
        await h.session.handle(.task(said("open Notes and make the title bold")))
        #expect(await !h.session.sentenceOpen)
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.input.actions.filter(isKey).count == 1)
        #expect(await h.input.actions.filter(isOpen).count == 1)
        #expect(await h.session.taskSummaries.count == 1)
        #expect(h.model.allRequests.count == 1)
    }

    @Test("More words: the row shows them, the model is told at its next command, and the old words' step never runs")
    func moreWords() async {
        let (h, _) = await harness(["on o1\n" + #"open app "Notes""# + "\nkey cmd+b\n" + #"done "old""#,
                                    "on o2\nkey cmd+i\n" + #"done "Made it italic""#])
        await h.session.heardSoFar(HeardSoFar(request: said("open Notes and make the title"), context: press, speech: 0, confirmed: true))
        #expect(await eventually { await h.input.actions.contains(where: isOpen) })
        await h.session.heardSoFar(HeardSoFar(request: said("open Notes and make the title italic"), context: press, speech: 0, confirmed: true))
        #expect(await h.session.taskSummaries.map(\.text) == ["open Notes and make the title italic"])
        // Words that only add leave the opened app where it is.
        #expect(await h.input.activations.isEmpty)
        await h.session.handle(.task(said("open Notes and make the title italic")))
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        let keys = await h.input.actions.filter(isKey)
        #expect(keys.count == 1, "\(keys)")
        #expect(h.model.allRequests.count == 2)
        let told = h.model.allRequests[1].compactMap { e -> String? in
            switch e {
            case .toolOutput(_, let t, _), .syntheticObservation(_, let t, _): t
            case .user(let t): t
            default: nil
            }
        }.joined(separator: "\n")
        #expect(told.contains(#"Everything said in this turn so far: "open Notes and make the title italic""#))
        #expect(told.contains(#"Newest part: "italic""#))
        #expect(await h.session.taskSummaries.count == 1)
    }

    @Test("A correction said in the same breath is the model's to read: nothing is taken back by rule, and nothing typed or pressed comes from the old words")
    func aCorrectionInTheSameBreath() async {
        let (h, scene) = await harness(["on o1\n" + #"open app "Safari""# + "\nkey cmd+l\n" + #"done "old""#,
                                        "on o2\n" + #"open app "Notes""# + "\n" + #"done "Opened Notes""#])
        await h.session.heardSoFar(HeardSoFar(request: said("open Safari and go to"), context: press, speech: 0, confirmed: true))
        #expect(await eventually { scene.front.withLock { $0 } == 77 })
        let changed = "open Safari and go to no wait open Notes"
        await h.session.heardSoFar(HeardSoFar(request: said(changed), context: press, speech: 0, confirmed: true))
        // No list of correcting words is read (SMART_DESIGN_PLAN 5.16): the words only grew.
        #expect(await h.input.activations.isEmpty)
        #expect(await h.session.taskSummaries.map(\.text) == [changed])
        await h.session.handle(.task(said(changed)))
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.input.actions.filter(isKey).isEmpty, "a key from the old words was posted")
        #expect(scene.front.withLock { $0 } == 88)
        #expect(await h.session.taskSummaries.count == 1)
        #expect(h.model.allRequests.count == 2)
    }

    @Test("The earlier words themselves change: the app that was in front comes back, and nothing typed or pressed comes from the old words")
    func theSentenceChanges() async {
        let (h, scene) = await harness(["on o1\n" + #"open app "Safari""# + "\nkey cmd+l\n" + #"done "old""#,
                                        "on o2\n" + #"open app "Notes""# + "\n" + #"done "Opened Notes""#])
        await h.session.heardSoFar(HeardSoFar(request: said("open Safari and go to"), context: press, speech: 0, confirmed: true))
        #expect(await eventually { scene.front.withLock { $0 } == 77 })
        let changed = "open Notes and go to the last note"
        await h.session.heardSoFar(HeardSoFar(request: said(changed), context: press, speech: 0, confirmed: true))
        // The one undo that is kept: the app you were in is in front again.
        #expect(await h.input.activations == [4242])
        #expect(await h.session.taskSummaries.map(\.text) == [changed])
        await h.session.handle(.task(said(changed)))
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.input.actions.filter(isKey).isEmpty, "a key from the old words was posted")
        #expect(scene.front.withLock { $0 } == 88)
        #expect(await h.session.taskSummaries.count == 1)
    }

    @Test("Not a request after all (a stop, an empty press): the row goes, nothing is posted, the front app comes back")
    func withdrawn() async {
        let (h, scene) = await harness(["on o1\n" + #"open app "Safari""# + "\nkey cmd+l\n" + #"done "old""#])
        await h.session.heardSoFar(HeardSoFar(request: said("open Safari and go to"), context: press, speech: 0, confirmed: true))
        #expect(await eventually { scene.front.withLock { $0 } == 77 })
        await h.session.withdrawHeard(TurnID(1))
        #expect(await !h.session.sentenceOpen)
        #expect(await h.session.taskSummaries.isEmpty)
        #expect(await h.input.activations == [4242])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await h.input.actions.filter(isKey).isEmpty)
        let st = await h.session.state
        #expect(st == .idle, "\(st)")
        // Another turn's withdrawal touches nothing.
        await h.session.heardSoFar(HeardSoFar(request: said("open Notes and write hello", turn: 2), context: press, speech: 0, confirmed: true))
        await h.session.withdrawHeard(TurnID(1))
        #expect(await h.session.sentenceOpen)
        await h.session.stop()
        #expect(await !h.session.sentenceOpen)
    }

    func unseen(_ text: String) -> HeardSoFar {
        var c = EarlyContext()
        c.hasVoiceProfile = true
        c.speaker = .me
        let r = TaskRequest(text: text, authority: .weak, source: .voice, spokenAt: .now, turn: TurnID(1))
        return HeardSoFar(request: r, context: c, speech: 1, confirmed: false)
    }

    @Test("Beside the Gate's question: no row, no state and no action, harmless ones included, until its yes; then all of it")
    func nothingBeforeTheGatesYes() async {
        let (h, scene) = await harness(["on o1\n" + #"open app "Notes""# + "\nkey cmd+b\n" + #"done "Made it bold""#])
        await h.session.heardSoFar(unseen("open Notes and make the title bold"))
        #expect(await h.session.sentenceOpen)
        // The task model is at work, and nothing of it shows or acts.
        #expect(await eventually { h.model.allRequests.count == 1 })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await h.session.taskSummaries.isEmpty)
        #expect(await h.session.taskLines.isEmpty)
        #expect(await h.session.shownState == .idle)
        #expect(await h.input.actions.isEmpty, "something was posted before the Gate's yes")
        #expect(scene.front.withLock { $0 } != 88)
        // The Gate's yes, with the rights the Gate gave.
        await h.session.handle(.task(said("open Notes and make the title bold")))
        #expect(await !h.session.sentenceOpen)
        #expect(await h.session.taskSummaries.map(\.text) == ["open Notes and make the title bold"])
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.input.actions.filter(isOpen).count == 1)
        #expect(await h.input.actions.filter(isKey).count == 1)
        #expect(h.model.allRequests.count == 1)
    }

    @Test("The thinker never starts before the Gate's yes: asked for on the first line, it starts at the yes")
    func theThinkerWaitsForTheYes() async {
        let (h, _) = await harness(["on o1\nthink\n" + #"open app "Notes""# + "\nlook", "on o2\n" + #"done "ok""#])
        h.model.thoughts.withLock { $0 = [thought(brief: ("Notes is open", "operator", "the Notes window", "Notes is in front"))] }
        await h.session.heardSoFar(unseen("open Notes and think about how to lay out the page"))
        #expect(await eventually { h.model.allRequests.count == 1 })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(h.model.thinking.withLock { $0.isEmpty }, "the thinker was called before the yes")
        await h.session.handle(.task(said("open Notes and think about how to lay out the page")))
        #expect(await eventually { !h.model.thinking.withLock { $0.isEmpty } })
        #expect(await eventually { await h.session.taskSummaries.first?.status.isFinal == true })
    }

    @Test("More words while the task is unseen: it begins again on all of them, with one task at the yes and nothing of the first start")
    func unseenBeginsAgain() async {
        let (h, _) = await harness(["on o1\nkey cmd+b\n" + #"done "old""#, "on o1\nkey cmd+i\n" + #"done "Made it italic""#])
        await h.session.heardSoFar(unseen("open Notes and make the title"))
        #expect(await eventually { h.model.allRequests.count == 1 })
        await h.session.heardSoFar(unseen("open Notes and make the title italic"))
        #expect(await h.session.sentenceOpen)
        #expect(await eventually { h.model.allRequests.count == 2 })
        // The second start is given the whole request, not a change to half of one.
        let asked = h.model.allRequests[1].compactMap { if case .user(let t) = $0 { t } else { nil } }
        #expect(asked == ["open Notes and make the title italic"])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await h.input.actions.isEmpty)
        #expect(await h.session.taskSummaries.isEmpty)
        await h.session.handle(.task(said("open Notes and make the title italic")))
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.session.taskSummaries.count == 1)
        #expect(await h.input.actions.filter(isKey).count == 1)
        #expect(h.model.allRequests.count == 2)
    }

    @Test("The Gate's no: the unseen task goes, with nothing shown, posted or brought to the front")
    func theGatesNoLeavesNothing() async {
        let (h, _) = await harness(["on o1\n" + #"open app "Notes""# + "\n" + #"done "Opened Notes""#])
        await h.session.heardSoFar(unseen("open Notes and make the title bold"))
        #expect(await eventually { h.model.allRequests.count == 1 })
        await h.session.withdrawHeard(TurnID(1))
        #expect(await !h.session.sentenceOpen)
        #expect(await h.session.taskSummaries.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await h.input.actions.isEmpty)
        #expect(await h.input.activations.isEmpty)
        #expect(await h.session.state == .idle)
    }

    @Test("Anything else that arrives while a task is unseen takes it back first")
    func otherInputTakesTheUnseenTaskBack() async {
        let (h, _) = await harness(["on o1\nwait ~300\n" + #"done "old""#, "on o2\n" + #"done "typed""#])
        await h.session.heardSoFar(unseen("open Notes and make the title bold"))
        await h.session.submit("say hello", source: .typed)
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.session.taskSummaries.map(\.text) == ["say hello"])
    }

    @Test("Never a second start: nothing starts on a sentence while a task runs, asks or waits")
    func oneInFlight() async {
        let c = await Conversation(scripts: ["on o1\nwait ~600\ndone \"first\""], configure: { $0.confirmations = .never })
        await c.session.submit("first", source: .typed)
        try? await Task.sleep(for: .milliseconds(100))
        await c.session.heardSoFar(HeardSoFar(request: said("open Notes and write hello"), context: press, speech: 0, confirmed: true))
        #expect(await !c.session.sentenceOpen)
        #expect(await c.session.taskSummaries.count == 1)
        #expect(await c.until { answers($0) == ["first"] })
        await c.expectSettled()
    }

    @Test("When the policy refuses an early open (another voice in the room), even the open waits for the end of the sentence")
    func theOpenWaitsWhenRefused() async {
        let (h, _) = await harness(["on o1\n" + #"open app "Notes""# + "\n" + #"done "Opened Notes""#])
        var c = press
        c.pushToTalk = false
        c.hasVoiceProfile = true
        c.speaker = .other
        await h.session.heardSoFar(HeardSoFar(request: said("open Notes and write hello"), context: c, speech: 0, confirmed: true))
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await h.input.actions.isEmpty)
        await h.session.handle(.task(said("open Notes and write hello")))
        #expect(await eventually { await h.session.taskSummaries.first?.status == .done })
        #expect(await h.input.actions.filter(isOpen).count == 1)
    }
}

@Suite("The task model's first line: not for me (final plan 5.7)", .serialized)
struct FirstLineExitTests {
    func said(_ text: String, turn: UInt64 = 1) -> TaskRequest {
        TaskRequest(text: text, authority: .strong, source: .voice, spokenAt: .now, turn: TurnID(turn))
    }

    @Test("`notforme` parses, ends the script, and posts nothing; `more` is no command any more")
    func verbs() throws {
        let items = FCLStreamParser.parseScript("on o1\nnotforme\n")
        let verbs = items.compactMap { item -> Verb? in if case .command(let c) = item.kind { c } else { nil } }
        #expect(verbs == [.notForMe], "\(items.map(\.text))")
        #expect(Verb.notForMe.endsBatch && Verb.notForMe.isReadOnly)
        // Whether the owner has finished is the judge's to say, never the hands' (THIRD_RUN_PLAN B).
        let gone = FCLStreamParser.parseScript("on o1\nmore\n")
        #expect(gone.contains { if case .error = $0.kind { true } else { false } })
        #expect(!FCLLineParser.verbs.contains("more"))
    }

    @Test("notforme: the row goes, nothing is said or done, and the same words decided again are not started twice")
    func notForMe() async {
        let c = await Conversation(scripts: ["on o1\nnotforme", "on o3\nclick e2\ndone \"done\""], configure: { $0.confirmations = .never })
        await c.session.handle(.task(said("the match starts at nine tonight")))
        #expect(await eventually { await c.session.state == .idle && c.model.allRequests.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await c.session.taskSummaries.isEmpty)
        #expect(c.answersSoFar().isEmpty && c.briefs().isEmpty)
        #expect(await c.input.actions.isEmpty)
        // The end of the sentence brings the same words again: not started a second time.
        await c.session.handle(.task(said("the match starts at nine tonight")))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(c.model.allRequests.count == 1)
        #expect(await c.session.taskSummaries.isEmpty)
        // The next request runs as usual.
        await c.session.handle(.task(said("make the title bold", turn: 2)))
        #expect(await c.until { answers($0) == ["done"] })
        await c.expectSettled()
    }

    @Test("notforme is only the first line of a spoken request: later, or typed, it is refused and the task goes on")
    func notForMeOnlyFirst() async {
        let c = await Conversation(scripts: ["on o1\nnotforme", "on o2\ndone \"did it\""], configure: { $0.confirmations = .never })
        await c.session.submit("make the title bold", source: .typed)
        #expect(await c.until { answers($0) == ["did it"] })
        #expect(c.toolOutputs(request: 1).contains("only the first line of a spoken request"))
        await c.expectSettled()
    }
}
