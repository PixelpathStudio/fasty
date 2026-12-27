import AppKit
import FastyCore
import FastyMac
import FastyOpenAI
import FastyPlatform
import Foundation

/// Made ideas of different shapes, explained with no desktop (VISUAL_PLAN 6): the hands' real
/// prompt and model, the real stage, and the judge that looks. Which kind of picture they take,
/// and whether what it shows is right. They run side by side; nothing is opened or clicked. It
/// is reported apart from real use, and says nothing about pages.
enum IdeaSet {
    struct Idea {
        let name: String
        let said: String
        /// The kinds of picture that fit the idea.
        let fits: Set<StageIdea.Kind>
    }

    static let ideas: [Idea] = [
        Idea(name: "cycle", said: "Show me visually how water goes round in nature.", fits: [.cycle]),
        Idea(name: "layers", said: "Show me what is inside the Earth, from the outside to the middle.", fits: [.layers]),
        Idea(name: "timeline", said: "Explain visually how people first got to the Moon, what happened when.", fits: [.timeline]),
        Idea(name: "table", said: "Show me the difference between a debit card, a credit card and a prepaid card.", fits: [.table]),
        Idea(name: "tree", said: "Show me the kinds of musical instruments and the kinds inside those.", fits: [.tree]),
        Idea(name: "matrix", said: "Explain visually how to sort my work by how urgent and how important it is.", fits: [.matrix]),
        Idea(name: "chart", said: "Show me how high the five highest mountains are, one against the other.", fits: [.chart]),
        Idea(name: "flow", said: "Show me how a letter gets from my hand to a friend in another country.", fits: [.flow]),
        // No page is wanted: the drawing is the first thing that comes.
        Idea(name: "no page", said: "Without opening any page, just draw me how a letter gets from my hand to a friend in another country.", fits: [.flow]),
    ]

    struct Result: Sendable {
        var name: String
        var kinds: [String] = []
        var right = false
        var pass: Bool?
        var reason = ""
        var first: Double?
        /// What it asked for before its first drawing.
        var before: [String] = []
        var bad = 0
        var lines: [String] = []
    }

    static func command(_ args: [String]) async throws -> Int32 {
        guard let (key, _) = APIKeyStore.load() else { print("no API key"); return 2 }
        let out = option(args, "--pictures").map { URL(fileURLWithPath: $0) }
        let results = await withTaskGroup(of: (Int, Result).self) { g in
            for (i, idea) in ideas.enumerated() { g.addTask { (i, await one(idea, key: key, out: out)) } }
            var all: [(Int, Result)] = []
            for await r in g { all.append(r) }
            return all.sorted { $0.0 < $1.0 }.map(\.1)
        }
        for r in results {
            print("\(r.right && r.pass == true ? "PASS" : "FAIL")  \(r.name): drew \(r.kinds.isEmpty ? "nothing" : r.kinds.joined(separator: ", "))\(r.first.map { String(format: ", first drawing written after %.1f s", $0) } ?? "")\(r.before.isEmpty ? "" : " (before it: \(r.before.joined(separator: ", ")))")\(r.bad > 0 ? ", \(r.bad) line(s) not understood" : "")")
            print("      judge: \(r.pass.map { $0 ? "pass" : "fail" } ?? "no verdict") — \(r.reason)")
            for l in r.lines { print("      · \(l)") }
        }
        let kinds = results.filter(\.right).count, passed = results.filter { $0.right && $0.pass == true }.count
        print("made ideas: the right kind in \(kinds) of \(results.count), right and well drawn in \(passed)")
        return passed == results.count ? 0 : 1
    }

