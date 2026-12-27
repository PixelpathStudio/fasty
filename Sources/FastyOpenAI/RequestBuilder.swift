import FastyCore
import FastyPlatform
import Foundation

/// Settings for the Responses API (plan 4.2).
public struct OpenAIConfig: Sendable, Equatable {
    public var model = "gpt-6.1-terra"
    public var baseURL = URL(string: "https://api.openai.com/v1")!
    /// Use WebSocket mode for chained lanes. Falls back to HTTP streaming if the socket fails.
    public var useWebSocket = true
    /// Priority processing ("fast" tier). Costs twice the standard rate.
    public var fastTier = false
    public var verbosity = "low"
    /// Room for a script and for a final answer of several paragraphs in `done` (SMART_DESIGN_PLAN
    /// 5.8: an explanation is not cut to a sentence).
    public var maxOutputTokens = 4096
    /// One per session (plan 4.2). The link replaces the default with a fresh key at start.
    public var promptCacheKey = "fasty-actor-v1"
    /// `service_tier` value when the fast tier is on. The plan names "fast"; if the API rejects it,
    /// the link retries once with "priority" (decision D6).
    public var fastTierValue = "fast"
    /// `prompt_cache_options.ttl` (plan 4.2): sessions are interactive, so 30 minutes.
    public var promptCacheTTL = "30m"
    /// `image.context_compression`, set explicitly and never "auto" (plan 4.2). The API accepts
    /// auto, enabled or disabled; "none" was rejected with a 400 and broke the cloud gate (19 Dec).
    public var imageContextCompression = "disabled"
    /// Image detail for screenshots. "original" keeps exact coordinates (plan 5.4).
    public var imageDetail = "original"
    public var organization: String?
    public var project: String?
    public init() {}
}

/// The parameters the client may drop once, visibly, when the API rejects them (decision D6).
public enum DroppableParameter: String, Sendable, CaseIterable {
    case serviceTier = "service_tier"
    case verbosity = "text.verbosity"
    case include
    case promptCacheKey = "prompt_cache_key"
    case reasoning = "reasoning.effort"
    case maxOutputTokens = "max_output_tokens"
    /// `detail: "original"` on images; replaced by "high" when rejected.
    case imageDetail = "detail"
    case promptCacheOptions = "prompt_cache_options"
    /// The marks inside the input that say where a prefix is written to the cache; without them
    /// the API's own breakpoint, at each call's end, is the only one.
    case promptCacheBreakpoint = "prompt_cache_breakpoint"
    case imageCompression = "image"
}

/// Pure functions that turn harness entries into Responses API JSON.
public enum RequestBuilder {
    public static let runToolName = "run"

    /// The `run` function tool. Identical bytes in every request (plan 4.2).
    public static let runTool: JSONValue = [
        "type": "function",
        "name": .string(runToolName),
        "description": .string(Prompts.runToolDescription),
        "strict": true,
        "parameters": [
            "type": "object",
            "properties": [
                "commands": ["type": "string", "description": "FCL script, one command per line, starting with `on oN`."],
            ],
            "required": ["commands"],
            "additionalProperties": false,
        ],
    ]

    /// `breakpoint`: the request up to the end of this text is written to the prompt cache, so
    /// a later request with the same start reads it whatever follows (L17).
    public static func text(_ t: String, breakpoint: Bool = false) -> JSONValue {
        guard breakpoint else { return ["type": "input_text", "text": .string(t)] }
        return ["type": "input_text", "text": .string(t), "prompt_cache_breakpoint": ["mode": "explicit"]]
    }

    /// The item without its breakpoints (used once the API has rejected them).
    static func withoutBreakpoints(_ item: JSONValue) -> JSONValue {
        switch item {
        case .object(var o):
            o.removeValue(forKey: DroppableParameter.promptCacheBreakpoint.rawValue)
            for (k, v) in o where k == "content" || k == "output" { o[k] = withoutBreakpoints(v) }
            return .object(o)
        case .array(let a): return .array(a.map(withoutBreakpoints))
        default: return item
        }
    }

