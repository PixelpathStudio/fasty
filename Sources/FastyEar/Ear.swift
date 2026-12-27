@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import FastyCore
import FastyPlatform
import Foundation
import Speech

/// What the Ear reports.
public enum EarEvent: Sendable, Equatable {
    /// Voice started (warm the connection, take the context snapshot).
    case speechStarted
    /// The voice detector hears a voice now (true), or it has stopped (false): each change, once,
    /// whatever utterance is open. The one report of whether somebody is speaking.
    case voice(Bool)
    /// Words of the current utterance so far, with how many are final and when each ended
    /// (realtime plan W2a). Sent whenever the text changes.
    case partial(Partial)
    /// The voice stopped (the pause may still turn out to be inside the sentence): the words so
    /// far, once the recogniser has caught up with the pause (or `catchUp` seconds into it).
    case voiceEnded(String)
    case utterance(SegmentedUtterance)
    /// Input level 0…1 (about 10 times a second).
    case level(Double)
    case notice(String)
    /// The audio input or output changed (a headset plugged in, a device removed): restart.
    case deviceChanged
    /// Audio of the current utterance for the judge (plan 5.2): 24 kHz mono PCM16 little-endian, in
    /// pieces of about 100 ms. The first pieces carry 300 ms of pre-roll from before the start of
    /// speech; pieces follow while the utterance is open (pauses included), and the last piece comes
    /// just before `.utterance`. `voiced`: the voice detector heard voice at the end of the piece.
    case voiceAudio(Data, seconds: Double, voiced: Bool)
    /// The speaker check (plan 5.3, SECOND_RUN_PLAN 3.E): scored on all the audio of the utterance
    /// heard so far, again and again as it grows (from 1 s of voice, every further half second,
    /// and at each pause just before `.voiceEnded`), and the final one just before `.utterance`
    /// for the same utterance. Each reading carries its similarity and how much voice it had.
    /// `.unknown` when no checker or no profile is set. Never the audio.
    case speaker(SpeakerReading, final: Bool)
}

extension EarEvent {
    /// The listening pipeline's event for this one, with audio times moved onto the caller's
    /// capture timeline (`captureBase` added): what the app's Listener and the bench's speech-set
    /// runner both send. `audioNow` is the Ear's own clock now, to date the end of the voice.
    /// Nil for what the pipeline doesn't take (levels, notices, device changes, the audio itself).
    public func pipelineEvent(captureBase: Double, audioNow: Double, now: MonoInstant = .now) -> PipelineEvent? {
        switch self {
        case .speechStarted:
            return .speechStarted
        case .partial(let p):
            return .partial(p.shifted(by: captureBase))
        case .utterance(var s):
            // "Spoken at" is when the voice ended: latency is measured from there (plan 8).
            let voiceEnded = now.advanced(by: .milliseconds(-Int(max(0, audioNow - s.end) * 1000)))
            s.start += captureBase
            s.end += captureBase
            return .segment(s, voiceEndedAt: voiceEnded)
        case .voiceEnded(let text):
            return .voiceEnded(text)
        case .speaker(let m, let final):
            return .speaker(m, final: final)
        case .voice(let on):
            return .voiceActivity(on)
        case .voiceAudio, .level, .notice, .deviceChanged:
            return nil
        }
    }
}

