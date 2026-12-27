import FastyCore
import Foundation
import Testing

/// A stand-in for the Ear: opening takes a while (the recogniser is made first), and stopping
/// finishes whatever stream is current, as `Ear.stop` does.
actor FakeAudioSource {
    private var current: AsyncStream<Int>.Continuation?
    private(set) var opens = 0
    private(set) var closes = 0

    func open() async throws -> AsyncStream<Int> {
        let (stream, cont) = AsyncStream.makeStream(of: Int.self)
        current = cont
        try await Task.sleep(for: .milliseconds(40))
        opens += 1
        return stream
    }

    func close() {
        closes += 1
        current?.finish()
        current = nil
    }

    /// The source stops by itself (a device change, a stop that came from elsewhere).
    func end() {
        current?.finish()
        current = nil
    }

    var isOpen: Bool { current != nil }

    func emit(_ x: Int) { current?.yield(x) }
}

@MainActor
final class LaneProbe {
    var events: [Int] = []
    var ended = 0
    var opened = 0
}

@Suite("Microphone lane", .serialized)
@MainActor
struct MicrophoneLaneTests {
    func start(_ lane: MicrophoneLane<Int>, _ source: FakeAudioSource, _ probe: LaneProbe) {
        lane.start({ try await source.open() }, onOpened: { probe.opened += 1 }, onEvent: { probe.events.append($0) },
                   onFailure: { _ in }, onEnded: { probe.ended += 1 })
    }

    func waitFor(_ condition: () async -> Bool) async {
        for _ in 0..<100 where !(await condition()) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// The stall: a stop and the next start asked back to back (a device change, a setting) ran
    /// in any order, and a stop that ran after the start began finished the new stream. The lane
    /// keeps them in order: the source ends up open and its events flow.
    @Test func aStopAndAStartBackToBackLeaveTheSourceOn() async {
        let source = FakeAudioSource()
        let probe = LaneProbe()
        let lane = MicrophoneLane<Int>(close: { await source.close() })
        start(lane, source, probe)
        await lane.settled()
        for _ in 0..<5 {
            lane.stop()
            start(lane, source, probe)
        }
        await lane.settled()
        #expect(lane.running)
        #expect(await source.isOpen)
        #expect(await source.opens == 6)
        #expect(await source.closes == 5)
        await source.emit(7)
        await waitFor { probe.events == [7] }
        #expect(probe.events == [7])
        #expect(probe.ended == 0)
    }

    @Test func aStartAndAStopBackToBackLeaveItOffAndSayNothing() async {
        let source = FakeAudioSource()
        let probe = LaneProbe()
        let lane = MicrophoneLane<Int>(close: { await source.close() })
        start(lane, source, probe)
        lane.stop()
        await lane.settled()
        #expect(!lane.running)
        #expect(!(await source.isOpen))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(probe.ended == 0)
        #expect(probe.opened == 0)
    }

    /// Its events stop without a stop: reported, so the speech in progress ends and the caller
    /// starts it again.
    @Test func aStreamThatEndsByItselfIsReported() async {
        let source = FakeAudioSource()
        let probe = LaneProbe()
        let lane = MicrophoneLane<Int>(close: { await source.close() })
        start(lane, source, probe)
        await lane.settled()
        await waitFor { probe.opened == 1 }
        await source.end()
        await waitFor { probe.ended == 1 }
        #expect(probe.ended == 1)
        #expect(!lane.running)
        start(lane, source, probe)
        await lane.settled()
        await waitFor { probe.opened == 2 }
        await source.emit(3)
        await waitFor { probe.events == [3] }
        #expect(probe.events == [3])
    }
}