    public static func image(_ img: EncodedImage, detail: String) -> JSONValue {
        ["type": "input_image", "image_url": .string(img.dataURL), "detail": .string(detail)]
    }

    /// Wire items for one entry.
    public static func items(for entry: InputEntry, config: OpenAIConfig) -> [JSONValue] {
        switch entry {
        case .developer(let t):
            // The instructions are the same in every request that has them: each one's end is a
            // breakpoint, so facts that change leave the prompt before them cached.
            return [["role": "developer", "content": [text(t, breakpoint: true)]]]
        case .user(let t):
            return [["role": "user", "content": [text(t)]]]
        case .toolOutput(let callID, let t, let images):
            return [functionOutput(callID: callID, text: t, images: images, config: config)]
        case .material(let t, let images):
            // A call with no tools has no tool output to carry a picture: the material goes as
            // one input message, its text first.
            return [["role": "user", "content": .array([text(t)] + images.map { image($0, detail: config.imageDetail) })]]
        case .syntheticObservation(let callID, let t, let images):
            let args = JSONValue.object(["commands": "look"]).canonicalString()
            return [
                ["type": "function_call", "call_id": .string(callID), "name": .string(runToolName), "arguments": .string(args)],
                functionOutput(callID: callID, text: t, images: images, config: config),
            ]
        }
    }

    static func functionOutput(callID: String, text t: String, images: [EncodedImage], config: OpenAIConfig) -> JSONValue {
        if images.isEmpty {
            return ["type": "function_call_output", "call_id": .string(callID), "output": .string(t)]
        }
        var content: [JSONValue] = [text(t)]
        content += images.map { image($0, detail: config.imageDetail) }
        return ["type": "function_call_output", "call_id": .string(callID), "output": .array(content)]
    }

    /// Output items from a completed response, prepared for replay with `store: false`.
    /// Reasoning items keep their encrypted content; server-side ids of other items are removed
    /// because nothing is stored on the server.
    public static func replayable(_ output: [JSONValue]) -> [JSONValue] {
        output.compactMap { item in
            guard case .object(var o) = item else { return nil }
            let type = o["type"]?.stringValue ?? ""
            switch type {
            case "reasoning":
                guard o["encrypted_content"]?.stringValue != nil else { return nil }
                o.removeValue(forKey: "status")
                return .object(o)
            case "function_call":
                // Item ids are kept: with store=false the API pairs each reasoning item with the
                // item that followed it by id.
                var call: [String: JSONValue] = ["type": "function_call", "call_id": o["call_id"] ?? "", "name": o["name"] ?? "",
                                                 "arguments": o["arguments"] ?? ""]
                if let id = o["id"] { call["id"] = id }
                return .object(call)
            case "message":
                let content = (o["content"]?.arrayValue ?? []).compactMap { c -> JSONValue? in
                    guard let t = c["text"]?.stringValue else { return nil }
                    return ["type": "output_text", "text": .string(t), "annotations": []]
                }
                var m: [String: JSONValue] = ["type": "message", "role": "assistant", "content": .array(content)]
                if let id = o["id"] { m["id"] = id }
                return .object(m)
            default:
                return nil
            }
        }
    }

