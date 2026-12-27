import AVFoundation
import Foundation
import SwiftUI

/// How one spoken line went, for the trace: seconds from when it was asked for.
public struct SpokenLine: Sendable, Equatable {
    public var firstSound: Double?
    /// When the last of its sound had been heard.
    public var lastSound: Double?
    public var over: Double
    /// `played`, `stopped`, or what kept it from being played to its end.
    public var why: String
}

/// Spoken replies (plan 5.7): Fasty's answers and questions read aloud with the system voice,
/// on this Mac. Opt-in through Settings; stops when the user starts talking or presses Stop.
/// Explanations are shown and never spoken (VISUAL_PLAN 3.1).
///
/// The speech is rendered to audio buffers and played through an audio engine so Fasty can
/// measure how loud it is speaking as it plays. `SpeechActivity` turns that into the four
/// speaking sparks (option B, "with the voice").
@MainActor
public final class ReplySpeaker {
    private let synthesizer = AVSpeechSynthesizer()
    private let pipeline = SpeechPipeline()
    /// Drives Fasty's speaking sparks. Observed only by the views that draw them.
    public let activity: SpeechActivity
    private var ticker: Timer?
    private var fallbackSpeaking = false
    private var generation = 0
    private var startedAt = Date.distantPast
    /// A line is over, however it ended.
    public var onLineOver: (SpokenLine) -> Void = { _ in }
    /// The line being spoken, until it is over.
    private var line: SpokenLine?

    public init(activity: SpeechActivity = SpeechActivity()) {
        self.activity = activity
    }

    /// Fasty is speaking.
    public var isSpeaking: Bool { pipeline.isActive || synthesizer.isSpeaking || fallbackSpeaking }

    /// Play through this engine (the listener's, with echo cancellation) so the microphone does
    /// not hear Fasty's own voice (conversation plan 4.10). Nil plays through Fasty's own engine.
    public func useEngine(_ engine: AVAudioEngine?) {
        stop()
        pipeline.use(engine: engine)
    }

    /// Speak `text`, replacing anything still being spoken.
    public func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        stop()
        startedAt = Date()
        line = SpokenLine(over: 0, why: "")
        generation += 1
        let gen = generation
        let u = AVSpeechUtterance(string: t)
        // The user's system voice for their language.
        u.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        pipeline.begin()
        let pipeline = self.pipeline
        synthesizer.write(u) { buffer in
            pipeline.receive(buffer)
        }
        startTicker()
        // If the engine could not start, speak directly and animate the sparks without a level.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, self.generation == gen, self.pipeline.failed, !self.fallbackSpeaking else { return }
            self.fallbackSpeaking = true
            self.synthesizer.speak(u)
        }
    }

    /// Another voice spoke over a reply: play it at half volume (voice plan 4.3). Only the
    /// user's own voice stops it.
    public func duck(_ on: Bool) {
        pipeline.setVolume(on ? 0.5 : 1)
    }

    public func stop() {
        pipeline.setVolume(1)
        generation += 1
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        fallbackSpeaking = false
        pipeline.stop()
        activity.update(level: nil)
        over("stopped")
    }

    private func over(_ why: String) {
        guard var l = line else { return }
        line = nil
        l.over = Date().timeIntervalSince(startedAt)
        l.why = why
        onLineOver(l)
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        let at = Date().timeIntervalSince(startedAt)
        let ended = pipeline.follow()
        if fallbackSpeaking {
            if !synthesizer.isSpeaking { fallbackSpeaking = false }
            activity.update(level: fallbackSpeaking ? SpeechActivity.syntheticLevel() : nil)
        } else {
            let level = pipeline.isActive ? pipeline.currentLevel() : nil
            if let level, level > 0 {
                if line?.firstSound == nil { line?.firstSound = at }
                line?.lastSound = at
            }
            activity.update(level: level)
        }
        // A line whose engine failed is given the moment the direct voice takes to start.
        let failing = pipeline.failed && !fallbackSpeaking && at < 1.4
        if !isSpeaking, !failing { over(ended ?? (pipeline.failed ? "spoken directly" : "played")) }
        if !isSpeaking, !failing, activity.isQuiet {
            ticker?.invalidate()
            ticker = nil
        }
    }
}

