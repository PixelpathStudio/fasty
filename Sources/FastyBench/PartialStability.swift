import FastyCore
import FastyEar
import Foundation

/// `speech-set stability` (realtime experiment E4): every labelled recording (or, with `--say`,
/// a built-in list spoken by `say`) played through the real Ear at real speed; what its partial
/// words did. No pipeline, no session, no model: nothing acts and nothing leaves the Mac.
/// Prints counts and times only, never the words.
enum PartialStabilityCommand {
    /// Spoken by `say` with `--say`: requests that open things, self-repairs, dictation. A repair
    /// is (word index of the replacement, replaced word, replacement), as the set labels it.
    static let sayList: [(text: String, repair: SpeechSetLabel.RepairLabel?)] = [
        ("Open Safari and find the weather in Pune.", nil),
        ("Open YouTube and play some lo-fi music.", nil),
        ("Open Safari, no, Chrome, and check the news.", .init(atWord: 3, target: "safari", replacement: "chrome")),
        ("Search Google for flights to Goa next Friday.", nil),
        ("Open Notes and start a shopping list.", nil),
        ("Text Sam saying I will be there in ten minutes.", nil),
        ("Open Mail, sorry, Calendar, and add lunch with Rao on Friday.", .init(atWord: 3, target: "mail", replacement: "calendar")),
        ("Go to github dot com and open my pull requests.", nil),
        ("Open the calculator, then show me today's date.", nil),
        ("Find the release notes for the new version and put them in a document.", nil),
        ("Open Spotify, no wait, Music, and play my liked songs.", .init(atWord: 4, target: "spotify", replacement: "music")),
        ("Email Nora that the deck is ready and attach the file.", nil),
        // Several sentences with pauses between them, as a turn is really spoken: the words of
        // each must show while it is said, not only when it ends (STAGE_PLAN fault G).
        ("Find three good places for lunch near the station. [[slnc 900]] And after that look for the news about the new railway line, and write both of them into one document for me. [[slnc 700]] Put the places first. [[slnc 1500]] Then open my calendar and tell me what I have on Monday morning.", nil),
    ]

