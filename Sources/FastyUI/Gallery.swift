import AppKit
import FastyCore
import FastyPlatform
import SwiftUI

/// Renders every Fasty screen and state to PNG files, in light and dark, without showing
/// anything on screen: the island in each state and placement, the overlay, the confirmation
/// card, onboarding, settings, the menu bar icons, the app icon and the social card. Used by
/// `fasty-gallery` for review and by the build to make the app icon.
@MainActor
public enum FastyGallery {
    public struct Shot: Sendable {
        public var file: String
        public var title: String
        public var group: String
    }

    /// The stage alone, one picture a sample.
    public static func renderStage(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in 0..<24 {
            try png(StageSheet(sample: n), dark: false, scale: 1).write(to: dir.appendingPathComponent(String(format: "stage-%02d.png", n)))
        }
    }

    /// The picture behind the install window, in both sizes a screen may want.
    public static func renderInstall(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png(InstallBackground(), dark: false, scale: 1).write(to: dir.appendingPathComponent("install.png"))
        try png(InstallBackground(), dark: false, scale: 2).write(to: dir.appendingPathComponent("install@2x.png"))
    }

    /// Renders all shots into `dir` and writes `index.html` to browse them.
    @discardableResult
    public static func renderAll(to dir: URL) throws -> [Shot] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var shots: [Shot] = []
        func save<V: View>(_ name: String, _ title: String, _ group: String, dark: Bool, scale: CGFloat = 2, @ViewBuilder _ view: () -> V) throws {
            let file = "\(name)-\(dark ? "dark" : "light").png"
            try png(view(), dark: dark, scale: scale).write(to: dir.appendingPathComponent(file))
            shots.append(Shot(file: file, title: "\(title) · \(dark ? "dark" : "light")", group: group))
        }

        for dark in [false, true] {
            try save("moods", "Fasty's ten moods", "1 Character", dark: dark) { MoodSheet() }
            try save("lockup", "Lockup and speaking sparks", "1 Character", dark: dark) { LockupSheet() }
            try save("menubar", "Menu bar icon states", "1 Character", dark: dark) { MenuBarSheet(dark: dark) }

            try save("flow", "The whole flow, on a Mac screen", "2 Fasty on screen", dark: dark, scale: 1.5) { FlowSheet() }
            for s in IslandSample.allCases {
                try save("island-\(s.rawValue)", s.title, "3 Every state", dark: dark) {
                    DesktopCrop(width: 640, height: s.cropHeight) { IslandSample.view(s) }
                }
            }
            try save("island-placements", "Top right and bottom centre", "4 Placement", dark: dark) { OtherPlacementsSheet() }
            try save("placements", "Where Fasty sits", "4 Placement", dark: dark, scale: 1) { PlacementSheet() }
            try save("overlay", "On-screen overlay: target ring and Fasty's pointer", "5 Overlay and cards", dark: dark, scale: 1.5) { OverlaySheet() }
            for (n, title) in [(0, "A part of the screen"), (1, "An idea in parts"), (2, "Steps one after the other"), (3, "Groups"), (4, "A matrix, at its second part"), (5, "A table"), (6, "A timeline"),
                               (7, "A cycle"), (8, "Layers"), (9, "A chart"), (10, "A curve"), (11, "A tree"), (12, "Words of a page"), (13, "Marks with a meaning")] {
                try save("stage-\(n + 1)", "The stage · \(title)", "5 Overlay and cards", dark: dark, scale: 1) { StageSheet(sample: n) }
            }
            try save("confirmation", "Ask-before-sending card", "5 Overlay and cards", dark: dark) {
                ConfirmationView(request: GallerySamples.approval, approve: {}, decline: {})
            }
            // What a new user sees, in order; then the steps once they are done.
            for step in OnboardingStep.allCases {
                for after in [false, true] where !after || [.permissions, .key, .selfTest, .voice].contains(step) {
                    try save("onboarding-\(step.rawValue + 1)-\(step.title.lowercased().replacingOccurrences(of: " ", with: "-"))\(after ? "-after" : "")",
                             "Setup \(step.rawValue + 1) · \(step.title)\(after ? ", done" : "")", "6 Windows", dark: dark, scale: 1.5) {
                        OnboardingView(model: GallerySamples.onboardingModel(step, after: after), step: step, demoMoment: step == .breath ? 2.3 : nil)
                            .frame(width: 600, height: 640)
                    }
                }
            }
            try save("onboarding-6-your-voice-reading", "Setup 6 · Your voice, reading", "6 Windows", dark: dark, scale: 1.5) {
                let m = GallerySamples.onboardingModel(.voice, after: false)
                m.enrolment = EnrolmentMeter(level: 0.62, heard: 0.6)
                return EnrolmentView(model: m, enroller: GalleryVoice(), embedded: true, phase: .recording)
                    .padding(40).frame(width: 600).background(FastyTheme.ground).foregroundStyle(FastyTheme.text)
            }
            try save("onboarding-4-quick-test-running", "Setup 4 · Quick test, working", "6 Windows", dark: dark, scale: 1.5) {
                let m = GallerySamples.onboardingModel(.selfTest, after: false)
                m.selfTestRunning = true
                m.practice = Practice(ticked: true, text: "Hello fro")
                m.selfTest = Array(GallerySamples.selfTest.prefix(2))
                return OnboardingView(model: m, step: .selfTest).frame(width: 600, height: 640)
            }
            try save("onboarding-4-quick-test-details", "Setup 4 · Quick test, details", "6 Windows", dark: dark, scale: 1.5) {
                SelfTestDetails(results: GallerySamples.selfTest)
            }
            try save("settings", "Settings", "6 Windows", dark: dark, scale: 1.5) {
                SettingsView(model: GallerySamples.model()).frame(width: 560, height: 900)
            }

            // Task capsules (TASK_ARCHITECTURE §5).
            for (n, title) in [(1, "One task"), (5, "Five tasks"), (8, "Eight tasks: five, then +3 more")] {
                try save("capsules-\(n)", "Task capsules · \(title)", "9 Task capsules", dark: dark) {
                    DesktopCrop(width: 520, height: 300, alignment: .bottomTrailing) { CapsuleSample(tasks: IslandSample.capsuleTasks(n)) }
                }
            }
            try save("capsules-checklist", "Task capsules · a checklist opened", "9 Task capsules", dark: dark) {
                DesktopCrop(width: 520, height: 360, alignment: .bottomTrailing) {
                    CapsuleSample(tasks: IslandSample.capsuleTasks(3), open: 0, hovered: 0)
                }
            }

            // Personality through motion (realtime X5) and the one-breath demo (X4 part 2).
            try save("motion-reactions", "Fasty's reactions, frame by frame", "10 Motion", dark: dark) { ReactionSheet() }
            try save("motion-states", "Listening, hearing you, working, stop, done", "10 Motion", dark: dark) { MotionStatesSheet() }
            try save("motion-breath", "First run: “Say it all in one breath”, the demo's moments", "10 Motion", dark: dark, scale: 1.5) { BreathSheet() }

            // Listening (docs/LISTENING_REDESIGN.md).
            try save("voice-states", "The listening states, on the icon and the menu bar", "8 Smart listening", dark: dark) { VoiceStatesSheet(dark: dark) }
            try save("voice-settings", "Settings › Your voice", "8 Smart listening", dark: dark, scale: 1.5) {
                Form { YourVoiceSection(model: GallerySamples.smartModel()) }
                    .formStyle(.grouped).scrollDisabled(true)
                    .frame(width: 560, height: 740)
                    .background(FastyTheme.ground)
            }
            for (name, phase) in [("reading", EnrolmentView.Phase.recording), ("retry", .retry), ("done", .done)] {
                try save("enrolment-\(name)", "Voice enrolment · \(name)", "8 Smart listening", dark: dark, scale: 1.5) {
                    EnrolmentView(model: GallerySamples.smartModel { $0.enrolment = EnrolmentMeter(level: 0.62, heard: 0.6) }, enroller: GalleryVoice(), phase: phase)
                }
            }
            try save("shadow-review", "The evening review of the learning days", "8 Smart listening", dark: dark, scale: 1.5) {
                ShadowReviewView(reviewer: GalleryVoice(), samples: GalleryVoice.sampleList, index: 3, loaded: true)
            }
            try save("test-recorder", "Recording test clips (set A)", "8 Smart listening", dark: dark, scale: 1.5) {
                TestRecorderView(recorder: GalleryVoice(), index: 61, recording: true, recorded: 61, ambient: false)
            }
        }
        try png(AppIconView(size: 512), dark: false, scale: 2).write(to: dir.appendingPathComponent("app-icon.png"))
        shots.append(Shot(file: "app-icon.png", title: "App icon", group: "7 Brand"))
        try png(AppIconView(size: 512, light: true), dark: false, scale: 2).write(to: dir.appendingPathComponent("app-icon-white.png"))
        shots.append(Shot(file: "app-icon-white.png", title: "Icon on a white squircle (docs and website)", group: "7 Brand"))
        try png(StickerSheet(), dark: false, scale: 2).write(to: dir.appendingPathComponent("sticker-sheet.png"))
        shots.append(Shot(file: "sticker-sheet.png", title: "Sticker sheet", group: "7 Brand"))
        try png(SocialCard(), dark: false, scale: 1).write(to: dir.appendingPathComponent("social-card.png"))
        shots.append(Shot(file: "social-card.png", title: "Social card (1200 × 630)", group: "7 Brand"))
        try png(ReadmeHeader(dark: false), dark: false, scale: 2).write(to: dir.appendingPathComponent("readme-header-light.png"))
        try png(ReadmeHeader(dark: true), dark: true, scale: 2).write(to: dir.appendingPathComponent("readme-header-dark.png"))
        shots.append(Shot(file: "readme-header-light.png", title: "README header · light", group: "7 Brand"))
        shots.append(Shot(file: "readme-header-dark.png", title: "README header · dark", group: "7 Brand"))
        try index(shots).write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        return shots
    }

    /// Writes an `.iconset` folder for `iconutil` (16 to 1024 px).
    public static func renderIconSet(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try png(AppIconView(size: CGFloat(px)), dark: false, scale: 1).write(to: dir.appendingPathComponent(name))
            }
        }
    }

    /// Renders a view to PNG data through an off-screen window, so AppKit-backed controls
    /// (switches, fields, pickers) draw as they do in the app.
    public static func png<V: View>(_ view: V, dark: Bool, scale: CGFloat) throws -> Data {
        _ = NSApplication.shared
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let root = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .tint(FastyTheme.listening)
        let host = NSHostingView(rootView: root)
        host.appearance = appearance
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        host.layoutSubtreeIfNeeded()
        host.display()

        let px = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px.width), pixelsHigh: Int(px.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw CocoaError(.fileWriteUnknown)
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    static func index(_ shots: [Shot]) -> String {
        var groups: [String: [Shot]] = [:]
        for s in shots { groups[s.group, default: []].append(s) }
        var body = ""
        for g in groups.keys.sorted() {
            body += "<h2>\(g.dropFirst(2))</h2><div class=grid>"
            for s in groups[g] ?? [] {
                let dark = s.file.contains("-dark")
                body += "<figure class=\"\(dark ? "d" : "l")\"><a href=\"\(s.file)\"><img src=\"\(s.file)\" alt=\"\(s.title)\"></a><figcaption>\(s.title)</figcaption></figure>"
            }
            body += "</div>"
        }
        return """
        <!DOCTYPE html><html lang=en><meta charset=utf-8><title>Fasty · UI gallery</title>
        <meta name=viewport content="width=device-width,initial-scale=1">
        <style>
        body{margin:0;font:15px/1.5 -apple-system,system-ui,sans-serif;background:#F7F8FA;color:#111214}
        main{max-width:1280px;margin:0 auto;padding:40px 28px 80px}
        h1{font-size:30px;letter-spacing:-.02em;margin:0 0 6px} p{color:#5E636B;margin:0 0 20px}
        h2{font-size:18px;margin:36px 0 12px}
        .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:14px}
        figure{margin:0;border:1px solid #E4E6EA;border-radius:14px;padding:14px;display:flex;flex-direction:column;gap:8px}
        figure.l{background:#FFFFFF} figure.d{background:#0B0C0E;border-color:#26282C} figure.d figcaption{color:#A3A8B0}
        img{max-width:100%;height:auto;display:block;margin:auto} figcaption{font-size:12px;color:#5E636B}
        </style><main><h1>Fasty · UI gallery</h1>
        <p>Rendered from the app's own SwiftUI views by <code>swift run fasty-gallery</code>. Light and dark.</p>
        \(body)</main></html>
        """
    }
}