/// Continuous listening (conversation plan 4.3): one recogniser session that stays open, voice
/// activity on the audio, adaptive ends of utterance and the continuation window.
///
/// Uses Apple's long-form speech API (time-ranged volatile and final results) and falls back to
/// the older recogniser when its model is not available. Input is the microphone or, for tests and
/// the bench, an audio file.
public final class Ear: @unchecked Sendable {
    public enum Input: Sendable {
        /// `echoCancellation`: hear the user while Fasty speaks (phase 7); replies must then play
        /// through `playbackEngine`.
        case microphone(echoCancellation: Bool)
        /// `speed` 1 is real time; larger feeds faster.
        case file(URL, speed: Double)
    }

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var fileTask: Task<Void, Never>?
    private var recognizer: (any EarRecognizer)?
    private var vad = VoiceActivityDetector(sampleRate: 16000)
    private var segmenter = UtteranceSegmenter()
    private var continuation: AsyncStream<EarEvent>.Continuation?
    /// The microphone's hand-off (SECOND_RUN_PLAN 3.F): the tap's callback copies into it and
    /// its worker runs `process`. Under `lock`.
    private var handoff: AudioHandoff?
    private var lastHandoff: AudioHandoff?
    /// Used only by `process` (the hand-off's worker, or the file reader's task): the one
    /// converter to 16 kHz, kept across pieces.
    private var resampler: AudioResampler?
    private var resamplerRate = 0.0
    /// Pieces lost because the converter could not be made or failed (under `lock`).
    private var conversionFailures = 0
    /// The newest voice reading asked for (under `lock`): an older one still waiting is skipped.
    private var readingSerial = 0
    private var lastPartial = ""
    /// When the recogniser's results for the open utterance came.
    private var recogniserTiming = RecogniserTiming()
    private var lastLevelAt = 0.0
    /// Seconds of voice heard since the recogniser last sent anything (review P1.5): a recogniser
    /// that stopped quietly is noticed and restarted instead of Fasty going deaf.
    private var voicedWithoutWords = 0.0
    /// Voice this long with no words from the recogniser means it stopped. It doubles after each
    /// restart that brings no words (music with no speech), up to a minute, and resets on words.
    private var deafAfter = 8.0
    private var configObserver: (any NSObjectProtocol)?
    private let vadFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    public let locale: Locale
    public private(set) var echoCancellationOn = false
    public private(set) var recognizerName = "none"
    /// The older recogniser is in use (under `lock`).
    private var usesLegacyRecognizer = false
    private var hints: [String] = []

    /// The pauses that end an utterance: fixed (final plan 4.3).
    private let timing = PauseTiming.today

    /// A fresh segmenter with the pauses in use.
    private func newSegmenter() -> UtteranceSegmenter {
        var s = UtteranceSegmenter()
        s.timing = timing
        return s
    }

    /// Names and words to listen for (people on screen, app names). Applied now and on every
    /// recogniser start.
    public func setHints(_ words: [String]) {
        let list = hintList(words)
        let r = lock.withLock { () -> (any EarRecognizer)? in
            guard list != hints else { return nil }
            hints = list
            return recognizer
        }
        if let r { Task { await r.setHints(list) } }
    }

    // Utterance audio (plan 5.2 and 5.3), all under `lock`.
    private var rolling = RollingSamples(capacity: 16000)
    private var utterance: UtteranceAudio?
    private var lastVoiceEnd: Double = 0
    private var lastUtterance: [Float] = []
    /// The last few utterances' samples by number, for a second transcription (under `lock`).
    private var keptAudio: [(id: UInt64, samples: [Float])] = []
    private var audioSerial: UInt64 = 0
    private var envelope = EnvelopeRing(capacity: 500)
    private var _silenceBeforeSpeech: Double = 0
    private var _speakerChecker: SpeakerChecker?
    private var _preferredInputDevice: AudioDeviceID?
    private var _onSamples16k: (@Sendable ([Float]) -> Void)?
    private var _echoReference: EchoReference?
    /// Used only by `process`.
    private var canceller: EchoCanceller?
    private var cancellerReference: ObjectIdentifier?
    private var referenceCursor = EchoReferenceCursor()
    public var echoStats: EchoCanceller.Stats? { lock.withLock { _echoStats } }
    private var _echoStats: EchoCanceller.Stats?

    /// The microphone callback's thread (its stack, its counts) and the pieces lost to a failed
    /// conversion, for the trace. Nil before the microphone first started.
    public var audioThread: (gauge: AudioHandoff.Gauge, conversionFailures: Int)? {
        lock.withLock { (handoff ?? lastHandoff).map { ($0.gauge, conversionFailures) } }
    }

    /// What the Mac plays (the system audio tap), to take out of the microphone before anything
    /// listens (LISTENING_REDESIGN 3.1). Nil: no canceller, the microphone as it is.
    public var echoReference: EchoReference? {
        get { lock.withLock { _echoReference } }
        set { lock.withLock { _echoReference = newValue } }
    }

    /// Compares each utterance with the user's voice. Nil: `.speaker(.unknown, …)`.
    public var speakerChecker: SpeakerChecker? {
        get { lock.withLock { _speakerChecker } }
        set { lock.withLock { _speakerChecker = newValue } }
    }

