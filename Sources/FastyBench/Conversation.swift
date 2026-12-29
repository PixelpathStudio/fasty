import AVFoundation
import CryptoKit
import FastyCore
import FastyEar
import FastyGateModel
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

/// `counters TRACE.jsonl…`: the conversation plan's counters (section 8). Speech text is never printed.
func cmdCounters(_ args: [String]) throws -> Int32 {
    let files = args.filter { !$0.hasPrefix("--") }
    guard !files.isEmpty else {
        print("usage: fasty-bench counters TRACE.jsonl [TRACE.jsonl…]")
        return 2
    }
    var total = ConversationCounters()
    var realtime = RealtimeCounters()
    for f in files {
        let records = try TraceReader.read(URL(fileURLWithPath: f))
        total.add(ConversationCounters.compute(records))
        realtime.add(RealtimeCounters.compute(records))
    }
    print("\(files.count) trace(s)\n")
    print(total.render())
    print("\n" + realtime.render())
    return 0
}

/// `clocks TRACE.jsonl…`: the speed benchmark's clocks (final plan, section 9), typical and
/// 9-in-10. Times and counts only; speech text is never printed.
func cmdClocks(_ args: [String]) throws -> Int32 {
    let files = args.filter { !$0.hasPrefix("--") }
    guard !files.isEmpty else {
        print("usage: fasty-bench clocks TRACE.jsonl [TRACE.jsonl…]")
        return 2
    }
    let traces = try files.map { try TraceReader.read(URL(fileURLWithPath: $0)) }
    print("\(files.count) trace(s)\n")
    print(SpeedClocks.compute(traces).render())
    return 0
}

/// `trace-time`: where the time of the tasks in these traces went, and the stops to look that the
/// next step did not need.
func cmdTraceTime(_ args: [String]) throws -> Int32 {
    let files = args.filter { !$0.hasPrefix("--") }
    guard !files.isEmpty else { throw BenchError.usage("trace-time TRACE.jsonl [TRACE.jsonl…] [--json]") }
    let time = TraceTime.compute(try files.map { try TraceReader.read(URL(fileURLWithPath: $0)) })
    print(flag(args, "--json") ? time.json.canonicalString() : time.render())
    return 0
}

/// `spoken list` prints the spoken test set (SMART_DESIGN_PLAN step 0): what to say and what
/// "done" means for each case. `spoken report TRACE.jsonl [--cases id,id…]` prints, per case, the
/// time to the first action, refused and failed commands, the share of command time in waits and
/// tokens per call, from a trace in which the cases were spoken in that order.
func cmdSpoken(_ args: [String]) throws -> Int32 {
    let ids = args.firstIndex(of: "--cases").flatMap { i in args.indices.contains(i + 1) ? args[i + 1].split(separator: ",").map(String.init) : nil } ?? []
    let cases = SpokenCases.named(ids)
    guard !cases.isEmpty else {
        print("no such case; `fasty-bench spoken list` prints the ids")
        return 2
    }
    switch args.first {
    case "list":
        for c in cases {
            print("\(c.id)  [\(c.kind.rawValue)]")
            print("  before: \(c.setup)")
            for s in c.said { print("  say:    \(s)") }
            print("  done:   \(c.doneTest)\n")
        }
        return 0
    case "report":
        let files = args.dropFirst().filter { !$0.hasPrefix("--") && $0 != ids.joined(separator: ",") }
        guard let file = files.first, files.count == 1 else { break }
        print(SpokenReport.compute(try TraceReader.read(URL(fileURLWithPath: file)), cases: cases).render())
        return 0
    default: break
    }
    print("usage: fasty-bench spoken list [--cases id,id…]\n       fasty-bench spoken report TRACE.jsonl [--cases id,id…]\n" + SpokenScoreCommand.usage)
    return 2
}

/// `fasty-bench spoken score`: the spoken test set against the real model (SMART_DESIGN_PLAN
/// 5.15). It spends money: it is run only when the owner says so.
enum SpokenScoreCommand {
    static let usage = """
           fasty-bench spoken score [--dry-run] [--trace TRACE.jsonl] [--json]
               PAID: calls the real model. Per probe: the hands' first-line answer (notforme,
               more, think, acts) against the one expected, how often `think` is chosen rightly,
               and where the placing call puts new words among one to three working tasks.
               --dry-run prints the probes and the expected cost and calls nothing.
               --trace adds the done test per case from a trace of the cases spoken in order on
               a real desktop (free: it reads the file).
    """

