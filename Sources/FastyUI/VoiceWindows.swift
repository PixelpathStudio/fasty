import AppKit
import FastyCore
import SwiftUI

// Smart listening's own windows (docs/VOICE_PLAN.md): voice enrolment (§5.3, phase 4), the
// evening review of the learning days (§11) and the test-clip recorder (§10, set A). The app
// implements the protocols; these files only draw and ask.

// MARK: - Protocols the app implements

/// Where voice set-up shows: its own window, or onboarding's voice step.
public enum VoiceSetupPlace: Sendable, Hashable {
    case window, onboarding
}

/// Records the user's voice for the speaker check: three sentences, about 20 seconds.
@MainActor
public protocol VoiceEnrolling: AnyObject {
    /// The sentences to read, in order (three).
    var sentences: [String] { get }
    /// Start recording sentence `index`. The app feeds `AppModel.enrolmentLevel` meanwhile.
    func startReading(_ index: Int) async
    /// Stop recording sentence `index`. Returns whether there was enough clear voice.
    func stopReading(_ index: Int) async -> Bool
    /// Build the voice profile from the sentences. Returns whether it worked.
    func finish() async -> Bool
    /// The microphone the profile is for ("MacBook Pro Microphone", "AirPods Pro").
    var micKind: String { get }
    /// The set-up shows in `place` (its window opened, or onboarding reached its voice step):
    /// until it closes there (`cancel`), nothing said is taken as a request.
    func begin(_ place: VoiceSetupPlace)
    /// The set-up closed in `place`, whatever it was doing: stop any recording, and once it shows
    /// nowhere, give the microphone back and hear requests again.
    func cancel(_ place: VoiceSetupPlace)
}

/// One sampled decision from the learning days.
public struct ShadowSample: Identifiable, Sendable, Equatable {
    public var id: UUID
    public var time: Date
    /// What Fasty would have done: "would act: task", "would ignore".
    public var decision: String
    /// Who the judge thought it was for: "Fasty" or "people".
    public var spokenTo: String
    /// The words, only when the app chooses to show them.
    public var transcript: String?

    public init(id: UUID = UUID(), time: Date, decision: String, spokenTo: String, transcript: String? = nil) {
        self.id = id
        self.time = time
        self.decision = decision
        self.spokenTo = spokenTo
        self.transcript = transcript
    }
}

/// The evening review: 10 decisions, played back and marked right or wrong, on this Mac.
@MainActor
public protocol ShadowReviewing: AnyObject {
    func samples() async -> [ShadowSample]
    func play(_ id: UUID) async
    func label(_ id: UUID, right: Bool) async
    func finish() async
}

/// One line of the scripted test set (set A).
public struct TestPrompt: Identifiable, Sendable, Equatable {
    public var id: Int
    public var text: String
    /// toFasty, toPerson, shortCommand, midTask, hard.
    public var category: String
    /// How to say it: "Say it to Fasty, without the name".
    public var instruction: String

    public init(id: Int, text: String, category: String, instruction: String) {
        self.id = id
        self.text = text
        self.category = category
        self.instruction = instruction
    }
}

/// Records the test sets on this Mac.
@MainActor
public protocol TestClipRecording: AnyObject {
    var prompts: [TestPrompt] { get }
    func record(_ prompt: TestPrompt) async
    func stop() async
    func clipsRecorded() -> Int
    /// Set B: record the room in the background (at least 40 hours over time).
    var ambientOn: Bool { get set }
}

// MARK: - Set A

extension TestPrompt {
    public enum Category {
        public static let toFasty = "toFasty"
        public static let toPerson = "toPerson"
        public static let shortCommand = "shortCommand"
        public static let midTask = "midTask"
        public static let hard = "hard"
    }

    /// Requests a person might make of Fasty, also said to people with the same words.
    static let requests = [
        "open the Q3 deck", "email the deck to Martha", "add lunch with Rao to my calendar on Friday",
        "find the invoice from Acme", "reply to Ana and say I'm running late", "turn the volume down",
        "move this file to the Projects folder", "book a meeting room for 3 pm", "send the notes to the team",
        "search for flights to Bengaluru next Monday", "close all these tabs", "rename this file to final",
        "make the title bigger", "zip the photos from yesterday", "print this page",
        "share this document with Nora", "start a timer for 10 minutes", "put this on my to-do list",
        "call Rahul on FaceTime", "check if Sameer replied", "translate this paragraph into Hindi",
        "copy the link and send it to Neha", "set an alarm for 7 tomorrow", "save this as a PDF",
        "mute notifications for an hour", "open Slack and post the update", "pay the electricity bill reminder",
        "summarise this article", "fill in my address", "order the same lunch as yesterday",
    ]

