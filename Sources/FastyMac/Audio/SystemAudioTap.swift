import AudioToolbox
import CoreAudio
import FastyPlatform
import Foundation
import os

/// What the tap's IO callback is given: where the samples go and how they are laid out. Fixed
/// for one start of the tap; a new start (another device, another format) makes a new one.
final class TapFeed: @unchecked Sendable {
    let handoff: AudioHandoff
    let channels: Int
    let interleaved: Bool

    init(handoff: AudioHandoff, channels: Int, interleaved: Bool) {
        self.handoff = handoff
        self.channels = channels
        self.interleaved = interleaved
    }

    /// On the system's audio thread (SECOND_RUN_PLAN 3.F): the samples are mixed to mono
    /// straight into the hand-off's ring with their host time, and nothing else happens here.
    func take(_ input: UnsafePointer<AudioBufferList>, _ time: UnsafePointer<AudioTimeStamp>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        if interleaved {
            guard list.count > 0, let data = list[0].mData else {
                _ = handoff.begin(frames: 0)
                return
            }
            let frames = Int(list[0].mDataByteSize) / MemoryLayout<Float>.size / channels
            guard handoff.begin(frames: frames) else { return }
            let p = UnsafePointer(data.assumingMemoryBound(to: Float.self))
            let scale = 1 / Float(channels)
            for c in 0..<channels { handoff.add(p + c, stride: channels, scale: scale) }
        } else {
            var frames = Int.max
            var filled = 0
            for buffer in list where buffer.mData != nil {
                frames = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
                filled += 1
            }
            guard handoff.begin(frames: filled > 0 ? frames : 0) else { return }
            let scale = 1 / Float(filled)
            for buffer in list {
                guard let data = buffer.mData else { continue }
                handoff.add(UnsafePointer(data.assumingMemoryBound(to: Float.self)), stride: 1, scale: scale)
            }
        }
        handoff.commit(hostTime: time.pointee.mHostTime, hostTimeValid: time.pointee.mFlags.contains(.hostTimeValid))
    }
}

/// The IO callback itself: a C function, so no Swift closure is stored or called on the audio thread.
private let tapIOProc: AudioDeviceIOProc = { _, _, input, inputTime, _, _, client in
    guard let client else { return noErr }
    Unmanaged<TapFeed>.fromOpaque(client).takeUnretainedValue().take(input, inputTime)
    return noErr
}

/// The loudness of everything the Mac plays, except Fasty itself, every 20 ms (plan 5.1): the
/// reference that tells your voice from a video or music, through `EnvelopeCorrelation`.
///
/// A Core Audio process tap (macOS 14.2+) on a private aggregate device. Starting it asks for the
/// System Audio Recording permission, so it never starts by itself: only `start()` does. Any
/// failure leaves it stopped, returns false and says why (`lastFailure`, `onEvent`).
///
/// The IO callback only copies samples into an `AudioHandoff` (SECOND_RUN_PLAN 3.F). The
/// hand-off's worker keeps the envelope and gives the samples to `setSampleSink`, which the echo
/// canceller uses (in memory, the last two seconds). When the output device or the tap's format
/// changes, the tap is made again with the new format.
public final class SystemAudioTap: @unchecked Sendable {
    private struct State {
        var values: [Float] = []
        var sum: Double = 0
        var count = 0
    }

    /// What happened to the tap, for the trace: never audio.
    public struct Event: Sendable, Equatable {
        /// "start", "restart" or "stop".
        public var what: String
        public var ok: Bool
        /// Why it started again, or why it failed.
        public var why: String?
        public var sampleRate: Double
        public var channels: Int
    }