/// The speaking sparks' state: four levels, each following the voice a beat apart, with a quick
/// rise and a slower fall. They fade out 0.4 s after the last word.
@MainActor
public final class SpeechActivity: ObservableObject {
    /// Four spark levels, 0…1. All zero when Fasty is quiet.
    @Published public private(set) var sparks: [Double] = [0, 0, 0, 0]
    @Published public private(set) var speaking = false
    private var smoothed = 0.0
    private var history: [Double] = Array(repeating: 0, count: 8)
    private var quietSince: Date?
    /// Each spark's delay in ticks (≈33 ms), and how far it reaches, so they ripple.
    private static let delays = [0, 4, 2, 6]
    private static let gains = [1.0, 0.85, 0.95, 0.8]

    public init() {}

    var isQuiet: Bool { !speaking && sparks.allSatisfy { $0 < 0.01 } }

    /// `level`: the voice's loudness now (0…1), or nil when Fasty is not speaking.
    public func update(level: Double?) {
        if let level {
            speaking = true
            quietSince = nil
            let target = min(1, max(0, level))
            smoothed += (target - smoothed) * (target > smoothed ? 0.55 : 0.18)
        } else {
            if quietSince == nil, speaking { quietSince = Date() }
            speaking = false
            // Fade over 0.4 s after the last word.
            smoothed *= 0.75
            if smoothed < 0.01 { smoothed = 0 }
        }
        history.insert(smoothed, at: 0)
        history.removeLast()
        let next = (0..<4).map { i in history[Self.delays[i]] * Self.gains[i] }
        if next != sparks { sparks = next }
    }

    /// For tests and previews: set the sparks directly.
    public func show(_ levels: [Double]) {
        sparks = levels
        speaking = levels.contains { $0 > 0 }
    }

    /// A syllable-like level for when the real one is not available.
    static func syntheticLevel() -> Double {
        let t = Date().timeIntervalSinceReferenceDate
        let syllable = abs(sin(t * 9.5)) * 0.6 + abs(sin(t * 3.1 + 1)) * 0.4
        return 0.35 + 0.6 * syllable
    }
}