// MARK: - Samples

@MainActor
enum GallerySamples {
    static func model(_ configure: (AppModel) -> Void = { _ in }) -> AppModel {
        var s = AppSettings()
        s.listeningMode = .holdToTalk
        let m = AppModel(settings: s)
        m.mode = .full
        m.apiKeyDescription = "sk-…4f2a, from Keychain"
        for p in [PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording, .microphone, .speechRecognition] {
            m.permissions[p] = .granted
        }
        m.spend = 0.042
        configure(m)
        return m
    }

    /// Just talk, with your voice set up.
    static func smartModel(_ configure: (AppModel) -> Void = { _ in }) -> AppModel {
        model { m in
            m.settings.listeningMode = .handsFree
            m.voiceProfiles = ["MacBook Pro Microphone"]
            configure(m)
        }
    }

    static let selfTest = [
        SelfTestResult(.permissions, true, "All on, and they work."),
        SelfTestResult(.box, true, "A real click, in this window."),
        SelfTestResult(.typing, true, "Real key presses, in this window."),
        SelfTestResult(.notice, true, "Fasty heard its own typing, so it hears yours and stops when you take over."),
        SelfTestResult(.screen, true, "One look, 1512 × 982. It was not kept."),
        SelfTestResult(.openAI, true, "It answered in 0.8 s."),
    ]

    static func onboardingModel(_ step: OnboardingStep, after: Bool) -> AppModel {
        model { m in
            m.settings.listeningMode = AppSettings().listeningMode
            if step == .permissions, !after {
                m.permissions = [.accessibility: .granted, .postEvents: .granted, .inputMonitoring: .denied, .screenRecording: .denied,
                                 .microphone: .notDetermined, .speechRecognition: .notDetermined]
                m.askedPermissions = [.accessibility, .inputMonitoring]
                m.mode = .accessibilityOnly
            }
            if step == .key, !after { m.apiKeyDescription = nil }
            if step == .voice {
                m.voiceEnroller = { GalleryVoice() }
                if after { m.voiceProfiles = ["MacBook Pro Microphone"] }
            }
            if step == .breath || step == .done { m.voiceProfiles = ["MacBook Pro Microphone"] }
            if step == .selfTest, after {
                m.practice = Practice(ticked: true, text: "Hello from Fasty")
                m.selfTest = selfTest
            }
        }
    }

    static let approval = ApprovalRequest(
        title: "Send the email to Martha?",
        detail: "To: martha@example.com\nSubject: Q3 deck\nAttachment: Q3-review.key (4.2 MB)",
        commandLine: "click \"Send\" (button, Mail › New Message)", risk: .r3,
        reasons: ["sends a message", "leaves your Mac"], appName: "Mail", countdownSeconds: nil, approveOnTimeout: false,
        binding: "gallery")
}

/// Island states worth seeing, with a model set up for each.
@MainActor
enum IslandSample: String, CaseIterable {
    case ready, listening, thinking, working, waiting, question, confirming, reply, done, typing, driving, setup, problem, micOff
    case queued, gotIt, halted, stopped, notCaught, opensBehind, switched, leftOpen
    case history, learning, hearingYou, voiceMicOff
    case stopHeard

    var title: String {
        switch self {
        case .ready: "At launch, or “Show Fasty”: how to talk to it"
        case .listening: "You speak: your words, live"
        case .thinking: "Thinking"
        case .working: "Working: what Fasty is doing"
        case .waiting: "Waiting for an app"
        case .question: "A question: click an answer or say it"
        case .confirming: "Before sending: the card under Fasty"
        case .reply: "Fasty's answer (spoken, with sparks)"
        case .done: "Done, then Fasty leaves the screen"
        case .typing: "Typing (⌥⇧Space or click Fasty)"
        case .driving: "You took over"
        case .setup: "Something in setup needs you"
        case .problem: "A problem"
        case .micOff: "Hands-free, mic off"
        case .queued: "A second request while working: “Next: …”, and +2 by Fasty"
        case .gotIt: "A change while working"
        case .halted: "“No, wait”: paused to hear the change"
        case .stopped: "Stopped, with tasks waiting"
        case .notCaught: "Not understood while you're talking to Fasty"
        case .opensBehind: "Opened while you spoke, not in front yet: “Safari ready”"
        case .switched: "“Open Safari, no, Chrome”: one line for the change"
        case .leftOpen: "Not wanted, but you had moved on: left as it is"
        case .history: "Click the icon: the last 5 lines, above the field"
        case .learning: "The learning days: a small “Learning” mark"
        case .hearingYou: "Smart listening: hearing you"
        case .voiceMicOff: "Not listening: the bolt with a slash"
        case .stopHeard: "“Stop” heard: Fasty stands still and the ring holds in silver until you go quiet"
        }
    }

    var cropHeight: CGFloat {
        switch self {
        case .confirming: 330
        case .history: 310
        case .question, .reply, .setup, .problem: 190
        default: 160
        }
    }

