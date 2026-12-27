import FastyCore
import FastyPlatform
import Foundation
import Synchronization

/// The model link for OpenAI's Responses API (plan 4.1).
///
/// Each lane keeps its committed chain locally (`store: false`). In WebSocket mode the chain also
/// lives in the connection-local cache, so a turn sends only `previous_response_id` plus new
/// items; after a reconnect, a cancel or `previous_response_not_found`, the full chain is resent.
public actor ResponsesLink: ModelLink {
    struct LaneState {
        var committed: [JSONValue] = []
        /// The first items of `committed` that trimming never changes: the prefix, then the
        /// notes of earlier trims (VISIBLE_MULTITASK_PLAN 7).
        var head = 0
        var lastResponseID: String?
        var socket: WebSocketConnection?
        /// The socket generation the `lastResponseID` belongs to.
        var chainGeneration: Int?
        /// What the lane's last turn or warm-up was asked with: a new connection of the lane is
        /// prepared with the same.
        var options = TurnOptions()
    }

    private let key: String
    private var config: OpenAIConfig
    let session: URLSession
    private var lanes: [Lane: LaneState] = [:]
    private var dropped: Set<DroppableParameter> = []
    private var socketGeneration = 0
    private var webSocketFailed = false
    private let log: (@Sendable (String) -> Void)?
    /// Admits calls by priority on the shared key (M2): voice, then the screen task.
    nonisolated let calls: CallScheduler
    /// Recent first-event times of the actor loop's turns (seconds): the hedge's delay.
    private var firstEvents: [Double] = []
    /// When the HTTP connection the one-shot calls (the Gate's) go on was last opened or used.
    private var httpUsedAt: MonoInstant?
    /// Idle longer than this, it may have closed: speech starting opens it again.
    static let httpIdleSeconds = 20.0

    public init(apiKey: String, config: OpenAIConfig = OpenAIConfig(), log: (@Sendable (String) -> Void)? = nil) {
        key = apiKey
        var config = config
        if config.promptCacheKey == OpenAIConfig().promptCacheKey {
            // One key for this model and this version of the instructions, the same across
            // launches and tasks: the first step of a task finds the instructions already cached
            // (speed review: a key per launch left every first step cold).
            config.promptCacheKey = "fasty-" + Self.stableHash(config.model + "\n" + Prompts.developer)
        }
        self.config = config
        calls = CallScheduler()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.httpMaximumConnectionsPerHost = 8
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
        self.log = log
    }

    /// FNV-1a, hex: the same text gives the same key in every process (Swift's hashValue does not).
    static func stableHash(_ text: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    public func update(config newConfig: OpenAIConfig) {
        let key = config.promptCacheKey
        config = newConfig
        config.promptCacheKey = key
    }

    public var droppedParameters: Set<DroppableParameter> { dropped }

    /// The transcription request as it is sent (`Transcription.request`). It goes on the same
    /// connection as the one-shot calls, so it counts as that connection's use.
    func transcriptionRequest(wav: Data, prompt: String, boundary: String = "fasty-\(UUID().uuidString)") -> URLRequest {
        httpUsedAt = .now
        return Transcription.request(config: config, key: key, wav: wav, prompt: prompt, boundary: boundary)
    }

    // MARK: ModelLink

    public func reset(lane: Lane, prefix: [InputEntry]) {
        var s = lanes[lane] ?? LaneState()
        s.committed = prefix.flatMap { RequestBuilder.items(for: $0, config: config) }
        s.head = s.committed.count
        s.lastResponseID = nil
        s.chainGeneration = nil
        lanes[lane] = s
    }

    public func trim(lane: Lane, keepShare: Double) async -> TrimResult? {
        guard var s = lanes[lane], !s.committed.isEmpty else { return nil }
        let (items, result) = ContextTrim.trim(s.committed, head: s.head, keepShare: keepShare)
        guard result.turnsDropped > 0 else { return result }
        s.committed = items
        s.head += 1
        // The server's copy of the chain no longer matches: the next turn sends the whole chain.
        s.lastResponseID = nil
        s.chainGeneration = nil
        lanes[lane] = s
        return result
    }

    /// One conversation per lane, and a lane per task run: a lane prepared ahead (its prefix, its
    /// open connection, its warm chain) becomes a task's own, or a task's goes back to be
    /// prepared for the next. Requests still on their way find the conversation where it went by
    /// its connection (`lane(ofSocket:)`).
    public func move(lane from: Lane, to: Lane) async {
        // A lane nothing was asked of yet has nothing to hand over.
        guard from != to, let moved = lanes.removeValue(forKey: from) else { return }
        if let displaced = lanes[to]?.socket, displaced.generation != moved.socket?.generation { displaced.close() }
        lanes[to] = moved
    }

    public func close(lane: Lane) {
        lanes.removeValue(forKey: lane)?.socket?.close()
    }

    /// The lane that holds this connection now: the one it was opened for, unless it moved.
    private func lane(ofSocket generation: Int, opened lane: Lane) -> Lane {
        if lanes[lane]?.socket?.generation == generation { return lane }
        return lanes.first { $0.value.socket?.generation == generation }?.key ?? lane
    }

    /// Speech started (or a task is about to): the act lane's socket opens, and so does the HTTP
    /// connection the Gate's call goes on, so its first request doesn't pay for one
    /// (VISIBLE_MULTITASK_PLAN 8).
    public func connect(lane: Lane) async {
        openHTTP()
        guard config.useWebSocket, !webSocketFailed else { return }
        _ = try? connection(for: lane)
    }

    /// HTTP streaming opens a connection per request: never warm.
    public func connectionWarm(lane: Lane) async -> Bool? {
        guard config.useWebSocket, !webSocketFailed else { return false }
        return lanes[lane]?.socket?.isFresh == true
    }

    public func warmUp(lane: Lane, options: TurnOptions) async -> WarmUpResult {
        // Two things, at the same time: the prefix goes into the prompt cache, and the
        // connection's own state is prepared.
        async let cache = prewarmCache((lanes[lane] ?? LaneState()).committed, options: options)
        await warmSocket(lane: lane, options: options)
        return await cache
    }

    /// The request that wrote a prefix to the prompt cache a short while ago: its hash (the
    /// prefix and every setting the cache is kept apart by), and when.
    private var cacheWarmed: (hash: String, at: MonoInstant)?
    /// A prefix written less than this long ago is still in the cache (its lifetime is
    /// `OpenAIConfig.promptCacheTTL`, 30 minutes): it is not written again.
    static let cacheWarmSeconds = 25.0 * 60

    /// Writes the lane's prefix (the tool, the instructions, the facts) to the prompt cache
    /// with the API's own request for that (`prompt_cache_options.prewarm`): no output is
    /// generated. `generate: false` on the socket prepares the connection's state but writes
    /// no cache: the first real run's first call read 0 of 6,049 tokens from it.
    private func prewarmCache(_ prefix: [JSONValue], options: TurnOptions) async -> WarmUpResult {
        guard !prefix.isEmpty, !dropped.contains(.promptCacheOptions) else { return WarmUpResult() }
        let body = Self.prewarmBody(prefix, options: options, config: config, dropped: dropped)
        let hash = Self.stableHash(JSONValue.object(body).canonicalString())
        if let w = cacheWarmed, w.hash == hash, seconds(from: w.at, to: .now) < Self.cacheWarmSeconds { return WarmUpResult() }
        // Marked before the request, so a second warm-up meanwhile does not write it twice.
        cacheWarmed = (hash, .now)
        do {
            let (r, _) = try await HTTPTransport.once(body: body, key: key, config: config, session: session)
            return WarmUpResult(cacheWritten: EventDecoder.usage(from: r["usage"]) ?? Usage(),
                                serviceTier: r["service_tier"]?.stringValue ?? body["service_tier"]?.stringValue)
        } catch {
            if cacheWarmed?.hash == hash { cacheWarmed = nil }
            let why = (error as? APIFailure).map { "\($0.status.map(String.init) ?? "?"): \($0.message)" } ?? (error as NSError).localizedDescription
            log?("cache prewarm failed: \(why)")
            return WarmUpResult(cacheFailure: why)
        }
    }

    /// The request that writes a prefix to the cache: a turn's own body with these options, so
    /// the prefix is the same bytes under the same settings, service tier included, and the
    /// mark that nothing is generated.
    static func prewarmBody(_ prefix: [JSONValue], options: TurnOptions, config: OpenAIConfig, dropped: Set<DroppableParameter>) -> [String: JSONValue] {
        var body = RequestBuilder.body(input: prefix, previousResponseID: nil, options: options, config: config, dropped: dropped, tools: options.allowTools)
        body["prompt_cache_options"] = ["ttl": .string(config.promptCacheTTL), "prewarm": true]
        return body
    }

    private func warmSocket(lane: Lane, options: TurnOptions) async {
        lanes[lane]?.options = options
        guard config.useWebSocket, !webSocketFailed else { return }
        guard let socket = try? connection(for: lane) else { return }
        let s = lanes[lane] ?? LaneState()
        // Already warm: the chain on this connection holds the transcript.
        if s.lastResponseID != nil, s.chainGeneration == socket.generation { return }
        var body = RequestBuilder.body(input: s.committed, previousResponseID: nil, options: options,
                                       config: config, dropped: dropped, tools: options.allowTools)
        body["generate"] = false
        do {
            let stream = try await socket.send(body)
            var id: String?
            for try await ev in stream {
                if let rid = ev["response"]?["id"]?.stringValue { id = rid }
                if ev["type"]?.stringValue == "error" { id = nil }
            }
            if let id {
                let lane = self.lane(ofSocket: socket.generation, opened: lane)
                lanes[lane]?.lastResponseID = id
                lanes[lane]?.chainGeneration = socket.generation
            }
        } catch {
            log?("warm-up failed: \(error)")
        }
    }

    /// One turn. The task on screen's actor turn is hedged (`FirstEventHedge`): if its request
    /// shows no output within the delay, the same input is sent again over HTTP, and whichever
    /// request shows output first is the turn (`TurnClaim`); the other is cancelled without
    /// showing an event or being committed, so nothing it would have done runs.
    public func startTurn(lane: Lane, entries: [InputEntry], options: TurnOptions) async throws -> ModelTurn {
        let newItems = entries.flatMap { RequestBuilder.items(for: $0, config: config) }
        let (stream, cont) = AsyncThrowingStream.makeStream(of: ModelEvent.self)
        let claim = TurnClaim()
        let holders = [CancelHolder(), CancelHolder()]
        let calls = self.calls
        let hedgeAfter: Duration? = FirstEventHedge.applies(lane: lane, options: options) ? FirstEventHedge.delay(after: firstEvents) : nil
        let task = Task {
            guard let ticket = try? await calls.admit(options.caller, task: options.task) else {
                cont.finish(throwing: ModelLinkError.cancelled)
                return
            }
            let started = MonoInstant.now
            let first = self.attempt(0, lane: lane, newItems: newItems, options: options, sink: TurnSink(cont, claim, 0), holder: holders[0],
                                     forceHTTP: false)
            var second: Task<Void, Never>?
            if let hedgeAfter {
                second = Task {
                    try? await Task.sleep(for: hedgeAfter)
                    guard !Task.isCancelled, claim.isOpen else { return }
                    let t = self.attempt(1, lane: lane, newItems: newItems, options: options, sink: TurnSink(cont, claim, 1), holder: holders[1],
                                         forceHTTP: true, hedgedAfter: seconds(from: started, to: .now))
                    await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
                }
            }
            await first.value
            await second?.value
            calls.done(ticket)
        }
        cont.onTermination = { reason in
            if case .cancelled = reason { claim.cancelAll(); task.cancel() }
        }
        return ModelTurn(events: stream, cancel: {
            claim.cancelAll()
            task.cancel()
            cont.finish(throwing: ModelLinkError.cancelled)
        }, committed: { holders.contains { $0.isCommitted } })
    }

    /// One request of a turn, registered with the turn's claim so the winner can cancel it.
    /// `hedgedAfter`: the second request, sent this long after the first.
    private func attempt(_ n: Int, lane: Lane, newItems: [JSONValue], options: TurnOptions, sink: TurnSink, holder: CancelHolder,
                         forceHTTP: Bool, hedgedAfter: Double? = nil) -> Task<Void, Never> {
        let box = TaskBox()
        sink.claim.started(n) { holder.cancel(); box.cancel() }
        let t = Task {
            await self.run(lane: lane, newItems: newItems, options: options, sink: sink, holder: holder, forceHTTP: forceHTTP, hedgedAfter: hedgedAfter)
        }
        box.set(t)
        return t
    }

    /// A first-event time of the actor loop, for the hedge's delay.
    private func noteFirstEvent(_ seconds: Double) {
        firstEvents.append(seconds)
        if firstEvents.count > FirstEventHedge.window { firstEvents.removeFirst(firstEvents.count - FirstEventHedge.window) }
    }

    /// Opens the one-shot calls' HTTP connection with a request that costs no tokens (the
    /// model's description), unless it was used within `httpIdleSeconds`.
    private func openHTTP() {
        if let t = httpUsedAt, seconds(from: t, to: .now) < Self.httpIdleSeconds { return }
        httpUsedAt = .now
        var req = authorizedRequest(config.baseURL.appendingPathComponent("models").appendingPathComponent(config.model), key: key, config: config)
        req.httpMethod = "GET"
        req.timeoutInterval = 10
        let session = self.session
        Task.detached(priority: .userInitiated) { _ = try? await session.data(for: req) }
    }

    public func oneShot(instructions: String, input: [InputEntry], jsonSchema: JSONValue?, options: TurnOptions) async throws -> OneShotResult {
        httpUsedAt = .now
        let asked = MonoInstant.now
        let ticket: CallScheduler.Ticket
        do { ticket = try await calls.admit(options.caller, task: options.task) } catch { throw ModelLinkError.cancelled }
        defer { calls.done(ticket) }
        let waitMs = seconds(from: asked, to: .now) * 1000
        var attempts = 0
        let items = ([InputEntry.developer(instructions)] + input).flatMap { RequestBuilder.items(for: $0, config: config) }
        for _ in 0..<3 {
            var body = RequestBuilder.body(input: items, previousResponseID: nil, options: options, config: config,
                                           dropped: dropped, tools: false, jsonSchema: jsonSchema, cacheKey: "fasty-oneshot-v1")
            // Room for reasoning as well as the answer when the call thinks.
            let budget = options.maxOutputTokens ?? (options.reasoningEffort == "high" ? 8000 : 2400)
            body["max_output_tokens"] = dropped.contains(.maxOutputTokens) ? nil : .number(Double(budget))
            do {
                attempts += 1
                let (r, measured) = try await HTTPTransport.once(body: body, key: key, config: config, session: session)
                var timing = measured
                timing?.waitMs = waitMs
                timing?.attempts = attempts
                var text = ""
                for item in r["output"]?.arrayValue ?? [] where item["type"]?.stringValue == "message" {
                    for c in item["content"]?.arrayValue ?? [] {
                        text += c["text"]?.stringValue ?? ""
                    }
                }
                if text.isEmpty, let t = r["output_text"]?.stringValue { text = t }
                if r["status"]?.stringValue == "incomplete", text.isEmpty {
                    let reason = r["incomplete_details"]?["reason"]?.stringValue ?? "unknown"
                    throw ModelLinkError.http(status: 200, message: "the response was incomplete (\(reason))")
                }
                return OneShotResult(text: text, usage: EventDecoder.usage(from: r["usage"]) ?? Usage(), timing: timing)
            } catch let f as APIFailure {
                if f.status == 400, let p = RequestBuilder.droppable(fromError: f.json), !dropped.contains(p) {
                    dropped.insert(p)
                    log?("dropped unsupported parameter \(p.rawValue)")
                    continue
                }
                throw mapFailure(f)
            } catch let e as URLError {
                throw ModelLinkError.transport(e.localizedDescription)
            }
        }
        throw ModelLinkError.http(status: 400, message: "request rejected")
    }

    public func shutdown() {
        for (lane, s) in lanes {
            s.socket?.close()
            lanes[lane]?.socket = nil
        }
        session.invalidateAndCancel()
    }

    // MARK: Internals

    private func connection(for lane: Lane) throws -> WebSocketConnection {
        if let s = lanes[lane]?.socket, s.isFresh { return s }
        lanes[lane]?.socket?.close()
        socketGeneration += 1
        let conn = WebSocketConnection(config: config, key: key, session: session, generation: socketGeneration)
        var s = lanes[lane] ?? LaneState()
        s.socket = conn
        s.lastResponseID = nil
        s.chainGeneration = nil
        lanes[lane] = s
        return conn
    }

    private func rotate(_ lane: Lane, from generation: Int) async {
        let lane = self.lane(ofSocket: generation, opened: lane)
        guard lanes[lane]?.socket?.generation == generation else { return }
        dropSocket(lane)
        // The connection only: what the lane's turns wrote to the prompt cache is still there.
        await warmSocket(lane: lane, options: lanes[lane]?.options ?? TurnOptions())
    }

    private func invalidateChain(_ lane: Lane) {
        lanes[lane]?.lastResponseID = nil
        lanes[lane]?.chainGeneration = nil
    }

    /// A request lets go of the socket it used, never of one the lane opened since: a hedge's
    /// loser, cancelled, may get here after the next turn has connected afresh (a closed socket
    /// is never reused: `connection(for:)` opens a new one).
    private func dropSocket(_ lane: Lane, using socket: WebSocketConnection?) {
        guard let socket, lanes[lane]?.socket?.generation == socket.generation else {
            socket?.close()
            return
        }
        dropSocket(lane)
    }

    private func dropSocket(_ lane: Lane) {
        lanes[lane]?.socket?.close()
        lanes[lane]?.socket = nil
        invalidateChain(lane)
    }

    private func commit(_ lane: Lane, items: [JSONValue], output: [JSONValue], responseID: String, generation: Int?, options: TurnOptions) {
        var s = lanes[lane] ?? LaneState()
        s.options = options
        s.committed += items + RequestBuilder.replayable(output)
        s.lastResponseID = generation == nil ? nil : responseID
        s.chainGeneration = generation
        // The turns before this one keep one current screen, one picture and every script with
        // its outcome in a short form (`ChainMemory`), what is stale going several looks at a
        // time. When that shortened anything, the server's copy of the chain no longer matches:
        // the next turn sends the whole chain, and reads from the cache up to the breakpoint of
        // the pass before.
        let kept = ChainMemory.settle(s.committed, head: s.head, staleTokens: HistoryForm.staleTokens)
        if kept.firstChanged != nil {
            s.committed = kept.items
            s.lastResponseID = nil
            s.chainGeneration = nil
        }
        lanes[lane] = s
    }

    private func run(lane: Lane, newItems: [JSONValue], options: TurnOptions, sink cont: TurnSink, holder: CancelHolder,
                     forceHTTP: Bool, hedgedAfter: Double?) async {
        var yielded = false
        var attempts = 0
        while attempts < 4 {
            attempts += 1
            if Task.isCancelled { cont.finish(throwing: ModelLinkError.cancelled); return }
            let state = lanes[lane] ?? LaneState()
            var socket: WebSocketConnection?
            if config.useWebSocket, !webSocketFailed, !forceHTTP { socket = try? connection(for: lane) }
            let st = lanes[lane] ?? state
            let chained = socket != nil && st.lastResponseID != nil && st.chainGeneration == socket?.generation
            let sendItems = dropped.contains(.imageDetail) ? newItems.map(RequestBuilder.downgradeImageDetail) : newItems
            let input = chained ? sendItems : st.committed + sendItems
            let body = RequestBuilder.body(input: input, previousResponseID: chained ? st.lastResponseID : nil,
                                           options: options, config: config, dropped: dropped, tools: options.allowTools)
            let sentAt = MonoInstant.now
            do {
                let events: AsyncThrowingStream<JSONValue, Error>
                if let socket {
                    holder.set { socket.close() }
                    do {
                        events = try await socket.send(body)
                    } catch {
                        // The socket could not be used: fall back to HTTP for this turn and retry the socket later.
                        dropSocket(lane, using: socket)
                        if attempts >= 2 { webSocketFailed = true; cont.yield(.notice("WebSocket mode unavailable; using HTTP streaming.")) }
                        continue
                    }
                } else {
                    events = try await HTTPTransport.stream(body: body, key: key, config: config, session: session)
                }
                var decoder = EventDecoder(sentAt: sentAt)
                for try await raw in events {
                    if Task.isCancelled { break }
                    for d in decoder.decode(raw) {
                        switch d {
                        case .model(let e):
                            yielded = true
                            // Another request of this turn showed output first: this one is let go.
                            guard cont.yield(e) else {
                                dropSocket(lane, using: socket)
                                return
                            }
                        case .completed(let output, var summary):
                            guard cont.claimed() else {
                                dropSocket(lane, using: socket)
                                return
                            }
                            commit(lane, items: sendItems, output: output, responseID: summary.responseID,
                                   generation: socket?.generation, options: options)
                            if let hedgedAfter {
                                summary.hedged = true
                                summary.timeToFirstEvent = summary.timeToFirstEvent.map { $0 + hedgedAfter }
                            }
                            if FirstEventHedge.applies(lane: lane, options: options), let t = summary.timeToFirstEvent { noteFirstEvent(t) }
                            // Committed: cancelling from now on must not close the socket.
                            holder.markCommitted()
                            // Replace an aging connection between turns, warmed, so no turn hits
                            // the 60-minute limit (plan 4.1).
                            if let socket, socket.isAging {
                                Task { await self.rotate(lane, from: socket.generation) }
                            }
                            cont.yield(.completed(summary))
                            cont.finish()
                            return
                        case .incomplete(let reason, let usage):
                            if socket != nil { invalidateChain(lane) }
                            guard cont.yield(.ended(reason: reason, usage: usage)) else { return }
                            cont.finish()
                            return
                        case .failure(let code, let message, let param, let status):
                            throw APIFailure(status: status, code: code, message: message, param: param)
                        case .responseCreated, .ignored:
                            break
                        }
                    }
                }
                if Task.isCancelled || holder.isCancelled {
                    dropSocket(lane, using: socket)
                    cont.finish(throwing: ModelLinkError.cancelled)
                    return
                }
                dropSocket(lane, using: socket)
                cont.finish(throwing: ModelLinkError.transport("the stream ended before the response completed"))
                return
            } catch let f as APIFailure {
                if f.isPreviousNotFound, !yielded {
                    invalidateChain(lane)
                    continue
                }
                if f.status == 400 || f.status == nil, !yielded, RequestBuilder.droppable(fromError: f.json) == .serviceTier,
                   config.fastTier, config.fastTierValue == "fast" {
                    // The plan's tier name was not accepted: try the documented "priority" once.
                    config.fastTierValue = "priority"
                    cont.yield(.notice("The API rejected service_tier \"fast\"; using \"priority\"."))
                    continue
                }
                if f.status == 400 || f.status == nil, !yielded, let p = RequestBuilder.droppable(fromError: f.json), !dropped.contains(p) {
                    dropped.insert(p)
                    cont.yield(.notice("The API rejected `\(p.rawValue)`; continuing without it."))
                    log?("dropped unsupported parameter \(p.rawValue)")
                    continue
                }
                if socket != nil { invalidateChain(lane) }
                cont.finish(throwing: mapFailure(f))
                return
            } catch {
                dropSocket(lane, using: socket)
                if Task.isCancelled || holder.isCancelled {
                    cont.finish(throwing: ModelLinkError.cancelled)
                } else if let e = error as? ModelLinkError {
                    cont.finish(throwing: e)
                } else {
                    cont.finish(throwing: ModelLinkError.transport((error as NSError).localizedDescription))
                }
                return
            }
        }
        cont.finish(throwing: ModelLinkError.transport("gave up after several attempts"))
    }

    private func mapFailure(_ f: APIFailure) -> ModelLinkError {
        if f.isRateLimit {
            // The key is at its limit: work off screen pauses, so the screen and voice go first.
            return .rateLimited(retryAfter: f.retryAfter)
        }
        if f.status == 401 { return .notConfigured("the API key was rejected (401)") }
        return .http(status: f.status ?? 0, message: f.message)
    }
}

/// Lets `ModelTurn.cancel` close the socket of the request in flight (decision D4).
final class CancelHolder: Sendable {
    private struct State {
        var action: (@Sendable () -> Void)?
        var cancelled = false
        var committed = false
    }
    private let state = Mutex(State())

    func set(_ action: @escaping @Sendable () -> Void) {
        let run = state.withLock { s -> Bool in
            s.action = action
            return s.cancelled
        }
        if run { action() }
    }

    func cancel() {
        let action = state.withLock { s -> (@Sendable () -> Void)? in
            s.cancelled = true
            return s.action
        }
        action?()
    }

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func markCommitted() {
        state.withLock {
            $0.committed = true
            $0.action = nil
        }
    }

    var isCommitted: Bool { state.withLock { $0.committed } }
}

import Synchronization

/// Which request of a turn is the turn (`FirstEventHedge`): the first to show output or to
/// complete claims it, and the others are cancelled at once. Only the claimant shows events and
/// commits; the stream ends with the claimant's end, or, if no request claimed it, with the last
/// one's.
final class TurnClaim: Sendable {
    private struct State {
        var winner: Int?
        var live: [Int: @Sendable () -> Void] = [:]
        var ended = false
    }
    private let state = Mutex(State())

    /// No request claimed the turn and it has not ended: a hedge may still start.
    var isOpen: Bool { state.withLock { $0.winner == nil && !$0.ended } }

    /// A request of the turn started; `cancel` lets it go.
    func started(_ n: Int, cancel: @escaping @Sendable () -> Void) {
        state.withLock { $0.live[n] = cancel }
    }

    /// Request `n` would show output or commit: true when it is (or now becomes) the turn. The
    /// others are cancelled.
    func claim(_ n: Int) -> Bool {
        let (won, losers) = state.withLock { s -> (Bool, [@Sendable () -> Void]) in
            if let w = s.winner { return (w == n, []) }
            guard !s.ended else { return (false, []) }
            s.winner = n
            let others = s.live.filter { $0.key != n }.map(\.value)
            s.live = s.live.filter { $0.key == n }
            return (true, others)
        }
        for cancel in losers { cancel() }
        return won
    }

    /// Request `n` is ending the stream: true when its end is the turn's (it claimed the turn, or
    /// none did and it is the last request still going).
    func mayEnd(_ n: Int) -> Bool {
        state.withLock { s in
            defer { s.live[n] = nil }
            guard !s.ended else { return false }
            if let w = s.winner {
                guard w == n else { return false }
            } else if s.live.keys.contains(where: { $0 != n }) {
                return false
            }
            s.ended = true
            return true
        }
    }

    /// The turn was cancelled: every request goes.
    func cancelAll() {
        let all = state.withLock { s -> [@Sendable () -> Void] in
            s.ended = true
            defer { s.live = [:] }
            return Array(s.live.values)
        }
        for cancel in all { cancel() }
    }
}

/// One request's view of its turn's stream: what it shows goes out only while it is the turn
/// (`TurnClaim`). A notice (a dropped parameter) goes out without claiming it.
struct TurnSink: Sendable {
    let cont: AsyncThrowingStream<ModelEvent, Error>.Continuation
    let claim: TurnClaim
    let n: Int

    init(_ cont: AsyncThrowingStream<ModelEvent, Error>.Continuation, _ claim: TurnClaim, _ n: Int) {
        self.cont = cont
        self.claim = claim
        self.n = n
    }

    /// Shows an event; false when another request is the turn (this one stops).
    @discardableResult
    func yield(_ e: ModelEvent) -> Bool {
        if case .notice = e {
            cont.yield(e)
            return true
        }
        guard claim.claim(n) else { return false }
        cont.yield(e)
        return true
    }

    /// Claims the turn before committing it.
    func claimed() -> Bool { claim.claim(n) }

    func finish(throwing error: Error? = nil) {
        guard claim.mayEnd(n) else { return }
        if let error { cont.finish(throwing: error) } else { cont.finish() }
    }
}

/// A task handle set after the task is made, so a claim can cancel it.
final class TaskBox: Sendable {
    private let task = Mutex<Task<Void, Never>?>(nil)
    private let cancelled = Mutex(false)

    func set(_ t: Task<Void, Never>) {
        task.withLock { $0 = t }
        if cancelled.withLock({ $0 }) { t.cancel() }
    }

    func cancel() {
        cancelled.withLock { $0 = true }
        task.withLock { $0 }?.cancel()
    }
}
