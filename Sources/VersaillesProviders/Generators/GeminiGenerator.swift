import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Typed errors raised by `GeminiGenerator` itself.
///
/// The frozen `VersaillesError` contract has no model-specific case, and adding one would
/// change exhaustive switches owned by other modules. This generator-local type keeps the
/// retired-model failure (HTTP 404 / `NOT_FOUND` from `streamGenerateContent`) distinct
/// from generic HTTP errors without leaking the request URL or any credential: it carries
/// only the bare model name (no `models/` prefix).
public enum GeminiGeneratorError: Error, Hashable, Sendable {
    /// The configured model was reported as not found / no longer available (HTTP 404).
    case modelNotFound(model: String)
}

extension GeminiGeneratorError: LocalizedError {
    public var errorDescription: String? { description }
}

extension GeminiGeneratorError: CustomStringConvertible {
    public var description: String {
        switch self {
        case let .modelNotFound(model):
            return "Gemini model not found: \(model)"
        }
    }
}

/// Portable streaming generator for Google Gemini (`streamGenerateContent` with `alt=sse`).
public struct GeminiGenerator: GeneratorProvider, Sendable {
    /// Configuration for a Gemini generator endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the default Gemini endpoint.
        public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var extraHeaders: [String: String]
        public var timeout: Duration?
        public var capabilities: Set<Capability>
        /// Thinking level sent when a request sets none (`generationConfig.thinkingConfig.thinkingLevel`).
        /// Nil sends nothing.
        ///
        /// `minimal` is the lowest level of the Gemini 3 family's Flash-Lite and Flash models (their documented
        /// default); earlier models and some Pro models answer HTTP 400, and the request is then sent once more
        /// without it (see `effortLadder`).
        /// https://ai.google.dev/gemini-api/docs/thinking
        public var reasoningEffort: String?

        public init(
            id: ProviderID = ProviderID(rawValue: "gemini"),
            displayName: String = "Google Gemini",
            baseURL: URL = defaultBaseURL,
            model: String,
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
            reasoningEffort: String? = "minimal"
        ) {
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.extraHeaders = extraHeaders
            self.timeout = timeout
            self.capabilities = capabilities
            self.reasoningEffort = reasoningEffort
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.generator
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }

    public let configuration: Configuration
    private let transport: any HTTPTransport
    private let effortMemory: GeneratorSupport.EffortMemory

    public init(configuration: Configuration, transport: any HTTPTransport = URLSessionTransport()) {
        self.init(configuration: configuration, transport: transport, effortMemory: .process)
    }

