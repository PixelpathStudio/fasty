import FastyCore
import FastyEar
import Foundation

/// The spoken test set (listening plan 5): generated voices saying requests and chat, run through
/// the real path (recogniser, sentence end, the Gate's rules in "Just talk") one file at a time.
/// Prints, per sentence and in total: heard in full, decided right, and the time from the end of
/// speech to the decision. The sentences are fixed test text, never the user's speech.
enum TalkCheck {
    struct Case {
        let say: String      // with [[slnc N]] pauses for the voice
        let act: Bool        // a request to the computer
        let group: String
    }

    static let cases: [Case] = [
        // Clear commands.
        Case(say: "Open the browser.", act: true, group: "command"),
        Case(say: "Open the calculator and add twelve and thirty.", act: true, group: "command"),
        Case(say: "Play the next song.", act: true, group: "command"),
        Case(say: "Search for flights to Mumbai on Friday.", act: true, group: "command"),
        Case(say: "Close this window.", act: true, group: "command"),
        Case(say: "Can you open my calendar for tomorrow?", act: true, group: "command"),
        Case(say: "Please send a message to Martha saying I will be late.", act: true, group: "command"),
        Case(say: "Scroll down a little.", act: true, group: "command"),
        // Requests with pauses inside.
        Case(say: "Open the browser, [[slnc 600]] open YouTube, [[slnc 600]] and open WhatsApp.", act: true, group: "pauses"),
        Case(say: "Can you open the notes app [[slnc 700]] and write a list for the trip?", act: true, group: "pauses"),
        Case(say: "Go to YouTube [[slnc 800]] and play some music.", act: true, group: "pauses"),
        Case(say: "Find the email from the bank [[slnc 900]] and open the attachment.", act: true, group: "pauses"),
        Case(say: "Create a new document, [[slnc 500]] call it meeting notes, [[slnc 500]] and save it on the desktop.", act: true, group: "pauses"),
        // Requests with no command word at the start.
        Case(say: "I want you to go to YouTube and then WhatsApp as well.", act: true, group: "plain"),
        Case(say: "I need my calendar for today.", act: true, group: "plain"),
        Case(say: "Let's check the weather in Delhi.", act: true, group: "plain"),
        Case(say: "YouTube, please.", act: true, group: "plain"),
        Case(say: "The browser should be open on the news page.", act: true, group: "plain"),
        Case(say: "Would you put this window on the left side?", act: true, group: "plain"),
        Case(say: "I'd like the volume a bit lower.", act: true, group: "plain"),
        Case(say: "New tab with my email.", act: true, group: "plain"),
        // With the name.
        Case(say: "Fasty, what is on my calendar today?", act: true, group: "name"),
        Case(say: "Hey Fasty, [[slnc 400]] take me to the downloads folder.", act: true, group: "name"),
        // Chat that must be ignored.
        Case(say: "I think the meeting went quite well today.", act: false, group: "chat"),
        Case(say: "He said he would call me back after lunch.", act: false, group: "chat"),
        Case(say: "Yesterday we went to that new place near the office.", act: false, group: "chat"),
        Case(say: "No, I don't think that is a good idea.", act: false, group: "chat"),
        Case(say: "What time are you coming home tonight?", act: false, group: "chat"),
        Case(say: "Did you send him the file I asked about?", act: false, group: "chat"),
        Case(say: "Open the door for me, will you, my hands are full.", act: false, group: "chat"),
        Case(say: "Call me when you reach the station.", act: false, group: "chat"),
        Case(say: "That movie was really long but I liked the ending.", act: false, group: "chat"),
    ]