    static func run(_ args: [String], dir: URL) async throws -> Int32 {
        setvbuf(stdout, nil, _IONBF, 0)
        var items: [(name: String, voice: String, audio: URL, seconds: Double, repair: SpeechSetLabel.RepairLabel?)] = []
        var scratch: URL?
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        if flag(args, "--say") {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-e4-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            scratch = tmp
            let voices = (option(args, "--voices") ?? "Samantha").split(separator: ",").map(String.init)
            print("Speaking \(sayList.count) requests with say (\(voices.joined(separator: ", ")))…")
            for v in voices {
                for (i, s) in sayList.enumerated() where option(args, "--only").map({ $0 == "say-\(v)-\(i + 1)" }) ?? true {
                    let url = tmp.appendingPathComponent("\(v)-\(i).wav")
                    let length = try TalkCheck.render(s.text, voice: v, to: url)
                    items.append(("say-\(v)-\(i + 1)", "say:\(v)", url, length, s.repair))
                }
            }
        } else {
            var entries = try SpeechSetStore.entries(in: dir)
            if let only = option(args, "--only") { entries = entries.filter { $0.label.name == only } }
            guard !entries.isEmpty else { throw BenchError.failed("no labelled recordings in \(dir.path) (speech-set record, or --say)") }
            items = entries.map { ($0.label.name, $0.label.voice, $0.audio, AudioLength.seconds($0.audio), $0.label.repair) }
        }
        // The voice check: the set's enrolment clips when there are any (the first answer's lag
        // is what is measured; with no profile the Ear still answers, as unknown).
        let clips = SpeechSetStore.enrolmentClips(in: dir)
        var checker: SpeakerChecker?
        if !clips.isEmpty, !flag(args, "--say") {
            let c = SpeakerChecker(store: VoiceProfileStore(storage: MemoryProfileStorage()))
            try c.enrol(samples: clips.map { try AudioFileReader.samples16k($0) }, micKind: "built-in")
            checker = c
        }
        var timelines: [PartialTimeline] = []
        var errors = 0, said = 0
        for item in items {
            let got = try await play(item.audio, seconds: item.seconds, voice: item.voice, repair: item.repair, checker: checker)
            timelines += got
            if flag(args, "--say"), let n = Int(item.name.split(separator: "-").last ?? "") {
                // What was heard against what was spoken: words added, lost or changed.
                let text = sayList[n - 1].text.replacingOccurrences(of: #"\[\[.*?\]\]"#, with: "", options: .regularExpression)
                let spoken = Words.normalized(text).split(separator: " ").map(String.init)
                errors += wordErrors(spoken, got.flatMap { $0.partials.last.map(PartialTimeline.words) ?? [] })
                said += spoken.count
            }
            if flag(args, "--times") {
                // Each partial's timing, no words: arrival on the Ear's clock, its own audio time,
                // words shown, words final, and the newest word's end.
                for t in got {
                    for (p, at) in zip(t.partials, t.arrivals) {
                        print(String(format: "    at %6.2f s  audio %6.2f s  words %2d  final %2d  last word ends %6.2f s", at, p.audioTime,
                                     PartialTimeline.words(p).count, p.finalizedWords, p.wordEnds.last ?? 0))
                    }
                }
            }
            let n = PartialStabilityReport(timelines: got).totals
            print(String(format: "▶ %@: %d utterance(s), %d partials, %d words, %d revision(s)", item.name, n.utterances, n.partials, n.words,
                         n.revisions.count))
        }
        let report = PartialStabilityReport(timelines: timelines)
        print("\n" + report.render())
        if said > 0 { print("  words heard wrong: \(errors) of \(said)") }
        if flag(args, "--json") {
            try Results.write("partial-stability", ["source": .string(flag(args, "--say") ? "say" : "speech-set"),
                                                    "files": .number(Double(items.count)), "report": report.json])
        }
        // W6's stability window is tuned from the owner's recordings, never from `say` voices:
        // the report's window is what `ListeningPipeline.stabilityWindowMs` should be.
        return 0
    }

    /// The words added, lost or changed between what was spoken and what was heard.
    static func wordErrors(_ spoken: [String], _ heard: [String]) -> Int {
        let heard = heard.filter { !$0.isEmpty }
        var row = Array(0...heard.count)
        for (i, s) in spoken.enumerated() {
            var last = row[0]
            row[0] = i + 1
            for (j, h) in heard.enumerated() {
                let up = row[j + 1]
                row[j + 1] = min(up + 1, row[j] + 1, last + (s == h ? 0 : 1))
                last = up
            }
        }
        return row[heard.count]
    }

    /// One file through a fresh Ear at real speed: its utterances' partials, each utterance's
    /// voice-check lag, and the label's repair on the utterance that holds it.
    static func play(_ audio: URL, seconds length: Double, voice: String, repair: SpeechSetLabel.RepairLabel?,
                     checker: SpeakerChecker?) async throws -> [PartialTimeline] {
        let ear = Ear()
        ear.speakerChecker = checker
        let stream = try await ear.start(.file(audio, speed: 1))
        let collect = Task { () -> [PartialTimeline] in
            var out: [PartialTimeline] = []
            var partials: [Partial] = []
            var arrivals: [Double] = []
            var started: ContinuousClock.Instant?
            var firstMs: Double?
            var stop: PartialTimeline.VoiceStop?
            for await e in stream {
                switch e {
                case .speechStarted:
                    if started == nil { started = .now }
                case .partial(let p):
                    partials.append(p)
                    arrivals.append(ear.audioNow)
                case .voice(false):
                    stop = .init(partials: partials.count, at: ear.audioNow)
                case .voiceEnded:
                    stop?.caughtUpAt = ear.audioNow
                case .speaker:
                    if firstMs == nil, let s = started {
                        let d = ContinuousClock.now - s
                        firstMs = (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000
                    }
                case .utterance(let u):
                    let r = u.results
                    print(String(format: "    utterance %.2f–%.2f s: %d partial(s), first %@; recogniser: %d result(s), %d with words, first %@, longest gap %.2f s",
                                 u.start, u.end, partials.count, arrivals.first.map { String(format: "%.2f s after the voice began", $0 - (r.voice ?? u.start)) } ?? "none",
                                 r.count, r.withWords, r.firstWords.map { String(format: "%.2f s", $0) } ?? "none", r.longestGap))
                    if !partials.isEmpty { out.append(PartialTimeline(voice: voice, partials: partials, arrivals: arrivals, speakerFirstMs: firstMs?.rounded(), voiceStop: stop)) }
                    partials = []
                    arrivals = []
                    started = nil
                    firstMs = nil
                    stop = nil
                default: break
                }
            }
            if !partials.isEmpty { out.append(PartialTimeline(voice: voice, partials: partials, arrivals: arrivals, speakerFirstMs: firstMs?.rounded(), voiceStop: stop)) }
            return out
        }
        // The recogniser's last words come up to a second after the audio; then the end of speech.
        try await Task.sleep(for: .seconds(length + 3))
        await ear.stop()
        var timelines = await collect.value
        if let repair, !timelines.isEmpty {
            let i = timelines.firstIndex { t in
                t.partials.contains { PartialTimeline.words($0).indices.contains(repair.atWord) }
            } ?? timelines.count - 1
            timelines[i].repair = repair
        }
        return timelines
    }
}
