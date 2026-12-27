import FastyCore
import FastyEar
import FastyPlatform
import Foundation
import Testing

/// The Ear's events become the listening pipeline's the same way in the app and in the bench's
/// speech-set runner (realtime plan W2).
@Suite("Ear events to pipeline events")
struct EarEventMappingTests {
    @Test func audioTimesMoveOntoTheCaptureTimeline() throws {
        let p = Partial(text: "open Safari", finalizedWords: 1, audioTime: 1.2, wordEnds: [0.5, 1.1])
        #expect(EarEvent.partial(p).pipelineEvent(captureBase: 10, audioNow: 1.3) == .partial(p.shifted(by: 10)))
        let now = MonoInstant.now
        let s = SegmentedUtterance(text: "open Safari", start: 0.2, end: 1.1)
        guard case .segment(let moved, let voiceEnded)? = EarEvent.utterance(s).pipelineEvent(captureBase: 10, audioNow: 1.6, now: now) else {
            Issue.record("an utterance is a segment")
            return
        }
        #expect(moved.start == 10.2 && moved.end == 11.1)
        // The voice ended half a second before now, on the Ear's clock.
        #expect(abs(seconds(from: voiceEnded, to: now) - 0.5) < 0.002)
        #expect(EarEvent.speechStarted.pipelineEvent(captureBase: 0, audioNow: 0) == .speechStarted)
        #expect(EarEvent.speaker(.me, final: true).pipelineEvent(captureBase: 0, audioNow: 0) == .speaker(.me, final: true))
        #expect(EarEvent.voiceEnded("open Safari").pipelineEvent(captureBase: 0, audioNow: 0) == .voiceEnded("open Safari"))
        #expect(EarEvent.level(0.3).pipelineEvent(captureBase: 0, audioNow: 0) == nil)
        // Each start and end of voice, also inside an utterance: the quiet a stop is committed on
        // (X2), and what the session waits for. Never the audio.
        #expect(EarEvent.voice(false).pipelineEvent(captureBase: 0, audioNow: 0) == .voiceActivity(false))
        #expect(EarEvent.voice(true).pipelineEvent(captureBase: 0, audioNow: 0) == .voiceActivity(true))
        #expect(EarEvent.voiceAudio(Data(count: 4), seconds: 0.1, voiced: true).pipelineEvent(captureBase: 0, audioNow: 0) == nil)
    }
}
