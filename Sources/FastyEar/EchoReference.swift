@preconcurrency import AVFoundation
import Darwin
import Foundation

/// What the Mac plays, at 16 kHz and stamped with host time, for the echo canceller
/// (LISTENING_REDESIGN 3.1). Fed by the system audio tap's worker; read by the Ear's worker for
/// each microphone piece at that piece's host time. Only the last two seconds are kept, in memory.
///
/// Neither side is an audio callback (SECOND_RUN_PLAN 3.F): the callbacks only copy samples to
/// their hand-offs. The feeder converts the sample rate before it takes the lock, so the lock
/// covers only the copy into the ring and the read out of it. Samples are placed by their host
/// time, so the delay of the hand-off does not move them against the microphone.
public final class EchoReference: @unchecked Sendable {
    static let rate = 16000.0
    private let capacity = 32000
    /// The ring and its clock: the feeder's worker and the reader's worker.
    private let lock = NSLock()
    private var ring: [Float]
    /// Absolute 16 kHz index of the next sample to come; the ring holds the `capacity` before it.
    private var next: Int64 = 0
    /// The oldest index still held.
    private var ringStart: Int64 = 0
    /// Host time of sample `anchorIndex`.
    private var anchorHost: UInt64 = 0
    private var anchorIndex: Int64 = 0
    private var anchored = false
    private var lastSoundHost: UInt64 = 0
    private var asked = 0
    private var late = 0
    /// The feeder's own: the converter, kept across pieces.
    private let feedLock = NSLock()
    private var resampler: AudioResampler?
    private var inputRate = 0.0
    private var failures = 0
    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    public init() {
        ring = [Float](repeating: 0, count: capacity)
    }

    /// Mono samples from the tap, the host time of the first one, and their rate.
    public func append(_ mono: [Float], hostTime: UInt64, sampleRate: Double) {
        guard !mono.isEmpty, sampleRate > 0 else { return }
        let samples = resample(mono, from: sampleRate)
        guard !samples.isEmpty else { return }
        let audible = samples.contains { abs($0) > 1e-4 }
        lock.lock()
        defer { lock.unlock() }
        if audible { lastSoundHost = hostTime }
        // Where these samples belong by the clock. A gap (a dropout, the tap restarting) leaves
        // silence; anything more than 20 ms off starts the timeline again from here.
        if anchored {
            let expected = indexLocked(at: hostTime)
            let off = expected - next
            if off > 320, off < Int64(capacity) {
                pushSilence(Int(off))
            } else if abs(off) > 320 {
                anchored = false
            }
        }
        if !anchored {
            anchorHost = hostTime
            anchorIndex = next
            anchored = true
        }
        for x in samples {
            ring[Int(next % Int64(capacity))] = x
            next += 1
        }
        ringStart = max(ringStart, next - Int64(capacity))
    }

    private func pushSilence(_ count: Int) {
        for _ in 0..<count {
            ring[Int(next % Int64(capacity))] = 0
            next += 1
        }
        ringStart = max(ringStart, next - Int64(capacity))
    }

    private func indexLocked(at hostTime: UInt64) -> Int64 {
        anchorIndex + Int64((Double(Int64(bitPattern: hostTime &- anchorHost)) * Self.rate / Self.ticksPerSecond).rounded())
    }

    /// The reference sample that played at `hostTime`, or nil before any sound arrived.
    public func index(at hostTime: UInt64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return anchored ? indexLocked(at: hostTime) : nil
    }

    /// The reference for the `count` samples starting at `hostTime` (zeros where there is none).
    public func samples(hostTime: UInt64, count: Int) -> [Float] {
        guard let start = index(at: hostTime) else { return [Float](repeating: 0, count: count) }
        return samples(from: start, count: count)
    }

    /// `count` samples from absolute index `start` (zeros where there is none).
    public func samples(from start: Int64, count: Int) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        return samplesLocked(from: start, count: count)
    }

    private func samplesLocked(from start: Int64, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let idx = start + Int64(i)
            if idx >= ringStart, idx < next { out[i] = ring[Int(idx % Int64(capacity))] }
        }
        return out
    }

    /// One read for a microphone piece, in one hold of the lock: `count` samples from the
    /// cursor's place, which follows the clock again when the two drift more than 5 ms apart.
    /// Samples asked for that had not arrived yet are counted (`readStats`).
    func read(cursor: inout Int64?, hostTime: UInt64, count: Int) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        guard anchored else {
            cursor = nil
            return [Float](repeating: 0, count: count)
        }
        let byClock = indexLocked(at: hostTime)
        if cursor == nil || abs(byClock - cursor!) > 80 { cursor = byClock }
        let start = cursor!
        cursor = start + Int64(count)
        asked += count
        late += Int(max(0, min(Int64(count), start + Int64(count) - next)))
        return samplesLocked(from: start, count: count)
    }

    /// How many reference samples the microphone side asked for, and how many of them had not
    /// arrived yet (they read as silence): whether the reference keeps up with the microphone.
    public var readStats: (asked: Int, late: Int, failures: Int) {
        lock.withLock { (asked, late, failures) }
    }

    /// The Mac played something audible within `seconds` of `hostTime`.
    public func soundWithin(_ seconds: Double, of hostTime: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard lastSoundHost > 0 else { return false }
        return Double(Int64(bitPattern: hostTime &- lastSoundHost)) / Self.ticksPerSecond < seconds
    }

    public func reset() {
        feedLock.withLock {
            resampler = nil
            inputRate = 0
        }
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<capacity { ring[i] = 0 }
        ringStart = 0
        next = 0
        anchored = false
        lastSoundHost = 0
        asked = 0
        late = 0
    }

    /// The feeder's converter is kept across pieces; another rate (another output device) makes
    /// a new one.
    private func resample(_ x: [Float], from rate: Double) -> [Float] {
        if rate == Self.rate { return x }
        let (out, failed): ([Float], Bool) = feedLock.withLock {
            if resampler == nil || inputRate != rate {
                inputRate = rate
                resampler = AudioResampler(monoFrom: rate, to: Self.rate)
            }
            guard let r = resampler else { return ([], true) }
            let before = r.failures
            let out = r.convert(x)
            return (out, r.failures != before)
        }
        if failed { lock.withLock { failures += 1 } }
        return out
    }
}

/// Reads the reference alongside a microphone stream: one reference sample per microphone
/// sample, so the canceller sees one unbroken signal. Per-buffer host times jitter by more than a
/// sample; it follows the clock again only when the two drift more than 5 ms apart.
public struct EchoReferenceCursor: Sendable {
    private var next: Int64?
    public init() {}

    public mutating func read(_ r: EchoReference, hostTime: UInt64, count: Int) -> [Float] {
        r.read(cursor: &next, hostTime: hostTime, count: count)
    }

    public mutating func reset() { next = nil }
}