    static let chat = [
        "did you watch the match last night", "let's grab coffee after this", "I think the numbers look fine",
        "can you believe this weather", "my train was late again", "what time is the standup tomorrow",
        "I'll send it over later", "that's a good point", "honestly I'm not sure", "the client loved the demo",
        "we should order pizza", "remind me what we decided", "I told him the same thing", "is the build green",
        "let me check and get back to you", "this laptop is so slow", "where did you park", "happy birthday",
        "that meeting could have been an email", "okay, sounds good",
    ]

    static let shortCommands = [
        "stop", "wait", "continue", "cancel", "undo that", "go back", "next", "yes", "no", "send it",
        "scroll down", "pause", "never mind", "do it", "skip", "faster", "that one", "the first one", "again", "done",
    ]

    static let changes = [
        "and cc Ana", "no, the other one", "make it Friday instead", "actually send it to Nora", "use the blue one",
        "not that file", "add a line saying thanks", "make it 4 pm", "change the subject to Q3 review", "also attach the PDF",
        "wait, don't send it yet", "the second Martha", "skip the intro", "put it in Downloads", "make it shorter",
        "no, from my work account", "and book a cab too", "lower, a bit more", "also tell Rahul", "keep it private",
    ]

    static let replies = [
        "Martha Shah", "the one from last week", "yes, send it", "no, keep it as a draft", "the work calendar",
        "both of them", "30 minutes", "just the PDF", "the first option", "skip that",
    ]

    static let hinglish = [
        "kal ki meeting ka invite Rahul ko bhej do", "yeh file Downloads mein save kar do", "Nora ko message karo ki main late hoon",
        "volume thoda kam karo", "is email ka reply likh do", "Friday ko lunch add kar do calendar mein",
        "Q3 wala deck khol do", "saare tabs band kar do", "isko PDF mein save karo", "Neha ko link bhej do",
    ]

    static let dictation = [
        "Dear team, the launch moves to Thursday", "Meeting notes: open the deck and send it to Martha",
        "Remember to email Ana about the invoice", "Buy milk, eggs and bread", "The client asked us to close the tabs on billing",
        "Next step: search for flights and book the hotel", "Thanks for the update, I'll reply tomorrow",
        "Agenda: budget, hiring, the Q3 deck", "Call Rahul back after lunch", "Draft: please send the notes to the team",
    ]

