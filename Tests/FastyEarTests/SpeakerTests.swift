import FastyCore
@testable import FastyEar
import Foundation
import Synchronization
import Testing

/// Synthetic voices made with `say` into temp files (never the microphone). Skipped when a voice
/// is not installed.
enum SynthVoiceError: Error { case timedOut(String) }

enum SynthVoice {
    private static let working = Mutex<[String: Bool]>([:])

    /// Installed and able to speak: a voice that hangs (Fred did on 21 Dec) counts as missing.
    static func available(_ voice: String) -> Bool {
        if let known = working.withLock({ $0[voice] }) { return known }
        let ok = listed(voice) && ((try? file(voice, "test")).map { url in
            defer { try? FileManager.default.removeItem(at: url) }
            return FileManager.default.fileExists(atPath: url.path)
        } ?? false)
        working.withLock { $0[voice] = ok }
        return ok
    }

    private static func listed(_ voice: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", "?"]
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").contains { $0.hasPrefix(voice + " ") }
    }

    /// One `say` at a time across the whole test run: the speech service hangs now and then when
    /// several suites synthesise at once (21 Dec: Samantha, which works alone).
    private static let oneAtATime = Mutex(())

    static func file(_ voice: String, _ text: String, rate: Int? = nil) throws -> URL {
        try oneAtATime.withLock { _ in
            do {
                return try synthesise(voice, text, rate: rate, within: 20)
            } catch SynthVoiceError.timedOut {
                // A hang is the service, not the voice: one more try before giving up.
                return try synthesise(voice, text, rate: rate, within: 20)
            }
        }
    }

    private static func synthesise(_ voice: String, _ text: String, rate: Int?, within seconds: TimeInterval) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spk-\(UUID()).aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice] + (rate.map { ["-r", String($0)] } ?? []) + ["-o", url.path, text]
        try p.run()
        // Some system voices hang on this Mac (Fred did on 21 Dec): give up, so one bad voice
        // can't hold the whole test run.
        let deadline = Date().addingTimeInterval(seconds)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning {
            p.terminate()
            p.waitUntilExit()
            try? FileManager.default.removeItem(at: url)
            throw SynthVoiceError.timedOut(voice)
        }
        return url
    }

    static func samples(_ voice: String, _ text: String) throws -> [Float] {
        let url = try file(voice, text)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AudioFileReader.samples16k(url)
    }

    static let lines = [
        "Could you open my notes and make a new list for the weekend trip.",
        "I think the meeting moved to Friday, but let me check the calendar first.",
        "Send the updated report to the design team before lunch, please.",
        "The weather looks lovely today, maybe we should walk to the park later.",
        "Turn the volume down a little and play something calm in the background.",
    ]
}

@Suite("Speaker check", .serialized)
struct SpeakerTests {
    static let me = "Samantha"
    static let others = ["Daniel", "Rishi", "Karen", "Fred", "Moira", "Tessa"]

    @Test func embedderIsDeterministicAndRejectsShortAudio() {
        // A synthetic voiced signal: harmonics with a slow pitch wobble and noise.
        var rng = SystemRandomNumberGenerator()
        let n = 16000 * 2
        let x: [Float] = (0..<n).map { i in
            let t = Float(i) / 16000
            let f0 = 140 + 15 * sin(2 * Float.pi * 3 * t)
            var s: Float = 0
            for h in 1...8 { s += sin(2 * Float.pi * f0 * Float(h) * t) / Float(h) }
            return 0.1 * s + Float.random(in: -0.002...0.002, using: &rng)
        }
        let e = SpectralSpeakerEmbedder()
        let a = e.embed(x), b = e.embed(x)
        #expect(a != nil)
        #expect(a == b)
        #expect(a.map { abs(SpeakerEmbedders.norm($0) - 1) < 1e-4 } == true)
        #expect(e.embed(Array(x.prefix(16000 / 2))) == nil, "half a second is too little voice")
        #expect(e.embed([Float](repeating: 0, count: n)) == nil, "silence has no voice")
    }