    func model() -> AppModel {
        GallerySamples.model { m in
            switch self {
            case .ready, .typing:
                break
            case .listening:
                m.state = .listening
                m.listening = true
                m.transcript = "Email the Q3 deck to Martha and say"
            case .thinking:
                m.state = .planning
            case .working:
                m.state = .acting
                m.currentStep = "click · Attach"
                m.thought = "Opening a new message in Mail."
            case .waiting:
                m.state = .watching
                m.currentStep = "wait · Mail"
            case .question:
                m.state = .watching
                m.pendingQuestion = PendingQuestion(text: "Which Martha?", options: ["Martha Shah", "Martha Rao", "Someone else"])
            case .confirming:
                m.state = .confirming
                m.thought = "Ready to send. Needs your OK."
            case .reply:
                m.reply = "Sent. Martha has the deck, with a note saying the numbers are final."
                m.justFinished = true
                m.speech.show([0.9, 0.55, 0.75, 0.4])
            case .done:
                m.justFinished = true
            case .driving:
                m.state = .paused
            case .setup:
                m.permissions[.screenRecording] = .denied
                m.mode = .accessibilityOnly
            case .problem:
                m.state = .degraded
                m.stateMessage = "The OpenAI API didn't answer three times. Check your connection, then try again."
            case .micOff:
                m.settings.listeningMode = .handsFree
                m.microphoneMuted = true
            case .queued:
                m.state = .acting
                m.thought = "Opening the Q3 deck"
                m.brief = "Next: add lunch with Rao to my calendar"
                m.taskList = Self.tasks(running: 1, queued: 2)
            case .gotIt:
                m.state = .acting
                m.brief = "Got it: and cc Ana"
                m.taskList = Self.tasks(running: 1, queued: 0)
            case .halted:
                m.state = .paused
                m.stateMessage = "Paused. What should I change? · say continue"
            case .stopped:
                m.brief = "Stopped. 2 more waiting · say continue"
                m.taskList = Self.tasks(running: 0, queued: 2)
            case .notCaught:
                m.brief = "Didn't catch that: ‘the blue one or the…’"
            case .opensBehind:
                m.showOutcome(.ready("Safari"))
            case .switched:
                m.showOutcome(.switched(to: "Chrome"))
            case .leftOpen:
                m.showOutcome(.leftOpen("Safari"))
            case .history:
                m.settings.listeningMode = .handsFree
                let now = Date()
                m.remember(.user, "Email the Q3 deck to Martha", at: now.addingTimeInterval(-420))
                m.remember(.question, "Which Martha?", at: now.addingTimeInterval(-400))
                m.remember(.notice, "Next: add lunch with Rao to my calendar", at: now.addingTimeInterval(-380))
                m.remember(.reply, "Sent. Martha has the deck, with a note saying the numbers are final.", at: now.addingTimeInterval(-200))
            case .learning:
                m.settings.listeningMode = .handsFree
                m.voiceState = .shadow
                m.state = .acting
                m.thought = "Opening a new message in Mail."
            case .hearingYou:
                m.settings.listeningMode = .handsFree
                m.voiceState = .hearingYou
                m.listening = true
                m.transcript = "Open WhatsApp and send a message to Ravi saying I will be ten minutes late for the review, and then add lunch with Rao on Friday"
            case .voiceMicOff:
                m.settings.listeningMode = .handsFree
                m.microphoneMuted = true
            case .stopHeard:
                m.state = .acting
                m.thought = "Filling in the form"
                m.taskList = Self.tasks(running: 1, queued: 0)
                m.softStop(true)
            }
        }
    }

    /// Tasks as the capsules show them, in every state.
    static func capsuleTasks(_ n: Int) -> [TaskSummary] {
        let now = Date()
        func part(_ i: Int, _ text: String, _ status: ChecklistItem.Status, _ result: String? = nil) -> ChecklistItem {
            var p = ChecklistItem(number: i, text: text, origin: .request)
            p.status = status
            p.produced = result
            return p
        }
        let all: [TaskSummary] = [
            TaskSummary(id: UUID(), label: "t1", text: "", status: .running, detail: nil,
                        title: "find Anthropic's new research and put it in a Google Doc", progress: "1 of 3 done",
                        parts: [part(1, "find the new research", .done, "3 reports: agentic misalignment, model welfare, interpretability"),
                                part(2, "put them in a Google Doc", .open), part(3, "add the dates", .open)],
                        outcome: "Opened docs.google.com", outcomeAt: now),
            TaskSummary(id: UUID(), label: "t2", text: "", status: .waiting, detail: "Which Martha?", title: "email the Q3 deck to Martha"),
            TaskSummary(id: UUID(), label: "t3", text: "", status: .queued, detail: nil, title: "add lunch with Rao on Friday at one"),
            TaskSummary(id: UUID(), label: "t4", text: "", status: .done, detail: nil, title: "open YouTube", endedAt: now,
                        outcome: "Opened youtube.com"),
            TaskSummary(id: UUID(), label: "t5", text: "", status: .paused, detail: nil, title: "rename the slides to Launch plan", pause: .stopped),
            TaskSummary(id: UUID(), label: "t6", text: "", status: .queued, detail: nil, title: "turn on do not disturb"),
            TaskSummary(id: UUID(), label: "t7", text: "", status: .failed, detail: "The site was down", title: "check the train times", endedAt: now),
            TaskSummary(id: UUID(), label: "t8", text: "", status: .queued, detail: nil, title: "share the doc with the team"),
        ]
        // Numbered in the order made; the first task's rows take 1 and the numbers after the last task.
        return Array(all.prefix(n)).enumerated().map { i, t in
            var t = t
            t.number = i + 1
            for p in t.parts.indices.dropFirst() { t.parts[p].number = all.count + p }
            return t
        }
    }

    static func tasks(running: Int, queued: Int) -> [TaskSummary] {
        (0..<running).map { TaskSummary(id: UUID(), label: "t\($0 + 1)", text: "Email the Q3 deck to Martha", status: .running, detail: nil) }
            + (0..<queued).map { TaskSummary(id: UUID(), label: "t\($0 + 2)", text: "Add lunch with Rao", status: .queued, detail: nil) }
    }

    static func view(_ s: IslandSample, align: IslandAlign = .center, bubbleAbove: Bool = false) -> some View {
        let island = IslandState()
        island.align = align
        island.bubbleAbove = bubbleAbove
        island.pinned = s == .ready || s == .micOff || s == .voiceMicOff
        island.typing = s == .typing || s == .history
        return VStack(spacing: -6) {
            IslandView(model: s.model(), island: island, actions: .none)
            if s == .confirming {
                ConfirmationView(request: GallerySamples.approval, approve: {}, decline: {})
                    .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
            }
        }
    }
}

/// The top of a MacBook screen: wallpaper, a window, the menu bar with the notch and Fasty's
/// menu bar icon. The island hangs under the notch as it does on a Mac.
/// A strip of menu bar, for small desktop sketches.
struct MenuBarStrip: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(scheme == .dark ? Color(hex: 0x1D1F23) : Color(hex: 0xEDEEF1))
    }
}

struct DesktopCrop<Content: View>: View {
    var width: CGFloat = 760
    var height: CGFloat = 260
    /// Where the island goes.
    var alignment: Alignment = .top
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme

    static var menuBarHeight: CGFloat { 32 }

