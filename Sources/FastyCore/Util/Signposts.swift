import os

/// Signposts for Instruments (plan 13): turns and actions show as intervals in the
/// "Fasty" subsystem's points-of-interest log.
struct Signposts: Sendable {
    private let signposter = OSSignposter(subsystem: "dev.fasty.Fasty", category: .pointsOfInterest)

    func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name, id: signposter.makeSignpostID())
    }

    func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }
}
