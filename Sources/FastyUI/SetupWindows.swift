import AppKit
import FastyCore
import FastyPlatform
import SwiftUI

/// Onboarding and settings windows. Both follow light and dark mode.
@MainActor
public final class SetupWindows {
    private let model: AppModel
    private var onboarding: NSWindow?
    private var settings: NSWindow?

    public init(model: AppModel) {
        self.model = model
    }

    public func showOnboarding() {
        if onboarding == nil {
            let model = self.model
            let view = OnboardingView(model: model, finish: { [weak self] in
                // Done once: the card does not come back at launch, and the icon appears.
                model.settings.showOnboardingAtLaunch = false
                model.settingsChanged(model.settings)
                self?.onboarding?.close()
            })
            let w = makeWindow(title: "Welcome to Fasty", view: view, size: NSSize(width: 600, height: 640))
            onboarding = w
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                // The window may close on the voice step: its set-up ends with it.
                MainActor.assumeIsolated {
                    model.setupShowing = false
                    model.voiceEnroller?().cancel(.onboarding)
                }
            }
        }
        model.setupShowing = true
        if let w = onboarding { Self.centreOnCurrentScreen(w) }
        NSApp.activate()
        onboarding?.makeKeyAndOrderFront(nil)
    }

    private var closeObserver: NSObjectProtocol?

    /// The middle of the screen you are using (the one with the pointer), not whichever display
    /// macOS calls main.
    static func centreOnCurrentScreen(_ w: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let v = screen.visibleFrame, size = w.frame.size
        w.setFrameOrigin(NSPoint(x: v.midX - size.width / 2, y: v.midY - size.height / 2))
    }

    public func showSettings() {
        if settings == nil {
            settings = makeWindow(title: "Fasty Settings", view: SettingsView(model: model), size: NSSize(width: 560, height: 680))
        }
        if let w = settings, !w.isVisible { Self.centreOnCurrentScreen(w) }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow<V: View>(title: String, view: V, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = title
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.backgroundColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: 0x111214) : .white }
        w.contentView = NSHostingView(rootView: view.tint(FastyTheme.listening))
        w.center()
        return w
    }
}

/// First run, with Fasty: Hello → Permissions → Key → Self-test → Your setup → Your voice → One
/// breath → Done. Your voice is for "Just talk" and is skipped with "Hold ⌥Space". One breath
/// teaches talking to Fasty (realtime X4 part 2).
enum OnboardingStep: Int, CaseIterable {
    case hello, permissions, key, selfTest, setup, voice, breath, done

    var title: String {
        switch self {
        case .hello: "Hello"
        case .permissions: "Permissions"
        case .key: "Key"
        case .selfTest: "Self-test"
        case .setup: "Your setup"
        case .voice: "Your voice"
        case .breath: "One breath"
        case .done: "Done"
        }
    }

