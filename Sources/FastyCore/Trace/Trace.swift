import FastyPlatform
import Foundation

/// One line of a session trace (plan 13). Written as JSON Lines with monotonic timestamps.
public struct TraceRecord: Codable, Sendable, Equatable {
    /// Seconds since the session started.
    public var t: Double
    public var kind: String
    public var data: JSONValue

    public init(t: Double, kind: String, data: JSONValue) {
        self.t = t
        self.kind = kind
        self.data = data
    }
}

/// Writes a local trace. Never uploads anything and never records the API key. Frames are not
/// recorded unless debug capture is on.
public actor TraceWriter {
    private var url: URL
    private let directory: URL
    /// A long session goes on in a new file each day, so that old ones can go.
    private var opened = MonoInstant.now
    private let newFileAfter: Double
    private var handle: FileHandle?
    private let start = MonoInstant.now
    public let includeImages: Bool

    public init(directory: URL, sessionName: String = TraceWriter.defaultName(), includeImages: Bool = false, newFileAfter: Double = 86400) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        self.newFileAfter = newFileAfter
        url = directory.appendingPathComponent("\(sessionName).trace.jsonl")
        handle = try Self.open(url)
        self.includeImages = includeImages
    }

    /// Only you can read a trace.
    private static func open(_ url: URL) throws -> FileHandle {
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        return try FileHandle(forWritingTo: url)
    }

    /// The app's own folder of traces: only you can open it, and backups leave it out.
    public static func protect(_ directory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var d = directory
        try? d.setResourceValues(values)
    }

    public static func defaultName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return "session-\(f.string(from: Date()))"
    }

    public var fileURL: URL { url }

    /// An instant on this trace's clock (the `t` of its records).
    public nonisolated func time(of instant: MonoInstant) -> Double {
        seconds(from: start, to: instant)
    }

    public func write(_ kind: String, _ data: JSONValue) {
        let rec = TraceRecord(t: seconds(from: start, to: .now), kind: kind, data: data)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? enc.encode(rec) else { return }
        if handle != nil, seconds(from: opened, to: .now) >= newFileAfter {
            let next = directory.appendingPathComponent("\(Self.defaultName())-\(UUID().uuidString.prefix(4)).trace.jsonl")
            if let h = try? Self.open(next) {
                try? handle?.close()
                (handle, url, opened) = (h, next, .now)
            }
        }
        line.append(0x0A)
        handle?.write(line)
    }

    public func close() {
        try? handle?.close()
        handle = nil
    }

    /// Delete traces older than `days`.
    public static func purge(directory: URL, olderThanDays days: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        for f in files where f.pathExtension == "jsonl" {
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if days == 0 || date < cutoff { try? fm.removeItem(at: f) }
        }
    }
}

public enum TraceReader {
    public static func read(_ url: URL) throws -> [TraceRecord] {
        let text = try String(contentsOf: url, encoding: .utf8)
        let dec = JSONDecoder()
        return text.split(separator: "\n").compactMap { try? dec.decode(TraceRecord.self, from: Data($0.utf8)) }
    }
}

// MARK: - Replay

/// Re-runs the parser and the Tier 0 safety rules over a recorded trace without calling the API
/// (plan 13, replay). Reports any command whose parse or risk class differs from the recording.
public enum Replay {
    public struct Difference: Sendable, CustomStringConvertible {
        public var t: Double
        public var line: String
        public var recorded: String
        public var replayed: String
        public var description: String { String(format: "%8.3f  %@\n          recorded: %@\n          replayed: %@", t, line, recorded, replayed) }
    }

    public struct Report: Sendable {
        public var turns = 0
        public var commands = 0
        public var differences: [Difference] = []
    }

    public static func run(_ records: [TraceRecord]) -> Report {
        var report = Report()
        for r in records {
            switch r.kind {
            case "turn.script":
                report.turns += 1
                guard let script = r.data["script"]?.stringValue,
                      let recordedLines = r.data["parsed"]?.arrayValue else { continue }
                let replayed = FCLStreamParser.parseScript(script)
                for (i, item) in replayed.enumerated() {
                    let rec = recordedLines[safe: i]?.stringValue ?? "(missing)"
                    let now = describe(item.kind)
                    if rec != now { report.differences.append(Difference(t: r.t, line: item.text, recorded: rec, replayed: now)) }
                }
            case "gate":
                report.commands += 1
                guard let line = r.data["line"]?.stringValue,
                      let recordedRisk = r.data["tier0"]?.stringValue,
                      let ctx = r.data["context"] else { continue }
                guard case .command(let verb) = FCLLineParser.parse(line) else { continue }
                let verdict = RiskClassifier.classify(verb, context: riskContext(from: ctx))
                if verdict.risk.description != recordedRisk {
                    report.differences.append(Difference(t: r.t, line: line, recorded: recordedRisk, replayed: verdict.risk.description))
                }
            default: break
            }
        }
        return report
    }

    public static func describe(_ p: ParsedLine) -> String {
        switch p {
        case .empty: "empty"
        case .header(let id): "header \(id)"
        case .command(let v): "command \(v.name)"
        case .error(let m): "error: \(m)"
        }
    }

    public static func encode(_ c: RiskContext) -> JSONValue {
        func el(_ e: ElementSummary?) -> JSONValue {
            guard let e else { return .null }
            return [
                "role": .string(e.role), "subrole": e.subrole.map(JSONValue.string) ?? .null,
                "label": .string(e.label), "isDefault": .bool(e.isDefault), "isSecure": .bool(e.isSecure),
            ]
        }
        return [
            "bundle": c.appBundleID.map(JSONValue.string) ?? .null, "app": .string(c.appName),
            "element": el(c.element), "elementAtPoint": el(c.elementAtPoint), "focused": el(c.focused),
            "host": c.urlHost.map(JSONValue.string) ?? .null, "systemDialog": .bool(c.targetIsSystemDialog),
            "pixelMode": .bool(c.pixelMode), "blocked": .array(c.blockedBundleIDs.sorted().map(JSONValue.string)),
            "elementsAtPoints": .array(c.elementsAtPoints.map(el)),
        ]
    }

    public static func riskContext(from j: JSONValue) -> RiskContext {
        func el(_ v: JSONValue?) -> ElementSummary? {
            guard let v, case .object = v else { return nil }
            return ElementSummary(id: ElementID(0), role: v["role"]?.stringValue ?? "", subrole: v["subrole"]?.stringValue,
                                  label: v["label"]?.stringValue ?? "", frame: .zero, isDefault: v["isDefault"]?.boolValue ?? false,
                                  isSecure: v["isSecure"]?.boolValue ?? false)
        }
        var c = RiskContext(appBundleID: j["bundle"]?.stringValue, appName: j["app"]?.stringValue ?? "",
                            element: el(j["element"]), elementAtPoint: el(j["elementAtPoint"]), focused: el(j["focused"]),
                            urlHost: j["host"]?.stringValue, targetIsSystemDialog: j["systemDialog"]?.boolValue ?? false,
                            blockedBundleIDs: Set(j["blocked"]?.arrayValue?.compactMap(\.stringValue) ?? []),
                            pixelMode: j["pixelMode"]?.boolValue ?? false)
        c.elementsAtPoints = j["elementsAtPoints"]?.arrayValue?.map(el) ?? []
        return c
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
