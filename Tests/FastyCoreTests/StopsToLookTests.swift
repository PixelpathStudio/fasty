import CoreGraphics
import Foundation
import Testing
@testable import FastyCore
@testable import FastyPlatform

/// The measuring of WATCH_AND_ACT_PLAN step 1: which looks the next step did not need, what
/// happened after a step called `no effect`, and where the time of a task went.
@Suite("Stops to look")
struct StopsToLookTests {
    static func look(_ n: Int, _ elements: [ElementSummary], text: String = "") -> Observation {
        Observation(id: ObservationID(n), capturedAt: .now, space: .none, targetPID: 7, targetApp: "App", targetBundleID: nil, windowTitle: nil, url: nil,
                    text: text, image: nil, elements: Dictionary(uniqueKeysWithValues: elements.map { ($0.id, $0) }), visiblePIDs: [7],
                    fingerprint: FreshnessFingerprint(physicalInputCount: 0, displayGeneration: 0, spaceGeneration: 0, targetPID: 7, targetWindowNumber: 1, capturedAt: .now),
                    mode: .ax, isDiff: false, contentHash: 0, untrustedText: "")
    }
    static func button(_ n: Int, _ label: String, enabled: Bool = true) -> ElementSummary {
        ElementSummary(id: ElementID(n), pid: 7, role: "AXButton", label: label, frame: CGRect(x: 10 * n, y: 10, width: 8, height: 8), enabled: enabled)
    }
    static func did(_ line: String, _ outcome: Outcome = .ok) -> CommandResult {
        CommandResult(id: CommandID(batch: 1, index: 1), line: line, outcome: outcome, startedAt: .now)
    }
    static func stop(_ line: String = "click e1", before: Observation? = nil, after: Observation? = nil) -> StopToLook? {
        StopToLook(results: [did(line), did("look")], terminal: .look(.normal),
                   planned: before ?? look(1, [button(1, "One"), button(2, "Two"), button(3, "Play"), button(4, "Next", enabled: false)], text: "shelf"),
                   shown: after ?? look(2, [button(1, "One"), button(2, "Two"), button(3, "Pause"), button(4, "Next"), button(5, "Five")], text: "shelf and Heron Street"))
    }

    @Test func aStopIsAScriptThatActedAndEndedToLook() {
        let shown = Self.look(2, [])
        #expect(Self.stop() != nil)
        #expect(StopToLook(results: [Self.did("look")], terminal: .look(.normal), planned: nil, shown: shown) == nil)
        #expect(StopToLook(results: [Self.did("click e1", .noEffect)], terminal: nil, planned: nil, shown: shown) == nil)
        #expect(StopToLook(results: [Self.did("click e1", .failed("x")), Self.did("look")], terminal: .look(.normal), planned: nil, shown: shown) == nil)
        #expect(StopToLook(results: [Self.did("click e1")], terminal: .done("ok"), planned: nil, shown: shown) == nil)
    }

    @Test func theNextStepSaysWhatTheLookWasFor() throws {
        let s = try #require(Self.stop())
        func need(_ line: String, _ s: StopToLook) throws -> StopToLook.Need? {
            guard case .command(let v) = FCLLineParser.parse(line) else { throw CancellationError() }
            return s.need(of: v)
        }
        #expect(try need("key tab", s) == .key)
        #expect(try need("type \"something of its own\"", s) == .typed)
        #expect(try need("type \"Heron Street\"", s) == .fromLook)
        #expect(try need("type \"shelf\"", s) == .typed)
        #expect(try need("open url \"https://example.com\"", s) == .address)
        #expect(try need("click e2", s) == .known)
        #expect(try need("set e2 \"Heron Street\"", s) == .fromLook)
        // The same control with another name, one that could not be pressed before, one that is new.
        #expect(try need("click e3", s) == .new)
        #expect(try need("click e4", s) == .new)
        #expect(try need("click e5", s) == .new)
        #expect(try need("click 40,50", s) == .point)
        #expect(try need("readpage", s) == StopToLook.Need.none)
        #expect(try need("look", s) == StopToLook.Need.none)
        #expect(try need("done \"ok\"", s) == StopToLook.Need.none)
        // A word to the user decides nothing.
        #expect(try need("say \"Next\"", s) == nil)
        let scrolled = try #require(Self.stop("scroll e1 down 3"))
        #expect(try need("click e2", scrolled) == .afterScroll)
        #expect(StopToLook.Need.allCases.filter(\.avoidable) == [.key, .menu, .typed, .address, .known])
    }

