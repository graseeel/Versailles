// PORT: an older form of `VersaillesWindows/WindowsProviderForm.swift`, until Linux has what that one asks of the system.
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The provider in Settings: its fields, the saved entry they come from and what saving them changes.
///
/// `providers.json` is a list that can be longer than this window shows. What it does not show stays as it is.
struct WindowsProviderForm: Equatable, Sendable {
    /// A provider the person can choose.
    struct Kind: Sendable {
        /// What `provider.type` carries. The name of a saved key depends on it, so it never changes.
        let label: String
        let portuguese: String
        let english: String
        /// The entry of who never changed anything: its address, its model and where its key is.
        let entry: ConfiguredProvider
        let hasAddress: Bool
        let hasKey: Bool
        /// The one whose key also decides.
        let service: SharedKeyService?

        init(_ label: String, pt: String? = nil, en: String? = nil, _ entry: ConfiguredProvider, hasAddress: Bool = true, hasKey: Bool = true,
             service: SharedKeyService? = nil) {
            (self.label, portuguese, english) = (label, pt ?? label, en ?? pt ?? label)
            (self.entry, self.hasAddress, self.hasKey, self.service) = (entry, hasAddress, hasKey, service)
        }

        /// One the app has no entry ready for.
        init(_ label: String, _ type: ConfiguredProviderType, address: String? = nil, key: String? = nil) {
            self.init(label, pt: ConfiguredProviderType(rawValue: label)?.defaultDisplayName, ConfiguredProvider(
                id: ProviderID(rawValue: "primary"), type: type,
                capabilities: type == .jev ? [.decisionChoice, .decisionNoul] : [.textInput, .imageInput, .textGeneration, .streamingOutput],
                priority: 0, baseURL: address.flatMap(URL.init(string:)), model: "",
                secretRef: SecretRef(name: key ?? "provider.\(type.rawValue.lowercased()).apikey")))
        }
    }

    static let kinds = [
        Kind("QuebraGalho", .quebraGalho(priority: 85), service: .quebraGalho),
        Kind("QuebraGalho (Anthropic)", pt: "QuebraGalho (formato Anthropic)", en: "QuebraGalho (Anthropic format)", .quebraGalhoAnthropic(priority: 84),
             service: .quebraGalho),
        Kind("OpenCode", .openCode(priority: 85), hasAddress: false, service: .openCode),
        Kind("OpenCode (Plano Go)", en: "OpenCode (Go plan)", .openCode(priority: 85).paid(by: .go), hasAddress: false, service: .openCode),
        Kind("openAICompatible", .openAICompatible, address: "https://api.openai.com/v1"),
        Kind("anthropic", .anthropic, address: "https://api.anthropic.com"),
        Kind("gemini", .gemini),
        Kind("jev", .jev),
        Kind("OpenRouter", .openAICompatible, address: "https://openrouter.ai/api/v1", key: "provider.openrouter.apiKey"),
        Kind("Claude (assinatura)", pt: "Claude (sua assinatura)", en: "Claude (your subscription)", .claudeCodeSubscription(model: "sonnet", priority: 85),
             hasAddress: false, hasKey: false),
    ]

    enum Problem: Error { case noModel, model, address }

    private(set) var label = kinds[0].label
    var model = kinds[0].entry.model
    var address = kinds[0].entry.baseURL?.absoluteString ?? ""
    /// The key also pays for the decisions, at the `service` it is for.
    var decides = false
    /// Typed and not saved yet. A saved one never comes here.
    var key = ""
    /// The saved entry the fields come from.
    private(set) var saved: ConfiguredProvider?

    init() {}

    /// The fields of what is saved.
    init(_ configuration: ProvidersConfiguration) {
        guard let entry = Self.current(in: configuration) else { return }
        saved = entry
        label = Self.label(of: entry)
        model = entry.model
        address = kind.hasAddress ? entry.baseURL?.absoluteString ?? "" : ""
        decides = service.map { service in configuration.providers.contains { Self.pays($0, service) } } ?? false
    }

    var kind: Kind { Self.kinds.first { $0.label == label } ?? foreign ?? Self.kinds[0] }

    /// The ones to choose from, with the saved one when it is none of them.
    var choices: [Kind] { Self.kinds + (foreign.map { [$0] } ?? []) }

    /// Of a list made elsewhere: here only its model changes.
    private var foreign: Kind? {
        guard let saved, !Self.kinds.contains(where: { $0.label == Self.label(of: saved) }) else { return nil }
        return Kind(Self.label(of: saved), pt: saved.type.defaultDisplayName, saved, hasAddress: false, hasKey: false)
    }

