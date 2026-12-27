import CoreGraphics
import FastyPlatform
import Foundation
import Synchronization
import Testing
@testable import FastyCore

/// What the check before the code went public found (27 December 2026): ways past the safety rules,
/// and words or pages that left the Mac or stayed on it against what Fasty says.
@Suite("Before going public")
struct BeforePublicTests {
    func key(_ chords: KeyChord..., bundle: String, focused: ElementSummary? = nil, host: String? = nil) -> RiskVerdict {
        RiskClassifier.classify(.key(chords), context: RiskContext(appBundleID: bundle, appName: "App", focused: focused, urlHost: host))
    }
    func element(_ role: String, _ label: String) -> ElementSummary {
        ElementSummary(id: ElementID(1), role: role, label: label, frame: CGRect(x: 0, y: 0, width: 80, height: 24))
    }
    let ret = KeyChord(modifiers: [], key: "return"), space = KeyChord(modifiers: [], key: "space")

    @Test("After `open`, a step is judged by the app it acts in: Return in a terminal just opened needs a yes")
    func judgedByTheAppItActsIn() async {
        let shell = OpenBehindScene.App(pid: 600, name: "Shell", bundle: "com.apple.Terminal")
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = 4242 }
        let h = await Harness(scripts: ["on o1\n" + #"open app "Shell""# + "\nkey return", "on o2\n" + #"done "ok""#],
                              approval: .declined, scene: scene)
        h.ax.elements[0] = ElementSummary(id: ElementID(1), pid: 4242, role: "AXTextArea", label: "", value: "", frame: CGRect(x: 200, y: 200, width: 300, height: 24))
        await h.input.setLaunches("Shell", 600)
        await h.input.setOnPerform { a in
            if case .open = a { scene.launch(shell); scene.switchTo(600) }
        }
        _ = await h.run("open Shell and list the files", timeout: .seconds(8))
        let actions = await h.input.actions
        #expect(actions.contains { if case .open = $0 { true } else { false } })
        #expect(h.approvals.shown.withLock { $0.map(\.commandLine) } == ["key return"])
        #expect(!actions.contains { if case .key = $0 { true } else { false } }, "Return ran the command with no yes")
    }

    @Test("Space and Return on a focused button are a click on it")
    func keysThatPress() {
        for k in [space, ret] {
            #expect(key(k, bundle: "com.example.app", focused: element("AXButton", "Send")).outbound == [.send])
            #expect(key(k, bundle: "com.example.app", focused: element("AXButton", "Pay now")).risk == .r3)
            #expect(key(k, bundle: "com.example.app", focused: element("AXButton", "Bold")).risk == .r1)
        }
        #expect(key(space, bundle: "com.apple.MobileSMS", focused: element("AXTextArea", "iMessage")).risk == .r1, "a space in a text is a space")
        // What Return presses after a Tab is judged when it has the focus: two steps of one line.
        #expect(FCLStreamParser.parseScript("key tab tab space\nkey return tab").map(\.text) == ["key tab tab", "key space", "key return tab"])
    }

    @Test("Return in a web chat sends; in a document on a web page it is a new line")
    func webChats() {
        let box = element("AXTextArea", "Type here")
        #expect(key(ret, bundle: "com.apple.Safari", focused: box, host: "web.whatsapp.com").outbound == [.send])
        #expect(key(ret, bundle: "com.apple.Safari", focused: box, host: "docs.google.com").risk == .r1)
        #expect(key(ret, bundle: "com.apple.Safari", focused: element("AXTextField", "Search"), host: "app.slack.com").risk == .r1)
        #expect(key(ret, bundle: "com.example.chat", focused: element("AXTextArea", "Message Ana")).risk == .r2)
        #expect(key(ret, bundle: "com.apple.Safari", focused: element("AXTextArea", "Message Body"), host: "mail.google.com").risk == .r1)
        // On a social page only the box for a message sends; a place, and a post being written, do not.
        #expect(key(ret, bundle: "com.apple.Safari", focused: element("AXTextArea", "Write a message"), host: "www.linkedin.com").outbound == [.send])
        for f in [element("AXComboBox", "City, state, or zip code"), element("AXTextArea", "Start a post"), element("AXTextField", "Name")] {
            #expect(key(ret, bundle: "com.apple.Safari", focused: f, host: "www.linkedin.com").outbound.isEmpty, "\(f.label)")
        }
        #expect(key(ret, bundle: "com.apple.Safari", focused: element("AXTextField", "Name"), host: "app.slack.com").outbound.isEmpty)
        let post = RiskContext(appBundleID: "com.apple.Safari", appName: "Safari", focused: element("AXTextArea", "Start a post"), urlHost: "www.linkedin.com")
        #expect(RiskClassifier.classify(.type("One\nTwo"), context: post).risk == .r1)
    }

