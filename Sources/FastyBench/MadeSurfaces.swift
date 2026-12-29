import AppKit
import FastyCore
import FastyUI
import Foundation
import Network

/// The pages of the made cases, served to this Mac only (127.0.0.1, a free port), and what
/// they tell back: which were opened, and what the note box holds.
final class LocalPages: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fasty-bench.pages")
    private let lock = NSLock()
    private var noted = ""
    private var opened: Set<String> = []
    private var told: [JSONValue] = []
    private let pages: [String: String]

    private init(_ l: NWListener, _ pages: [String: String]) {
        listener = l
        self.pages = pages
    }

    var origin: String { "127.0.0.1:\(listener.port?.rawValue ?? 0)" }
    var note: String { lock.withLock { noted } }
    var visited: Set<String> { lock.withLock { opened } }

    /// What the pages told of themselves (`/event`), in order.
    var events: [JSONValue] { lock.withLock { told } }

    static func start(_ pages: [String: String] = MadeCase.pages) async -> LocalPages? {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: p) else { return nil }
        let pages = LocalPages(l, pages)
        l.newConnectionHandler = { [weak pages] c in pages?.serve(c) }
        l.start(queue: pages.queue)
        for _ in 0..<50 {
            if case .ready = l.state { return pages }
            try? await Task.sleep(for: .milliseconds(50))
        }
        l.cancel()
        return nil
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, Data())
    }

    /// Reads to the end of the request's head: the pages send nothing else.
    private func read(_ c: NWConnection, _ so: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, ended, error in
            let all = so + (data ?? Data())
            if let head = all.range(of: Data("\r\n\r\n".utf8)) {
                self?.answer(c, String(decoding: all[..<head.lowerBound], as: UTF8.self))
            } else if ended || error != nil || all.count > 262_144 {
                c.cancel()
            } else {
                self?.read(c, all)
            }
        }
    }

    private func answer(_ c: NWConnection, _ head: String) {
        let target = head.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let parts = URLComponents(string: "http://127.0.0.1" + target)
        let path = parts?.path ?? "/"
        var body = "", status = "200 OK"
        if path == "/state" {
            let text = parts?.queryItems?.first { $0.name == "note" }?.value ?? ""
            lock.withLock { noted = text }
        } else if path == "/event" {
            if let e = parts?.queryItems?.first(where: { $0.name == "e" })?.value.flatMap({ try? JSONValue.parse($0) }) { lock.withLock { told.append(e) } }
        } else if let page = pages[path] {
            lock.withLock { _ = opened.insert(path) }
            body = page
        } else {
            status = "404 Not Found"
        }
        let bytes = Data(body.utf8)
        let reply = Data("HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8) + bytes
        c.send(content: reply, completion: .contentProcessed { _ in c.cancel() })
    }
}

/// What the run makes for a made case: a folder of its own under the temporary folder, the
/// pages, and the test app's window when the case needs it. That window stays open: the bench
/// closes none, not even its own, and the only app it may end is its own browser.
final class MadeSurfaces: @unchecked Sendable {
    let folder: URL
    let pages: LocalPages
    let fixture: Process?
    private var log: URL { folder.appendingPathComponent("fixture.jsonl") }

    private init(folder: URL, pages: LocalPages, fixture: Process?) {
        self.folder = folder
        self.pages = pages
        self.fixture = fixture
    }

    /// The signed test app beside the bench (scripts/build-app.sh makes both).
    static var fixtureExecutable: URL {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("FastyFixture.app/Contents/MacOS/FastyFixture")
    }

