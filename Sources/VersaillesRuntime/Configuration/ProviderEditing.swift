import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// What Settings works out before a provider is saved, the same on every system: what a key can still do, what each model
/// needs, which models an account has. It asks the service when it has to, and stores nothing.
public struct ProviderEditing: Sendable {
    public var configuration: ProvidersConfiguration
    /// Why some entries do not work, from the last time they were built.
    public var issues: [ProviderBuildIssue]
    private let secrets: any SecretStore
    private let transport: any HTTPTransport

    public init(
        configuration: ProvidersConfiguration, issues: [ProviderBuildIssue] = [], secrets: any SecretStore, transport: any HTTPTransport
    ) {
        (self.configuration, self.issues, self.secrets, self.transport) = (configuration, issues, secrets, transport)
    }

    // MARK: - One key, two uses

    /// Of several entries of the service, a new use reads the key of one that works, not of one without a key.
    /// `chosen` comes first when it works.
    public func entry(
        turningOn use: SharedKeyService.Use, of service: SharedKeyService, model: String? = nil, withKeyOf chosen: ConfiguredProvider? = nil,
        ownKey: Bool = false, plan: OpenCodePlan? = nil
    ) -> ConfiguredProvider {
        let working = ((chosen.map { [$0] } ?? []) + configuration.providers).first { entry in
            entry.enabled && entry.sharedKeyService == service && !issues.contains { $0.providerID == entry.id }
        }
        return configuration.entry(turningOn: use, of: service, model: model, workingKey: working?.secretRef, ownKey: ownKey, plan: plan)
    }

    /// The entry above with a model that the account of its key has.
    public func working(
        _ use: SharedKeyService.Use, of service: SharedKeyService, withKeyOf chosen: ConfiguredProvider? = nil
    ) async throws -> ConfiguredProvider {
        var entry = entry(turningOn: use, of: service, withKeyOf: chosen)
        if let plan = entry.openCodePlan, let models = await openCodeModels(for: entry, key: nil) {
            guard let name = models.suggestion(for: entry) else { throw UnsuitableModel(group: use.group, plan: plan) }
            entry.model = name
        }
        return entry
    }

    /// The service of a text model already working whose key could decide too, while no decision key is saved.
    public var writerThatCanDecide: SharedKeyService? {
        SharedKeyService.allCases.first { service in
            configuration.missingUses(of: service) == [.decision] && configuration.providers.contains { entry in
                entry.enabled && entry.sharedKeyService == service && !issues.contains { $0.providerID == entry.id }
            }
        }
    }

    /// One that is saved and cannot be read is not missing.
    public var decisionKeyUnreadable: Bool {
        configuration.providers.contains { entry in
            entry.effectiveKind == .decision && issues.contains { $0.providerID == entry.id && $0.secretAccessProblem != nil }
        }
    }

    // MARK: - Gemini, whose two entries read one saved key

    private var geminiWriter: ConfiguredProvider? {
        let key = ConfiguredProvider.geminiDecision().secretRef
        return configuration.providers.first { $0.type == .gemini && $0.secretRef == key }
    }

    public var geminiAlsoWrites: Bool { geminiWriter?.enabled == true }

    /// The entry that writes with the key of the one that decides.
    public var geminiForWriting: ConfiguredProvider {
        var writer = geminiWriter
            ?? .gemini(priority: ProvidersConfiguration.nextReservePriority(in: .text, configuration: configuration))
        writer.enabled = true
        return writer
    }

    // MARK: - The key of a service, before it is saved

    public func hasSavedKey(for preset: ConfiguredProvider, of service: SharedKeyService) async -> Bool {
        let use = SharedKeyService.Use.allCases.first { $0.group == preset.functionGroup } ?? .decision
        let entry = entry(turningOn: use, of: service)
        guard configuration.mayUseSavedKey(entry), let ref = entry.secretRef else { return false }
        return ((try? await secrets.secret(for: ref))?.reveal().isEmpty == false)
    }

    // MARK: - What an account has

    /// Reads the pasted key, or the saved one only when `entry` may use it.
    public func openCodeTester(for entry: ConfiguredProvider, key: Secret?, timeout: Duration = .seconds(10)) -> ProviderConnectionTester {
        let store: any SecretStore = key == nil && configuration.mayUseSavedKey(entry)
            ? secrets : DraftSecret(reference: entry.secretRef, value: key)
        return ProviderConnectionTester(secretStore: store, transport: transport, timeout: timeout)
    }