    static func words(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"\[\[slnc \d+\]\]"#, with: " ", options: .regularExpression)
            .lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) }
            .split(separator: " ").map(String.init)
    }

    /// `say` to a 16 kHz mono WAV with 4 s of silence after it; returns the speech length.
    static func render(_ text: String, voice: String, to url: URL) throws -> Double {
        let aiff = url.deletingPathExtension().appendingPathExtension("aiff")
        func run(_ tool: String, _ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 { throw NSError(domain: "talk-check", code: Int(p.terminationStatus)) }
        }
        try run("/usr/bin/say", ["-v", voice, "-o", aiff.path, text])
        let raw = url.deletingPathExtension().appendingPathExtension("raw.wav")
        try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff.path, raw.path])
        var data = try Data(contentsOf: raw)
        // The data chunk is last: lengthen it by 4 s of silence and fix the two sizes.
        guard let r = data.range(of: Data("data".utf8)) else { throw NSError(domain: "talk-check", code: 1) }
        let sizeAt = r.upperBound
        let old = data.subdata(in: sizeAt..<sizeAt + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let pad = 16000 * 2 * 4
        data.append(Data(count: pad))
        func put(_ v: UInt32, at i: Int) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.replaceSubrange(i..<i + 4, with: $0) } }
        put(old + UInt32(pad), at: sizeAt)
        put(UInt32(data.count - 8), at: 4)
        try data.write(to: url)
        try? FileManager.default.removeItem(at: aiff)
        try? FileManager.default.removeItem(at: raw)
        return Double(old) / 32000
    }

    struct Result {
        var heard = 0.0       // share of the sentence's words that arrived
        var acted = false     // any piece became a task, a change or an answer
        var pieces = 0
        var delay: Double?    // end of speech to the first decision that acts (or the last decision)
    }

    static func runOne(_ file: URL, source: [String], speech: Double) async throws -> Result {
        let ear = Ear()
        let stream = try await ear.start(.file(file, speed: 1))
        let started = Date()
        let gate = Gate()
        let task = Task { () -> Result in
            var r = Result()
            var got: [String] = []
            for await e in stream {
                guard case .utterance(let s) = e else { continue }
                r.pieces += 1
                got += words(s.text)
                let d = await gate.decide(Utterance(text: s.text, source: .handsFree),
                                          context: GateContext(mode: .open))
                let acts = d.kind == .task
                if acts, !r.acted {
                    r.acted = true
                    r.delay = Date().timeIntervalSince(started) - s.end
                }
                if acts { await gate.noteAddressed() }
            }
            var pool = got
            var hit = 0
            for w in source { if let i = pool.firstIndex(of: w) { hit += 1; pool.remove(at: i) } }
            r.heard = source.isEmpty ? 1 : Double(hit) / Double(source.count)
            return r
        }
        try await Task.sleep(for: .seconds(speech + 3.6))
        await ear.stop()
        return await task.value
    }

    static func command(_ args: [String]) async throws -> Int32 {
        setvbuf(stdout, nil, _IONBF, 0)
        let voices = (option(args, "--voices") ?? "Rishi,Samantha").split(separator: ",").map(String.init)
        let only = option(args, "--group")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fasty-talk-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        struct Tally { var n = 0, heardFull = 0, right = 0; var delays: [Double] = [] }
        var groups: [String: Tally] = [:]
        var order: [String] = []
        var index = 0
        for c in cases where only == nil || c.group == only {
            for v in voices {
                index += 1
                let file = dir.appendingPathComponent("c\(index).wav")
                let speech = try render(c.say, voice: v, to: file)
                let r = try await runOne(file, source: words(c.say), speech: speech)
                let right = r.acted == c.act
                if groups[c.group] == nil { order.append(c.group) }
                var t = groups[c.group] ?? Tally()
                t.n += 1
                if r.heard >= 0.85 { t.heardFull += 1 }
                if right { t.right += 1 }
                if c.act, let d = r.delay { t.delays.append(d) }
                groups[c.group] = t
                if args.contains("--each") || !right || r.heard < 0.85 {
                    print(String(format: "%@ %@ [%@/%@] heard %.0f%%, %d piece(s), %@", right && r.heard >= 0.85 ? "ok  " : "MISS", c.group, v,
                                 c.act ? "request" : "chat", r.heard * 100, r.pieces, r.acted ? "acted" : "ignored")
                          + "  \"" + c.say.replacingOccurrences(of: #" ?\[\[slnc \d+\]\]"#, with: " …", options: .regularExpression) + "\"")
                }
            }
        }
        print("\ngroup      n   heard in full   decided right   time to act (median)")
        var all = Tally()
        for g in order {
            let t = groups[g]!
            all.n += t.n; all.heardFull += t.heardFull; all.right += t.right; all.delays += t.delays
            let med = t.delays.isEmpty ? "-" : String(format: "%.1f s", t.delays.sorted()[t.delays.count / 2])
            print(String(format: "%-9@ %3d   %3d (%3.0f%%)      %3d (%3.0f%%)      %@", g as NSString, t.n, t.heardFull, 100 * Double(t.heardFull) / Double(t.n),
                         t.right, 100 * Double(t.right) / Double(t.n), med))
        }
        let med = all.delays.isEmpty ? "-" : String(format: "%.1f s", all.delays.sorted()[all.delays.count / 2])
        print(String(format: "%-9@ %3d   %3d (%3.0f%%)      %3d (%3.0f%%)      %@", "all" as NSString, all.n, all.heardFull, 100 * Double(all.heardFull) / Double(max(all.n, 1)),
                     all.right, 100 * Double(all.right) / Double(max(all.n, 1)), med))
        return all.right == all.n && all.heardFull == all.n ? 0 : 1
    }
}
