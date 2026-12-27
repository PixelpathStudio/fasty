@preconcurrency import Darwin
import Foundation
import Synchronization

/// How audio leaves an audio callback (SECOND_RUN_PLAN 3.F).
///
/// The rule: an audio callback copies its samples and their host time into this ring and returns.
/// No locks, no allocation, no Objective-C, no converters, no stored Swift closure is invoked on
/// the callback's thread. A worker thread owned by the hand-off drains the ring and gives each
/// piece to the handler, which owns everything else (sample-rate conversion, the envelope, the
/// echo reference, voice detection).
///
/// One producer (the callback's thread) and one consumer (the worker). All memory is allocated
/// when the hand-off is made. When the worker falls behind and the ring is full, the callback
/// drops the piece and counts it; nothing blocks.
///
/// It also measures the callback thread's stack (`gauge`): the thread's stack size and the
/// deepest use seen at the callback, so a trace can name a stack that runs out.
public final class AudioHandoff: @unchecked Sendable {
    /// One callback's samples, mixed to mono, as the worker hands them on.
    public struct Piece: Sendable {
        public var samples: [Float]
        /// The host time of the first sample, when the callback had a valid one.
        public var hostTime: UInt64?
    }

    /// What the callback's thread looked like (never audio).
    public struct Gauge: Sendable, Equatable {
        /// The callback thread's whole stack, in bytes (0 before the first callback).
        public var stackSize: Int
        /// The deepest stack use seen on entry to the callback, in bytes.
        public var deepestStack: Int
        public var callbacks: UInt64
        /// Pieces dropped because the ring was full (the worker fell behind).
        public var dropped: UInt64
        /// How many different threads have called (1 unless the system moved the callback).
        public var threads: Int

        public init(stackSize: Int = 0, deepestStack: Int = 0, callbacks: UInt64 = 0, dropped: UInt64 = 0, threads: Int = 0) {
            self.stackSize = stackSize
            self.deepestStack = deepestStack
            self.callbacks = callbacks
            self.dropped = dropped
            self.threads = threads
        }
    }

    private struct Record {
        var start: UInt64
        var count: Int
        var hostTime: UInt64
        var hostValid: Bool
    }

    public let sampleRate: Double
    private let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>
    private let recordCapacity: Int
    private let recordMask: Int
    private let records: UnsafeMutablePointer<Record>
    private var wake = semaphore_t()

    // Shared between the two threads.
    private let published = Atomic<UInt64>(0)
    private let consumed = Atomic<UInt64>(0)
    private let freed = Atomic<UInt64>(0)
    private let stopping = Atomic<Bool>(false)
    private let gaugeStackSize = Atomic<Int>(0)
    private let gaugeDeepest = Atomic<Int>(0)
    private let gaugeCallbacks = Atomic<UInt64>(0)
    private let gaugeDropped = Atomic<UInt64>(0)
    private let gaugeThreads = Atomic<Int>(0)

    // The callback's thread only.
    private var head: UInt64 = 0
    private var pendingFrames = 0
    private var pendingAdds = 0
    private var producerThread: pthread_t?
    private var stackTop: UInt = 0
    private var deepest: UInt = 0

    // The owner's thread only (start, stop).
    private var worker: Thread?
    private let ended = DispatchSemaphore(value: 0)

    /// `seconds`: how much audio the ring holds before pieces are dropped.
    public init(sampleRate: Double, seconds: Double = 2, pieces: Int = 256) {
        self.sampleRate = sampleRate
        var c = 1024
        while Double(c) < max(1, sampleRate) * seconds { c <<= 1 }
        capacity = c
        mask = c - 1
        storage = .allocate(capacity: c)
        storage.initialize(repeating: 0, count: c)
        var r = 16
        while r < pieces { r <<= 1 }
        recordCapacity = r
        recordMask = r - 1
        records = .allocate(capacity: r)
        records.initialize(repeating: Record(start: 0, count: 0, hostTime: 0, hostValid: false), count: r)
        semaphore_create(mach_task_self_, &wake, SYNC_POLICY_FIFO, 0)
    }

    deinit {
        storage.deallocate()
        records.deallocate()
        semaphore_destroy(mach_task_self_, wake)
    }

    // MARK: The callback's side

