import FastyPlatform
import Foundation

/// A lane of the model link (plan 4.1): one conversation, with its own chain and connection.
/// A task run has its own (`of`), so the link can hold one conversation per run
/// (SMART_DESIGN_PLAN 5.10); a lane with no task is shared, or prepared ahead for the next run.
public struct Lane: Hashable, Sendable, Codable {
    public enum Role: String, Sendable, Codable, CaseIterable {
        /// The live actor loop.
        case act
        /// A task's thinker: its own conversation, thinking on (SMART_DESIGN_PLAN 5.2).
        case plan
    }

    public var role: Role
    /// The task whose conversation it holds. Nil: no task's.
    public var task: UUID?

    public init(role: Role, task: UUID? = nil) {
        self.role = role
        self.task = task
    }

    /// The acting lane no task holds: prepared while the user speaks, for the next task.
    public static let act = Lane(role: .act)
    public static let plan = Lane(role: .plan)

    /// This lane for one task's run.
    public func of(_ task: UUID) -> Lane { Lane(role: role, task: task) }
}

/// One item of model input, independent of the API's wire format.
public enum InputEntry: Sendable, Equatable {
    /// Trusted harness instructions.
    case developer(String)
    /// Only what the user said or typed (plan 9.5).
    case user(String)
    /// Output of a `run` call the model made: command results and the next observation.
    case toolOutput(callID: String, text: String, images: [EncodedImage])
    /// A harness-initiated `run(look)` call and its output (decisions D5): how observations reach
    /// the model when it did not ask for one.
    case syntheticObservation(callID: String, text: String, images: [EncodedImage])
    /// Material the harness gives a call that has no tools (the thinker, SMART_DESIGN_PLAN 5.2):
    /// text with pictures. It is data from the harness, never the user's words; its text says so.
    case material(text: String, images: [EncodedImage])

    public var imageCount: Int {
        switch self {
        case .toolOutput(_, _, let i), .syntheticObservation(_, _, let i), .material(_, let i): i.count
        default: 0
        }
    }

    public var isUser: Bool {
        if case .user = self { return true }
        return false
    }
}

public struct Usage: Sendable, Equatable, Codable {
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var outputTokens: Int
    public var reasoningTokens: Int
    public init(inputTokens: Int = 0, cachedInputTokens: Int = 0, outputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
    }
    public static func + (a: Usage, b: Usage) -> Usage {
        Usage(inputTokens: a.inputTokens + b.inputTokens, cachedInputTokens: a.cachedInputTokens + b.cachedInputTokens,
              outputTokens: a.outputTokens + b.outputTokens, reasoningTokens: a.reasoningTokens + b.reasoningTokens)
    }
}

public struct FunctionCall: Sendable, Equatable {
    public var callID: String
    public var name: String
    public var arguments: String
    public init(callID: String, name: String, arguments: String) {
        self.callID = callID
        self.name = name
        self.arguments = arguments
    }
}

public struct TurnSummary: Sendable, Equatable {
    public var responseID: String
    public var usage: Usage
    public var serviceTier: String?
    public var text: String
    public var functionCalls: [FunctionCall]
    /// Time from request sent to first output event, seconds.
    public var timeToFirstEvent: Double?
    /// The turn's first request showed nothing in time and a second one answered it
    /// (`FirstEventHedge`); `timeToFirstEvent` then counts from the first request.
    public var hedged = false
    public init(responseID: String, usage: Usage, serviceTier: String?, text: String, functionCalls: [FunctionCall], timeToFirstEvent: Double?) {
        self.responseID = responseID
        self.usage = usage
        self.serviceTier = serviceTier
        self.text = text
        self.functionCalls = functionCalls
        self.timeToFirstEvent = timeToFirstEvent
    }
}

public enum ModelEvent: Sendable, Equatable {
    case functionCallStarted(callID: String, name: String)
    case functionArgumentsDelta(callID: String, delta: String)
    case functionCallDone(FunctionCall)
    case textDelta(String)
    case completed(TurnSummary)
    /// The response ended without completing (`incomplete`, `failed`, refusal). Nothing is committed.
    case ended(reason: String, usage: Usage?)
    /// Something the user should know (a dropped parameter, a downgraded tier).
    case notice(String)
}

public enum ModelLinkError: Error, Sendable, Equatable, CustomStringConvertible {
    case notConfigured(String)
    case http(status: Int, message: String)
    case rateLimited(retryAfter: Double?)
    case transport(String)
    case cancelled
    case decoding(String)

    public var description: String {
        switch self {
        case .notConfigured(let m): "model link not configured: \(m)"
        case .http(let s, let m): "API error \(s): \(m)"
        case .rateLimited(let r): "rate limited" + (r.map { ", retry after \(Int($0)) s" } ?? "")
        case .transport(let m): "network error: \(m)"
        case .cancelled: "cancelled"
        case .decoding(let m): "could not read the API response: \(m)"
        }
    }
}

