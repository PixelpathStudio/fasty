import Foundation
import Testing
@testable import FastyCore

/// A real room is never silent: the detector must end speech in room noise, and must not take
/// the noise itself for a voice that never stops.
@Suite("Voice detector in a real room")
struct VoiceDetectorRoomTests {
    /// Noise at about `db` dBFS, deterministic.
    func noise(_ seconds: Double, db: Double, seed: UInt64 = 7) -> [Float] {
        var g = seed
        let amp = Float(pow(10, db / 20) * 1.7)
        return (0..<Int(seconds * 16000)).map { _ in
            g = g &* 6364136223846793005 &+ 1442695040888963407
            return (Float(g >> 40) / Float(1 << 24) * 2 - 1) * amp
        }
    }

    /// A voice-like tone (220 Hz with a slow wobble) over the room noise.
    func voice(_ seconds: Double, db: Double, room: Double) -> [Float] {
        let n = noise(seconds, db: room, seed: 11)
        let amp = Float(pow(10, db / 20) * 1.4)
        return n.enumerated().map { i, x in x + amp * sin(2 * .pi * 220 * Float(i) / 16000) * (0.7 + 0.3 * sin(2 * .pi * 4 * Float(i) / 16000)) }
    }

    func events(_ samples: [Float]) -> [VoiceActivityDetector.Event] {
        var vad = VoiceActivityDetector()
        var out: [VoiceActivityDetector.Event] = []
        var i = 0
        while i < samples.count {
            out += vad.feed(Array(samples[i..<min(samples.count, i + 1600)]))
            i += 1600
        }
        return out
    }

    @Test func silenceAtTheStartDoesNotMakeTheRoomAVoice() {
        // The microphone opens with digital silence, then the room: 20 s of noise, nobody speaking.
        let e = events([Float](repeating: 0, count: 8000) + noise(20, db: -45))
        #expect(e.isEmpty, "\(e)")
    }

    @Test func speechEndsInARoomWithNoise() {
        let e = events([Float](repeating: 0, count: 4800) + noise(2, db: -45) + voice(2, db: -18, room: -45) + noise(3, db: -45))
        #expect(e.count == 2, "\(e)")
        guard e.count == 2, case .speechStarted(let s) = e[0], case .speechEnded(let end) = e[1] else { return }
        #expect(abs(s - 2.3) < 0.2)
        #expect(abs(end - 4.3) < 0.25)
    }

    @Test func aRoomThatGetsLouderIsLetGoWithinSeconds() {
        // A fan starts: 15 dB more noise. It may look like voice at first, never for long.
        let e = events(noise(3, db: -55) + noise(20, db: -40, seed: 3))
        let ends = e.compactMap { if case .speechEnded(let t) = $0 { return t } else { return nil } }
        let starts = e.compactMap { if case .speechStarted(let t) = $0 { return t } else { return nil } }
        #expect(starts.count == ends.count, "still 'speaking' at the end: \(e)")
        #expect((ends.last ?? 0) < 12)
    }

    @Test func longSpeechIsKeptWhole() {
        let e = events(noise(2, db: -45) + voice(12, db: -18, room: -45) + noise(2, db: -45))
        #expect(e.count == 2, "\(e)")
    }
}
