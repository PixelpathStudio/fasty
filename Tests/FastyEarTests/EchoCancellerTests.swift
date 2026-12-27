import Accelerate
import Foundation
import Testing
@testable import FastyEar

/// Synthetic rooms: speech-like noise (low-passed, in 4 Hz syllables) played by the Mac, heard by
/// the microphone after a delay and a decaying room echo, sometimes with someone talking over it.
enum Room {
    struct Rng { var s: UInt64; mutating func next() -> Float { s = s &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: s >> 11) % 2_000_000) / 1_000_000 - 1 } }

    static func speechLike(seconds: Double, seed: UInt64, rate syllables: Double = 4, level: Float = 0.1) -> [Float] {
        var r = Rng(s: seed)
        var lp: Float = 0
        let n = Int(seconds * 16000)
        // Syllables of irregular length and loudness, with short gaps, as speech has.
        var env = [Float](repeating: 0, count: n)
        var i = 0
        while i < n {
            let len = Int(16000 / syllables * Double(0.5 + abs(r.next())))
            let loud = 0.4 + abs(r.next()) * 0.6
            for j in 0..<len where i + j < n { env[i + j] = loud * Float(sin(Double.pi * Double(j) / Double(len))) }
            i += len + Int(abs(r.next()) * 1600)
        }
        return (0..<n).map { i in
            lp = 0.7 * lp + 0.3 * r.next()
            return lp * env[i] * level * 3
        }
    }

    /// The microphone: the reference after `delay` samples and a decaying echo tail, times `gain`.
    static func echo(_ x: [Float], delay: Int, gain: Float = 0.5, seed: UInt64 = 9) -> [Float] {
        var r = Rng(s: seed)
        let taps = (0..<96).map { i in r.next() * Float(exp(-Double(i) / 18)) }
        let norm = (taps.reduce(0) { $0 + $1 * $1 }).squareRoot()
        let h = taps.map { $0 / norm * gain }
        // y[i] = Σ h[j] · x[i - delay - j], by Accelerate (vDSP_conv correlates, so h reversed).
        let padded = [Float](repeating: 0, count: delay + h.count - 1) + x
        var y = [Float](repeating: 0, count: x.count)
        vDSP_conv(padded, 1, Array(h.reversed()), 1, &y, 1, vDSP_Length(x.count), vDSP_Length(h.count))
        return y
    }

    static func energy(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1 * $1) } }

    /// Runs the canceller in 10 ms pieces, as the microphone delivers them.
    static func run(_ c: EchoCanceller, mic: [Float], ref: [Float]) -> [Float] {
        var out: [Float] = []
        var i = 0
        while i < mic.count {
            let j = min(mic.count, i + 160)
            out += c.process(mic: Array(mic[i..<j]), reference: Array(ref[i..<j]))
            i = j
        }
        // Line the output up with the input.
        return Array(out.dropFirst(EchoCanceller.latency)) + [Float](repeating: 0, count: EchoCanceller.latency)
    }
}

@Suite("Echo canceller: the Mac's own sound is not heard", .serialized)
struct EchoCancellerTests {
    @Test func theMacsSoundAloneIsRemoved() {
        let ref = Room.speechLike(seconds: 8, seed: 1)
        let mic = Room.echo(ref, delay: 720)
        let c = EchoCanceller()
        let out = Room.run(c, mic: mic, ref: ref)
        let from = 5 * 16000, to = 7 * 16000 + 8000
        let erle = 10 * log10(Room.energy(mic[from..<to]) / max(Room.energy(out[from..<to]), 1e-12))
        print("ECHO echo-only removed \(String(format: "%.1f", erle)) dB, stats \(c.stats)")
        #expect(erle >= 20)
        #expect(c.stats.adapted)
    }

    @Test func aLongDelayIsFoundAndRemoved() {
        // 300 ms between the tap and the microphone (output buffers, a slow device).
        let ref = Room.speechLike(seconds: 10, seed: 2)
        let mic = Room.echo(ref, delay: 4800)
        let c = EchoCanceller()
        let out = Room.run(c, mic: mic, ref: ref)
        let delay = c.stats.delayMs ?? -1
        #expect(abs(delay - 300) <= 16, "found \(delay) ms")
        let from = 7 * 16000, to = 9 * 16000
        let erle = 10 * log10(Room.energy(mic[from..<to]) / max(Room.energy(out[from..<to]), 1e-12))
        print("ECHO long delay \(delay) ms removed \(String(format: "%.1f", erle)) dB")
        #expect(erle >= 18)
    }

    @Test func youTalkingOverItAreKeptAndTheFilterHolds() {
        let ref = Room.speechLike(seconds: 9, seed: 3)
        let echo = Room.echo(ref, delay: 640)
        var near = [Float](repeating: 0, count: ref.count)
        let voice = Room.speechLike(seconds: 2, seed: 77, rate: 3, level: 0.08)
        for i in 0..<voice.count { near[5 * 16000 + i] = voice[i] }
        let mic = zip(echo, near).map { $0 + $1 }
        let c = EchoCanceller()
        let out = Room.run(c, mic: mic, ref: ref)
        // While you talk: the output is your voice, not the video.
        let from = 5 * 16000 + 1600, to = 7 * 16000 - 1600
        let kept = Room.energy(out[from..<to]) / Room.energy(near[from..<to])
        let dot = zip(out[from..<to], near[from..<to]).reduce(0.0) { $0 + Double($1.0 * $1.1) }
        let corr = dot / (Room.energy(out[from..<to]) * Room.energy(near[from..<to])).squareRoot()
        print("ECHO double talk: voice kept \(String(format: "%.2f", kept)), correlation \(String(format: "%.3f", corr))")
        #expect(corr >= 0.9)
        #expect(kept >= 0.4 && kept <= 1.6)
        // After: the echo is still removed (the filter didn't learn your voice).
        let a = 7 * 16000 + 4000, b = 9 * 16000 - 600
        let erle = 10 * log10(Room.energy(mic[a..<b]) / max(Room.energy(out[a..<b]), 1e-12))
        print("ECHO after double talk removed \(String(format: "%.1f", erle)) dB")
        #expect(erle >= 15)
    }

    @Test func withTheMacSilentTheMicrophoneIsUntouched() {
        let near = Room.speechLike(seconds: 2, seed: 5)
        let c = EchoCanceller()
        let out = Room.run(c, mic: near, ref: [Float](repeating: 0, count: near.count))
        let err = zip(out.prefix(near.count - EchoCanceller.latency), near).map { abs($0 - $1) }.max() ?? 1
        #expect(err < 1e-4)
    }

    @Test func theDelayEstimatorFindsTheLag() {
        var r = Room.Rng(s: 11)
        let ref = (0..<600).map { _ in Float(abs(r.next())) + 0.01 }
        let lag = 37
        let mic = (0..<500).map { t in ref[t + 100 - lag] * 0.3 }
        #expect(EchoCanceller.bestLag(mic: mic, ref: ref, lags: 100) == lag)
        #expect(EchoCanceller.bestLag(mic: (0..<500).map { _ in Float(abs(r.next())) }, ref: ref, lags: 100) == nil)
    }
}
