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
        #expect(RiskClassifier.pressesUnseen([KeyChord(modifiers: [], key: "tab"), space]))
        #expect(!RiskClassifier.pressesUnseen([ret, KeyChord(modifiers: [], key: "tab")]))
    }

    @Test("Return in a web chat sends; in a document on a web page it is a new line")
    func webChats() {
        let box = element("AXTextArea", "Type here")
        #expect(key(ret, bundle: "com.apple.Safari", focused: box, host: "web.whatsapp.com").outbound == [.send])
        #expect(key(ret, bundle: "com.apple.Safari", focused: box, host: "docs.google.com").risk == .r1)
        #expect(key(ret, bundle: "com.apple.Safari", focused: element("AXTextField", "Search"), host: "app.slack.com").risk == .r1)
        #expect(key(ret, bundle: "com.example.chat", focused: element("AXTextArea", "Message Ana")).risk == .r2)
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
    }

    @Test("Fasty never presses its own keys", arguments: ["return", "esc", "delete"])
    func ownKeys(_ k: String) {
        #expect(key(KeyChord(modifiers: [.control, .option], key: k), bundle: "com.apple.TextEdit").risk == .r4)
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

    @Test("In a call, or while another app listens, hands-free words go nowhere; the talk key still reaches Fasty")
    func inACall() async {
        for call in [true, false] {
            for press in [true, false] {
                var h = PipelineDriver(classifier: nil, handsFree: !press)
                h.context.hasGateModel = true
                h.context.hasVoiceProfile = true
                h.context.speaker = .me
                h.context.inCall = call
                h.context.otherAppRecording = !call
                let script = PartialScript("open@0.3 my@0.6 email@1.0")
                var out = press ? await h.send(.keyDown) : await h.send(.speechStarted)
                for p in script.partials { out += await h.send(.partial(p)) }
                out += await h.send(.voiceEnded(script.text))
                if press { out += await h.send(.keyUp) }
                out += await h.send(.segment(script.segment(audio: 7), voiceEndedAt: h.clock))
                out += await h.settle(within: 3)
                let left = out.contains { switch $0 { case .askGate, .route, .transcribe: true; default: false } }
                #expect(left == press, "call \(call), press \(press)")
            }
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
}
