import Foundation

/// Monotonic time used everywhere in Fasty. Captured at the source and carried with data.
public typealias MonoInstant = ContinuousClock.Instant

public let fastyClock = ContinuousClock()

/// Identifies one observation sent to the model. Rendered as `o412`.
public struct ObservationID: Hashable, Sendable, Codable, CustomStringConvertible, Comparable {
    public let raw: Int
    public init(_ raw: Int) { self.raw = raw }
    public var description: String { "o\(raw)" }
    public static func < (a: Self, b: Self) -> Bool { a.raw < b.raw }

    public init?(token: String) {
        guard token.hasPrefix("o"), let n = Int(token.dropFirst()) else { return nil }
        raw = n
    }
}

/// Identifies one accessibility element within a context epoch. Rendered as `e17`.
public struct ElementID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: Int
    public init(_ raw: Int) { self.raw = raw }
    public var description: String { "e\(raw)" }

    public init?(token: String) {
        guard token.hasPrefix("e"), let n = Int(token.dropFirst()), n >= 0 else { return nil }
        raw = n
    }
}

/// Batch sequence number plus position in the batch.
public struct CommandID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let batch: Int
    public let index: Int
    public init(batch: Int, index: Int) { self.batch = batch; self.index = index }
    public var description: String { "b\(batch).\(index)" }
}

/// Seconds between two instants, as a Double.
public func seconds(from a: MonoInstant, to b: MonoInstant) -> Double {
    let d = a.duration(to: b)
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

public func milliseconds(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}