/// Plays synthesised speech through an audio engine and records its loudness per 20-ms chunk,
/// so the level can be read in step with what is actually being heard. Thread-safe: buffers
/// arrive on the synthesizer's queue, the level is read on the main thread.
final class SpeechPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var connectedFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    /// Loudness per chunk, indexed from the start of the utterance.
    private var levels: [Double] = []
    private var chunkFrames: AVAudioFramePosition = 441
    private var scheduledFrames: AVAudioFramePosition = 0
    private var finished = false
    private var active = false
    private(set) var failed = false
    private var session = 0
    /// How far the player has come, and since when it has not moved on.
    private var played: AVAudioFramePosition = 0
    private var stoodSince: Date?
    /// The player may stand this long with sound still to play before the line is given up: its
    /// engine was stopped or made anew under it.
    static let standsAtMost: TimeInterval = 1

    /// The engine the player is attached to: an external one, or `engine`.
    private var attachedTo: AVAudioEngine?
    private var external: AVAudioEngine?

    init() {}

    func use(engine e: AVAudioEngine?) {
        lock.withLock { external = e }
    }

    var isActive: Bool { lock.withLock { active } }

    func setVolume(_ v: Float) { player.volume = v }

    func begin() {
        lock.withLock {
            session += 1
            levels = []
            scheduledFrames = 0
            finished = false
            failed = false
            played = 0
            stoodSince = nil
            active = true
        }
    }

    func stop() {
        lock.withLock {
            session += 1
            active = false
            finished = true
        }
        player.stop()
    }

    /// Called by `AVSpeechSynthesizer.write` for each rendered buffer; an empty one ends it.
    func receive(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        let session = lock.withLock { self.session }
        if pcm.frameLength == 0 {
            lock.withLock { if session == self.session { finished = true } }
            return
        }
        guard let floatBuffer = toFloat(pcm) else {
            lock.withLock { failed = true; active = false }
            return
        }
        if !ensureRunning(format: floatBuffer.format) {
            lock.withLock { failed = true; active = false }
            return
        }
        let chunk = max(1, AVAudioFramePosition(floatBuffer.format.sampleRate * 0.02))
        var chunkLevels: [Double] = []
        if let data = floatBuffer.floatChannelData?[0] {
            var start = 0
            let n = Int(floatBuffer.frameLength)
            while start < n {
                let end = min(n, start + Int(chunk))
                var sum: Float = 0
                for i in start..<end { sum += data[i] * data[i] }
                let rms = Double(sqrt(sum / Float(max(1, end - start))))
                // Speech RMS sits around 0.02–0.3; map to 0…1 on a log scale.
                let db = 20 * log10(max(rms, 1e-5))
                chunkLevels.append(min(1, max(0, (db + 46) / 34)))
                start = end
            }
        }
        lock.withLock {
            guard session == self.session else { return }
            chunkFrames = chunk
            levels.append(contentsOf: chunkLevels)
            scheduledFrames += AVAudioFramePosition(floatBuffer.frameLength)
        }
        player.scheduleBuffer(floatBuffer, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    /// The frame being heard now, counted from the line's first; nil: the player has no time.
    private func position() -> AVAudioFramePosition? {
        guard let nodeTime = player.lastRenderTime, let t = player.playerTime(forNodeTime: nodeTime) else { return nil }
        return max(0, t.sampleTime)
    }

    /// Follows what is played. The line is over when the player has come to its last frame: that
    /// is read from the player itself, because a message that "it was played" is lost when the
    /// engine it shares with the microphone is made anew. Returns why it ended, once.
    func follow(now: Date = Date()) -> String? {
        let at = position()
        return lock.withLock {
            guard active else { return nil }
            if let at, at > played {
                played = at
                stoodSince = nil
            } else if stoodSince == nil {
                stoodSince = now
            }
            if finished, played >= scheduledFrames {
                active = false
                return "played"
            }
            // Nothing rendered yet is no standing still.
            if scheduledFrames > 0, let s = stoodSince, now.timeIntervalSince(s) > Self.standsAtMost {
                active = false
                return "the player stood still"
            }
            return nil
        }
    }

    /// The loudness of what is being heard now.
    func currentLevel() -> Double {
        guard let at = position() else { return 0 }
        return lock.withLock {
            let index = Int(at / max(1, chunkFrames))
            guard index < levels.count else { return 0 }
            return levels[index]
        }
    }

    private func ensureRunning(format: AVAudioFormat) -> Bool {
        let target = lock.withLock { external } ?? engine
        let shared = target !== engine
        if attachedTo !== target {
            player.stop()
            if let old = attachedTo { old.detach(player) }
            target.attach(player)
            attachedTo = target
            lock.withLock { connectedFormat = nil }
        }
        let needsConnect = lock.withLock { connectedFormat == nil || connectedFormat != format }
        if needsConnect {
            // The shared engine is running the microphone: connect without stopping it.
            if !shared, target.isRunning { target.stop() }
            target.connect(player, to: target.mainMixerNode, format: format)
            lock.withLock { connectedFormat = format }
        }
        if !target.isRunning {
            do { try target.start() } catch { return false }
        }
        return true
    }

    /// The player needs float samples; the synthesizer may hand out 16-bit integers.
    private func toFloat(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if pcm.format.commonFormat == .pcmFormatFloat32, !pcm.format.isInterleaved || pcm.format.channelCount == 1 { return pcm }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: pcm.format.sampleRate,
                                         channels: pcm.format.channelCount, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: pcm.frameLength) else { return nil }
        if converter == nil || converter?.inputFormat != pcm.format { converter = AVAudioConverter(from: pcm.format, to: target) }
        guard let converter else { return nil }
        do { try converter.convert(to: out, from: pcm) } catch { return nil }
        return out
    }
}

/// Fasty with its speaking sparks: observes only the speech activity, so the rest of the
/// island does not redraw 30 times a second.
struct SpeakingCharacter: View {
    let mood: FastyMood
    let size: CGFloat
    var echo = true
    @ObservedObject var activity: SpeechActivity
    /// The echo's flash for a reaction (realtime X5).
    var flash: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CharacterView(mood: mood, size: size, echo: echo || activity.speaking, sparks: levels, flash: flash)
    }

    private var levels: [Double] {
        if reduceMotion { return activity.speaking ? [0.8, 0.8, 0.8, 0.8] : [] }
        return activity.sparks.contains { $0 > 0.01 } ? activity.sparks : []
    }
}