    public let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var feed: Unmanaged<TapFeed>?
    private var handoff: AudioHandoff?
    private var lastHandoff: AudioHandoff?
    /// Starting, stopping and the device listeners: never the audio thread.
    private let queue = DispatchQueue(label: "dev.fasty.system-audio-tap", qos: .userInitiated)
    private let lock = NSLock()
    private var _lastFailure: String?
    private var restartPending = false
    private var listening: [(object: AudioObjectID, selector: AudioObjectPropertySelector)] = []
    private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.deviceChanged() }
    /// Mono samples, the host time of the first one, and their rate, for the echo canceller.
    /// Called on the hand-off's worker thread, never on the audio thread.
    public typealias SampleSink = @Sendable ([Float], UInt64, Double) -> Void
    /// The closures are held inside a struct, never as the lock's own value: Swift wraps a bare
    /// closure once more at every access through the lock and keeps the wrapping, so each call
    /// goes deeper, until the thread's stack is full (the crash after a minute of the Mac's sound).
    struct Sinks: Sendable {
        var samples: SampleSink?
        var event: (@Sendable (Event) -> Void)?
    }
    let sinks = OSAllocatedUnfairLock(initialState: Sinks())
    /// One piece of sound to whoever listens (on the worker).
    static func deliver(_ samples: [Float], _ host: UInt64, _ rate: Double, to sinks: OSAllocatedUnfairLock<Sinks>) {
        let sink = sinks.withLock { $0.samples }
        sink?(samples, host, rate)
    }
    public func setSampleSink(_ s: SampleSink?) { sinks.withLock { $0.samples = s } }
    /// Told of every start, restart and failure (for the trace).
    public func setEventSink(_ s: (@Sendable (Event) -> Void)?) { sinks.withLock { $0.event = s } }

    /// `capacity`: how many 20 ms values are kept (default 10 s).
    public init(capacity: Int = 500) { self.capacity = capacity }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { procID != nil } }
    /// Why the last start failed, or nil.
    public var lastFailure: String? { lock.withLock { _lastFailure } }
    /// The audio thread's stack and the hand-off's counts, for the trace (the last start's).
    public var gauge: AudioHandoff.Gauge? { lock.withLock { (handoff ?? lastHandoff)?.gauge } }

    /// Starts the tap. Triggers the System Audio Recording permission prompt the first time.
    @discardableResult
    public func start() -> Bool {
        let event = lock.withLock { () -> Event? in
            guard procID == nil else { return nil }
            return startLocked(what: "start", why: nil)
        }
        guard let event else { return true }
        report(event)
        return event.ok
    }

    private func report(_ e: Event) {
        let s = sinks.withLock { $0.event }
        s?(e)
    }

    private func failed(_ what: String, _ why: String) -> Event {
        _lastFailure = why
        return Event(what: what, ok: false, why: why, sampleRate: 0, channels: 0)
    }

    private func startLocked(what: String, why: String?) -> Event {
        guard #available(macOS 14.2, *) else { return failed(what, "needs macOS 14.2") }
        guard let own = Self.processObject(pid: getpid()) else { return failed(what, "no audio process object") }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [own])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else { return failed(what, "create tap: \(status)") }
        // The format is read on every start: after a device change it is the new device's.
        var format = AudioStreamBasicDescription()
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format)
        guard status == noErr, format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0 else {
            AudioHardwareDestroyProcessTap(tap)
            return failed(what, status == noErr ? "tap format is not 32-bit float" : "tap format: \(status)")
        }
        var subDevices: [[String: Any]] = []
        var main: [String: Any] = [:]
        let output = Self.defaultOutput()
        if let uid = output.flatMap({ MicPicker.string($0, kAudioDevicePropertyDeviceUID) }) {
            subDevices = [[kAudioSubDeviceUIDKey: uid]]
            main = [kAudioAggregateDeviceMainSubDeviceKey: uid]
        }
        var config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Fasty system audio",
            kAudioAggregateDeviceUIDKey: "dev.fasty.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        config.merge(main) { a, _ in a }
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate)
        guard status == noErr, aggregate != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(tap)
            return failed(what, "create aggregate device: \(status)")
        }
        let channels = max(1, Int(format.mChannelsPerFrame))
        let rate = format.mSampleRate
        let handoff = AudioHandoff(sampleRate: rate)
        let feed = Unmanaged.passRetained(TapFeed(handoff: handoff, channels: channels,
                                                  interleaved: format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0))
        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcID(aggregate, tapIOProc, feed.toOpaque(), &proc)
        guard status == noErr, let proc else {
            feed.release()
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            return failed(what, "create IO proc: \(status)")
        }
        // The worker owns everything past the copy: the envelope here, and the sink's work.
        let step = max(1, Int(rate * 0.02))
        let cap = capacity
        let state = self.state
        let sinks = self.sinks
        state.withLock { $0 = State() }
        handoff.start(name: "dev.fasty.system-audio-tap.worker") { piece in
            if let host = piece.hostTime { Self.deliver(piece.samples, host, rate, to: sinks) }
            state.withLock { s in
                for x in piece.samples {
                    s.sum += Double(x * x)
                    s.count += 1
                    if s.count == step {
                        s.values.append(Float((s.sum / Double(step)).squareRoot()))
                        if s.values.count > cap * 2 { s.values.removeFirst(s.values.count - cap) }
                        s.sum = 0
                        s.count = 0
                    }
                }
            }
        }
        status = AudioDeviceStart(aggregate, proc)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(aggregate, proc)
            handoff.stop()
            feed.release()
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            return failed(what, "start device: \(status)")
        }
        tapID = tap
        aggregateID = aggregate
        procID = proc
        self.feed = feed
        self.handoff = handoff
        _lastFailure = nil
        // Another output device, another rate on it, or another tap format: the tap is made again.
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        listen(tap, kAudioTapPropertyFormat)
        if let output { listen(output, kAudioDevicePropertyNominalSampleRate) }
        return Event(what: what, ok: true, why: why, sampleRate: rate, channels: channels)
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectAddPropertyListenerBlock(object, &address, queue, changed) == noErr { listening.append((object, selector)) }
    }

    /// A listener fired (on `queue`). Several fire for one change: one restart for them all.
    private func deviceChanged() {
        let schedule = lock.withLock { () -> Bool in
            guard procID != nil, !restartPending else { return false }
            restartPending = true
            return true
        }
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let event = self.lock.withLock { () -> Event? in
                self.restartPending = false
                guard self.procID != nil else { return nil }
                self.stopLocked()
                return self.startLocked(what: "restart", why: "output device or format changed")
            }
            if let event { self.report(event) }
        }
    }

    public func stop() {
        let was = lock.withLock { () -> Bool in
            let running = procID != nil
            stopLocked()
            return running
        }
        if was { report(Event(what: "stop", ok: true, why: nil, sampleRate: 0, channels: 0)) }
    }

    private func stopLocked() {
        for l in listening {
            var address = AudioObjectPropertyAddress(mSelector: l.selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(l.object, &address, queue, changed)
        }
        listening = []
        if let proc = procID {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
        }
        // After the IO proc is gone: its worker, then what the callback was given.
        handoff?.stop()
        if let h = handoff { lastHandoff = h }
        handoff = nil
        feed?.release()
        feed = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        state.withLock { $0 = State() }
    }

    /// The newest `count` loudness values (20 ms each), oldest first.
    public func envelope(last count: Int) -> [Float] {
        state.withLock { Array($0.values.suffix(count)) }
    }

    static func defaultOutput() -> AudioDeviceID? {
        let id: AudioDeviceID = AudioActivity.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
        return id == 0 ? nil : id
    }

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var qualifier = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &qualifier,
                                                &size, &object)
        // A process that has not touched audio yet may have no object: then nothing to exclude.
        guard status == noErr else { return nil }
        return object
    }
}
