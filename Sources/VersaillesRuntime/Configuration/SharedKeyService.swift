import Foundation
import VersaillesCore
import VersaillesProviders

/// The wire format of a text model, by the name OpenCode's list gives it.
public enum TextModelRoute: String, Hashable, Codable, Sendable {
    case messages
    case chatCompletions = "chat-completions"
}

/// What pays for an OpenCode call. The same key serves both; the address says which one is used.
public enum OpenCodePlan: String, CaseIterable, Hashable, Sendable {
    case balance, go

    private var root: String { self == .go ? "https://opencode.ai/inference/go" : "https://opencode.ai/inference" }

    // Invariant: compile-time URL literals.
    var decisions: URL { URL(string: root + "/systemone/v1")! }
    var messages: URL { URL(string: root + "/anthropic")! }
    var chat: URL { URL(string: root + "/openai/v1")! }
    /// Without a key it answers with everything; with one, Go leaves out what the person turned off in the account.
    var models: URL { URL(string: root + "/v1/models")! }
    /// Only a key with the Go plan gets a 200 here.
    static let goUsage = URL(string: "https://opencode.ai/inference/go/v1/usage")!

    /// The one of messages is also typed with the `/v1` the others end in; the request comes out the same.
    var addresses: [URL] { [decisions, messages, messages.appending(path: "v1"), chat] }
}

/// A service where one key both decides and writes. Each use is its own entry; both read the same saved key.
public enum SharedKeyService: String, CaseIterable, Hashable, Sendable {
    case openCode = "opencode"
    case quebraGalho = "quebragalho"

    public enum Use: CaseIterable, Hashable, Sendable {
        case decision, text

        public var group: ProviderFunctionGroup { self == .decision ? .decision : .text }
        public var other: Use { self == .decision ? .text : .decision }
    }

    public var displayName: String { self == .openCode ? "OpenCode" : "QuebraGalho" }
    public var secretRef: SecretRef { SecretRef(name: "provider.\(rawValue).apiKey") }
    /// The only host that receives the key.
    public var host: String { self == .openCode ? "opencode.ai" : "api.quebragalho.dev" }

    // Invariant: static compile-time URL literal.
    static let quebraGalhoAPI = URL(string: "https://api.quebragalho.dev/v1")!

    fileprivate var addresses: [URL] {
        switch self {
        case .openCode: OpenCodePlan.allCases.flatMap(\.addresses)
        case .quebraGalho: [Self.quebraGalhoAPI]
        }
    }

    public func preset(_ use: Use) -> ConfiguredProvider {
        switch (self, use) {
        case (.openCode, .decision): .openCodeDecision()
        case (.openCode, .text): .openCode()
        case (.quebraGalho, .decision): .quebraGalhoDecision()
        case (.quebraGalho, .text): .quebraGalho()
        }
    }
}

public extension ConfiguredProvider {
    /// OpenCode in the Decisão group: the Jev wire format at another address.
    static func openCodeDecision(model: String = "jev-1.16", priority: Int = 70) -> ConfiguredProvider {
        sharedKeyDecision(.openCode, address: OpenCodePlan.balance.decisions, model: model,
                          priority: priority, contextTokens: 64_000)
    }

    /// QuebraGalho in the Decisão group, over the key its text entry already uses.
    static func quebraGalhoDecision(model: String = "jev-1.14", priority: Int = 60) -> ConfiguredProvider {
        sharedKeyDecision(.quebraGalho, address: SharedKeyService.quebraGalhoAPI, model: model,
                          priority: priority, contextTokens: 32_000)
    }

