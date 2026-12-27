import AVFoundation
import FastyCore
import FastyEar
import FastyMac
import FastyPlatform
import FastyUI
import Foundation

/// Who is speaking (docs/LISTENING_REDESIGN.md 3.1): the voice check against your enrolled
/// voice, other voices heard recently, calls, and the Mac's own sound. The Listener asks it
/// whose voice a line was; the Gate decides what to do with it. Nothing here leaves the Mac.
@MainActor
final class VoiceListening {
    private let model: AppModel
    private let ear: Ear
    let checker = SpeakerChecker()
    private let tap = SystemAudioTap()
    /// What the Mac plays, for the echo canceller in the Ear (LISTENING_REDESIGN 3.1).
    private let echo = EchoReference()

    private(set) var inCall = false
    private var conditionsCheckedAt = Date.distantPast
    /// Something the Listener shows changed (a call started or ended).
    var onChange: () -> Void = {}
    /// A line for the trace about the audio machinery itself (never audio, never speech).
    var onTrace: (String, [String: JSONValue]) -> Void = { _, _ in }

    init(model: AppModel, ear: Ear) {
        self.model = model
        self.ear = ear
        let echo = self.echo
        // On the tap's worker thread, never its audio callback (SECOND_RUN_PLAN 3.F).
        tap.setSampleSink { samples, host, rate in echo.append(samples, hostTime: host, sampleRate: rate) }
        refreshProfileState()
        // Every start, restart (another output device or format) and failure of the tap is traced.
        tap.setEventSink { [weak self] e in
            Task { @MainActor in
                self?.onTrace("audio.tap", ["event": .string(e.what), "ok": .bool(e.ok), "why": e.why.map(JSONValue.string) ?? .null,
                                            "sampleRate": .number(e.sampleRate), "channels": .number(Double(e.channels))])
            }
        }
    }

    private var settings: AppSettings { model.settings }

    /// Match the voice check and the microphone to the settings.
    /// What the app shows about your voice: only profiles this speaker model can use count, and
    /// Just talk without one shows "Set up your voice" (plan review #A).
    func refreshProfileState() {
        model.voiceProfiles = checker.usableKinds()
        model.voiceSetupNeeded = settings.listeningMode == .handsFree && model.voiceProfiles.isEmpty
    }

    func configure() {
        refreshConditions(force: true)
        ear.speakerChecker = checker
        ear.preferredInputDevice = MicPicker.preferredInput(useHeadsetMic: settings.useHeadsetMic, inCall: inCall)
        refreshProfileState()
    }

    /// Calls, checked every few seconds by the Listener's audio poll.
    func refreshConditions(force: Bool = false) {
        guard force || Date().timeIntervalSince(conditionsCheckedAt) >= 5 else { return }
        conditionsCheckedAt = Date()
        let call = CallDetector.current()
        guard call != inCall else { return }
        inCall = call
        onChange()
    }

    func shutdown() {
        stopTap()
    }

    private func stopTap() {
        ear.echoReference = nil
        if tap.isRunning { tap.stop() }
        echo.reset()
    }

    // MARK: One utterance

    /// Whose voice the speech in progress is (FastyCore, shared with the bench's speech-set runner).
    private var voices = SpeakerState()
    /// An utterance is being heard (from speech start until it is routed).
    var inUtterance: Bool { voices.inUtterance }
    var speaker: SpeakerMatch { voices.speaker }

    func otherVoice(within seconds: Double) -> Bool { voices.otherVoice(within: seconds) }

    func speechStarted() { voices.speechStarted() }

    func speakerHeard(_ m: SpeakerMatch, final: Bool) { voices.heard(m, final: final) }

    /// The utterance was routed.
    func utteranceEnded() { voices.utteranceEnded() }

    // MARK: Media

