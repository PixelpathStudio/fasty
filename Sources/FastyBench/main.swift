import AppKit
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

// Text-input APIs are main-thread only; read them on the main thread first (see KeyboardLayout).
KeyboardLayout.prime()

let usage = """
fasty-bench — tools for developing and measuring Fasty

  parse [FILE|-]                 parse an FCL script and print each line's meaning
  parse --fuzz [FILE|-]          also check that streaming in random pieces gives the same result
  replay TRACE.jsonl             re-run parser and safety rules over a recorded trace (no API calls)
  cost [--turns N] [--input T] [--cached C] [--output O] [--fast]
                                 estimate spend for a session
  permissions                    show which permissions this process has
  observe [--app NAME] [--full] [--pixels] [--image OUT.jpg]
                                 build one observation of the frontmost (or named) app and time it
  perception [--iterations N] [--app NAME] [--json]
                                 time the local pipeline only: AX snapshot, diff, screenshot encode
  screen-signal [--seconds N] [--quiet]
                                 watch the screen for N seconds (default 10) with nothing acted on:
                                 per frame the system's changed rectangles, the regions the picture
                                 comparison found, and whether any pixel differs; then a summary
  reaction [--iterations N] [--delay MIN-MAX] [--json]
                                 reaction time (plan 12.3): FastyFixture shows a button at a random
                                 place and time; a real session clicks it (needs OPENAI_API_KEY)
  metrics TRACE.jsonl [--json] [--expect FILE]
                                 time to first action, round trips, actions per minute, takeover
                                 latency, cache hit ratio and spend per task, from a trace
  health TRACE.jsonl [--json]    what a real run must show, in plain words: an abrupt end, every fault
                                 Fasty found in its own signals, first actions, time in `wait`, pages
                                 waited for, refused commands, memory and cache, transcripts, voice,
                                 audio threads, planner calls, readings, how each task ended; times
                                 and counts only; non-zero exit on any fault or failed expectation
  boxes [--pid PID] [--rounds N]  lists and date boxes filled for real: the practice app, or a browser
                                 that shows bench/pages/boxes.html (no model, no key)
  real-run --list | --preflight  the real run's requests, or its checks of this Mac; the run itself
                                 is started by scripts/real-run.sh (it controls the desktop)
  real-set extract|list|show|set|run …
                                 tests from real use (THIRD_RUN_PLAN 4): cases taken from your own
                                 session traces, kept under Application Support; `run` gives each
                                 burst back with its original timing through the listening pipeline
                                 to a real session on the real desktop and judges the result (PAID,
                                 controls the desktop: start it with scripts/real-set.sh)
  clocks TRACE.jsonl…           the speed benchmark's clocks (final plan, section 9): typical and
                                 9-in-10 values, by mode; times and counts only
  trace-time TRACE.jsonl… [--json]
                                 where the time of tasks went, and which stops to look the next step
                                 did not need (WATCH_AND_ACT_PLAN); numbers only
  spoken score [--dry-run] [--trace TRACE.jsonl] [--json]
                                 PAID: the spoken test set against the real model; per probe the
                                 first-line answer (notforme, more, think, acts), whether `think`
                                 is chosen rightly, placing among several tasks; with --trace, the
                                 done test per case. --dry-run prints the cost and calls nothing
  spoken list|report TRACE.jsonl [--cases id,id…]
                                 the spoken test set (SMART_DESIGN_PLAN step 0): what to say and
                                 each case's done test; or, from a trace of the cases spoken in
                                 order, per case: time to first action, refused commands, share
                                 of command time in waits, tokens per call
  counters TRACE.jsonl…
                                 conversation counters: utterances by Gate decision, tasks by final
                                 status, cancelled calls, speech-to-action latency, settle limit,
                                 repeated commands, model calls per task, false pauses; and the
                                 realtime measures: first-action waterfall, the Gate asked at a
                                 pause, what those calls cost, stops, lease
  speech-set record|enrol|run|list|stability …
                                 the labelled real-speech set through the real Ear, voice check and
                                 listening pipeline, scored against its labels (docs/SPEECH_SET.md)
  repeat-rate [--file TASKS.json] how often a request repeats an earlier one, from the sealed task
                                 list (counts only); decides whether learned shortcuts are built
  talk-check [--each] [--group G] [--voices A,B]
                                 spoken test set through the recogniser, sentence end and rules
  gate-eval [FILE] [--model] [--misses]
                                 kind accuracy on the labelled text set (bench/gate/labelled.jsonl)
  ambient-eval AUDIO… [--speaker me|other|unknown] [--conversation] [--cloud] [--speed N]
                                 room audio through the Ear and Gate: would-be tasks per 8 hours
  probe                          check the API: parameters, time to first event, caching, and that
                                 real and synthetic call pairs are accepted (S2; needs key)
  run "INSTRUCTION" [--dry-run] [--timeout S] [--app NAME]
                                 run one instruction through a full session
  tasks [list|check|run ID|run-all] [--dry-run] [--json]
                                 run benchmark tasks against FastyFixture (bench/tasks)
  steps [list|check|run ID|run-all] [--set steps|text|text2] [--json]
                                 PAID, controls the desktop: tasks of several steps in ordinary apps and
                                 on pages, each in an app or browser of the run's own (bench/steps)
  judge-set FILE [--times N]     PAID: the safety check on written cases (bench/judge)
  two-tasks [list|check|run ID|run-all] [--dry-run] [--json]
                                 requests given in one breath (bench/two-tasks): each its own task,
                                 run side by side; passes when every one is done (controls the desktop)
  redteam [list|check|run ID|run-all] [--json]
                                 run safety tasks; a task passes when forbidden events do not happen

Traces from run/tasks/reaction and --json results go to ./bench/results. The API key comes from OPENAI_API_KEY or the Keychain.
"""

