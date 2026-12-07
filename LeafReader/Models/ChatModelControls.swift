import Foundation

struct ChatReasoningEffort: Hashable, Identifiable {
    let rawValue: String

    static let none = Self(rawValue: "none")
    static let minimal = Self(rawValue: "minimal")
    static let low = Self(rawValue: "low")
    static let medium = Self(rawValue: "medium")
    static let high = Self(rawValue: "high")
    static let xhigh = Self(rawValue: "xhigh")
    static let max = Self(rawValue: "max")

    var id: String { rawValue }
    var title: String { self == .xhigh ? "XHigh" : rawValue.capitalized }
}

/// A chat-compatible URL alone does not identify a model's request contract.
/// Only send these optional fields to the endpoints and model IDs documented
/// to accept them. The settings form uses the same capabilities as the wire.
struct ChatModelControls {
    // Product policy. Fast is an explicit opt-in wherever the provider offers it.
    static let offersPaidFast = true

    let provider: ChatProviderKind
    let profile: ChatProfile
    var subscriptionTiers: [String] = []
    var subscriptionEfforts: [String]?

    private var endpoint: URL? { try? profile.validatedURL() }
    private var model: String { profile.model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var claude: Bool { matchesEndpoint("api.anthropic.com", paths: ["/v1/messages"]) }
    private var openAI: Bool {
        provider == .chatGPT || (!profile.legacyTokenLimit && matchesEndpoint("api.openai.com", paths: ["/v1/chat/completions"]))
    }
    var deepSeek: Bool {
        provider == .chatCompletions && matchesEndpoint("api.deepseek.com", paths: ["/chat/completions", "/v1/chat/completions"])
    }

    var availableEfforts: [ChatReasoningEffort] {
        switch provider {
        case .anthropic:
            return claude ? claudeEfforts : []
        case .chatCompletions:
            // https://api-docs.deepseek.com/api/create-chat-completion/
            if deepSeek && ["deepseek-flash", "deepseek-v4-flash", "deepseek-v4-pro"].contains(model) {
                return [.none, .low, .high, .max]
            }
            return openAI ? openAIEfforts : []
        case .chatGPT:
            if let subscriptionEfforts {
                var seen = Set<String>()
                return subscriptionEfforts.filter { !$0.isEmpty && seen.insert($0).inserted }.map(ChatReasoningEffort.init)
            }
            return openAIEfforts
        }
    }

    var effort: ChatReasoningEffort? {
        availableEfforts.first { $0.rawValue == profile.reasoningEffort }
    }

    var anthropicThinking: [String: Any]? {
        guard provider == .anthropic, effort != nil else { return nil }
        if modelMatches(["claude-opus-4-5"], datePattern: Self.claudeDate) {
            guard profile.maxOutputTokens > 1024 else { return nil }
            return ["type": "enabled", "budget_tokens": max(1024, profile.maxOutputTokens / 2)]
        }
        // These models default to off or Leaf overrides their default. Current
        // always-thinking models need no extra field.
        if modelMatches(Self.claudeOptInThinking, datePattern: Self.claudeDate) { return ["type": "adaptive"] }
        return nil
    }

    var fast: (parameter: String, value: String)? {
        guard Self.offersPaidFast else { return nil }
        switch provider {
        case .anthropic:
            if claude && modelMatches(Self.claudeFastModels, datePattern: Self.claudeDate) { return ("speed", "fast") }
        case .chatCompletions:
            if openAI && modelMatches(Self.openAIFastModels, datePattern: Self.openAIDate) { return ("service_tier", "fast") }
        case .chatGPT:
            // Only the signed-in account's model catalog can advertise its tier.
            // API-key offerings and Codex app plans do not establish access here.
            if let tier = subscriptionTiers.first(where: { $0 == "priority" || $0 == "fast" }) { return ("service_tier", tier) }
        }
        return nil
    }

    private func matchesEndpoint(_ host: String, paths: Set<String>) -> Bool {
        guard let endpoint, endpoint.host?.lowercased() == host, endpoint.port == nil || endpoint.port == 443 else { return false }
        return paths.contains(endpoint.path)
    }

    private func modelMatches(_ models: Set<String>, datePattern: String) -> Bool {
        models.contains(modelID(without: datePattern))
    }
    private func modelID(without datePattern: String) -> String {
        model.replacingOccurrences(of: datePattern, with: "", options: .regularExpression)
    }
    private static let claudeDate = #"-[0-9]{8}$"#
    private static let openAIDate = #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#

    // https://platform.claude.com/docs/en/build-with-claude/effort
    private var claudeEfforts: [ChatReasoningEffort] {
        switch modelID(without: Self.claudeDate) {
        case "claude-fable-5", "claude-fable-5-1", "claude-fable-5-2",
             "claude-mythos-5", "claude-mythos-5-1", "claude-mythos-5-2",
             "claude-opus-4-7", "claude-opus-4-8", "claude-opus-5", "claude-opus-5-5",
             "claude-sonnet-5", "claude-sonnet-5-5", "claude-haiku-5-5":
            [.low, .medium, .high, .xhigh, .max]
        case "claude-mythos-preview", "claude-opus-4-6", "claude-sonnet-4-6":
            [.low, .medium, .high, .max]
        case "claude-opus-4-5":
            [.low, .medium, .high]
        default:
            []
        }
    }
    private static let claudeOptInThinking: Set<String> = [
        "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8", "claude-sonnet-4-6", "claude-haiku-5-5"
    ]
    // https://platform.claude.com/docs/en/build-with-claude/fast-mode
    private static let claudeFastModels: Set<String> = ["claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5-5"]

    // https://developers.openai.com/api/docs/models/all
    private var openAIEfforts: [ChatReasoningEffort] {
        switch modelID(without: Self.openAIDate) {
        case "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-astra":
            [.low, .medium, .high, .xhigh, .max]
        case "gpt-6.1-terra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna":
            [.none, .low, .medium, .high, .xhigh, .max]
        case "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano", "gpt-5.2":
            [.none, .low, .medium, .high, .xhigh]
        case "gpt-5.1":
            [.none, .low, .medium, .high]
        case "gpt-5", "gpt-5-mini", "gpt-5-nano":
            [.minimal, .low, .medium, .high]
        case "o3", "o4-mini":
            [.low, .medium, .high]
        case "gpt-5.5-pro", "gpt-5.4-pro", "gpt-5.2-pro":
            provider == .chatGPT ? [.medium, .high, .xhigh] : []
        case "gpt-5-pro" where provider == .chatGPT:
            [.high]
        default:
            []
        }
    }
    // https://developers.openai.com/api/docs/guides/fast-mode
    // https://developers.openai.com/api/docs/pricing
    private static let openAIFastModels: Set<String> = [
        "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra",
        "gpt-6-luna", "gpt-6-sol", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"
    ]
}