    /// The input device to use at the next microphone start; nil for the system default.
    public var preferredInputDevice: AudioDeviceID? {
        get { lock.withLock { _preferredInputDevice } }
        set { lock.withLock { _preferredInputDevice = newValue } }
    }

    /// Every 16 kHz mono piece the Ear hears, for onboarding's voice readings (`VoiceEnrolment.feed`).
    /// Called on the Ear's worker thread; keep it short.
    public var onSamples16k: (@Sendable ([Float]) -> Void)? {
        get { lock.withLock { _onSamples16k } }
        set { lock.withLock { _onSamples16k = newValue } }
    }

    /// Seconds of silence before the current (or last) utterance started.
    public var silenceBeforeSpeech: Double { lock.withLock { _silenceBeforeSpeech } }

    /// The kind of microphone in use, for the per-mic voice profile: "built-in", "headset"
    /// (Bluetooth), "usb" or "other".
    public var micKind: String {
        let device = preferredInputDevice ?? EarDevices.defaultInput()
        return device.map { EarDevices.micKind(device: $0) } ?? "other"
    }

    /// The last finished utterance's 16 kHz samples (pre-roll included), for enrolment and
    /// adaptation. Kept in memory only, and only the last one.
    public func lastUtteranceSamples() -> [Float] { lock.withLock { lastUtterance } }

    /// The 16 kHz samples of the utterance with this number (`SegmentedUtterance.audio`), or nil
    /// when it is no longer kept. A second transcription asks by number, so it never gets the
    /// audio of other speech (final plan 4.2). Memory only; the last few.
    public func samples(ofUtterance audio: UInt64) -> [Float]? {
        lock.withLock { keptAudio.first { $0.id == audio }?.samples }
    }

    /// The microphone's loudness every 20 ms, the newest last, for `EnvelopeCorrelation` against
    /// the system audio's envelope.
    public func micEnvelope(last count: Int) -> [Float] { lock.withLock { envelope.last(count) } }

    public init(locale: Locale = Locale.current) {
        self.locale = locale
    }

    /// The engine replies should play through while echo cancellation is on, so the Mac's own
    /// voice is removed from what the microphone hears.
    public var playbackEngine: AVAudioEngine? { lock.withLock { echoCancellationOn ? engine : nil } }

    /// Audio time of everything heard so far.
    public var audioNow: Double { lock.withLock { vad.now } }

    public func start(_ input: Input) async throws -> AsyncStream<EarEvent> {
        await stop()
        let (stream, cont) = AsyncStream.makeStream(of: EarEvent.self, bufferingPolicy: .bufferingNewest(200))
        lock.withLock {
            vad = VoiceActivityDetector(sampleRate: 16000)
            segmenter = newSegmenter()
            continuation = cont
            lastPartial = ""
            rolling = RollingSamples(capacity: 16000)
            utterance = nil
            lastVoiceEnd = 0
            envelope = EnvelopeRing(capacity: 500)
            lastLevelAt = 0
            voicedWithoutWords = 0
        }
        let recognizer: any EarRecognizer
        if let r = await AnalyzerRecognizer.make(locale: locale) {
            recognizer = r
            recognizerName = "SpeechAnalyzer"
        } else {
            recognizer = LegacyRecognizer(locale: locale)
            recognizerName = "SFSpeechRecognizer"
            cont.yield(.notice("Using the older speech recogniser."))
        }
        try await recognizer.start { [weak self] in self?.recognized($0) }
        let legacy = recognizer is LegacyRecognizer
        let startHints = lock.withLock { () -> [String] in
            self.recognizer = recognizer
            usesLegacyRecognizer = legacy
            return hints
        }
        if !startHints.isEmpty { await recognizer.setHints(startHints) }
        switch input {
        case .microphone(let echo):
            try startMicrophone(echoCancellation: echo)
        case .file(let url, let speed):
            try startFile(url, speed: speed)
        }
        return stream
    }

    /// The talk key was released: end the current utterance as soon as its words are in.
    public func flush() {
        let talking = lock.withLock { () -> (any EarRecognizer)? in
            segmenter.flush(at: vad.now)
            // A voice that had stopped already asked for its words then.
            return vad.isSpeaking ? recognizer : nil
        }
        talking?.voiceStopped()
    }