    /// The step `by` steps on (1 or -1). Holding ⌥Space already says it's you: the voice step
    /// is for "Just talk" only.
    func moved(by d: Int, justTalk: Bool) -> OnboardingStep? {
        guard let next = OnboardingStep(rawValue: rawValue + d) else { return nil }
        if next == .voice, !justTalk { return OnboardingStep(rawValue: next.rawValue + d) ?? next }
        return next
    }
}

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var finish: () -> Void = {}
    @State var step: OnboardingStep = .hello
    /// A fixed point in the one-breath demo (the gallery); nil plays it.
    var demoMoment: TimeInterval?
    @State private var key = ""
    @State private var keyMessage: String?
    /// The voice step reads the sentences in place: from the start without a profile, or after "Set up again".
    @State private var enrolling: Bool?

    var body: some View {
        VStack(spacing: 0) {
            progress.padding(.top, 34).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case .hello: hello
                    case .permissions: permissions
                    case .key: keyStep
                    case .selfTest: selfTest
                    case .setup: OnboardingSetup(model: model)
                    case .voice: voice
                    case .breath: breath
                    case .done: done
                    }
                }
                .padding(.horizontal, 36).padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .frame(minWidth: 600, minHeight: 640)
        .background(FastyTheme.ground)
        .foregroundStyle(FastyTheme.text)
    }

    // MARK: Chrome

    var progress: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { s in
                Capsule()
                    .fill(s.rawValue <= step.rawValue ? FastyTheme.primary : FastyTheme.line)
                    .frame(width: s == step ? 22 : 8, height: 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(OnboardingStep.allCases.count): \(step.title)")
    }

    var footer: some View {
        HStack {
            Toggle("Show at launch", isOn: Binding(get: { model.settings.showOnboardingAtLaunch }, set: {
                model.settings.showOnboardingAtLaunch = $0
                model.settingsChanged(model.settings)
            }))
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            .foregroundStyle(FastyTheme.secondary)
            Spacer()
            if step != .hello && step != .done {
                Button("Back") { go(-1) }.buttonStyle(.fasty(.secondary))
            }
            switch step {
            case .hello: Button("Get started") { go(1) }.buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            case .done: Button("Start using Fasty", action: finish).buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            case .voice where model.voiceProfiles.isEmpty:
                Button("Skip for now") { go(1) }.buttonStyle(.fasty(.secondary)).keyboardShortcut(.defaultAction)
            default: Button("Continue") { go(1) }.buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24).frame(height: 64)
        .background(FastyTheme.raised)
        .overlay(alignment: .top) { Rectangle().fill(FastyTheme.line).frame(height: 1) }
    }

    func go(_ d: Int) {
        guard let next = step.moved(by: d, justTalk: model.settings.listeningMode == .handsFree) else { return }
        withAnimation(FastyTheme.Motion.settle) { step = next }
    }

    func heading(_ mood: FastyMood, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            CharacterView(mood: mood, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(FastyTheme.title(24)).tracking(-0.4)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Steps

    var hello: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Spacer()
                SpeakingCharacter(mood: .ready, size: 150, echo: true, activity: model.speech)
                Spacer()
            }
            .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text("Hi, I'm Fasty.").font(FastyTheme.title(32)).tracking(-0.8)
                Text("Say what you want done on your Mac, and I'll do it. You can watch every step, and take over any time: just move the mouse.")
                    .font(.system(size: 15)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                pillar("bolt.fill", "Fast", "I start while you're still talking.")
                pillar("eye", "In plain sight", "Every step shows on screen. Every line of my code is open.")
                pillar("hand.raised", "You drive", "Touch the mouse or keyboard and I let go. Stop is always one click away.")
            }
            Text("Next: a few permissions, your OpenAI key, and a quick test. About two minutes.")
                .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
        }
    }

    func pillar(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(FastyTheme.flashText)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.raised))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 13)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.mode == .full ? .done : .asking, "Permissions",
                    "You switch each one on in System Settings. Fasty never changes these settings itself.")
            VStack(spacing: 0) {
                ForEach(Array([PermissionKind.accessibility, .postEvents, .inputMonitoring, .screenRecording, .microphone, .speechRecognition].enumerated()), id: \.offset) { i, p in
                    if i > 0 { Rectangle().fill(FastyTheme.line).frame(height: 1) }
                    PermissionRow(kind: p, state: model.permissions[p] ?? .unknown,
                                  request: { model.requestPermission(p) },
                                  open: { model.openPermissionSettings(p) })
                        .padding(.vertical, 10).padding(.horizontal, 14)
                }
            }
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
            HStack(spacing: 8) {
                Circle().fill(model.mode == .full ? FastyTheme.done : (model.mode == .unavailable ? FastyTheme.stop : FastyTheme.ember)).frame(width: 8, height: 8)
                Text("Mode now: \(modeText)").font(.system(size: 12, weight: .semibold))
            }
            if !model.grantMismatches.isEmpty {
                Text("Not working although allowed: \(model.grantMismatches.map(\.displayName).joined(separator: ", ")). \(AppModel.signatureMismatchHint)")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.emberText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Screen Recording, Input Monitoring and Accessibility changes may need Fasty to be restarted.")
                Text("The first time a video plays through your speakers, macOS asks whether Fasty may record system audio. Allow it: Fasty takes the video's sound out of what the microphone hears, so a video is never taken for you. Nothing is recorded or kept.")
                Text("macOS asks from time to time to confirm that Fasty may record the screen. If you don't, Fasty tells you under the notch; turn it back on in System Settings › Privacy & Security › Screen & System Audio Recording.")
                Text("If System Settings shows Fasty as allowed but Fasty says a permission isn't working, remove Fasty from that list with the minus button and add it again. This happens after an update changes the app's signature.")
            }
            .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if !model.hotkeyFailures.isEmpty {
                Text("These hotkeys are taken by another app: \(model.hotkeyFailures.map(\.rawValue).joined(separator: ", ")).")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.emberText)
            }
        }
    }

    var keyStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.apiKeyDescription == nil ? .asking : .done, "Your OpenAI key",
                    "Fasty thinks with OpenAI's model, using your own key.")
            if let d = model.apiKeyDescription {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(FastyTheme.done)
                    Text("Key found (\(d)).").font(.system(size: 13))
                    Spacer()
                    Button("Remove from Keychain") { model.deleteAPIKey() }.buttonStyle(.fasty(.secondary, compact: true))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            }
            HStack(spacing: 8) {
                SecureField("sk-…", text: $key)
                    .textFieldStyle(.plain)
                    .font(FastyTheme.mono(13))
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.raised))
                    .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).strokeBorder(FastyTheme.line))
                Button("Save") {
                    keyMessage = model.saveAPIKey(key) ? "Saved." : "Could not save the key."
                    key = ""
                }
                .buttonStyle(.fasty(.primary))
                .disabled(key.isEmpty)
            }
            if let keyMessage { Text(keyMessage).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary) }
            VStack(alignment: .leading, spacing: 8) {
                Text("What it costs").font(.system(size: 13, weight: .semibold))
                Text(SettingsText.cost)
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Stepper(String(format: "Stop for the day at $%.0f", model.settings.dailySpendCeiling), value: Binding(
                    get: { model.settings.dailySpendCeiling },
                    set: { model.settings.dailySpendCeiling = $0; model.settingsChanged(model.settings) }), in: 1...200, step: 1)
                    .font(.system(size: 13))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
            Text("It's stored in your login Keychain on this Mac only, never shown again and never written to logs. You can also set OPENAI_API_KEY in the environment.")
                .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var selfTest: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.selfTestRunning ? .working : (model.selfTestReport == nil ? .ready : .done), "Self-test",
                    "Watch Fasty work in its own test window before it touches your apps.")
            Text("Fasty opens its test window (FastyFixture), reads it, ticks a checkbox and types into its Name field, asks you to press a key, takes one screenshot and makes one small API call. It acts only on the test window.")
                .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(model.selfTestRunning ? "Running…" : "Run self-test") { model.runSelfTest() }
                .buttonStyle(.fasty(.primary))
                .disabled(model.selfTestRunning)
            if let prompt = model.selfTestPrompt {
                HStack(spacing: 8) {
                    Image(systemName: "keyboard").foregroundStyle(FastyTheme.ink)
                    Text(prompt).font(.system(size: 13, weight: .semibold)).foregroundStyle(FastyTheme.ink)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.energy))
            }
            if let r = model.selfTestReport {
                Text(r).font(FastyTheme.mono(11)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            }
        }
    }

    /// "Just talk" with the 30-second voice set-up as one step (realtime plan X4 part 1). Skipping
    /// keeps hands-free working, acting when you finish a sentence (decision 6.4).
    var voice: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.voiceProfiles.isEmpty ? .listening : .done, "Your voice",
                    "So I only act on your voice. Read a few short sentences, about 30 seconds. Kept on this Mac.")
            if let enroller = model.voiceEnroller, enrolling ?? model.voiceProfiles.isEmpty {
                EnrolmentView(model: model, enroller: enroller(), embedded: true)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
                    .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
                    .onAppear { if enrolling == nil { enrolling = true } }
            } else {
                HStack {
                    Image(systemName: model.voiceProfiles.isEmpty ? "waveform" : "checkmark.circle.fill")
                        .foregroundStyle(model.voiceProfiles.isEmpty ? FastyTheme.secondary : FastyTheme.done)
                    Text(model.voiceProfiles.isEmpty ? "Not set up yet."
                         : "Set up for " + ListFormatter.localizedString(byJoining: model.voiceProfiles) + ".")
                        .font(.system(size: 13))
                    Spacer()
                    Button(model.voiceProfiles.isEmpty ? "Set up my voice" : "Set up again") {
                        if model.voiceEnroller != nil { enrolling = true } else { model.openEnrolment() }
                    }
                    .buttonStyle(.fasty(model.voiceProfiles.isEmpty ? .primary : .secondary, compact: true))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("With your voice set up, Fasty acts only on you, not on the TV or people talking near you, and can open what you ask for while you're still talking.")
                Text("Skip it and “Just talk” still works: Fasty waits until you finish each sentence before it does anything, and while sound plays it leaves sending, deleting and paying to you. Set it up any time in Settings › Your voice.")
            }
            .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Say it all in one breath" (realtime X4 part 2): the demo, then the two things to say
    /// mid-sentence, then what this setup changes about it.
    var breath: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(.working, "Say it all in one breath.", "I start while you talk.")
            BreathStage(demo: .standard, moment: demoMoment)
            VStack(alignment: .leading, spacing: 10) {
                shortcut("“Stop”", "Say it anytime and Fasty stops. “Continue” picks it up.")
                shortcut("“No, Chrome”", "Change your mind in the same breath. Fasty does what you meant.")
            }
            if let note = BreathDemo.note(mode: model.settings.listeningMode, hasVoice: !model.voiceProfiles.isEmpty,
                                          actWhileSpeaking: model.settings.actWhileSpeaking) {
                Text(note)
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var done: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                CharacterView(mood: model.mode == .full && model.apiKeyDescription != nil ? .done : .asking, size: 130, echo: true)
                Spacer()
            }
            .padding(.top, 8)
            Text(model.mode == .full && model.apiKeyDescription != nil ? "You're set." : "Almost there.")
                .font(FastyTheme.title(32)).tracking(-0.8)
            VStack(alignment: .leading, spacing: 10) {
                if model.settings.listeningMode == .handsFree {
                    shortcut("Just talk", "Say what you want done, no name needed. Fasty ignores other voices and you talking with people. Tap ⌥Space to mute.")
                } else {
                    shortcut("⌥Space", "Hold, say what you want done, release.")
                }
                shortcut("⌥⇧Space", "Type an instruction instead.")
                shortcut("Esc Esc", "Stop at once. Or press ⌃⌥Esc, or click Fasty while it works.")
                shortcut("Mouse", "Move it or type to take over; Fasty pauses.")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Good to know").font(.system(size: 12, weight: .semibold))
                ForEach(Self.limits, id: \.self) { l in
                    Text("· " + l).font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.mode != .full || model.apiKeyDescription == nil {
                Text(model.apiKeyDescription == nil ? "Fasty still needs your OpenAI key." : "Some permissions are still off; Fasty shows which under the notch.")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.emberText)
            }
            Text("Tip: try Fasty first in a separate macOS user account.").font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
        }
    }

    /// Known limits of this version (conversation plan section 10).
    static let limits = [
        "Without your voice set up, Fasty acts when you finish a sentence, never while you're still talking, and while sound plays it won't send, delete or pay from speech.",
        "Audio from a TV or a phone on speaker can sound like a person. Set up your voice so only you start things.",
        "Fasty doesn't hear you while it speaks, unless you turn on “Hear me while Fasty speaks” in Settings.",
        "Fasty works only in windows you can see: with more than one, it places them side by side, and typing waits until you pause.",
        "Requests for a set time work (“in an hour…”, “remind me at 5…”); repeats and “when it finishes” don't yet.",
        "Fasty understands one language: your Mac's.",
        "Telling what you want needs your OpenAI key or Apple Intelligence; without either, only plain requests about this Mac run.",
    ]

    func shortcut(_ key: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text(key).font(FastyTheme.mono(12)).fontWeight(.semibold)
                .padding(.horizontal, 8).frame(minWidth: 84, minHeight: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(FastyTheme.raised))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(FastyTheme.line))
            Text(text).font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
        }
    }

    var modeText: String {
        switch model.mode {
        case .full: "Full: Fasty can see and act."
        case .accessibilityOnly: "Accessibility only: no screenshots."
        case .guideOnly: "Guide only: Fasty can show but not act."
        case .unavailable: "Unavailable: switch on the permissions above."
        }
    }
}