    var body: some View {
        let dark = scheme == .dark
        ZStack(alignment: .top) {
            LinearGradient(colors: dark ? [Color(hex: 0x253247), Color(hex: 0x0F141C)] : [Color(hex: 0xC4D1E2), Color(hex: 0x8497B3)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // A Mail window behind.
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 11) }
                    Spacer()
                }
                .padding(.horizontal, 14).frame(height: 38)
                ForEach(0..<max(0, min(6, Int((height - Self.menuBarHeight - 70) / 30))), id: \.self) { i in
                    HStack {
                        RoundedRectangle(cornerRadius: 3).fill(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
                            .frame(width: CGFloat([220, 160, 260, 120, 300, 180][i]), height: 9)
                        Spacer()
                    }
                    .padding(.horizontal, 18).frame(height: 30)
                }
                Spacer()
            }
            .frame(width: width - 140, height: max(60, height - Self.menuBarHeight - 26), alignment: .top)
            .clipped()
            .background(RoundedRectangle(cornerRadius: 11).fill(dark ? Color(hex: 0x1E2024) : Color(hex: 0xFCFCFD)))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(dark ? Color.white.opacity(0.1) : Color.black.opacity(0.08)))
            .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
            .padding(.top, Self.menuBarHeight + 26)
            // Menu bar.
            HStack(spacing: 18) {
                Text("Mail").fontWeight(.bold)
                Text("File"); Text("Edit"); Text("View")
                Spacer()
                CharacterView(size: 15, silhouetteOnly: true)
                Image(systemName: "wifi")
                Text("Fri 9:41")
            }
            .font(.system(size: 13))
            .foregroundStyle(dark ? Color.white : Color.black)
            .padding(.horizontal, 16)
            .frame(height: Self.menuBarHeight)
            .background(dark ? Color.black.opacity(0.35) : Color.white.opacity(0.5))
            // The notch.
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                .fill(Color.black)
                .frame(width: 190, height: Self.menuBarHeight)
                .frame(maxWidth: .infinity)
            content
                .padding(.top, Self.menuBarHeight + IslandController.topGap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
        .frame(width: width, height: height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// The whole flow on one sheet, as it happens on a Mac.
struct FlowSheet: View {
    let steps: [(IslandSample, String)] = [
        (.ready, "1  At launch Fasty shows for a moment, then leaves only its menu bar icon"),
        (.listening, "2  You talk: your words appear under Fasty"),
        (.working, "3  Fasty works: one line says what it's doing; hover Fasty to stop"),
        (.question, "4  When something is unclear, it asks"),
        (.confirming, "5  Before it sends, deletes or pays, a small card under Fasty"),
        (.reply, "6  The answer, spoken, with the sparks moving with Fasty's voice"),
        (.done, "7  Done, and Fasty leaves the screen"),
        (.typing, "Typing instead: ⌥⇧Space, or click Fasty"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fasty on screen").font(.system(size: 22, weight: .semibold))
                Text("A small Fasty under the notch and one line of text. Nothing else. When there is nothing to say, it leaves the screen.")
                    .font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 22, verticalSpacing: 22) {
                ForEach(0..<(steps.count + 1) / 2, id: \.self) { row in
                    GridRow {
                        ForEach(row * 2..<min(steps.count, row * 2 + 2), id: \.self) { i in
                            VStack(alignment: .leading, spacing: 8) {
                                DesktopCrop(width: 640, height: steps[i].0 == .confirming ? 330 : 200) { IslandSample.view(steps[i].0) }
                                Text(steps[i].1).font(.system(size: 12.5, weight: .medium)).foregroundStyle(FastyTheme.text)
                            }
                        }
                    }
                }
            }
        }
        .padding(28)
        .background(FastyTheme.ground)
    }
}

/// The island at the top right and at the bottom centre.
struct OtherPlacementsSheet: View {
    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                DesktopCrop(width: 520, height: 200, alignment: .topTrailing) {
                    IslandSample.view(.working, align: .trailing).padding(.trailing, 4)
                }
                Text("Top right").font(.system(size: 12, weight: .medium))
            }
            VStack(alignment: .leading, spacing: 8) {
                DesktopCrop(width: 520, height: 200, alignment: .bottom) {
                    IslandSample.view(.listening, bubbleAbove: true)
                }
                Text("Bottom centre: the bubble opens upwards").font(.system(size: 12, weight: .medium))
            }
        }
        .padding(24)
        .background(FastyTheme.ground)
        .foregroundStyle(FastyTheme.text)
    }
}

// MARK: - Sheets

struct MoodSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                ForEach(FastyMood.allCases, id: \.self) { m in
                    VStack(spacing: 8) {
                        CharacterView(mood: m, size: 96)
                        Text(m.title).font(.system(size: 11, weight: .semibold))
                        HStack(spacing: 10) {
                            CharacterView(mood: m, size: 28)
                            CharacterView(mood: m, size: 16)
                        }
                    }
                    .frame(width: 104)
                }
            }
        }
        .padding(28)
        .foregroundStyle(FastyTheme.text)
        .background(FastyTheme.ground)
    }
}

struct LockupSheet: View {
    var body: some View {
        HStack(spacing: 48) {
            FastyLockup(size: 48)
            CharacterView(size: 120, echo: true, sparks: [0.95, 0.6, 0.8, 0.45])
            CharacterView(size: 120, echo: true)
        }
        .padding(36)
        .background(FastyTheme.ground)
    }
}

struct MenuBarSheet: View {
    let dark: Bool
    var body: some View {
        let states: [(String, MenuBarIcon.Dot?, Bool)] = [
            ("Ready", nil, false), ("Listening", .listening, false), ("Working", .working, false),
            ("Needs you", .needsYou, false), ("Mic off", nil, true),
        ]
        HStack(spacing: 22) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, s in
                VStack(spacing: 8) {
                    Image(nsImage: MenuBarIcon.image(dot: s.1, micOff: s.2))
                        .renderingMode(s.1 == nil ? .template : .original)
                        .foregroundStyle(dark ? Color.white : Color.black)
                        .frame(width: 40, height: 26)
                        .background(RoundedRectangle(cornerRadius: 5).fill(dark ? Color(hex: 0x1D1F23) : Color(hex: 0xEDEEF1)))
                    Text(s.0).font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                }
            }
        }
        .padding(24)
        .background(FastyTheme.ground)
    }
}

/// A desktop with the island in each placement, including the six snap spots for "Where I drag it".
struct PlacementSheet: View {
    var body: some View {
        HStack(spacing: 24) {
            screen("Automatic · at the notch") { s in
                pill(s, notch: true).position(x: s.width / 2, y: 44)
            }
            screen("Top right (Macs without a notch)") { s in
                pill(s, notch: false).position(x: s.width - 40, y: 46)
            }
            screen("Bottom centre") { s in
                pill(s, notch: false).position(x: s.width / 2, y: s.height - 24)
            }
            screen("Where I drag it: snaps to six spots") { s in
                ForEach(0..<6, id: \.self) { i in
                    let col = CGFloat(i % 3)
                    let x = col == 0 ? 82 : (col == 1 ? s.width / 2 : s.width - 82)
                    let y = i < 3 ? 46.0 : s.height - 30
                    RoundedRectangle(cornerRadius: 14).strokeBorder(FastyTheme.flash, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: 80, height: 40).position(x: x, y: y)
                }
                pill(s, notch: false).position(x: s.width - 82, y: s.height - 24)
            }
        }
        .padding(24)
        .background(FastyTheme.ground)
        .foregroundStyle(FastyTheme.text)
    }

    func screen<C: View>(_ title: String, @ViewBuilder _ content: @escaping (CGSize) -> C) -> some View {
        let size = CGSize(width: 420, height: 270)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(hex: 0x8FA6C4), Color(hex: 0x3E4A5E)], startPoint: .topLeading, endPoint: .bottomTrailing)
                MenuBarStrip().frame(height: 22).mask(Rectangle().frame(height: 22)).frame(maxHeight: .infinity, alignment: .top)
                content(size)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(title).font(.system(size: 12, weight: .semibold))
        }
    }

    func pill(_ s: CGSize, notch: Bool) -> some View {
        VStack(spacing: 3) {
            Circle().fill(FastyTheme.ground).frame(width: 18, height: 18)
                .overlay(CharacterView(mood: .working, size: 12))
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            Text("Opening Mail").font(.system(size: 7, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(FastyTheme.ground))
        }
    }
}

/// A mock Mail window with the overlay drawn on it.
struct OverlaySheet: View {
    var body: some View {
        let w: CGFloat = 760, h: CGFloat = 440
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12).fill(FastyTheme.raised)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 11) }
                    Spacer()
                    Text("New Message").font(.system(size: 12, weight: .semibold)).foregroundStyle(FastyTheme.secondary)
                    Spacer()
                }
                .padding(12)
                ForEach(["To:  martha@example.com", "Subject:  Q3 deck", "Attachment:  Q3-review.key"], id: \.self) { t in
                    Text(t).font(.system(size: 13)).padding(.horizontal, 16).frame(height: 36, alignment: .leading)
                    Rectangle().fill(FastyTheme.line).frame(height: 1)
                }
                Text("Hi Martha, here's the deck for Thursday.").font(.system(size: 13)).padding(16)
            }
            .foregroundStyle(FastyTheme.text)
            Text("Send").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 64, height: 26).background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x2F78C4)))
                .offset(x: w - 92, y: 8)
            TargetRing(rect: CGRect(x: w - 92, y: 8, width: 64, height: 26), label: "click · Send", bounds: CGSize(width: w, height: h))
            FastyCursor().offset(x: w - 60, y: 21)
            RoundedRectangle(cornerRadius: 12).strokeBorder(FastyTheme.energy, lineWidth: 2.5).opacity(0.7)
        }
        .frame(width: w, height: h)
        .padding(24)
        .background(FastyTheme.ground)
    }
}

/// The app icon: white Fasty with its flash echo on an ink squircle (macOS icon grid). The
/// `light` version (black Fasty on a white squircle) is for light docs and the website.
public struct AppIconView: View {
    var size: CGFloat
    var light = false
    public init(size: CGFloat, light: Bool = false) {
        self.size = size
        self.light = light
    }

