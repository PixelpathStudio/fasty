import Foundation
import Synchronization

/// Fan-out of values to any number of `AsyncStream` subscribers. Safe to call from any thread,
/// including system callbacks; `yield` never blocks.
public final class Broadcaster<Value: Sendable>: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])
    private let bufferSize: Int

    public init(bufferSize: Int = 256) {
        self.bufferSize = bufferSize
    }

    public func stream() -> AsyncStream<Value> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(bufferSize))
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    public func yield(_ value: Value) {
        let all = continuations.withLock { Array($0.values) }
        for c in all { c.yield(value) }
    }

    public func finish() {
        let all = continuations.withLock { dict -> [AsyncStream<Value>.Continuation] in
            let values = Array(dict.values)
            dict.removeAll()
            return values
        }
        for c in all { c.finish() }
    }
}