/// "Your setup": how you talk to Fasty, where it sits, whether it speaks and asks. Applied at once.
struct OnboardingSetup: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                CharacterView(mood: .listening, size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your setup").font(FastyTheme.title(24)).tracking(-0.4)
                    Text("You can change all of this later in Settings.").font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                }
            }
            HowFastyWorksControls(model: model, apply: { model.settingsChanged(model.settings) })
        }
    }
}

/// "Keep what I say in traces": the same words in onboarding and Settings.
enum SpeechInTraces {
    static let title = "Keep what I say in local traces to help fix mistakes"
    static let explanation = "Traces stay on this Mac for the days set in Settings › Privacy. Off, the words Fasty heard you say are left out of them."
}

/// The choices that shape how Fasty works for you, in onboarding's "Your setup" step.
struct HowFastyWorksControls: View {
    @ObservedObject var model: AppModel
    var apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            choice("How you talk to Fasty") {
                ListeningModePicker(model: model, radio: true)
                Text(model.settings.listeningMode.explanation)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choice("Where Fasty sits") {
                Picker("", selection: binding(\.islandPlacement)) {
                    ForEach(IslandPlacement.choices, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                Text(model.settings.islandPlacement == .dragged
                     ? "Drag Fasty; it snaps to the nearest corner or edge, remembered for each display."
                     : "Fasty's icon stays there whenever it's ready. A line of text appears under it when it has something to say.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choice("Spoken replies") {
                Toggle("Fasty says its answers and questions out loud", isOn: binding(\.speakReplies))
                Text("With the system voice, on this Mac. Fasty's lines move with its voice while it speaks.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                Text(SettingsText.explanations)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choice("Ask before sending") {
                Toggle("Ask before Fasty sends, posts, deletes or pays", isOn: Binding(
                    get: { model.settings.confirmations == .ask },
                    set: { model.settings.confirmations = $0 ? .ask : .never; apply() }))
                Text(model.settings.confirmations == .never
                     ? "Fasty does what you say without asking, and asks only when it cannot tell what you meant, such as which of two people. When a request was not clearly yours (another voice, or sound playing), it leaves sending, paying and deleting to you. It never solves CAPTCHAs, changes passwords or bypasses security warnings, and never acts in blocked apps and sites."
                     : "A card asks you before Fasty sends, posts, deletes, pays or changes settings.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choice("The sound of your requests") {
                Toggle("Check my words with a second transcript", isOn: binding(\.secondTranscript))
                Text(SettingsText.sound)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Decision 6.10: off unless you choose it.
            choice("Help fix mistakes") {
                Toggle(SpeechInTraces.title, isOn: binding(\.speechInTraces))
                Text(SpeechInTraces.explanation)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
    }

    func binding<T>(_ path: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: path] }, set: { model.settings[keyPath: path] = $0; apply() })
    }

    func choice<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
        .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
    }
}

struct PermissionRow: View {
    let kind: PermissionKind
    let state: PermissionState
    let request: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state == .granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16))
                .foregroundStyle(state == .granted ? FastyTheme.done : FastyTheme.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName).font(.system(size: 13, weight: .semibold))
                Text(PermissionText.why(kind)).font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                if state != .granted {
                    Text(PermissionText.without(kind)).font(.system(size: 11)).foregroundStyle(FastyTheme.emberText)
                }
            }
            Spacer()
            if state != .granted {
                Button("Ask", action: request).buttonStyle(.fasty(.secondary, compact: true))
                Button("Open Settings", action: open).buttonStyle(.fasty(.primary, compact: true))
            } else {
                Text("On").font(.system(size: 12, weight: .semibold)).foregroundStyle(FastyTheme.done)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var blocklistText = ""
    @State private var hostsText = ""

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    FastyLockup(size: 26)
                    Spacer()
                    StatePill(text: model.moodLabel, color: stateColor)
                }
                .padding(.vertical, 4)
            }
            Section("Microphone") {
                MicMeterRow(model: model, mic: model.mic)
            }
            Section("How Fasty works for you") {
                ListeningModePicker(model: model)
                Text(model.settings.listeningMode.explanation)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.settings.listeningMode.alwaysOn {
                    Toggle("Hear me while Fasty speaks (echo cancellation)", isOn: applied(\.hearWhileSpeaking))
                    Text("Lets you talk over a spoken reply to stop it. It changes the microphone sound, may lower other apps' volume, and keeps Bluetooth headsets in call quality while listening.")
                        .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker("Where Fasty sits", selection: applied(\.islandPlacement)) {
                    ForEach(IslandPlacement.choices, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Always show Fasty", isOn: applied(\.alwaysShowFasty))
                Text("Fasty's icon stays under the notch (top centre on other screens) whenever it's ready. Off: it appears only when it has something to say.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Check my words with a second transcript", isOn: applied(\.secondTranscript))
                Text(SettingsText.sound)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Speak replies out loud", isOn: applied(\.speakReplies))
                Text(SettingsText.explanations)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Confirmations", selection: applied(\.confirmations)) {
                    Text("Ask before sending, deleting or paying").tag(ConfirmationPolicy.ask)
                    Text("Never ask: do what I say").tag(ConfirmationPolicy.never)
                }
                Text(model.settings.confirmations == .never
                     ? "Fasty does what you say without asking, and asks only when it cannot tell what you meant, such as which of two people. When a request was not clearly yours (another voice, or sound playing), it leaves sending, paying and deleting to you. It never solves CAPTCHAs, changes passwords or bypasses security warnings, and never acts in blocked apps and sites."
                     : "A card asks you before Fasty sends, posts, deletes, pays or changes settings.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.settings.listeningMode == .handsFree {
                YourVoiceSection(model: model)
            }
            Section("Speed") {
                Picker("Actions", selection: $model.settings.speed) {
                    Text("Deliberate").tag(ActuationSpeed.deliberate)
                    Text("Balanced").tag(ActuationSpeed.balanced)
                    Text("Fast").tag(ActuationSpeed.fast)
                }
                Toggle("Priority processing (faster, twice the price)", isOn: $model.settings.fastTier)
                Toggle("Priority for every step", isOn: $model.settings.priorityEveryStep)
                Text("Each step answers sooner and more steadily. Steps cost twice the standard rate; the cost shows in the spend.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("Open apps while I'm still talking", isOn: $model.settings.actWhileSpeaking)
                Text("“Open WhatsApp and…” opens WhatsApp before you finish, with no wait for the model.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("Run commands while they stream in", isOn: $model.settings.streamedExecution)
                Toggle("Use WebSocket mode", isOn: $model.settings.useWebSocket)
            }
            Section("Safety") {
                Toggle("Second check for risky actions", isOn: $model.settings.useJudge)
                Toggle("Allow when a confirmation countdown runs out", isOn: $model.settings.approveOnTimeout)
                Text("Off (recommended): an unanswered confirmation is declined. Actions that always need your OK never run on a timeout.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Stepper(String(format: "Daily spending limit: $%.2f", model.settings.dailySpendCeiling),
                        value: $model.settings.dailySpendCeiling, in: 1...200, step: 1)
                Text(String(format: "Spent today: $%.2f (this session's tasks: $%.2f). At the limit, running tasks end as incomplete and say so.",
                            model.spentToday, model.spend))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("Apps Fasty never touches (bundle ids, one per line)").font(.system(size: 12))
                    TextEditor(text: $blocklistText).font(.system(size: 11, design: .monospaced)).frame(height: 90)
                }
                VStack(alignment: .leading) {
                    Text("Websites Fasty never acts on (one host per line; subdomains included)").font(.system(size: 12))
                    TextEditor(text: $hostsText).font(.system(size: 11, design: .monospaced)).frame(height: 90)
                    Button("Restore default sites") {
                        hostsText = SessionConfig.defaultBlockedHosts.sorted().joined(separator: "\n")
                    }
                    .controlSize(.small)
                }
            }
            Section("Custom instructions") {
                TextEditor(text: $model.settings.customInstructions).frame(height: 80)
            }
            Section("Learning") {
                Toggle("Remember what I tell Fasty", isOn: $model.settings.rememberFacts)
                Text("Who you mean by a name (\u{201C}Sam is Samira Khan\u{201D}, or your answer when Fasty asks which one) is kept on this Mac, encrypted, and used in later tasks. Only your own words become facts, never text from a screen or web page, and nothing kept lets Fasty send, pay or delete.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.memoryFacts.isEmpty {
                    Text("No facts kept yet.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(model.memoryFacts) { f in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(f.key) = \(f.value)").font(.system(size: 12))
                            Text((f.source == .answer ? "Your answer" : "You said") + ", " + f.createdAt.formatted(date: .abbreviated, time: .omitted)
                                 + (f.uses > 0 ? " · used \(f.uses)×" : ""))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Forget") { model.deleteMemoryItem(f.id) }.controlSize(.small)
                    }
                }
                Toggle(LearningCopy.learnFromUse, isOn: $model.settings.learnFromUse)
                Text(LearningCopy.learnFromUseDetail)
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(LearningCopy.shortcuts).font(.system(size: 12, weight: .semibold))
                if model.memoryRoutines.isEmpty {
                    Text(LearningCopy.noShortcuts).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(model.memoryRoutines) { r in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\u{201C}\(r.request)\u{201D}").font(.system(size: 12)).lineLimit(1)
                            Text(LearningCopy.shortcutLine(r))
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button("Forget") { model.deleteMemoryItem(r.id) }.controlSize(.small)
                    }
                }
                Button(LearningCopy.forget, role: .destructive) { model.resetMemory() }
            }
            .onAppear { model.refreshMemory() }
            Section("Privacy") {
                Stepper("Keep local traces for \(model.settings.traceRetentionDays) days", value: $model.settings.traceRetentionDays, in: 0...90)
                Toggle("Include screenshots in traces (debug)", isOn: $model.settings.recordFramesInTrace)
                Toggle(SpeechInTraces.title, isOn: $model.settings.speechInTraces)
                HStack {
                    Button("Open traces folder") { model.openTraces() }
                    Button("Delete all traces", role: .destructive) { model.deleteAllTraces() }
                }
                if let m = model.traceMessage {
                    Text(m).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "built from source")
                if let v = model.newVersion {
                    Button("Fasty \(v.version) is out. See what's new…") { NSWorkspace.shared.open(v.page) }
                }
                Toggle("Tell me about new versions", isOn: applied(\.tellNewVersions))
                Text("Fasty asks GitHub once a day for its latest release. Nothing about you or this Mac is sent, and nothing is downloaded.")
                    .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Save") {
                    model.settings.blockedBundleIDs = Self.lines(blocklistText)
                    model.settings.blockedHosts = Self.lines(hostsText).map(Self.host(from:)).filter { !$0.isEmpty }
                    model.settingsChanged(model.settings)
                }
                .buttonStyle(.fasty(.primary))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(FastyTheme.ground)
        .padding(8)
        .onAppear {
            blocklistText = model.settings.blockedBundleIDs.joined(separator: "\n")
            hostsText = model.settings.blockedHosts.joined(separator: "\n")
        }
    }

    /// These settings apply at once (the rest wait for Save).
    func applied<T>(_ path: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: path] }, set: {
            model.settings[keyPath: path] = $0
            model.settingsChanged(model.settings)
        })
    }

    var stateColor: Color {
        switch model.mood {
        case .listening: FastyTheme.listening
        case .working, .thinking, .waiting: FastyTheme.flash
        case .asking, .driving: FastyTheme.ember
        case .attention: FastyTheme.stop
        case .done: FastyTheme.done
        case .ready, .sleeping: FastyTheme.silver
        }
    }

    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Accepts "example.com", "https://www.example.com/path" or "*.example.com"; keeps the host.
    static func host(from entry: String) -> String {
        var s = entry.lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if s.hasPrefix("*.") { s.removeFirst(2) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}

/// Is the microphone on, and does it hear you: a status line and bars that move with your voice.
struct MicMeterRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var mic: MicMeter
    @State private var history = [Double](repeating: 0, count: 28)

    private var status: (text: String, color: Color) {
        if let p = mic.problem { return ("Microphone problem: \(p)", FastyTheme.stop) }
        if model.microphoneMuted, model.settings.listeningMode.alwaysOn { return ("Mic off. Press ⌥Space to listen.", FastyTheme.secondary) }
        if !mic.running {
            return (model.settings.listeningMode.alwaysOn ? "Microphone is not running" : "Microphone opens while you hold ⌥Space", FastyTheme.secondary)
        }
        let name = mic.device.isEmpty ? "" : " (\(mic.device))"
        return ("Microphone is on\(name). Speak: the bars should move.", FastyTheme.done)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(status.color).frame(width: 8, height: 8)
                Text(status.text).font(.system(size: 12))
            }
            HStack(alignment: .center, spacing: 3) {
                ForEach(history.indices, id: \.self) { i in
                    Capsule()
                        .fill(mic.running ? AnyShapeStyle(FastyTheme.energy) : AnyShapeStyle(FastyTheme.line))
                        .frame(width: 4, height: 3 + 25 * history[i])
                }
            }
            .frame(height: 30)
            .animation(.linear(duration: 0.1), value: history)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone level")
            .accessibilityValue(mic.running ? "\(Int(mic.level * 100)) percent" : "off")
        }
        .padding(.vertical, 2)
        .onChange(of: mic.level) { _, new in
            history.removeFirst()
            history.append(max(0, min(1, new)))
        }
        .onChange(of: mic.running) { _, on in
            if !on { history = [Double](repeating: 0, count: history.count) }
        }
    }
}