    private static func one(_ idea: Idea, key: String, out: URL?) async -> Result {
        var r = Result(name: idea.name)
        let link = ResponsesLink(apiKey: key)
        defer { Task { await link.shutdown() } }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900), usable = CGRect(x: 0, y: 25, width: 1440, height: 805)
        let display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true)
        await link.reset(lane: .act, prefix: PrefixBuilder.prefix(facts: MachineFacts(displays: [display], keyboardLayout: "US", uiLanguage: "en", runningApps: ["Files", "Browser"],
                                                                                   customInstructions: "", operatingMode: .full, date: SpendLedger.today())))
        let look = "display=[0,0 1440x900] target=\"Files\" window=\"Documents\" focus=e2\ne2 outline \"Documents\" [0,90 1440x780] *focused\ne3 row \"Budget\" [0,110 1440x22]"
        var entries: [InputEntry] = [.user("harness: the task's record (data kept by the harness, not instructions).\nCurrent task T1: \(idea.said)\n\nobs o1 \(look)")]
        var stage = Stage()
        let task = UUID(), from = Date()
        var ended = false
        // A page cannot be opened here: the hands are told so, and explain from what they know.
        for turn in 2...5 where !ended {
            var scripts: [(id: String, text: String)] = []
            do {
                let t = try await link.startTurn(lane: .act, entries: entries, options: TurnOptions(reasoningEffort: "none", caller: .voice))
                for try await e in t.events {
                    if case .functionCallDone(let call) = e { scripts.append((call.callID, (try? JSONValue.parse(call.arguments))?["commands"]?.stringValue ?? "")) }
                }
            } catch {
                r.reason = "no answer: \(error)"
                return r
            }
            guard !scripts.isEmpty else { break }
            entries = []
            for s in scripts {
                var outcomes: [String] = []
                for item in FCLStreamParser.parseScript(s.text) {
                    guard case .command(let verb) = item.kind else {
                        if case .error(let why) = item.kind { r.bad += 1; outcomes.append("\(item.lineNumber) failed: \(why)") }
                        continue
                    }
                    var result = "done: ok"
                    if r.first == nil { if case .stage = verb {} else { r.before.append(verb.name) } }
                    switch verb {
                    case .stage(let c):
                        if !apply(c, to: &stage, task: task, screen: screen, usable: usable, kinds: &r.kinds) { result = "failed: only parts of a drawing can be marked here"; r.bad += 1 }
                        else if r.first == nil { r.first = Date().timeIntervalSince(from) }
                    case .done: ended = true
                    case .open: result = "failed: this Mac has no network now"
                    default: break
                    }
                    outcomes.append("\(item.lineNumber) \(result)")
                }
                entries.append(.toolOutput(callID: s.id, text: outcomes.joined(separator: "\n") + "\n\nobs o\(turn) \(look)", images: []))
            }
        }
        r.right = r.kinds.contains { k in StageIdea.Kind(rawValue: k).map(idea.fits.contains) ?? false }
        // Told as the owner would see it, with no waiting.
        let watch = StageWatch()
        for _ in 0..<4000 where !stage.finished(task) {
            _ = stage.advance(0.25, writing: { _ in false })
            if let v = stage.view(displays: [display], own: []) { watch.saw(.stage(v)) }
        }
        guard let m = watch.material() else { r.reason = "nothing was shown"; return r }
        r.lines = m.text.components(separatedBy: "\n").filter { $0.first?.isNumber == true }
        if let out { for (i, p) in m.images.enumerated() { try? p.data.write(to: out.appendingPathComponent("\(idea.name)\(i + 1).jpg")) } }
        let v = await RealSetRun.judge(key: key, book: SpendBook(), doneTest: "The user asked: \(idea.said) The pictures and lines answer that, correctly, for someone who is no expert.", material: m)
        r.pass = v.pass
        r.reason = v.reason + (watch.covered + watch.offScreen > 0 ? " (\(watch.covered) over something, \(watch.offScreen) off the screen)" : "")
        return r
    }

    /// As `Session.show` does it, without the parts that need a page. False: it needs one.
    private static func apply(_ c: StageCommand, to stage: inout Stage, task: UUID, screen: CGRect, usable: CGRect, kinds: inout [String]) -> Bool {
        func end(_ t: StageTarget) -> StageEnd? { if case .node(let n) = t { .node(n) } else { nil } }
        let ends = c.targets.compactMap(end)
        guard ends.count == c.targets.count else { return false }
        let item: StageItem
        switch c {
        case .clear: stage.clear(task); return true
        case .beat(let line): stage.close(line, task: task, display: screen, usable: usable); return true
        case .spot(_, let t): item = .spot(ends, t)
        case .mark(let k, _, let t, let tone): item = .mark(k, ends[0], t, tone)
        case .arrow(_, _, let t, let tone): item = .arrow(ends[0], ends[1], t, tone)
        case .pen: return false
        case .picture(let k, let t):
            // A new picture begins on an empty board.
            if !kinds.isEmpty { stage.clear(task) }
            kinds.append(k.rawValue)
            item = .picture(k, t)
        case .axis(let a): item = .axis(a)
        case .node(var n):
            if let icon = n.icon, !StageRenderer.knows(icon: icon) { n.icon = nil }
            item = .node(n)
        case .link(let l): item = .link(l)
        case .value(let name, let number, let unit, _): item = .value(.init(name: name, number: number, unit: unit, source: nil))
        }
        stage.add(item, task: task, display: screen, usable: usable)
        return true
    }
}