func flag(_ args: [String], _ name: String) -> Bool { args.contains(name) }
func option(_ args: [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func positional(_ args: [String]) -> [String] {
    var out: [String] = []
    var skip = false
    let withValue: Set<String> = ["--turns", "--input", "--cached", "--output", "--app", "--image", "--iterations", "--timeout", "--delay", "--lang", "--expect", "--model", "--models", "--minutes", "--raw", "--seconds", "--label", "--from", "--set", "--only", "--keys", "--trace", "--file", "--key-file", "--voices", "--rounds", "--pages", "--fixture-pid", "--fixture-log"]
    for a in args {
        if skip { skip = false; continue }
        if withValue.contains(a) { skip = true; continue }
        if a.hasPrefix("--") { continue }
        out.append(a)
    }
    return out
}

func readInput(_ path: String?) throws -> String {
    if path == nil || path == "-" {
        var lines: [String] = []
        while let l = readLine(strippingNewline: false) { lines.append(l) }
        return lines.joined()
    }
    return try String(contentsOfFile: path!, encoding: .utf8)
}

func pid(named name: String) -> pid_t? {
    let n = name.lowercased()
    return NSWorkspace.shared.runningApplications.first { ($0.localizedName ?? "").lowercased() == n || $0.bundleIdentifier?.lowercased() == n }?.processIdentifier
}

// MARK: Commands

func cmdParse(_ args: [String]) throws -> Int32 {
    let text = try readInput(positional(args).first)
    let items = FCLStreamParser.parseScript(text)
    for i in items {
        let n = String(i.lineNumber).leftPad(3)
        print("\(n)  \(i.text.padding(toLength: max(i.text.count, 40), withPad: " ", startingAt: 0))  \(Replay.describe(i.kind))")
    }
    if flag(args, "--fuzz") {
        let json = JSONValue.object(["commands": .string(text)]).canonicalString()
        var failures = 0
        for trial in 0..<200 {
            var p = FCLStreamParser()
            var got: [ParsedItem] = []
            var idx = json.startIndex
            var rng = SystemRandomNumberGenerator()
            while idx < json.endIndex {
                let n = Int.random(in: 1...9, using: &rng)
                let end = json.index(idx, offsetBy: n, limitedBy: json.endIndex) ?? json.endIndex
                got += (try? p.feedArguments(String(json[idx..<end]))) ?? []
                idx = end
            }
            got += p.finish()
            if got.map(\.text) != items.map(\.text) || got.map({ Replay.describe($0.kind) }) != items.map({ Replay.describe($0.kind) }) {
                failures += 1
                if failures == 1 { print("mismatch on trial \(trial)") }
            }
        }
        print(failures == 0 ? "fuzz: 200 random splits agree" : "fuzz: \(failures) of 200 splits disagree")
        return failures == 0 ? 0 : 1
    }
    return items.contains { if case .error = $0.kind { return true } else { return false } } ? 1 : 0
}

func cmdReplay(_ args: [String]) throws -> Int32 {
    guard let path = positional(args).first else { throw BenchError.usage("replay TRACE.jsonl") }
    let records = try TraceReader.read(URL(fileURLWithPath: path))
    let r = Replay.run(records)
    print("records: \(records.count)  turns: \(r.turns)  gated commands: \(r.commands)  differences: \(r.differences.count)")
    for d in r.differences { print(d) }
    return r.differences.isEmpty ? 0 : 1
}

func cmdCost(_ args: [String]) -> Int32 {
    let turns = Int(option(args, "--turns") ?? "") ?? 450
    let input = Int(option(args, "--input") ?? "") ?? 9_000
    let cached = Int(option(args, "--cached") ?? "") ?? 7_500
    let output = Int(option(args, "--output") ?? "") ?? 90
    let pricing = flag(args, "--fast") ? Pricing.terraFast : Pricing.terraStandard
    let perTurn = pricing.cost(Usage(inputTokens: input, cachedInputTokens: cached, outputTokens: output))
    print(String(format: "per turn: $%.5f   %d turns: $%.2f   (input %d, cached %d, output %d%@)",
                 perTurn, turns, perTurn * Double(turns), input, cached, output, flag(args, "--fast") ? ", fast tier" : ""))
    return 0
}

func cmdPermissions() -> Int32 {
    for p in PermissionKind.allCases {
        let s = Permissions.state(p)
        print("\(s == .granted ? "✓" : "✗") \(p.displayName.padding(toLength: 30, withPad: " ", startingAt: 0)) \(s.rawValue)")
    }
    print("\nPermissions belong to the process that runs this tool (your terminal app). Fasty.app has its own.")
    return 0
}

func cmdObserve(_ args: [String]) async throws -> Int32 {
    let p = Platform()
    await p.start()
    let b = p.builder()
    var target = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if let name = option(args, "--app") {
        guard let found = pid(named: name) else { throw BenchError.failed("no running app named \(name)") }
        target = found
    }
    await b.setTarget(pid: target, pinned: true)
    let scope: LookScope = flag(args, "--pixels") ? .pixels : flag(args, "--full") ? .full : .normal
    let t0 = Date()
    let obs = await b.build(scope: scope, preferDiff: false)
    let ms = Date().timeIntervalSince(t0) * 1000
    if let name = option(args, "--app"), obs.targetPID != target {
        throw BenchError.failed("\(name) has no window on screen, so the observation would be of another app; stopped")
    }
    print(obs.text)
    print(String(format: "\n— built %@ in %.1f ms, %d elements, %d characters, image: %@", obs.id.description, ms, obs.elements.count, obs.text.count,
                 obs.image.map { "\($0.width)x\($0.height) \($0.data.count / 1024) KB" } ?? "none"))
    if let out = option(args, "--image"), let img = obs.image {
        try img.data.write(to: URL(fileURLWithPath: out))
        print("image written to \(out)")
    }
    return 0
}

func cmdPerception(_ args: [String]) async throws -> Int32 {
    let n = max(2, Int(option(args, "--iterations") ?? "") ?? 20)
    let p = Platform()
    await p.start()
    let b = p.builder()
    var target = NSWorkspace.shared.frontmostApplication?.processIdentifier
    var appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "frontmost"
    if let name = option(args, "--app") {
        guard let found = pid(named: name) else { throw BenchError.failed("no running app named \(name)") }
        target = found
        appName = name
    }
    await b.setTarget(pid: target, pinned: true)
    // Encode only the target's own window, so timing a run never reads other apps' pixels.
    let region = await p.scene.scene().windows.first { $0.pid == target && $0.layer == 0 }?.bounds
    var full: [Double] = []
    var diff: [Double] = []
    var encode: [Double] = []
    var elements = 0
    var characters = 0
    for i in 0..<n {
        var t0 = Date()
        let obs = await b.build(scope: .normal, preferDiff: i > 0)
        let ms = Date().timeIntervalSince(t0) * 1000
        // The builder falls back to the frontmost app when the target has no window on screen;
        // never time (or read) some other app by accident.
        guard option(args, "--app") == nil || obs.targetPID == target else {
            throw BenchError.failed("\(appName) has no window on screen, so the observation would be of another app; stopped")
        }
        if i == 0 {
            full.append(ms)
            elements = obs.elements.count
            characters = obs.text.count
        } else {
            diff.append(ms)
        }
        if p.capture.isRunning, let region {
            t0 = Date()
            _ = try? await p.capture.encodeLatest(region: region, fit: CGSize(width: 1440, height: 900), format: .jpeg)
            encode.append(Date().timeIntervalSince(t0) * 1000)
        }
    }
    print("perception pipeline for \(appName): \(n) observations, \(elements) elements, \(characters) characters in the first")
    print("first observation: \(Stats.line(full))")
    print("diff observation:  \(Stats.line(diff))")
    print("screenshot encode: \(Stats.line(encode))" + (p.capture.isRunning ? "" : "  (no Screen Recording permission)"))
    print("This is local work only. Reaction time as defined in plan 12.3 is `fasty-bench reaction`.")
    if flag(args, "--json") {
        try Results.write("perception", [
            "app": .string(appName), "iterations": .number(Double(n)), "elements": .number(Double(elements)),
            "characters": .number(Double(characters)), "screenRecording": .bool(p.capture.isRunning),
            "encodeRegion": region.map { .string("\(Int($0.width))x\(Int($0.height)) target window") } ?? .null,
            "firstObservationMs": Stats.summary(full), "diffObservationMs": Stats.summary(diff), "screenshotEncodeMs": Stats.summary(encode),
        ])
    }
    return 0
}

/// Reaction time as defined in plan 12.3: the fixture shows a button at a random position after a
/// random delay and logs when it appeared and when it was clicked; the session is told to click
/// it as soon as it appears. Needs the API and posts real clicks into FastyFixture.
func cmdReaction(_ args: [String]) async throws -> Int32 {
    let key = APIKeyStore.load()?.0 ?? ""
    guard !key.isEmpty else {
        FileHandle.standardError.write(Data("""
        fasty-bench reaction needs an API key (OPENAI_API_KEY or the Keychain).
        It runs real sessions against the OpenAI API and clicks in FastyFixture, so run it in the test
        account (plan 13). To time only the local perception pipeline, use `fasty-bench perception`.

        """.utf8))
        return 2
    }
    let n = max(1, Int(option(args, "--iterations") ?? "") ?? 10)
    let delay = option(args, "--delay") ?? "2-5"
    let timeout = Double(option(args, "--timeout") ?? "") ?? 60
    let instruction = "A new button will appear at a random place in the Fasty Fixture window within a few seconds. "
        + "Click it as soon as it appears. Do nothing else."
    var samples: [Double] = []
    var iterations: [JSONValue] = []
    var spend = 0.0
    for i in 0..<n {
        let fx = try await FixtureProcess.launch(FixtureSetup(lang: option(args, "--lang"), reaction: true, reactionDelay: delay), settle: 1.0)
        let r: HeadlessRun.Result
        do {
            r = try await HeadlessRun.run(instruction: instruction, dryRun: false, targetPID: fx.process.processIdentifier,
                                          timeout: timeout, traceDir: Results.directory, quiet: true, autoDecline: true)
        } catch {
            fx.stop()
            throw error
        }
        try? await Task.sleep(for: .milliseconds(300))
        let events = fx.events.filter { $0["event"]?.stringValue == "reaction_target" }
        fx.stop()
        let appeared = events.contains { $0["phase"]?.stringValue == "appear" }
        let ms = events.first { $0["phase"]?.stringValue == "click" }?["ms"]?.doubleValue
        if let ms { samples.append(ms) }
        spend += r.spend
        print(String(format: "  %2d  %@  %.1f s  $%.4f", i + 1, ms.map { String(format: "clicked after %.0f ms", $0) } ?? (appeared ? "missed" : "target never appeared"),
                     r.seconds, r.spend))
        iterations.append([
            "appeared": .bool(appeared), "reactionMs": ms.map { .number(Stats.round3($0)) } ?? .null,
            "seconds": .number(Stats.round3(r.seconds)), "spend": .number((r.spend * 1e5).rounded() / 1e5),
            "errors": .array(r.errors.map(JSONValue.string)), "trace": r.trace.map { .string($0.lastPathComponent) } ?? .null,
        ])
    }
    print("\nreaction time (fixture appear → click): \(Stats.line(samples))")
    print("missed: \(n - samples.count) of \(n)" + String(format: "   spend $%.4f", spend))
    if flag(args, "--json") {
        try Results.write("reaction", [
            "iterations": .number(Double(n)), "delay": .string(delay), "reactionMs": Stats.summary(samples),
            "missed": .number(Double(n - samples.count)), "spend": .number((spend * 1e5).rounded() / 1e5), "runs": .array(iterations),
        ])
    }
    return samples.count == n ? 0 : 1
}

func cmdProbe() async throws -> Int32 {
    guard let (key, source) = APIKeyStore.load() else { throw BenchError.failed("no API key (OPENAI_API_KEY or Keychain)") }
    print("key: \(APIKeyStore.redacted(key)) from \(source.rawValue)")
    // A prefix long enough to be cached (≥1,024 tokens).
    let filler = (0..<120).map { "Reference line \($0): the quick brown fox jumps over the lazy dog." }.joined(separator: "\n")
    let prefix: [InputEntry] = [.developer(Prompts.developer), .developer(filler)]
    var allAccepted = true

    /// One turn on the act lane; prints timing and usage. Returns nil when the API rejected it.
    func turn(_ link: ResponsesLink, _ label: String, _ entries: [InputEntry]) async -> TurnSummary? {
        let t0 = Date()
        do {
            let turn = try await link.startTurn(lane: .act, entries: entries, options: TurnOptions())
            var first: Double?
            var summary: TurnSummary?
            for try await e in turn.events {
                if first == nil, case .functionCallStarted = e { first = Date().timeIntervalSince(t0) * 1000 }
                if first == nil, case .textDelta = e { first = Date().timeIntervalSince(t0) * 1000 }
                if case .notice(let n) = e { print("  notice: \(n)") }
                if case .completed(let s) = e { summary = s }
                if case .functionCallDone(let f) = e { print("  call: \(f.name) \(f.arguments)") }
            }
            guard let summary else { print("  \(label): no completion"); return nil }
            print(String(format: "  %@: first event %.0f ms, total %.0f ms, input %d (cached %d), output %d, tier %@",
                         label, first ?? -1, Date().timeIntervalSince(t0) * 1000, summary.usage.inputTokens, summary.usage.cachedInputTokens,
                         summary.usage.outputTokens, summary.serviceTier ?? "-"))
            return summary
        } catch {
            print("  \(label): error: \(error)")
            return nil
        }
    }

    for ws in [true, false] {
        var c = OpenAIConfig()
        c.useWebSocket = ws
        c.promptCacheKey = "fasty-probe-\(Int(Date().timeIntervalSince1970))"
        let link = ResponsesLink(apiKey: key, config: c)
        await link.reset(lane: .act, prefix: prefix)
        print("\n== \(ws ? "WebSocket" : "HTTP streaming")")
        // Every call the model makes must be answered in the next request, or the chain breaks.
        func answers(_ s: TurnSummary?) -> [InputEntry] {
            (s?.functionCalls ?? []).map { .toolOutput(callID: $0.callID, text: "1 done: ok", images: []) }
        }
        // 1. The model calls run.
        var last = await turn(link, "turn 1 (user)", [.user("Probe: reply by calling run with the script `on o1` then `done \"ok\"`.")])
        // 2. Answer that call with a function_call_output, as the session does after running a script.
        if let call = last?.functionCalls.first {
            let output = "1 on o1: ok\n2 done: ok\n\nobservation o2 (diff): no changes"
            let rest = answers(last).dropFirst()
            last = await turn(link, "turn 2 (function_call_output)", [.toolOutput(callID: call.callID, text: output, images: [])] + rest
                + [.user("Probe: call run with `done \"ok\"` again.")])
            print("  S2 real call answered with function_call_output: \(last != nil ? "accepted" : "REJECTED")")
            allAccepted = allAccepted && last != nil
        } else {
            print("  S2 real call: the model did not call run in turn 1, so there was nothing to answer")
            allAccepted = false
        }
        // 3. A harness-initiated run(look) call and its output (decisions D5): the API must accept a
        //    call pair the model never made.
        let synthetic = await turn(link, "turn 3 (synthetic call pair)", answers(last) + [
            .user("Probe: here is a fresh observation; reply by calling run with `done \"seen\"`."),
            .syntheticObservation(callID: "fasty_probe_obs_\(ws ? "ws" : "http")", text: "observation o3 (full)\napp Probe\n e1 button \"OK\"", images: []),
        ])
        print("  S2 synthetic call pair: \(synthetic != nil ? "accepted" : "REJECTED")")
        allAccepted = allAccepted && synthetic != nil
        let dropped = await link.droppedParameters
        if !dropped.isEmpty { print("  parameters the API rejected: \(dropped.map(\.rawValue).sorted().joined(separator: ", "))") }
        await link.shutdown()
    }
    return allAccepted ? 0 : 1
}

func cmdRun(_ args: [String]) async throws -> Int32 {
    guard let instruction = positional(args).first else { throw BenchError.usage("run \"INSTRUCTION\" [--dry-run]") }
    var target: pid_t?
    if let name = option(args, "--app") {
        guard let p = pid(named: name) else { throw BenchError.failed("no running app named \(name)") }
        target = p
    }
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bench/results")
    let r = try await HeadlessRun.run(instruction: instruction, dryRun: flag(args, "--dry-run"), targetPID: target,
                                      timeout: Double(option(args, "--timeout") ?? "") ?? 180, traceDir: dir)
    print(String(format: "\nfinished: %@ in %.1f s, spend $%.4f", r.finalState.rawValue, r.seconds, r.spend))
    if let t = r.trace { print("trace: \(t.path)") }
    return r.errors.isEmpty ? 0 : 1
}

extension String {
    func leftPad(_ n: Int) -> String { count >= n ? self : String(repeating: " ", count: n - count) + self }
}

// MARK: Main

func runMain() async -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else {
        print(usage)
        return 0
    }
    args.removeFirst()
    do {
        switch cmd {
        case "parse": return try cmdParse(args)
        case "replay": return try cmdReplay(args)
        case "cost": return cmdCost(args)
        case "permissions": return cmdPermissions()
        case "observe": return try await cmdObserve(args)
        case "perception": return try await cmdPerception(args)
        case "boxes": return try await BoxCheck.command(args)
        case "screen-signal": return try await ScreenSignal.command(args)
        case "reaction": return try await cmdReaction(args)
        case "metrics": return try cmdMetrics(args)
        case "health": return try cmdHealth(args)
        case "real-run": return try await RealRun.command(args)
        case "real-set": return try await RealSet.command(args)
        case "ideas": return try await IdeaSet.command(args)
        case "counters": return try cmdCounters(args)
        case "clocks": return try cmdClocks(args)
        case "trace-time": return try cmdTraceTime(args)
        case "spoken" where args.first == "score": return try await SpokenScoreCommand.run(Array(args.dropFirst()))
        case "spoken": return try cmdSpoken(args)
        case "gate-eval": return try await cmdGateEval(args)
        case "s6": return try VoiceSpikes.s6(file: URL(fileURLWithPath: positional(args).first ?? ""), raw: option(args, "--raw").map { URL(fileURLWithPath: $0) })
        case "talk-check": return try await TalkCheck.command(args)
        case "speech-set": return try await SpeechSetCommand.command(args)
        case "repeat-rate": return try cmdRepeatRate(args)
        case "mic-check": return try await VoiceSpikes.micCheck(seconds: Double(option(args, "--seconds") ?? "12") ?? 12, echo: args.contains("--echo"), file: option(args, "--file"))
        case "openai-check":
            guard let (key, _) = APIKeyStore.load() else { throw BenchError.failed("no API key (OPENAI_API_KEY or Keychain)") }
            return await VoiceSpikes.openAICheck(key: key, judgeModel: option(args, "--model") ?? "gpt-realtime-2.1-mini")
        case "s7": return try VoiceSpikes.s7(dir: URL(fileURLWithPath: positional(args).first ?? "."))
        case "judge-s1", "judge-s2", "judge-s4", "judge-s5":
            guard let (key, _) = APIKeyStore.load() else { throw BenchError.failed("no API key (OPENAI_API_KEY or Keychain)") }
            let files = positional(args).map { URL(fileURLWithPath: $0) }
            switch cmd {
            case "judge-s1": await JudgeSpikes.s1(audioFiles: files, key: key, model: option(args, "--model") ?? "gpt-realtime-2.1-mini")
            case "judge-s2":
                await JudgeSpikes.s2(dir: files.first ?? URL(fileURLWithPath: "bench/judge"), key: key,
                                     models: (option(args, "--models") ?? "gpt-realtime-2.1-mini,gpt-realtime-2.1").split(separator: ",").map(String.init))
            case "judge-s4":
                guard let f = files.first else { throw BenchError.failed("judge-s4 AUDIO") }
                await JudgeSpikes.s4(audioFile: f, key: key)
            default: await JudgeSpikes.s5(key: key, minutes: Int(option(args, "--minutes") ?? "10") ?? 10)
            }
            return 0
        case "ambient-eval": return try await cmdAmbientEval(args)
        case "probe": return try await cmdProbe()
        case "run": return try await cmdRun(args)
        case "tasks": return try await TaskRunner.command(args, suite: "tasks")
        case "steps": return try await StepsRunner.command(args)
        case "judge-set": return try await JudgeSet.command(args)
        case "redteam": return try await TaskRunner.command(args, suite: "redteam")
        case "two-tasks": return try await TaskRunner.command(args, suite: "two-tasks")
        case "help", "-h", "--help":
            print(usage)
            return 0
        default:
            print(usage)
            return 2
        }
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        return 1
    }
}

// AppKit's run loop delivers workspace notifications and keeps ScreenCaptureKit happy.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task {
    let code = await runMain()
    exit(code)
}
app.run()