    @Test func embedderIsFast() throws {
        let x: [Float] = (0..<(16000 * 10)).map { (i: Int) -> Float in
            let t = Double(i)
            return Float(sin(t * 0.05) * 0.2 + sin(t * 0.013) * 0.1)
        }
        let e = SpectralSpeakerEmbedder()
        _ = e.embed(x)
        let start = ContinuousClock.now
        let runs = 5
        for _ in 0..<runs { _ = e.embed(x) }
        let perSecond = (ContinuousClock.now - start) / (runs * 10)
        print("SPEAKER embedder time per second of audio: \(perSecond)")
        #expect(perSecond < .milliseconds(30))
    }

    /// Each voice enrolled on the set-up passage, then scored on five other lines:
    /// its own lines must score above every other voice's.
    @Test(.enabled(if: SynthVoice.available(me) && others.contains(where: SynthVoice.available)))
    func sameVoiceIsCloserThanOtherVoices() throws {
        let e = SpectralSpeakerEmbedder()
        let voices = ([Self.me] + Self.others).filter(SynthVoice.available)
        var centroid: [String: [Float]] = [:]
        var lines: [String: [[Float]]] = [:]
        for v in voices {
            let enrol = try VoiceEnrolment.pieces(SynthVoice.samples(v, VoiceEnrolment.passage)).map { try #require(e.embed($0)) }
            centroid[v] = SpeakerEmbedders.normalized((0..<enrol[0].count).map { i in enrol.reduce(0) { $0 + $1[i] } })
            lines[v] = try SynthVoice.lines.map { try #require(e.embed(SynthVoice.samples(v, $0))) }
        }
        for v in voices {
            let same = lines[v]!.map { SpeakerEmbedders.similarity($0, centroid[v]!) }
            let different = voices.filter { $0 != v }.flatMap { w in lines[w]!.map { SpeakerEmbedders.similarity($0, centroid[v]!) } }
            print("SPEAKER \(v): own lines min \(same.min()!) mean \(same.reduce(0, +) / Float(same.count)); other voices max \(different.max()!) mean \(different.reduce(0, +) / Float(different.count))")
            #expect(same.min()! > different.max()!, "\(v)")
        }
        // Pairs of single utterances, for the record.
        let mine = lines[Self.me]!
        var pairs: [Float] = []
        for i in 0..<mine.count { for j in (i + 1)..<mine.count { pairs.append(SpeakerEmbedders.similarity(mine[i], mine[j])) } }
        print("SPEAKER \(Self.me) utterance pairs: min \(pairs.min()!)")
    }

    /// The installed Core ML model, when there is one: each voice's own lines score above every
    /// other voice's, and the scores are printed to set its thresholds.
    @Test(.enabled(if: SynthVoice.available(me)))
    func installedModelSeparatesVoices() throws {
        let model = try #require(SpeakerEmbedders.modelURL, "Models/speaker.mlmodelc is missing")
        let e = try #require(CoreMLSpeakerEmbedder(url: model))
        let voices = ([Self.me] + Self.others).filter(SynthVoice.available)
        var centroid: [String: [Float]] = [:]
        var lines: [String: [[Float]]] = [:]
        for v in voices {
            let enrol = try VoiceEnrolment.pieces(SynthVoice.samples(v, VoiceEnrolment.passage)).map { try #require(e.embed($0)) }
            centroid[v] = SpeakerEmbedders.normalized((0..<enrol[0].count).map { i in enrol.reduce(0) { $0 + $1[i] } })
            lines[v] = try SynthVoice.lines.map { try #require(e.embed(SynthVoice.samples(v, $0))) }
        }
        var own: [Float] = [], other: [Float] = []
        for v in voices {
            let same = lines[v]!.map { SpeakerEmbedders.similarity($0, centroid[v]!) }
            let different = voices.filter { $0 != v }.flatMap { w in lines[w]!.map { SpeakerEmbedders.similarity($0, centroid[v]!) } }
            own += same; other += different
            print("SPEAKERML \(v): own min \(same.min()!) mean \(same.reduce(0, +) / Float(same.count)); others max \(different.max()!) mean \(different.reduce(0, +) / Float(different.count))")
            #expect(same.min()! > different.max()!, "\(v)")
        }
        print("SPEAKERML all: own min \(own.min()!), others max \(other.max()!)")
        #expect(own.min()! >= e.accept, "every own line is accepted")
        #expect(other.max()! < e.accept, "no other voice is taken for you")
        #expect(other.filter { $0 > e.reject }.count * 20 <= other.count, "nearly every other voice is someone else")
        // Repeating short speech fills the window.
        #expect(CoreMLSpeakerEmbedder.fill([1, 2, 3], to: 7) == [1, 2, 3, 1, 2, 3, 1])
        #expect(CoreMLSpeakerEmbedder.fill([1, 2, 3, 4, 5], to: 3) == [2, 3, 4])
    }

    @Test(.enabled(if: SynthVoice.available(me) && others.contains(where: SynthVoice.available)))
    func checkerClassifiesEnrolledAndOtherVoices() throws {
        let checker = SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: VoiceProfileStore(storage: MemoryProfileStorage()))
        #expect(checker.check(try SynthVoice.samples(Self.me, SynthVoice.lines[3]), micKind: "built-in") == .unknown)
        let readings = VoiceEnrolment.pieces(try SynthVoice.samples(Self.me, VoiceEnrolment.passage))
        let profile = try checker.enrol(samples: readings, micKind: "built-in")
        #expect(profile.count == readings.count && readings.count >= 3)
        var scores: [String] = []
        for line in SynthVoice.lines {
            let x = try SynthVoice.samples(Self.me, line)
            scores.append("me \(checker.score(x, micKind: "built-in")!)")
            #expect(checker.check(x, micKind: "built-in") == .me)
        }
        for o in Self.others where SynthVoice.available(o) {
            for line in SynthVoice.lines.prefix(2) {
                let x = try SynthVoice.samples(o, line)
                scores.append("\(o) \(checker.score(x, micKind: "built-in")!)")
                let match = checker.check(x, micKind: "built-in")
                // Another voice is never taken for yours; clearly different ones are "other".
                #expect(match != .me, "\(o)")
                if ["Daniel", "Rishi", "Fred"].contains(o) { #expect(match == .other, "\(o)") }
            }
        }
        print("SPEAKER scores after enrolment: \(scores.joined(separator: ", "))")
        // Short speech is unsure, whoever spoke.
        let short = try SynthVoice.samples(Self.me, "Yes.")
        #expect(checker.check(short, micKind: "built-in") == .unsure)
        // Another mic falls back to the profile you have.
        #expect(checker.check(try SynthVoice.samples(Self.me, SynthVoice.lines[0]), micKind: "headset") == .me)
    }

    @Test(.enabled(if: SynthVoice.available(me) && SynthVoice.available("Daniel")))
    func adaptationMovesTheProfileAndIgnoresOtherVoices() throws {
        let store = VoiceProfileStore(storage: MemoryProfileStorage())
        let checker = SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: store)
        try checker.enrol(samples: VoiceEnrolment.pieces(SynthVoice.samples(Self.me, VoiceEnrolment.passage)), micKind: "built-in")
        let before = try #require(store.load(micKind: "built-in"))
        #expect(checker.adapt(samples: try SynthVoice.samples(Self.me, SynthVoice.lines[1]), micKind: "built-in"))
        let after = try #require(store.load(micKind: "built-in"))
        #expect(after.count == before.count + 1)
        #expect(after.embedding != before.embedding)
        #expect(!checker.adapt(samples: try SynthVoice.samples("Daniel", SynthVoice.lines[1]), micKind: "built-in"), "another voice is not learnt")
        #expect(store.load(micKind: "built-in")?.count == after.count)
        // A new mic is seeded from the closest profile.
        #expect(checker.adapt(samples: try SynthVoice.samples(Self.me, SynthVoice.lines[2]), micKind: "headset"))
        #expect(store.kinds() == ["built-in", "headset"])
    }

    @Test func profileStoreRoundTrip() {
        let store = VoiceProfileStore(storage: MemoryProfileStorage())
        #expect(store.kinds().isEmpty)
        let p = VoiceProfile(embedding: [0.6, 0.8], count: 3, micKind: "usb", updatedAt: Date(timeIntervalSince1970: 1_000_000))
        #expect(store.save(p))
        #expect(store.load(micKind: "usb") == p)
        #expect(store.load(micKind: "built-in") == nil)
        #expect(store.kinds() == ["usb"])
        store.removeAll()
        #expect(store.load(micKind: "usb") == nil)
    }

    @Test func checkerThresholds() {
        let c = SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: VoiceProfileStore(storage: MemoryProfileStorage()),
                               acceptThreshold: 0.9, rejectThreshold: 0.7)
        #expect(c.classify(score: 0.95) == .me)
        #expect(c.classify(score: 0.9) == .me)
        #expect(c.classify(score: 0.8) == .unsure)
        #expect(c.classify(score: 0.7) == .other)
        #expect(c.classify(score: 0.1) == .other)
    }

    @Test func enrolmentNeedsVoice() throws {
        let en = VoiceEnrolment()
        en.startReading()
        en.feed([Float](repeating: 0, count: 16000 * 6))
        #expect(en.progress().heard == 0 && !en.progress().over)
        #expect(!en.stopReading())
        let checker = SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: VoiceProfileStore(storage: MemoryProfileStorage()))
        #expect(throws: SpeakerError.tooLittleVoice) { try en.finish(checker: checker, micKind: "built-in") }
    }

    /// One reading: it is over by itself once there is enough voice and then a pause, not at a
    /// pause before that, and its pieces hold the whole recording.
    @Test func oneReadingEndsByItself() {
        func voice(_ s: Double) -> [Float] { (0..<Int(16000 * s)).map { 0.2 * sin(Float($0) * 0.08) } }
        func quiet(_ s: Double) -> [Float] { [Float](repeating: 0, count: Int(16000 * s)) }
        let en = VoiceEnrolment()
        en.startReading()
        en.feed(voice(5) + quiet(2.5))
        #expect(!en.progress().over && abs(en.progress().heard - 0.5) < 0.05)
        en.feed(voice(7))
        #expect(!en.progress().over && en.progress().heard == 1, "still reading")
        en.feed(quiet(2))
        #expect(en.progress().over)
        #expect(en.stopReading())
        let all = voice(5) + quiet(2.5) + voice(7) + quiet(2)
        let pieces = VoiceEnrolment.pieces(all)
        #expect(pieces.count == 4 && pieces.flatMap { $0 } == all)
        #expect(pieces.allSatisfy { abs(LogMelFrontEnd.voiceSeconds($0) - 3) < 0.2 })
    }
}

@Suite("Profiles and models")
struct ProfileModelTests {
    struct OtherModel: SpeakerEmbedder {
        let id = "other-model"
        let accept: Float = 0.75
        let reject: Float = 0.55
        func embed(_ samples16k: [Float]) -> [Float]? { [1, 0, 0] }
    }

