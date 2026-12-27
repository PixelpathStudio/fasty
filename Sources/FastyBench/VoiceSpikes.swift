import FastyCore
import FastyEar
import Foundation

/// Phase 0 spikes S6 and S7 (docs/VOICE_PLAN.md section 13). Both read recordings you made; they
/// play nothing, record nothing and send nothing anywhere.
enum VoiceSpikes {
    // MARK: S6

    /// S6: does echo cancellation remove other apps' audio?
    ///
    /// How to record (60 s each, nobody speaking, a talk video or podcast playing through the
    /// speakers at your usual volume):
    /// - `raw`: the plain microphone, for example QuickTime Player > New Audio Recording.
    /// - `file`: the microphone with voice processing on, the way Fasty listens. Voice processing
    ///   only runs live on a real device, so it cannot be applied to a file here; record it with an
    ///   app that uses Apple's voice processing (a FaceTime audio call to yourself recorded with
    ///   the system's screen recording, or Fasty's own debug capture once it exists).
    ///
    /// For each file this reports what Fasty's voice detector would do: the fraction of time it
    /// hears "voice" and how many utterances would start. With working echo cancellation the
    /// processed file should be close to zero while the raw one is high. If both are high, the
    /// process tap reference (`SystemAudioTap` + `EnvelopeCorrelation`) is needed.
    static func s6(file: URL, raw: URL? = nil) throws -> Int32 {
        print("S6: voice detector on recordings made while other audio played (nobody speaking)")
        if let raw {
            try report(raw, label: "raw microphone")
        } else {
            print("  (no raw recording given: pass --raw FILE to compare)")
        }
        try report(file, label: raw == nil ? "recording" : "with voice processing")
        print("  Target: under 2% voice and no utterances per minute with voice processing on.")
        return 0
    }

    static func report(_ url: URL, label: String) throws {
        let samples = try AudioFileReader.samples16k(url)
        let seconds = Double(samples.count) / 16000
        guard seconds > 1 else {
            print("  \(label): too short (\(String(format: "%.1f", seconds)) s)")
            return
        }
        var vad = VoiceActivityDetector(sampleRate: 16000)
        var speaking = false
        var start = 0.0
        var voiced = 0.0
        var utterances = 0
        var levels: [Double] = []
        let piece = 320
        var i = 0
        while i + piece <= samples.count {
            for e in vad.feed(Array(samples[i..<(i + piece)])) {
                switch e {
                case .speechStarted(let t):
                    speaking = true
                    start = t
                case .speechEnded(let t):
                    if speaking {
                        voiced += t - start
                        // The segmenter needs some voice to open an utterance; count the ones a
                        // listener would act on.
                        if t - start >= 0.3 { utterances += 1 }
                    }
                    speaking = false
                }
            }
            levels.append(vad.level)
            i += piece
        }
        if speaking { voiced += vad.now - start; utterances += 1 }
        let meanLevel = levels.reduce(0, +) / Double(max(1, levels.count))
        print(String(format: "  %@: %.1f s, voice %.1f%% of the time, %d utterances (%.1f per minute), mean level %.2f",
                     label, seconds, voiced / seconds * 100, utterances, Double(utterances) / seconds * 60, meanLevel))
    }

    // MARK: S7

