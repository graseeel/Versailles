import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Portable decision provider for OpenRouter's Decisions API (`POST /api/v1/decisions`).
///
/// **Experimental and off by default.** The provider is not in `ProvidersConfiguration.defaults` and has no
/// `ConfiguredProviderType`; it is built only through `makeIfEnabled(environment:…)`, which returns nil unless the
/// internal switch `VERSAILLES_OPENROUTER_DECISIONS=1` is set. It exists to measure the free decision models
/// (OpenRouter free-tier study).
///
/// The request is the Jev format (`JevDecisionProvider`): `{ model, state, questions, assets? }`, the same
/// question objects (`DecisionSupport.encodeQuestions`). What differs, from OpenRouter's documentation
/// (https://openrouter.ai/docs/guides/features/decisions and `…/decisions-schema.md`):
/// - the URL is `<base>/decisions` (base `https://openrouter.ai/api/v1`), not `<base>/systemone`; the model slug goes in
///   the body and the key is a Bearer token;
/// - every answer carries a `type` that must match the question; a **`refusal`** is possible for any question;
/// - `choice` answers are `{choice, probabilities?, confidence?}` (Jev: `scores`);
/// - `score` answers are the expected position on `0…N-1` (N = number of levels), not a number in `[0,1]`. The contract
///   keeps `[0,1]`, so the provider divides by `N-1`;
/// - image assets accept `png`, `jpg` and `jpeg` only, with pure base64; the `TypeSafe-Danger-Zone-Images` header is a
///   Jev-direct detail and is not sent;
/// - question keys are limited to 1–64 characters of `A-Z a-z 0-9 _ -` (some upstream models reject others).
///
/// Failing closed: a refusal, a missing answer or an answer of another `type` throws `VersaillesError.decoding`;
/// nothing is dropped silently, because the callers' existence guard (`exists`) must never be skipped by a missing answer.
/// `box` and audio/video evidence are not supported. HTTP 429 (the free tier's 20 requests a minute and 50 a day, or an
/// upstream limit) surfaces as `VersaillesError.http(status: 429, …)`; the provider never retries, so a caller's budget
/// counts every attempt.
public struct OpenRouterDecisionProvider: DecisionProvider, Sendable {
    /// The internal switch that turns the provider on. Anything but `1`/`true` is off.
    public static let enableVariable = "VERSAILLES_OPENROUTER_DECISIONS"

    public static let providerName = "OpenRouter Decisions"

    /// Configuration for the OpenRouter Decisions endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the OpenRouter API base.
        public static let defaultBaseURL = URL(string: "https://openrouter.ai/api/v1")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var extraHeaders: [String: String]
        public var timeout: Duration?
        public var limits: DecisionLimits
        public var capabilities: Set<Capability>
        /// Sends `state` as a one-message conversation (`[{"role":"user","content":"…"}]`) built from the text evidence.
        /// `langchain/raven-1` answers HTTP 422 ("state must be a trajectory …") to a plain string or object state.
        /// Text evidence only; an image with this option is rejected before the call.
        public var stateAsMessages: Bool