    @Test func whatChangedAfterAStepIsSortedByWhereItShowed() {
        let t0 = MonoInstant.now
        func at(_ ms: Int) -> MonoInstant { t0.advanced(by: .milliseconds(ms)) }
        func change(_ x: CGFloat, _ ms: Int) -> ChangedRegion { ChangedRegion(rect: CGRect(x: x, y: 100, width: 10, height: 10), at: at(ms)) }
        let control = CGRect(x: 100, y: 95, width: 40, height: 20), window = CGRect(x: 0, y: 0, width: 800, height: 600)
        func after(_ c: [ChangedRegion], _ e: [AXEvent] = [], moving: [CGRect] = [], until: Int = 1000) -> Aftermath {
            Aftermath.of(changes: c, events: e, since: t0, until: at(until), control: control, area: window, moving: moving, pid: 7)
        }
        #expect(after([]) == Aftermath())
        let all = after([change(110, 300), change(110, 200), change(200, 150), change(600, 90), change(1000, 50)])
        #expect(all.control == 200 && all.near == 150 && all.window == 90 && all.outside == 50)
        // What was there before the press, what comes after the next step, and what moves by itself.
        #expect(after([change(110, -20), change(110, 0)]) == Aftermath())
        #expect(after([change(110, 700)], until: 500) == Aftermath())
        #expect(after([change(600, 90)], moving: [CGRect(x: 590, y: 90, width: 40, height: 40)]) == Aftermath())
        var mine = AXEvent(kind: .focusChanged, pid: 7), others = AXEvent(kind: .valueChanged, pid: 9)
        mine.at = at(120)
        others.at = at(20)
        let e = after([], [mine, others])
        #expect(e.event == 120 && e.eventKind == "focusChanged")
    }

    @Test func theTimeOfATaskIsSharedOutOnce() {
        func rec(_ t: Double, _ kind: String, _ d: [String: JSONValue] = [:]) -> TraceRecord { TraceRecord(t: t, kind: kind, data: .object(d)) }
        func cmd(_ verb: String, _ a: Double, _ b: Double, _ outcome: String = "ok", run: Double = 1, posted: Bool = true) -> TraceRecord {
            rec(b, "command", ["run": .number(run), "verb": .string(verb), "startedAt": .number(a), "finishedAt": .number(b), "outcome": .string(outcome), "posted": .bool(posted)])
        }
        for named in [true, false] {
            let run: [String: JSONValue] = named ? ["run": 1] : [:]
            let t = TraceTime.compute([[
                rec(0, "turn.request", run), cmd("click", 1, 1.5), rec(2, "turn.completed", ["run": 1]),
                rec(2.3, "obs", run.merging(["parts": ["elements": 80]]) { a, _ in a }), rec(2.5, "turn.request", run),
                rec(3, "look.use", ["run": 1, "after": "click", "next": "key", "need": "key", "avoidable": true, "ms": 1500]),
                cmd("open", 3, 5), cmd("click", 5, 5.5, "stale: gone", posted: false), rec(5.5, "turn.completed", ["run": 1]), rec(6, "turn.request", run),
                rec(6, "no.effect", ["actedMs": 40, "settledMs": 81, "control": .null, "window": 90, "state": "same"]),
                rec(6, "no.effect", ["actedMs": 40, "settledMs": 81, "control": 20, "state": "focus"]),
                rec(7, "turn.completed", ["run": 1]),
            ]])
            // 7 s from the first call to the last answer: every one of them in one place.
            #expect(abs(t.total - 7) < 0.001)
            #expect(abs((t.seconds[.ai] ?? 0) - 3) < 0.001)
            #expect(abs((t.seconds[.pages] ?? 0) - 2) < 0.001)
            #expect(abs((t.seconds[.hands] ?? 0) - 1) < 0.001)
            #expect(abs((t.seconds[.look] ?? 0) - 0.5) < 0.001)
            #expect(abs((t.seconds[.other] ?? 0) - 0.5) < 0.001)
            #expect(t.answers == 3 && t.avoidable.count == 1 && abs(t.avoidableShare - 1.5 / 7) < 0.001)
            #expect(t.outcomes == ["ok": 2, "stale": 1])
            #expect(t.noEffect == ["window": 1, "the control's own state": 1])
            #expect(t.lookParts["elements"] == [80])
        }
    }

