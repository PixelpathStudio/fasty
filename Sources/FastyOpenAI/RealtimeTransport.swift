import FastyCore
import Foundation
import Synchronization

/// One Realtime API connection (plan 6.1). The judge opens a fresh transport per session, so a
/// test supplies its own fake server through the factory. Events are JSON both ways.
public protocol RealtimeTransport: Sendable {
    /// Connects. Throws if the handshake fails (bad key, offline).
    func open() async throws
    /// Sends one client event.
    func send(_ event: JSONValue) async throws
    /// Sends one client event already serialised. Used where key order matters (the `decide`
    /// tool's fields, plan 6.2), since `JSONValue` objects do not keep order.
    func sendText(_ text: String) async throws
    /// Server events, in order. Finishes when the connection closes.
    var events: AsyncStream<JSONValue> { get }
    func close()
}

extension RealtimeTransport {
    /// Default for fakes: parse and send as JSON.
    public func sendText(_ text: String) async throws {
        try await send(JSONValue.parse(text))
    }
}

public enum RealtimeTransportError: Error, Sendable, Equatable {
    case closed
    case handshake(String)
    case send(String)
}

/// The Realtime API over `URLSessionWebSocketTask`:
/// `wss://api.openai.com/v1/realtime?model=<model>` with `Authorization: Bearer`. The key is held
/// privately and never logged, traced or printed.
public final class URLSessionRealtimeTransport: RealtimeTransport {
    private struct State {
        var task: URLSessionWebSocketTask?
        var closed = false
    }

    private let request: URLRequest
    private let session: URLSession
    private let state = Mutex(State())
    private let continuation: AsyncStream<JSONValue>.Continuation
    public let events: AsyncStream<JSONValue>

    public init(model: String, key: String, config: OpenAIConfig = OpenAIConfig(), session: URLSession = .shared) {
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("realtime"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        comps.queryItems = [URLQueryItem(name: "model", value: model)]
        request = authorizedRequest(comps.url!, key: key, config: config)
        self.session = session
        (events, continuation) = AsyncStream.makeStream(of: JSONValue.self, bufferingPolicy: .unbounded)
    }

    public func open() async throws {
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        let wasClosed = state.withLock { s -> Bool in
            if s.closed { return true }
            s.task = task
            return false
        }
        if wasClosed { throw RealtimeTransportError.closed }
        task.resume()
        // The server sends `session.created` as soon as the connection is up, so the first
        // message is the proof that it opened (401 and offline fail the receive). A ping is not
        // used: the server does not answer it, so waiting on one never ends. Past 8 s the
        // connection is cancelled, which fails the receive, so opening never hangs.
        let limit = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { task.cancel(with: .goingAway, reason: nil) }
        }
        defer { limit.cancel() }
        do {
            let first = try await task.receive()
            if let ev = Self.parse(first) { continuation.yield(ev) }
        } catch {
            throw RealtimeTransportError.handshake(Self.describe(error, task: task))
        }
        Task { [weak self] in await self?.receiveLoop(task) }
    }

    private static func parse(_ message: URLSessionWebSocketTask.Message) -> JSONValue? {
        switch message {
        case .string(let s): return try? JSONValue.parse(Data(s.utf8))
        case .data(let d): return try? JSONValue.parse(d)
        @unknown default: return nil
        }
    }

    /// Status code and error domain only: never the request (it carries the key).
    private static func describe(_ error: Error, task: URLSessionWebSocketTask) -> String {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let ns = error as NSError
        return "\(status.map { "HTTP \($0), " } ?? "")\(ns.domain) \(ns.code)"
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                continuation.finish()
                return
            }
            if let ev = Self.parse(message) { continuation.yield(ev) }
        }
    }

    public func send(_ event: JSONValue) async throws {
        try await sendText(event.canonicalString())
    }

    public func sendText(_ text: String) async throws {
        guard let task = state.withLock({ $0.closed ? nil : $0.task }) else { throw RealtimeTransportError.closed }
        do {
            try await task.send(.string(text))
        } catch {
            throw RealtimeTransportError.send((error as NSError).domain + " \((error as NSError).code)")
        }
    }

    public func close() {
        let task = state.withLock { s -> URLSessionWebSocketTask? in
            s.closed = true
            defer { s.task = nil }
            return s.task
        }
        task?.cancel(with: .goingAway, reason: nil)
        continuation.finish()
    }
}

/// JSON with object keys in a fixed order, for the parts of the session that must keep their
/// order (the `decide` tool's properties) and stay byte-stable (cached prefix).
enum OrderedJSON {
    case value(JSONValue)
    case object([(String, OrderedJSON)])
    case array([OrderedJSON])

    func render() -> String {
        switch self {
        case .value(let v): return v.canonicalString()
        case .array(let a): return "[" + a.map { $0.render() }.joined(separator: ",") + "]"
        case .object(let o):
            return "{" + o.map { JSONValue.string($0.0).canonicalString() + ":" + $0.1.render() }.joined(separator: ",") + "}"
        }
    }
}