public struct TurnOptions: Sendable, Equatable {
    public var reasoningEffort: String
    public var allowTools: Bool
    /// Ask for priority processing on this call only (S7: the first call of a task).
    public var priority: Bool
    /// Whose call this is, for sharing the key (M2): the listening path or the task on screen.
    /// The link admits calls in this order (`CallScheduler`).
    public var caller: CallPriority
    /// The most output tokens of this call (thinking included). Nil: the link's own limit.
    public var maxOutputTokens: Int?
    /// How long the answer may be ("low", "medium", "high"). Nil: the link's own setting.
    public var verbosity: String?
    /// The prompt cache this call's prefix is kept under. Nil: the hands' cache. The thinker's
    /// prompt has its own, so neither prompt pushes the other out.
    public var cacheKey: String?
    /// The shape the answer must have (a strict JSON schema), for a call with no tools. Nil: free text.
    public var jsonSchema: JSONValue?
    /// The task the call is for, so the link shares its places fairly between the tasks that
    /// work at once (`CallScheduler`). Nil: no task's.
    public var task: UUID?
    public init(reasoningEffort: String = "none", allowTools: Bool = true, priority: Bool = false,
                caller: CallPriority = .screen, maxOutputTokens: Int? = nil, verbosity: String? = nil,
                cacheKey: String? = nil, jsonSchema: JSONValue? = nil, task: UUID? = nil) {
        self.task = task
        self.reasoningEffort = reasoningEffort
        self.allowTools = allowTools
        self.priority = priority
        self.caller = caller
        self.maxOutputTokens = maxOutputTokens
        self.verbosity = verbosity
        self.cacheKey = cacheKey
        self.jsonSchema = jsonSchema
    }
}

/// One streaming model turn. Cancel abandons it: nothing from it is committed (plan 4.4).
public struct ModelTurn: Sendable {
    public let events: AsyncThrowingStream<ModelEvent, Error>
    public let cancel: @Sendable () -> Void
    /// Whether the link has already added this turn (its input and the model's output) to the
    /// lane's transcript. The response can complete while its commands are still running, so a
    /// turn interrupted by the session may already be committed: then its function call must be
    /// answered in the next request.
    public let committed: @Sendable () -> Bool
    public init(events: AsyncThrowingStream<ModelEvent, Error>, cancel: @escaping @Sendable () -> Void,
                committed: @escaping @Sendable () -> Bool = { false }) {
        self.events = events
        self.cancel = cancel
        self.committed = committed
    }
}

/// Where one request's time went (SECOND_RUN_PLAN 3.E), so a slow call can be explained from
/// the trace: waiting to be let through, opening a connection, and waiting for the first byte.
public struct CallTiming: Sendable, Equatable {
    /// Waiting for the link's own scheduler to let the call through.
    public var waitMs: Double
    /// Opening the connection (name lookup, TCP, TLS). Nil: an open connection was used again.
    public var connectMs: Double?
    /// From the request going out to the first byte of the answer.
    public var firstByteMs: Double?
    /// The whole request, as the network stack measured it.
    public var totalMs: Double
    /// The server's own time for the request, when it says.
    public var serverMs: Double?
    /// The request was sent more than once (a parameter the model does not take was dropped).
    public var attempts: Int

    public init(waitMs: Double = 0, connectMs: Double? = nil, firstByteMs: Double? = nil, totalMs: Double = 0, serverMs: Double? = nil,
                attempts: Int = 1) {
        self.waitMs = waitMs
        self.connectMs = connectMs
        self.firstByteMs = firstByteMs
        self.totalMs = totalMs
        self.serverMs = serverMs
        self.attempts = attempts
    }

    /// The trace's fields: numbers only.
    public var fields: [String: JSONValue] {
        func n(_ v: Double?) -> JSONValue { v.map { .number($0.rounded()) } ?? .null }
        return ["waitMs": n(waitMs), "connectMs": n(connectMs), "reusedConnection": .bool(connectMs == nil), "firstByteMs": n(firstByteMs),
                "totalMs": n(totalMs), "serverMs": n(serverMs), "attempts": .number(Double(attempts))]
    }
}

public struct OneShotResult: Sendable {
    public var text: String
    public var usage: Usage
    /// Where the request's time went, when the link measures it.
    public var timing: CallTiming?
    public init(text: String, usage: Usage, timing: CallTiming? = nil) {
        self.text = text
        self.usage = usage
        self.timing = timing
    }
}

/// A second transcript, or why there is none (SECOND_RUN_PLAN 3.E): a failure is never only
/// "nothing came". The reason names a status or an error code, never the key and never the audio.
public enum TranscriptResult: Sendable, Equatable {
    case text(String)
    case failed(String)

    public var text: String? {
        if case .text(let t) = self { return t }
        return nil
    }

    public var why: String? {
        if case .failed(let w) = self { return w }
        return nil
    }
}