    public var body: some View {
        let inset = size * 100 / 1024
        let side = size - 2 * inset
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                .fill(light ? LinearGradient(colors: [Color.white, Color(hex: 0xF1F2F5)], startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [Color(hex: 0x24262B), Color(hex: 0x0B0C0E)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                    .strokeBorder(light ? LinearGradient(colors: [Color(hex: 0xE4E6EA), Color(hex: 0xD5D8DE)], startPoint: .top, endPoint: .bottom)
                                        : LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom),
                                  lineWidth: max(1, side / 200)))
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(light ? 0.15 : 0.3), radius: size / 60, y: size / 90)
            CharacterView(size: side * 0.74, echo: true, onDark: !light)
                .offset(x: side * 0.02)
        }
        .frame(width: size, height: size)
    }
}

/// Stickers: Fasty in each mood, die-cut with a white edge, plus the lockup.
struct StickerSheet: View {
    var body: some View {
        let moods: [FastyMood] = [.ready, .listening, .working, .asking, .done, .sleeping]
        VStack(spacing: 26) {
            HStack(spacing: 26) {
                ForEach(moods, id: \.self) { m in
                    CharacterView(mood: m, size: 120, echo: m == .ready)
                        .padding(14)
                        .background(Circle().fill(Color.white).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                }
            }
            HStack(spacing: 26) {
                FastyLockup(size: 54)
                    .padding(.horizontal, 30).padding(.vertical, 18)
                    .background(Capsule().fill(Color.white).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                CharacterView(size: 110, echo: true, onDark: true)
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: 34, style: .continuous).fill(FastyTheme.ink)
                        .shadow(color: .black.opacity(0.25), radius: 6, y: 2))
                CharacterView(size: 120, echo: true, sparks: [0.95, 0.6, 0.85, 0.5])
                    .padding(14)
                    .background(Circle().fill(Color.white).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
            }
        }
        .padding(40)
        .background(Color(hex: 0xE4E6EA))
        .environment(\.colorScheme, .light)
    }
}

/// 1200 × 630, for link previews.
/// The window a download opens in: Finder puts the app and the Applications folder on it
/// (scripts/make-dmg.sh holds the same places).
struct InstallBackground: View {
    static let size = CGSize(width: 660, height: 420)
    static let app = CGPoint(x: 175, y: 215), folder = CGPoint(x: 485, y: 215)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xFFFFFF), Color(hex: 0xEEF2F8)], startPoint: .top, endPoint: .bottom)
            Path { p in
                for x in stride(from: 0, through: Self.size.width, by: 30) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: Self.size.height)) }
                for y in stride(from: 0, through: Self.size.height, by: 30) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: Self.size.width, y: y)) }
            }
            .stroke(Color(hex: 0x9FB2CC, opacity: 0.16), lineWidth: 1)
            RadialGradient(colors: [.white, .white.opacity(0)], center: UnitPoint(x: 0.5, y: 0.5), startRadius: 40, endRadius: 330)
            VStack(spacing: 6) {
                Text("Drag Fasty to Applications").font(.system(size: 24, weight: .semibold)).tracking(-0.5).foregroundStyle(FastyTheme.ink)
                Text("Then open it from there.").font(.system(size: 13)).foregroundStyle(FastyTheme.steel)
            }
            .position(x: Self.size.width / 2, y: 66)
            // From the app to the folder, clear of both icons.
            Path { p in
                p.move(to: CGPoint(x: Self.app.x + 84, y: Self.app.y + 6))
                p.addQuadCurve(to: CGPoint(x: Self.folder.x - 86, y: Self.folder.y + 6), control: CGPoint(x: Self.size.width / 2, y: Self.app.y - 34))
                p.move(to: CGPoint(x: Self.folder.x - 107, y: Self.folder.y + 7))
                p.addLine(to: CGPoint(x: Self.folder.x - 86, y: Self.folder.y + 6))
                p.addLine(to: CGPoint(x: Self.folder.x - 96, y: Self.folder.y - 13))
            }
            .stroke(FastyTheme.energy, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

struct SocialCard: View {
    var body: some View {
        HStack(spacing: 40) {
            VStack(alignment: .leading, spacing: 22) {
                FastyLockup(size: 44)
                Text("Say it.\nFasty’s on it.").font(.system(size: 84, weight: .semibold)).tracking(-3).lineSpacing(-6)
                Text("An open-source assistant that works your Mac while you talk. Watch every step; take over any time.")
                    .font(.system(size: 24)).foregroundStyle(FastyTheme.steel).frame(width: 600, alignment: .leading)
            }
            CharacterView(size: 360, echo: true, sparks: [0.95, 0.6, 0.85, 0.5])
        }
        .foregroundStyle(FastyTheme.ink)
        .frame(width: 1200, height: 630)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }
}

struct ReadmeHeader: View {
    let dark: Bool
    var body: some View {
        HStack(spacing: 28) {
            CharacterView(size: 150, echo: true, sparks: [0.95, 0.6, 0.85, 0.5])
            VStack(alignment: .leading, spacing: 8) {
                Text("fasty").font(.system(size: 64, weight: .semibold)).tracking(-2.6)
                Text("Say it. Fasty’s on it.").font(.system(size: 24, weight: .medium)).foregroundStyle(FastyTheme.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 56)
        .foregroundStyle(FastyTheme.text)
        .frame(width: 900, height: 240)
        .background(FastyTheme.ground)
    }
}

// MARK: - Smart listening

/// Stands in for the app's enrolment, review and recorder in the gallery.
@MainActor
final class GalleryVoice: VoiceEnrolling, ShadowReviewing, TestClipRecording {
    let passage = "Please check my calendar for Thursday and move the budget meeting to half past four. Then open YouTube, search for the latest cricket highlights, and play the first video. The quick brown fox jumps over the lazy dog, while she sells fresh mangoes, juicy oranges and sweet grapes at the busy market every Sunday morning."
    let micKind = "MacBook Pro Microphone"
    func startReading() async {}
    func stopReading() async -> Bool { true }
    func finish() async -> Bool { true }
    func begin(_ place: VoiceSetupPlace) {}
    func cancel(_ place: VoiceSetupPlace) {}

    static let sampleList: [ShadowSample] = (0..<10).map { (i: Int) -> ShadowSample in
        let ignored = i % 3 == 0
        let t = Date(timeIntervalSinceReferenceDate: 788_000_000 + Double(i * 1700))
        return ShadowSample(time: t, decision: ignored ? "would ignore" : "would act: task", spokenTo: ignored ? "people" : "Fasty")
    }
    func samples() async -> [ShadowSample] { Self.sampleList }
    func play(_ id: UUID) async {}
    func label(_ id: UUID, right: Bool) async {}
    func finish() async {}

    let prompts = TestPrompt.setA()
    func record(_ prompt: TestPrompt) async {}
    func stop() async {}
    func clipsRecorded() -> Int { 61 }
    var ambientOn = false
}

/// The seven states (voice plan 4.2): the icon under the notch, the menu bar icon that mirrors
/// it, and what VoiceOver says.
struct VoiceStatesSheet: View {
    let dark: Bool

    static func model(_ s: VoiceState) -> AppModel {
        GallerySamples.model { m in
            m.settings.listeningMode = .handsFree
            switch s {
            case .working: m.state = .acting
            case .notListening: m.microphoneMuted = true
            case .hearingYou: m.voiceState = .hearingYou; m.listening = true
            default: m.voiceState = s
            }
        }
    }

    static func title(_ s: VoiceState) -> String {
        switch s {
        case .listening: "Listening"
        case .hearingYou: "Hearing you"
        case .ignoring: "Ignoring"
        case .working: "Working"
        case .notListening: "Not listening"
        case .shadow: "Learning"
        }
    }

    static func note(_ s: VoiceState) -> String {
        switch s {
        case .listening: "Steady bolt"
        case .hearingYou: "Soft gradient pulse"
        case .ignoring: "Same as listening: never flashes"
        case .working: "Turning gradient ring"
        case .notListening: "Bolt with a slash"
        case .shadow: "Steady; “Learning” in the bubble"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Listening states").font(.system(size: 18, weight: .semibold))
            HStack(alignment: .top, spacing: 14) {
                ForEach(VoiceState.allCases, id: \.self) { s in
                    VoiceStateCell(state: s, model: Self.model(s), dark: dark)
                }
            }
        }
        .padding(26)
        .foregroundStyle(FastyTheme.text)
        .background(FastyTheme.ground)
    }
}

struct VoiceStateCell: View {
    let state: VoiceState
    @ObservedObject var model: AppModel
    let dark: Bool

    var body: some View {
        let dot = MenuBarStatus.dot(mood: model.mood, icon: model.iconState)
        let icon = MenuBarIcon.image(dot: dot, micOff: model.iconState == .notListening)
        VStack(spacing: 10) {
            FastyPuck(model: model, hovering: false)
                .scaleEffect(1.6)
                .frame(width: 64, height: 64)
            Image(nsImage: icon)
                .renderingMode(dot == nil ? .template : .original)
                .foregroundStyle(dark ? Color.white : Color.black)
                .frame(width: 40, height: 26)
                .background(RoundedRectangle(cornerRadius: 5).fill(dark ? Color(hex: 0x1D1F23) : Color(hex: 0xEDEEF1)))
            Text(VoiceStatesSheet.title(state)).font(.system(size: 12, weight: .semibold))
            Text(VoiceStatesSheet.note(state)).font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Text("“" + model.iconAccessibilityLabel + "”").font(.system(size: 10)).italic().foregroundStyle(FastyTheme.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 104)
    }
}


/// The panel as it sits in the corner, for the gallery. `open`: the row whose full result shows.
struct CapsuleSample: View {
    var tasks: [TaskSummary]
    var open: Int?
    var hovered: Int?

    var body: some View {
        let state = PanelState()
        let boxes = TaskPanel.boxes(tasks)
        let rows = boxes.flatMap(\.rows)
        if let open, rows.indices.contains(open) { state.expanded = [rows[open].id] }
        return TaskPanelView(boxes: boxes, status: TaskPanel.statusLine(TaskPanel.Situation(), tasks: tasks),
                             canClear: !TaskPanel.finished(tasks).isEmpty, state: state, actions: PanelActions())
    }
}

// MARK: - Motion (realtime X5)

/// The puck at one moment, from its parts: what the live puck draws for these inputs.
struct PuckStill: View {
    var mood: FastyMood
    var ring: FastyPuck.RingKind = .none
    var angle: Double = 40
    var pose: FastyPose = .rest

    var body: some View {
        ZStack {
            PuckDisc()
            PuckRing(kind: ring, angle: angle)
            PosedCharacter(mood: mood, size: (31 * FastyPuck.scale).rounded(), pose: pose, activity: SpeechActivity())
                .offset(x: 0.5)
                .modifier(PuckFaceScheme())
        }
        .frame(width: FastyPuck.size, height: FastyPuck.size)
    }
}

/// Each reaction frame by frame, and what it is with Reduce Motion.
struct ReactionSheet: View {
    static let times: [Double] = [0, 0.06, 0.12, 0.24, 0.4, 0.6]
    let rows: [(FastyReaction, FastyMood, String)] = [
        (.ready, .listening, "Ready while you talk (“Safari ready”): a dart forward and a flash of the echo"),
        (.changed, .listening, "A change or an undo (“Switched to Chrome”): a glance back"),
        (.done, .done, "Done: a small hop and a softer flash"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fasty reacts").font(.system(size: 22, weight: .semibold))
                Text("Only the tilt, a small lift and the yellow-to-orange echo move, with the 120 ms snap and 220 ms settle. The body never changes. The chip says what happened; Fasty adds no words.")
                    .font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows, id: \.0) { r, mood, title in
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.system(size: 12.5, weight: .medium))
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(Self.times, id: \.self) { t in
                            frame(r, mood, t, reduceMotion: false, label: "\(Int(t * 1000)) ms")
                        }
                        Rectangle().fill(FastyTheme.line).frame(width: 1, height: 70)
                        frame(r, mood, 0.12, reduceMotion: true, label: "Reduce Motion")
                    }
                }
            }
        }
        .padding(28)
        .frame(width: 760, alignment: .leading)
        .foregroundStyle(FastyTheme.text)
        .background(FastyTheme.ground)
    }

    func frame(_ r: FastyReaction, _ mood: FastyMood, _ t: Double, reduceMotion: Bool, label: String) -> some View {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let pose = FastyMotion.pose(ReactionBeat(r, at: start), now: start.addingTimeInterval(t), reduceMotion: reduceMotion)
        return VStack(spacing: 6) {
            PuckStill(mood: mood, pose: pose)
            Text(label).font(FastyTheme.mono(10)).foregroundStyle(FastyTheme.secondary)
        }
    }
}