    /// The models of this key's account, or nil when the list cannot be read.
    public func openCodeModels(for entry: ConfiguredProvider, key: Secret?) async -> [ProviderModelInfo]? {
        guard case let .loaded(models) = await openCodeTester(for: entry, key: key, timeout: .seconds(3)).catalog(for: entry) else { return nil }
        return models
    }

    /// The models to choose from for `entry`, saved or not. A key typed now is `key`; a saved one is only read for the address it is of.
    public func models(for entry: ConfiguredProvider, key: Secret?) async -> ModelListResult {
        if entry.sharedKeyService == .openCode {
            return await openCodeTester(for: entry, key: key).listModels(for: entry)
        }
        let isSaved = configuration.providers.contains { $0.id == entry.id && $0.baseURL == entry.baseURL }
        // A second use of a service reads the key saved for the first, at the same host.
        let sharesKey = entry.sharedKeyService != nil && configuration.mayUseSavedKey(entry)
        // A new endpoint has no right to a previously stored credential.
        let store: any SecretStore = key == nil && (isSaved || sharesKey) ? secrets : DraftSecret(reference: entry.secretRef, value: key)
        return await ProviderConnectionTester(secretStore: store, transport: transport).listModels(for: entry)
    }

    /// The entries with the route and the capabilities of their models. OpenCode's list says both; when it cannot
    /// be read, the name decides.
    public func fitted(_ entries: [ConfiguredProvider], key: Secret?) async throws -> [ConfiguredProvider] {
        struct Account: Hashable { let plan: OpenCodePlan, ref: SecretRef? }
        var lists: [Account: [ProviderModelInfo]?] = [:]
        var result: [ConfiguredProvider] = []
        for entry in entries {
            guard let plan = entry.openCodePlan else {
                result.append(entry.fitted())
                continue
            }
            if configuration.providers.contains(where: {
                $0.id == entry.id && $0.model == entry.model && $0.baseURL == entry.baseURL
            }) {
                result.append(entry)
                continue
            }
            let account = Account(plan: plan, ref: entry.secretRef)
            if lists[account] == nil { lists[account] = .some(await openCodeModels(for: entry, key: key)) }
            let models = lists[account] ?? nil
            let info = models?.first { $0.id == entry.model }
            if let info, !info.serves(entry) { throw UnsuitableModel(model: entry.model, group: entry.functionGroup) }
            if models != nil, info == nil, plan == .go { throw UnsuitableModel(model: entry.model, group: entry.functionGroup, plan: .go) }
            result.append(entry.fitted(to: info))
        }
        return result
    }

    /// `entry` and whoever shares its key, paid the way the new key's account pays.
    public func following(_ key: Secret, in entry: ConfiguredProvider) async -> [ConfiguredProvider] {
        guard let account = await openCodeTester(for: entry, key: key).openCodeAccount(for: entry) else { return [entry] }
        let others = configuration.providers.filter {
            $0.id != entry.id && $0.secretRef == entry.secretRef && $0.openCodePlan != nil && $0.openCodePlan != account.plan
        }.map { $0.paid(by: account.plan) }
        let first = entry.paid(by: account.plan)
        guard !others.isEmpty, let models = await openCodeModels(for: first, key: key) else { return [first] + others }
        // The person is not looking at these: a model the account does not have gives way to one it has.
        return [first] + others.map { other in
            guard let name = models.suggestion(for: other) else { return other }
            var copy = other
            copy.model = name
            return copy
        }
    }

    // MARK: - Another provider

    /// What there is to add: a plan has one entry, and a service whose key does everything it can is not offered again.
    public var newProviderChoices: [NewProvider] {
        NewProvider.allCases.filter { kind in
            if kind == .openCode { return !configuration.missingUses(of: .openCode).isEmpty }
            guard kind == .chatGPT || kind == .claudeCode else { return true }
            let type = kind.preset?.type
            return !configuration.providers.contains { $0.type == type }
        }
    }

    /// The entry of a new provider, the last reserve of its group. Not saved yet.
    public func newProvider(_ kind: NewProvider, title: String, address: String, name: String) throws -> ConfiguredProvider {
        var copy = configuration
        switch kind {
        case .claudeCode: return try copy.addClaudeCodeSubscription(model: name)
        case .chatGPT: return try copy.addChatGPTSubscription(model: name)
        case .openCode: return configuration.entry(turningOn: .text, of: .openCode, model: name)
        case .quebraGalho: return try copy.addQuebraGalho(model: name)
        case .quebraGalhoAnthropic: return try copy.addQuebraGalhoAnthropic(model: name)
        case .openAI, .anthropic:
            guard let url = URL(string: address) else { throw VersaillesError.invalidInput("invalid base URL") }
            if kind == .openAI {
                return try copy.addOpenAICompatible(displayName: title, baseURL: url, model: name)
            }
            return try copy.addAnthropicCompatible(displayName: title, baseURL: url, model: name)
        }
    }
}

