import FastyCore
import Foundation
import FoundationModels

/// The Gate's one question on Apple's on-device model (final plan 4.2): a label, not a
/// number, under a 300 ms budget. Speech never leaves the Mac. Nil from `make()` when Apple
/// Intelligence is off or the model is not ready; the Gate then uses its rules only.
public final class OnDeviceGateClassifier: GateClassifier, @unchecked Sendable {
    @Generable
    struct Output {
        @Guide(description: "Is the speaker talking to the assistant Fasty (not to another person, a meeting, or reading aloud)?", .anyOf(["yes", "likely", "no"]))
        var forFasty: String
    }

    public static var availabilityNote: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "On-device model ready."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to use the on-device model."
        case .unavailable(.deviceNotEligible): return "This Mac cannot run Apple's on-device model."
        case .unavailable(.modelNotReady): return "Apple's on-device model is still downloading."
        case .unavailable: return "Apple's on-device model is not available."
        }
    }

    /// Past this the Gate uses its rules alone (plan 4.4).
    static let budgetMs = 300

    public static func make() -> OnDeviceGateClassifier? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        return OnDeviceGateClassifier()
    }

    public func classify(_ input: GateModelInput) async -> ForFasty? {
        let session = LanguageModelSession(instructions: GateModelInput.instructions)
        let prompt = input.render()
        let work = Task { () -> ForFasty? in
            guard let r = try? await session.respond(to: prompt, generating: Output.self, options: GenerationOptions(temperature: 0)) else { return nil }
            return r.content.forFasty == "yes" ? .yes : r.content.forFasty == "likely" ? .likely : .no
        }
        let timeout = Task {
            try? await Task.sleep(for: .milliseconds(Self.budgetMs))
            work.cancel()
        }
        let out = await work.value
        timeout.cancel()
        return out
    }
}
