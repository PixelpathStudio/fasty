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

    /// Where setup was left: macOS restarts Fasty for some permissions, and setup goes on there.
    static let place = "dev.fasty.setupStep.v1"

    /// Opens at `step`, or where it was left, or at the beginning.
    public func showOnboarding(at named: OnboardingStep? = nil) {
        if onboarding == nil {
            let model = self.model
            let defaults = UserDefaults.standard
            let left = (defaults.object(forKey: Self.place) as? Int).flatMap(OnboardingStep.init)
            let view = OnboardingView(model: model, finish: { [weak self] in
                defaults.removeObject(forKey: Self.place)
                // Done once: the card does not come back at launch, and the icon appears.
                model.settings.showOnboardingAtLaunch = false
                model.settingsChanged(model.settings)
                self?.onboarding?.close()
            }, step: named ?? left ?? .hello, moved: { step in
                if model.settings.showOnboardingAtLaunch { defaults.set(step.rawValue, forKey: Self.place) }
            })
            let w = makeWindow(title: "Welcome to Fasty", view: view, size: NSSize(width: 600, height: 640))
            onboarding = w
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                // The window may close on the voice step: its set-up ends with it.
                MainActor.assumeIsolated {
                    model.setupShowing = false
                    model.voiceEnroller?().cancel(.onboarding)
                    // The next time it opens, it opens where it is needed.
                    self?.onboarding = nil
                    if let o = self?.closeObserver { NotificationCenter.default.removeObserver(o) }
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
public enum OnboardingStep: Int, CaseIterable, Sendable {
    case hello, permissions, key, selfTest, setup, voice, breath, done

    var title: String {
        switch self {
        case .hello: "Hello"
        case .permissions: "Permissions"
        case .key: "Key"
        case .selfTest: "Quick test"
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
    @State var showTests = false
    var moved: (OnboardingStep) -> Void = { _ in }
    /// A fixed point in the one-breath demo (the gallery); nil plays it.
    var demoMoment: TimeInterval?
    @State private var key = ""
    @State private var keyMessage: String?
    /// The voice step reads the passage in place: from the start without a profile, or after "Set up again".
    @State private var enrolling: Bool?

    var body: some View {
        VStack(spacing: 0) {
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
                .padding(.horizontal, 40).padding(.top, 44).padding(.bottom, 24)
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
                    .frame(width: s == step ? 20 : 6, height: 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + 1) of \(OnboardingStep.allCases.count): \(step.title)")
    }

    /// What this step is for has been done; otherwise it can be left for later.
    var stepDone: Bool {
        switch step {
        case .permissions: PermissionRow.kinds.allSatisfy { PermissionRow.state(of: $0, in: model.permissions) == .granted }
        case .key: model.apiKeyDescription != nil
        case .selfTest: !model.selfTest.isEmpty && !model.selfTestRunning
        case .voice: !model.voiceProfiles.isEmpty
        case .hello, .setup, .breath, .done: true
        }
    }

    var footer: some View {
        HStack(spacing: 8) {
            progress
            Spacer()
            if step != .hello && step != .done {
                Button("Back") { go(-1) }.buttonStyle(.fasty(.secondary))
            }
            switch step {
            case .hello: Button("Get started") { go(1) }.buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            case .done: Button("Start using Fasty", action: finish).buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            case _ where !stepDone: Button("Skip for now") { go(1) }.buttonStyle(.fasty(.secondary))
            default: Button("Continue") { go(1) }.buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 40).frame(height: 64)
        .background(FastyTheme.raised)
        .overlay(alignment: .top) { Rectangle().fill(FastyTheme.line).frame(height: 1) }
    }

    func go(_ d: Int) {
        guard let next = step.moved(by: d, justTalk: model.settings.listeningMode == .handsFree) else { return }
        withAnimation(FastyTheme.Motion.settle) { step = next }
        moved(next)
    }

    func heading(_ mood: FastyMood, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            CharacterView(mood: mood, size: 64, echo: true)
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
                SpeakingCharacter(mood: .ready, size: 140, echo: true, activity: model.speech)
                Spacer()
            }
            .padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text("Hi, I'm Fasty.").font(FastyTheme.title(32)).tracking(-0.8)
                Text("Say what you want done on your Mac, and I'll do it. You can watch every step, and take over any time: click or type in the same window.")
                    .font(.system(size: 15)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                pillar("bolt.fill", "Fast", "I start while you're still talking.")
                pillar("eye", "In plain sight", "Every step shows on screen. Every line of my code is open.")
                pillar("hand.raised", "You drive", "Click or type where I work and I let go. Stop is always one click away.")
            }
            Text("Setting up takes about three minutes. Have your OpenAI key ready.")
                .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
        }
    }

    func pillar(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(FastyTheme.primary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.raised))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 13)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var permissions: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading(stepDone ? .done : .asking, "Permissions",
                    "Click Allow and macOS asks you. If a list opens, Fasty is already in it: just switch it on.")
            VStack(spacing: 0) {
                ForEach(Array(PermissionRow.kinds.enumerated()), id: \.offset) { i, p in
                    if i > 0 { Rectangle().fill(FastyTheme.line).frame(height: 1).padding(.leading, 48) }
                    PermissionRow(kind: p, state: PermissionRow.state(of: p, in: model.permissions),
                                  asked: model.askedPermissions.contains(p),
                                  request: { model.requestPermission(p) },
                                  open: { model.openPermissionSettings(p) })
                        .padding(.vertical, 12).padding(.horizontal, 16)
                }
            }
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
            if !model.grantMismatches.isEmpty {
                Text("Not working although allowed: \(model.grantMismatches.map(\.displayName).joined(separator: ", ")). \(AppModel.signatureMismatchHint)")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.emberText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("macOS may ask to quit and reopen Fasty. Setup then goes on right here.")
                Text("The first time a video plays, macOS also asks about system audio. Allow it, so that Fasty never takes the video for you. Nothing is recorded or kept.")
            }
            .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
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
                    "Fasty thinks with OpenAI's model. You use your own key and pay OpenAI directly.")
            if let d = model.apiKeyDescription {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(FastyTheme.done)
                    Text("Your key is saved (\(d)).").font(.system(size: 13))
                    Spacer()
                    Button("Remove") { model.deleteAPIKey() }.buttonStyle(.fasty(.secondary, compact: true))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            }
            if model.apiKeyDescription == nil {
              HStack(spacing: 8) {
                SecureField("Paste your key: sk-…", text: $key)
                    .textFieldStyle(.plain)
                    .font(FastyTheme.mono(13))
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).fill(FastyTheme.raised))
                    .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.small).strokeBorder(FastyTheme.line))
                Button("Save") {
                    keyMessage = model.saveAPIKey(key) ? nil : "The key could not be saved in the Keychain. Try again."
                    key = ""
                }
                .buttonStyle(.fasty(.primary))
                .disabled(key.isEmpty)
              }
              HStack(spacing: 4) {
                Text("No key yet?").foregroundStyle(FastyTheme.secondary)
                Link("Create one on OpenAI's website", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    .foregroundStyle(FastyTheme.listening)
              }
              .font(.system(size: 12))
            }
            if let keyMessage { Text(keyMessage).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary) }
            VStack(alignment: .leading, spacing: 8) {
                Text("What it costs").font(.system(size: 13, weight: .semibold))
                Text(SettingsText.cost)
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Stepper(String(format: "Daily limit: $%.0f", model.settings.dailySpendCeiling), value: Binding(
                    get: { model.settings.dailySpendCeiling },
                    set: { model.settings.dailySpendCeiling = $0; model.settingsChanged(model.settings) }), in: 1...200, step: 1)
                    .font(.system(size: 13))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
            Text("The key stays in this Mac's Keychain. Only OpenAI ever gets it.")
                .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var selfTest: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.selfTestRunning ? .working : (model.selfTest.isEmpty ? .ready : (testPassed ? .done : .asking)), "Quick test",
                    "Watch Fasty work right here before it touches your apps.")
            Text("Fasty does all of it by itself, in a few seconds. Leave the mouse and keyboard alone while it works.")
                .font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PracticeCard(model: model)
            HStack(spacing: 14) {
                Button { model.runSelfTest() } label: {
                    HStack(spacing: 6) {
                        if testPassed { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                        Text(model.selfTestRunning ? "Testing…" : (model.selfTest.isEmpty ? "Start the test" : "Test again"))
                    }
                }
                .buttonStyle(.fasty(.primary))
                .disabled(model.selfTestRunning)
                if !model.selfTest.isEmpty, !model.selfTestRunning {
                    let checks = model.selfTest
                    Text("\(checks.count { $0.passed }) of \(checks.count) tests passed").font(.system(size: 13, weight: .semibold))
                    Button("See details") { showTests = true }
                        .buttonStyle(.plain).font(.system(size: 13)).underline().foregroundStyle(FastyTheme.secondary)
                }
            }
            .sheet(isPresented: $showTests) { SelfTestDetails(results: model.selfTest) { showTests = false } }
        }
    }

    var testPassed: Bool { !model.selfTestRunning && !model.selfTest.isEmpty && model.selfTest.allSatisfy(\.passed) }

    /// "Just talk" with the 30-second voice set-up as one step (realtime plan X4 part 1). Skipping
    /// keeps hands-free working, acting when you finish a sentence (decision 6.4).
    var voice: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading(model.voiceProfiles.isEmpty ? .listening : .done, "Your voice",
                    model.voiceProfiles.isEmpty ? "Read this aloud once, so I act only on your voice and not on the TV. It stays on this Mac. Without it, the words of everyone I hear go to OpenAI as text." : "I act only on your voice now, not on the TV or other people.")
            if let enroller = model.voiceEnroller, enrolling ?? model.voiceProfiles.isEmpty {
                EnrolmentView(model: model, enroller: enroller(), embedded: true)
                    .padding(.top, 4)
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
            VStack(alignment: .leading, spacing: 10) {
                Text("Good to know").font(.system(size: 14, weight: .semibold))
                ForEach(Self.limits, id: \.self) { l in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle().fill(FastyTheme.secondary).frame(width: 5, height: 5).offset(y: -3).accessibilityHidden(true)
                        Text(l).font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 4)
            if model.mode != .full || model.apiKeyDescription == nil {
                Text(model.apiKeyDescription == nil ? "Fasty still needs your OpenAI key." : "Some permissions are still off; Fasty shows which under the notch.")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.text)
            }
        }
    }

    /// Known limits of this version (conversation plan section 10).
    static let limits = [
        "It can make mistakes, like any AI. Check what matters.",
        "It works in windows you can see, with the Mac awake and unlocked.",
        "It understands one language: your Mac's.",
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

}

