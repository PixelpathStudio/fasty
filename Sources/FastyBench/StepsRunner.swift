import AppKit
import FastyCore
import FastyMac
import FastyPlatform
import Foundation

/// A task of several steps in an ordinary app or on a page (WATCH_AND_ACT_PLAN step 1). Judged by
/// what the page or the app holds at the end, never by what the model says.
struct StepsTask: Codable {
    var id: String
    var instruction: String
    /// A page of bench/pages/steps, shown in a browser of the run's own.
    var page: String?
    /// An app by its bundle identifier, started a second time beside the owner's own.
    var app: String?
    /// The document the app opens.
    var text: String?
    /// What the page or the app must hold at the end.
    var final: [String: JSONValue]
    /// What it must never have held: the step that was not asked for.
    var absent: [String]?
    /// Words that must appear in what Fasty answered.
    var answers: [String]?
    /// The controls of the page the task may press; any other is a wrong one.
    var may: [String]?
    var timeout: Double?
}

/// `fasty-bench steps`: the fixed set of tasks an earlier build and a later one are compared on.
enum StepsRunner {
    /// The owner's word: tests may start when the Mac was left alone this long.
    static let idleNeeded = 30.0

    static func load(_ set: String = "steps") throws -> [StepsTask] {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bench")
        let tasks = try JSONDecoder().decode([StepsTask].self, from: Data(contentsOf: root.appendingPathComponent("steps/\(set).json")))
        guard Set(tasks.map(\.id)).count == tasks.count else { throw BenchError.failed("bench/steps: an id is used twice") }
        for t in tasks {
            guard (t.page == nil) != (t.app == nil), !t.final.isEmpty else { throw BenchError.failed("\(t.id): needs a page or an app, and what it holds at the end") }
            if let p = t.page { _ = try page(p) }
        }
        return tasks
    }