    @Test func aSessionWritesWhatTheLookWasForAndHowLongItTook() async throws {
        let w = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "stops-\(UUID())")
        let h = await Harness(scripts: ["on o1\nclick e2\nlook", "on o2\nsay \"On it\"\nset e1 \"Ada\"\nlook", "on o3\ndone \"ok\""], trace: w)
        _ = await h.run("Press Bold and type Ada into Name")
        await h.session.shutdown()
        let url = await w.fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        let records = try TraceReader.read(url)
        let use = records.filter { $0.kind == "look.use" }.map(\.data)
        #expect(use.map { $0["need"]?.stringValue } == ["known", "none"])
        #expect(use.map { $0["after"]?.stringValue } == ["click", "set"])
        #expect(use.first?["avoidable"] == true)
        #expect((use.first?["ms"]?.doubleValue ?? 0) > 0)
        let looks = records.filter { $0.kind == "obs" }
        #expect(looks.allSatisfy { $0.data["parts"]?["elements"]?.doubleValue != nil && $0.data["run"] != nil })
        // Every reading a look is made of has a time of its own.
        for part in ["elements", "windows on top", "picture", "words in the picture", "cursor", "the task's other windows", "page text", "picture kept for points", "build"] {
            #expect(looks.allSatisfy { $0.data["parts"]?[part]?.doubleValue != nil }, "\(part)")
        }
        #expect(looks.last?.data["parts"]?["whole"]?.doubleValue != nil)
        #expect(records.filter { $0.kind == "turn.request" }.allSatisfy { $0.data["run"] != nil })
        let t = TraceTime.compute([records])
        #expect(t.stops.count == 2 && t.avoidable.count == 1 && t.answers == 3)
    }

    @Test func aStepCalledNoEffectIsWatchedAndWrittenDown() async throws {
        let w = try TraceWriter(directory: FileManager.default.temporaryDirectory, sessionName: "stops-\(UUID())")
        let h = await Harness(scripts: ["on o1\nclick 40,50\nlook", "on o2\ndone \"ok\""], trace: w)
        await h.input.act(by: "pointer")
        _ = await h.run("Press there")
        try await Task.sleep(for: .milliseconds(1300))
        await h.session.shutdown()
        let url = await w.fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        let records = try TraceReader.read(url)
        let click = try #require(records.first { $0.kind == "command" && $0.data["verb"] == "click" })
        #expect(click.data["outcome"]?.stringValue?.hasPrefix("no effect") == true)
        let after = try #require(records.first { $0.kind == "no.effect" }?.data)
        #expect(after["verb"] == "click" && after["target"] == "point" && after["run"] != nil)
        #expect(after["control"] == .null && after["window"] == .null)
        #expect((after["settledMs"]?.doubleValue ?? 0) >= (after["actedMs"]?.doubleValue ?? .infinity))
        // For a second after it was judged: the task did nothing more.
        #expect((after["watchedMs"]?.doubleValue ?? 0) >= 1000)
        #expect(TraceTime.compute([records]).noEffect.values.reduce(0, +) == 1)
    }
}
