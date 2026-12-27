import Testing
@testable import FastyCore

@Suite("The voice check is discounted while the Mac's own sound plays into the microphone")
struct TrustedSpeakerTests {
    @Test func someoneElseOverUnfilteredMacSoundIsOnlyUnsure() {
        #expect(SpeakerMatch.other.trusted(macSoundPlaying: true, macSoundRemoved: false) == .unsure)
    }

    @Test func otherwiseTheVerdictStands() {
        #expect(SpeakerMatch.other.trusted(macSoundPlaying: false, macSoundRemoved: false) == .other)
        #expect(SpeakerMatch.other.trusted(macSoundPlaying: true, macSoundRemoved: true) == .other)
        #expect(SpeakerMatch.me.trusted(macSoundPlaying: true, macSoundRemoved: false) == .me)
        #expect(SpeakerMatch.unsure.trusted(macSoundPlaying: true, macSoundRemoved: false) == .unsure)
    }

    @Test("Unsure speech still reaches the Gate, with weak rights")
    func unsureStillReachesTheGate() async {
        let gate = Gate(classifier: nil)
        var ctx = GateContext(mode: .open)
        ctx.speaker = SpeakerMatch.other.trusted(macSoundPlaying: true, macSoundRemoved: false)
        let d = await gate.decide(Utterance(text: "close this YouTube tab", source: .handsFree, snapshot: nil), context: ctx)
        #expect(d.rule != "not your voice")
        #expect(d.authority == .weak)
    }
}

@Suite("Fasty tells the model which pages it opened")
struct OpenedPagesTests {
    @Test("A later task's request carries the pages an earlier task opened")
    func laterTaskSeesOpenedPages() async {
        let c = await Conversation(scripts: [
            "on o1\nopen url \"https://www.linkedin.com/notifications/\"\ndone \"opened\"",
            "on o2\ndone \"closed\"",
        ], configure: { $0.confirmations = .never })
        await c.input.setRunning("browser", 4242)
        await c.session.submit("Check my LinkedIn notifications", source: .typed)
        #expect(await c.until { answers($0) == ["opened"] })
        await c.session.submit("Close these tabs", source: .typed)
        #expect(await c.until { answers($0) == ["opened", "closed"] })
        let second = c.model.requests.withLock { $0.count > 1 ? $0[1] : [] }
        let text = second.map { "\($0)" }.joined()
        #expect(text.contains("Pages Fasty opened"))
        #expect(text.contains("linkedin.com/notifications"))
    }
}
