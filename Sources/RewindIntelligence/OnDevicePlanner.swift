import Foundation
import FoundationModels

/// Plans with Apple's on-device model: free, private, offline.
public struct OnDevicePlanner: Planner {
    public let name = "On this Mac"

    public init() {}

    /// Nil when the model can be used; otherwise why not, in words.
    public static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This Mac can't run Apple's on-device model."
            case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings to use the on-device model."
            case .modelNotReady: return "Apple's on-device model is still downloading."
            @unknown default: return "Apple's on-device model isn't available."
            }
        }
    }

    public func plan(_ context: PlanContext) async throws -> PlanDraft {
        if let why = Self.unavailableReason { throw PlannerError.unavailable(why) }
        let session = LanguageModelSession(model: .default, instructions: PlannerPrompt.instructions)
        let response = try await session.respond(to: PlannerPrompt.prompt(context), generating: GeneratedPlan.self)
        let plan = response.content
        return PlanDraft(reply: plan.reply, steps: plan.steps.map { step in
            PlanDraft.Step(action: step.action, arguments: step.arguments.map { .init(name: $0.name, value: $0.value) })
        })
    }
}

@Generable
struct GeneratedPlan {
    @Guide(description: "One or two short sentences for the person: what will happen, or the answer to their question.")
    var reply: String
    @Guide(description: "Actions to run in order. Empty when the person only asked a question or nothing fits.")
    var steps: [GeneratedStep]
}

@Generable
struct GeneratedStep {
    @Guide(description: "An action id from the Actions list, exactly as written, e.g. clip.make")
    var action: String
    @Guide(description: "The action's arguments as name and value pairs; leave out optional ones you don't need.")
    var arguments: [GeneratedArgument]
}

@Generable
struct GeneratedArgument {
    @Guide(description: "Argument name from the Actions list.")
    var name: String
    @Guide(description: "Its value as text, e.g. 00:01:02:00 or Goal or true.")
    var value: String
}
