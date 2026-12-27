import Foundation

/// The microphone's starts and stops, carried out one at a time in the order they were asked,
/// and the one place that knows whether its events still flow (DECISIONS: setup capture, the
/// audio source rule).
///
/// The app asked the Ear to stop and to start from separate tasks that ran in any order: a stop
/// that ran after the next start had begun finished the new start's stream, so no event ever
/// came again while the app still took the microphone for on, and nothing restarted it. Here a
/// stop waits for the start before it, a start waits for the stop before it, and a stream that
/// ends without a stop (the audio source stopped by itself, or anything else ended it) is
/// reported (`onEnded`), so the speech in progress ends and the caller starts it again.
@MainActor
public final class MicrophoneLane<Event: Sendable> {
    private let close: @Sendable () async -> Void
    /// The last start or stop asked: the next one waits for it.
    private var last: Task<Void, Never>?
    /// Reads the current stream.
    private var reader: Task<Void, Never>?
    /// Each start and stop is a new generation: a reader of an older one reports nothing.
    private var generation = 0
    /// A start was asked and neither a stop nor the end of its stream came since.
    public private(set) var running = false

    /// `close`: stops the source (the Ear's `stop`).
    public init(close: @escaping @Sendable () async -> Void) {
        self.close = close
    }

    /// Starts the source with `open` once whatever was asked before is done. Its events go to
    /// `onEvent` in order; `onOpened` once it is open; `onFailure` if it could not open; `onEnded`
    /// if its stream ends without a stop.
    public func start(_ open: @escaping @Sendable () async throws -> AsyncStream<Event>,
                      onOpened: @escaping @MainActor () -> Void = {},
                      onEvent: @escaping @MainActor (Event) async -> Void,
                      onFailure: @escaping @MainActor (any Error) -> Void,
                      onEnded: @escaping @MainActor () -> Void) {
        generation += 1
        let g = generation
        running = true
        let previous = last
        let opened = Task { () -> Result<AsyncStream<Event>, any Error> in
            await previous?.value
            do { return .success(try await open()) } catch { return .failure(error) }
        }
        last = Task { _ = await opened.value }
        reader?.cancel()
        reader = Task { [weak self] in
            switch await opened.value {
            case .failure(let error):
                guard let self, self.generation == g else { return }
                self.running = false
                onFailure(error)
            case .success(let stream):
                guard self?.generation == g else { return }
                onOpened()
                for await e in stream {
                    guard self?.generation == g else { return }
                    await onEvent(e)
                }
                guard let self, self.generation == g else { return }
                self.running = false
                onEnded()
            }
        }
    }

    /// Stops the source once whatever was asked before is done. Events still coming from it are
    /// not delivered, and its end is not reported.
    public func stop() {
        generation += 1
        running = false
        reader?.cancel()
        reader = nil
        let previous = last
        let close = self.close
        last = Task {
            await previous?.value
            await close()
        }
    }

    /// Waits until every start and stop asked so far is done (tests).
    public func settled() async {
        await last?.value
    }
}