    static func run(_ args: [String]) async throws -> Int32 {
        let e = SpokenScore.estimate()
        let cost = String(format: "about $%.2f with the prompt cached after the first call, at most $%.2f with no caching", e.dollars, e.dollarsUncached)
        print("\(SpokenScore.firstLines.count) first-line calls and \(SpokenScore.placings.count) placing calls: about \(e.inputTokens + e.cachedTokens) input tokens (\(e.cachedTokens) of them the cached prompt) and \(e.outputTokens) output tokens; \(cost).")
        if flag(args, "--dry-run") {
            for p in SpokenScore.firstLines { print("  first line  \(p.id): expected \(p.expected.rawValue)") }
            for p in SpokenScore.placings { print("  placing     \(p.id): expected \(p.expected.rawValue)\(p.expectedTask.map { " \($0)" } ?? "")") }
            return 0
        }
        guard let (key, _) = APIKeyStore.load() else { print("no API key"); return 2 }
        let link = ResponsesLink(apiKey: key)
        var result = SpokenScore.Result()
        let facts = MachineFacts(displays: [], keyboardLayout: "US", uiLanguage: "en", runningApps: ["Files", "Browser"], customInstructions: "",
                                 operatingMode: .full, date: SpendLedger.today())
        for p in SpokenScore.firstLines {
            // Each probe is a task's first call: the same prefix, so the prompt is cached after the first.
            await link.reset(lane: .act, prefix: PrefixBuilder.prefix(facts: facts))
            var script: String?
            do {
                let turn = try await link.startTurn(lane: .act, entries: [.user(p.input())], options: TurnOptions(reasoningEffort: "none", caller: .voice))
                for try await event in turn.events {
                    switch event {
                    case .functionCallDone(let call):
                        script = (try? JSONValue.parse(call.arguments))?["commands"]?.stringValue
                    case .completed(let s):
                        result.usage.inputTokens += s.usage.inputTokens
                        result.usage.cachedInputTokens += s.usage.cachedInputTokens
                        result.usage.outputTokens += s.usage.outputTokens
                    default: break
                    }
                }
            } catch {
                print("  \(p.id): no answer (\(error))")
            }
            result.firstLines.append(.init(id: p.id, expected: p.expected.rawValue, got: script.flatMap(FirstLine.of(script:))?.rawValue))
        }
        for p in SpokenScore.placings {
            let answer = try? await link.oneShot(instructions: Prompts.placeInstructions, input: [.user(p.input)], jsonSchema: Session.placementSchema,
                                                 options: TurnOptions(reasoningEffort: "none", allowTools: false, caller: .voice, jsonSchema: Session.placementSchema))
            if let u = answer?.usage {
                result.usage.inputTokens += u.inputTokens
                result.usage.cachedInputTokens += u.cachedInputTokens
                result.usage.outputTokens += u.outputTokens
            }
            let j = answer.flatMap { try? JSONValue.parse($0.text) }
            let got = j?["place"]?.stringValue.map { $0 + (j?["task"]?.doubleValue.map { " \(Int($0))" } ?? "") }
            let expected = p.expected.rawValue + (p.expectedTask.map { " \($0)" } ?? "")
            // A task number the answer gives where none is expected does not make it wrong.
            result.placings.append(.init(id: p.id, expected: expected, got: answer.map { p.right($0.text) ? expected : (got ?? "unreadable") }))
        }
        await link.shutdown()
        print(result.render())
        if let trace = option(args, "--trace") {
            print(SpokenReport.compute(try TraceReader.read(URL(fileURLWithPath: trace))).renderDone())
        }
        if flag(args, "--json") {
            func lines(_ ls: [SpokenScore.Line]) -> JSONValue {
                .array(ls.map { ["id": .string($0.id), "expected": .string($0.expected), "got": $0.got.map(JSONValue.string) ?? .null, "right": .bool($0.right)] })
            }
            try Results.write("spoken-score", [
                "hands": .string(Prompts.version), "placing": .string(Prompts.placeVersion), "firstLines": lines(result.firstLines),
                "placings": lines(result.placings), "inputTokens": .number(Double(result.usage.inputTokens)),
                "cachedInputTokens": .number(Double(result.usage.cachedInputTokens)), "outputTokens": .number(Double(result.usage.outputTokens)),
            ])
        }
        return 0
    }
}