    /// Another provider, with its address and its model, or the saved ones when it is the saved provider. What the person
    /// wrote now stays; what was saved for one never goes to another, or the key of this one would go to the address of that one.
    mutating func choose(_ other: String) {
        guard other != label, let next = choices.first(where: { $0.label == other }) else { return }
        let known = Self.kinds.map(\.entry) + (saved.map { [$0] } ?? [])
        let entry = saved.flatMap { Self.label(of: $0) == other ? $0 : nil } ?? next.entry
        if address.isEmpty || known.contains(where: { $0.baseURL?.absoluteString == address }) {
            address = next.hasAddress ? entry.baseURL?.absoluteString ?? "" : ""
        }
        if model.isEmpty || known.contains(where: { $0.model == model }) { model = entry.model }
        label = other
        key = "" // it is of the other one
    }

    // MARK: - What is saved

    /// The text provider the app uses first, or the one for decisions when there is only that.
    static func current(in configuration: ProvidersConfiguration) -> ConfiguredProvider? {
        let on = configuration.providers.filter(\.enabled)
        let texts = on.filter { $0.functionGroup == .text }
        return texts.first { entry in texts.allSatisfy { $0.priority <= entry.priority } }
            ?? on.first { $0.functionGroup == .decision && $0.sharedKeyService == nil }
    }

    static func label(of entry: ConfiguredProvider) -> String {
        let host = entry.baseURL?.host?.lowercased()
        switch entry.type {
        case _ where entry.openCodePlan == .go: return "OpenCode (Plano Go)"
        case _ where entry.openCodePlan == .balance: return "OpenCode"
        case .openAICompatible where entry.id.rawValue == "quebragalho" || host == SharedKeyService.quebraGalho.host: return "QuebraGalho"
        case .anthropic where entry.id.rawValue == "quebragalho-anthropic" || host == SharedKeyService.quebraGalho.host: return "QuebraGalho (Anthropic)"
        case .claudeCodeSubscription: return "Claude (assinatura)"
        // A key saved before this name existed is under the general one, and stays there.
        case .openAICompatible where host == "openrouter.ai" && entry.secretRef.map { $0.name == "provider.openrouter.apiKey" } ?? true: return "OpenRouter"
        default: return entry.type.rawValue
        }
    }

    /// The service this key also decides at. With a server of the person's own there is none: the key is not for the service.
    var service: SharedKeyService? {
        Self.server(try? url(for: kind.entry.type)) == Self.server(kind.entry.baseURL) ? kind.service : nil
    }

    /// The entry that decides with the key of `service`.
    private static func pays(_ entry: ConfiguredProvider, _ service: SharedKeyService) -> Bool {
        entry.enabled && entry.functionGroup == .decision && entry.sharedKeyService == service
    }

    /// Where its key is, or will be.
    func secretRef(in configuration: ProvidersConfiguration) -> SecretRef? {
        guard kind.hasKey else { return nil }
        return Self.current(in: configuration).flatMap { Self.label(of: $0) == label ? $0.secretRef : nil } ?? kind.entry.secretRef
    }

    /// The key under `ref` was typed for the server these fields are about. One typed for a server never goes to another.
    /// `address`: where it was typed for, when no entry has it any more. Without knowing that, it goes nowhere.
    func mayUse(_ ref: SecretRef, in configuration: ProvidersConfiguration, typedFor address: String?) -> Bool {
        guard let here = try? Self.server(url(for: kind.entry.type)) else { return false }
        let owners = configuration.providers.filter { $0.secretRef == ref }.map { Self.server($0.baseURL) }
        return owners.isEmpty ? address.map { Self.server(URL(string: $0)) } == here : owners.allSatisfy { $0 == here }
    }

    /// Its scheme, host and port. Empty for the one the app knows by itself.
    private static func server(_ url: URL?) -> String {
        guard let url = url.flatMap(ConfigurationValidator.normalizeBaseURL) else { return "" }
        return "\(url.scheme ?? "")://\(url.host ?? ""):\(url.port ?? 0)"
    }

    private func entry(over old: ConfiguredProvider?, hasKey: Bool) throws(Problem) -> ConfiguredProvider {
        var entry = old ?? kind.entry
        entry.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if entry.model.isEmpty { throw .noModel }
        if kind.hasAddress { entry.baseURL = try url(for: entry.type) }
        if kind.hasKey {
            // At the same server its reference stays, even to a key that is not found: that is what the app then says.
            let stays = old.flatMap { Self.server($0.baseURL) == Self.server(entry.baseURL) ? $0.secretRef : nil }
            entry.secretRef = stays ?? (hasKey ? old?.secretRef ?? kind.entry.secretRef : nil)
        }
        entry = entry.fitted()
        if ConfigurationValidator.validate(entry) != nil { throw .model }
        return entry
    }

    private func url(for type: ConfiguredProviderType) throws(Problem) -> URL? {
        // One typed for another provider may still be there, out of sight.
        let typed = kind.hasAddress ? address.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        // The general one has no address of its own: the key would go to who it is not for.
        if typed.isEmpty, label != "openAICompatible" { return kind.entry.baseURL }
        guard !typed.contains(where: \.isWhitespace), let url = URL(string: typed),
              ConfigurationValidator.validateBaseURL(url, for: type) == nil else { throw .address }
        return url
    }

