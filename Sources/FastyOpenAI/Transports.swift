import FastyCore
import FastyPlatform
import Foundation
import Synchronization

/// An error the API reported, before or during a response.
struct APIFailure: Error, Sendable {
    var status: Int?
    var code: String?
    var message: String
    var param: String?
    var retryAfter: Double?

    var json: JSONValue {
        ["code": code.map(JSONValue.string) ?? .null, "message": .string(message), "param": param.map(JSONValue.string) ?? .null]
    }
    var isRateLimit: Bool { status == 429 || code == "rate_limit_exceeded" }
    var isPreviousNotFound: Bool {
        code == "previous_response_not_found" || message.lowercased().contains("previous response") && message.lowercased().contains("not found")
    }
}

func isTerminal(_ event: JSONValue) -> Bool {
    switch event["type"]?.stringValue {
    case "response.completed", "response.incomplete", "response.failed", "error": true
    default: false
    }
}

func authorizedRequest(_ url: URL, key: String, config: OpenAIConfig) -> URLRequest {
    var r = URLRequest(url: url)
    r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let o = config.organization { r.setValue(o, forHTTPHeaderField: "OpenAI-Organization") }
    if let p = config.project { r.setValue(p, forHTTPHeaderField: "OpenAI-Project") }
    r.setValue("fasty/0.1", forHTTPHeaderField: "User-Agent")
    return r
}

// MARK: - HTTP + server-sent events