/// The key that was typed and not saved, for a test or a list before saving.
public struct DraftSecret: SecretStore {
    private let reference: SecretRef?
    private let value: Secret?

    public init(reference: SecretRef?, value: Secret?) { (self.reference, self.value) = (reference, value) }

    public func secret(for ref: SecretRef) async throws -> Secret? { reference == ref ? value : nil }
    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.unsupported("read only") }
    public func removeSecret(for ref: SecretRef) async throws { throw VersaillesError.unsupported("read only") }
}

/// A model that cannot do what the entry is for, or that the Go plan does not have on.
public struct UnsuitableModel: Error {
    /// Nil when nothing in the account's list serves.
    public var model: String?
    public let group: ProviderFunctionGroup
    /// Set when the account's list, and not the kind of model, is the reason.
    public var plan: OpenCodePlan?

    public init(model: String? = nil, group: ProviderFunctionGroup, plan: OpenCodePlan? = nil) {
        (self.model, self.group, self.plan) = (model, group, plan)
    }

    public var message: String { message() }

    public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard let model else {
            return group == .decision
                ? appText("Esta conta do OpenCode não tem nenhum modelo de decisão ligado. Ligue um em opencode.ai/console ou desligue “Usar para decidir”.", "This OpenCode account has no decision model turned on. Turn one on at opencode.ai/console or turn off “Use for deciding”.", preferredLanguages: preferredLanguages)
                : appText("Esta conta do OpenCode não tem nenhum modelo de texto que o Versailles saiba usar. Ligue um em opencode.ai/console ou desligue “Usar para escrever”.", "This OpenCode account has no text model that Versailles can use. Turn one on at opencode.ai/console or turn off “Use for writing”.", preferredLanguages: preferredLanguages)
        }
        if plan == .go {
            return appText("O modelo \(model) não está ligado no plano Go desta conta. Ligue-o em opencode.ai/console ou escolha um da lista.", "The model \(model) isn't turned on in this account's Go plan. Turn it on at opencode.ai/console or choose one from the list.", preferredLanguages: preferredLanguages)
        }
        return group == .decision
            ? appText("O modelo \(model) não serve para decidir. Escolha um da lista.", "The model \(model) doesn't work for deciding. Choose one from the list.", preferredLanguages: preferredLanguages)
            : appText("O modelo \(model) não funciona no Versailles. Escolha um da lista.", "The model \(model) doesn't work in Versailles. Choose one from the list.", preferredLanguages: preferredLanguages)
    }
}

/// What there is to add to the providers.
public enum NewProvider: String, CaseIterable, Sendable {
    case chatGPT, claudeCode, openCode, quebraGalho, quebraGalhoAnthropic, openAI, anthropic

    public var title: String { title(preferredLanguages: Locale.preferredLanguages) }

    public func title(preferredLanguages: [String]) -> String {
        func text(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: preferredLanguages) }
        return switch self {
        case .chatGPT: text("ChatGPT (seu plano)", "ChatGPT (your plan)")
        case .claudeCode: text("Claude (sua assinatura)", "Claude (your subscription)")
        case .openCode: "OpenCode"
        case .quebraGalho: "QuebraGalho"
        case .quebraGalhoAnthropic: text("QuebraGalho (formato Anthropic)", "QuebraGalho (Anthropic format)")
        case .openAI: text("Compatível com OpenAI", "OpenAI Compatible")
        case .anthropic: text("Compatível com Anthropic", "Anthropic Compatible")
        }
    }

    public var preset: ConfiguredProvider? {
        switch self {
        case .chatGPT: .chatGPTSubscription()
        case .claudeCode: .claudeCodeSubscription()
        case .openCode: .openCode()
        case .quebraGalho: .quebraGalho()
        case .quebraGalhoAnthropic: .quebraGalhoAnthropic()
        default: nil
        }
    }

    /// Set when one key of this provider both decides and writes.
    public var sharedKeyService: SharedKeyService? {
        switch self {
        case .openCode: .openCode
        case .quebraGalho: .quebraGalho
        default: nil
        }
    }
}