    /// S7: speaker check accuracy on your recordings (plan 5.3, target ≥ 95% accept, ≤ 2% false accept).
    ///
    /// Layout: `dir/me/*.wav` (your voice, one utterance per file; the first three in name order
    /// are the enrolment readings, about 6 s each) and `dir/others/*.wav` (other people, TV,
    /// podcasts). Any format AVAudioFile reads works (.wav, .aiff, .m4a, .caf). Uses the Core ML
    /// model if installed, else the built-in spectral embedder.
    static func s7(dir: URL) throws -> Int32 {
        let fm = FileManager.default
        func files(_ sub: String) -> [URL] {
            let d = dir.appendingPathComponent(sub)
            let names = (try? fm.contentsOfDirectory(atPath: d.path)) ?? []
            return names.filter { ["wav", "aiff", "aif", "m4a", "caf"].contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted().map { d.appendingPathComponent($0) }
        }
        let me = files("me"), others = files("others")
        guard me.count >= 4, !others.isEmpty else {
            print("S7 needs \(dir.path)/me with at least 4 recordings (3 to enrol) and \(dir.path)/others with at least 1.")
            return 2
        }
        let embedder = SpeakerEmbedders.best()
        print("S7: embedder \(type(of: embedder)), enrolling on \(me.prefix(3).map(\.lastPathComponent).joined(separator: ", "))")
        let checker = SpeakerChecker(embedder: embedder, store: VoiceProfileStore(storage: MemoryProfileStorage()))
        try checker.enrol(samples: me.prefix(3).map { try AudioFileReader.samples16k($0) }, micKind: "s7")

        func scores(_ urls: [URL]) throws -> (scores: [Float], tooShort: Int) {
            var out: [Float] = []
            var short = 0
            for u in urls {
                if let s = checker.score(try AudioFileReader.samples16k(u), micKind: "s7") { out.append(s) } else { short += 1 }
            }
            return (out, short)
        }
        let mine = try scores(Array(me.dropFirst(3)))
        let theirs = try scores(others)
        print("  your test files: \(mine.scores.count) scored, \(mine.tooShort) under 0.8 s of voice (unsure)")
        print("  other files: \(theirs.scores.count) scored, \(theirs.tooShort) under 0.8 s of voice (unsure)")
        func stats(_ v: [Float]) -> String {
            guard !v.isEmpty else { return "none" }
            let s = v.sorted()
            return String(format: "min %.3f, median %.3f, max %.3f", s.first!, s[s.count / 2], s.last!)
        }
        print("  scores, you: \(stats(mine.scores)); others: \(stats(theirs.scores))")
        print("  threshold  accept(you)  false accept(others)")
        var best: Float?
        for step in 0...40 {
            let t = 0.60 + Float(step) * 0.01
            let accept = Double(mine.scores.filter { $0 >= t }.count) / Double(max(1, mine.scores.count))
            let falseAccept = Double(theirs.scores.filter { $0 >= t }.count) / Double(max(1, theirs.scores.count))
            print(String(format: "  %.2f       %5.1f%%       %5.1f%%", t, accept * 100, falseAccept * 100))
            if best == nil, falseAccept <= 0.02, accept >= 0.95 { best = t }
        }
        if let best {
            print(String(format: "  Meets the target at %.2f: set SpeakerChecker.acceptThreshold there.", best))
        } else {
            print("  No threshold meets 95% accept with at most 2% false accept: ship \"Only my voice\" as optional (plan 5.3).")
        }
        return 0
    }
}

extension VoiceSpikes {
    /// Live check of the microphone path: runs the Ear on the microphone for `seconds` and prints
    /// counts only (never the words): speech starts, partial results, finished utterances, and
    /// whether any utterance carried the name. `echo`: with echo cancellation, as the app can use.
    static func micCheck(seconds: Double, echo: Bool, file: String? = nil) async throws -> Int32 {
        let ear = Ear()
        let stream = try await ear.start(file.map { .file(URL(fileURLWithPath: $0), speed: 1) } ?? .microphone(echoCancellation: echo))
        print("mic-check: echo cancellation \(echo ? "on" : "off"), \(Int(seconds)) s, mic kind \(ear.micKind)")
        let gate = Gate()
        let counts = Task { () -> (Int, Int, Int, Double) in
            var starts = 0, partials = 0, utterances = 0
            var peak = 0.0
            for await e in stream {
                switch e {
                case .speechStarted: starts += 1
                case .partial: partials += 1
                case .utterance(let s):
                    utterances += 1
                    // Shape only, never the words: when it ended, how long and how many words.
                    print(String(format: "  utterance %d: %.1f–%.1f s, %d words", utterances, s.start, s.end,
                                 s.text.split(separator: " ").count))
                    // What "Just talk" decides with the rules alone (no judge, no model).
                    let d = await gate.decide(Utterance(text: s.text, source: .handsFree),
                                              context: GateContext(mode: .open))
                    print("    Just talk, rules only: \(d.kind.rawValue) (\(d.rule))")
                case .level(let l): peak = max(peak, Double(l))
                default: break
                }
            }
            return (starts, partials, utterances, peak)
        }
        try await Task.sleep(for: .seconds(seconds))
        await ear.stop()
        let (starts, partials, utterances, peak) = await counts.value
        print(String(format: "speech starts %d, partial results %d, utterances %d, peak level %.3f",
                     starts, partials, utterances, peak))
        return utterances > 0 ? 0 : 1
    }
}

import FastyOpenAI

extension VoiceSpikes {
    /// Live check of the two OpenAI connections "Just talk" depends on. Sends one fixed test
    /// sentence (never the user's speech) and prints timings and error codes only, never the key.
    static func openAICheck(key: String, judgeModel: String) async -> Int32 {
        setvbuf(stdout, nil, _IONBF, 0)
        let input = GateModelInput(utterance: "open the calculator", tasks: [], openQuestion: nil, frontApp: "Finder",
                                   windowTitle: nil, engaged: false)
        for effort in ["none", "low"] {
            for i in 1...3 {
                let link = ResponsesLink(apiKey: key)
                let t = Date()
                do {
                    let r = try await link.oneShot(instructions: GateModelInput.instructions, input: [.user(input.render())],
                                                   jsonSchema: CloudGateClassifier.schema, options: TurnOptions(reasoningEffort: effort, allowTools: false))
                    print(String(format: "text model (effort %@) #%d: %.0f ms, answer %@", effort, i, Date().timeIntervalSince(t) * 1000, r.text))
                } catch {
                    print(String(format: "text model (effort %@) #%d: failed after %.0f ms: %@", effort, i, Date().timeIntervalSince(t) * 1000,
                                 String(String(describing: error).prefix(300))))
                }
            }
        }
        // Same link reused: what the app does.
        let shared = ResponsesLink(apiKey: key)
        for i in 1...3 {
            let t = Date()
            let out = await CloudGateClassifier(link: shared, budget: .seconds(15), onFailure: { print("  classifier failure:", $0) }).classify(input)
            print(String(format: "classifier (shared link) #%d: %.0f ms, %@", i, Date().timeIntervalSince(t) * 1000, out.map(\.rawValue) ?? "nil"))
        }
        for model in [judgeModel, "gpt-realtime"] {
            let transport = URLSessionRealtimeTransport(model: model, key: key, config: OpenAIConfig())
            let t = Date()
            let opened = await withTaskGroup(of: String.self) { g -> String in
                g.addTask { do { try await transport.open(); return "open" } catch { return "failed: " + String(String(describing: error).prefix(200)) } }
                g.addTask { try? await Task.sleep(for: .seconds(12)); return "no handshake in 12 s" }
                let first = await g.next() ?? "?"
                if first != "open" { transport.close() }
                g.cancelAll()
                return first
            }
            print(String(format: "audio connection (%@): %@ after %.0f ms", model, opened, Date().timeIntervalSince(t) * 1000))
            if opened == "open" {
                let reader = Task { () -> [String] in
                    var seen: [String] = []
                    for await ev in transport.events {
                        var line = ev["type"]?.stringValue ?? "?"
                        if let e = ev["error"] { line += " [\(e["code"]?.stringValue ?? "") \(String((e["message"]?.stringValue ?? "").prefix(160)))]" }
                        seen.append(line)
                        if seen.count >= 4 { break }
                    }
                    return seen
                }
                try? await Task.sleep(for: .seconds(4))
                transport.close()
                print("  first events:", await reader.value)
            } else {
                transport.close()
            }
        }
        return 0
    }
}
