import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Why a real connection check failed. Raw values double as closed persisted codes.
public enum ProviderConnectionFailure: String, Hashable, Codable, Sendable {
    case invalidConfiguration
    case missingSecret
    case secretStoreError
    case rejectedKey
    case insufficientBalance
    case endpointNotFound
    case serverError
    case unreachable
    case timeout
    case noFreeEndpoint
    case decoding
    case cancelled
}

/// Outcome of one real connection check against a configured provider.
/// Contains no secret values in any field.
public struct ProviderConnectionReport: Hashable, Codable, Sendable {
    public var providerID: ProviderID
    public var isSuccess: Bool
    public var failure: ProviderConnectionFailure?
    public var httpStatus: Int?
    /// Ready-to-show message in Brazilian Portuguese, always secret-free.
    public var messagePtBR: String
    /// Consulted endpoint path (never carries the key), when a request was made.
    public var checkedEndpoint: String?
    /// True when checking this provider costs money (Jev). On the default test
    /// nothing was called; see `performedPaidCall`.
    public var mayCostMoney: Bool
    /// True only when the explicit paid Jev call was actually performed.
    public var performedPaidCall: Bool

    public init(
        providerID: ProviderID,
        isSuccess: Bool,
        failure: ProviderConnectionFailure? = nil,
        httpStatus: Int? = nil,
        messagePtBR: String,
        checkedEndpoint: String? = nil,
        mayCostMoney: Bool = false,
        performedPaidCall: Bool = false
    ) {
        self.providerID = providerID
        self.isSuccess = isSuccess
        self.failure = failure
        self.httpStatus = httpStatus
        self.messagePtBR = messagePtBR
        self.checkedEndpoint = checkedEndpoint
        self.mayCostMoney = mayCostMoney
        self.performedPaidCall = performedPaidCall
    }
}

/// One model returned by a provider's model list, with whatever the spec sheet exposed.
public struct ProviderModelInfo: Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String?
    public var supportsImageInput: Bool
    public var supportsTools: Bool
    public var contextWindowTokens: Int?
    /// The entry's `type` field (e.g. QuebraGalho image/video models), when present.
    public var kind: String?
    /// Normalized raw fragments from the spec sheet (capability names, endpoints).
    public var capabilityHints: [String]

    public init(
        id: String,
        displayName: String? = nil,
        supportsImageInput: Bool = false,
        supportsTools: Bool = false,
        contextWindowTokens: Int? = nil,
        kind: String? = nil,
        capabilityHints: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.supportsImageInput = supportsImageInput
        self.supportsTools = supportsTools
        self.contextWindowTokens = contextWindowTokens
        self.kind = kind
        self.capabilityHints = capabilityHints
    }
}

/// Result of listing a provider's models. `.unavailable` carries the report the
/// UI should explain; the UI falls back to a free-text model field in that case.
public enum ModelListResult: Hashable, Sendable {
    case loaded([ProviderModelInfo])
    case unavailable(ProviderConnectionReport)
}

/// Real, cheap connection checks for configured providers.
///
/// The default `test(_:)` never performs a paid call: Jev has no free endpoint
/// (only `POST /v1/systemone`), so it reports `noFreeEndpoint` without touching
/// the network. The separate `testJevWithRealCall(_:)` performs exactly one
/// minimal paid call and must only be invoked from an explicit user action.
/// Reports never contain the resolved secret: messages are fixed pt-BR strings
/// (status codes aside) and any transport error text is scrubbed first.
public struct ProviderConnectionTester: Sendable {
    public static let defaultTimeout: Duration = .seconds(10)

    private let secretStore: any SecretStore
    private let transport: any HTTPTransport
    private let timeout: Duration