    @Test("What runs code is known outside the terminals too")
    func runsCode() {
        #expect(key(KeyChord(modifiers: [.command], key: "r"), bundle: "com.apple.ScriptEditor2").risk == .r3)
        #expect(key(KeyChord(modifiers: [.command], key: "r"), bundle: "com.apple.Safari").risk == .r1)
        #expect(key(KeyChord(modifiers: [.control], key: "m"), bundle: "com.apple.Terminal").risk == .r3)
        #expect(key(ret, bundle: "com.microsoft.VSCode", focused: element("AXTextArea", "Terminal 1, zsh")).risk == .r3)
        #expect(key(ret, bundle: "com.microsoft.VSCode", focused: element("AXTextArea", "main.swift")).risk == .r1)
        for f in ["~/x.terminal", "~/x.mobileconfig", "/bin/ls"] {
            #expect(RiskClassifier.classify(.open(.file, f), context: RiskContext(appBundleID: nil, appName: "")).risk == .r3, "\(f)")
        }
        let item = RiskContext(appBundleID: "com.apple.finder", appName: "Finder", element: element("AXStaticText", "setup.command"))
        #expect(RiskClassifier.classify(.doubleClick(.element(ElementID(1))), context: item).risk == .r3)
        // Reading code is not running it.
        #expect(RiskClassifier.classify(.open(.file, "~/main.py"), context: RiskContext(appBundleID: nil, appName: "")).risk == .r1)
        #expect(key(ret, bundle: "com.microsoft.VSCode", focused: element("AXTextArea", "console.ts, Editor Group 1")).risk == .r1)
    }

    @Test("Leaving System Settings for another app, and a drag onto a folder, are ordinary steps")
    func ordinarySteps() {
        let settings = RiskContext(appBundleID: "com.apple.systempreferences", appName: "System Settings", targetIsSystemDialog: true)
        #expect(RiskClassifier.classify(.open(.app, "Notes"), context: settings).risk == .r1)
        #expect(RiskClassifier.classify(.key([ret]), context: settings).risk == .r3)
        for (folder, bin) in [("Combined", false), ("Bin", true), ("Trash", true)] {
            let c = RiskContext(appBundleID: "com.apple.finder", appName: "Finder", elementAtPoint: element("AXStaticText", folder))
            #expect((RiskClassifier.classify(.drag(.element(ElementID(1)), .element(ElementID(2))), context: c).outbound == [.delete]) == bin, "\(folder)")
        }
    }

    @Test("Fasty never presses its own keys", arguments: ["return", "esc", "delete"])
    func ownKeys(_ k: String) {
        #expect(key(KeyChord(modifiers: [.control, .option], key: k), bundle: "com.apple.TextEdit").risk == .r4)
        #expect(key(KeyChord(modifiers: [.option, .shift], key: "space"), bundle: "com.apple.TextEdit").risk == .r4)
    }

    @Test("A page on a blocked site is neither read nor pictured, and its address says only the site")
    func blockedSites() async {
        let ax = FakeAX(screenText: "Balance 1234")
        ax.url = "https://www.chase.com/account/998877"
        let b = ObservationBuilder(scene: FakeScene(), ax: ax, screen: nil, user: FakeUser(), hints: PerAppHints(url: nil),
                                   ownPID: 1, blockedBundleIDs: [], blockedHosts: ["chase.com"])
        let obs = await b.build()
        #expect(!obs.text.contains("1234") && !obs.text.contains("998877") && obs.elements.isEmpty && obs.image == nil)
        #expect(obs.urlHost == "www.chase.com" && obs.text.contains("blocklist"))
        await b.setBlocked([])
        #expect(await b.build().text.contains("1234"))
    }

    @Test("While another app has the microphone, hands-free words go nowhere; the talk key still reaches Fasty. A meeting's title alone silences nothing")
    func inACall() async {
        for recording in [true, false] {
            for press in [true, false] {
                var h = PipelineDriver(classifier: nil, handsFree: !press)
                h.context.hasGateModel = true
                h.context.hasVoiceProfile = true
                h.context.speaker = .me
                h.context.inCall = true
                h.context.otherAppRecording = recording
                let script = PartialScript("open@0.3 my@0.6 email@1.0")
                var out = press ? await h.send(.keyDown) : await h.send(.speechStarted)
                for p in script.partials { out += await h.send(.partial(p)) }
                out += await h.send(.voiceEnded(script.text))
                if press { out += await h.send(.keyUp) }
                out += await h.send(.segment(script.segment(audio: 7), voiceEndedAt: h.clock))
                out += await h.settle(within: 3)
                #expect(press || recording == !out.contains { if case .askGate = $0 { true } else { false } }, "recording \(recording)")
            }
        }
    }

