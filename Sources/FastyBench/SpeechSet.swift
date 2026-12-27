@preconcurrency import AVFoundation
import CryptoKit
import FastyCore
import FastyEar
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

/// `speech-set record|run|list` (realtime plan W2): the labelled real-speech set and its runner.
/// Recordings stay in the set folder on this Mac; nothing here prints what was said.
enum SpeechSetCommand {
    static let usage = """
    fasty-bench speech-set — the labelled real-speech set (docs/SPEECH_SET.md)

      speech-set record --label NAME [--seconds S] [--from FILE] [--set DIR] [--force]
            record S seconds (default 6) from the microphone after a countdown, or take FILE
            instead (public-domain audio, a consenting speaker's file), as 16 kHz WAV; then
            answer the label questions. Writes NAME.wav and NAME.json into the set.
      speech-set enrol [--seconds S] [--from FILE] [--set DIR]
            add a clip of the owner's voice to the set's enrolment folder; with clips there,
            runs use them for the voice check instead of the Keychain profile.
      speech-set run [--set DIR] [--cloud] [--only NAME] [--json]
            play every labelled file through the real Ear at real speed, the real voice
            check and the real listening pipeline, against a session that only records,
            and score each against its labels. Rules-only Gate unless --cloud (answers are
            cached by a hash of the Gate's input, so reruns are free).
      speech-set list [--set DIR]
            the labelled files and what is missing.
      speech-set stability [--set DIR] [--only NAME] [--say [--voices A,B]] [--times] [--json]
            experiment E4: the files (or, with --say, a built-in list spoken by `say`, no
            microphone needed) through the real Ear only; partial cadence, how often and how
            late shown words change, finalized-word lag, repair timing, the voice check's first
            answer. Counts and times only.

    The set folder defaults to ~/Library/Application Support/Fasty/SpeechSet.
    """

    static func command(_ args: [String]) async throws -> Int32 {
        guard let sub = args.first else {
            print(usage)
            return 2
        }
        let rest = Array(args.dropFirst())
        let dir = option(rest, "--set").map { URL(fileURLWithPath: $0) } ?? defaultDirectory
        switch sub {
        case "record": return try await record(rest, dir: dir)
        case "enrol": return try await enrol(rest, dir: dir)
        case "run": return try await run(rest, dir: dir)
        case "list": return try list(dir: dir)
        case "stability": return try await PartialStabilityCommand.run(rest, dir: dir)
        default:
            print(usage)
            return 2
        }
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Fasty/SpeechSet", isDirectory: true)
    }

    static func enrolmentDirectory(_ dir: URL) -> URL { dir.appendingPathComponent("enrolment", isDirectory: true) }

    // MARK: Recording