/// `gate-eval [FILE] [--model]`: kind accuracy on the labelled text set (plan 8, phase 4 target 90%).
func cmdGateEval(_ args: [String]) async throws -> Int32 {
    let path = args.first { !$0.hasPrefix("--") } ?? "bench/gate/labelled.jsonl"
    let useModel = args.contains("--model")
    var classifier: (any GateClassifier)? = useModel ? OnDeviceGateClassifier.make() : nil
    if useModel, classifier == nil { print("On-device model: \(OnDeviceGateClassifier.availabilityNote) Running rules only.\n") }
    // --cloud: the cloud model step the app uses without Apple Intelligence; failures are printed.
    if args.contains("--cloud") {
        guard let (key, _) = APIKeyStore.load() else { print("no API key"); return 2 }
        classifier = CloudGateClassifier(link: ResponsesLink(apiKey: key), onFailure: { why in print("  cloud model failure: \(why)") })
    }
    let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
    var right = 0
    var confusion: [String: [String: Int]] = [:]
    var misses: [(LabelledUtterance, GateDecision)] = []
    var byNote: [String: (Int, Int)] = [:]
    for line in lines {
        guard let c = try? JSONDecoder().decode(LabelledUtterance.self, from: Data(line.utf8)) else { continue }
        let d = await c.run(classifier: classifier)
        confusion[c.expect, default: [:]][d.kind.rawValue, default: 0] += 1
        let ok = d.kind.rawValue == c.expect
        if ok { right += 1 } else { misses.append((c, d)) }
        let n = c.note ?? "-"
        byNote[n] = ((byNote[n]?.0 ?? 0) + (ok ? 1 : 0), (byNote[n]?.1 ?? 0) + 1)
    }
    let total = right + misses.count
    print(String(format: "Kind accuracy: %d / %d (%.1f%%)%@\n", right, total, 100 * Double(right) / Double(max(1, total)),
                 classifier == nil ? " — rules only" : args.contains("--cloud") ? " — rules and the cloud model" : " — rules and the on-device model"))
    print("By group:")
    for (n, v) in byNote.sorted(by: { $0.key < $1.key }) { print("  \(n): \(v.0)/\(v.1)") }
    print("\nExpected → decided:")
    for (e, row) in confusion.sorted(by: { $0.key < $1.key }) {
        print("  \(e): " + row.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
    if !misses.isEmpty, args.contains("--misses") {
        print("\nMisses (written cases, not user speech):")
        for (c, d) in misses { print("  [\(c.expect) → \(d.kind.rawValue) by \(d.rule)] \(c.text)") }
    }
    let falseTasks = misses.filter { $0.0.expect == "ignore" && $0.1.kind == .task }.count
    print("\nAmbient cases accepted as a task or change: \(falseTasks)")
    // A green run means no ambient task and at least 90% right (review P2.3).
    return falseTasks == 0 && Double(right) >= 0.9 * Double(total) ? 0 : 1
}

/// `ambient-eval AUDIO… [--speaker me|other|unknown] [--conversation] [--cloud] [--speed N]`: runs
/// recorded room audio through the real Ear and Gate with Fasty idle, and counts what would have
/// become a task (phase 5). The voice check is given, not run: `--speaker` says whose voice it is.
/// Prints counts only, never the words.
func cmdAmbientEval(_ args: [String]) async throws -> Int32 {
    var files: [String] = []
    var speaker = SpeakerMatch.unknown
    var conversation = false
    var cloud = false
    var speed = 1.0
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--speaker": i += 1; speaker = SpeakerMatch(rawValue: args[i]) ?? .unknown
        case "--conversation": conversation = true
        case "--cloud": cloud = true
        case "--speed": i += 1; speed = Double(args[i]) ?? 1
        default: files.append(args[i])
        }
        i += 1
    }
    guard !files.isEmpty else {
        print("usage: fasty-bench ambient-eval AUDIO… [--speaker me|other|unknown] [--conversation] [--cloud] [--speed N]")
        return 2
    }
    var classifier: (any GateClassifier)? = OnDeviceGateClassifier.make()
    if cloud {
        guard let (key, _) = APIKeyStore.load() else { print("no API key"); return 2 }
        classifier = CloudGateClassifier(link: ResponsesLink(apiKey: key))
    }
    let gate = Gate(classifier: classifier)
    if classifier == nil { print("No model step: \(OnDeviceGateClassifier.availabilityNote) Rules only.") }
    var seconds = 0.0
    var utterances = 0
    var kinds: [String: Int] = [:]
    for f in files {
        let url = URL(fileURLWithPath: f)
        let ear = Ear()
        let stream = try await ear.start(.file(url, speed: speed))
        let length = AudioLength.seconds(url)
        seconds += length
        let done = Task { () -> [String] in
            var decided: [String] = []
            for await e in stream {
                guard case .utterance(let s) = e else { continue }
                let u = Utterance(text: s.text, source: .handsFree)
                let d = await gate.decide(u, context: GateContext(mode: .open, speaker: speaker, conversation: conversation))
                decided.append(d.kind.rawValue)
            }
            return decided
        }
        try await Task.sleep(for: .seconds(length / speed + 4))
        await ear.stop()
        for k in await done.value {
            utterances += 1
            kinds[k, default: 0] += 1
        }
    }
    let hours = seconds / 3600
    let falseTasks = (kinds["task"] ?? 0) + (kinds["amend"] ?? 0)
    print(String(format: "Audio: %.2f h in %d file(s); %d utterances; voice %@%@", hours, files.count, utterances, speaker.rawValue, conversation ? ", in a conversation" : ""))
    print("Decisions: " + kinds.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    print(String(format: "Would-be tasks from ambient audio: %d (%.2f per 8 hours; target at most 1)",
                 falseTasks, hours > 0 ? Double(falseTasks) / hours * 8 : 0))
    return 0
}

enum AudioLength {
    static func seconds(_ url: URL) -> Double {
        guard let f = try? AVAudioFileLength(url) else { return 0 }
        return f
    }
}



func AVAudioFileLength(_ url: URL) throws -> Double {
    let f = try AVAudioFile(forReading: url)
    return Double(f.length) / f.processingFormat.sampleRate
}

/// `repeat-rate [--file TASKS.json] [--key-file KEY]`: how often a request repeats an earlier one
/// (realtime plan W2, decision 6.11), over the sealed task list Fasty keeps for a week. Reads the
/// storage key from the Keychain without ever making one (`--key-file`: 32 raw bytes, for test
/// lists). Prints counts only.
func cmdRepeatRate(_ args: [String]) throws -> Int32 {
    let file = option(args, "--file").map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("Fasty/tasks.json")
    guard FileManager.default.fileExists(atPath: file.path) else { throw BenchError.failed("no task list at \(file.path)") }
    let key: SymmetricKey?
    if let k = option(args, "--key-file") {
        let d = try Data(contentsOf: URL(fileURLWithPath: k))
        guard d.count == 32 else { throw BenchError.failed("\(k): a key is 32 bytes") }
        key = SymmetricKey(data: d)
    } else {
        key = MemoryKey.read()
    }
    guard let report = RepeatRate.compute(taskList: file, key: key) else {
        throw BenchError.failed("could not open \(file.lastPathComponent) (sealed with a key this Mac's Keychain doesn't give?)")
    }
    print(report.render(days: Int(TaskList.keepFor / 86400)))
    if flag(args, "--json") {
        try Results.write("repeat-rate", ["tasks": .number(Double(report.tasks)), "repeats": .number(Double(report.repeats)),
                                          "rate": report.rate.map(JSONValue.number) ?? .null,
                                          "spokenRate": report.spokenRate.map(JSONValue.number) ?? .null,
                                          "justifiesShortcuts": .bool(report.justifiesShortcuts)])
    }
    return 0
}
