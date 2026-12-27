import FastyCore
import FastyPlatform
import Foundation

/// What a decoded server event means for the link.
public enum DecodedEvent: Sendable, Equatable {
    case model(ModelEvent)
    case responseCreated(id: String)
    /// The response completed: output items to commit, plus the summary.
    case completed(output: [JSONValue], summary: TurnSummary)
    case incomplete(reason: String, usage: Usage?)
    case failure(code: String?, message: String, param: String?, status: Int?)
    case ignored
}

/// Turns Responses API streaming events into harness events (plan 4.4). One instance per
/// response. Pure and synchronous, so it is easy to test.
public struct EventDecoder: Sendable {
    private var itemToCall: [String: String] = [:]
    private var callNames: [String: String] = [:]
    private var calls: [FunctionCall] = []
    private var doneCalls: Set<String> = []
    private var text = ""
    private var refusal = ""
    private let sentAt: MonoInstant
    private var firstEventAt: MonoInstant?

    public init(sentAt: MonoInstant = .now) {
        self.sentAt = sentAt
    }

    public static func usage(from j: JSONValue?) -> Usage? {
        guard let j, case .object = j else { return nil }
        return Usage(inputTokens: j["input_tokens"]?.intValue ?? 0,
                     cachedInputTokens: j["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0,
                     outputTokens: j["output_tokens"]?.intValue ?? 0,
                     reasoningTokens: j["output_tokens_details"]?["reasoning_tokens"]?.intValue ?? 0)
    }

    public mutating func decode(_ event: JSONValue) -> [DecodedEvent] {
        guard let type = event["type"]?.stringValue else { return [.ignored] }
        if firstEventAt == nil, type.hasPrefix("response.output") || type.hasPrefix("response.function_call") {
            firstEventAt = .now
        }
        switch type {
        case "response.created", "response.in_progress":
            if let id = event["response"]?["id"]?.stringValue { return [.responseCreated(id: id)] }
            return [.ignored]

        case "response.output_item.added":
            guard let item = event["item"], item["type"]?.stringValue == "function_call" else { return [.ignored] }
            let callID = item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? UUID().uuidString
            let name = item["name"]?.stringValue ?? ""
            if let itemID = item["id"]?.stringValue { itemToCall[itemID] = callID }
            callNames[callID] = name
            return [.model(.functionCallStarted(callID: callID, name: name))]

        case "response.function_call_arguments.delta":
            let itemID = event["item_id"]?.stringValue ?? ""
            guard let callID = itemToCall[itemID] ?? (itemToCall.count == 1 ? itemToCall.values.first : nil),
                  let delta = event["delta"]?.stringValue else { return [.ignored] }
            return [.model(.functionArgumentsDelta(callID: callID, delta: delta))]

        case "response.function_call_arguments.done":
            let itemID = event["item_id"]?.stringValue ?? ""
            guard let callID = itemToCall[itemID] ?? (itemToCall.count == 1 ? itemToCall.values.first : nil) else { return [.ignored] }
            let call = FunctionCall(callID: callID, name: event["name"]?.stringValue ?? callNames[callID] ?? "",
                                    arguments: event["arguments"]?.stringValue ?? "")
            return finishCall(call)

        case "response.output_item.done":
            guard let item = event["item"], item["type"]?.stringValue == "function_call" else { return [.ignored] }
            let callID = item["call_id"]?.stringValue ?? ""
            let call = FunctionCall(callID: callID, name: item["name"]?.stringValue ?? "", arguments: item["arguments"]?.stringValue ?? "")
            return finishCall(call)

        case "response.output_text.delta":
            guard let d = event["delta"]?.stringValue else { return [.ignored] }
            text += d
            return [.model(.textDelta(d))]

        case "response.refusal.delta":
            // A refusal is shown to the user as the model's reply (plan 11).
            refusal += event["delta"]?.stringValue ?? ""
            return [.ignored]

        case "response.completed":
            let r = event["response"] ?? [:]
            let output = r["output"]?.arrayValue ?? []
            // Pick up any function calls the stream did not report on their own.
            var extra: [DecodedEvent] = []
            for item in output where item["type"]?.stringValue == "function_call" {
                let call = FunctionCall(callID: item["call_id"]?.stringValue ?? "", name: item["name"]?.stringValue ?? "",
                                        arguments: item["arguments"]?.stringValue ?? "")
                if !doneCalls.contains(call.callID) {
                    if callNames[call.callID] == nil { extra.append(.model(.functionCallStarted(callID: call.callID, name: call.name))) }
                    extra += finishCall(call)
                }
            }
            if text.isEmpty {
                for item in output where item["type"]?.stringValue == "message" {
                    for c in item["content"]?.arrayValue ?? [] {
                        text += c["text"]?.stringValue ?? ""
                        if c["type"]?.stringValue == "refusal", refusal.isEmpty { refusal = c["refusal"]?.stringValue ?? "" }
                    }
                }
            }
            if text.isEmpty, !refusal.isEmpty { text = "The model declined: " + refusal }
            let summary = TurnSummary(
                responseID: r["id"]?.stringValue ?? "", usage: Self.usage(from: r["usage"]) ?? Usage(),
                serviceTier: r["service_tier"]?.stringValue, text: text, functionCalls: calls,
                timeToFirstEvent: firstEventAt.map { seconds(from: sentAt, to: $0) })
            return extra + [.completed(output: output, summary: summary)]

        case "response.incomplete":
            let r = event["response"]
            var reason = r?["incomplete_details"]?["reason"]?.stringValue ?? "incomplete"
            if !refusal.isEmpty { reason += " (the model declined: \(refusal.prefix(300)))" }
            return [.incomplete(reason: reason, usage: Self.usage(from: r?["usage"]))]

        case "response.failed":
            let e = event["response"]?["error"]
            return [.failure(code: e?["code"]?.stringValue, message: e?["message"]?.stringValue ?? "the response failed", param: nil, status: nil)]

        case "error":
            let e = event["error"] ?? event
            return [.failure(code: e["code"]?.stringValue ?? e["type"]?.stringValue, message: e["message"]?.stringValue ?? "error",
                             param: e["param"]?.stringValue, status: event["status"]?.intValue ?? e["status"]?.intValue)]

        default:
            return [.ignored]
        }
    }

    private mutating func finishCall(_ call: FunctionCall) -> [DecodedEvent] {
        guard !doneCalls.contains(call.callID) else { return [.ignored] }
        doneCalls.insert(call.callID)
        calls.append(call)
        return [.model(.functionCallDone(call))]
    }
}

/// Incremental parser for `text/event-stream` bodies.
public struct SSEParser: Sendable {
    private var buffer = ""
    private var dataLines: [String] = []

    public init() {}

    /// Feed one line (without its newline). Returns a complete event's data, if this line ended one.
    public mutating func feed(line: String) -> String? {
        let l = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if l.isEmpty {
            guard !dataLines.isEmpty else { return nil }
            let data = dataLines.joined(separator: "\n")
            dataLines = []
            return data
        }
        if l.hasPrefix(":") { return nil }
        if l.hasPrefix("data:") {
            var v = String(l.dropFirst(5))
            if v.hasPrefix(" ") { v.removeFirst() }
            dataLines.append(v)
        }
        return nil
    }

    public mutating func finish() -> String? {
        feed(line: "")
    }
}
