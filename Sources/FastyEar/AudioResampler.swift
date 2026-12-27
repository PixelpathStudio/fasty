@preconcurrency import AVFoundation
import Foundation

/// The one converter between audio formats and sample rates (SECOND_RUN_PLAN 3.F): the
/// microphone to 16 kHz, what the Mac plays to 16 kHz, 16 kHz to the recogniser's own format, and
/// whole files for tests and the bench.
///
/// It is a stream: the converter and its filter state are kept from one buffer to the next, so
/// successive buffers join without a click, a gap or a repeat. Each call gives the converter its
/// buffer once, then says "no more for now", and takes everything the converter has ready, in
/// as many passes as that needs. `last` ends the stream and takes what the filter still held.
///
/// One owner at a time: it is used from one worker, never from an audio callback.
public final class AudioResampler {
    public let inputFormat: AVAudioFormat
    public let outputFormat: AVAudioFormat
    /// Nil when the two formats are the same: buffers pass through untouched.
    private let converter: AVAudioConverter?
    /// Conversions that failed since it was made (for the trace; never silent).
    public private(set) var failures = 0

    public init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        inputFormat = input
        outputFormat = output
        if input == output {
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: input, to: output) else { return nil }
            converter = c
        }
    }

    /// Mono 32-bit float at one rate to mono 32-bit float at another.
    public convenience init?(monoFrom rate: Double, to outputRate: Double) {
        guard let a = Self.monoFormat(rate), let b = Self.monoFormat(outputRate) else { return nil }
        self.init(from: a, to: b)
    }

    public static func monoFormat(_ rate: Double) -> AVAudioFormat? {
        rate > 0 ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) : nil
    }

    /// Mono float samples as a buffer of `format` (which must be mono float).
    public static func buffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let ch = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: samples.count) }
        return b
    }

    /// The next buffer of the stream, converted. Nil when nothing came out (an empty buffer, or
    /// a failure, which is counted).
    public func convert(_ buffer: AVAudioPCMBuffer, last: Bool = false) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer.frameLength > 0 ? buffer : nil }
        guard buffer.frameLength > 0 || last else { return nil }
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 256
        let given = Given(buffer.frameLength == 0)
        var parts: [AVAudioPCMBuffer] = []
        while true {
            guard let part = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                failures += 1
                return nil
            }
            var error: NSError?
            let status = converter.convert(to: part, error: &error) { _, inputStatus in
                if given.done {
                    // Given already: more will come with the next call, unless this is the end.
                    inputStatus.pointee = last ? .endOfStream : .noDataNow
                    return nil
                }
                given.done = true
                inputStatus.pointee = .haveData
                return buffer
            }
            if status == .error || error != nil {
                failures += 1
                converter.reset()
                return nil
            }
            if part.frameLength > 0 { parts.append(part) }
            // A full buffer: the converter may hold more of what it was given.
            guard status == .haveData, part.frameLength == capacity else { break }
        }
        if last { converter.reset() }
        return Self.joined(parts, format: outputFormat)
    }

    /// The next mono float samples of the stream, converted (both formats mono float).
    public func convert(_ samples: [Float], last: Bool = false) -> [Float] {
        if converter == nil { return samples }
        let input: AVAudioPCMBuffer?
        if samples.isEmpty {
            input = last ? AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 1) : nil
        } else {
            input = Self.buffer(samples, format: inputFormat)
        }
        guard let input, let out = convert(input, last: last), let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    /// Whether the converter has been handed this call's buffer (it asks more than once).
    private final class Given: @unchecked Sendable {
        var done: Bool
        init(_ done: Bool) { self.done = done }
    }

    private static func joined(_ parts: [AVAudioPCMBuffer], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard parts.count > 1 else { return parts.first }
        let frames = parts.reduce(0) { $0 + Int($1.frameLength) }
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let target = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        var at = 0
        for p in parts {
            let source = UnsafeMutableAudioBufferListPointer(p.mutableAudioBufferList)
            let bytes = Int(p.frameLength) * bytesPerFrame
            for i in 0..<min(source.count, target.count) {
                guard let s = source[i].mData, let t = target[i].mData else { continue }
                (t + at).copyMemory(from: s, byteCount: bytes)
            }
            at += bytes
        }
        out.frameLength = AVAudioFrameCount(frames)
        return out
    }

    /// A whole audio file as mono float samples at `rate` (tests, the bench and spikes).
    public static func samples(ofFile url: URL, rate: Double = 16000) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let to = monoFormat(rate), let resampler = AudioResampler(from: file.processingFormat, to: to),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(max(1, file.length))) else { return [] }
        try file.read(into: input)
        guard let out = resampler.convert(input, last: true), let ch = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }
}