        public init(
            id: ProviderID = ProviderID(rawValue: "openrouter-decisions"),
            displayName: String = "OpenRouter Decisions",
            baseURL: URL = defaultBaseURL,
            model: String,
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = .seconds(30),
            limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 32_000),
            capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .textInput],
            stateAsMessages: Bool = false
        ) {
            self.stateAsMessages = stateAsMessages
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.extraHeaders = extraHeaders
            self.timeout = timeout
            self.limits = limits
            self.capabilities = capabilities
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.decision
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }
    public var limits: DecisionLimits { configuration.limits }
    public var answerTimeout: Duration? { DecisionLimits.slowerAnswerTimeout }

    public let configuration: Configuration
    private let transport: any HTTPTransport

    public init(configuration: Configuration, transport: any HTTPTransport = URLSessionTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    /// True when `environment[enableVariable]` is `1` or `true` (any case).
    public static func isEnabled(environment: [String: String]) -> Bool {
        guard let value = environment[enableVariable]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return value == "1" || value == "true"
    }

    /// Builds the provider only when the internal switch is on; nil (the default) otherwise.
    public static func makeIfEnabled(
        environment: [String: String],
        configuration: Configuration,
        transport: any HTTPTransport = URLSessionTransport()
    ) -> OpenRouterDecisionProvider? {
        guard isEnabled(environment: environment) else { return nil }
        return OpenRouterDecisionProvider(configuration: configuration, transport: transport)
    }

    public func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        let started = ContinuousClock.now
        let model = (request.modelOverride ?? configuration.model).trimmingCharacters(in: .whitespacesAndNewlines)
        try DecisionSupport.validatePreflight(
            request: request, model: model,
            maxQuestions: configuration.limits.maxQuestions, providerName: Self.providerName
        )
        try Self.validateRequest(request)
        let httpRequest = try Self.makeHTTPRequest(for: request, model: model, configuration: configuration)
        let response: HTTPResponse
        do {
            response = try await transport.send(httpRequest)
        } catch let error as VersaillesError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw VersaillesError.timeout
        } catch {
            throw DecisionSupport.networkError(error.localizedDescription, apiKey: configuration.apiKey)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw DecisionSupport.httpError(status: response.statusCode, body: response.body, apiKey: configuration.apiKey)
        }
        let root = try DecisionSupport.parseJSONObject(response.body, providerName: Self.providerName)
        let answers = try Self.decodeAnswers(root: root, questions: request.questions)
        return DecisionResponse(answers: answers, usage: Self.parseUsage(root: root, model: model, latency: started.duration(to: .now)))
    }

    /// Opens the shared transport's connection to the OpenRouter host (no key, no body, no model run).
    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    // MARK: - request

    private static let allowedKeyCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")

    static func isValidQuestionKey(_ key: String) -> Bool {
        guard (1...64).contains(key.count) else { return false }
        return key.unicodeScalars.allSatisfy { allowedKeyCharacters.contains($0) }
    }

    /// What this provider does not send, rejected before any network call.
    static func validateRequest(_ request: DecisionRequest) throws {
        for (key, question) in request.questions {
            guard isValidQuestionKey(key) else {
                throw VersaillesError.invalidInput(
                    "\(providerName) question key `\(key)` must be 1–64 characters of A–Z a–z 0–9 _ -"
                )
            }
            if case .box = question.kind {
                throw VersaillesError.unsupported("\(providerName) does not support box questions in this provider")
            }
        }
        for evidence in request.evidence {
            switch evidence.value {
            case .audio, .video:
                throw VersaillesError.unsupported("\(providerName) does not accept audio/video evidence in this provider")
            case let .image(image):
                let format = assetFormat(image.mimeType)
                guard format != nil else {
                    throw VersaillesError.invalidInput(
                        "\(providerName) image evidence `\(evidence.key)` is \(image.mimeType); expected png, jpg or jpeg"
                    )
                }
                guard !image.data.isEmpty else {
                    throw VersaillesError.invalidInput("\(providerName) image evidence `\(evidence.key)` has no data")
                }
            case .text, .json:
                break
            }
        }
    }

    private static func assetFormat(_ mimeType: String) -> String? {
        switch mimeType.split(separator: "/").last.map({ $0.lowercased() }) {
        case "png": "png"
        case "jpg", "jpeg": "jpeg"
        default: nil
        }
    }

    /// Builds `{model, state, questions, assets?}` for `<base>/decisions`.
    /// As in the Jev wire, one text entry is the bare `state`; several entries (or any image) make `state` an object,
    /// and each image key maps to its own asset key.
    static func makeHTTPRequest(
        for request: DecisionRequest,
        model: String,
        configuration: Configuration
    ) throws -> HTTPRequest {
        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty { headers["Authorization"] = "Bearer \(revealed)" }
        }

        var assets: [String: Any] = [:]
        var stateEntries: [(String, Any)] = []
        for evidence in request.evidence {
            switch evidence.value {
            case let .text(text):
                stateEntries.append((evidence.key, text))
            case let .json(json):
                stateEntries.append((evidence.key, json))
            case let .image(image):
                assets[evidence.key] = [
                    "type": "image",
                    "format": assetFormat(image.mimeType) ?? "png",
                    "data_base64": image.data.base64EncodedString(),
                ]
            case .audio, .video:
                throw VersaillesError.unsupported("\(providerName) does not accept audio/video evidence in this provider")
            }
        }

        let state: Any
        if configuration.stateAsMessages {
            guard assets.isEmpty else {
                throw VersaillesError.unsupported("\(providerName) stateAsMessages takes text evidence only")
            }
            let content = stateEntries.count == 1 && stateEntries[0].1 is String
                ? (stateEntries[0].1 as? String ?? "")
                : stateEntries.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
            state = [["role": "user", "content": content]]
        } else if assets.isEmpty, stateEntries.count == 1, let only = stateEntries.first {
            state = only.1
        } else {
            var object: [String: Any] = [:]
            for (key, value) in stateEntries { object[key] = value }
            for assetKey in assets.keys.sorted() { object[assetKey] = assetKey }
            state = object
        }

        var payload: [String: Any] = [
            "model": model,
            "state": state,
            "questions": try DecisionSupport.encodeQuestions(request.questions, providerName: providerName),
        ]
        if !assets.isEmpty { payload["assets"] = assets }

        return HTTPRequest(
            url: configuration.baseURL.appendingPathComponent("decisions"),
            method: "POST",
            headers: headers,
            body: try DecisionSupport.encodeJSON(payload),
            timeout: request.timeout ?? configuration.timeout
        )
    }

    // MARK: - response

    static func decodeAnswers(root: [String: Any], questions: [String: DecisionQuestion]) throws -> [String: DecisionAnswer] {
        guard let rawAnswers = root["answers"] as? [String: Any] else {
            throw VersaillesError.decoding("\(providerName) response is missing an `answers` object")
        }
        var answers: [String: DecisionAnswer] = [:]
        for (key, question) in questions {
            guard let object = rawAnswers[key] as? [String: Any] else {
                throw VersaillesError.decoding("\(providerName) response is missing an answer for question `\(key)`")
            }
            let type = object["type"] as? String
            if type == "refusal" {
                throw VersaillesError.decoding("\(providerName) refused question `\(key)`")
            }
            guard type == DecisionSupport.typeName(for: question.kind) else {
                throw VersaillesError.decoding(
                    "\(providerName) answer for `\(key)` has type `\(type ?? "none")`, expected `\(DecisionSupport.typeName(for: question.kind))`"
                )
            }
            answers[key] = try decodeAnswer(object: object, question: question)
        }
        return answers
    }

    private static func decodeAnswer(object: [String: Any], question: DecisionQuestion) throws -> DecisionAnswer {
        switch question.kind {
        case .noul:
            guard let value = DecisionSupport.validatedProbability(object["noul"]) else {
                throw VersaillesError.decoding("\(providerName) answer is missing a valid `noul` probability in [0,1]")
            }
            return .noul(value)
        case .score:
            let levels = try DecisionSupport.scoreLevels(criteria: question.criteria, questionKey: "", providerName: providerName)
            guard let raw = DecisionSupport.doubleValue(object["score"]), raw.isFinite,
                  raw >= 0, raw <= Double(levels.count - 1) + 1e-9 else {
                throw VersaillesError.decoding("\(providerName) score answer must be a number in 0…\(levels.count - 1)")
            }
            return .score(min(1, raw / Double(levels.count - 1)))
        case let .choice(options, allowNone):
            return try decodeChoice(object: object, options: options, allowNone: allowNone)
        case .box:
            throw VersaillesError.unsupported("\(providerName) does not support box questions in this provider")
        }
    }

    private static func decodeChoice(object: [String: Any], options: [ChoiceOption], allowNone: Bool) throws -> DecisionAnswer {
        guard let rawChoice = object["choice"] as? String, !rawChoice.isEmpty else {
            throw VersaillesError.decoding("\(providerName) choice answer is missing its `choice` key")
        }
        let optionKeys = Set(options.map(\.key))
        let isNone: Bool
        if rawChoice == "none", allowNone {
            isNone = true
        } else if optionKeys.contains(rawChoice) {
            isNone = false
        } else {
            throw VersaillesError.decoding("\(providerName) choice answer `\(rawChoice)` is not one of the declared options")
        }
        var scores: [String: Double] = [:]
        if let raw = object["probabilities"] as? [String: Any] {
            for (key, value) in raw {
                guard let number = DecisionSupport.validatedProbability(value) else {
                    throw VersaillesError.decoding("\(providerName) choice probability for `\(key)` is not a number in [0,1]")
                }
                guard optionKeys.contains(key) || (key == "none" && allowNone) else {
                    throw VersaillesError.decoding("\(providerName) choice probability key `\(key)` is not a declared option")
                }
                scores[key] = number
            }
        }
        if scores.isEmpty, let confidence = DecisionSupport.validatedProbability(object["confidence"]) {
            for option in options { scores[option.key] = option.key == rawChoice ? confidence : 0 }
            if isNone { scores["none"] = confidence }
        }
        return .choice(key: isNone ? nil : rawChoice, scores: scores)
    }

    private static func parseUsage(root: [String: Any], model: String, latency: Duration) -> DecisionUsage {
        let usage = root["usage"] as? [String: Any] ?? [:]
        let served = (root["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? model
        return DecisionUsage(
            model: served, inputTokens: DecisionSupport.intValue(usage["input_tokens"]),
            latency: latency, estimatedCostUSD: DecisionSupport.doubleValue(usage["cost"])
        )
    }
}