    /// Start of a callback: measures the thread's stack and reserves room for `frames` mono
    /// samples. False: nothing to take, or the ring is full (the piece is dropped and counted).
    public func begin(frames: Int) -> Bool {
        var marker: UInt8 = 0
        withUnsafeMutablePointer(to: &marker) { p in
            let here = UInt(bitPattern: p)
            let thread = pthread_self()
            if producerThread != thread {
                producerThread = thread
                stackTop = UInt(bitPattern: pthread_get_stackaddr_np(thread))
                gaugeStackSize.store(pthread_get_stacksize_np(thread), ordering: .relaxed)
                gaugeThreads.wrappingAdd(1, ordering: .relaxed)
                deepest = 0
            }
            let used = stackTop > here ? stackTop - here : 0
            if used > deepest {
                deepest = used
                // The largest over every thread seen.
                if Int(used) > gaugeDeepest.load(ordering: .relaxed) { gaugeDeepest.store(Int(used), ordering: .relaxed) }
            }
        }
        gaugeCallbacks.wrappingAdd(1, ordering: .relaxed)
        pendingFrames = 0
        pendingAdds = 0
        guard frames > 0 else { return false }
        let used = Int(head &- freed.load(ordering: .acquiring))
        let waiting = Int(published.load(ordering: .relaxed) &- consumed.load(ordering: .acquiring))
        guard frames <= capacity - used, waiting < recordCapacity else {
            gaugeDropped.wrappingAdd(1, ordering: .relaxed)
            return false
        }
        pendingFrames = frames
        return true
    }

    /// One channel of the callback's audio into the reserved room, scaled: the first channel
    /// sets the samples, later ones add to them (a mix to mono). `stride`: the distance between
    /// this channel's samples (the channel count when interleaved, else 1).
    public func add(_ source: UnsafePointer<Float>, stride: Int, scale: Float) {
        let n = pendingFrames
        guard n > 0 else { return }
        let base = Int(head & UInt64(mask))
        if pendingAdds == 0 {
            for i in 0..<n { storage[(base + i) & mask] = source[i * stride] * scale }
        } else {
            for i in 0..<n { storage[(base + i) & mask] += source[i * stride] * scale }
        }
        pendingAdds += 1
    }

    /// End of a callback: what was added becomes one piece, and the worker is woken.
    public func commit(hostTime: UInt64, hostTimeValid: Bool) {
        let n = pendingFrames
        guard n > 0, pendingAdds > 0 else { return }
        pendingFrames = 0
        let slot = published.load(ordering: .relaxed)
        records[Int(slot & UInt64(recordMask))] = Record(start: head, count: n, hostTime: hostTime, hostValid: hostTimeValid)
        head &+= UInt64(n)
        published.store(slot &+ 1, ordering: .releasing)
        semaphore_signal(wake)
    }

    // MARK: The worker's side

    /// Starts the worker. `handler` gets every piece, in order, on the worker's thread.
    public func start(name: String, _ handler: @escaping @Sendable (Piece) -> Void) {
        guard worker == nil else { return }
        let t = Thread { [self] in
            while !stopping.load(ordering: .acquiring) {
                // The wait also ends by itself, so a wake that was missed delays nothing for long.
                semaphore_timedwait(wake, mach_timespec_t(tv_sec: 0, tv_nsec: 200_000_000))
                drain(handler)
            }
            ended.signal()
        }
        t.name = name
        t.qualityOfService = .userInteractive
        worker = t
        t.start()
    }

    /// Stops the worker and waits for it to leave the handler (not when called from the handler
    /// itself). Pieces still in the ring are dropped.
    public func stop() {
        guard let t = worker else { return }
        worker = nil
        stopping.store(true, ordering: .releasing)
        semaphore_signal(wake)
        if Thread.current !== t { _ = ended.wait(timeout: .now() + 2) }
    }

    private func drain(_ handler: (Piece) -> Void) {
        while !stopping.load(ordering: .acquiring) {
            let next = consumed.load(ordering: .relaxed)
            guard next != published.load(ordering: .acquiring) else { return }
            let r = records[Int(next & UInt64(recordMask))]
            let base = Int(r.start & UInt64(mask))
            let samples = [Float](unsafeUninitializedCapacity: r.count) { out, filled in
                let first = min(r.count, capacity - base)
                out.baseAddress!.initialize(from: storage + base, count: first)
                if first < r.count { (out.baseAddress! + first).initialize(from: storage, count: r.count - first) }
                filled = r.count
            }
            consumed.store(next &+ 1, ordering: .releasing)
            freed.store(r.start &+ UInt64(r.count), ordering: .releasing)
            handler(Piece(samples: samples, hostTime: r.hostValid ? r.hostTime : nil))
        }
    }

    /// For tests: every piece in the ring now, on the caller's thread (no worker running).
    public func drainNow() -> [Piece] {
        var out: [Piece] = []
        drain { out.append($0) }
        return out
    }

    public var gauge: Gauge {
        Gauge(stackSize: gaugeStackSize.load(ordering: .relaxed), deepestStack: gaugeDeepest.load(ordering: .relaxed),
              callbacks: gaugeCallbacks.load(ordering: .relaxed), dropped: gaugeDropped.load(ordering: .relaxed),
              threads: gaugeThreads.load(ordering: .relaxed))
    }
}
