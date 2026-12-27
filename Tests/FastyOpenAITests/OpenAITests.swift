import Synchronization
import FastyCore
@testable import FastyOpenAI
import FastyPlatform
import Foundation
import Testing

@Suite("Responses API request building")
struct RequestBuilderTests {
    let config = OpenAIConfig()

    @Test func syntheticObservationIsCallPlusOutput() {
        let img = EncodedImage(data: Data([1, 2, 3]), mimeType: "image/jpeg", width: 10, height: 10)
        let items = RequestBuilder.items(for: .syntheticObservation(callID: "fasty_obs_1", text: "obs o1", images: [img]), config: config)
        #expect(items.count == 2)
        #expect(items[0]["type"]?.stringValue == "function_call")
        #expect(items[0]["name"]?.stringValue == "run")
        #expect(items[1]["type"]?.stringValue == "function_call_output")
        #expect(items[1]["output"]?.arrayValue?.count == 2)
        #expect(items[1]["output"]?[1]?["detail"]?.stringValue == "original")
    }

    @Test("A call's own output limit, answer length, thinking level, cache key and answer shape go into its request; a call with no tools sends none")
    func aCallsOwnSettings() {
        let schema: JSONValue = ["type": "object", "properties": ["verdict": ["type": "string"]], "required": ["verdict"], "additionalProperties": false]
        let options = TurnOptions(reasoningEffort: "high", allowTools: false, caller: .think, maxOutputTokens: 12000, verbosity: "medium",
                                  cacheKey: "fasty-thinker-test", jsonSchema: schema)
        let b = RequestBuilder.body(input: [], previousResponseID: nil, options: options, config: config, dropped: [], tools: options.allowTools)
        #expect(b["reasoning"]?["effort"]?.stringValue == "high")
        #expect(b["max_output_tokens"]?.intValue == 12000)
        #expect(b["text"]?["verbosity"]?.stringValue == "medium")
        #expect(b["prompt_cache_key"]?.stringValue == "fasty-thinker-test")
        #expect(b["text"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(b["tools"] == nil)
        // The hands' call keeps the link's own settings and cache.
        let hands = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [])
        #expect(hands["prompt_cache_key"]?.stringValue == config.promptCacheKey)
        #expect(hands["max_output_tokens"]?.intValue == config.maxOutputTokens)
        #expect(hands["reasoning"]?["effort"]?.stringValue == "none")
        #expect(hands["text"]?["format"] == nil)
    }

    @Test("Material for a call with no tools goes as one input message: its text, then its pictures")
    func materialWithPictures() {
        let picture = EncodedImage(data: Data([1, 2, 3]), mimeType: "image/png", width: 4, height: 4)
        let items = RequestBuilder.items(for: .material(text: "harness: job judge", images: [picture]), config: config)
        #expect(items.count == 1)
        #expect(items[0]["role"]?.stringValue == "user")
        #expect(items[0]["content"]?.arrayValue?.count == 2)
        #expect(items[0]["content"]?[0]?["type"]?.stringValue == "input_text")
        #expect(items[0]["content"]?[0]?["text"]?.stringValue == "harness: job judge")
        #expect(items[0]["content"]?[1]?["type"]?.stringValue == "input_image")
        #expect(InputEntry.material(text: "x", images: [picture, picture]).imageCount == 2)
    }

    @Test func bodyHasTheCacheFriendlySettings() {
        let b = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [])
        #expect(b["store"] == .bool(false))
        #expect(b["parallel_tool_calls"] == .bool(false))
        #expect(b["reasoning"]?["effort"]?.stringValue == "none")
        #expect(b["model"]?.stringValue == "gpt-6.1-terra")
        #expect(b["tools"]?[0]?["strict"] == .bool(true))
        #expect(b["service_tier"] == nil)
        var fast = config
        fast.fastTier = true
        #expect(RequestBuilder.body(input: [], previousResponseID: "r1", options: TurnOptions(), config: fast, dropped: [])["service_tier"]?.stringValue == "fast")
    }

    @Test func toolDefinitionIsByteStable() {
        #expect(RequestBuilder.runTool.canonicalString() == RequestBuilder.runTool.canonicalString())
        let a = JSONValue.object(RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [])).canonicalString()
        let b = JSONValue.object(RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [])).canonicalString()
        #expect(a == b)
    }

    @Test func droppedParametersAreLeftOut() {
        let b = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [.verbosity, .include])
        #expect(b["text"] == nil)
        #expect(b["include"] == nil)
    }

    @Test("The instructions end at a cache breakpoint; once the API has rejected the mark, no request carries it")
    func breakpoints() {
        let items = RequestBuilder.items(for: .developer("You are Fasty."), config: config)
        #expect(items[0]["content"]?[0]?["prompt_cache_breakpoint"]?["mode"]?.stringValue == "explicit")
        let e: JSONValue = ["message": "Unknown parameter: 'input[0].content[0].prompt_cache_breakpoint'.", "param": "input[0].content[0].prompt_cache_breakpoint"]
        #expect(RequestBuilder.droppable(fromError: e) == .promptCacheBreakpoint)
        let marked = ChainMemory.markedOutput(["type": "function_call_output", "call_id": "c1", "output": "results"])
        let b = RequestBuilder.body(input: items + [marked ?? .null], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [.promptCacheBreakpoint])
        #expect(marked != nil && !JSONValue.object(b).canonicalString().contains("prompt_cache_breakpoint"))
    }

    @Test("The request that warms the cache is the turn's own request, service tier included, with nothing to generate")
    func prewarmIsATurnsBody() {
        let prefix = RequestBuilder.items(for: .developer("You are Fasty."), config: config)
        let options = TurnOptions(priority: true)
        var turn = RequestBuilder.body(input: prefix, previousResponseID: nil, options: options, config: config, dropped: [])
        var warm = ResponsesLink.prewarmBody(prefix, options: options, config: config, dropped: [])
        #expect(warm["service_tier"] != nil && warm["service_tier"] == turn["service_tier"])
        #expect(warm["prompt_cache_options"]?["prewarm"] == .bool(true))
        warm["prompt_cache_options"] = nil
        turn["prompt_cache_options"] = nil
        #expect(JSONValue.object(warm).canonicalString() == JSONValue.object(turn).canonicalString())
    }

    @Test func detectsDroppableParameter() {
        let e: JSONValue = ["message": "Unknown parameter: 'prompt_cache_key'.", "param": "prompt_cache_key"]
        #expect(RequestBuilder.droppable(fromError: e) == .promptCacheKey)
        let v: JSONValue = ["message": "Unsupported value: 'low' is not supported with this model for text.verbosity", "param": "text.verbosity"]
        #expect(RequestBuilder.droppable(fromError: v) == .verbosity)
        #expect(RequestBuilder.droppable(fromError: ["message": "Invalid image"]) == nil)
        // 19 Dec: the cloud gate failed on this error, which names no parameter.
        #expect(RequestBuilder.droppable(fromError: ["message": "Invalid value: 'none'. Supported values are: 'auto', 'enabled', and 'disabled'."]) == .imageCompression)
        #expect(OpenAIConfig().imageContextCompression == "disabled")
        let d: JSONValue = ["message": "Invalid value: 'original'. Supported values are: 'low', 'high', and 'auto'.", "param": "input[3].content[1].detail"]
        #expect(RequestBuilder.droppable(fromError: d) == .imageDetail)
        let item: JSONValue = ["type": "function_call_output", "output": [["type": "input_image", "detail": "original"]]]
        #expect(RequestBuilder.downgradeImageDetail(item)["output"]?[0]?["detail"]?.stringValue == "high")
    }

    @Test func replayableKeepsReasoningAndCallsOnly() {
        let out: [JSONValue] = [
            ["type": "reasoning", "id": "rs_1", "encrypted_content": "abc", "summary": [], "status": "completed"],
            ["type": "reasoning", "id": "rs_2", "summary": []],
            ["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "run", "arguments": "{}", "status": "completed"],
            ["type": "message", "id": "msg_1", "role": "assistant", "content": [["type": "output_text", "text": "hi", "annotations": []]]],
        ]
        let r = RequestBuilder.replayable(out)
        #expect(r.count == 3)
        #expect(r[0]["encrypted_content"]?.stringValue == "abc")
        #expect(r[0]["status"] == nil)
        #expect(r[1]["id"]?.stringValue == "fc_1")
        #expect(r[1]["call_id"]?.stringValue == "call_1")
        #expect(r[2]["role"]?.stringValue == "assistant")
    }
}