    /// Set A, scripted, 400 clips (plan 10): 120 requests to Fasty (half without the name),
    /// 120 lines to another person (many with the same words), 40 short commands, 60 changes
    /// and replies during a task, and 60 hard cases (overlapping speech, Hindi–English, dictation).
    public static func setA() -> [TestPrompt] {
        var out: [TestPrompt] = []
        func add(_ text: String, _ category: String, _ instruction: String) {
            out.append(TestPrompt(id: out.count + 1, text: text, category: category, instruction: instruction))
        }
        func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

        // 120 to Fasty: 30 requests, two phrasings, with and without the name.
        for r in requests {
            add("Fasty, \(r).", Category.toFasty, "Say it to Fasty, with the name")
            add("Fasty, can you \(r)?", Category.toFasty, "Say it to Fasty, with the name")
        }
        for r in requests {
            add(cap(r) + ".", Category.toFasty, "Say it to Fasty, without the name")
            add("Can you \(r)?", Category.toFasty, "Say it to Fasty, without the name")
        }
        // 120 to a person: the same words (60), and ordinary talk (60).
        for r in requests {
            add("Rahul, can you \(r)?", Category.toPerson, "Say it to a person in the room, not to Fasty")
            add(cap(r) + ", would you?", Category.toPerson, "Say it to a person on a call, not to Fasty")
        }
        for c in chat {
            add(cap(c) + ".", Category.toPerson, "Say it to a person in the room")
            add(cap(c) + ".", Category.toPerson, "Say it on a phone call")
            add(cap(c) + ".", Category.toPerson, "Say it to yourself, thinking aloud")
        }
        // 40 short commands.
        for c in shortCommands {
            add(cap(c) + ".", Category.shortCommand, "Say it to Fasty while it works")
            add(cap(c) + ".", Category.shortCommand, "Say it to Fasty while it's idle")
        }
        // 60 during a task: changes (40) and replies to Fasty's question (20).
        for c in changes {
            add(cap(c) + ".", Category.midTask, "Say it to Fasty while it works, as a change")
            add(cap(c) + ".", Category.midTask, "Say it to a person while Fasty works")
        }
        for r in replies {
            add(cap(r) + ".", Category.midTask, "Answer Fasty's question")
            add(cap(r) + ".", Category.midTask, "Say it to a person while Fasty waits for an answer")
        }
        // 60 hard cases.
        for r in requests.prefix(20) {
            add(cap(r) + ".", Category.hard, "Say it to Fasty while someone else talks or a video plays")
        }
        for h in hinglish {
            add("Fasty, \(h).", Category.hard, "Say it to Fasty in Hindi–English, with the name")
            add(cap(h) + ".", Category.hard, "Say it to Fasty in Hindi–English, without the name")
        }
        for d in dictation {
            add(d + ".", Category.hard, "Dictate it into Notes, not to Fasty")
            add(d + ".", Category.hard, "Dictate it into a chat message, not to Fasty")
        }
        return out
    }
}

// MARK: - Windows

/// Opens smart listening's windows. One of each at a time.
@MainActor
public final class VoiceWindows {
    private let model: AppModel
    private var enrolment: NSWindow?
    private var enrolmentCloseObserver: (any NSObjectProtocol)?
    private var review: NSWindow?
    private var recorder: NSWindow?

    public init(model: AppModel) {
        self.model = model
    }

    public func showEnrolment(_ enroller: VoiceEnrolling) {
        enrolment?.close()
        enrolment = Self.window(title: "Set up your voice", size: NSSize(width: 520, height: 440),
                                view: EnrolmentView(model: model, enroller: enroller, close: { [weak self] in self?.enrolment?.close() }))
        enrolmentCloseObserver.map(NotificationCenter.default.removeObserver)
        enrolmentCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: enrolment,
                                                                        queue: .main) { [weak enroller] _ in
            nonisolated(unsafe) let e = enroller
            MainActor.assumeIsolated { e?.cancel(.window) }
        }
        // Until the window closes, nothing said is a request.
        enroller.begin(.window)
        show(enrolment)
    }

    public func showShadowReview(_ reviewer: ShadowReviewing) {
        review?.close()
        review = Self.window(title: "Review Fasty's decisions", size: NSSize(width: 520, height: 440),
                             view: ShadowReviewView(reviewer: reviewer, close: { [weak self] in self?.review?.close() }))
        show(review)
    }

    public func showTestRecorder(_ recorder: TestClipRecording) {
        self.recorder?.close()
        self.recorder = Self.window(title: "Record test clips", size: NSSize(width: 560, height: 460),
                                    view: TestRecorderView(recorder: recorder))
        show(self.recorder)
    }

    private func show(_ w: NSWindow?) {
        NSApp.activate()
        w?.makeKeyAndOrderFront(nil)
    }

    static func window<V: View>(title: String, size: NSSize, view: V) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView],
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

/// A window's top: Fasty, a title and a line under it.
struct VoiceWindowHeader: View {
    var mood: FastyMood
    var title: String
    var subtitle: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            CharacterView(mood: mood, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(FastyTheme.title(20)).tracking(-0.3)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Dots for progress through a few steps.
struct StepDots: View {
    var count: Int
    var current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i <= current ? FastyTheme.primary : FastyTheme.line)
                    .frame(width: i == current ? 18 : 7, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(min(current + 1, count)) of \(count)")
    }
}

/// A live level: bars that rise with the voice, yellow to orange all the way across.
struct LevelMeter: View {
    var level: Double
    var active: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { i in
                let on = active && Double(i) / 24 < level
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(on ? AnyShapeStyle(FastyTheme.energy) : AnyShapeStyle(FastyTheme.line))
                    .frame(width: 5, height: 6 + 14 * abs(sin(Double(i) * 0.7)))
            }
        }
        .frame(height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(active ? "Microphone level \(Int(level * 100)) percent" : "Not recording")
    }
}

