import FastyCore
import Foundation

/// Trimming a conversation that carries no screens (a task's thinker): when it fills, the
/// oldest whole turns go and one short note of what they did is added after the head. The head
/// (the prefix and the notes of earlier trims) stays byte-identical, so the cached prefix
/// survives; the turns that stay are untouched, with their reasoning. No model call, nothing
/// invented. The hands' conversation is not trimmed this way: it keeps every script in a short
/// form and one screen (`ChainMemory`).
public enum ContextTrim {
    /// The latest turns that always stay whole.
    public static let keptTurns = 2
    /// Each line of the note, and the note as a whole, at most this long.
    static let lineLimit = 300
    static let noteLimit = 3000
    public static let notePrefix = "harness: earlier steps were dropped to save room; later observations show the screen as it is now. What they did:"

    /// Trims `items` (Responses API input items) whose first `head` items stay as they are.
    /// Drops the oldest turns after the head until the chain is at most `keepShare` of its size
    /// (always keeping the last `keptTurns`), and puts one note in their place right after the
    /// head. The new head is `head + 1` when anything was dropped.
    public static func trim(_ items: [JSONValue], head: Int, keepShare: Double) -> (items: [JSONValue], result: TrimResult) {
        let before = chars(items)
        let head = min(max(0, head), items.count)
        // A turn starts where the model's output starts: its first reasoning, call or answer
        // after an input. Cutting there keeps every call with its output and its reasoning.
        let starts = (head..<items.count).filter { i in
            isModelOutput(items[i]) && (i == head || !isModelOutput(items[i - 1]))
        }
        // Cutting at a turn's start drops every turn before it; the last `keptTurns` stay.
        let cuts = starts.count > keptTurns ? Array(starts[1...(starts.count - keptTurns)]) : []
        let target = Double(before) * keepShare
        let headChars = chars(Array(items[..<head]))
        var cut: Int?
        for s in cuts {
            cut = s
            if Double(headChars + chars(Array(items[s...]))) <= target { break }
        }
        guard let cut, cut > head else { return (items, TrimResult(charsBefore: before, charsAfter: before, imagesRemoved: 0, turnsDropped: 0)) }
        let dropped = Array(items[head..<cut])
        let out = Array(items[..<head]) + [note(for: dropped)] + Array(items[cut...])
        let turns = starts.filter { $0 < cut }.count
        return (out, TrimResult(charsBefore: before, charsAfter: chars(out), imagesRemoved: dropped.reduce(0) { $0 + outputText($1["output"]).1 },
                                turnsDropped: max(1, turns)))
    }

    static func isModelOutput(_ item: JSONValue) -> Bool {
        switch item["type"]?.stringValue {
        case "reasoning", "function_call": true
        case "message": item["role"]?.stringValue == "assistant"
        default: item["type"] == nil && item["role"]?.stringValue == "assistant"
        }
    }

    /// One note for the dropped items: what you said, what ran and its results, not the screens.
    static func note(for dropped: [JSONValue]) -> JSONValue {
        var lines: [String] = []
        for item in dropped {
            let type = item["type"]?.stringValue
            if type == "function_call" {
                let args = item["arguments"]?.stringValue.flatMap { (try? JSONValue.parse($0))?["commands"]?.stringValue } ?? ""
                let script = args.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "; ")
                if !script.isEmpty { lines.append("ran: " + clip(script)) }
            } else if type == "function_call_output" {
                let results = resultsHead(outputText(item["output"]).0)
                if !results.isEmpty { lines.append(clip(results)) }
            } else if item["role"]?.stringValue == "user" {
                let text = (item["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: " ")
                if !text.isEmpty { lines.append("user: " + clip(text)) }
            }
        }
        var body = lines.joined(separator: "\n")
        if body.count > noteLimit { body = "…" + String(body.suffix(noteLimit)) }
        let text = notePrefix + (body.isEmpty ? "" : "\n" + body)
        return ["role": "developer", "content": [["type": "input_text", "text": .string(text)]]]
    }

    /// The results before an output's observation (`obs oN …`), on one line.
    static func resultsHead(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let end = lines.firstIndex { $0.hasPrefix("obs o") } ?? lines.count
        return lines[..<end].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "results:" }.joined(separator: "; ")
    }

    static func clip(_ s: String) -> String { s.count <= lineLimit ? s : String(s.prefix(lineLimit)) + "…" }

    static func outputText(_ v: JSONValue?) -> (String, Int) {
        if let s = v?.stringValue { return (s, 0) }
        let parts = v?.arrayValue ?? []
        let text = parts.compactMap { $0["type"]?.stringValue == "input_text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
        return (text, parts.filter { $0["type"]?.stringValue == "input_image" }.count)
    }

    /// Text size, images left out (they are counted apart, as the model counts them).
    static func chars(_ items: [JSONValue]) -> Int {
        items.reduce(0) { $0 + withoutImages($1).canonicalString().count }
    }

    static func withoutImages(_ v: JSONValue) -> JSONValue {
        switch v {
        case .object(let o):
            if o["type"]?.stringValue == "input_image" { return ["type": "input_image"] }
            return .object(o.mapValues(withoutImages))
        case .array(let a): return .array(a.map(withoutImages))
        default: return v
        }
    }
}