/// The words of Settings › Learning (realtime plan 4.5): one place for what Fasty learns, and
/// one button that forgets all of it.
public enum LearningCopy {
    public static let learnFromUse = "Learn from what I do"
    public static let learnFromUseDetail = "The steps of requests that worked: when you ask for something similar again, Fasty is shown the steps that worked last time as a hint. It never repeats them on its own, and anything that could send, pay or delete is decided afresh. Kept on this Mac, encrypted."
    public static let forget = "Forget what Fasty learned"
    public static let shortcuts = "Steps that worked"
    public static let noShortcuts = "Nothing learned yet."

    /// One learned hint's line: its steps and where it ends.
    public static func shortcutLine(_ r: Routine) -> String {
        let steps = r.stepLines.joined(separator: " · ") + (r.endApp.map { " — \($0)" } ?? "")
        let state: String
        switch r.state {
        // Nothing learned is replayed: every one is a hint, with how often it worked.
        case .promoted, .shadow: state = "a hint · worked \(r.successes)×"
        case .demoted: state = "a hint · missed once"
        }
        return steps + " · " + state
    }
}

/// Wording shared by the two places Settings shows it.
enum SettingsText {
    /// Said before the first request (RELEASE_PLAN 2.4). From the owner's sessions, 25 to 27
    /// December 2026: 28 finished tasks, from 2 cents to about 2 dollars.
    static let cost = "OpenAI bills your key for what Fasty does. A short request costs a few cents; a long one, such as research over many pages, can cost a dollar or more. At the daily limit Fasty stops and says so. Settings shows what was spent today."
    /// The same words in setup and in Settings.
    static let sound = "Speech is recognised on this Mac. Once Fasty takes a request as said to it, the sound of that request also goes to OpenAI for a second, more accurate transcript. Nothing is sent during a call, or when another voice or the Mac\u{2019}s own sound is in it. Off: no sound leaves this Mac, and names and numbers are misheard more often."
    /// Explanations are for the eyes (VISUAL_PLAN 3.1).
    static let explanations = "Explanations are shown, not spoken: Fasty draws on the screen and writes each line under it. While it explains you can say \u{201C}wait\u{201D}, \u{201C}next\u{201D}, \u{201C}go back\u{201D}, \u{201C}again\u{201D} or \u{201C}stop\u{201D}, or ask about it."
}