    /// The saved list with this provider in the place of the one the fields came from.
    /// `hasKey`: one that may go to this address is saved under `secretRef(in:)`.
    func apply(to configuration: ProvidersConfiguration, hasKey: Bool) throws(Problem) -> ProvidersConfiguration {
        var next = configuration
        let old = Self.current(in: configuration), oldLabel = old.map(Self.label)
        let place = old.flatMap(next.providers.firstIndex) ?? next.providers.endIndex
        var entry = try entry(over: oldLabel == label ? old : nil, hasKey: hasKey || !key.isEmpty)
        if oldLabel == label {
            next.providers[place] = entry
        } else {
            // First in the list and in the app, ahead of the entries this window does not show.
            entry.priority = max(entry.priority, old?.priority ?? 0)
            let ahead = next.providers[..<place].filter { !Self.isOurs($0) }.count
            next.providers.removeAll(where: Self.isOurs)
            next.providers.insert(entry, at: ahead)
        }
        // The key typed now takes the place of the one with that name. Who has it at another server is left without one.
        if !key.isEmpty {
            for index in next.providers.indices where next.providers[index].secretRef == entry.secretRef
                && Self.server(next.providers[index].baseURL) != Self.server(entry.baseURL) {
                next.providers[index].secretRef = nil
            }
        }
        Self.lend(entry, in: &next)
        if old != nil, let before = Self(configuration).service, before != service { next.providers.removeAll { Self.pays($0, before) } }
        guard let service else { return next }
        guard decides else {
            next.providers.removeAll { Self.pays($0, service) }
            return next
        }
        let index = next.providers.firstIndex { Self.pays($0, service) }
        var decision = index.map { next.providers[$0] } ?? next.entry(turningOn: .decision, of: service, workingKey: entry.secretRef)
        if let plan = entry.openCodePlan { decision = decision.paid(by: plan) }
        decision.secretRef = entry.secretRef
        if let index {
            next.providers[index] = decision
        } else {
            next.providers.removeAll { $0.id == decision.id && $0.functionGroup == .decision }
            next.providers.append(decision)
        }
        return next
    }

    /// Written by this window: another choice takes its place, so two never compete.
    private static func isOurs(_ entry: ConfiguredProvider) -> Bool {
        ["primary", "quebragalho", "quebragalho-anthropic", "opencode"].contains(entry.id.rawValue) || entry.type == .claudeCodeSubscription
    }
}

// MARK: - The voice over the internet

/// The recognizer behind the one on this computer. The one this window makes has the address and the key of the provider,
/// and goes with it to another one.
extension WindowsProviderForm {
    static let speechModel = "whisper-1"
    private static let borrower = ProviderID(rawValue: "primary-stt")

    private static func hears(_ entry: ConfiguredProvider) -> Bool { entry.type == .openAISpeech && entry.effectiveKind == .speechToText }

    /// The one in use, or one that is off.
    static func speech(in configuration: ProvidersConfiguration) -> ConfiguredProvider? {
        configuration.providers.first { hears($0) && $0.enabled } ?? configuration.providers.first(where: hears)
    }

    /// Without an address, the key of another company would go to OpenAI's.
    static func lends(_ entry: ConfiguredProvider) -> Bool { entry.baseURL != nil || entry.type == .openAICompatible }

    private static func lend(_ entry: ConfiguredProvider, in configuration: inout ProvidersConfiguration) {
        guard lends(entry), let index = configuration.providers.firstIndex(where: { $0.id == borrower }) else { return }
        configuration.providers[index].baseURL = entry.baseURL
        configuration.providers[index].secretRef = entry.secretRef
    }

    /// The list with it on or off, or with another model.
    static func speech(on: Bool? = nil, model: String? = nil, in configuration: ProvidersConfiguration) throws(Problem) -> ProvidersConfiguration {
        var next = configuration
        if speech(in: next) == nil {
            next.providers.append(ConfiguredProvider(id: borrower, type: .openAISpeech, capabilities: [.speechToText, .audioInput], priority: 1,
                                                     enabled: false, model: speechModel))
        }
        if let provider = current(in: next) { lend(provider, in: &next) }
        guard let index = speech(in: next).flatMap(next.providers.firstIndex) else { return next }
        if let model {
            let typed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            next.providers[index].model = typed.isEmpty ? speechModel : typed
            if ConfigurationValidator.validate(next.providers[index]) != nil { throw .model }
        }
        if on == true { next.providers[index].enabled = true }
        // Every one: with another still on, the sound would go on leaving this computer.
        if on == false { for index in next.providers.indices where hears(next.providers[index]) { next.providers[index].enabled = false } }
        return next
    }
}
