import FastyCore
import Foundation
import Synchronization
import Testing
@testable import FastyOpenAI

@Suite("Second transcript: what is sent")
struct TranscriptionTests {
    @Test func wavIs16BitMono16k() {
        let wav = Transcription.wav([0, 0.5, -1, 1])
        #expect(wav.count == 44 + 8)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: wav[8..<12], as: UTF8.self) == "WAVE")
        let rate = wav[24..<28].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        #expect(UInt32(littleEndian: rate) == 16000)
        let last = wav[50..<52].withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }
        #expect(Int16(littleEndian: last) == 32767)
    }

    @Test func theBodyNamesTheModelAndCarriesTheAudio() {
        let body = Transcription.body(wav: Data([1, 2, 3]), prompt: "", boundary: "B")
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("name=\"model\"\r\n\r\n\(Transcription.model)\r\n"))
        #expect(text.contains("filename=\"speech.wav\""))
        #expect(!text.contains("name=\"prompt\""))
        #expect(text.hasSuffix("\r\n--B--\r\n"))
    }

    @Test func tooLongOrEmptyIsNotSentAndSaysWhy() async {
        let link = ResponsesLink(apiKey: "test", config: OpenAIConfig())
        #expect(await link.transcribe(samples16k: [], prompt: "") == .failed("no audio"))
        #expect(await link.transcribe(samples16k: [Float](repeating: 0, count: 16000 * 31), prompt: "") == .failed("audio longer than 30 s"))
    }

    @Test("The request that is sent is a POST of multipart form data, with the audio in its body")
    func theRequestIsAPost() throws {
        let wav = Transcription.wav([0, 0.25, -0.25])
        let r = Transcription.request(config: OpenAIConfig(), key: "k", wav: wav, prompt: "", boundary: "B")
        #expect(r.httpMethod == "POST")
        #expect(r.url?.path.hasSuffix("/audio/transcriptions") == true)
        #expect(r.url?.host == OpenAIConfig().baseURL.host)
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(r.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(r.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
        #expect(r.value(forHTTPHeaderField: "User-Agent") == "fasty/0.1")
        #expect(r.httpBody == Transcription.body(wav: wav, prompt: "", boundary: "B"))
        #expect(r.timeoutInterval == Transcription.timeoutSeconds)
        // The body's boundary is the header's.
        let body = String(decoding: try #require(r.httpBody).prefix(3), as: UTF8.self)
        #expect(body == "--B")
    }

    @Test("The link sends that same request: a POST with the multipart type, on its own session")
    func theLinkSendsThatRequest() async {
        var config = OpenAIConfig()
        config.organization = "org"
        config.project = "proj"
        let link = ResponsesLink(apiKey: "test", config: config)
        let wav = Transcription.wav([0.1, 0.2])
        let r = await link.transcriptionRequest(wav: wav, prompt: "names", boundary: "X")
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=X")
        #expect(r.value(forHTTPHeaderField: "OpenAI-Organization") == "org")
        #expect(r.value(forHTTPHeaderField: "OpenAI-Project") == "proj")
        #expect(r == Transcription.request(config: config, key: "test", wav: wav, prompt: "names", boundary: "X"))
        #expect(String(decoding: r.httpBody ?? Data(), as: UTF8.self).contains("name=\"prompt\"\r\n\r\nnames\r\n"))
        // A fresh boundary for every request when none is given.
        let a = await link.transcriptionRequest(wav: wav, prompt: "")
        let b = await link.transcriptionRequest(wav: wav, prompt: "")
        #expect(a.value(forHTTPHeaderField: "Content-Type") != b.value(forHTTPHeaderField: "Content-Type"))
    }

    @Test("An answer is read as its text; a failure as its status and the API's code, never its message")
    func answersAndFailures() {
        #expect(Transcription.result(status: 200, data: Data(#"{"text":" open my mail "}"#.utf8)) == .text("open my mail"))
        #expect(Transcription.result(status: 200, data: Data(#"{"text":"  "}"#.utf8)) == .failed("empty transcript"))
        #expect(Transcription.result(status: 200, data: Data("<html>".utf8)) == .failed("answer not understood"))
        let denied = Transcription.result(status: 401, data: Data(#"{"error":{"message":"Incorrect API key provided: sk-abc123","type":"invalid_request_error","code":"invalid_api_key"}}"#.utf8))
        #expect(denied == .failed("http 401 invalid_api_key"))
        #expect(denied.why?.contains("sk-") == false)
        #expect(Transcription.result(status: 405, data: Data(#"{"error":{"message":"Not allowed","type":"invalid_request_error"}}"#.utf8)) == .failed("http 405 invalid_request_error"))
        #expect(Transcription.result(status: 503, data: Data()) == .failed("http 503"))
        // No answer at all: the error's domain and code.
        #expect(Transcription.failure(URLError(.timedOut)) == .failed("NSURLErrorDomain -1001"))
        #expect(Transcription.failure(CancellationError()) == .failed("cancelled"))
        #expect(TranscriptResult.text("a").why == nil && TranscriptResult.failed("x").text == nil)
    }
}

@Suite("Where a request's time went")
struct CallTimingTests {
    @Test("A new connection shows its opening time; a reused one shows none; the first byte is measured from the request going out")
    func theSplit() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let cold = RequestWatch.timing(total: 2.1, transactions: [
            .init(reused: false, connectStart: t0, connectEnd: t0.addingTimeInterval(0.9), requestStart: t0.addingTimeInterval(0.91),
                  responseStart: t0.addingTimeInterval(2.0)),
        ], server: "1050")
        #expect(cold.connectMs.map { abs($0 - 900) < 1 } == true)
        #expect(cold.firstByteMs.map { abs($0 - 1090) < 1 } == true)
        #expect(cold.totalMs == 2100 && cold.serverMs == 1050)
        #expect(cold.fields["reusedConnection"] == .bool(false))
        let warm = RequestWatch.timing(total: 1.05, transactions: [
            .init(reused: true, connectStart: nil, connectEnd: nil, requestStart: t0, responseStart: t0.addingTimeInterval(1.0)),
        ], server: nil)
        #expect(warm.connectMs == nil && warm.serverMs == nil)
        #expect(warm.fields["reusedConnection"] == .bool(true))
        #expect(warm.fields["firstByteMs"] == .number(1000))
        #expect(warm.fields["connectMs"] == .null)
        // Nothing measured: only the total.
        #expect(RequestWatch.timing(total: 0.5, transactions: [], server: nil) == CallTiming(totalMs: 500))
    }
}

/// A link that keeps what each one-shot call was asked with.
private final class KeepingLink: ModelLink, @unchecked Sendable {
    struct Call { var instructions: String; var input: String; var options: TurnOptions }
    let calls = Mutex<[Call]>([])
    var fails = false
    func reset(lane: Lane, prefix: [InputEntry]) async {}
    func warmUp(lane: Lane, options: TurnOptions) async -> WarmUpResult { WarmUpResult() }
    func startTurn(lane: Lane, entries: [InputEntry], options: TurnOptions) async throws -> ModelTurn { throw CancellationError() }
    func shutdown() async {}
    func oneShot(instructions: String, input: [InputEntry], jsonSchema: JSONValue?, options: TurnOptions) async throws -> OneShotResult {
        calls.withLock { $0.append(Call(instructions: instructions, input: "\(input)", options: options)) }
        if fails { throw ModelLinkError.transport("offline") }
        return OneShotResult(text: #"{"for_fasty":"no"}"#, usage: Usage(inputTokens: 300, outputTokens: 6), timing: CallTiming(connectMs: 400, firstByteMs: 600, totalMs: 1000))
    }
}

@Suite("The Gate's call is made ready when speech starts")
struct CloudGateWarmTests {
    @Test("The same call as the question, with no speech in it; its time and its split are told")
    func warmSendsTheQuestionsOwnCall() async {
        let link = KeepingLink()
        let told = Mutex<CallTiming?>(nil)
        let c = CloudGateClassifier(link: link, onWarm: { _, timing in told.withLock { $0 = timing } })
        await c.warm()
        let call = link.calls.withLock { $0.first }
        #expect(link.calls.withLock { $0.count } == 1)
        #expect(call?.instructions == GateModelInput.instructions)
        #expect(call?.options.caller == .voice)
        #expect(call?.options.maxOutputTokens == 32)
        #expect(call?.input.contains("Speech: \\\"\\\"") == true || call?.input.contains("Speech: \"\"") == true)
        #expect(told.withLock { $0 }?.connectMs == 400)
    }

    @Test("A failure to make it ready is told, not hidden; the question's own timing reaches the trace")
    func failuresAndAnswersAreTold() async {
        let link = KeepingLink()
        link.fails = true
        let why = Mutex<String?>(nil)
        await CloudGateClassifier(link: link, onFailure: { w in why.withLock { $0 = w } }).warm()
        #expect(why.withLock { $0 }?.hasPrefix("warm: ") == true)

        let ok = KeepingLink()
        let timing = Mutex<CallTiming?>(nil)
        let c = CloudGateClassifier(link: ok, onAnswer: { _, _, t in timing.withLock { $0 = t } })
        let input = GateModelInput(utterance: "open my calendar", tasks: [], openQuestion: nil, frontApp: nil, windowTitle: nil, engaged: false)
        #expect(await c.classify(input) == .no)
        #expect(timing.withLock { $0 }?.firstByteMs == 600)
    }
}