    /// Video or music through the speakers: start or stop listening to the system's own audio.
    /// Called every second: a tap that stopped by itself (it could not be made again after the
    /// output device changed) is started again, a failed start no sooner than 30 s later.
    func updateTap(playingThroughSpeakers: Bool) {
        let want = settings.tellMediaApart && playingThroughSpeakers
        if want, !tap.isRunning {
            if let failed = tapFailedAt, Date().timeIntervalSince(failed) < 30 { return }
            // While the Mac plays through its speakers, its sound is taken out of the microphone.
            if tap.start() {
                tapFailedAt = nil
                ear.echoReference = echo
            } else {
                // No reference: the microphone is heard as it is (the failure is in the trace).
                tapFailedAt = Date()
                ear.echoReference = nil
                echo.reset()
            }
        } else if !want {
            tapFailedAt = nil
            if tap.isRunning || ear.echoReference != nil { stopTap() }
        }
    }

    private var tapFailedAt: Date?

    var tellsMediaApart: Bool { settings.tellMediaApart && tap.isRunning }

    /// The tap's audio callback thread and how the echo reference keeps up, for the trace.
    var tapThread: (gauge: AudioHandoff.Gauge, echo: (asked: Int, late: Int, failures: Int))? {
        tap.gauge.map { ($0, echo.readStats) }
    }

    /// The speech follows what the Mac is playing (plan 5.5): media, not a person.
    func soundsLikeMedia() -> Bool {
        guard tellsMediaApart else { return false }
        let n = 150
        return EnvelopeCorrelation.best(mic: ear.micEnvelope(last: n), system: tap.envelope(last: n)) >= 0.8
    }
}

// MARK: - Voice set-up

/// The microphone's 16 kHz samples for a setup window, and the setup capture it holds.
@MainActor
final class SampleTap {
    var sink: (([Float]) -> Void)?
    /// A setup window that asks you to speak opened (true) or closed (false): the microphone stays
    /// on and nothing heard is a request until it closes (the Listener's setup capture).
    var capture: (Bool) -> Void = { _ in }
}

/// Voice set-up, in its own window or in onboarding's voice step. From the moment the step shows
/// until it closes, whatever the step (reading, between readings, done), Fasty takes no speech as
/// a request: the passage is read aloud and some of it sounds like requests.
@MainActor
final class EnrolmentHost: VoiceEnrolling {
    private let enrolment = VoiceEnrolment()
    private let smart: VoiceListening
    private let ear: Ear
    private let tap: SampleTap
    private let model: AppModel

    init(smart: VoiceListening, ear: Ear, tap: SampleTap, model: AppModel) {
        self.smart = smart
        self.ear = ear
        self.tap = tap
        self.model = model
    }

    var passage: String { VoiceEnrolment.passage }
    var micKind: String { MicPicker.defaultInput()?.name ?? ear.micKind }
    /// Where set-up shows now: the capture holds while it shows anywhere.
    private var places: Set<VoiceSetupPlace> = []

    func begin(_ place: VoiceSetupPlace) {
        let was = places.isEmpty
        places.insert(place)
        if was { tap.capture(true) }
    }

    func startReading() async {
        enrolment.startReading()
        model.enrolment = EnrolmentMeter()
        let e = enrolment
        let model = self.model
        tap.sink = { s in
            e.feed(s)
            let rms = sqrt(s.reduce(0) { $0 + $1 * $1 } / Float(max(1, s.count)))
            let p = e.progress()
            model.enrolment = EnrolmentMeter(level: min(1, Double(rms) * 8), heard: p.heard, over: p.over)
        }
    }

    func stopReading() async -> Bool {
        tap.sink = nil
        model.enrolment = EnrolmentMeter()
        return enrolment.stopReading()
    }

    /// The profile is built off the main thread: the Ear's events keep flowing meanwhile.
    func finish() async -> Bool {
        let e = enrolment, checker = smart.checker, kind = ear.micKind
        let built = await Task.detached(priority: .userInitiated) { (try? e.finish(checker: checker, micKind: kind)) != nil }.value
        if built { smart.refreshProfileState() }
        return built
    }

    /// The set-up closed in `place`, whatever it was doing: no recording and no samples left,
    /// and once it shows nowhere, requests are heard again.
    func cancel(_ place: VoiceSetupPlace) {
        tap.sink = nil
        model.enrolment = EnrolmentMeter()
        enrolment.reset()
        guard places.remove(place) != nil, places.isEmpty else { return }
        tap.capture(false)
    }
}
