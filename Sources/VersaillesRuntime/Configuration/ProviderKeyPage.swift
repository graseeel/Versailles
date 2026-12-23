import Foundation

/// The public page where a person creates the API key of a provider.
public enum ProviderKeyPage: Sendable {
    /// Each address is the one the provider's own documentation gives for creating a key.
    private static let pages: [String: String] = [
        "api.typesafe.ai": "https://console.typesafe.ai/keys",
        "generativelanguage.googleapis.com": "https://aistudio.google.com/apikey",
        "api.anthropic.com": "https://platform.claude.com/settings/keys",
        "api.openai.com": "https://platform.openai.com/api-keys",
        "openrouter.ai": "https://openrouter.ai/settings/keys",
        "api.quebragalho.dev": "https://app.quebragalho.dev/api-keys",
        "opencode.ai": "https://opencode.ai/console",
    ]

    /// Nil for a provider that takes no key, and for an address typed by the person that is none of these.
    public static func url(for entry: ConfiguredProvider) -> URL? {
        guard entry.secretRef != nil, entry.type != .chatGPTSubscription, entry.type != .claudeCodeSubscription,
              let host = entry.baseURL?.host?.lowercased() else { return nil }
        return pages[host].flatMap(URL.init(string:))
    }
}