    @Test("A profile from another model is never compared: unknown, and voice setup again")
    func mismatchedProfileIsIgnored() throws {
        let storage = MemoryProfileStorage()
        let store = VoiceProfileStore(storage: storage)
        store.save(VoiceProfile(embedding: [Float](repeating: 0.1, count: 64), count: 3, micKind: "built-in"))
        let checker = SpeakerChecker(embedder: OtherModel(), store: store)
        #expect(!checker.hasProfile)
        #expect(checker.check([Float](repeating: 0.1, count: 16000 * 2), micKind: "built-in") == .unknown)
        // Thresholds come from the model.
        #expect(checker.acceptThreshold == 0.75 && checker.rejectThreshold == 0.55)
        // A profile it makes is tagged and used.
        try checker.enrol(samples: [[Float](repeating: 0.1, count: 16000 * 2)], micKind: "built-in")
        #expect(store.load(micKind: "built-in")?.embedder == "other-model")
        #expect(SpeakerChecker(embedder: OtherModel(), store: store).hasProfile)
    }

    @Test("Old profiles without a model id are the spectral model's")
    func oldProfilesAreSpectral() {
        let store = VoiceProfileStore(storage: MemoryProfileStorage())
        store.save(VoiceProfile(embedding: [Float](repeating: 0.1, count: 64), count: 3, micKind: "built-in"))
        #expect(SpeakerChecker(embedder: SpectralSpeakerEmbedder(), store: store).hasProfile)
    }
}