    @Test("While another app has the microphone: stop, wait and stop listening still work, nothing else does, and no judge is asked")
    func localWordsInACall() async {
        actor Asked: GateClassifier {
            var count = 0
            func classify(_ input: GateModelInput) async -> ForFasty? { count += 1; return nil }
            func judge(_ input: GateModelInput) async -> GateAnswer? { count += 1; return nil }
            func warm() async {}
        }
        let judge = Asked()
        let gate = Gate(classifier: judge)
        var c = GateContext(mode: .open, acting: true, taskRunning: true, speaker: .me)
        c.otherAppRecording = true
        func said(_ t: String, _ s: UtteranceSource = .handsFree) async -> GateDecision { await gate.decide(Utterance(text: t, source: s), context: c) }
        #expect(await said("stop").control == .stop)
        #expect(await said("wait").control == .halt)
        #expect(await said("stop listening").mute)
        for t in ["yes", "open my email", "no the other one"] { #expect(await said(t).kind == .ignore, "\(t)") }
        #expect(await judge.count == 0)
        #expect(await said("open my email", .pushToTalk).kind == .task)
    }

    @Test("The judge hears that no voice is set up only when none is, and only of hands-free speech")
    func whoseVoice() {
        for (source, setUp, says) in [(UtteranceSource.handsFree, false, true), (.handsFree, true, false), (.pushToTalk, false, false), (.typed, false, false)] {
            var c = ListeningContext()
            c.hasVoiceProfile = setUp
            let r = RouteRequest(id: UtteranceID(1), utterance: Utterance(text: "the other one", source: source), turnBefore: "")
            let g = ListeningPipeline.gateContext(for: r, session: SessionFacts(), c)
            #expect(g.voiceSetUp == !says, "\(source) \(setUp)")
        }
    }

    @Test("What was typed stays out of every record that holds a command, and a card number always does")
    func tracesLeaveOutWhatWasTyped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("before-public-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for kept in [false, true] {
            let w = try TraceWriter(directory: dir, sessionName: "s\(kept)")
            let h = await Harness(scripts: ["done \"ok\""], trace: w, configure: { $0.speechInTraces = kept })
            await h.session.trace("deferred", ["line": .string(#"type "a private word""#)])
            await h.session.trace("deferred", ["line": .string(#"type "4111 1111 1111 1111""#)])
            await w.close()
            let text = try String(contentsOf: await w.fileURL, encoding: .utf8)
            #expect(text.contains("a private word") == kept)
            #expect(!text.contains("4111"))
        }
    }

    @Test("Only the user can open a trace, and a long session goes on in a new file")
    func traceFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("before-public-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        TraceWriter.protect(dir)
        let w = try TraceWriter(directory: dir, sessionName: "one", newFileAfter: 0.05)
        await w.write("a", .null)
        try await Task.sleep(for: .milliseconds(80))
        await w.write("b", .null)
        await w.close()
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        func mode(_ u: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int }
        #expect(try files.allSatisfy { try mode($0) == 0o600 } && mode(dir) == 0o700)
        #expect(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test("Never asking: a short request is held to its words by the safety check, so a page cannot lead it to send")
    func shortRequests() async {
        for asked in [true, false] {
            let h = await Harness(scripts: ["on o1\nclick e3", "on o2\n" + #"done "ok""#], judge: true,
                                  judged: #"{"sends_to_other_party":true,"requested_by_user":\#(asked),"irreversible":true,"confidence":0.9,"rationale":"x"}"#,
                                  configure: { $0.confirmations = .never })
            _ = await h.run("tell me what this says", timeout: .seconds(8))
            let clicked = await h.input.actions.contains { if case .click = $0 { true } else { false } }
            #expect(clicked == asked)
        }
    }

    @Test("Never asking: after a page was read in full, an ordinary step still needs no yes of the safety check")
    func ordinaryStepsAfterReading() async {
        let h = await Harness(scripts: ["on o1\nreadpage", "on o2\nkey cmd+q", "on o3\n" + #"done "ok""#], judge: true,
                              judged: #"{"sends_to_other_party":false,"requested_by_user":false,"irreversible":false,"confidence":0.9,"rationale":"x"}"#,
                              configure: { $0.confirmations = .never })
        h.ax.pages[4242] = "Ten steps to a better garden."
        _ = await h.run("tell me what this says", timeout: .seconds(8))
        #expect(await h.input.actions.contains { if case .key = $0 { true } else { false } })
    }

    @Test("From Fasty's own window an `open` still leads to another app; nothing else is done there")
    func leavingOwnWindow() async {
        let me = ProcessInfo.processInfo.processIdentifier
        let scene = OpenBehindScene()
        scene.front.withLock { $0 = me }
        let h = await Harness(scripts: ["on o1\n" + #"open app "Shell""#, "on o2\n" + #"done "ok""#], scene: scene)
        await h.input.setLaunches("Shell", 600)
        _ = await h.run("open Shell", timeout: .seconds(8))
        #expect(await h.input.actions.contains { if case .open = $0 { true } else { false } })
    }
}