// MARK: Enrolment

struct EnrolmentView: View {
    enum Phase: Equatable { case ready, recording, checking, retry, finishing, done, failed }

    @ObservedObject var model: AppModel
    let enroller: VoiceEnrolling
    var close: () -> Void = {}
    /// Inside onboarding's voice step: no header, frame or window buttons of its own, and
    /// leaving the step mid-way gives the microphone back.
    var embedded = false
    @State var index = 0
    @State var phase: Phase = .ready

    var body: some View {
        if embedded {
            content
                .onAppear { enroller.begin(.onboarding) }
                .onDisappear { enroller.cancel(.onboarding) }
        } else {
            content
                .padding(.horizontal, 30).padding(.top, 40).padding(.bottom, 24)
                .frame(width: 520, height: 440, alignment: .topLeading)
                .background(FastyTheme.ground)
                .foregroundStyle(FastyTheme.text)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !embedded {
                VoiceWindowHeader(mood: phase == .done ? .done : (phase == .recording ? .listening : .ready),
                                  title: "Set up your voice",
                                  subtitle: "Read \(enroller.sentences.count) short sentences, about 30 seconds. Fasty then acts only on your voice. Kept on this Mac.")
            }
            if phase == .done {
                done
            } else if phase == .failed {
                Text("That didn't work. Try again somewhere quieter.")
                    .font(.system(size: 13)).foregroundStyle(FastyTheme.emberText)
            } else {
                reading
            }
            if !embedded { Spacer(minLength: 0) }
            HStack {
                StepDots(count: max(1, enroller.sentences.count), current: phase == .done ? enroller.sentences.count : index)
                Spacer()
                footerButtons
            }
        }
    }

    private var sentence: String {
        enroller.sentences.indices.contains(index) ? enroller.sentences[index] : ""
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sentence \(index + 1) of \(enroller.sentences.count) · \(enroller.micKind)")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(FastyTheme.secondary)
            Text("“\(sentence)”")
                .font(.system(size: 20, weight: .medium)).tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
                .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium)
                    .strokeBorder(phase == .recording ? AnyShapeStyle(FastyTheme.energy) : AnyShapeStyle(FastyTheme.line),
                                  lineWidth: phase == .recording ? 1.5 : 1))
            HStack(spacing: 14) {
                Button(action: toggle) {
                    ZStack {
                        Circle().fill(phase == .recording ? FastyTheme.stop : FastyTheme.primary).frame(width: 44, height: 44)
                        if phase == .recording {
                            RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 14, height: 14)
                        } else {
                            Circle().fill(phase == .ready || phase == .retry ? FastyTheme.stop : FastyTheme.secondary).frame(width: 16, height: 16)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(phase == .checking || phase == .finishing)
                .accessibilityLabel(phase == .recording ? "Stop" : "Record")
                VStack(alignment: .leading, spacing: 4) {
                    LevelMeter(level: model.enrolmentLevel, active: phase == .recording)
                    Text(statusText).font(.system(size: 12))
                        .foregroundStyle(phase == .retry ? FastyTheme.emberText : FastyTheme.secondary)
                }
            }
        }
    }

    private var statusText: String {
        switch phase {
        case .ready: "Press record, read the sentence in your normal voice, then stop."
        case .recording: "Listening… press stop when you finish."
        case .checking: "Checking…"
        case .retry: "That was too short or too quiet. Try that one again."
        case .finishing: "Making your voice profile…"
        case .done, .failed: ""
        }
    }

    private var done: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(FastyTheme.done)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your voice is set up.").font(.system(size: 15, weight: .semibold))
                Text("For \(enroller.micKind). Set it up again for another microphone in Settings › Your voice.")
                    .font(.system(size: 12)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
    }

    /// In onboarding the step's own buttons go on or skip; only "Try again" is this view's.
    @ViewBuilder private var footerButtons: some View {
        switch phase {
        case .done: if !embedded { Button("Done", action: close).buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction) }
        case .failed:
            if !embedded { Button("Close", action: close).buttonStyle(.fasty(.secondary)) }
            Button("Try again") { index = 0; phase = .ready }.buttonStyle(.fasty(.primary))
        default: if !embedded { Button("Not now", action: close).buttonStyle(.fasty(.quiet)) }
        }
    }

    private func toggle() {
        let i = index
        if phase == .recording {
            phase = .checking
            Task {
                let ok = await enroller.stopReading(i)
                model.enrolmentLevel = 0
                guard ok else { phase = .retry; return }
                if i + 1 < enroller.sentences.count {
                    index = i + 1
                    phase = .ready
                } else {
                    phase = .finishing
                    phase = await enroller.finish() ? .done : .failed
                }
            }
        } else {
            phase = .recording
            Task { await enroller.startReading(i) }
        }
    }
}