enum HTTPTransport {
    static func stream(body: [String: JSONValue], key: String, config: OpenAIConfig, session: URLSession) async throws -> AsyncThrowingStream<JSONValue, Error> {
        var b = body
        b["stream"] = true
        var req = authorizedRequest(config.baseURL.appendingPathComponent("responses"), key: key, config: config)
        req.httpMethod = "POST"
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = JSONValue.object(b).canonicalData()
        req.timeoutInterval = 120

        let (bytes, response) = try await session.bytes(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 64_000 { break }
            }
            throw failure(status: status, data: data, headers: http)
        }
        return AsyncThrowingStream { cont in
            let task = Task {
                var sse = SSEParser()
                do {
                    for try await line in bytes.lines {
                        // `lines` drops empty lines, so treat each data line as a whole event.
                        _ = sse.feed(line: line)
                        if let payload = sse.finish(), payload != "[DONE]" {
                            if let ev = try? JSONValue.parse(payload) {
                                cont.yield(ev)
                                if isTerminal(ev) { break }
                            }
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func failure(status: Int, data: Data, headers: HTTPURLResponse?) -> APIFailure {
        let j = try? JSONValue.parse(data)
        let e = j?["error"]
        let retry = (headers?.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init)
        return APIFailure(status: status, code: e?["code"]?.stringValue ?? e?["type"]?.stringValue,
                          message: e?["message"]?.stringValue ?? String(decoding: data.prefix(300), as: UTF8.self),
                          param: e?["param"]?.stringValue, retryAfter: retry)
    }

    /// A non-streaming request (one-shot lanes).
    /// The answer, and where the request's time went (`CallTiming`).
    static func once(body: [String: JSONValue], key: String, config: OpenAIConfig, session: URLSession) async throws -> (JSONValue, CallTiming?) {
        var req = authorizedRequest(config.baseURL.appendingPathComponent("responses"), key: key, config: config)
        req.httpMethod = "POST"
        req.httpBody = JSONValue.object(body).canonicalData()
        req.timeoutInterval = 120
        let watch = RequestWatch()
        let (data, response) = try await session.data(for: req, delegate: watch)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else { throw failure(status: http?.statusCode ?? 0, data: data, headers: http) }
        return (try JSONValue.parse(data), watch.timing(server: http?.value(forHTTPHeaderField: "openai-processing-ms")))
    }
}

/// Collects one request's own measurements from the network stack: whether a connection had to
/// be opened and how long that took, and how long the first byte of the answer took.
final class RequestWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let metrics = Mutex<URLSessionTaskMetrics?>(nil)

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics.withLock { $0 = metrics }
    }

    func timing(server: String?) -> CallTiming? {
        guard let m = metrics.withLock({ $0 }) else { return nil }
        return Self.timing(total: m.taskInterval.duration, transactions: m.transactionMetrics.map {
            Transaction(reused: $0.isReusedConnection, connectStart: $0.domainLookupStartDate ?? $0.connectStartDate, connectEnd: $0.connectEndDate,
                        requestStart: $0.requestStartDate, responseStart: $0.responseStartDate)
        }, server: server)
    }

    /// One request and answer on the wire (a redirect or a retry by the stack makes more than one).
    struct Transaction {
        var reused: Bool
        var connectStart: Date?
        var connectEnd: Date?
        var requestStart: Date?
        var responseStart: Date?
    }

    /// The last transaction is the one that brought the answer.
    static func timing(total: TimeInterval, transactions: [Transaction], server: String?) -> CallTiming {
        var t = CallTiming(totalMs: total * 1000, serverMs: server.flatMap(Double.init))
        guard let last = transactions.last else { return t }
        if !last.reused, let a = last.connectStart, let b = last.connectEnd { t.connectMs = max(0, b.timeIntervalSince(a) * 1000) }
        if let a = last.requestStart, let b = last.responseStart { t.firstByteMs = max(0, b.timeIntervalSince(a) * 1000) }
        return t
    }
}

// MARK: - WebSocket mode

/// One WebSocket connection to the Responses API. One response at a time (decision D3).
final class WebSocketConnection: Sendable {
    private struct State {
        var current: AsyncThrowingStream<JSONValue, Error>.Continuation?
        var closed = false
        var closeReason: String?
    }

    let task: URLSessionWebSocketTask
    let openedAt = MonoInstant.now
    let generation: Int
    private let state = Mutex(State())

    init(config: OpenAIConfig, key: String, session: URLSession, generation: Int) {
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("responses"), resolvingAgainstBaseURL: false)!
        comps.scheme = comps.scheme == "http" ? "ws" : "wss"
        let req = authorizedRequest(comps.url!, key: key, config: config)
        task = session.webSocketTask(with: req)
        task.maximumMessageSize = 64 * 1024 * 1024
        self.generation = generation
        task.resume()
        Task { [weak self] in await self?.receiveLoop() }
    }

    var isOpen: Bool { state.withLock { !$0.closed } }

    /// Connections are limited to 60 minutes; retire them a little earlier.
    /// Connections are limited to 60 minutes; replace at 50, between turns (plan 4.1).
    var isFresh: Bool { isOpen && openedAt.duration(to: .now) < .seconds(50 * 60) }
    /// Old enough to be replaced proactively after the current turn.
    var isAging: Bool { openedAt.duration(to: .now) >= .seconds(45 * 60) }

    private func receiveLoop() async {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                let cont = state.withLock { s -> AsyncThrowingStream<JSONValue, Error>.Continuation? in
                    s.closed = true
                    s.closeReason = error.localizedDescription
                    defer { s.current = nil }
                    return s.current
                }
                cont?.finish(throwing: ModelLinkError.transport("WebSocket closed: \(error.localizedDescription)"))
                return
            }
            let data: Data
            switch message {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: continue
            }
            guard let ev = try? JSONValue.parse(data) else { continue }
            let terminal = isTerminal(ev)
            let cont = state.withLock { s -> AsyncThrowingStream<JSONValue, Error>.Continuation? in
                let c = s.current
                if terminal { s.current = nil }
                return c
            }
            cont?.yield(ev)
            if terminal { cont?.finish() }
        }
    }

    /// Send one `response.create` and stream its events.
    func send(_ body: [String: JSONValue]) async throws -> AsyncThrowingStream<JSONValue, Error> {
        let (stream, cont) = AsyncThrowingStream.makeStream(of: JSONValue.self)
        let busy = state.withLock { s -> Bool in
            if s.current != nil || s.closed { return true }
            s.current = cont
            return false
        }
        if busy { throw ModelLinkError.transport("WebSocket busy or closed") }
        var b = body
        b["type"] = "response.create"
        let text = JSONValue.object(b).canonicalString()
        do {
            try await task.send(.string(text))
        } catch {
            state.withLock { $0.current = nil; $0.closed = true }
            throw ModelLinkError.transport("WebSocket send failed: \(error.localizedDescription)")
        }
        return stream
    }

    func close() {
        let cont = state.withLock { s -> AsyncThrowingStream<JSONValue, Error>.Continuation? in
            s.closed = true
            defer { s.current = nil }
            return s.current
        }
        cont?.finish(throwing: ModelLinkError.cancelled)
        task.cancel(with: .goingAway, reason: nil)
    }
}