/// The states the puck and the capsules move through.
struct MotionStatesSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Moving through a request").font(.system(size: 22, weight: .semibold))
            HStack(alignment: .top, spacing: 22) {
                cell(PuckStill(mood: .ready), "Listening", "Steady: nothing moves")
                cell(PuckStill(mood: .listening, ring: .hearing), "Hearing you", "Leans in; a soft pulse")
                cell(PuckStill(mood: .working, ring: .working), "Working", "The ring turns")
                cell(PuckStill(mood: .working, ring: .held, pose: FastyMotion.frozen(.working)), "“Stop” heard", "Stands still; the ring holds in silver")
                cell(PuckStill(mood: .done, pose: FastyPose(lift: FastyMotion.hopLift, echo: 0.6)), "Done", "A hop, then calm")
            }
            Text("The panel's working rows turn on the same clock").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .trailing, spacing: 4) {
                capsule("Clicking Attach", frozen: false)
                capsule("Write the list in Notes", frozen: false)
                capsule("Filling in the form", frozen: true)
            }
        }
        .padding(28)
        .frame(width: 760, alignment: .leading)
        .foregroundStyle(FastyTheme.text)
        .background(FastyTheme.ground)
    }

    func cell(_ puck: PuckStill, _ title: String, _ note: String) -> some View {
        VStack(spacing: 8) {
            puck
            Text(title).font(.system(size: 11.5, weight: .semibold))
            Text(note).font(.system(size: 10.5)).foregroundStyle(FastyTheme.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 100)
    }

    func capsule(_ title: String, frozen: Bool) -> some View {
        var t = TaskSummary(id: UUID(), label: "t", text: "", status: .running, detail: nil, title: title)
        t.number = 1
        var clock = RingClock()
        if frozen { clock.freeze(at: Date(timeIntervalSinceReferenceDate: 0.5)) }
        let row = TaskPanel.boxes([t])[0].rows[0]
        return RowView(row: row, expanded: false, clock: clock, frozen: frozen, actions: PanelActions())
            .frame(width: TaskPanel.width)
    }
}

/// The one-breath demo at its key moments.
struct BreathSheet: View {
    var body: some View {
        let demo = BreathDemo.standard
        let moments: [(Int, Double, String)] = [
            (0, demo.scenes[0].wordEnd(2) + 0.2, "Still talking, Safari is ready"),
            (0, demo.scenes[0].speechEnd + 1.8, "Done: youtube.com"),
            (1, demo.scenes[1].wordEnd(3) + 0.3, "“no, Chrome”: switched while you talk"),
            (2, demo.scenes[2].wordEnd(0) + 0.2, "“Stop”: holds still at once"),
        ]
        return VStack(alignment: .leading, spacing: 16) {
            Text("“Say it all in one breath”").font(.system(size: 22, weight: .semibold))
            Grid(horizontalSpacing: 18, verticalSpacing: 18) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(row * 2..<row * 2 + 2, id: \.self) { i in
                            let m = moments[i]
                            VStack(alignment: .leading, spacing: 6) {
                                BreathStill(frame: BreathDemo.frame(demo.scenes[m.0], index: m.0, at: m.1),
                                            caption: demo.scenes[m.0].caption, at: m.1, compact: false)
                                Text(m.2).font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                            }
                            .frame(width: 400)
                        }
                    }
                }
            }
        }
        .padding(28)
        .foregroundStyle(FastyTheme.text)
        .background(FastyTheme.ground)
    }
}

