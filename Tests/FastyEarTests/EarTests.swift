import FastyCore
@testable import FastyEar
import Foundation
import Speech
import Testing

/// macOS's own speech model. A fresh Mac, such as a build machine, has none, and without it there
/// are no words to test.
enum SpeechModel {
    static func installed() async -> Bool {
        await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }
    }
}

/// Spoken fixtures made with `say`, run through the real Ear (voice activity, recogniser,
/// segmenter) faster than real time. Skipped when no recogniser model is installed.
@Suite("Ear with audio", .serialized, .enabled("macOS has no speech model for English installed", { await SpeechModel.installed() }))
struct EarAudioTests {
    static func say(_ text: String) throws -> URL {
        try SynthVoice.file("Samantha", text, rate: 175)
    }

    static func utterances(_ text: String) async throws -> [SegmentedUtterance] {
        try await events(text).compactMap { if case .utterance(let u) = $0 { u } else { nil } }
    }

    static func events(_ text: String) async throws -> [EarEvent] {
        let url = try say(text)
        defer { try? FileManager.default.removeItem(at: url) }
        let ear = Ear(locale: Locale(identifier: "en-US"))
        let stream = try await ear.start(.file(url, speed: 1.5))
        var out: [EarEvent] = []
        let collect = Task {
            var got: [EarEvent] = []
            for await e in stream {
                if ProcessInfo.processInfo.environment["EAR_DEBUG"] != nil, e != .level(0) {
                    if case .level = e {} else { print("EAR", ear.audioNow, e) }
                }
                if case .level = e {} else { got.append(e) }
            }
            return got
        }
        let length = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int).map { Double($0 ?? 0) / 44100 / 2 } ?? 5
        try await Task.sleep(for: .seconds(length / 1.5 + 4))
        await ear.stop()
        out = await collect.value
        return out
    }

    @Test func oneSentenceIsOneUtterance() async throws {
        let us = try await Self.utterances("Fasty, open the notes app.")
        #expect(us.count == 1)
        let text = us.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("notes"))
    }

    /// The utterance ends at the short pause, however unfinished the words look (final plan 4.3):
    /// the rest arrives as the next utterance, and reaches the running task as a change.
    @Test func aPauseInsideASentenceEndsItAndTheRestFollows() async throws {
        let us = try await Self.utterances("Send the report to the [[slnc 1100]] marketing team.")
        #expect(us.count == 2)
        #expect(us.first?.text.lowercased().contains("report") == true)
        #expect(us.first?.text.lowercased().contains("marketing") == false)
        #expect(us.last?.text.lowercased().contains("marketing") == true)
    }

    /// The recogniser gives its words in steps of about a second; at a pause it is given the rest
    /// of the step (`GivenSilence`), so nothing waits for it, and what follows is heard whole.
    @Test func theLastWordsAreThereAtThePause() async throws {
        let us = try await Self.utterances("Find three good places for lunch. [[slnc 900]] After that open the calendar. [[slnc 900]] Then read the news about trains.")
        #expect(us.count == 3)
        for u in us { #expect(u.catchUp < 0.15, "the words came \(u.catchUp) s after the pause") }
        let heard = us.map { $0.text.lowercased() }
        for (i, word) in ["lunch", "calendar", "trains"].enumerated() where i < heard.count { #expect(heard[i].contains(word), "\(word) is missing") }
        // Times are the microphone's, whatever the recogniser was given.
        for (a, b) in zip(us, us.dropFirst()) { #expect(b.start >= a.end - 0.05 && b.end > b.start) }
    }

    /// Replayed speech: every partial's words carry an end time, in order, inside the audio heard.
    @Test func partialsCarryWordTimes() async throws {
        let events = try await Self.events("Open Safari and find the cheapest flight to Goa.")
        let partials = events.compactMap { if case .partial(let p) = $0 { p } else { nil } }
        #expect(!partials.isEmpty)
        for p in partials {
            let words = p.text.split(separator: " ")
            #expect(p.wordEnds.count == words.count, "\(p.text)")
            #expect(p.wordEnds == p.wordEnds.sorted(), "\(p.text)")
            #expect(p.finalizedWords <= words.count)
            #expect((p.wordEnds.last ?? 0) <= p.audioTime + 0.01)
        }
        // Audio time moves forward from one partial to the next.
        let times = partials.map(\.audioTime)
        #expect(times == times.sorted())
    }

    @Test func twoSentencesWithALongPauseAreTwo() async throws {
        let us = try await Self.utterances("Open Safari. [[slnc 2200]] Then open Mail.")
        #expect(us.count == 2)
    }
}

/// Partials carry timing (realtime plan W2a).
@Suite("Ear partials")
struct EarPartialTests {
    func segmenter() -> UtteranceSegmenter {
        var s = UtteranceSegmenter()
        s.speechStarted(at: 0)
        s.recognized(final: [TimedWord("open", 0, 0.3), TimedWord("Safari", 0.3, 0.8)], through: 0.9)
        s.recognized(volatile: [TimedWord("and", 0.9, 1.0)], through: 1.0)
        return s
    }

    @Test func theNewRecogniserMarksFinalWords() {
        let p = Ear.timedPartial(segmenter(), audioTime: 1.1, legacy: false)
        #expect(p.finalizedWords == 2)
        #expect(p.wordEnds == [0.3, 0.8, 1.0])
    }

    @Test func theOlderRecogniserHasNoFinalWordsMidSpeech() {
        let p = Ear.timedPartial(segmenter(), audioTime: 1.1, legacy: true)
        #expect(p.text == "open Safari and")
        #expect(p.finalizedWords == 0)
        #expect(p.wordEnds == [0.3, 0.8, 1.0])
    }
}
