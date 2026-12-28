import CoreGraphics
import FastyPlatform
import Foundation

/// Renders elements as the compact, diffable lines the model reads (plan 5.5).
public enum ObservationRenderer {
    public static let maxValueLength = 80
    public static let maxLabelLength = 60

    /// One element line: `e9  textfield "Subject:" ="" [120,142 900x24] *focused`
    /// No `space`: the element is on another display than the look's, so it has no point there.
    public static func line(_ e: ElementSummary, space: ObservationSpace?) -> String {
        var parts: [String] = [e.id.description, e.shortRole]
        if let sub = e.subrole, sub != e.role, sub.hasPrefix("AX") {
            let s = String(sub.dropFirst(2))
            if ["SecureTextField", "SearchField", "CloseButton", "MinimizeButton", "FullScreenButton", "Toggle", "Switch", "TabButton"].contains(s) {
                parts[1] = s.prefix(1).lowercased() + s.dropFirst()
            }
        }
        parts.append(quote(truncate(e.label, maxLabelLength)))
        if e.isSecure {
            parts.append("=•••")
        } else if let v = e.value, !v.isEmpty || isTextual(e) {
            parts.append("=" + quote(truncate(v, maxValueLength)))
        }
        if let r = space?.toModel(e.frame) {
            parts.append("[\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))]")
        }
        var flags: [String] = []
        if e.focused { flags.append("*focused") }
        if !e.enabled { flags.append("disabled") }
        if e.isDefault { flags.append("default") }
        if let form = e.takes { flags.append("takes \(form)") }
        if let s = e.scroll {
            var t = "scroll"
            if let p = s.verticalPosition { t += " \(Int((p * 100).rounded()))%" }
            if s.moreAbove { t += " more-above" }
            if s.moreBelow { t += " more-below" }
            flags.append(t)
        }
        if let v = e.value, v.count > maxValueLength, !e.isSecure { flags.append("(truncated: `read \(e.id)`)") }
        return (parts + flags).joined(separator: " ")
    }

    static func isTextual(_ e: ElementSummary) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(e.role) || e.isDateBox
    }

    public static func truncate(_ s: String, _ n: Int) -> String {
        let clean = s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        if clean.count <= n { return clean }
        return String(clean.prefix(n - 1)) + "…"
    }

    public static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Diff between two renderings keyed by element id. Returns nil if nothing changed.
    public static func diff(old: [ElementID: String], new: [ElementID: String], order: [ElementID]) -> [String]? {
        var lines: [String] = []
        for id in order {
            guard let n = new[id] else { continue }
            if let o = old[id] {
                if o != n { lines.append("~ " + n) }
            } else {
                lines.append("+ " + n)
            }
        }
        let removed = old.keys.filter { new[$0] == nil }.sorted { $0.raw < $1.raw }
        for id in removed { lines.append("- \(id)") }
        return lines.isEmpty ? nil : lines
    }
}