    public init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        timeout: Duration = ProviderConnectionTester.defaultTimeout
    ) {
        self.secretStore = secretStore
        self.transport = transport
        self.timeout = timeout
    }

    /// Title of the explicit paid Jev action, in Brazilian Portuguese.
    public static func realCallActionTitlePtBR() -> String {
        "Testar com chamada real (pode custar centavos)"
    }

    // MARK: - Default (free) test

    /// Runs the cheapest network check for `entry` with a short deadline.
    /// Never throws; the secret is only sent as an auth header, never logged.
    public func test(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
        // Same validator as persistence (`ConfigurationStore`/`ProviderFactory`):
        // an entry the store would refuse must never reach the network with a key.
        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: entry.type == .jev) {
            return invalid
        }
        if entry.type == .apple {
            return Self.report(
                providerID: entry.id, isSuccess: true,
                message: "Este provedor roda no próprio Mac: não precisa de conexão nem de chave."
            )
        }
        if entry.type == .jev {
            return Self.report(
                providerID: entry.id,
                failure: .noFreeEndpoint,
                message: "Este provedor não tem teste gratuito: testar a chave exige uma chamada de decisão (paga). Nada foi enviado. Se quiser, use “\(Self.realCallActionTitlePtBR())”.",
                mayCostMoney: true
            )
        }

        guard let endpoint = modelsEndpoint(for: entry) else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: "Endereço do provedor inválido. Confira o endereço digitado."
            )
        }

        switch await resolveSecret(for: entry) {
        case let .failure(report):
            return report
        case let .success(secret):
            let request = makeModelsRequest(endpoint: endpoint, entry: entry, secret: secret)
            switch await perform(request, providerID: entry.id) {
            case .success:
                return Self.report(
                    providerID: entry.id, isSuccess: true,
                    message: "Conexão funcionando. O servidor respondeu.",
                    checkedEndpoint: endpoint.path
                )
            case let .failure(report):
                return report
            }
        }
    }

    // MARK: - Explicit paid Jev call

    /// Performs exactly one minimal paid Jev decision call. Only for `entry.type == .jev`;
    /// any other type is refused without network I/O. This is the single entry point the
    /// orchestrator approved for a paid check, and it must stay user-triggered only.
    public func testJevWithRealCall(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
        guard entry.type == .jev else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: "A chamada real de teste só existe para o Jev. Os demais provedores usam o teste normal, sem custo."
            )
        }

        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: true) {
            return invalid
        }

        guard let baseURL = entry.baseURL ?? URL(string: "https://api.typesafe.ai/v1"),
              let endpoint = Self.appendingPath(["systemone"], to: baseURL) else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: "Endereço do provedor inválido. Confira o endereço digitado.",
                mayCostMoney: true, performedPaidCall: false
            )
        }

        switch await resolveSecret(for: entry) {
        case let .failure(report):
            var refused = report
            refused.mayCostMoney = true
            return refused
        case let .success(secret):
            var headers = ["Content-Type": "application/json"]
            if let secret, !secret.reveal().isEmpty {
                headers["Authorization"] = "Bearer \(secret.reveal())"
            }
            let payload: [String: Any] = [
                "model": entry.model,
                "state": "ping",
                "questions": [
                    "ping": [
                        "type": "noul",
                        "instructions": "Responda se o estado é um ping de teste de conexão.",
                        "criteria": "O estado é exatamente a palavra ping.",
                    ] as [String: Any],
                ],
            ]
            let body = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
            let request = HTTPRequest(
                url: endpoint, method: "POST", headers: headers, body: body, timeout: timeout
            )
            switch await perform(request, providerID: entry.id) {
            case .success(response: let response):
                return Self.report(
                    providerID: entry.id, isSuccess: true,
                    message: "Conexão funcionando (foi feita uma chamada real mínima ao Jev).",
                    httpStatus: response.statusCode,
                    checkedEndpoint: endpoint.path,
                    mayCostMoney: true, performedPaidCall: true
                )
            case let .failure(report):
                var failed = report
                failed.mayCostMoney = true
                failed.performedPaidCall = true
                return failed
            }
        }
    }

    // MARK: - Model listing

    /// Lists the models a provider exposes to the configured key. Falls back to
    /// `.unavailable(report)` so the UI can offer a free-text model field.
    public func listModels(for entry: ConfiguredProvider) async -> ModelListResult {
        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: entry.type == .jev) {
            return .unavailable(invalid)
        }
        if entry.type == .apple {
            return .loaded([ProviderModelInfo(id: entry.model, displayName: entry.displayName ?? "Apple Speech")])
        }
        if entry.type == .jev {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .noFreeEndpoint,
                message: "Este provedor não tem lista gratuita de modelos. Digite o nome do modelo.",
                mayCostMoney: true
            ))
        }
        if entry.type == .geminiDecision {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .endpointNotFound,
                message: "Este provedor não oferece lista automática de modelos. Digite o nome do modelo."
            ))
        }

        guard let endpoint = modelsEndpoint(for: entry) else {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: "Endereço do provedor inválido. Confira o endereço digitado."
            ))
        }

        switch await resolveSecret(for: entry) {
        case let .failure(report):
            return .unavailable(report)
        case let .success(secret):
            let request = makeModelsRequest(endpoint: endpoint, entry: entry, secret: secret)
            switch await perform(request, providerID: entry.id) {
            case .success(response: let response):
                let models = Self.parseModels(from: response.body)
                if let models, !models.isEmpty {
                    return .loaded(models)
                }
                return .unavailable(Self.report(
                    providerID: entry.id, failure: .decoding,
                    message: "O servidor respondeu, mas a lista de modelos veio em formato inesperado. Digite o nome do modelo.",
                    httpStatus: response.statusCode,
                    checkedEndpoint: endpoint.path
                ))
            case let .failure(report):
                return .unavailable(report)
            }
        }
    }

    // MARK: - Endpoint construction

    func modelsEndpoint(for entry: ConfiguredProvider) -> URL? {
        guard let baseURL = entry.baseURL else { return nil }
        switch entry.type {
        case .openAICompatible:
            return Self.appendingPath(["models"], to: baseURL)
        case .openAISpeech:
            // Speech presets use a bare host base (`https://api.openai.com`),
            // so the version segment must be added here (deduplicated when the
            // configured base already ends in `/v1`).
            return Self.appendingPath(["v1", "models"], to: baseURL, deduplicatingPrefix: ["v1"])
        case .anthropic:
            return Self.appendingPath(["v1", "models"], to: baseURL, deduplicatingPrefix: ["v1"])
        case .gemini, .geminiDecision:
            return Self.appendingPath(["v1beta", "models"], to: baseURL, deduplicatingPrefix: ["v1beta"])
        case .jev:
            return Self.appendingPath(["systemone"], to: baseURL)
        case .apple:
            return nil
        }
    }

    private func makeModelsRequest(endpoint: URL, entry: ConfiguredProvider, secret: Secret?) -> HTTPRequest {
        var headers: [String: String] = ["Accept": "application/json"]
        switch entry.type {
        case .anthropic:
            if let secret, !secret.reveal().isEmpty {
                headers["x-api-key"] = secret.reveal()
            }
            headers["anthropic-version"] = entry.options["apiVersion"] ?? AnthropicGenerator.defaultAPIVersion
        case .gemini, .geminiDecision:
            // Header auth only: keys must never travel in the URL (logs/history).
            if let secret, !secret.reveal().isEmpty {
                headers["x-goog-api-key"] = secret.reveal()
            }
        default:
            if let secret, !secret.reveal().isEmpty {
                headers["Authorization"] = "Bearer \(secret.reveal())"
            }
        }
        return HTTPRequest(url: endpoint, method: "GET", headers: headers, timeout: timeout)
    }

    /// Joins path components onto a base URL, deduplicating a trailing copy of the
    /// full suffix or of `deduplicatingPrefix` (e.g. base already ending in `/v1`).
    static func appendingPath(
        _ suffix: [String],
        to baseURL: URL,
        deduplicatingPrefix: [String] = []
    ) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var segments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        if segments.count >= suffix.count, Array(segments.suffix(suffix.count)) == suffix {
            // Base already points at the full endpoint.
        } else {
            if !deduplicatingPrefix.isEmpty,
               segments.count >= deduplicatingPrefix.count,
               Array(segments.suffix(deduplicatingPrefix.count)) == deduplicatingPrefix {
                segments.removeLast(deduplicatingPrefix.count)
            }
            segments += suffix
        }
        components.path = "/" + segments.joined(separator: "/")
        components.queryItems = nil
        components.fragment = nil
        return components.url
    }

    // MARK: - Secret resolution

    private enum SecretResolution {
        case success(Secret?)
        case failure(ProviderConnectionReport)
    }

    private func resolveSecret(for entry: ConfiguredProvider) async -> SecretResolution {
        guard let ref = entry.secretRef else {
            if requiresSecretWithoutRef(entry) {
                return .failure(Self.report(
                    providerID: entry.id, failure: .missingSecret,
                    message: "Falta adicionar a chave deste provedor."
                ))
            }
            return .success(nil)
        }
        do {
            let secret = try await secretStore.secret(for: ref)
            if let secret, !secret.reveal().isEmpty {
                return .success(secret)
            }
            return .failure(Self.report(
                providerID: entry.id, failure: .missingSecret,
                message: "Falta adicionar a chave deste provedor."
            ))
        } catch {
            if error is CancellationError || Task.isCancelled {
                return .failure(Self.report(
                    providerID: entry.id, failure: .cancelled,
                    message: "O teste foi cancelado."
                ))
            }
            return .failure(Self.report(
                providerID: entry.id, failure: .secretStoreError,
                message: "Não foi possível ler a chave salva. Tente salvar a chave de novo."
            ))
        }
    }

    /// Rejects entries the persistence validator would refuse, before any
    /// secret is resolved or request is built. The message is a fixed pt-BR
    /// string: the offending address is never echoed back.
    private func invalidConfigurationReport(
        for entry: ConfiguredProvider,
        mayCostMoney: Bool = false
    ) -> ProviderConnectionReport? {
        let isInvalid = ConfigurationValidator.validate(entry) != nil
            || entry.baseURL.map {
                ConfigurationValidator.validateBaseURL($0, for: entry.type) != nil
            } ?? false
        guard isInvalid else { return nil }
        return Self.report(
            providerID: entry.id, failure: .invalidConfiguration,
            message: "Endereço do provedor inválido. Confira o endereço digitado. Nenhuma chamada foi enviada.",
            mayCostMoney: mayCostMoney
        )
    }

    private func requiresSecretWithoutRef(_ entry: ConfiguredProvider) -> Bool {
        switch entry.type {
        case .jev, .geminiDecision, .gemini, .anthropic:
            return true
        case .openAICompatible, .openAISpeech:
            return !entry.isLoopbackBaseURL
        case .apple:
            return false
        }
    }

    // MARK: - Transport with deadline

    private enum PerformOutcome {
        case success(response: HTTPResponse)
        case failure(ProviderConnectionReport)
    }

    private func perform(_ request: HTTPRequest, providerID: ProviderID) async -> PerformOutcome {
        let transport = self.transport
        let deadline = self.timeout
        do {
            let response = try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
                group.addTask {
                    try await transport.send(request)
                }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw VersaillesError.timeout
                }
                guard let first = try await group.next() else {
                    throw VersaillesError.timeout
                }
                group.cancelAll()
                return first
            }
            return mapStatus(response, checkedEndpoint: request.url.path, providerID: providerID)
        } catch {
            return .failure(mapError(error, providerID: providerID, checkedEndpoint: request.url.path))
        }
    }

    private func mapStatus(_ response: HTTPResponse, checkedEndpoint: String, providerID: ProviderID) -> PerformOutcome {
        let status = response.statusCode
        if (200..<300).contains(status) {
            return .success(response: response)
        }
        let failure: ProviderConnectionFailure
        let message: String
        switch status {
        case 401, 403:
            failure = .rejectedKey
            message = "A chave foi recusada (\(status)). Confira se ela está certa e ativa."
        case 402:
            failure = .insufficientBalance
            message = "Sem saldo para esta chave (402). Adicione crédito no provedor e tente de novo."
        case 404, 405:
            failure = .endpointNotFound
            message = "O servidor não encontrou este endereço (\(status)). Confira o endereço do provedor."
        default:
            failure = .serverError
            message = "O servidor respondeu com um erro (\(status)). Tente de novo em instantes."
        }
        return .failure(Self.report(
            providerID: providerID, failure: failure,
            message: message, httpStatus: status, checkedEndpoint: checkedEndpoint
        ))
    }

    private func mapError(_ error: any Error, providerID: ProviderID, checkedEndpoint: String) -> ProviderConnectionReport {
        if Task.isCancelled || error is CancellationError {
            return Self.report(
                providerID: providerID, failure: .cancelled,
                message: "O teste foi cancelado.", checkedEndpoint: checkedEndpoint
            )
        }
        if let versaillesError = error as? VersaillesError {
            switch versaillesError {
            case .timeout:
                return timeoutReport(providerID: providerID, checkedEndpoint: checkedEndpoint)
            case let .http(status, _):
                // Reuse the status mapping without leaking the body preview.
                let mapped = mapStatus(
                    HTTPResponse(statusCode: status), checkedEndpoint: checkedEndpoint, providerID: providerID
                )
                if case let .failure(report) = mapped { return report }
                return Self.report(
                    providerID: providerID, failure: .serverError,
                    message: "O servidor respondeu com um erro (\(status)). Tente de novo em instantes.",
                    httpStatus: status, checkedEndpoint: checkedEndpoint
                )
            case .cancelled:
                return Self.report(
                    providerID: providerID, failure: .cancelled,
                    message: "O teste foi cancelado.", checkedEndpoint: checkedEndpoint
                )
            default:
                break
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return timeoutReport(providerID: providerID, checkedEndpoint: checkedEndpoint)
            case .cancelled:
                return Self.report(
                    providerID: providerID, failure: .cancelled,
                    message: "O teste foi cancelado.", checkedEndpoint: checkedEndpoint
                )
            default:
                break
            }
        }
        // Fixed pt-BR text only: transport error details can embed URLs, so never echo them.
        return Self.report(
            providerID: providerID, failure: .unreachable,
            message: "Não conseguiu falar com o servidor. Confira o endereço do provedor e sua internet.",
            checkedEndpoint: checkedEndpoint
        )
    }

    private func timeoutReport(providerID: ProviderID, checkedEndpoint: String) -> ProviderConnectionReport {
        Self.report(
            providerID: providerID, failure: .timeout,
            message: "O servidor demorou demais para responder. Tente de novo em instantes.",
            checkedEndpoint: checkedEndpoint
        )
    }

    private static func report(
        providerID: ProviderID,
        isSuccess: Bool = false,
        failure: ProviderConnectionFailure? = nil,
        message: String,
        httpStatus: Int? = nil,
        checkedEndpoint: String? = nil,
        mayCostMoney: Bool = false,
        performedPaidCall: Bool = false
    ) -> ProviderConnectionReport {
        ProviderConnectionReport(
            providerID: providerID,
            isSuccess: isSuccess,
            failure: failure,
            httpStatus: httpStatus,
            messagePtBR: message,
            checkedEndpoint: checkedEndpoint,
            mayCostMoney: mayCostMoney,
            performedPaidCall: performedPaidCall
        )
    }

    // MARK: - /models parsing

    /// Parses OpenAI-style (`data`), Anthropic-style (`data`) and Gemini-style
    /// (`models`) list payloads, including per-model spec-sheet fields when present.
    static func parseModels(from body: Data) -> [ProviderModelInfo]? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return nil
        }
        let entries: [[String: Any]]
        if let data = object["data"] as? [[String: Any]] {
            entries = data
        } else if let models = object["models"] as? [[String: Any]] {
            entries = models
        } else if let bare = object["models"] as? [String] {
            return bare.map { ProviderModelInfo(id: normalizedModelID($0)) }
        } else {
            return nil
        }
        return entries.compactMap { entry in
            guard let rawID = (entry["id"] as? String) ?? (entry["name"] as? String),
                  !rawID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let hints = capabilityHints(from: entry)
            return ProviderModelInfo(
                id: normalizedModelID(rawID),
                displayName: (entry["display_name"] as? String)
                    ?? (entry["displayName"] as? String)
                    ?? ((entry["name"] as? String).flatMap { $0.hasPrefix("models/") ? nil : $0 }),
                supportsImageInput: boolHint(in: entry, keys: ["vision", "supports_vision", "supports_image", "image_input", "visao", "imagem"]) || hints.contains("vision"),
                supportsTools: boolHint(in: entry, keys: ["tools", "supports_tools", "tool_calling", "tool_use", "ferramentas"]) || hints.contains("tools") || hints.contains("tool_calling"),
                contextWindowTokens: intHint(in: entry, keys: ["context_window", "context_length", "context_tokens", "max_context", "contexto", "context"]),
                kind: entry["type"] as? String,
                capabilityHints: hints
            )
        }
    }

    private static func normalizedModelID(_ raw: String) -> String {
        raw.hasPrefix("models/") ? String(raw.dropFirst("models/".count)) : raw
    }

    /// Folds accents and case so pt-BR spec-sheet keys (`visão`, `ferramentas`) match.
    private static func fold(_ key: String) -> String {
        key.lowercased()
            .replacingOccurrences(of: "á", with: "a")
            .replacingOccurrences(of: "é", with: "e")
            .replacingOccurrences(of: "í", with: "i")
            .replacingOccurrences(of: "ó", with: "o")
            .replacingOccurrences(of: "ú", with: "u")
            .replacingOccurrences(of: "â", with: "a")
            .replacingOccurrences(of: "ê", with: "e")
            .replacingOccurrences(of: "ô", with: "o")
            .replacingOccurrences(of: "ã", with: "a")
            .replacingOccurrences(of: "õ", with: "o")
            .replacingOccurrences(of: "ç", with: "c")
    }

    private static func foldedEntry(_ entry: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in entry {
            result[fold(key)] = value
        }
        return result
    }

    private static func boolHint(in entry: [String: Any], keys: [String]) -> Bool {
        let folded = foldedEntry(entry)
        for key in keys {
            if let value = folded[key] as? Bool, value { return true }
            if let value = folded[key] as? NSNumber, value.boolValue { return true }
            if let text = folded[key] as? String, ["true", "yes", "sim"].contains(text.lowercased()) { return true }
        }
        return false
    }

    private static func intHint(in entry: [String: Any], keys: [String]) -> Int? {
        let folded = foldedEntry(entry)
        for key in keys {
            if let value = folded[key] as? Int { return value }
            if let value = folded[key] as? NSNumber { return value.intValue }
            if let text = folded[key] as? String, let value = Int(text) { return value }
        }
        return nil
    }

    private static func capabilityHints(from entry: [String: Any]) -> [String] {
        var hints: [String] = []
        let folded = foldedEntry(entry)
        for key in ["capabilities", "supported_generation_methods", "supported_endpoints", "modalities"] {
            if let list = folded[key] as? [String] {
                hints.append(contentsOf: list.map { fold($0).lowercased() })
            }
        }
        if let nested = folded["capabilities"] as? [String: Any] {
            for (key, value) in nested {
                if (value as? Bool) == true || (value as? NSNumber)?.boolValue == true {
                    hints.append(fold(key).lowercased())
                }
            }
        }
        return Array(Set(hints)).sorted()
    }
}