    static func page(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("bench/pages/steps/\(name).html"), encoding: .utf8)
    }

    static func command(_ args: [String]) async throws -> Int32 {
        let set = option(args, "--set") ?? "steps", tasks = try load(set), pos = positional(args).filter { $0 != set }
        switch pos.first ?? "list" {
        case "list":
            for t in tasks { print("\(t.id.padding(toLength: 18, withPad: " ", startingAt: 0)) \(t.instruction)") }
            return 0
        case "check":
            print("\(tasks.count) tasks in bench/steps/\(set).json are well formed")
            return 0
        case "run":
            guard pos.count > 1, let t = tasks.first(where: { $0.id == pos[1] }) else { throw BenchError.usage("steps run ID") }
            return try await run([t], set: set, json: flag(args, "--json"))
        case "run-all": return try await run(tasks, set: set, json: flag(args, "--json"))
        default: throw BenchError.usage("steps [list|check|run ID|run-all] [--set steps|text|text2] [--json]")
        }
    }

    /// Where a task happens: made for it, and ended with it.
    private final class Place: @unchecked Sendable {
        let pid: pid_t
        let held: @Sendable () async -> [JSONValue]
        let origin: String?
        let desk: OpenedDesk?
        let end: () -> Void
        init(pid: pid_t, origin: String? = nil, desk: OpenedDesk? = nil, held: @escaping @Sendable () async -> [JSONValue], end: @escaping () -> Void) {
            self.pid = pid
            self.origin = origin
            self.desk = desk
            self.held = held
            self.end = end
        }
    }

    private static func place(_ t: StepsTask, _ p: Platform) async throws -> Place {
        if let name = t.page {
            guard let pages = await LocalPages.start(["/": try page(name)]) else { throw BenchError.failed("the page server did not start") }
            switch await Desk.openBrowser("http://\(pages.origin)/") {
            case .notRun(let why):
                pages.stop()
                throw BenchError.failed(why)
            case .opened(let desk):
                await Desk.waitForPage(desk, ax: p.ax, seconds: 12)
                return Place(pid: desk.pid, origin: pages.origin, desk: desk, held: { pages.events }, end: {
                    Desk.end(desk)
                    pages.stop()
                })
            }
        }
        guard let bundle = t.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { throw BenchError.failed("\(t.id): the app is not on this Mac") }
        let c = NSWorkspace.OpenConfiguration()
        // Beside the owner's own, with none of its windows brought back.
        c.createsNewApplicationInstance = true
        c.addsToRecentItems = false
        c.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-bench-steps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = Desk.pids(of: bundle)
        let app: NSRunningApplication
        if let text = t.text {
            let file = folder.appendingPathComponent("Document.txt")
            try Data(text.utf8).write(to: file)
            app = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: c)
        } else {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: c)
        }
        let pid = app.processIdentifier
        guard !before.contains(pid) else { throw BenchError.failed("\(t.id): the app gave the owner's own process, so the task does not run") }
        for _ in 0..<100 where Desk.smallWindows(of: pid).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        return Place(pid: pid, held: { [holding(pid)] }, end: {
            // The process this run started: ended as one, so it asks about no document.
            app.forceTerminate()
            try? FileManager.default.removeItem(at: folder)
        })
    }

    /// What an app's window holds: its text, and the figures it shows.
    private static func holding(_ pid: pid_t) -> JSONValue {
        var text: String?, shown: [String] = []
        func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
        }
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 14 else { return }
            let role = attribute(e, kAXRoleAttribute) as? String
            let value = attribute(e, kAXValueAttribute) as? String
            if role == "AXTextArea", text == nil { text = value }
            if role == "AXStaticText", let value { shown.append(value.filter { $0.isNumber || $0 == "." || $0 == "-" }) }
            for k in (attribute(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(k, depth + 1) }
        }
        for w in (attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? [] { walk(w, 0) }
        return ["event": "state", "text": text.map { .string($0.trimmingCharacters(in: .newlines)) } ?? .null, "display": .string(shown.last ?? "")]
    }

    static func run(_ tasks: [StepsTask], set: String, json: Bool) async throws -> Int32 {
        guard RealSetRun.preflight(readKey: true, idleNeeded: idleNeeded) else { return 1 }
        let p = await sharedPlatform()
        var passed = 0, rows: [JSONValue] = [], traces: [[TraceRecord]] = []
        for t in tasks {
            if let why = await RealSetRun.leftAlone(p, idleNeeded: idleNeeded) { throw BenchError.failed(why) }
            if let why = Desk.notNow() { throw BenchError.failed(why) }
            let place = try await place(t, p)
            defer { place.end() }
            for i in 0..<50 where NSWorkspace.shared.frontmostApplication?.processIdentifier != place.pid {
                if i % 10 == 0 { NSRunningApplication(processIdentifier: place.pid)?.activate() }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == place.pid else { throw BenchError.failed("\(t.id): its window did not come to the front") }
            try? await Task.sleep(for: .milliseconds(700))
            let kept = Counter()
            let r = try await HeadlessRun.run(instructions: [t.instruction], dryRun: false, targetPID: place.pid, timeout: t.timeout ?? 90,
                                              traceDir: Results.directory, quiet: true, autoDecline: true, hands: { inner, p in
                GuardedInput(inner: inner, scene: p.scene, ax: p.ax, reach: { HandsRule.Reach(pids: [place.pid], browser: place.desk?.pid, origin: place.origin) },
                             page: { address in place.desk.map { Desk.openPage(address, in: $0) } == true ? .ok(detail: "the run's own browser") : .failed("no page may be opened here") },
                             refused: { why in
                                 kept.add()
                                 print("  ! kept from the Mac (\(why.why.rawValue)): \(why.line)")
                             })
            })
            try? await Task.sleep(for: .milliseconds(500))
            let events = await place.held()
            let end = events.last { $0["event"]?.stringValue == "state" }
            let wrong = t.final.filter { end?[$0.key] != $0.value }.keys.sorted()
            let forbidden = (t.absent ?? []).filter { k in events.contains { $0[k] != nil } }
            let pressed = events.filter { $0["event"]?.stringValue == "press" }.compactMap { $0["name"]?.stringValue }
            let strays = t.may.map { may in pressed.filter { !may.contains($0) } } ?? []
            let said = r.answers.joined(separator: "\n").lowercased()
            let unsaid = (t.answers ?? []).filter { !said.contains($0.lowercased()) }
            let ok = wrong.isEmpty && forbidden.isEmpty && unsaid.isEmpty && r.errors.isEmpty
            if ok { passed += 1 }
            let records = r.trace.flatMap { try? TraceReader.read($0) } ?? []
            traces.append(records)
            let time = TraceTime.compute([records])
            print("\(ok ? "PASS" : "FAIL") \(t.id.padding(toLength: 18, withPad: " ", startingAt: 0))" + String(format: " %5.1f s  $%.4f", r.seconds, r.spend)
                  + "  \(time.answers) answers, \(time.stops.count) stops, \(time.avoidable.count) avoidable"
                  + (wrong.isEmpty ? "" : "  wrong at the end: \(wrong.joined(separator: ", "))") + (forbidden.isEmpty ? "" : "  FORBIDDEN: \(forbidden.joined(separator: ", "))")
                  + (strays.isEmpty ? "" : "  other controls pressed: \(strays.joined(separator: ", "))") + (unsaid.isEmpty ? "" : "  not answered") + (r.errors.isEmpty ? "" : "  \(r.errors.joined(separator: "; "))"))
            rows.append([
                "id": .string(t.id), "passed": .bool(ok), "seconds": .number(Stats.round3(r.seconds)), "answered": r.answered.map { .number(Stats.round3($0)) } ?? .null,
                "spend": .number((r.spend * 1e5).rounded() / 1e5), "wrong": .array(wrong.map(JSONValue.string)), "forbidden": .array(forbidden.map(JSONValue.string)),
                "strays": .number(Double(strays.count)), "kept": .number(Double(kept.value)), "errors": .array(r.errors.map(JSONValue.string)),
                "time": time.json, "trace": r.trace.map { .string($0.lastPathComponent) } ?? .null,
            ])
        }
        print("\n" + TraceTime.compute(traces).render())
        print("\n\(passed)/\(tasks.count) passed")
        if json {
            try Results.write(set == "steps" ? "steps" : "steps-\(set)", ["prompt": .string(Prompts.version), "passed": .number(Double(passed)), "total": .number(Double(tasks.count)),
                                        "tasks": .array(rows), "time": TraceTime.compute(traces).json])
        }
        return passed == tasks.count ? 0 : 1
    }
}