    /// Whether an utterance is in progress (voice heard, not yet ended).
    public var inUtterance: Bool { lock.withLock { segmenter.active } }

    public func stop() async {
        let (e, r, f, c, h) = lock.withLock { () -> (AVAudioEngine?, (any EarRecognizer)?, Task<Void, Never>?, AsyncStream<EarEvent>.Continuation?, AudioHandoff?) in
            let v = (engine, recognizer, fileTask, continuation, handoff)
            if let handoff { lastHandoff = handoff }
            handoff = nil
            engine = nil
            recognizer = nil
            fileTask = nil
            continuation = nil
            echoCancellationOn = false
            if let o = configObserver { NotificationCenter.default.removeObserver(o) }
            configObserver = nil
            return v
        }
        f?.cancel()
        if let e {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        // After the tap is gone: the worker that drained it.
        h?.stop()
        await r?.finish()
        c?.finish()
    }

    // MARK: Inputs

    private func startMicrophone(echoCancellation: Bool) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let device = preferredInputDevice, let unit = input.audioUnit {
            // Before voice processing, which builds its own device around this one.
            var d = device
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr { emit(.notice("Could not use the chosen microphone; using the default one.")) }
        }
        var echo = false
        if echoCancellation {
            do {
                try input.setVoiceProcessingEnabled(true)
                // Keep the level natural for voice detection, and do not lower other apps' audio.
                input.isVoiceProcessingAGCEnabled = false
                input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                    enableAdvancedDucking: false, duckingLevel: .min)
                echo = true
            } catch {
                emit(.notice("Echo cancellation is not available here; Fasty will not hear you while it speaks."))
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw EarError.noMicrophone }
        // The tap's callback copies the samples and their host time into the hand-off and
        // returns (SECOND_RUN_PLAN 3.F). Everything else runs on the hand-off's worker.
        let rate = format.sampleRate
        let layout = MicLayout(format)
        let handoff = AudioHandoff(sampleRate: rate, seconds: 4)
        handoff.start(name: "dev.fasty.ear.worker") { [weak self] piece in
            self?.process(piece.samples, rate: rate, hostTime: piece.hostTime)
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
            Ear.copy(buffer, time, layout, into: handoff)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            handoff.stop()
            throw error
        }
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.emit(.deviceChanged)
        }
        lock.withLock {
            self.engine = engine
            self.handoff = handoff
            echoCancellationOn = echo
            configObserver = observer
        }
    }

    private func startFile(_ url: URL, speed: Double) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate * 0.05)
        let task = Task.detached { [weak self] in
            let start = ContinuousClock.now
            var fed = 0.0
            while !Task.isCancelled {
                guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { break }
                do { try file.read(into: buf, frameCount: chunk) } catch { break }
                if buf.frameLength == 0 { break }
                self?.process(Ear.monoSamples(buf), rate: format.sampleRate, hostTime: nil)
                fed += Double(buf.frameLength) / format.sampleRate
                let due = start + .milliseconds(Int(fed / speed * 1000))
                try? await Task.sleep(until: due, clock: .continuous)
            }
            // Then silence until stopped, as a quiet room would give: the last utterance ends,
            // and late recogniser results still reach the segmenter.
            if let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) {
                silence.frameLength = chunk
                let quiet = [Float](repeating: 0, count: Int(chunk))
                while !Task.isCancelled {
                    self?.process(quiet, rate: format.sampleRate, hostTime: nil)
                    fed += 0.05
                    let due = start + .milliseconds(Int(fed / speed * 1000))
                    try? await Task.sleep(until: due, clock: .continuous)
                }
            }
        }
        lock.withLock { fileTask = task }
    }

    /// How the microphone's buffers are laid out, read once when the tap is installed.
    struct MicLayout: Sendable {
        var channels: Int
        var interleaved: Bool
        init(_ format: AVAudioFormat) {
            channels = max(1, Int(format.channelCount))
            interleaved = format.isInterleaved
        }
    }

    /// The tap's callback: the buffer's samples, mixed to mono, and its host time go into the
    /// hand-off's ring. Nothing else happens here. Echo cancellation hands the microphone over as
    /// many channels (9 on recent Macs), all the same voice: more than two channels become the
    /// first; one or two are averaged.
    static func copy(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime, _ layout: MicLayout, into handoff: AudioHandoff) {
        guard let data = buffer.floatChannelData else {
            _ = handoff.begin(frames: 0)
            return
        }
        guard handoff.begin(frames: Int(buffer.frameLength)) else { return }
        let used = layout.channels > 2 ? 1 : layout.channels
        let scale = 1 / Float(used)
        if layout.interleaved {
            for c in 0..<used { handoff.add(UnsafePointer(data[0]) + c, stride: layout.channels, scale: scale) }
        } else {
            for c in 0..<used { handoff.add(UnsafePointer(data[c]), stride: 1, scale: scale) }
        }
        let valid = time.isHostTimeValid
        handoff.commit(hostTime: valid ? time.hostTime : 0, hostTimeValid: valid)
    }

    /// A buffer's samples as mono, by the same rule as `copy` (the file input; not a callback).
    static func monoSamples(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let n = Int(buffer.frameLength)
        guard n > 0, let data = buffer.floatChannelData else { return [] }
        let layout = MicLayout(buffer.format)
        let used = layout.channels > 2 ? 1 : layout.channels
        var out = [Float](repeating: 0, count: n)
        for c in 0..<used {
            let p = layout.interleaved ? data[0] + c : data[c]
            let stride = layout.interleaved ? layout.channels : 1
            for i in 0..<n { out[i] += p[i * stride] / Float(used) }
        }
        return out
    }

    // MARK: Processing

    /// What `process` decided under the lock, emitted in order after it (speaker checks run outside).
    private enum Pending {
        case event(EarEvent)
        /// A voice reading on this audio, of which `voiced` samples were voice. `serial`: a
        /// reading that is not final is skipped when a newer one was asked for meanwhile.
        case speaker([Float], voiced: Int, final: Bool, serial: Int)
    }

    /// Voice before the first reading of an utterance, and between readings (16 kHz samples).
    static let firstReadingSamples = 16000
    static let readingEverySamples = 8000

    /// One piece of mono audio at `rate`, on the hand-off's worker (or the file reader's task):
    /// never an audio callback.
    private func process(_ mono: [Float], rate: Double, hostTime: UInt64?) {
        guard !mono.isEmpty else { return }
        let (recognizer, reference) = lock.withLock { (self.recognizer, _echoReference) }
        if resampler == nil || resamplerRate != rate {
            resampler = AudioResampler(monoFrom: rate, to: vadFormat.sampleRate)
            resamplerRate = rate
        }
        let failuresBefore = resampler?.failures ?? 0
        var samples = resampler?.convert(mono) ?? []
        if resampler == nil || resampler?.failures != failuresBefore {
            lock.withLock { conversionFailures += 1 }
        }
        guard !samples.isEmpty else { return }
        // The Mac's own sound out first, so the recogniser, the voice detector and the voice
        // check hear you and not the video (LISTENING_REDESIGN 3.1).
        var stats: EchoCanceller.Stats?
        if let reference, let hostTime {
            if cancellerReference != ObjectIdentifier(reference) {
                canceller = EchoCanceller()
                cancellerReference = ObjectIdentifier(reference)
                referenceCursor.reset()
            }
            let ref = referenceCursor.read(reference, hostTime: hostTime, count: samples.count)
            samples = canceller!.process(mic: samples, reference: ref)
            stats = canceller!.stats
        } else if canceller != nil {
            canceller = nil
            cancellerReference = nil
        }
        if let heard = AudioResampler.buffer(samples, format: vadFormat) { recognizer?.feed(heard) }
        var out: [Pending] = []
        var voiceStopped = false
        let (tap, checker) = lock.withLock { () -> ((@Sendable ([Float]) -> Void)?, SpeakerChecker?) in
            _echoStats = stats
            rolling.append(samples)
            envelope.feed(samples)
            utterance?.append(samples)
            for e in vad.feed(samples) {
                switch e {
                case .speechStarted(let t):
                    let wasActive = segmenter.active
                    segmenter.speechStarted(at: t)
                    if !wasActive {
                        out.append(.event(.speechStarted))
                        _silenceBeforeSpeech = max(0, t - lastVoiceEnd)
                        // 300 ms of pre-roll from the rolling buffer (which holds this piece too).
                        utterance = UtteranceAudio(startSample: rolling.end, samples: [])
                        let from = max(rolling.start, Int(((t - 0.3) * 16000).rounded()))
                        utterance?.startSample = from
                        utterance?.append(rolling.since(from))
                    }
                    out.append(.event(.voice(true)))
                case .speechEnded(let t):
                    out.append(.event(.voice(false)))
                    lastVoiceEnd = t
                    segmenter.speechEnded(at: t)
                    voiceStopped = true
                }
            }
            if vad.isSpeaking {
                utterance?.voicedSamples += samples.count
                voicedWithoutWords += Double(samples.count) / 16000
                if voicedWithoutWords >= deafAfter {
                    voicedWithoutWords = 0
                    deafAfter = min(64, deafAfter * 2)
                    out.append(.event(.notice("Not hearing words. Restarting speech recognition.")))
                    out.append(.event(.deviceChanged))
                }
            }
            // A reading of the voice on everything heard of the utterance so far.
            func reading(_ u: inout UtteranceAudio, final: Bool) -> Pending {
                u.readAtVoiced = u.voicedSamples
                readingSerial += 1
                return .speaker(u.samples, voiced: u.voicedSamples, final: final, serial: readingSerial)
            }
            if var u = utterance {
                for piece in u.takePieces(final: false, voiced: vad.isSpeaking) { out.append(.event(piece)) }
                // The voice is read continuously (SECOND_RUN_PLAN 3.E): first with a second of
                // voice, then with every further half second, always on all the audio so far.
                if u.voicedSamples >= Self.firstReadingSamples,
                   u.readAtVoiced == 0 || u.voicedSamples - u.readAtVoiced >= Self.readingEverySamples {
                    out.append(reading(&u, final: false))
                }
                utterance = u
            }
            if vad.now - lastLevelAt >= 0.1 {
                lastLevelAt = vad.now
                out.append(.event(.level(vad.level)))
            }
            // The pause's guess waits for the recogniser to catch up (VISIBLE_MULTITASK_PLAN 8).
            // The voice is read once more just before it, so the pause is decided on the newest reading.
            if let text = segmenter.pauseWords(now: vad.now) {
                if var u = utterance, u.voicedSamples > u.readAtVoiced {
                    out.append(reading(&u, final: false))
                    utterance = u
                }
                out.append(.event(.voiceEnded(text)))
            }
            if var finished = segmenter.tick(now: vad.now) {
                if var u = utterance {
                    for piece in u.takePieces(final: true, voiced: vad.isSpeaking) { out.append(.event(piece)) }
                    // A pause inside may have split it: the rest starts the next utterance.
                    let (mine, voiced, rest) = u.split(at: finished.end + 0.1)
                    lastUtterance = mine
                    audioSerial += 1
                    finished.audio = audioSerial
                    finished.results = recogniserTiming
                    keptAudio.append((audioSerial, mine))
                    if keptAudio.count > 3 { keptAudio.removeFirst(keptAudio.count - 3) }
                    readingSerial += 1
                    out.append(.speaker(mine, voiced: voiced, final: true, serial: readingSerial))
                    utterance = segmenter.active ? rest : nil
                } else {
                    readingSerial += 1
                    out.append(.speaker([], voiced: 0, final: true, serial: readingSerial))
                }
                out.append(.event(.utterance(finished)))
                recogniserTiming = RecogniserTiming()
                lastPartial = ""
            } else if !segmenter.active, utterance != nil {
                // Ended without an utterance (no words): drop the audio.
                utterance = nil
                recogniserTiming = RecogniserTiming()
            }
            return (_onSamples16k, _speakerChecker)
        }
        tap?(samples)
        if voiceStopped { recognizer?.voiceStopped() }
        guard !out.isEmpty else { return }
        // With a speaker checker every event goes through one serial queue, so none overtakes
        // a speaker check still running there.
        guard let checker else {
            for p in out {
                switch p {
                case .event(let e): emit(e)
                case .speaker(_, let voiced, let final, _): emit(.speaker(SpeakerReading(.unknown, voiceSeconds: Double(voiced) / 16000), final: final))
                }
            }
            return
        }
        // The speaker check takes milliseconds per second of speech: never on the audio thread,
        // and not on the worker that drains it. A serial queue keeps the order (the final
        // reading still comes just before its utterance).
        let kind = micKind
        let pending = out
        emitQueue.async { [weak self] in
            for p in pending {
                switch p {
                case .event(let e): self?.emit(e)
                case .speaker(let audio, let voiced, let final, let serial):
                    // A reading that a newer one has replaced while it waited is not worth its time.
                    if !final, let self, self.lock.withLock({ self.readingSerial }) != serial { continue }
                    self?.emit(.speaker(checker.reading(audio, micKind: kind, voiceSeconds: Double(voiced) / 16000, final: final), final: final))
                }
            }
        }
    }

    private let emitQueue = DispatchQueue(label: "dev.fasty.ear.emit", qos: .userInitiated)

    private func recognized(_ r: Recognized) {
        var partial: Partial?
        lock.withLock {
            voicedWithoutWords = 0
            if !r.words.isEmpty { deafAfter = 8 }
            if let start = segmenter.started { recogniserTiming.came(words: !r.words.isEmpty, at: vad.now, since: start) }
            if r.final {
                segmenter.recognized(final: r.words, through: r.through, heardOut: r.heardOut)
            } else {
                segmenter.recognized(volatile: r.words, through: r.through, heardOut: r.heardOut)
            }
            if segmenter.active {
                let p = Self.timedPartial(segmenter, audioTime: vad.now, legacy: usesLegacyRecognizer)
                if p.text != lastPartial, !p.text.isEmpty {
                    lastPartial = p.text
                    partial = p
                }
            }
        }
        if let partial { emit(.partial(partial)) }
    }

    /// The partial for the words the segmenter holds now. The older recogniser marks words final
    /// only when its request ends, so none of the words of speech in progress count as final
    /// there; their ends come from its segment timestamps (W2a).
    static func timedPartial(_ segmenter: UtteranceSegmenter, audioTime: Double, legacy: Bool) -> Partial {
        var p = segmenter.currentPartial(audioTime: audioTime)
        if legacy { p.finalizedWords = 0 }
        return p
    }

    private func emit(_ e: EarEvent) {
        let c = lock.withLock { continuation }
        c?.yield(e)
    }
}