/// Every check of the quick test, on request.
struct SelfTestDetails: View {
    let results: [SelfTestResult]
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Quick test").font(FastyTheme.title(18)).tracking(-0.3)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(results, id: \.step) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        SelfTestMark(passed: r.passed)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.step.title).fontWeight(.semibold)
                            Text(r.detail).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(.system(size: 13))
                }
            }
            HStack {
                Spacer()
                Button("Close", action: close).buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 440)
        .background(FastyTheme.ground).foregroundStyle(FastyTheme.text)
    }
}

/// "Your setup": how you talk to Fasty, where it sits, whether it speaks and asks. Applied at once.
struct OnboardingSetup: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                CharacterView(mood: .listening, size: 64, echo: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your setup").font(FastyTheme.title(24)).tracking(-0.4)
                    Text("Good as it is for most people. You can change it any time in Settings.").font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
                }
            }
            HowFastyWorksControls(model: model, apply: { model.settingsChanged(model.settings) })
        }
    }
}

/// "Keep what I say in traces": the same words in onboarding and Settings.
enum SpeechInTraces {
    static let title = "Keep what I say in local traces to help fix mistakes"
    static let explanation = "Traces stay on this Mac for the days set in Settings › Privacy. They hold what Fasty did and the text it read on the screen. Off, the words Fasty heard you say are left out of them."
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
            VStack(spacing: 0) {
                option("Ask before sending, deleting or paying",
                       model.settings.confirmations == .ask ? "A card asks you first." : "Your request counts as the yes.",
                       Binding(get: { model.settings.confirmations == .ask }, set: { model.settings.confirmations = $0 ? .ask : .never; apply() }))
                Rectangle().fill(FastyTheme.line).frame(height: 1).padding(.leading, 16)
                option("Say answers out loud", "Explanations are always shown on the screen, not spoken.", binding(\.speakReplies))
                Rectangle().fill(FastyTheme.line).frame(height: 1).padding(.leading, 16)
                option("Check my words with a second transcript", SettingsText.soundShort, binding(\.secondTranscript))
            }
            .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
            .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
        }
        .font(.system(size: 13))
    }

    func binding<T>(_ path: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: path] }, set: { model.settings[keyPath: path] = $0; apply() })
    }

    func option(_ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
        .padding(16)
    }

    func choice<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
        .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
    }
}