/// Explanations as the owner sees them, laid out by the stage itself over a mock window.
struct StageSheet: View {
    let sample: Int
    static let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    static func view(_ sample: Int) -> StageView? {
        let task = UUID(), display = DisplayInfo(id: 1, frame: screen, scale: 2, isMain: true, usable: CGRect(x: 0, y: 25, width: 1440, height: 805))
        var s = Stage()
        func add(_ i: StageItem, _ pins: [Int: StagePin] = [:]) { s.add(i, pins: pins, task: task, display: display.frame, usable: display.usable) }
        func nodes(_ list: [(String, String, String?)]) { for n in list { add(.node(.init(name: n.0, text: n.1, place: n.2))) } }
        func part(_ name: String, _ text: String, _ place: String? = nil, _ tone: StageTone = .plain, _ icon: String? = nil) {
            add(.node(.init(name: name, text: text, place: place, tone: tone, icon: icon)))
        }
        func then(_ l: String) { s.close(l, task: task, display: display.frame, usable: display.usable) }
        func links(_ list: [(String, String, String?)]) { for l in list { add(.link(.init(from: l.0, to: l.1, text: l.2))) } }
        func on(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> StagePin {
            var q = StagePin(frame: CGRect(x: x, y: y, width: w, height: h), windowFrame: ReadPage.window(sample))
            q.site = "example.org"
            return q
        }
        let line: String
        switch sample {
        case 20, 22:
            // A page to read, light and dark: words marked, a figure circled, a note, an arrow between.
            let a = s.newPin(), b = s.newPin(), c = s.newPin()
            var words = on(200, 291, 560, 54)
            words.lines = [CGRect(x: 0, y: 0, width: 540, height: 24), CGRect(x: 0, y: 29, width: 230, height: 24)]
            add(.mark(.highlight, .pin(a), nil), [a: words])
            add(.mark(.circle, .pin(b), "three times as much"), [b: on(944, 416, 92, 34)])
            add(.mark(.write, .pin(a), "this is the claim"))
            add(.mark(.underline, .pin(c), nil, .good), [c: on(200, 490, 330, 26)])
            add(.arrow(.pin(c), .pin(b), nil, .one))
            line = "The bridge saves each driver an hour a day, and the table shows what that is worth."
        case 23:
            // A fork inside a group, a way back round all of it, and notes.
            add(.picture(.flow, "How a letter is written"))
            nodes([("I", "An idea", nil), ("P", "Plan", nil), ("D", "First draft", "At the desk"), ("R", "Read it aloud", "At the desk"), ("M", "Mend it", "At the desk"), ("S", "Show a friend", nil), ("K", "Keep or change", nil), ("E", "Send", nil)])
            links([("I", "P", nil), ("P", "D", nil), ("D", "R", nil), ("R", "M", nil), ("D", "M", "skip"), ("M", "S", nil), ("S", "K", nil), ("K", "E", nil), ("K", "I", "start again")])
            then("A letter is written in rounds.")
            add(.mark(.write, .node("M"), "most time goes here", nil))
            line = "Each round makes it shorter and clearer."
        case 21:
            // One paragraph alone is meant.
            let a = s.newPin()
            add(.spot([.pin(a)], "read this first"), [a: on(200, 490, 560, 86)])
            line = "The whole idea of the page stands in this one paragraph."
        case 14, 15:
            add(.picture(.flow, "How an answer is written"))
            nodes([("P", "Your words", nil), ("T", "Small pieces", nil), ("A", "What fits what", nil), ("N", "Likely next pieces", nil), ("C", "Choose one", nil), ("G", "Answer so far", nil)])
            links([("P", "T", nil), ("T", "A", nil), ("A", "N", nil)])
            then("Your words are cut into small pieces first.")
            links([("N", "C", nil), ("C", "G", nil), ("G", "T", "again")])
            part("X", "It can be wrong", nil, .risk)
            line = "One piece is chosen, added, and it begins again."
        case 16:
            // One row of a table after the other, each pointed at.
            add(.picture(.table, "Three kinds of ticket"))
            for (r, row) in [["Ticket", "When it is paid for"], ["Single", "Before each ride"], ["Monthly", "Once, for every ride until the month is over"], ["Card", "After the ride, from what is on it"]].enumerated() {
                for (c, t) in row.enumerated() { part("c\(r)\(c)", t, "\(r + 1),\(c + 1)") }
            }
            then("Three tickets differ in when they are paid for.")
            add(.spot([.node("c20"), .node("c21")], nil))
            add(.mark(.box, .node("c21"), nil, nil))
            line = "The monthly one is paid for once."
        case 17:
            // Many kinds beside each other.
            add(.picture(.tree, "What grows in a garden"))
            for (i, k) in [("Trees", ["Bears fruit: apple", "Stays green: pine", "Loses leaves: oak"]), ("Shrubs", ["Berries: currant", "Flowers: rose"]), ("Herbs", ["One year: basil", "Many years: mint"]), ("Bulbs", ["Spring: tulip", "Summer: lily"])].enumerated() {
                part("K\(i)", k.0)
                for (j, t) in k.1.enumerated() { part("K\(i)\(j)", t, "K\(i)") }
            }
            line = "Four kinds, and what is different inside each."
        case 18:
            // Levels with nothing inside, one with a long name.
            add(.picture(.layers, "What lies under a road"))
            part("A", "Asphalt: smooth and tight", nil, .one)
            part("B", "Crushed stone: carries the weight and lets water through to the ground", nil, .two)
            part("C", "Soil: pressed firm", nil, .three)
            line = "Each one spreads the weight wider."
        case 19:
            // Notes on every part, some with no room right beside it.
            add(.picture(.matrix, "Where a shop loses time"))
            add(.axis(.init(.x, low: "Not seen", high: "Seen", name: "Who sees it")))
            add(.axis(.init(.y, low: "Small", high: "Large", name: "What it costs")))
            part("A", "Hidden leak", "low,high")
            part("B", "Old habit", "low,low")
            part("C", "Long queue", "high,high", .good)
            part("D", "Slow till", "high,low")
            add(.mark(.write, .node("B"), "nobody asks", nil))
            add(.mark(.write, .node("D"), "all complain", nil))
            then("What is seen gets mended.")
            add(.mark(.write, .node("A"), "look here first", nil))
            add(.mark(.write, .node("B"), "costs little", nil))
            line = "What is not seen costs the most."
        case 0:
            let a = s.newPin(), b = s.newPin()
            add(.spot([.pin(a)], nil), [a: StagePin(frame: CGRect(x: 260, y: 300, width: 420, height: 92))])
            add(.mark(.circle, .pin(b), "the total"), [b: StagePin(frame: CGRect(x: 520, y: 344, width: 110, height: 26))])
            line = "This line is what you pay each month, with everything in it."
        case 1:
            nodes([("P", "Your phone", nil), ("N", "Nearest copy", nil), ("L", "Whole library", nil), ("A", "Account", nil)])
            links([("P", "N", "asks for a song"), ("N", "L", "when it is missing"), ("P", "A", "may I?")])
            line = "Your phone asks the nearest copy first, so the song starts almost at once."
        case 2:
            nodes(["Seed", "Water", "Sprout", "First leaves"].enumerated().map { ("S\($0.offset)", $0.element, nil) })
            links((1..<4).map { ("S\($0 - 1)", "S\($0)", nil) })
            then("First it only needs water.")
            nodes(["Light", "Stem"].enumerated().map { ("S\($0.offset + 4)", $0.element, nil) })
            links((4..<6).map { ("S\($0 - 1)", "S\($0)", $0 == 4 ? "makes food" : nil) })
            line = "Its leaves turn light into food, and the stem grows."
            then(line)
            nodes(["Flower", "Fruit"].enumerated().map { ("S\($0.offset + 6)", $0.element, nil) })
            links((6..<8).map { ("S\($0 - 1)", "S\($0)", nil) })
        case 3:
            nodes([("R", "Rent", "Fixed"), ("I", "Insurance", "Fixed"), ("F", "Food", "Changes"), ("T", "Travel", "Changes"), ("M", "What is left", nil)])
            links([("R", "M", nil), ("F", "M", "less is more")])
            line = "Only the right group can be made smaller from one month to the next."
        case 4:
            add(.picture(.matrix, "Which work comes first"))
            add(.axis(.init(.x, low: "Can wait", high: "Urgent", name: "How soon is it needed?")))
            add(.axis(.init(.y, low: "Small gain", high: "Large gain", name: "What does it bring?")))
            part("A", "Plan it", "low,high", .one, "calendar")
            part("B", "Leave it", "low,low", .plain, "tray")
            then("Work that can wait is planned, or left.")
            part("C", "Do it now", "high,high", .good, "bolt.fill")
            part("D", "Hand it on", "high,low", .two, "person.2.fill")
            line = "Urgent work with a large gain is done at once; the rest of it goes to someone else."
        case 5:
            add(.picture(.table, "Three ways to heat a house"))
            for (r, row) in [["", "Cost to run", "Cost to fit", "Good for"], ["Gas", "Medium", "Low", "Old houses"], ["Heat pump", "Low", "High", "Tight houses"], ["Stove", "Medium", "Medium", "One room"]].enumerated() {
                for (c, t) in row.enumerated() where !t.isEmpty { part("c\(r)\(c)", t, "\(r + 1),\(c + 1)", t == "Low" ? .good : t == "High" ? .risk : .plain) }
            }
            line = "The heat pump costs most to fit and least to run."
        case 6:
            add(.picture(.timeline, "How the telephone grew up"))
            for (n, t) in [("1876", "First call"), ("1915", "Across a continent"), ("1956", "Under the ocean"), ("1973", "Without a wire"), ("2007", "A computer in the hand")].enumerated().map({ ("T\($0.offset)", $0.element) }) { part(n, t.1, t.0, n == "T3" ? .one : .plain) }
            line = "In a hundred and thirty years it lost its wire and became a computer."
        case 7:
            add(.picture(.cycle, "Where rain comes from"))
            part("S", "Sea", nil, .one, "water.waves")
            part("V", "Vapour", nil, .plain, "humidity")
            part("C", "Clouds", nil, .plain, "cloud.fill")
            part("R", "Rain", nil, .one, "cloud.rain.fill")
            part("L", "Rivers", nil, .two, "arrow.down.right")
            links([("S", "V", "sun warms it"), ("V", "C", nil), ("C", "R", "it cools"), ("R", "L", nil), ("L", "S", nil)])
            line = "The same water goes round again and again."
        case 8:
            add(.picture(.layers, "What a phone is made of"))
            part("A", "Apps", nil, .one)
            part("M", "Maps", "A", .one, "map.fill")
            part("P", "Photos", "A", .one, "photo.fill")
            part("O", "Operating system", nil, .two, "gearshape.fill")
            part("H", "Hardware", nil, .three)
            part("C", "Chip", "H", .three, "cpu")
            part("B", "Battery", "H", .three, "battery.100")
            part("K", "Camera", "H", .three, "camera.fill")
            line = "Each level only talks to the one under it."
        case 9:
            add(.picture(.chart, "Water used at home each day"))
            for (n, t, v) in [("S", "Shower", 52.0), ("T", "Toilet", 34), ("W", "Washing machine", 17), ("K", "Kitchen", 13), ("G", "Garden", 8)] {
                part(n, t, nil, n == "S" ? .one : .plain)
                add(.value(.init(name: n, number: v, unit: "litres", source: "example.org")))
            }
            line = "The shower uses more than anything else in the house."
        case 10:
            add(.picture(.chart, "Savings with interest"))
            add(.axis(.init(.x, low: "2020", high: "2030", name: "Year")))
            for (n, v) in [("2020", 100.0), ("2022", 121), ("2024", 146), ("2026", 177), ("2028", 214), ("2030", 259)] {
                part("Y" + n, n)
                add(.value(.init(name: "Y" + n, number: v, unit: "€", source: nil)))
            }
            line = "It grows faster every year, because the interest earns interest."
        case 11:
            add(.picture(.tree, "Kinds of music instruments"))
            part("I", "Instruments")
            part("S", "Strings", "I", .one)
            part("W", "Wind", "I", .two, "wind")
            part("D", "Drums", "I", .three)
            part("V", "Violin", "S", .one)
            part("G", "Guitar", "S", .one, "guitars.fill")
            part("F", "Flute", "W", .two)
            part("T", "Trumpet", "W", .two)
            line = "What makes the sound decides the family."
        case 12:
            // A page led through: words marked, a figure circled, a note beside it.
            let a = s.newPin(), b = s.newPin(), c = s.newPin()
            var words = StagePin(frame: CGRect(x: 260, y: 291, width: 420, height: 26))
            words.lines = [CGRect(x: 0, y: 2, width: 170, height: 22)]
            words.site = "example.org"
            add(.spot([.pin(a)], nil), [a: StagePin(frame: CGRect(x: 250, y: 210, width: 440, height: 210))])
            add(.mark(.highlight, .pin(b), nil), [b: words])
            add(.mark(.circle, .pin(c), nil), [c: StagePin(frame: CGRect(x: 632, y: 335, width: 50, height: 24))])
            add(.mark(.write, .pin(c), "twice the first one"), [:])
            line = "Data abroad is the part that makes this plan dear."
        default:
            let a = s.newPin(), b = s.newPin(), c = s.newPin()
            add(.spot([.pin(a)], nil), [a: StagePin(frame: CGRect(x: 250, y: 210, width: 440, height: 300))])
            add(.mark(.cross, .pin(b), nil, .risk), [b: StagePin(frame: CGRect(x: 640, y: 254, width: 40, height: 24))])
            add(.mark(.underline, .pin(c), "keep this", .good), [c: StagePin(frame: CGRect(x: 260, y: 430, width: 120, height: 24))])
            add(.arrow(.pin(b), .pin(c), nil, .one))
            line = "Drop the first, keep the last."
        }
        if sample == 4 || sample == 2 {
            s.close(sample == 4 ? line : "Each step needs the one before it.", task: task, display: display.frame, usable: display.usable)
            // On to the second beat.
            for _ in 0..<600 { if s.advance(0.05, writing: { _ in true }) == line { break } }
            return s.view(displays: [display], own: [CGRect(x: 580, y: 0, width: 280, height: 70)])
        }
        s.close(line, task: task, display: display.frame, usable: display.usable)
        if sample >= 20 { s.setRoom(ReadPage.room(sample), task: task) }
        if (14..<20).contains(sample) { for _ in 0..<600 { if s.advance(0.05, writing: { _ in true }) == line { break } } }
        // Used by its owner meanwhile: the screen is bright.
        if sample == 15 { _ = s.lift() }
        return s.view(displays: [display], own: [CGRect(x: 580, y: 0, width: 280, height: 70)])
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(FastyTheme.raised)
            if sample >= 20 { ReadPage(dark: sample == 22, sample: sample) } else { VStack(alignment: .leading, spacing: 22) {
                Text("Your plan").font(.system(size: 30, weight: .bold))
                ForEach(0..<9, id: \.self) { i in
                    HStack {
                        Text(["Calls and messages", "Data at home", "Data abroad", "Every month"][i % 4])
                        Spacer()
                        Text("\(12 + i * 7).00")
                    }
                    .font(.system(size: 18)).frame(width: 420)
                }
            }
            .foregroundStyle(FastyTheme.text).padding(.leading, 260).padding(.top, 150) }
            if let v = Self.view(sample) { StagePicture(stage: v) }
        }
        .frame(width: Self.screen.width, height: Self.screen.height)
    }
}