public enum EarError: Error, LocalizedError {
    case noMicrophone
    case recognizerUnavailable
    public var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone input is available."
        case .recognizerUnavailable: "Speech recognition is not available for this language."
        }
    }
}

/// One result of a recogniser, in seconds of the microphone's audio.
struct Recognized: Sendable {
    var words: [TimedWord]
    var final: Bool
    /// How far it has heard.
    var through: Double
    /// The pause it has heard out (`GivenSilence.pauseHeardOut`).
    var heardOut: Double?
}

/// A speech recogniser that reports timed words.
protocol EarRecognizer: AnyObject, Sendable {
    func start(_ onWords: @escaping @Sendable (Recognized) -> Void) async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    /// The voice stopped, after everything fed so far: the words up to here are wanted now.
    func voiceStopped()
    func finish() async
    /// Words the recogniser should prefer: names on screen, app names (FINAL_IMPROVEMENT_LIST 8).
    func setHints(_ words: [String]) async
}

/// "Fasty" first, then the given words without repeats, at most 100 (the recognisers' advice).
func hintList(_ words: [String]) -> [String] {
    var seen = Set<String>()
    var out = ["Fasty", "Hey Fasty"]
    for w in words {
        let t = String(w.unicodeScalars.filter { !(0x200E...0x200F).contains($0.value) && !(0x202A...0x202E).contains($0.value) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, t.count <= 40, seen.insert(t.lowercased()).inserted else { continue }
        out.append(t)
        if out.count >= 100 { break }
    }
    return out
}

/// The last second of 16 kHz audio, for pre-roll.
struct RollingSamples {
    let capacity: Int
    private var buffer: [Float] = []
    /// Index (in samples since start) one past the newest sample.
    private(set) var end = 0
    init(capacity: Int) { self.capacity = capacity }
    var start: Int { end - buffer.count }

    mutating func append(_ x: [Float]) {
        buffer.append(contentsOf: x)
        end += x.count
        if buffer.count > capacity * 2 { buffer.removeFirst(buffer.count - capacity) }
    }

    /// Samples from `index` (clamped to what is kept) to the newest.
    func since(_ index: Int) -> [Float] {
        let i = max(start, min(end, index)) - start
        return Array(buffer[i...])
    }
}

/// One utterance's audio: 16 kHz samples for the speaker check, and 24 kHz PCM16 pieces for the judge.
struct UtteranceAudio {
    var startSample: Int
    var samples: [Float]
    var voicedSamples = 0
    /// How much voice the utterance had at its last voice reading (0: not read yet).
    var readAtVoiced = 0
    private var upsampler = Upsampler16to24()
    private var pending = Data()
    static let pieceBytes = 2400 * 2

    init(startSample: Int, samples: [Float]) {
        self.startSample = startSample
        self.samples = samples
    }

    mutating func append(_ x: [Float]) {
        samples.append(contentsOf: x)
        pending.append(Self.pcm16(upsampler.process(x)))
    }

    /// Whole 100 ms pieces, and with `final` whatever is left.
    mutating func takePieces(final: Bool, voiced: Bool) -> [EarEvent] {
        var out: [EarEvent] = []
        while pending.count >= Self.pieceBytes {
            let piece = Data(pending.prefix(Self.pieceBytes))
            pending = Data(pending.dropFirst(Self.pieceBytes))
            out.append(.voiceAudio(piece, seconds: Double(piece.count / 2) / 24000, voiced: voiced))
        }
        if final, !pending.isEmpty {
            out.append(.voiceAudio(pending, seconds: Double(pending.count / 2) / 24000, voiced: voiced))
            pending = Data()
        }
        return out
    }

    /// The samples up to audio time `t` with how many of them were voice, and an utterance
    /// holding the rest (already sent as pieces), whose voice is read from its own start.
    func split(at t: Double) -> ([Float], voiced: Int, UtteranceAudio) {
        let cut = max(0, min(samples.count, Int(t * 16000) - startSample))
        var rest = UtteranceAudio(startSample: startSample + cut, samples: Array(samples[cut...]))
        rest.voicedSamples = min(voicedSamples, rest.samples.count)
        return (Array(samples[..<cut]), max(0, voicedSamples - rest.voicedSamples), rest)
    }

    static func pcm16(_ x: [Float]) -> Data {
        var d = Data(count: x.count * 2)
        d.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for i in 0..<x.count { p[i] = Int16(max(-1, min(1, x[i])) * 32767).littleEndian }
        }
        return d
    }
}

/// 16 kHz to 24 kHz by linear interpolation, across pieces (3 output samples per 2 input).
struct Upsampler16to24 {
    private var previous: Float = 0
    /// Next output position, in thirds of an input sample, counted from `previous`.
    private var position = 0

    mutating func process(_ x: [Float]) -> [Float] {
        guard !x.isEmpty else { return [] }
        var out: [Float] = []
        out.reserveCapacity(x.count * 3 / 2 + 2)
        let n = x.count
        // Extended input: index 0 is `previous`, index i + 1 is x[i].
        while position / 3 < n {
            let i = position / 3, f = Float(position % 3) / 3
            let a = i == 0 ? previous : x[i - 1]
            let b = x[i]
            out.append(a + (b - a) * f)
            position += 2
        }
        position -= n * 3
        previous = x[n - 1]
        return out
    }
}

/// The microphone's loudness every 20 ms (320 samples at 16 kHz).
struct EnvelopeRing {
    let capacity: Int
    private var values: [Float] = []
    private var sum: Float = 0
    private var count = 0
    init(capacity: Int) { self.capacity = capacity }

    mutating func feed(_ x: [Float]) {
        for v in x {
            sum += v * v
            count += 1
            if count == 320 {
                values.append((sum / 320).squareRoot())
                if values.count > capacity * 2 { values.removeFirst(values.count - capacity) }
                sum = 0
                count = 0
            }
        }
    }

    func last(_ n: Int) -> [Float] { Array(values.suffix(n)) }
}

/// Core Audio reads for the input device, kept here so the Ear does not depend on FastyMac.
enum EarDevices {
    static func defaultInput() -> AudioDeviceID? {
        let id: AudioDeviceID = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
        return id == 0 ? nil : id
    }

    static func micKind(device: AudioDeviceID) -> String {
        micKind(transport: property(device, kAudioDevicePropertyTransportType, UInt32(0)))
    }

    static func micKind(transport: UInt32) -> String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headset"
        case kAudioDeviceTransportTypeUSB: "usb"
        default: "other"
        }
    }

    static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : fallback
    }
}