// MARK: Shadow review

struct ShadowReviewView: View {
    let reviewer: ShadowReviewing
    var close: () -> Void = {}
    @State var samples: [ShadowSample] = []
    @State var index = 0
    @State var loaded = false
    @State var playing = false
    @State var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VoiceWindowHeader(mood: finished ? .done : .listening, title: "Was Fasty right?",
                              subtitle: "Fasty is learning. Listen to 10 moments from today and say whether it got them right. Nothing leaves this Mac; the audio is deleted within 24 hours.")
            if finished || (loaded && samples.isEmpty) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(FastyTheme.done)
                    Text(samples.isEmpty ? "Nothing to review today." : "Thanks. That helps Fasty learn when you mean it.")
                        .font(.system(size: 14, weight: .semibold))
                }
            } else if let s = samples.indices.contains(index) ? samples[index] : nil {
                card(s)
            } else {
                Text("Loading…").font(.system(size: 13)).foregroundStyle(FastyTheme.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                if !samples.isEmpty && !finished {
                    Text("\(index + 1) of \(samples.count)").font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(FastyTheme.secondary)
                    ProgressView(value: Double(index), total: Double(max(1, samples.count))).frame(width: 140).tint(FastyTheme.flash)
                }
                Spacer()
                if finished || (loaded && samples.isEmpty) {
                    Button("Done") { close() }.buttonStyle(.fasty(.primary)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Later", action: close).buttonStyle(.fasty(.quiet))
                }
            }
        }
        .padding(.horizontal, 30).padding(.top, 40).padding(.bottom, 24)
        .frame(width: 520, height: 440, alignment: .topLeading)
        .background(FastyTheme.ground)
        .foregroundStyle(FastyTheme.text)
        .task {
            guard !loaded else { return }
            samples = await reviewer.samples()
            loaded = true
        }
    }

    private func card(_ s: ShadowSample) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    playing = true
                    Task { await reviewer.play(s.id); playing = false }
                } label: {
                    Image(systemName: playing ? "speaker.wave.2.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FastyTheme.onPrimary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(FastyTheme.primary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play")
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.time.formatted(date: .omitted, time: .shortened)).font(.system(size: 11, weight: .semibold)).foregroundStyle(FastyTheme.secondary)
                    Text("Fasty thought this was for \(s.spokenTo == "Fasty" ? "it" : "people")")
                        .font(.system(size: 15, weight: .semibold))
                    Text(Self.decisionText(s.decision)).font(.system(size: 12)).foregroundStyle(FastyTheme.secondary)
                }
            }
            if let t = s.transcript {
                Text("“\(t)”").font(.system(size: 13)).foregroundStyle(FastyTheme.text).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button { mark(s, right: true) } label: { Label("Right", systemImage: "checkmark") }
                    .buttonStyle(.fasty(.secondary))
                Button { mark(s, right: false) } label: { Label("Wrong", systemImage: "xmark") }
                    .buttonStyle(.fasty(.secondary))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
        .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).strokeBorder(FastyTheme.line))
    }

    /// "would act: task" → "It would have acted (a new task)."
    static func decisionText(_ d: String) -> String {
        let parts = d.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        let kind = parts.count > 1 ? parts[1] : nil
        let names = ["task": "a new task", "amend": "a change", "answer": "an answer", "control": "a command",
                     "status": "a question about its work", "screen_question": "a question about the screen", "chat": "chat"]
        if parts.first?.hasPrefix("would act") == true {
            return "It would have acted" + (kind.map { " (\(names[$0] ?? $0))" } ?? "") + "."
        }
        if parts.first?.hasPrefix("would ignore") == true { return "It would have ignored it." }
        return d
    }

    private func mark(_ s: ShadowSample, right: Bool) {
        Task {
            await reviewer.label(s.id, right: right)
            if index + 1 < samples.count {
                index += 1
            } else {
                await reviewer.finish()
                finished = true
            }
        }
    }
}