    /// With a memory of its own, so one test's refusals do not reach another's.
    init(configuration: Configuration, transport: any HTTPTransport, effortMemory: GeneratorSupport.EffortMemory) {
        self.configuration = configuration
        self.transport = transport
        self.effortMemory = effortMemory
    }

    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let richRequest = RichGenerationRequest(base: request)
        let config = configuration
        let selectedModel = request.modelOverride ?? config.model
        let transport = transport
        return GeneratorSupport.withEffortFallback(
            ladder: Self.effortLadder(for: richRequest, configuration: config),
            baseURL: config.baseURL,
            model: selectedModel,
            memory: effortMemory
        ) { effort in
            var configured = config
            if request.reasoningEffort == nil { configured.reasoningEffort = effort }
            let attempt = configured
            return GeneratorSupport.runStream(
                providerName: "Gemini",
                apiKey: attempt.apiKey,
                requiredTerminator: nil,
                buildRequest: { try Self.makeHTTPRequest(for: richRequest, configuration: attempt) },
                transport: transport,
                initialModel: selectedModel,
                reasoningEffort: request.reasoningEffort ?? attempt.reasoningEffort,
                httpErrorMapper: { Self.mapHTTPError($0, model: selectedModel) },
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: false)
                        .mapToGenerationEvents()
                },
                finalize: { state in
                    [.finished(Self.usage(of: state))]
                }
            )
        }
    }

    /// The thinking levels to try, lowest first, when a request sets none: the configured default, then nothing.
    static func effortLadder(for request: RichGenerationRequest, configuration: Configuration) -> [String?] {
        if let own = request.base.reasoningEffort, !own.isEmpty { return [own] }
        guard let effort = configuration.reasoningEffort, !effort.isEmpty else { return [nil] }
        return [effort, nil]
    }

    /// Streams text, function calls, and usage accounting from Gemini `streamGenerateContent`.
    public func generateRich(_ request: RichGenerationRequest) -> AsyncThrowingStream<RichGenerationEvent, Error> {
        let config = configuration
        let selectedModel = request.base.modelOverride ?? config.model
        let transport = transport
        return GeneratorSupport.withEffortFallback(
            ladder: Self.effortLadder(for: request, configuration: config),
            baseURL: config.baseURL,
            model: selectedModel,
            memory: effortMemory
        ) { effort in
            var configured = config
            if request.base.reasoningEffort == nil { configured.reasoningEffort = effort }
            let attempt = configured
            return GeneratorSupport.runStream(
                providerName: "Gemini",
                apiKey: attempt.apiKey,
                requiredTerminator: nil,
                buildRequest: { try Self.makeHTTPRequest(for: request, configuration: attempt) },
                transport: transport,
                initialModel: selectedModel,
                reasoningEffort: request.base.reasoningEffort ?? attempt.reasoningEffort,
                httpErrorMapper: { Self.mapHTTPError($0, model: selectedModel) },
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: true)
                },
                finalize: { state in
                    [.finished(Self.usage(of: state))]
                }
            )
        }
    }

    /// Builds the portable `HTTPRequest` for Gemini `streamGenerateContent?alt=sse`.
    static func makeHTTPRequest(
        for request: RichGenerationRequest,
        configuration: Configuration
    ) throws -> HTTPRequest {
        let base = request.base
        let rawModel = (base.modelOverride ?? configuration.model).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawModel.isEmpty else {
            throw VersaillesError.invalidInput("Gemini generator model cannot be empty")
        }
        let modelName = rawModel.hasPrefix("models/") ? String(rawModel.dropFirst("models/".count)) : rawModel
        guard !modelName.isEmpty,
              modelName != ".",
              !modelName.contains(".."),
              !modelName.contains("/"),
              !modelName.contains("\\"),
              !modelName.contains("?"),
              !modelName.contains("#"),
              !modelName.contains(where: \.isWhitespace) else {
            throw VersaillesError.invalidInput("Gemini generator model must be a single valid URL path segment")
        }

        let endpoint = try GeneratorSupport.makeURL(
            baseURL: configuration.baseURL,
            appending: ["models", "\(modelName):streamGenerateContent"],
            queryItems: [URLQueryItem(name: "alt", value: "sse")]
        )

        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "text/event-stream"
        // Always authenticate via header so API keys never appear in request URLs or logs.
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty {
                headers["x-goog-api-key"] = revealed
            }
        }

        var payload: [String: Any] = [:]

        if let system = GeneratorSupport.systemText(from: base.messages) {
            payload["systemInstruction"] = [
                "parts": [["text": system]],
            ]
        }

        let contents: [[String: Any]] = base.messages
            .filter { $0.role != .system }
            .map { message in
                let role = message.role == .assistant ? "model" : "user"
                let parts: [[String: Any]] = message.content.map { part in
                    switch part {
                    case let .text(text):
                        return ["text": text]
                    case let .image(image):
                        return [
                            "inlineData": [
                                "mimeType": image.mimeType,
                                "data": image.data.base64EncodedString(),
                            ],
                        ]
                    }
                }
                return ["role": role, "parts": parts]
            }
        payload["contents"] = contents

        var generationConfig: [String: Any] = [:]
        if let maxOutputTokens = base.maxOutputTokens {
            generationConfig["maxOutputTokens"] = maxOutputTokens
        }
        if let temperature = base.temperature {
            generationConfig["temperature"] = temperature
        }
        if !base.stopSequences.isEmpty {
            generationConfig["stopSequences"] = base.stopSequences
        }
        if let level = base.reasoningEffort ?? configuration.reasoningEffort, !level.isEmpty {
            generationConfig["thinkingConfig"] = ["thinkingLevel": level]
        }
        if !generationConfig.isEmpty {
            payload["generationConfig"] = generationConfig
        }

        if !request.tools.isEmpty {
            let declarations = try request.tools.map { tool -> [String: Any] in
                let schema = try GeneratorSupport.parseJSONObject(
                    from: tool.parametersJSON,
                    field: "tool '\(tool.name)' parametersJSON"
                )
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": schema,
                ]
            }
            payload["tools"] = [["functionDeclarations": declarations]]

            if let toolChoice = request.toolChoice {
                payload["toolConfig"] = encodeToolConfig(toolChoice)
            }
        }

        let body = try GeneratorSupport.encodeJSON(payload)
        return HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: body,
            timeout: configuration.timeout
        )
    }

    private static func encodeToolConfig(_ choice: ToolChoice) -> [String: Any] {
        switch choice {
        case .auto:
            return ["functionCallingConfig": ["mode": "AUTO"]]
        case .none:
            return ["functionCallingConfig": ["mode": "NONE"]]
        case .required:
            return ["functionCallingConfig": ["mode": "ANY"]]
        case let .named(name):
            return [
                "functionCallingConfig": [
                    "mode": "ANY",
                    "allowedFunctionNames": [name],
                ],
            ]
        }
    }

    /// Every answer of Gemini's that ended has a reason, and one of them is the text's own end. With any other, known here or not, or with
    /// none, because the stream ended first, the text is missing the rest.
    private static func usage(of state: GeneratorSupport.StreamState) -> GenerationUsage {
        var usage = state.makeUsage()
        usage.wasCut = state.stopReason?.uppercased() != "STOP"
        return usage
    }

    private static func processSSEEvent(
        _ sseEvent: SSEEvent,
        state: inout GeneratorSupport.StreamState,
        includeToolCalls: Bool
    ) throws -> GeneratorSupport.StreamStep<RichGenerationEvent> {
        let trimmed = sseEvent.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .init()
        }

        if sseEvent.event == "error" {
            throw parseError(from: trimmed, model: state.model, apiKey: state.apiKey)
        }

        if trimmed == "[DONE]" {
            return .init(events: [.finished(usage(of: state))], isDone: true)
        }

        let json = try GeneratorSupport.parseSSEJSON(
            trimmed,
            provider: "Gemini",
            apiKey: state.apiKey
        )

        if let errorObject = json["error"] as? [String: Any] {
            throw mapErrorObject(errorObject, model: state.model, raw: trimmed, apiKey: state.apiKey)
        }

        if let modelVersion = json["modelVersion"] as? String, !modelVersion.isEmpty {
            state.model = modelVersion
        }

        if let usageMetadata = json["usageMetadata"] as? [String: Any] {
            if let promptTokens = GeneratorSupport.intValue(usageMetadata["promptTokenCount"]) {
                state.inputTokens = promptTokens
            }
            if let candidatesTokens = GeneratorSupport.intValue(usageMetadata["candidatesTokenCount"]) {
                state.outputTokens = candidatesTokens
            }
            // Implicit caching (on by default from Gemini 2.5): the cached part of the prompt, when there was one.
            if let cached = GeneratorSupport.intValue(usageMetadata["cachedContentTokenCount"]) {
                state.cachedInputTokens = cached
            }
        }

        var events: [RichGenerationEvent] = []
        var toolCallIndex = 0

        if let candidates = json["candidates"] as? [[String: Any]] {
            for candidate in candidates {
                // It may come with no more text.
                if let reason = candidate["finishReason"] as? String { state.stopReason = reason }
                guard let content = candidate["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    continue
                }

                for part in parts {
                    // Skip internal thinking summaries so planners never receive reasoning as actions.
                    if (part["thought"] as? Bool) == true {
                        continue
                    }

                    if let text = part["text"] as? String, !text.isEmpty {
                        state.recordFirstTokenIfNeeded()
                        events.append(.textDelta(text))
                    }

                    if includeToolCalls, let functionCall = part["functionCall"] as? [String: Any],
                       let name = functionCall["name"] as? String, !name.isEmpty {
                        let callID = (functionCall["id"] as? String) ?? "gemini_call_\(toolCallIndex)"
                        let argsJSON: String
                        if let args = functionCall["args"],
                           JSONSerialization.isValidJSONObject(args),
                           let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
                           let string = String(data: data, encoding: .utf8) {
                            argsJSON = string
                        } else {
                            argsJSON = "{}"
                        }

                        state.recordFirstTokenIfNeeded()
                        let delta = ToolCallDelta(
                            index: toolCallIndex,
                            id: callID,
                            name: name,
                            argumentsDelta: argsJSON
                        )
                        events.append(.toolCallDelta(delta))
                        events.append(.toolCallCompleted(ToolCall(id: callID, name: name, argumentsJSON: argsJSON)))
                        toolCallIndex += 1
                    }
                }
            }
        }

        return .init(events: events, isDone: false)
    }

    /// Bare model name for error reporting: trimmed, without any `models/` prefix, never a URL.
    static func normalizedModelName(_ rawModel: String) -> String {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
    }

    /// The errors Gemini words its own way: a bad key sent as 400 and a model that is gone.
    static func mapHTTPError(_ error: any Error, model: String) -> (any Error)? {
        if case let .http(status, bodyPreview)? = error as? VersaillesError,
           GoogleKeyRefusal.status(status, body: bodyPreview) != status {
            return VersaillesError.http(status: 401, bodyPreview: bodyPreview)
        }
        return mapModelNotFoundHTTPError(error, model: model)
    }

    /// Maps a transport-level HTTP 404 that Google reports for a retired/unavailable model
    /// (`NOT_FOUND`, "not found", or "no longer available" in the redacted body preview) to
    /// the typed `GeminiGeneratorError.modelNotFound`. Any other error keeps the generic
    /// normalized handling. The result carries only the model name: no URL, no body preview.
    static func mapModelNotFoundHTTPError(_ error: any Error, model: String) -> (any Error)? {
        guard let versaillesError = error as? VersaillesError,
              case let .http(status, bodyPreview) = versaillesError,
              status == 404 else {
            return nil
        }
        let modelName = normalizedModelName(model)
        let loweredPreview = bodyPreview.lowercased()
        let looksLikeModelNotFound = loweredPreview.contains("not_found")
            || loweredPreview.contains("not found")
            || loweredPreview.contains("no longer available")
            || (!modelName.isEmpty && bodyPreview.contains(modelName))
        guard looksLikeModelNotFound else {
            return nil
        }
        return GeminiGeneratorError.modelNotFound(model: modelName)
    }

    private static func parseError(from data: String, model: String, apiKey: Secret?) -> any Error {
        if let jsonData = data.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let errorObject = object["error"] as? [String: Any] {
                return mapErrorObject(errorObject, model: model, raw: data, apiKey: apiKey)
            }
            return mapErrorObject(object, model: model, raw: data, apiKey: apiKey)
        }
        return GeneratorSupport.mapErrorPayload(
            status: nil,
            message: data,
            fallbackProvider: "Gemini stream error",
            apiKey: apiKey
        )
    }

    private static func mapErrorObject(
        _ errorObject: [String: Any],
        model: String,
        raw: String,
        apiKey: Secret?
    ) -> any Error {
        let httpStatus = GeneratorSupport.httpStatusValue(errorObject["code"])
        let statusText = errorObject["status"] as? String
        if httpStatus == 404 || statusText == "NOT_FOUND" {
            return GeminiGeneratorError.modelNotFound(model: normalizedModelName(model))
        }
        let message = (errorObject["message"] as? String) ?? raw
        return GeneratorSupport.mapErrorPayload(
            status: httpStatus,
            message: message,
            fallbackProvider: "Gemini stream error",
            apiKey: apiKey
        )
    }
}

private extension GeneratorSupport.StreamStep where Event == RichGenerationEvent {
    func mapToGenerationEvents() -> GeneratorSupport.StreamStep<GenerationEvent> {
        let mapped = events.compactMap { event -> GenerationEvent? in
            switch event {
            case let .textDelta(text):
                return .textDelta(text)
            case let .finished(usage):
                return .finished(usage)
            case .toolCallDelta, .toolCallCompleted:
                return nil
            }
        }
        return .init(events: mapped, isDone: isDone)
    }
}
