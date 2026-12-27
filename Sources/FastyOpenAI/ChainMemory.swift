import FastyCore
import Foundation

/// What a lane's chain keeps of the turns before the newest (SECOND_RUN_PLAN 3.B; L17). It makes
/// no model call and invents nothing. A pass leaves:
///
/// - **One screen.** The newest full look and the changes-only looks after it are kept whole.
///   Every look before that full one is stale: it is cut to its first line
///   (`HistoryForm.stub`). A chain with no full look yet is left as it is.
/// - **One picture.** Only the newest result keeps its pictures.
/// - **Every script and its outcome.** The model's call (its script) always stays. Every result
///   but the newest is put in its short form (`HistoryForm.short`): each outcome on a line, a
///   long detail cut, the harness's own lines whole. A failure or a refusal is an outcome like
///   any other and stays.
/// - Reasoning of the turns before the full look goes with their looks; their calls and
///   answers then lose the item ids that tied them to it. The newest turn keeps its own.
///
/// The order of what is sent is never changed and nothing is put in before an item that stays:
/// an item is either left byte-identical or shortened in place, once.
///
/// **When a pass is made** (`settle`). The prompt cache is written only at breakpoints, and a
/// call's own breakpoint is the end of its newest result. A pass after every call rewrote just
/// that result, so the next call found nothing it could read but the fixed prompt: the whole
/// history was paid for in full on every call. So stale looks and pictures stay in place until
/// what a pass would drop reaches `staleTokens`. Until then each call is the one before it with
/// items added, and reads all of that from the cache. At the bound everything stale goes at
/// once, and a breakpoint is put at the end of what no later pass changes, so the call after
/// the next pass reads up to there.
public enum ChainMemory {
    /// About how many tokens a picture of a window costs, and how many characters of a look
    /// make one: only to tell when a pass is worth its price.
    static let pictureTokens = 1_600
    static let charactersPerToken = 3

    /// The chain after a turn was committed: unchanged while what is stale in it is under
    /// `staleTokens`, else after one pass (`compact`), with the breakpoint for the passes to
    /// come. Returns the index of the first item that changed, or nil when nothing did.
    public static func settle(_ items: [JSONValue], head: Int, staleTokens: Int) -> (items: [JSONValue], firstChanged: Int?) {
        let pass = compact(items, head: head)
        guard let first = pass.firstChanged else { return (items, nil) }
        guard weight(items, from: head) - weight(pass.items, from: head) >= staleTokens else { return (items, nil) }
        var out = pass.items
        guard let last = settledEnd(out, head: head), let marked = markedOutput(out[last]) else { return (out, first) }
        out[last] = marked
        return (out, min(first, last))
    }

    /// The last result no later pass changes: the one before the newest full look, since that
    /// look and the changes after it are cut when the next full one arrives.
    static func settledEnd(_ items: [JSONValue], head: Int) -> Int? {
        let outputs = (min(max(0, head), items.count)..<items.count).filter { items[$0]["type"]?.stringValue == "function_call_output" }
        guard let newest = outputs.last else { return nil }
        let base = outputs.last {
            let p = HistoryForm.parts(of: text(of: items[$0]).text)
            return p.screen != nil && p.full
        }
        return outputs.last { $0 < (base ?? newest) }
    }

    /// A result of text alone with a cache breakpoint at its end.
    static func markedOutput(_ item: JSONValue) -> JSONValue? {
        let t = text(of: item)
        guard t.images == 0, var o = item.objectValue else { return nil }
        o["output"] = .array([RequestBuilder.text(t.text, breakpoint: true)])
        return .object(o)
    }

    /// The rough size in tokens of the items after the head.
    static func weight(_ items: [JSONValue], from head: Int) -> Int {
        items.dropFirst(max(0, head)).reduce(0) { sum, item in
            switch item["type"]?.stringValue {
            case "function_call_output":
                let t = text(of: item)
                return sum + t.text.count / charactersPerToken + t.images * pictureTokens
            case "reasoning":
                // Its encrypted form is longer than what it counts as.
                return sum + (item["encrypted_content"]?.stringValue?.count ?? 0) / (2 * charactersPerToken)
            default:
                return sum
            }
        }
    }

    /// Shortens `items` (Responses API input items) in place. The first `head` items (the
    /// prompt) are never looked at. Returns the items and the index of the first one that
    /// changed, or nil when nothing did.
    public static func compact(_ items: [JSONValue], head: Int) -> (items: [JSONValue], firstChanged: Int?) {
        var out = items
        var first: Int?
        let head = min(max(0, head), items.count)
        let outputs = (head..<items.count).filter { items[$0]["type"]?.stringValue == "function_call_output" }
        guard let newest = outputs.last else { return (items, nil) }
        let texts = outputs.map { text(of: items[$0]) }
        let parts = texts.map { HistoryForm.parts(of: $0.text) }
        // The newest full look: every look before it is stale.
        let base = outputs.indices.last { parts[$0].screen != nil && parts[$0].full }.map { outputs[$0] }
        for (n, i) in outputs.enumerated() where i != newest {
            let p = parts[n]
            var kept = HistoryForm.short(p.kept)
            if let screen = p.screen {
                let stale = base.map { i < $0 } ?? false
                kept = HistoryForm.result(outcomes: kept, screen: stale ? HistoryForm.stub(for: screen) : screen)
            }
            guard kept != texts[n].text || texts[n].images > 0 else { continue }
            var item = items[i].objectValue ?? [:]
            item["output"] = .string(kept)
            out[i] = .object(item)
            first = min(first ?? i, i)
        }
        // What the model thought before a look that is gone goes with it. The newest turn (the
        // script the newest result answers, and what was thought for it) is never touched.
        if let base {
            let asked = items[newest]["call_id"]?.stringValue
            var turn = (head..<newest).last { items[$0]["type"]?.stringValue == "function_call" && items[$0]["call_id"]?.stringValue == asked } ?? newest
            if turn > head, items[turn - 1]["type"]?.stringValue == "reasoning" { turn -= 1 }
            var remove: [Int] = []
            for i in head..<min(base, turn) {
                let type = items[i]["type"]?.stringValue
                if type == "reasoning" {
                    remove.append(i)
                } else if type == "function_call" || type == "message", var o = out[i].objectValue, o["id"] != nil {
                    o.removeValue(forKey: "id")
                    out[i] = .object(o)
                    first = min(first ?? i, i)
                }
            }
            if let r = remove.first { first = min(first ?? r, r) }
            for i in remove.reversed() { out.remove(at: i) }
        }
        return (out, first)
    }

    /// A result's text and how many pictures it carries.
    static func text(of item: JSONValue) -> (text: String, images: Int) {
        let v = item["output"]
        if let s = v?.stringValue { return (s, 0) }
        let parts = v?.arrayValue ?? []
        let text = parts.compactMap { $0["type"]?.stringValue == "input_text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
        return (text, parts.filter { $0["type"]?.stringValue == "input_image" }.count)
    }
}
