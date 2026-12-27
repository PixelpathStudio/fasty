import CoreGraphics
import FastyCore
import FastyPlatform
import Foundation
import Testing

/// Plan 13 (replay) and 16 (orchestrator): a trace written by TraceWriter reads back intact, and
/// Replay re-parses its scripts and re-classifies its gate records without calling the API.
@Suite("Trace replay")
struct ReplayTests {
    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func element(_ role: String, _ label: String) -> ElementSummary {
        ElementSummary(id: ElementID(3), role: role, label: label, frame: CGRect(x: 0, y: 0, width: 80, height: 24))
    }

    /// A gate record shaped like the one Session writes, with the risk the rules give today.
    func gate(_ line: String, _ ctx: RiskContext, recordedRisk: String? = nil) throws -> JSONValue {
        guard case .command(let verb) = FCLLineParser.parse(line) else { throw ReplayTestError.notACommand(line) }
        let risk = RiskClassifier.classify(verb, context: ctx).risk.description
        return ["line": .string(line), "tier0": .string(recordedRisk ?? risk), "final": .string(risk), "reasons": [],
                "decision": "allowed", "context": Replay.encode(ctx)]
    }

    func script(_ text: String) -> JSONValue {
        ["script": .string(text), "parsed": .array(FCLStreamParser.parseScript(text).map { .string(Replay.describe($0.kind)) })]
    }

    @Test func writtenTraceReadsBackInOrder() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = try TraceWriter(directory: dir, sessionName: "roundtrip")
        await w.write("instruction", ["text": "Type héllo \"x\"", "source": "typed"])
        await w.write("turn.request", ["lane": "act", "images": 0])
        await w.write("state", ["state": "planning", "message": .null])
        await w.close()
        let url = await w.fileURL
        let records = try TraceReader.read(url)
        #expect(records.map(\.kind) == ["instruction", "turn.request", "state"])
        #expect(records[0].data["text"]?.stringValue == "Type héllo \"x\"")
        #expect(records[2].data["message"] == .null)
        #expect(zip(records, records.dropFirst()).allSatisfy { $0.t <= $1.t })
        #expect(records.allSatisfy { $0.t >= 0 })
    }

    @Test func readerSkipsDamagedLines() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = try TraceWriter(directory: dir, sessionName: "damaged")
        await w.write("instruction", ["text": "one"])
        await w.close()
        let url = await w.fileURL
        let h = try FileHandle(forWritingTo: url)
        h.seekToEndOfFile()
        h.write(Data("{\"t\": 1, \"kind\": \"half\n".utf8))
        try h.close()
        #expect(try TraceReader.read(url).map(\.kind) == ["instruction"])
    }

    @Test func replayAgreesWithAFaithfulTrace() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = try TraceWriter(directory: dir, sessionName: "faithful")
        let field = RiskContext(appBundleID: "com.example.fixture", appName: "Fixture", element: element("AXTextField", "Name"))
        let send = RiskContext(appBundleID: "com.example.fixture", appName: "Fixture", element: element("AXButton", "Send"))
        let senden = RiskContext(appBundleID: "com.example.fixture", appName: "Fixture", element: element("AXButton", "Senden"))
        await w.write("instruction", ["text": "fill and send"])
        await w.write("turn.script", script("on o1\nclick e3\ntype \"Ada \\\"L\\\"\\n\"\nkey cmd+s\ndone \"ok\"\n"))
        await w.write("gate", try gate("click e3", field))
        await w.write("gate", try gate("type \"Ada\"", field))
        await w.write("gate", try gate("click e9", send))
        await w.write("gate", try gate("click e9", senden))
        await w.write("turn.script", script("wait 0.5\nlook\n"))
        await w.close()

        let records = try TraceReader.read(await w.fileURL)
        let report = Replay.run(records)
        #expect(report.turns == 2)
        #expect(report.commands == 4)
        #expect(report.differences.isEmpty, "\(report.differences)")
        // The send buttons are gated as outbound in both languages, so a faithful replay keeps R3.
        let risks = records.filter { $0.kind == "gate" }.compactMap { $0.data["tier0"]?.stringValue }
        #expect(risks[2] == risks[3])
    }

    @Test func replayReportsChangedParsesAndRisks() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let w = try TraceWriter(directory: dir, sessionName: "drifted")
        let send = RiskContext(appBundleID: "com.example.fixture", appName: "Fixture", element: element("AXButton", "Send"))
        // A recording made by an older parser that read line 2 differently.
        await w.write("turn.script", ["script": "on o1\nclick e3\n", "parsed": ["header o1", "command type"]])
        // A recording made when Send was classified lower than it is now.
        await w.write("gate", try gate("click e9", send, recordedRisk: "R0"))
        await w.close()

        let report = Replay.run(try TraceReader.read(await w.fileURL))
        #expect(report.turns == 1)
        #expect(report.commands == 1)
        #expect(report.differences.count == 2)
        #expect(report.differences.contains { $0.line == "click e3" && $0.recorded == "command type" && $0.replayed == "command click" })
        #expect(report.differences.contains { $0.line == "click e9" && $0.recorded == "R0" && $0.replayed != "R0" })
    }

    @Test func gateContextSurvivesTheTrace() {
        let ctx = RiskContext(appBundleID: "com.apple.systempreferences", appName: "System Settings",
                              element: element("AXCheckBox", "Firewall"), urlHost: "example.com", targetIsSystemDialog: true,
                              blockedBundleIDs: ["com.example.bank"], pixelMode: true)
        let back = Replay.riskContext(from: Replay.encode(ctx))
        #expect(back.appBundleID == ctx.appBundleID)
        #expect(back.appName == ctx.appName)
        #expect(back.element?.label == "Firewall")
        #expect(back.element?.role == "AXCheckBox")
        #expect(back.urlHost == "example.com")
        #expect(back.targetIsSystemDialog)
        #expect(back.blockedBundleIDs == ["com.example.bank"])
        #expect(back.pixelMode)
        guard case .command(let verb) = FCLLineParser.parse("click e3") else { Issue.record("not a command"); return }
        #expect(RiskClassifier.classify(verb, context: back).risk == RiskClassifier.classify(verb, context: ctx).risk)
    }

    /// The sample trace committed for `fasty-bench metrics` must also replay cleanly.
    @Test func committedSampleTraceReplaysCleanly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("bench/samples/session-sample.trace.jsonl")
        let records = try TraceReader.read(url)
        #expect(records.count > 20)
        let report = Replay.run(records)
        #expect(report.turns == 4)
        #expect(report.commands == 4)
        #expect(report.differences.isEmpty, "\(report.differences)")
    }
}

enum ReplayTestError: Error {
    case notACommand(String)
}