    /// The request body (without `stream`, which the transport adds). The output limit, the
    /// answer length, the thinking level, the cache key and the answer's shape are the call's own
    /// (`options`) where it sets them (SMART_DESIGN_PLAN 5.2).
    public static func body(input: [JSONValue], previousResponseID: String?, options: TurnOptions,
                            config: OpenAIConfig, dropped: Set<DroppableParameter>, tools: Bool = true,
                            jsonSchema: JSONValue? = nil, cacheKey: String? = nil) -> [String: JSONValue] {
        var b: [String: JSONValue] = [
            "model": .string(config.model),
            "input": .array(dropped.contains(.promptCacheBreakpoint) ? input.map(withoutBreakpoints) : input),
            "store": false,
        ]
        if let previousResponseID { b["previous_response_id"] = .string(previousResponseID) }
        if tools {
            b["tools"] = [runTool]
            b["tool_choice"] = "auto"
            b["parallel_tool_calls"] = false
        }
        if !dropped.contains(.reasoning) { b["reasoning"] = ["effort": .string(options.reasoningEffort)] }
        var textOpts: [String: JSONValue] = [:]
        if !dropped.contains(.verbosity) { textOpts["verbosity"] = .string(options.verbosity ?? config.verbosity) }
        if let jsonSchema = jsonSchema ?? options.jsonSchema {
            textOpts["format"] = ["type": "json_schema", "name": "answer", "strict": true, "schema": jsonSchema]
        }
        if !textOpts.isEmpty { b["text"] = .object(textOpts) }
        if !dropped.contains(.include) { b["include"] = ["reasoning.encrypted_content"] }
        if !dropped.contains(.promptCacheKey) { b["prompt_cache_key"] = .string(options.cacheKey ?? cacheKey ?? config.promptCacheKey) }
        if !dropped.contains(.promptCacheOptions) { b["prompt_cache_options"] = ["ttl": .string(config.promptCacheTTL)] }
        if !dropped.contains(.imageCompression) { b["image"] = ["context_compression": .string(config.imageContextCompression)] }
        if config.fastTier, !dropped.contains(.serviceTier) {
            b["service_tier"] = .string(config.fastTierValue)
        } else if options.priority, !dropped.contains(.serviceTier) {
            b["service_tier"] = "priority"
        }
        if !dropped.contains(.maxOutputTokens) { b["max_output_tokens"] = .number(Double(options.maxOutputTokens ?? config.maxOutputTokens)) }
        return b
    }

    /// Which droppable parameter a 400 error names, if any.
    /// Replace `detail: "original"` on images with "high" (used once the API has rejected it).
    public static func downgradeImageDetail(_ item: JSONValue) -> JSONValue {
        switch item {
        case .object(var o):
            if o["type"]?.stringValue == "input_image", o["detail"]?.stringValue == "original" { o["detail"] = "high" }
            for (k, v) in o where k == "content" || k == "output" { o[k] = downgradeImageDetail(v) }
            return .object(o)
        case .array(let a):
            return .array(a.map(downgradeImageDetail))
        default:
            return item
        }
    }

    public static func droppable(fromError error: JSONValue?) -> DroppableParameter? {
        guard let error else { return nil }
        let param = error["param"]?.stringValue ?? ""
        let message = (error["message"]?.stringValue ?? "").lowercased()
        // Named by its place in the input ("input[0].content[0].prompt_cache_breakpoint").
        let mark = DroppableParameter.promptCacheBreakpoint
        if param.contains(mark.rawValue) || message.contains(mark.rawValue) { return mark }
        for p in DroppableParameter.allCases {
            let key = p.rawValue
            if param == key || param.hasPrefix(key) { return p }
            if message.contains("'\(key)'") || message.contains("\"\(key)\"") || message.contains("unknown parameter: \(key)") {
                return p
            }
        }
        if param == "text" || message.contains("verbosity") { return .verbosity }
        if param.hasPrefix("prompt_cache_options") || message.contains("prompt_cache_options") { return .promptCacheOptions }
        if param.hasPrefix("image.") || param == "image" || message.contains("context_compression") { return .imageCompression }
        // "Invalid value: 'none'. Supported values are: 'auto', 'enabled', and 'disabled'." with no
        // param named: that list is the image compression setting's.
        if message.contains("invalid value"), message.contains("'enabled'"), message.contains("'disabled'") { return .imageCompression }
        if param.hasSuffix(".detail") || (message.contains("detail") && message.contains("original")) { return .imageDetail }
        if message.contains("service_tier") || message.contains("service tier") { return .serviceTier }
        return nil
    }
}