@Suite("Streaming event decoding")
struct EventDecoderTests {
    @Test func functionCallStream() {
        var d = EventDecoder()
        var events: [DecodedEvent] = []
        let raw: [JSONValue] = [
            ["type": "response.created", "response": ["id": "resp_1"]],
            ["type": "response.output_item.added", "item": ["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "run", "arguments": ""]],
            ["type": "response.function_call_arguments.delta", "item_id": "fc_1", "delta": "{\"commands\":\"on o1\\n"],
            ["type": "response.function_call_arguments.delta", "item_id": "fc_1", "delta": "done \\\"ok\\\"\"}"],
            ["type": "response.function_call_arguments.done", "item_id": "fc_1", "arguments": "{\"commands\":\"on o1\\ndone \\\"ok\\\"\"}"],
            ["type": "response.output_item.done", "item": ["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "run", "arguments": "{}"]],
            ["type": "response.completed", "response": [
                "id": "resp_1", "service_tier": "default",
                "usage": ["input_tokens": 9000, "input_tokens_details": ["cached_tokens": 8000], "output_tokens": 30, "output_tokens_details": ["reasoning_tokens": 0]],
                "output": [["type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "run", "arguments": "{}"]],
            ]],
        ]
        for r in raw { events += d.decode(r) }
        let model = events.compactMap { if case .model(let m) = $0 { return m } else { return nil } }
        #expect(model.first == .functionCallStarted(callID: "call_1", name: "run"))
        let deltas = model.compactMap { if case .functionArgumentsDelta(_, let s) = $0 { return s } else { return nil } }
        #expect(deltas.count == 2)
        let dones = model.filter { if case .functionCallDone = $0 { return true } else { return false } }
        #expect(dones.count == 1, "the call is reported once")
        guard case .completed(_, let summary)? = events.last else {
            Issue.record("no completion")
            return
        }
        #expect(summary.usage.inputTokens == 9000)
        #expect(summary.usage.cachedInputTokens == 8000)
        #expect(summary.functionCalls.count == 1)
    }

    @Test func errorsAndIncomplete() {
        var d = EventDecoder()
        if case .failure(let code, _, let param, _)? = d.decode(["type": "error", "error": ["code": "previous_response_not_found", "message": "x", "param": "previous_response_id"]]).first {
            #expect(code == "previous_response_not_found")
            #expect(param == "previous_response_id")
        } else {
            Issue.record("expected failure")
        }
        if case .incomplete(let reason, _)? = d.decode(["type": "response.incomplete", "response": ["incomplete_details": ["reason": "max_output_tokens"]]]).first {
            #expect(reason == "max_output_tokens")
        } else {
            Issue.record("expected incomplete")
        }
    }

    @Test func sseParser() {
        var p = SSEParser()
        #expect(p.feed(line: "event: response.created") == nil)
        #expect(p.feed(line: "data: {\"a\":1}") == nil)
        #expect(p.feed(line: "") == "{\"a\":1}")
        #expect(p.feed(line: ": keep-alive") == nil)
    }

    @Test func keyRedaction() {
        // A made-up key for the redaction test, not a credential.
        #expect(APIKeyStore.redacted("sk-proj-abcdefghijklmnop1234") == "sk-…1234") // secret-scan: allow
        #expect(!APIKeyStore.redacted("sk-proj-abcdefghijklmnop1234").contains("abcdef")) // secret-scan: allow
    }
}

@Suite("Per-call priority")
struct PerCallPriorityTests {
    @Test func firstCallAsksForPriorityOnlyWhenAsked() {
        var config = OpenAIConfig()
        config.fastTier = false
        let first = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(priority: true), config: config, dropped: [])
        #expect(first["service_tier"]?.stringValue == "priority")
        let later = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(), config: config, dropped: [])
        #expect(later["service_tier"] == nil)
        let refused = RequestBuilder.body(input: [], previousResponseID: nil, options: TurnOptions(priority: true), config: config, dropped: [.serviceTier])
        #expect(refused["service_tier"] == nil)
    }
}

@Suite("Model-call priority on the link (M2)")
struct LinkCallPriorityTests {
    @Test("The Gate's calls are the listening path's")
    func gateCallsAreVoice() async {
        let link = DelayedGateLink([.milliseconds(10)])
        let input = GateModelInput(utterance: "open my calendar", tasks: [], openQuestion: nil, frontApp: nil, windowTitle: nil, engaged: false)
        _ = await CloudGateClassifier(link: link).classify(input)
        #expect(link.callers.withLock { $0 } == [.voice])
    }
}

/// A link whose one-shot answers come after scripted delays, call by call.
final class DelayedGateLink: ModelLink, @unchecked Sendable {
    let delays: [Duration]
    let calls = Mutex(0)
    /// Whose each call was.
    let callers = Mutex<[CallPriority]>([])
    init(_ delays: [Duration]) { self.delays = delays }
    func reset(lane: Lane, prefix: [InputEntry]) async {}
    func warmUp(lane: Lane, options: TurnOptions) async -> WarmUpResult { WarmUpResult() }
    func startTurn(lane: Lane, entries: [InputEntry], options: TurnOptions) async throws -> ModelTurn { throw CancellationError() }
    func shutdown() async {}
    func oneShot(instructions: String, input: [InputEntry], jsonSchema: JSONValue?, options: TurnOptions) async throws -> OneShotResult {
        callers.withLock { $0.append(options.caller) }
        let i = calls.withLock { c -> Int in c += 1; return c - 1 }
        try await Task.sleep(for: delays[min(i, delays.count - 1)])
        return OneShotResult(text: #"{"for_fasty":"yes"}"#, usage: Usage())
    }
}

@Suite("The Gate's cloud call")
struct CloudGateHedgeTests {
    let input = GateModelInput(utterance: "open my calendar", tasks: [], openQuestion: nil, frontApp: nil, windowTitle: nil, engaged: false)

    @Test("A slow first reply: the second request answers")
    func aSecondRequestAnswersASlowFirst() async {
        let link = DelayedGateLink([.seconds(4), .milliseconds(200)])
        let hedged = Mutex<Bool?>(nil)
        let c = CloudGateClassifier(link: link, hedgeAfter: .milliseconds(1000), onAnswer: { _, h, _ in hedged.withLock { $0 = h } })
        let start = ContinuousClock.now
        let out = await c.classify(input)
        #expect(out == .yes)
        #expect(ContinuousClock.now - start < .milliseconds(2000))  // the first reply would take 4 s
        #expect(hedged.withLock { $0 } == true)
        #expect(link.calls.withLock { $0 } == 2)
    }

    @Test("The second request goes out at the measured slow answer, not at 1 s")
    func theBackupWaitsForASlowAnswer() async {
        let link = DelayedGateLink([.milliseconds(1500)])
        let out = await CloudGateClassifier(link: link).classify(input)
        #expect(out == .yes)
        #expect(link.calls.withLock { $0 } == 1)
    }

    @Test("A guess dropped while waiting is traced as cancelled, not timeout")
    func aDroppedGuessIsCancelled() async {
        let link = DelayedGateLink([.seconds(5)])
        let why = Mutex<String?>(nil)
        let c = CloudGateClassifier(link: link, onFailure: { w in why.withLock { $0 = w } })
        let input = self.input
        let call = Task { await c.classify(input) }
        try? await Task.sleep(for: .milliseconds(150))
        call.cancel()
        #expect(await call.value == nil)
        #expect(why.withLock { $0 } == "cancelled")
    }

    @Test("A first request that stalls: the second, sent at the measured slow answer, still has time to answer")
    func aStalledFirstRequestIsAnsweredByTheSecond() async {
        // 23 Dec 14:21: the first request never answered; the backup went at 2.2 s into a 2.5 s
        // budget and the request was dropped as "model failed".
        // The backup has 1.3 s after it goes. Its reply here takes 0.9 s: three times what the
        // old budget left it, and far enough from the limit that timer jitter decides nothing.
        let link = DelayedGateLink([.seconds(10), .milliseconds(900)])
        let why = Mutex<String?>(nil)
        let out = await CloudGateClassifier(link: link, onFailure: { w in why.withLock { $0 = w } }).classify(input)
        #expect(out == .yes)
        #expect(why.withLock { $0 } == nil)
        #expect(link.calls.withLock { $0 } == 2)
    }

    @Test("A quick reply: no second request")
    func aQuickReplySendsOne() async {
        let link = DelayedGateLink([.milliseconds(150)])
        let out = await CloudGateClassifier(link: link).classify(input)
        #expect(out == .yes)
        try? await Task.sleep(for: .milliseconds(1100))
        #expect(link.calls.withLock { $0 } == 1)
    }

    @Test("Both slow: nothing after the budget")
    func bothSlowEndsAtTheBudget() async {
        let link = DelayedGateLink([.seconds(5)])
        let why = Mutex<String?>(nil)
        let start = ContinuousClock.now
        let out = await CloudGateClassifier(link: link, budget: .milliseconds(1500), onFailure: { w in why.withLock { $0 = w } }).classify(input)
        #expect(out == nil)
        #expect(ContinuousClock.now - start < .milliseconds(2500))  // the reply would take 5 s
        #expect(why.withLock { $0 } == "timeout")
    }
}