    /// OpenCode in the Texto group. Its type and address follow the model (`fitted(to:)`).
    static func openCode(model: String = "claude-haiku-5-5", priority: Int = 85) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: SharedKeyService.openCode.rawValue),
            type: .anthropic,
            displayName: SharedKeyService.openCode.displayName,
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            baseURL: OpenCodePlan.balance.messages,
            model: model,
            secretRef: SharedKeyService.openCode.secretRef,
            limits: ProviderLimits(timeoutSeconds: 60)
        ).fitted()
    }

    private static func sharedKeyDecision(
        _ service: SharedKeyService, address: URL, model: String, priority: Int, contextTokens: Int
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: service.rawValue + "-decision"),
            type: .jev,
            displayName: service.displayName,
            capabilities: [],
            priority: priority,
            baseURL: address,
            model: model,
            secretRef: service.secretRef,
            limits: ProviderLimits(contextTokens: contextTokens, timeoutSeconds: 10)
        ).fitted()
    }

    /// The service at this entry's address, or nil for any other address.
    var sharedKeyService: SharedKeyService? {
        guard let address = baseURL.flatMap(ConfigurationValidator.normalizeBaseURL) else { return nil }
        return SharedKeyService.allCases.first { service in
            service.addresses.contains { ConfigurationValidator.normalizeBaseURL($0) == address }
        }
    }

    /// What pays for this OpenCode entry, by its address; nil for any other provider.
    var openCodePlan: OpenCodePlan? {
        guard let address = baseURL.flatMap(ConfigurationValidator.normalizeBaseURL) else { return nil }
        return OpenCodePlan.allCases.first { plan in
            plan.addresses.contains { ConfigurationValidator.normalizeBaseURL($0) == address }
        }
    }

    /// The same model and key, paid by `plan`. Other providers come back unchanged.
    func paid(by plan: OpenCodePlan) -> ConfiguredProvider {
        guard openCodePlan != nil else { return self }
        var copy = self
        copy.baseURL = type == .jev ? plan.decisions : type == .anthropic ? plan.messages : plan.chat
        return copy
    }

    /// True when no free request proves the key, only a real decision call.
    var needsPaidTest: Bool { type == .jev && sharedKeyService == nil }

    /// This entry as its model needs it: what a decision model takes, and how an OpenCode text model is spoken to.
    /// `info` comes from the service's list; without it the name decides. Other providers come back unchanged.
    func fitted(to info: ProviderModelInfo? = nil) -> ConfiguredProvider {
        guard let service = sharedKeyService else { return self }
        var copy = self
        if functionGroup == .decision {
            // The other decision models take an image in another format and have no box question.
            copy.capabilities = [.decisionNoul, .decisionChoice, .decisionScore, .textInput]
            if model.lowercased().hasPrefix("jev-") { copy.capabilities.formUnion([.decisionBox, .imageInput]) }
            return copy
        }
        guard service == .openCode, let plan = openCodePlan else { return self }
        let isClaude = model.lowercased().hasPrefix("claude-")
        copy.capabilities = [.textInput, .textGeneration, .streamingOutput]
        if info?.supportsImageInput ?? isClaude { copy.capabilities.insert(.imageInput) }
        switch info?.textRoute ?? (isClaude ? .messages : .chatCompletions) {
        case .messages:
            copy.type = .anthropic
            copy.baseURL = plan.messages
            copy.options["apiVersion"] = AnthropicGenerator.defaultAPIVersion
            copy.limits?.maxOutputTokens = AnthropicGenerator.defaultMaxOutputTokens
        case .chatCompletions:
            copy.type = .openAICompatible
            copy.baseURL = plan.chat
            copy.options["apiVersion"] = nil
            copy.limits?.maxOutputTokens = nil
        }
        return copy
    }

    /// Same scheme, host and port: where a key saved for one may also go for the other.
    func sharesOrigin(with other: ConfiguredProvider) -> Bool {
        guard let mine = baseURL.flatMap(ConfigurationValidator.normalizeBaseURL),
              let theirs = other.baseURL.flatMap(ConfigurationValidator.normalizeBaseURL) else { return false }
        return mine.scheme == theirs.scheme && mine.host == theirs.host && mine.port == theirs.port
    }
}

public extension ProviderModelInfo {
    /// Declared types that do not write, in the names used by the lists of compatible services.
    private static let kindsThatDoNotWrite: Set<String> = [
        "decision", "image", "video", "audio", "speech", "voice", "tts", "stt", "transcription", "realtime",
        "embedding", "embeddings", "rerank", "reranker", "moderation",
    ]

