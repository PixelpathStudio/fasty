import Darwin
import FastyCore
import Foundation

/// Percentiles and the JSON result files under bench/results (plan 13: results are committed so
/// regressions show in review).
enum Stats {
    /// Nearest-rank percentile; `p` in 0...1.
    static func percentile(_ values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let rank = Int((p * Double(s.count)).rounded(.up))
        return s[min(max(rank, 1), s.count) - 1]
    }

    static func summary(_ values: [Double]) -> JSONValue {
        guard !values.isEmpty else { return ["count": 0] }
        return [
            "count": .number(Double(values.count)),
            "p50": .number(round3(percentile(values, 0.5)!)),
            "p90": .number(round3(percentile(values, 0.9)!)),
            "p95": .number(round3(percentile(values, 0.95)!)),
            "min": .number(round3(values.min()!)),
            "max": .number(round3(values.max()!)),
            "mean": .number(round3(values.reduce(0, +) / Double(values.count))),
        ]
    }

    static func line(_ values: [Double], unit: String = "ms") -> String {
        guard !values.isEmpty else { return "n/a" }
        return String(format: "p50 %.1f %@  p95 %.1f %@  max %.1f %@  (n=%d)", percentile(values, 0.5)!, unit,
                      percentile(values, 0.95)!, unit, values.max()!, unit, values.count)
    }

    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}

enum Results {
    static var directory: URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bench/results")
    }

    static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: Date())
    }

    /// Facts about the machine, so numbers from different Macs are not compared blindly.
    static func environment() -> JSONValue {
        func sysctl(_ name: String) -> String? {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var buf = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
            return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "os": .string("macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"),
            "model": sysctl("hw.model").map(JSONValue.string) ?? .null,
            "cpu": sysctl("machdep.cpu.brand_string").map(JSONValue.string) ?? .null,
            "cores": .number(Double(ProcessInfo.processInfo.activeProcessorCount)),
            "commit": gitCommit().map(JSONValue.string) ?? .null,
        ]
    }

    static func gitCommit() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["rev-parse", "--short", "HEAD"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static func encode(_ value: JSONValue) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var d = try enc.encode(value)
        d.append(0x0A)
        return d
    }

    /// Writes bench/results/<command>-<timestamp>.json with the machine facts added.
    @discardableResult
    static func write(_ command: String, _ body: [String: JSONValue]) throws -> URL {
        var obj = body
        obj["command"] = .string(command)
        obj["date"] = .string(ISO8601DateFormatter().string(from: Date()))
        obj["machine"] = environment()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(command)-\(timestamp()).json")
        try encode(.object(obj)).write(to: url)
        print("results: \(url.path)")
        return url
    }
}
