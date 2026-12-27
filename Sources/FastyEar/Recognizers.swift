@preconcurrency import AVFoundation
import CoreMedia
import FastyCore
import Foundation
import Speech

/// Apple's long-form speech API (macOS 26): one session for as long as Fasty listens, with
/// time-ranged volatile and final results. Fasty's name is added to its vocabulary.
final class AnalyzerRecognizer: EarRecognizer, @unchecked Sendable {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    /// Seconds of the microphone's audio it was fed, and the silence it was given besides.
    private var fed = 0.0
    private var given = GivenSilence()
    private var reader: Task<Void, Never>?
    /// Used only by `feed`, which one worker calls.
    private var resampler: AudioResampler?

    private init(transcriber: SpeechTranscriber, analyzer: SpeechAnalyzer, format: AVAudioFormat) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.format = format
    }

    /// Nil when the locale is not supported or its model cannot be installed.
    static func make(locale: Locale) async -> AnalyzerRecognizer? {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let t = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                                  attributeOptions: [.audioTimeRange])
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                try await request.downloadAndInstall()
            }
        } catch {
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [t])
        return AnalyzerRecognizer(transcriber: t, analyzer: analyzer, format: format)
    }

    func start(_ onWords: @escaping @Sendable (Recognized) -> Void) async throws {
        let context = AnalysisContext()
        context.contextualStrings[.general] = ["Fasty", "Hey Fasty"]
        try? await analyzer.setContext(context)
        let (stream, cont) = AsyncStream.makeStream(of: AnalyzerInput.self)
        lock.withLock { input = cont }
        try await analyzer.start(inputSequence: stream)
        let transcriber = self.transcriber
        reader = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let given = self?.silences else { return }
                    var words: [TimedWord] = []
                    for run in result.text.runs {
                        let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                        guard !text.isEmpty else { continue }
                        if let r = run.audioTimeRange {
                            words.append(TimedWord(text, given.real(r.start.seconds), given.real(r.end.seconds)))
                        } else if let last = words.last {
                            words.append(TimedWord(text, last.end, last.end))
                        }
                    }
                    let through = result.range.end.seconds
                    onWords(Recognized(words: words, final: result.isFinal, through: given.real(through), heardOut: given.pauseHeardOut(through)))
                }
            } catch {}
        }
    }

    func setHints(_ words: [String]) async {
        let context = AnalysisContext()
        context.contextualStrings[.general] = hintList(words)
        try? await analyzer.setContext(context)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convert(buffer) else { return }
        lock.withLock {
            fed += Double(converted.frameLength) / format.sampleRate
            _ = input?.yield(AnalyzerInput(buffer: converted))
        }
    }

    private var silences: GivenSilence { lock.withLock { given } }

    func voiceStopped() {
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * GivenSilence.step)) else { return }
        silence.frameLength = silence.frameCapacity
        for b in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) { memset(b.mData, 0, Int(b.mDataByteSize)) }
        lock.withLock {
            given.give(Double(silence.frameLength) / format.sampleRate, at: fed)
            _ = input?.yield(AnalyzerInput(buffer: silence))
        }
    }

    func finish() async {
        let c = lock.withLock { () -> AsyncStream<AnalyzerInput>.Continuation? in
            let c = input
            input = nil
            return c
        }
        c?.finish()
        await analyzer.cancelAndFinishNow()
        reader?.cancel()
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if resampler == nil || resampler?.inputFormat != buffer.format { resampler = AudioResampler(from: buffer.format, to: format) }
        return resampler?.convert(buffer)
    }
}

/// The older recogniser, for languages or Macs without the long-form model. One request runs
/// until about 50 s, then a new one starts at the next pause; word times carry the offset.
final class LegacyRecognizer: EarRecognizer, @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer?
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var offset: Double = 0
    private var fed: Double = 0
    private var startedAt: Double = 0
    private var onWords: (@Sendable (Recognized) -> Void)?
    private var quietSince: Double?
    private var hints = ["Fasty"]

    /// Used from the next request (every pause or 50 s); a running request keeps its list.
    func setHints(_ words: [String]) async { let h = hintList(words); lock.withLock { hints = h } }

    init(locale: Locale) {
        recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func start(_ onWords: @escaping @Sendable (Recognized) -> Void) async throws {
        // Only on this Mac: where macOS could only do it on Apple's servers, Fasty does not listen.
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw EarError.recognizerUnavailable }
        lock.withLock { self.onWords = onWords }
        begin(at: 0)
    }

    private func begin(at t: Double) {
        guard let recognizer else { return }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = true
        r.taskHint = .dictation
        r.addsPunctuation = true
        r.contextualStrings = lock.withLock { hints }
        let offset = t
        let task = recognizer.recognitionTask(with: r) { [weak self] result, _ in
            guard let self, let result else { return }
            let words = result.bestTranscription.segments.map {
                TimedWord($0.substring, offset + $0.timestamp, offset + $0.timestamp + $0.duration)
            }
            let through = words.last?.end ?? offset
            let cb = self.lock.withLock { () -> (@Sendable (Recognized) -> Void)? in
                self.quietSince = through
                return self.onWords
            }
            cb?(Recognized(words: words, final: result.isFinal, through: max(through, self.lock.withLock { self.fed } - 0.3)))
        }
        lock.withLock {
            request = r
            self.task = task
            self.offset = offset
            startedAt = t
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let (r, restart): (SFSpeechAudioBufferRecognitionRequest?, Bool) = lock.withLock {
            fed += Double(buffer.frameLength) / buffer.format.sampleRate
            // Restart before Apple's limit, at a quiet moment (no new words for a second); at 58 s
            // regardless.
            let quiet = fed - (quietSince ?? startedAt) > 1
            let restart = fed - startedAt > 58 || fed - startedAt > 45 && quiet
            return (request, restart)
        }
        r?.append(buffer)
        if restart {
            let old = lock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in
                let o = request
                request = nil
                return o
            }
            old?.endAudio()
            begin(at: lock.withLock { fed })
        }
    }

    /// It gives its words as it hears them, not in steps: there is nothing to complete.
    func voiceStopped() {}

    func finish() async {
        let (r, t) = lock.withLock { (request, task) }
        r?.endAudio()
        t?.cancel()
    }
}