    /// Whether this model does what `entry` is for, by what the list declares about it.
    func serves(_ entry: ConfiguredProvider) -> Bool {
        let kind = kind?.lowercased()
        let service = entry.sharedKeyService
        switch entry.functionGroup {
        case .decision:
            return service == nil || kind == "decision"
        case .text:
            guard let service else { return kind.map { !Self.kindsThatDoNotWrite.contains($0) } ?? true }
            guard kind == nil || kind == "chat" || kind == "text" else { return false }
            // OpenCode answers its free text models only inside its own app.
            return service != .openCode || (textRoute != nil && !isFree)
        case .voice:
            return true
        }
    }
}

public extension [ProviderModelInfo] {
    /// The model an entry of a shared key service starts with: the one it has, if this list offers it, or one that
    /// serves, the fast ones first by their names. Nil when nothing in the list serves.
    func suggestion(for entry: ConfiguredProvider) -> String? {
        let useful = filter { $0.serves(entry) }.map(\.id)
        if useful.contains(entry.model) { return entry.model }
        for word in entry.functionGroup == .decision ? ["jev"] : ["haiku", "flash", "fast", "mini"] {
            // Whole words: "mini" is not in "gemini".
            if let match = useful.first(where: { $0.lowercased().split(separator: "-").contains { $0 == word } }) { return match }
        }
        return useful.first
    }
}

public extension ProvidersConfiguration {
    /// The uses of `service` that are not turned on yet.
    func missingUses(of service: SharedKeyService) -> [SharedKeyService.Use] {
        SharedKeyService.Use.allCases.filter { use in
            !providers.contains { $0.enabled && $0.sharedKeyService == service && $0.functionGroup == use.group }
        }
    }

    /// The entry that turns `use` of `service` on: the one that was turned off, or a new last reserve.
    /// Nothing is stored here. `workingKey`: the key a new entry reads, when one of the service is known to work.
    /// `ownKey`: the entry gets a reference no other provider has. `plan`: without one, OpenCode pays the way the
    /// other entries with the same key do.
    func entry(
        turningOn use: SharedKeyService.Use, of service: SharedKeyService, model: String? = nil, workingKey: SecretRef? = nil,
        ownKey: Bool = false, plan: OpenCodePlan? = nil
    ) -> ConfiguredProvider {
        var entry: ConfiguredProvider
        if let existing = providers.first(where: {
            !$0.enabled && $0.sharedKeyService == service && $0.functionGroup == use.group
        }) {
            entry = existing
            entry.enabled = true
        } else {
            entry = service.preset(use)
            entry.id = Self.uniqueID(base: entry.id.rawValue, in: self)
            entry.priority = Self.nextReservePriority(in: use.group, configuration: self)
            entry.secretRef = workingKey
            if !mayUseSavedKey(entry) { entry.secretRef = secretRef(for: service, as: entry) }
            let sameKey = ownKey ? nil : providers.first { $0.secretRef == entry.secretRef && $0.openCodePlan != nil }
            if let plan = sameKey?.openCodePlan { entry = entry.paid(by: plan) }
        }
        if ownKey { entry.secretRef = newSecretRef(for: service) }
        if let plan { entry = entry.paid(by: plan) }
        guard let model, model != entry.model else { return entry }
        entry.model = model
        return entry.fitted()
    }

    /// The key the service already uses here, or its own reference. One that another host uses is never taken.
    private func secretRef(for service: SharedKeyService, as entry: ConfiguredProvider) -> SecretRef {
        let inUse = providers.filter { $0.sharedKeyService == service }.compactMap(\.secretRef)
        let own = inUse.contains(service.secretRef) ? [service.secretRef] : inUse + [service.secretRef]
        if let free = own.first(where: { ref in
            providers.allSatisfy { $0.secretRef != ref || $0.sharesOrigin(with: entry) }
        }) { return free }
        return newSecretRef(for: service)
    }

    private func newSecretRef(for service: SharedKeyService) -> SecretRef {
        let id = Self.uniqueID(base: service.rawValue, in: self, avoidingSavedKeys: true)
        return SecretRef(name: "provider.\(id.rawValue).apiKey")
    }

    /// True when `entry` may use the key already saved under its reference: every entry that has it is at the same host.
    func mayUseSavedKey(_ entry: ConfiguredProvider) -> Bool {
        guard let ref = entry.secretRef else { return false }
        let owners = providers.filter { $0.secretRef == ref }
        return !owners.isEmpty && owners.allSatisfy { $0.sharesOrigin(with: entry) }
    }
}