    static func start(for c: MadeCase) async throws -> MadeSurfaces {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-bench-made-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let pages = await LocalPages.start() else { throw BenchError.failed("the page server did not start") }
        guard c.usesFixture else { return MadeSurfaces(folder: folder, pages: pages, fixture: nil) }
        guard Desk.pids(of: "dev.fasty.Fixture").isEmpty else {
            pages.stop()
            throw BenchError.failed("a FastyFixture window is open already: quit it first")
        }
        let p = Process()
        p.executableURL = fixtureExecutable
        p.environment = ProcessInfo.processInfo.environment.merging(["FASTY_FIXTURE_LOG": folder.appendingPathComponent("fixture.jsonl").path]) { _, b in b }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            pages.stop()
            throw BenchError.failed("FastyFixture did not start (scripts/build-app.sh release builds it): \(error.localizedDescription)")
        }
        let made = MadeSurfaces(folder: folder, pages: pages, fixture: p)
        for _ in 0..<50 where Desk.windows(of: [p.processIdentifier]).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Desk.windows(of: [p.processIdentifier]).isEmpty else {
            made.end()
            throw BenchError.failed("the test app's window did not appear")
        }
        return made
    }

    /// What the page and the test app reported of themselves.
    func found(_ records: [TraceRecord], said: [String]) -> MadeCase.Found {
        var f = MadeCase.Found()
        // The question comes while the work goes on, so its answer is the first one said.
        if records.contains(where: { $0.kind == RealSetAssertions.statusRecord }) { f.status = said.first }
        f.note = pages.note
        f.visited = pages.visited
        if fixture != nil {
            let lines = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n") ?? []
            f.field = lines.compactMap { try? JSONValue.parse(String($0)) }
                .last { $0["event"]?.stringValue == "value" && $0["field"]?.stringValue == "Notes" }?["value"]?.stringValue ?? ""
        }
        f.tasks = Set(records.filter { $0.kind == "task" }.compactMap { $0.data["task"]?.stringValue }).count
        return f
    }

    func end() {
        pages.stop()
        // The test app is a process this run started: it is ended as one, no window is closed.
        if let fixture, fixture.isRunning {
            fixture.terminate()
            fixture.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// His screen, as the app would draw it from the same events (`AppModel.apply`), so that an
/// answer counts as given only when it would have been seen, and for how long.
@MainActor
final class OwnersScreen {
    let model: AppModel
    private let record: @Sendable ([String: JSONValue]) -> Void
    private var showing: (n: Int, line: String, since: Date)?
    private var n = 0
    private var watch: Task<Void, Never>?
    /// The stage itself, on the real screen.
    private let stage = StageOverlay()

    init(settings: AppSettings, record: @escaping @Sendable ([String: JSONValue]) -> Void) {
        model = AppModel(settings: settings)
        self.record = record
        stage.onFrames = { f in record(["what": "stage.frames", "frames": .number(Double(f.count)), "late": .number(Double(f.late)), "slowestMs": .number(f.slowestMs)]) }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                self?.look(cut: nil)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func apply(_ e: SessionEvent) {
        model.apply(e)
        if case .stage(let v) = e { stage.show(v) }
        look(cut: nil)
    }

    /// The burst as his screen has it: the live words, then kept when they were for Fasty.
    func heard(_ s: BurstSchedule.Step, forFasty: Bool) {
        switch s {
        case .speechStarted: model.listening = true
        case .partial(let text, _, _): model.transcript = text
        case .segment:
            if forFasty { model.keepWords() } else { model.dropWords() }
            look(cut: "his next words")
        default: break
        }
    }

    /// Writes down an answer that came on screen, or left it.
    private func look(cut: String?) {
        let line = model.capsuleLines.first { $0.kind == .reply }?.text
        guard line != showing?.line else { return }
        if let s = showing {
            var f: [String: JSONValue] = ["event": "off", "n": .number(Double(s.n)), "seconds": .number((Date().timeIntervalSince(s.since) * 10).rounded() / 10),
                                          "needed": .number(AppModel.readingTime(s.line, base: AppModel.lineStaysAtLeast, max: 30))]
            // An answer another one takes the place of was cut by Fasty itself: that counts.
            if let cut, line == nil { f["cut"] = .string(cut) }
            record(f)
            showing = nil
        }
        if let line {
            n += 1
            showing = (n, line, Date())
            record(["event": "on", "n": .number(Double(n))])
        }
    }

    func end() {
        watch?.cancel()
        model.reply = nil
        look(cut: "the run ended")
    }
}