/// What a warm-up did to the prompt cache. Both nil: nothing was written (the prefix was
/// written a short while ago, or the link has no such cache).
public struct WarmUpResult: Sendable, Equatable {
    /// The tokens of the request that wrote the prefix to the cache.
    public var cacheWritten: Usage?
    /// The service tier that request ran on: what it is billed at.
    public var serviceTier: String?
    /// Why the cache could not be written.
    public var cacheFailure: String?
    public init(cacheWritten: Usage? = nil, serviceTier: String? = nil, cacheFailure: String? = nil) {
        self.cacheWritten = cacheWritten
        self.serviceTier = serviceTier
        self.cacheFailure = cacheFailure
    }
}

/// The harness's view of the model. Implemented by `FastyOpenAI.ResponsesLink`.
///
/// Semantics: each lane has a committed chain (its prefix plus every completed turn's input and
/// output). `startTurn` sends the chain plus `entries`. Only a completed turn is committed; a
/// cancelled or failed turn leaves the chain as it was, so the caller resends what still matters.
/// Of the turns before the newest the chain keeps, in the order they were sent: every script
/// and its outcomes in a short form, one current screen (the newest full look and the changes
/// after it) and the newest picture. Older looks and pictures go several at a time
/// (`HistoryForm.staleTokens`; SECOND_RUN_PLAN 3.B).
public protocol ModelLink: Sendable {
    /// Replace a lane's chain with a new prefix (session start, epoch rollover).
    func reset(lane: Lane, prefix: [InputEntry]) async
    /// Best-effort: prepare server state for the chain without generating, and write the
    /// chain's prefix to the prompt cache so the first real call reads it from there
    /// (THIRD_RUN_PLAN K: a cold first call is a fault). `options` are the ones the calls to
    /// come are made with: the cache is kept apart by service tier, effort, verbosity and
    /// tools, so a prefix written with any other is not found (L17). The answer says what the
    /// cache write cost, or why it failed.
    @discardableResult
    func warmUp(lane: Lane, options: TurnOptions) async -> WarmUpResult
    /// Opens the connection only: no request, no tokens (S8 on any speech start).
    func connect(lane: Lane) async
    /// Whether a lane's connection is open and fresh now (traces: a warm or cold first call).
    /// Nil when the link can't say.
    func connectionWarm(lane: Lane) async -> Bool?
    func startTurn(lane: Lane, entries: [InputEntry], options: TurnOptions) async throws -> ModelTurn
    /// A single request outside any chain (summaries, safety checks, planning).
    func oneShot(instructions: String, input: [InputEntry], jsonSchema: JSONValue?, options: TurnOptions) async throws -> OneShotResult
    /// Close connections.
    func shutdown() async
    /// Drops the lane's oldest whole turns until the chain is at most `keepShare` of its size,
    /// and puts one short note of what they did after the chain's head, which stays
    /// byte-identical so the cached prefix survives. For a conversation with no screens in it
    /// (a task's thinker); the hands' conversation keeps itself short at every commit
    /// (SECOND_RUN_PLAN 3.B). Nil when the link keeps no chain it can edit.
    func trim(lane: Lane, keepShare: Double) async -> TrimResult?
    /// The conversation on `from` (its chain and its open connection) is `to`'s from now on, and
    /// `from` is empty: a lane prepared ahead becomes a task's, or a task's goes back to be
    /// prepared for the next. What `to` held is dropped.
    func move(lane from: Lane, to: Lane) async
    /// The lane's conversation is over: its chain is dropped and its connection closed (a task's
    /// thinker when the task's run leaves).
    func close(lane: Lane) async
    /// A second transcript of the same speech, from the cloud (review gap G): 16 kHz mono
    /// samples in, text out, or why not.
    func transcribe(samples16k: [Float], prompt: String) async -> TranscriptResult
}

/// What `trim` removed.
public struct TrimResult: Sendable, Equatable {
    public var charsBefore: Int
    public var charsAfter: Int
    public var imagesRemoved: Int
    public var turnsDropped: Int
    public init(charsBefore: Int, charsAfter: Int, imagesRemoved: Int, turnsDropped: Int) {
        self.charsBefore = charsBefore
        self.charsAfter = charsAfter
        self.imagesRemoved = imagesRemoved
        self.turnsDropped = turnsDropped
    }

    /// The share of the chain's text that is left.
    public var keptShare: Double { charsBefore == 0 ? 1 : Double(charsAfter) / Double(charsBefore) }
}

extension ModelLink {
    public func connect(lane: Lane) async {}
    public func connectionWarm(lane: Lane) async -> Bool? { nil }
    public func trim(lane: Lane, keepShare: Double) async -> TrimResult? { nil }
    /// A link that keeps no chain or connection by lane has nothing to move.
    public func move(lane from: Lane, to: Lane) async {}
    public func close(lane: Lane) async {}
    public func transcribe(samples16k: [Float], prompt: String) async -> TranscriptResult { .failed("this link has no transcription") }
}