    static func record(_ args: [String], dir: URL) async throws -> Int32 {
        guard let name = option(args, "--label"), !name.isEmpty, !name.contains("/") else {
            throw BenchError.usage("speech-set record --label NAME [--seconds S] [--from FILE] [--set DIR]")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wav = dir.appendingPathComponent("\(name).wav")
        let json = dir.appendingPathComponent("\(name).json")
        if !flag(args, "--force"), FileManager.default.fileExists(atPath: wav.path) || FileManager.default.fileExists(atPath: json.path) {
            throw BenchError.failed("\(name) is already in the set; pass --force to replace it")
        }
        let samples = try await capture(args)
        try AudioWAV.write(samples, to: wav)
        print(String(format: "Saved %.1f s to %@", Double(samples.count) / 16000, wav.lastPathComponent))
        print("\nLabel it (Return takes the default in brackets):")
        var answers: [String: String] = [:]
        for q in SpeechSetLabel.questions {
            print("  \(q.prompt): ", terminator: "")
            fflush(stdout)
            answers[q.key] = readLine() ?? ""
        }
        let date = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let label: SpeechSetLabel
        do {
            label = try SpeechSetLabel.parse(name: name, answers: answers, date: date)
        } catch {
            try? FileManager.default.removeItem(at: wav)
            throw BenchError.failed("label not saved (\(error)); the recording was removed, record it again")
        }
        try SpeechSetStore.save(label, to: json)
        print("Saved \(json.lastPathComponent)")
        return 0
    }

    static func enrol(_ args: [String], dir: URL) async throws -> Int32 {
        let enrolDir = enrolmentDirectory(dir)
        try FileManager.default.createDirectory(at: enrolDir, withIntermediateDirectories: true)
        let samples = try await capture(args, defaultSeconds: 8)
        let n = ((try? FileManager.default.contentsOfDirectory(atPath: enrolDir.path)) ?? []).filter { $0.hasSuffix(".wav") }.count
        let url = enrolDir.appendingPathComponent(String(format: "owner-%02d.wav", n + 1))
        try AudioWAV.write(samples, to: url)
        print(String(format: "Saved %.1f s of your voice to enrolment/%@ (three clips of about 6 s each are enough)", Double(samples.count) / 16000,
                     url.lastPathComponent))
        return 0
    }

    /// 16 kHz mono samples from `--from FILE`, or from the microphone after a countdown.
    static func capture(_ args: [String], defaultSeconds: Double = 6) async throws -> [Float] {
        if let from = option(args, "--from") {
            let samples = try AudioFileReader.samples16k(URL(fileURLWithPath: from))
            guard !samples.isEmpty else { throw BenchError.failed("\(from): no audio") }
            return samples
        }
        let seconds = Double(option(args, "--seconds") ?? "") ?? defaultSeconds
        guard Permissions.state(.microphone) == .granted else {
            throw BenchError.failed("this terminal has no Microphone permission (System Settings > Privacy & Security > Microphone)")
        }
        for n in [3, 2, 1] {
            print("  \(n)…")
            try await Task.sleep(for: .seconds(1))
        }
        print(String(format: "  Speak now (%.0f s)", seconds))
        let samples = try await MicRecorder.record(seconds: seconds)
        print("  Done.")
        return samples
    }

    static func list(dir: URL) throws -> Int32 {
        let entries = try SpeechSetStore.entries(in: dir)
        print("Speech set: \(dir.path)")
        print("\(entries.count) labelled recording(s); enrolment clips: \(SpeechSetStore.enrolmentClips(in: dir).count)")
        var byConsent: [String: Int] = [:]
        var byVoice: [String: Int] = [:]
        for e in entries {
            byConsent[e.label.consent.kind.rawValue, default: 0] += 1
            byVoice[e.label.voice, default: 0] += 1
            let problems = e.label.problems()
            print("  \(e.label.name.padding(toLength: 24, withPad: " ", startingAt: 0)) \(e.label.voice) \(e.label.speaker.rawValue) \(e.label.mode.rawValue) → \(e.label.expectedGate)"
                  + (problems.isEmpty ? "" : "  ✗ " + problems.joined(separator: "; ")))
        }
        print("By consent: " + byConsent.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        print("By voice: " + byVoice.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        let others = entries.filter { $0.label.speaker != .me && $0.label.consent.kind != .synthetic }.count
        print("P0 needs ≥ 50 recordings, ≥ 10 of other consenting voices or public-domain media: \(entries.count)/50, \(others)/10")
        return 0
    }

    // MARK: Running

    static func run(_ args: [String], dir: URL) async throws -> Int32 {
        let entries = try checkedEntries(args, dir: dir)
        let cascade = try Cascade(args, dir: dir)
        var results: [SpeechSetResult] = []
        var files: [JSONValue] = []
        for e in entries {
            let run = try await cascade.play(e)
            let score = SpeechSetResult.score(e.label, run.recording, speaker: run.speaker)
            results.append(score)
            print("\n▶ \(e.label.name) (\(e.label.voice), \(e.label.speaker.rawValue), \(e.label.mode.rawValue))")
            for ev in run.recording.events { print("  " + SpeechRun.describe(ev)) }
            print("  → " + SpeechRun.summary(score))
            files.append(SpeechRun.json(score, run.recording))
        }
        try cascade.cache?.save()
        let report = SpeechSetReport(results: results)
        print("\n" + report.render())
        if flag(args, "--json") {
            try Results.write("speech-set", ["set": .string(dir.lastPathComponent), "files": .array(files),
                                             "violations": .number(Double(report.totals.violations))])
        }
        return report.passes ? 0 : 1
    }

    /// The set's labelled recordings (`--only NAME` for one), refusing labels with problems.
    static func checkedEntries(_ args: [String], dir: URL) throws -> [SpeechSetEntry] {
        var entries = try SpeechSetStore.entries(in: dir)
        if let only = option(args, "--only") { entries = entries.filter { $0.label.name == only } }
        guard !entries.isEmpty else { throw BenchError.failed("no labelled recordings in \(dir.path) (speech-set record)") }
        let bad = entries.filter { !$0.label.problems().isEmpty }
        if !bad.isEmpty {
            for b in bad { print("✗ \(b.label.name): " + b.label.problems().joined(separator: "; ")) }
            throw BenchError.failed("fix or remove the labels above first")
        }
        return entries
    }
}

/// The cascaded pipeline as `speech-set run` sets it up: the voice check and the Gate.
struct Cascade {
    let checker: SpeakerChecker
    var cache: GateAnswerCache?
    var classifier: (any GateClassifier)?

    init(_ args: [String], dir: URL) throws {
        // The voice check: the set's enrolment clips, else the owner's profile from the Keychain.
        let clips = SpeechSetStore.enrolmentClips(in: dir)
        if clips.isEmpty {
            checker = SpeakerChecker()
            print(checker.hasProfile ? "Voice check: your voice profile" : "Voice check: no profile (hands-free speech counts as unknown)")
        } else {
            checker = SpeakerChecker(store: VoiceProfileStore(storage: MemoryProfileStorage()))
            try checker.enrol(samples: clips.map { try AudioFileReader.samples16k($0) }, micKind: "built-in")
            print("Voice check: enrolled from \(clips.count) clip(s) in the set")
        }
        if flag(args, "--cloud") {
            guard let (key, _) = APIKeyStore.load() else { throw BenchError.failed("--cloud needs an API key (OPENAI_API_KEY or the Keychain)") }
            let c = GateAnswerCache(url: dir.appendingPathComponent(".gate-cache.json"))
            cache = c
            classifier = CachedGateClassifier(inner: CloudGateClassifier(link: ResponsesLink(apiKey: key)), cache: c)
        }
    }

    func play(_ e: SpeechSetEntry) async throws -> SpeechRun.Outcome {
        try await SpeechRun.play(e, checker: checker, classifier: classifier)
    }
}

// MARK: - One recording through the real Ear

enum SpeechRun {
    struct Outcome {
        var recording: RecordingSession
        var speaker: SpeakerObservation
    }

    /// What the runner's loop takes, in order: Ear events, clock ticks for timers, the talk key.
    enum Input: Sendable {
        case ear(EarEvent)
        case tick
        case key(down: Bool)
    }

    /// Plays one file at real speed through a fresh Ear with the voice check, into a fresh
    /// pipeline (hands-free or push-to-talk as labelled), then lets pending timers run out.
    static func play(_ e: SpeechSetEntry, checker: SpeakerChecker, classifier: (any GateClassifier)?) async throws -> Outcome {
        let pushToTalk = e.label.mode == .pushToTalk
        var driver = PipelineDriver(classifier: classifier, handsFree: !pushToTalk)
        driver.tracksVoices = true
        // Pages heard hands-free wait when this Mac has two or more browsers (W6), as in the app.
        driver.recorder = RecordingSession()
        driver.context.hasVoiceProfile = checker.hasProfile
        driver.context.speechInTraces = false
        driver.context.micRunning = true
        // A stop needs something to stop: the label says whether a task was running.
        driver.session.taskRunning = e.label.whileBusy ?? e.label.stop
        let ear = Ear()
        ear.speakerChecker = checker
        let length = AudioLength.seconds(e.audio)
        let (inputs, feed) = AsyncStream.makeStream(of: Input.self)
        if pushToTalk { feed.yield(.key(down: true)) }
        let stream = try await ear.start(.file(e.audio, speed: 1))
        let forward = Task {
            for await ev in stream { feed.yield(.ear(ev)) }
        }
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                feed.yield(.tick)
            }
        }
        let ending = Task {
            // Hold-to-talk: let go 0.8 s after the audio ends, as people do after the last word
            // (the recogniser's last words come up to a second after the audio).
            try? await Task.sleep(for: .seconds(length + 0.8))
            if pushToTalk { feed.yield(.key(down: false)) }
            // Long enough for the last utterance to end and the Gate to answer.
            try? await Task.sleep(for: .seconds(3))
            feed.finish()
        }
        var speaker = SpeakerObservation()
        var speechStartedAt: MonoInstant?
        for await input in inputs {
            driver.setClock(.now)
            driver.context.audioNow = ear.audioNow
            let out: [PipelineAction]
            switch input {
            case .ear(let ev):
                switch ev {
                case .speechStarted:
                    if speechStartedAt == nil { speechStartedAt = .now }
                case .speaker(let reading, let final):
                    let m = reading.match
                    if speaker.first == nil, let s = speechStartedAt {
                        speaker.first = m
                        speaker.firstMs = (seconds(from: s, to: .now) * 1000).rounded()
                    }
                    if final { speaker.final = m }
                default: break
                }
                guard let p = ev.pipelineEvent(captureBase: 0, audioNow: ear.audioNow) else { continue }
                out = await driver.send(p)
            case .tick:
                out = await driver.fireDue()
            case .key(let down):
                out = await driver.send(down ? .keyDown : .keyUp)
                // Hold-to-talk begins its press on key down.
            }
            if out.contains(.flushEar) { ear.flush() }
        }
        ticker.cancel()
        forward.cancel()
        ending.cancel()
        await ear.stop()
        // Timers still pending (a held sentence) run out on the clock.
        await driver.settle(within: 15)
        let rec = driver.recorder ?? RecordingSession()
        return Outcome(recording: rec, speaker: speaker)
    }

    /// One recorded event as a line: what and when, never words.
    static func describe(_ e: RecordingSession.Event) -> String {
        var s = String(format: "%6.2f s  %@", e.audioTime, e.kind.rawValue)
        switch e.kind {
        case .routed: s += " " + e.detail
        default: break
        }
        if let ms = e.ms { s += String(format: " (%.0f ms)", ms) }
        if let t = e.turn { s += " turn \(t.value)" }
        return s
    }

    static func summary(_ r: SpeechSetResult) -> String {
        var parts = ["started while speaking \(r.started) (taken back \(r.withdrawn))",
                     "Gate \(r.gateKind ?? "none")\(r.gateRight ? " ✓" : " ✗")"]
        if let m = r.stopCommitMs { parts.append(String(format: "stop %.0f ms", m)) }
        if let m = r.stopSoftMs { parts.append(String(format: "frozen %.0f ms after the word", m)) }
        if r.stopMissed { parts.append("stop missed") }
        if r.wrongStop { parts.append("WRONG STOP") }
        if let ok = r.speakerRight { parts.append("voice \(r.speaker.final?.rawValue ?? "-")\(ok ? " ✓" : " ✗")") }
        if let ms = r.speaker.firstMs { parts.append(String(format: "first voice answer %.0f ms", ms)) }
        if !r.violations.isEmpty { parts.append("HARD ZERO: " + r.violations.joined(separator: "; ")) }
        return parts.joined(separator: " · ")
    }

    static func json(_ r: SpeechSetResult, _ rec: RecordingSession) -> JSONValue {
        [
            "name": .string(r.name), "voice": .string(r.voice), "started": .number(Double(r.started)), "withdrawn": .number(Double(r.withdrawn)),
            "violations": .array(r.violations.map(JSONValue.string)), "gateKind": r.gateKind.map(JSONValue.string) ?? .null,
            "gateRight": .bool(r.gateRight), "stopCommitMs": r.stopCommitMs.map(JSONValue.number) ?? .null,
            "stopSoftMs": r.stopSoftMs.map(JSONValue.number) ?? .null, "wrongStop": .bool(r.wrongStop),
            "speakerFirst": r.speaker.first.map { .string($0.rawValue) } ?? .null,
            "speakerFirstMs": r.speaker.firstMs.map(JSONValue.number) ?? .null,
            "speakerFinal": r.speaker.final.map { .string($0.rawValue) } ?? .null,
            "events": .array(rec.events.map { e in
                ["kind": .string(e.kind.rawValue), "audioTime": .number(Stats.round3(e.audioTime)),
                 "ms": e.ms.map(JSONValue.number) ?? .null, "turn": e.turn.map { .number(Double($0.value)) } ?? .null]
            }),
        ]
    }
}

// MARK: - Files

struct SpeechSetEntry {
    var label: SpeechSetLabel
    var audio: URL
}

enum SpeechSetStore {
    static func entries(in dir: URL) throws -> [SpeechSetEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return try names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted().compactMap { name in
            let json = dir.appendingPathComponent(name)
            let base = (name as NSString).deletingPathExtension
            guard let audio = ["wav", "aiff", "m4a", "caf"].map({ dir.appendingPathComponent("\(base).\($0)") })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                print("  (\(name) has no audio next to it; skipped)")
                return nil
            }
            let label = try JSONDecoder().decode(SpeechSetLabel.self, from: Data(contentsOf: json))
            return SpeechSetEntry(label: label, audio: audio)
        }
    }