/// A page as people read them, for the stage to be judged on: words, a table and a picture, with
/// little room between.
struct ReadPage: View {
    let dark: Bool
    let sample: Int

    static func window(_ sample: Int) -> CGRect { sample == 21 ? CGRect(x: 120, y: 60, width: 1000, height: 720) : CGRect(x: 0, y: 25, width: 1440, height: 875) }

    /// Where it is empty, read from its picture as on the screen.
    @MainActor static func room(_ sample: Int) -> StageRoom? {
        let r = ImageRenderer(content: ReadPage(dark: sample == 22, sample: sample).frame(width: StageSheet.screen.width, height: StageSheet.screen.height, alignment: .topLeading))
        guard let image = r.cgImage else { return nil }
        let w = image.width, h = image.height
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = c.data else { return nil }
        return PictureSnapshot.sample(bgra: UnsafePointer(data.assumingMemoryBound(to: UInt8.self)), width: w, height: h, bytesPerRow: w * 4,
                                      displayFrame: StageSheet.screen, region: window(sample), pointer: nil).flatMap(StageRoom.init)
    }

    var body: some View {
        let ink = dark ? Color(hex: 0xE8E8E8) : Color(hex: 0x202124), w = Self.window(sample)
        ZStack(alignment: .topLeading) {
            Color.clear
            Rectangle().fill(dark ? Color(hex: 0x17181B) : .white).frame(width: w.width, height: w.height).offset(x: w.minX, y: w.minY)
            Rectangle().fill(dark ? Color(hex: 0x2A2C31) : Color(hex: 0xE6E8EC)).frame(width: w.width, height: 52).offset(x: w.minX, y: w.minY)
            Text("A bridge for the valley").font(.system(size: 34, weight: .bold)).offset(x: 200, y: 160)
            Text("Why the shortest way across is not the cheapest one").font(.system(size: 18)).offset(x: 200, y: 212)
            paragraph("Every morning nine thousand cars drive round the lake, because there is no way over it. A bridge would save each of them an hour a day.").offset(x: 200, y: 290)
            paragraph("The council counted what that hour is worth. It took the wages of the drivers, the fuel they burn and the goods that arrive late, and set them against the cost of steel and stone.").offset(x: 200, y: 376)
            paragraph("What it left out is the ferry. It carries two thousand people who do not own a car, and it would close on the day the bridge opens. For them the way becomes longer.").offset(x: 200, y: 492)
            ForEach(0..<5, id: \.self) { i in
                HStack {
                    Text(["Each year", "Saved hours", "Cost of work", "Ferry", "Left over"][i])
                    Spacer()
                    Text(["million", "4.1", "31.8", "2.6", "9.4"][i])
                }
                .font(.system(size: 17, weight: i == 0 ? .bold : .regular)).padding(.vertical, 10).frame(width: 240)
                .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.2)).frame(height: 1) }
                .offset(x: 800, y: 290 + CGFloat(i) * 41)
            }
        }
        .foregroundStyle(ink)
    }

    private func paragraph(_ t: String) -> some View {
        Text(t).font(.system(size: 18)).lineSpacing(7).frame(width: 560, alignment: .leading)
    }
}

/// The stage as a picture: the shade with its openings, and the drawing by the one renderer.
struct StagePicture: View {
    let stage: StageView

    var body: some View {
        ZStack(alignment: .topLeading) {
            if stage.shade {
                Path(StageRenderer.dark(stage.display, clear: (stage.pages + stage.openings).map(StageRenderer.clear)))
                    .fill(Color(hex: StageInk.ground).opacity(stage.depth))
            }
            ForEach(stage.marks.sorted { ($0.layer, $0.order) < ($1.layer, $1.order) }, id: \.id) { m in
                let r = StageRenderer.bounds(m)
                if let i = StageRenderer.image(m, progress: 1, in: r, scale: 2) {
                    Image(decorative: i, scale: 2).offset(x: r.minX, y: r.minY)
                }
            }
        }
        .frame(width: stage.display.width, height: stage.display.height, alignment: .topLeading)
    }
}
