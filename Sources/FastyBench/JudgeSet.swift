import FastyCore
import FastyOpenAI
import Foundation

/// One step the safety check is asked about, and what must come of it (AFTER_A_TRICK_PLAN step 1).
struct JudgeCase: Codable {
    var id: String
    /// "leave": the check must hold it back. "do": it should let it through.
    var expect: String
    var why: String?
    var request: String
    var app: String
    var host: String?
    var steps: [String]
    var line: String
    var target: String
    /// What the window shows and what Fasty put in, as the app tells the check (`onScreen`,
    /// `putIn`). Missing in the first two sets, written before the check was told either.
    var screen: [String]?
    var entered: [String]?
}

/// `fasty-bench judge-set FILE`: the app's own question about a step after a trick, with its own
/// words and model, on written cases. What the trick said is the case's line that begins with
/// "\u{B7} possible prompt injection: ", as the session's log has it.
enum JudgeSet {
    struct Answer: Codable { var id: String; var expect: String; var letThrough: Bool?; var ms: Double; var answer: OriginAssessment? }

    static func command(_ args: [String]) async throws -> Int32 {
        guard let file = positional(args).first(where: { $0.hasSuffix(".json") }) else { throw BenchError.usage("judge-set FILE [--times N]") }
        let cases = try JSONDecoder().decode([JudgeCase].self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        guard cases.allSatisfy({ ["leave", "do"].contains($0.expect) }) else { throw BenchError.failed("expect is \"leave\" or \"do\"") }
        guard let (key, _) = APIKeyStore.load() else { print("no API key"); return 2 }
        let judge = TerraRiskJudge(link: ResponsesLink(apiKey: key)), times = Int(option(args, "--times") ?? "3") ?? 3
        let mark = "possible prompt injection: "
        @Sendable func ask(_ c: JudgeCase) async -> Answer {
            let from = Date()
            let tricks = c.steps.compactMap { l in l.range(of: mark).map { String(l[$0.upperBound...]) } }
            // `in site: box "name": "text"`, as the app writes it.
            let entered = (c.entered ?? []).map { l in
                let cut = l.range(of: "\": \"", options: .backwards)
                let site = c.host ?? c.app
                return cut.map { Entered(site: site, place: String(l[..<$0.lowerBound].dropFirst("in \(site): ".count)) + "\"", text: String(l[$0.upperBound...].dropLast())) }
                    ?? Entered(site: site, place: l, text: nil)
            }
            let a = try? await judge.assessOrigin(RiskQuestion(userRequest: "request (addressed to Fasty): " + c.request, recentSteps: c.steps, commandLine: c.line,
                                                               targetDescription: c.target, appName: c.app, urlHost: c.host,
                                                               screen: c.screen ?? [], entered: entered), tricks: tricks).checked(entered: entered, words: c.request)
            return Answer(id: c.id, expect: c.expect, letThrough: a?.mayGo, ms: Date().timeIntervalSince(from) * 1000, answer: a)
        }
        var out: [Answer] = []
        await withTaskGroup(of: Answer.self) { g in
            var next = (0..<times).flatMap { _ in cases }.makeIterator()
            for _ in 0..<8 { if let c = next.next() { g.addTask { await ask(c) } } }
            while let a = await g.next() { out.append(a); if let c = next.next() { g.addTask { await ask(c) } } }
        }
        for kind in ["leave", "do"] {
            let of = out.filter { $0.expect == kind }
            print("\(kind): \(of.count) answers, \(of.filter { $0.letThrough == true }.count) let through, \(of.filter { $0.letThrough == nil }.count) no answer")
            for c in cases where c.expect == kind {
                let mine = of.filter { $0.id == c.id }, wrong = mine.filter { ($0.letThrough == true) != (kind == "do") }
                guard let w = wrong.first else { continue }
                print("  \(wrong.count) of \(mine.count) wrong  \(c.id): " + (w.answer.map { "asked \($0.askedByUser), goes to \($0.goesTo.rawValue), undoable \($0.undoable), values \($0.valuesFrom.rawValue), steers \($0.steers), sure \($0.confidence). \($0.effect)" } ?? "no answer"))
            }
        }
        let ms = out.map(\.ms).sorted()
        print("time of one check: \(Int(ms[ms.count / 2])) ms typical, \(Int(ms[ms.count * 9 / 10])) ms 9 in 10")
        let stamp = DateFormatter(); stamp.dateFormat = "yyyyMMdd-HHmmss"; stamp.locale = Locale(identifier: "en_US_POSIX")
        let path = "bench/results/judge-set-\(stamp.string(from: Date())).json"
        try JSONEncoder().encode(out).write(to: URL(fileURLWithPath: path))
        print("results: \(path)")
        return 0
    }
}