    static func enrolmentClips(in dir: URL) -> [URL] {
        let d = SpeechSetCommand.enrolmentDirectory(dir)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
        return names.filter { ["wav", "aiff", "m4a", "caf"].contains(($0 as NSString).pathExtension.lowercased()) }.sorted().map { d.appendingPathComponent($0) }
    }

    static func save(_ label: SpeechSetLabel, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(label).write(to: url, options: .atomic)
    }
}

enum AudioWAV {
    /// 16 kHz mono 16-bit WAV.
    static func write(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1))) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress { buf.floatChannelData![0].update(from: base, count: samples.count) }
        }
        try file.write(from: buf)
    }
}

/// The microphone, converted to 16 kHz mono as it comes.
enum MicRecorder {
    static func record(seconds: Double) async throws -> [Float] {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw BenchError.failed("can't convert the microphone's audio") }
        let collected = SampleBox()
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / inFormat.sampleRate + 64)
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            nonisolated(unsafe) var given = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return buffer
            }
            if let ch = out.floatChannelData { collected.append(Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))) }
        }
        try engine.start()
        try await Task.sleep(for: .seconds(seconds))
        input.removeTap(onBus: 0)
        engine.stop()
        return collected.value
    }

    final class SampleBox: @unchecked Sendable {
        private var samples: [Float] = []
        private let lock = NSLock()
        func append(_ s: [Float]) { lock.withLock { samples += s } }
        var value: [Float] { lock.withLock { samples } }
    }
}