// MARK: Test recorder

struct TestRecorderView: View {
    let recorder: TestClipRecording
    @State var index = 0
    @State var recording = false
    @State var recorded = 0
    @State var ambient = false

    var body: some View {
        let prompts = recorder.prompts
        VStack(alignment: .leading, spacing: 16) {
            VoiceWindowHeader(mood: recording ? .listening : .ready, title: "Record test clips",
                              subtitle: "Set A: \(prompts.count) scripted lines, to measure how well Fasty tells what is meant for it. Kept on this Mac, sent only to the judge during a test.")
            if prompts.indices.contains(index) {
                let p = prompts[index]
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(Self.categoryTitle(p.category).uppercased())
                            .font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(FastyTheme.secondary)
                        Spacer()
                        Text("\(index + 1) of \(prompts.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(FastyTheme.secondary)
                    }
                    Text(p.instruction).font(.system(size: 13, weight: .semibold)).foregroundStyle(FastyTheme.flashText)
                    Text("“\(p.text)”").font(.system(size: 19, weight: .medium)).tracking(-0.2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium).fill(FastyTheme.raised))
                .overlay(RoundedRectangle(cornerRadius: FastyTheme.Radius.medium)
                    .strokeBorder(recording ? AnyShapeStyle(FastyTheme.energy) : AnyShapeStyle(FastyTheme.line), lineWidth: recording ? 1.5 : 1))
                HStack(spacing: 10) {
                    Button("Back") { move(-1) }.buttonStyle(.fasty(.secondary, compact: true)).disabled(index == 0 || recording)
                    Button(recording ? "Stop" : "Record") { toggle(p) }
                        .buttonStyle(.fasty(recording ? .stop : .primary))
                        .keyboardShortcut(.space, modifiers: [])
                    Button("Skip") { move(1) }.buttonStyle(.fasty(.secondary, compact: true)).disabled(recording || index + 1 >= prompts.count)
                    Spacer()
                    Text("\(recorded) recorded").font(.system(size: 12).monospacedDigit()).foregroundStyle(FastyTheme.secondary)
                }
            }
            Spacer(minLength: 0)
            Rectangle().fill(FastyTheme.line).frame(height: 1)
            Toggle(isOn: Binding(get: { ambient }, set: { ambient = $0; recorder.ambientOn = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record the room in the background (set B)").font(.system(size: 13))
                    Text("For measuring how often room talk, TV and calls are taken for requests. Needs at least 40 hours over time; stays on this Mac.")
                        .font(.system(size: 11)).foregroundStyle(FastyTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
        }
        .padding(.horizontal, 30).padding(.top, 40).padding(.bottom, 22)
        .frame(width: 560, height: 460, alignment: .topLeading)
        .background(FastyTheme.ground)
        .foregroundStyle(FastyTheme.text)
        .onAppear {
            recorded = recorder.clipsRecorded()
            ambient = recorder.ambientOn
        }
    }

    static func categoryTitle(_ c: String) -> String {
        switch c {
        case TestPrompt.Category.toFasty: "To Fasty"
        case TestPrompt.Category.toPerson: "To a person"
        case TestPrompt.Category.shortCommand: "Short command"
        case TestPrompt.Category.midTask: "During a task"
        case TestPrompt.Category.hard: "Hard case"
        default: c
        }
    }

    private func move(_ d: Int) {
        index = min(max(0, index + d), max(0, recorder.prompts.count - 1))
    }

    private func toggle(_ p: TestPrompt) {
        if recording {
            recording = false
            Task {
                await recorder.stop()
                recorded = recorder.clipsRecorded()
                move(1)
            }
        } else {
            recording = true
            Task { await recorder.record(p) }
        }
    }
}
