import FastyCore
@testable import FastyOpenAI
import Foundation
import Synchronization
import Testing

/// Realtime plan W4: the actor's first-event hedge (`FirstEventHedge`) and the rule that only one
/// request of a turn is ever the turn (`TurnClaim`).
@Suite("First-event hedge (W4)")
struct FirstEventHedgeTests {
    @Test("The wait is 1.25 × the recent p99, never under 3 s (the floor until 30 turns) nor over 8 s")
    func delay() {
        #expect(FirstEventHedge.delay(after: []) == .seconds(3))
        #expect(FirstEventHedge.delay(after: Array(repeating: 6.0, count: 29)) == .seconds(3), "too few turns measured")
        #expect(FirstEventHedge.delay(after: Array(repeating: 1.0, count: 100)) == .seconds(3))
        #expect(FirstEventHedge.delay(after: Array(repeating: 1.0, count: 98) + [4.0, 4.0]) == .seconds(5))
        #expect(FirstEventHedge.delay(after: Array(repeating: 20.0, count: 50)) == .seconds(8))
    }

    @Test("Only the screen task's actor turns are hedged, never the listening path")
    func applies() {
        #expect(FirstEventHedge.applies(lane: .act, options: TurnOptions(caller: .screen)))
        #expect(!FirstEventHedge.applies(lane: .act, options: TurnOptions(caller: .voice)))
        #expect(!FirstEventHedge.applies(lane: .plan, options: TurnOptions(caller: .screen)))
    }

    @Test("The first request to show output is the turn; the other is cancelled and can neither show nor end it")
    func firstToShowWins() {
        let claim = TurnClaim()
        let cancelled = Mutex<[Int]>([])
        claim.started(0) { cancelled.withLock { $0.append(0) } }
        claim.started(1) { cancelled.withLock { $0.append(1) } }
        #expect(claim.isOpen)
        #expect(claim.claim(1))
        #expect(cancelled.withLock { $0 } == [0])
        #expect(!claim.isOpen, "no further hedge")
        #expect(!claim.claim(0))
        #expect(!claim.mayEnd(0))
        #expect(claim.mayEnd(1))
        #expect(!claim.mayEnd(1), "ends once")
    }

    @Test("A request that fails before any shows output leaves the turn to the other; the last one ends it")
    func aFailureLeavesTheOther() {
        let claim = TurnClaim()
        claim.started(0) {}
        claim.started(1) {}
        #expect(!claim.mayEnd(0), "the hedge is still going")
        #expect(claim.isOpen)
        #expect(claim.mayEnd(1))
        #expect(!claim.isOpen)
    }

    @Test("A turn alone ends with its one request, and a cancel lets every request go")
    func aloneAndCancelled() {
        let one = TurnClaim()
        one.started(0) {}
        #expect(one.mayEnd(0))
        #expect(!one.isOpen, "a hedge never starts after the turn ended")

        let claim = TurnClaim()
        let cancelled = Mutex(0)
        claim.started(0) { cancelled.withLock { $0 += 1 } }
        claim.started(1) { cancelled.withLock { $0 += 1 } }
        claim.cancelAll()
        #expect(cancelled.withLock { $0 } == 2)
        #expect(!claim.claim(0))
    }

    @Test("Only the claimant's events reach the stream; a notice needs no claim")
    func sinkShowsOnlyTheTurn() async throws {
        let (stream, cont) = AsyncThrowingStream.makeStream(of: ModelEvent.self)
        let claim = TurnClaim()
        claim.started(0) {}
        claim.started(1) {}
        let first = TurnSink(cont, claim, 0)
        let hedge = TurnSink(cont, claim, 1)
        first.yield(.notice("dropped a parameter"))
        #expect(claim.isOpen)
        #expect(hedge.yield(.textDelta("a")))
        #expect(!first.yield(.textDelta("b")))
        #expect(!first.claimed())
        first.finish(throwing: ModelLinkError.cancelled)
        hedge.finish()
        var seen: [String] = []
        for try await e in stream {
            switch e {
            case .notice(let n): seen.append("notice:" + n)
            case .textDelta(let t): seen.append(t)
            default: break
            }
        }
        #expect(seen == ["notice:dropped a parameter", "a"])
    }
}
