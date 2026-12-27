import FastyCore
@testable import FastyEar
import Foundation
import Testing

/// The Ear's utterance audio for the judge and the speaker check, from a `say` file (never the mic).
@Suite("Ear voice audio", .serialized)
struct EarVoiceAudioTests {
    @Test func upsamplerMakesThreeSamplesForTwoAcrossPieces() {
        var u = Upsampler16to24()
        var total = 0
        var out: [Float] = []
        for n in [160, 161, 1, 999, 1600] {
            let x = (0..<n).map { _ in Float(0.5) }
            let y = u.process(x)
            out += y
            total += n
        }
        #expect(abs(out.count - total * 3 / 2) <= 1)
        // A constant stays constant (after the first sample, which ramps from silence).
        #expect(out.dropFirst(2).allSatisfy { abs($0 - 0.5) < 1e-6 })
        // A ramp stays a ramp.
        var r = Upsampler16to24()
        let ramp = r.process((0..<100).map { Float($0) })
        for i in 3..<ramp.count { #expect(abs((ramp[i] - ramp[i - 1]) - 2.0 / 3) < 1e-4) }
    }

    @Test func pcm16IsLittleEndianAndClamped() {
        let d = UtteranceAudio.pcm16([0, 1, -1, 2, 0.5])
        #expect(d.count == 10)
        let v = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map { Int16(littleEndian: $0) } }
        #expect(v == [0, 32767, -32767, 32767, 16383])
    }

    @Test func rollingBufferKeepsTheLastSecond() {
        var r = RollingSamples(capacity: 16000)
        for i in 0..<50 { r.append([Float](repeating: Float(i), count: 1000)) }
        #expect(r.end == 50000)
        #expect(r.start <= 50000 - 16000)
        #expect(r.since(49500).count == 500)
        #expect(r.since(0).count == r.end - r.start)
    }

    @Test(.enabled(if: SynthVoice.available("Samantha")), .enabled("macOS has no speech model for English installed", { await SpeechModel.installed() }))
    func utteranceAudioHasPreRollAndTheSpeakerComesFirst() async throws {
        let url = try SynthVoice.file("Samantha", "[[slnc 1200]] Please open the notes app and start a new list for the weekend.")
        defer { try? FileManager.default.removeItem(at: url) }
        let checker = SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: VoiceProfileStore(storage: MemoryProfileStorage()))
        try checker.enrol(samples: VoiceEnrolment.pieces(SynthVoice.samples("Samantha", VoiceEnrolment.passage)), micKind: "other")
        try checker.enrol(samples: VoiceEnrolment.pieces(SynthVoice.samples("Samantha", VoiceEnrolment.passage)), micKind: "built-in")

        let ear = Ear(locale: Locale(identifier: "en-US"))
        ear.speakerChecker = checker
        let stream = try await ear.start(.file(url, speed: 1.5))
        let collect = Task { () -> [EarEvent] in
            var got: [EarEvent] = []
            for await e in stream {
                if case .level = e { continue }
                got.append(e)
            }
            return got
        }
        let length = try AudioFileReader.samples16k(url).count
        try await Task.sleep(for: .seconds(Double(length) / 16000 / 1.5 + 4))
        await ear.stop()
        let events = await collect.value

        let start = try #require(events.firstIndex(of: .speechStarted))
        let end = try #require(events.firstIndex { if case .utterance = $0 { true } else { false } })
        guard case .utterance(let u) = events[end] else { return }
        // The final voice reading comes just before the utterance, after the ones made while it
        // was said: each on more voice than the last, each with its similarity.
        guard case .speaker(let last, final: true) = events[end - 1] else {
            Issue.record("no final voice reading before the utterance")
            return
        }
        #expect(last.match == .me && last.score != nil && last.voiceSeconds > 1)
        let during = events[start..<end].compactMap { e -> SpeakerReading? in
            if case .speaker(let r, final: false) = e { return r }
            return nil
        }
        #expect(during.contains { $0.match == .me })
        #expect(during.allSatisfy { $0.voiceSeconds >= 1 }, "no reading before a second of voice")
        #expect(zip(during, during.dropFirst()).allSatisfy { $0.voiceSeconds < $1.voiceSeconds }, "each reading has more voice than the one before")
        // Audio pieces: PCM16 at 24 kHz, byte counts matching their seconds, ~100 ms each.
        var seconds = 0.0
        var bytes = 0
        var pieces = 0
        var voiced = 0
        for e in events[start..<end] {
            if case .voiceAudio(let d, let s, let v) = e {
                #expect(d.count % 2 == 0)
                #expect(abs(Double(d.count) / 2 / 24000 - s) < 1e-9)
                #expect(d.count <= 4800)
                seconds += s
                bytes += d.count
                pieces += 1
                if v { voiced += 1 }
            }
        }
        #expect(!events[..<start].contains { if case .voiceAudio = $0 { true } else { false } }, "no audio before speech")
        #expect(pieces > 10 && voiced > 5)
        #expect(abs(Double(bytes) / 48000 - seconds) < 1e-6)
        // The 16 kHz copy for enrolment and adaptation: the same audio up to the end of the voice
        // (the pieces also carry the pause that ended the utterance).
        let kept = ear.lastUtteranceSamples()
        let keptSeconds = Double(kept.count) / 16000
        print("EARAUDIO pieces \(pieces) seconds \(seconds) kept \(keptSeconds) silenceBefore \(ear.silenceBeforeSpeech)")
        #expect(keptSeconds <= seconds + 0.01 && keptSeconds > seconds - 1.5)
        // Pre-roll: the audio starts in the silence before the voice (about 300 ms of it).
        func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))).squareRoot() }
        let lead = kept.prefix(16000 * 2 / 10)
        let voice = kept.dropFirst(16000 * 4 / 10).prefix(16000)
        #expect(lead.count == 3200)
        #expect(rms(lead) < 0.003, "the first 200 ms are the silence before speech")
        #expect(rms(voice) > 0.02)
        #expect(ear.silenceBeforeSpeech > 0.9, "1.2 s of silence before the speech")
        #expect(["built-in", "headset", "usb", "other"].contains(ear.micKind))
    }

    @Test(.enabled(if: SynthVoice.available("Samantha")), .enabled("macOS has no speech model for English installed", { await SpeechModel.installed() }))
    func withoutACheckerTheSpeakerIsUnknown() async throws {
        let url = try SynthVoice.file("Samantha", "[[slnc 600]] Open Safari.")
        defer { try? FileManager.default.removeItem(at: url) }
        let ear = Ear(locale: Locale(identifier: "en-US"))
        let stream = try await ear.start(.file(url, speed: 2))
        let collect = Task { () -> [EarEvent] in
            var got: [EarEvent] = []
            for await e in stream { if case .level = e { continue }; got.append(e) }
            return got
        }
        try await Task.sleep(for: .seconds(4))
        await ear.stop()
        let events = await collect.value
        let end = try #require(events.firstIndex { if case .utterance = $0 { true } else { false } })
        guard case .speaker(let reading, final: true) = events[end - 1] else {
            Issue.record("no final voice reading before the utterance")
            return
        }
        #expect(reading.match == .unknown && reading.score == nil)
    }
}