/// One permission with one button: it asks macOS first, which also puts Fasty in the list in
/// System Settings, and after that opens the list.
struct PermissionRow: View {
    /// What setup asks for. Clicking and typing come with Accessibility: one switch in macOS, one row.
    static let kinds: [PermissionKind] = [.accessibility, .inputMonitoring, .screenRecording, .microphone, .speechRecognition]

    static func state(of p: PermissionKind, in all: [PermissionKind: PermissionState]) -> PermissionState {
        let own = all[p] ?? .unknown
        guard p == .accessibility, own == .granted else { return own }
        return all[.postEvents] ?? .unknown
    }

    enum Next: Equatable { case ask, openSettings }

    /// macOS shows its question once. After that only the list in System Settings helps. For the
    /// microphone and speech macOS says itself whether it has asked.
    static func next(_ p: PermissionKind, state: PermissionState, asked: Bool) -> Next {
        switch p {
        case .microphone, .speechRecognition: state == .denied ? .openSettings : .ask
        case .accessibility, .postEvents, .inputMonitoring, .screenRecording: asked ? .openSettings : .ask
        }
    }

    let kind: PermissionKind
    let state: PermissionState
    var asked = false
    let request: () -> Void
    let open: () -> Void

    var body: some View {
        let next = Self.next(kind, state: state, asked: asked)
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: state == .granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(state == .granted ? FastyTheme.done : FastyTheme.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.displayName).font(.system(size: 13, weight: .semibold))
                Text(state != .granted && next == .openSettings ? "Switch Fasty on in the list, then come back here." : PermissionText.why(kind))
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if state == .granted {
                Text("On").font(.system(size: 12, weight: .semibold)).foregroundStyle(FastyTheme.done)
            } else if next == .ask {
                Button("Allow", action: request).buttonStyle(.fasty(.primary, compact: true)).accessibilityLabel("Allow \(kind.displayName)")
            } else {
                Button("Open Settings", action: open).buttonStyle(.fasty(.primary, compact: true)).accessibilityLabel("Open Settings for \(kind.displayName)")
            }
        }
        .frame(minHeight: 36)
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
                     ? "Fasty does what you say without asking, commands in a terminal and installers too, and asks only when it cannot tell what you meant, such as which of two people. When a request was not clearly yours (another voice, or sound playing), it leaves sending, paying and deleting to you. It never solves CAPTCHAs, changes passwords or bypasses security warnings, and never acts in blocked apps and sites."
                     : "A card asks you before Fasty sends, posts, deletes, pays, runs a command, opens an installer or changes System Settings.")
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
                    Text("Websites Fasty never looks at or acts on (one host per line; subdomains included)").font(.system(size: 12))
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
                    Button("Fasty \(v.version) is out. See what's new…") { NSWorkspace.shared.open(NewVersion.page) }
                }
                Toggle("Tell me about new versions", isOn: applied(\.tellNewVersions))
                Text("Fasty asks its website once a day for the latest version. Nothing about you or this Mac is sent, and nothing is downloaded.")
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
                        .fill(mic.running ? AnyShapeStyle(FastyTheme.primary) : AnyShapeStyle(FastyTheme.line))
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
    /// Said before the first request (RELEASE_PLAN 2.4). From real sessions in December 2026.
    static let cost = "OpenAI bills your key for what Fasty does. A short request costs a few cents; a long one, such as research over many pages, can cost a dollar or more. At the daily limit Fasty stops and says so. Settings shows what was spent today."
    /// In setup: the same fact, short.
    static let soundShort = "The sound of a request also goes to OpenAI, so names and numbers are understood better. Off: no sound leaves this Mac."
    static let sound = "Speech is recognised on this Mac. Once Fasty takes a request as said to it, the sound of that request also goes to OpenAI for a second, more accurate transcript. Nothing is sent during a call. Without the talk key, nothing is sent when another voice or the Mac\u{2019}s own sound is in it. Off: no sound leaves this Mac, and names and numbers are misheard more often."
    /// Explanations are for the eyes (VISUAL_PLAN 3.1).
    static let explanations = "Explanations are shown, not spoken: Fasty draws on the screen and writes each line under it. While it explains you can say \u{201C}wait\u{201D}, \u{201C}next\u{201D}, \u{201C}go back\u{201D}, \u{201C}again\u{201D} or \u{201C}stop\u{201D}, or ask about it."
}