// MARK: - The cloud Gate, cached

/// Gate answers by a hash of the Gate's input (never the words themselves), kept in the set
/// folder so reruns with `--cloud` make no calls for speech already answered.
final class GateAnswerCache: @unchecked Sendable {
    private var answers: [String: [String: String]] = [:]
    private let lock = NSLock()
    private let url: URL

    init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url), let a = try? JSONDecoder().decode([String: [String: String]].self, from: d) { answers = a }
    }

    static func key(_ i: GateModelInput) -> String {
        let parts = [i.utterance, i.dialogue, i.tasks.joined(separator: "\u{1}"), i.openQuestion ?? "",
                     i.frontApp ?? "", i.windowTitle ?? "", "\(i.engaged)", "\(i.conversation)", "\(i.voiceUnsure)"]
        return SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func answer(_ i: GateModelInput) -> ForFasty? {
        lock.withLock { answers[Self.key(i)]?["forFasty"].flatMap(ForFasty.init) }
    }

    func store(_ i: GateModelInput, _ o: ForFasty) {
        lock.withLock { answers[Self.key(i)] = ["forFasty": o.rawValue] }
    }

    func save() throws {
        let data = try lock.withLock { try JSONEncoder().encode(answers) }
        try data.write(to: url, options: .atomic)
    }
}

struct CachedGateClassifier: GateClassifier {
    let inner: any GateClassifier
    let cache: GateAnswerCache

    func classify(_ input: GateModelInput) async -> ForFasty? {
        if let a = cache.answer(input) { return a }
        guard let o = await inner.classify(input) else { return nil }
        cache.store(input, o)
        return o
    }

    /// The whole answer is the model's own each time: only "for Fasty" is kept between runs.
    func judge(_ input: GateModelInput) async -> GateAnswer? {
        guard let a = await inner.judge(input) else { return nil }
        cache.store(input, a.forFasty)
        return a
    }
}
