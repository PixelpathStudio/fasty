@preconcurrency import AVFoundation
@testable import FastyEar
import Foundation
import Testing

/// The one converter (SECOND_RUN_PLAN 3.F): a stream that joins successive buffers with nothing
/// lost, repeated or clicked.
@Suite("The shared audio resampler")
struct AudioResamplerTests {
    static func sine(_ count: Int, rate: Double, hz: Double = 440, amplitude: Float = 0.5) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * Double.pi * hz * Double($0) / rate)) }
    }

    @Test("48 kHz in small pieces comes out as one clean 16 kHz signal of the right length")
    func successivePiecesJoin() throws {
        let r = try #require(AudioResampler(monoFrom: 48000, to: 16000))
        let input = Self.sine(48000 * 2, rate: 48000)
        var out: [Float] = []
        var i = 0
        // Piece sizes as real callbacks have them: not multiples of the ratio.
        let sizes = [480, 512, 471, 1024, 333]
        var k = 0
        while i < input.count {
            let j = min(input.count, i + sizes[k % sizes.count])
            out += r.convert(Array(input[i..<j]))
            i = j
            k += 1
        }
        out += r.convert([], last: true)
        #expect(r.failures == 0)
        // Nothing lost and nothing repeated: a third of the samples, give or take the filter's edge.
        #expect(abs(out.count - input.count / 3) <= 64)
        // No click at any join: a 440 Hz sine at 16 kHz never steps by more than its slope allows.
        let steps = zip(out, out.dropFirst()).map { abs($0 - $1) }
        let allowed = Float(2 * Double.pi * 440 / 16000) * 0.5 * 1.25
        #expect((steps.max() ?? 1) <= allowed)
        // The level is kept (the middle second, away from the filter's edges).
        let middle = out[8000..<24000]
        let rms = (middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count)).squareRoot()
        #expect(abs(rms - 0.5 / Float(2).squareRoot()) < 0.02)
    }

    @Test("The same pieces in one go or in many give the same amount of audio")
    func piecesAndWholeAgree() throws {
        let input = Self.sine(44100, rate: 44100)
        let whole = try #require(AudioResampler(monoFrom: 44100, to: 16000))
        let once = whole.convert(input) + whole.convert([], last: true)
        let pieces = try #require(AudioResampler(monoFrom: 44100, to: 16000))
        var many: [Float] = []
        for start in stride(from: 0, to: input.count, by: 441) { many += pieces.convert(Array(input[start..<min(input.count, start + 441)])) }
        many += pieces.convert([], last: true)
        #expect(abs(once.count - many.count) <= 2)
        #expect(abs(once.count - 16000) <= 64)
    }

    @Test("The same format passes through untouched")
    func sameFormatPassesThrough() throws {
        let r = try #require(AudioResampler(monoFrom: 16000, to: 16000))
        let x = Self.sine(1234, rate: 16000)
        #expect(r.convert(x) == x)
        #expect(r.convert([]).isEmpty)
    }

    @Test("A change of sample format keeps every frame (the recogniser's 16-bit input)")
    func floatToInt16KeepsEveryFrame() throws {
        let from = try #require(AudioResampler.monoFormat(16000))
        let to = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let r = try #require(AudioResampler(from: from, to: to))
        var frames = 0
        for _ in 0..<10 {
            let piece = try #require(AudioResampler.buffer(Self.sine(1600, rate: 16000), format: from))
            frames += Int(r.convert(piece)?.frameLength ?? 0)
        }
        #expect(frames == 16000)
        #expect(r.failures == 0)
    }

    @Test("A buffer of nothing gives nothing and is not a failure")
    func emptyIsNotAFailure() throws {
        let r = try #require(AudioResampler(monoFrom: 48000, to: 16000))
        #expect(r.convert([]).isEmpty)
        #expect(r.failures == 0)
        #expect(AudioResampler.buffer([], format: r.inputFormat) == nil)
    }
}

@Suite("Echo reference: what the microphone side asks for is counted")
struct EchoReferenceReadTests {
    @Test("Reads behind the newest sample are on time; reads past it are counted as late and read as silence")
    func lateReadsAreCounted() {
        let r = EchoReference()
        let host = EchoReferenceTests.host
        r.append([Float](repeating: 0.5, count: 1600), hostTime: host(0), sampleRate: 16000)
        var cursor = EchoReferenceCursor()
        #expect(cursor.read(r, hostTime: host(0.01), count: 160).allSatisfy { $0 == 0.5 })
        #expect(r.readStats.asked == 160 && r.readStats.late == 0)
        // 100 ms of reference is there; a read at 95 ms for 10 ms runs 5 ms past it.
        let over = cursor.read(r, hostTime: host(0.095), count: 160)
        #expect(over.prefix(80).allSatisfy { $0 == 0.5 } && over.suffix(80).allSatisfy { $0 == 0 })
        #expect(r.readStats.asked == 320 && r.readStats.late == 80)
        r.reset()
        #expect(r.readStats.asked == 0 && r.readStats.late == 0)
    }

    @Test("More than two seconds: only the newest are kept, at their own times")
    func theRingKeepsTheNewest() {
        let r = EchoReference()
        let host = EchoReferenceTests.host
        for i in 0..<300 {
            r.append([Float](repeating: Float(i), count: 160), hostTime: host(Double(i) * 0.01), sampleRate: 16000)
        }
        #expect(r.samples(hostTime: host(2.95), count: 160).allSatisfy { $0 == 295 })
        #expect(r.samples(hostTime: host(1.5), count: 160).allSatisfy { $0 == 150 })
        // Older than two seconds before the newest: gone.
        #expect(r.samples(hostTime: host(0.5), count: 160).allSatisfy { $0 == 0 })
    }
}
