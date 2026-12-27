import Foundation
import Testing
@testable import FastyEar

@Suite("Echo reference: the Mac's sound lined up by host time")
struct EchoReferenceTests {
    static func host(_ seconds: Double) -> UInt64 { UInt64(1_000_000_000 + Int64(seconds * EchoReference.ticksPerSecond)) }

    @Test func samplesComeBackAtTheirHostTime() {
        let r = EchoReference()
        let x = (0..<1600).map { Float($0) / 1600 }
        r.append(Array(x[0..<800]), hostTime: Self.host(0), sampleRate: 16000)
        r.append(Array(x[800..<1600]), hostTime: Self.host(0.05), sampleRate: 16000)
        let got = r.samples(hostTime: Self.host(0.025), count: 400)
        #expect(zip(got, x[400..<800]).allSatisfy { abs($0 - $1) < 1e-6 })
        // Before the first sample and after the last: silence.
        #expect(r.samples(hostTime: Self.host(-0.01), count: 160).allSatisfy { $0 == 0 })
        #expect(r.samples(hostTime: Self.host(0.2), count: 160).allSatisfy { $0 == 0 })
    }

    @Test func aGapLeavesSilenceAndTheTimelineHolds() {
        let r = EchoReference()
        let one = [Float](repeating: 0.5, count: 320)
        r.append(one, hostTime: Self.host(0), sampleRate: 16000)
        // 100 ms later than it should be: the 80 ms between are silent.
        r.append(one, hostTime: Self.host(0.1), sampleRate: 16000)
        #expect(r.samples(hostTime: Self.host(0.05), count: 160).allSatisfy { $0 == 0 })
        #expect(r.samples(hostTime: Self.host(0.105), count: 160).allSatisfy { $0 == 0.5 })
        #expect(r.soundWithin(1, of: Self.host(0.5)))
        #expect(!r.soundWithin(1, of: Self.host(2)))
    }

    @Test func theTapAt48kThroughTheResamplerIsCancelled() {
        // The Mac plays s (made at 16 kHz, played at 48 kHz); the microphone hears its echo.
        let s = Room.speechLike(seconds: 8, seed: 21)
        var s48 = [Float](repeating: 0, count: s.count * 3)
        for i in 0..<s.count {
            let a = s[i], b = i + 1 < s.count ? s[i + 1] : 0
            for j in 0..<3 { s48[i * 3 + j] = a + (b - a) * Float(j) / 3 }
        }
        let mic = Room.echo(s, delay: 900)
        let r = EchoReference()
        // The tap delivers 10 ms pieces, a little ahead of the microphone, as they play.
        var t = 0
        func tapUntil(_ seconds: Double) {
            while t < s48.count, Double(t) / 48000 < seconds {
                let end = min(s48.count, t + 480)
                r.append(Array(s48[t..<end]), hostTime: Self.host(Double(t) / 48000), sampleRate: 48000)
                t = end
            }
        }
        let c = EchoCanceller()
        var cursor = EchoReferenceCursor()
        var out: [Float] = []
        var i = 0
        while i < mic.count {
            let j = min(mic.count, i + 341)   // the microphone's own buffer size, unrelated to 160
            tapUntil(Double(j) / 16000 + 0.03)
            // Host times with up to 0.2 ms of jitter, as real buffers have.
            let jitter = Double((i * 7919) % 5 - 2) * 0.0001
            out += c.process(mic: Array(mic[i..<j]), reference: cursor.read(r, hostTime: Self.host(Double(i) / 16000 + jitter), count: j - i))
            i = j
        }
        let lat = EchoCanceller.latency
        let from = 5 * 16000, to = 7 * 16000
        let erle = 10 * log10(Room.energy(mic[from..<to]) / max(Room.energy(out[(from + lat)..<(to + lat)]), 1e-12))
        print("ECHO through the 48 kHz tap removed \(String(format: "%.1f", erle)) dB")
        #expect(erle >= 20)
    }
}
