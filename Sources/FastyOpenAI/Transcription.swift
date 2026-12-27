import FastyCore
import Foundation

/// The second transcript (review gap G): the audio of a dictated request goes to OpenAI's
/// transcription model, and its text is used for the words Fasty types.
public enum Transcription {
    public static let model = "gpt-4o-transcribe"
    /// Longer clips are not sent: dictation to type is short, and the wait must stay short.
    public static let maxSeconds = 30.0

    /// 16-bit PCM WAV, 16 kHz mono.
    public static func wav(_ samples: [Float], sampleRate: Int = 16000) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for (i, s) in samples.enumerated() { pcm[i] = Int16(max(-1, min(1, s)) * 32767) }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// The multipart body for `POST /audio/transcriptions`.
    public static func body(wav: Data, prompt: String, boundary: String) -> Data {
        var d = Data()
        func field(_ name: String, _ value: String) {
            d.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        if !prompt.isEmpty { field("prompt", prompt) }
        d.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        d.append(wav)
        d.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return d
    }

    /// The request for `POST /audio/transcriptions` (SECOND_RUN_PLAN 3.E), whole: a POST by
    /// construction, with the multipart content type its body needs. Pure, so the request that
    /// is really sent is the one the tests read.
    public static func request(config: OpenAIConfig, key: String, wav: Data, prompt: String, boundary: String) -> URLRequest {
        var r = URLRequest(url: config.baseURL.appendingPathComponent("audio/transcriptions"))
        r.httpMethod = "POST"
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let o = config.organization { r.setValue(o, forHTTPHeaderField: "OpenAI-Organization") }
        if let p = config.project { r.setValue(p, forHTTPHeaderField: "OpenAI-Project") }
        r.setValue("fasty/0.1", forHTTPHeaderField: "User-Agent")
        r.httpBody = body(wav: wav, prompt: prompt, boundary: boundary)
        r.timeoutInterval = timeoutSeconds
        return r
    }

    /// The transcript is never waited for by the task, so it may take this long.
    public static let timeoutSeconds = 8.0

    /// Why the samples can't be sent at all, or nil.
    public static func refusal(samples: Int) -> String? {
        if samples == 0 { return "no audio" }
        if Double(samples) / 16000 > maxSeconds { return "audio longer than \(Int(maxSeconds)) s" }
        return nil
    }

    /// The answer read: the text, or why there is none. The reason is the status and the API's
    /// own error code or type, never its message (which may quote the key) and never the audio.
    public static func result(status: Int, data: Data) -> TranscriptResult {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200 else {
            let e = json?["error"] as? [String: Any]
            let code = (e?["code"] as? String) ?? (e?["type"] as? String)
            return .failed("http \(status)" + (code.map { " \($0)" } ?? ""))
        }
        guard let text = json?["text"] as? String else { return .failed("answer not understood") }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? .failed("empty transcript") : .text(t)
    }

    /// Why a request never got an answer: the error's domain and code, nothing it carries.
    public static func failure(_ error: any Error) -> TranscriptResult {
        if error is CancellationError { return .failed("cancelled") }
        let e = error as NSError
        return .failed("\(e.domain) \(e.code)")
    }
}

extension ResponsesLink {
    /// On the link's own session, whose connection speech starting has already opened.
    public func transcribe(samples16k: [Float], prompt: String) async -> TranscriptResult {
        if let no = Transcription.refusal(samples: samples16k.count) { return .failed(no) }
        let request = transcriptionRequest(wav: Transcription.wav(samples16k), prompt: prompt)
        // The listening path: always admitted at once (M2 call priority).
        let ticket: CallScheduler.Ticket
        do { ticket = try await calls.admit(.voice) } catch { return .failed("not admitted: cancelled") }
        defer { calls.done(ticket) }
        do {
            let (data, response) = try await session.data(for: request)
            return Transcription.result(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return Transcription.failure(error)
        }
    }
}
