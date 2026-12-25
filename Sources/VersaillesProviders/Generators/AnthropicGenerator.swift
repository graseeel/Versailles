import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Portable streaming generator for the Anthropic Messages API (`stream: true`).
public struct AnthropicGenerator: GeneratorProvider, Sendable {
    /// Default Anthropic API version header.
    public static let defaultAPIVersion = "2023-06-01"
    /// Default `max_tokens` required by Anthropic when a request does not specify one.
    public static let defaultMaxOutputTokens = 4096

    /// Configuration for an Anthropic Messages API endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the default Anthropic endpoint.
        public static let defaultBaseURL = URL(string: "https://api.anthropic.com")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var apiVersion: String
        public var defaultMaxOutputTokens: Int
        public var extraHeaders: [String: String]
        public var timeout: Duration?
        public var capabilities: Set<Capability>
        /// Effort sent when a request sets none (`output_config.effort`). Nil sends nothing.
        ///
        /// `low` is the lowest effort of the Claude 5 models. Effort does not turn thinking off. Claude Haiku 5.5
        /// takes `thinking: disabled` (other Claude 5 models answer 400 to it), and gets it only when a request
        /// says so (`GenerationRequest.thinking`): off for everything, the planner answered wrong more often. A model
        /// that does not take the effort field answers 400, and the request is then sent once more without it (see
        /// `effortLadder`).
        /// https://docs.claude.com/en/docs/build-with-claude/effort
        public var reasoningEffort: String?
        /// Marks the system prompt as a cacheable prefix (`cache_control`); see `systemPayload`.
        public var promptCaching: Bool

        public init(
            id: ProviderID = ProviderID(rawValue: "anthropic"),
            displayName: String = "Anthropic",
            baseURL: URL = defaultBaseURL,
            model: String,
            apiKey: Secret? = nil,
            apiVersion: String = AnthropicGenerator.defaultAPIVersion,
            defaultMaxOutputTokens: Int = AnthropicGenerator.defaultMaxOutputTokens,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
            reasoningEffort: String? = "low",
            promptCaching: Bool = true
        ) {
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.apiVersion = apiVersion
            self.defaultMaxOutputTokens = max(1, defaultMaxOutputTokens)
            self.extraHeaders = extraHeaders
            self.timeout = timeout
            self.capabilities = capabilities
            self.reasoningEffort = reasoningEffort
            self.promptCaching = promptCaching
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.generator
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }

    public let configuration: Configuration
    private let transport: any HTTPTransport
    private let effortMemory: GeneratorSupport.EffortMemory
    /// Shared by every instance: the app builds its providers again for each invocation, and a model that
    /// refused the effort must not be asked with it again while the app runs.
    private static let processEffortMemory = GeneratorSupport.EffortMemory()

    public init(configuration: Configuration, transport: any HTTPTransport = URLSessionTransport()) {
        self.init(configuration: configuration, transport: transport, effortMemory: Self.processEffortMemory)
    }

    /// With a memory of its own, so one test's refusals do not reach another's.
    init(configuration: Configuration, transport: any HTTPTransport, effortMemory: GeneratorSupport.EffortMemory) {
        self.configuration = configuration
        self.transport = transport
        self.effortMemory = effortMemory
    }

    public var canTurnThinkingOff: Bool { Self.acceptsThinkingOff(model: configuration.model) }

    /// What the memory is kept under: a proxy's refusal says nothing about another endpoint.
    private func memoryKey(model: String) -> String {
        "\(configuration.baseURL.absoluteString) \(model)"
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
            model: memoryKey(model: selectedModel),
            memory: effortMemory
        ) { effort in
            var configured = config
            if request.reasoningEffort == nil { configured.reasoningEffort = effort }
            let attempt = configured
            return GeneratorSupport.runStream(
                providerName: "Anthropic",
                apiKey: attempt.apiKey,
                requiredTerminator: "message_stop",
                buildRequest: { try Self.makeHTTPRequest(for: richRequest, configuration: attempt) },
                transport: transport,
                initialModel: selectedModel,
                reasoningEffort: request.reasoningEffort ?? attempt.reasoningEffort,
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: false)
                        .mapToGenerationEvents()
                },
                finalize: { state in
                    [.finished(state.makeUsage())]
                }
            )
        }
    }

    /// The efforts to try, lowest first, when a request sets none: the configured default, then nothing.
    static func effortLadder(for request: RichGenerationRequest, configuration: Configuration) -> [String?] {
        if let own = request.base.reasoningEffort, !own.isEmpty { return [own] }
        guard let effort = configuration.reasoningEffort, !effort.isEmpty else { return [nil] }
        return [effort, nil]
    }

    /// Streams text, `tool_use` deltas, completed tool calls, and usage accounting.
    public func generateRich(_ request: RichGenerationRequest) -> AsyncThrowingStream<RichGenerationEvent, Error> {
        let config = configuration
        let selectedModel = request.base.modelOverride ?? config.model
        let transport = transport
        return GeneratorSupport.withEffortFallback(
            ladder: Self.effortLadder(for: request, configuration: config),
            model: memoryKey(model: selectedModel),
            memory: effortMemory
        ) { effort in
            var configured = config
            if request.base.reasoningEffort == nil { configured.reasoningEffort = effort }
            let attempt = configured
            return GeneratorSupport.runStream(
                providerName: "Anthropic",
                apiKey: attempt.apiKey,
                requiredTerminator: "message_stop",
                buildRequest: { try Self.makeHTTPRequest(for: request, configuration: attempt) },
                transport: transport,
                initialModel: selectedModel,
                reasoningEffort: request.base.reasoningEffort ?? attempt.reasoningEffort,
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: true)
                },
                finalize: { state in
                    var events = state.toolCalls.finalizeAll().map { RichGenerationEvent.toolCallCompleted($0) }
                    events.append(.finished(state.makeUsage()))
                    return events
                }
            )
        }
    }

    /// Builds the portable `HTTPRequest` for Anthropic `/v1/messages`.
    static func makeHTTPRequest(
        for request: RichGenerationRequest,
        configuration: Configuration
    ) throws -> HTTPRequest {
        let base = request.base
        let model = (base.modelOverride ?? configuration.model).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw VersaillesError.invalidInput("Anthropic generator model cannot be empty")
        }

        let endpoint = try GeneratorSupport.makeURL(
            baseURL: configuration.baseURL,
            suffix: ["v1", "messages"],
            deduplicatingLastExisting: ["v1"]
        )

        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "text/event-stream"
        headers.merge(OpenCodeSession.headers(for: configuration.baseURL)) { _, new in new }
        headers["anthropic-version"] = configuration.apiVersion
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty {
                headers["x-api-key"] = revealed
                // OpenCode documents only the bearer form, on this route too.
                if configuration.baseURL.host?.lowercased() == "opencode.ai" {
                    headers["Authorization"] = "Bearer \(revealed)"
                }
            }
        }

        let messages: [[String: Any]] = base.messages
            .filter { $0.role != .system }
            .map { message in
                let blocks: [[String: Any]] = message.content.map { part in
                    switch part {
                    case let .text(text):
                        return ["type": "text", "text": text]
                    case let .image(image):
                        return [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": image.mimeType,
                                "data": image.data.base64EncodedString(),
                            ],
                        ]
                    }
                }
                return [
                    "role": message.role.rawValue,
                    "content": blocks,
                ]
            }

        var payload: [String: Any] = [
            "model": model,
            "stream": true,
            "max_tokens": base.maxOutputTokens ?? configuration.defaultMaxOutputTokens,
            "messages": messages,
        ]

        if let system = GeneratorSupport.systemText(from: base.messages) {
            payload["system"] = systemPayload(system, configuration: configuration)
        }
        if let temperature = base.temperature, acceptsSamplingParameters(model: model) {
            payload["temperature"] = temperature
        }
        if let effort = base.reasoningEffort ?? configuration.reasoningEffort, !effort.isEmpty {
            payload["output_config"] = ["effort": effort]
        }
        if base.thinking == .off, acceptsThinkingOff(model: model) {
            payload["thinking"] = ["type": "disabled"]
        }
        if !base.stopSequences.isEmpty {
            payload["stop_sequences"] = base.stopSequences
        }
        if !request.tools.isEmpty {
            payload["tools"] = try request.tools.map { tool -> [String: Any] in
                let schema = try GeneratorSupport.parseJSONObject(
                    from: tool.parametersJSON,
                    field: "tool '\(tool.name)' parametersJSON"
                )
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": schema,
                ]
            }
            if let toolChoice = request.toolChoice {
                payload["tool_choice"] = encodeToolChoice(toolChoice)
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

    /// Claude 4.6 and later (4-6, 5-x) refuse `temperature`, `top_p` and `top_k` with HTTP 400
    /// (`"temperature" is deprecated for this model.`). Older models and names this does not recognize keep them.
    static func acceptsSamplingParameters(model: String) -> Bool {
        let lowered = model.lowercased()
        let numbers = lowered.split(separator: "-").compactMap { part -> Int? in
            // A date suffix such as 20250514 is not a version number.
            part.count <= 2 ? Int(part) : nil
        }
        guard lowered.hasPrefix("claude"), let major = numbers.first else { return true }
        let minor = numbers.count > 1 ? numbers[1] : 0
        if major >= 5 { return false }
        return !(major == 4 && minor >= 6)
    }

    /// Claude Haiku 5.x takes `thinking: {"type": "disabled"}` at effort `high` or below. The Opus, Sonnet and Fable
    /// models of its generation answer 400, and older Haiku models do not think unless asked.
    /// https://platform.claude.com/docs/en/build-with-claude/thinking/adaptive
    static func acceptsThinkingOff(model: String) -> Bool {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("claude-haiku-5")
    }

    /// The system prompt, marked as the end of a cacheable prefix when `promptCaching` is on: one text block with
    /// `cache_control: {"type": "ephemeral"}` (5-minute cache, refreshed on each hit). The planner keeps every
    /// request-dependent part out of the system message, so this prefix is the same bytes on every call. Below the
    /// model's minimum (512 tokens on the 5.5 models) the API simply does not cache; the request is not refused.
    /// https://platform.claude.com/docs/en/build-with-claude/prompt-caching
    static func systemPayload(_ system: String, configuration: Configuration) -> Any {
        guard configuration.promptCaching else { return system }
        return [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]] as [String: Any]]
    }

    private static func encodeToolChoice(_ choice: ToolChoice) -> [String: Any] {
        switch choice {
        case .auto: return ["type": "auto"]
        case .none: return ["type": "none"]
        case .required: return ["type": "any"]
        case let .named(name):
            return ["type": "tool", "name": name]
        }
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
            throw parseError(from: trimmed, apiKey: state.apiKey)
        }

        let json = try GeneratorSupport.parseSSEJSON(
            trimmed,
            provider: "Anthropic",
            apiKey: state.apiKey
        )
        let eventType = sseEvent.event ?? (json["type"] as? String) ?? ""

        switch eventType {
        case "ping":
            return .init()

        case "error":
            if let errorObject = json["error"] as? [String: Any] {
                throw mapErrorObject(errorObject, raw: trimmed, apiKey: state.apiKey)
            }
            throw mapErrorObject(json, raw: trimmed, apiKey: state.apiKey)

        case "message_start":
            if let message = json["message"] as? [String: Any] {
                if let model = message["model"] as? String, !model.isEmpty {
                    state.model = model
                }
                if let usage = message["usage"] as? [String: Any] {
                    if let inputTokens = GeneratorSupport.intValue(usage["input_tokens"]) {
                        state.inputTokens = inputTokens
                    }
                    if let cached = GeneratorSupport.intValue(usage["cache_read_input_tokens"]) {
                        state.cachedInputTokens = cached
                    }
                    if let outputTokens = GeneratorSupport.intValue(usage["output_tokens"]) {
                        state.outputTokens = outputTokens
                    }
                }
            }
            return .init()

        case "content_block_start":
            guard includeToolCalls,
                  let index = GeneratorSupport.intValue(json["index"]),
                  let block = json["content_block"] as? [String: Any],
                  (block["type"] as? String) == "tool_use" else {
                return .init()
            }
            let toolID = block["id"] as? String
            let toolName = block["name"] as? String
            let delta = ToolCallDelta(index: index, id: toolID, name: toolName, argumentsDelta: "")
            state.toolCalls.append(delta)
            state.recordFirstTokenIfNeeded()
            return .init(events: [.toolCallDelta(delta)], isDone: false)

        case "content_block_delta":
            guard let delta = json["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String else {
                return .init()
            }

            switch deltaType {
            case "text_delta":
                if let text = delta["text"] as? String, !text.isEmpty {
                    state.recordFirstTokenIfNeeded()
                    return .init(events: [.textDelta(text)], isDone: false)
                }
                return .init()

            case "input_json_delta":
                guard includeToolCalls,
                      let index = GeneratorSupport.intValue(json["index"]),
                      let partialJSON = delta["partial_json"] as? String else {
                    return .init()
                }
                let toolDelta = ToolCallDelta(index: index, argumentsDelta: partialJSON)
                state.toolCalls.append(toolDelta)
                state.recordFirstTokenIfNeeded()
                return .init(events: [.toolCallDelta(toolDelta)], isDone: false)

            default:
                // Ignore thinking_delta, signature_delta, and future non-text deltas cleanly.
                return .init()
            }

        case "content_block_stop":
            guard includeToolCalls,
                  let index = GeneratorSupport.intValue(json["index"]),
                  let completed = state.toolCalls.finalize(index: index) else {
                return .init()
            }
            return .init(events: [.toolCallCompleted(completed)], isDone: false)

        case "message_delta":
            if let reason = (json["delta"] as? [String: Any])?["stop_reason"] as? String { state.stopReason = reason }
            if let usage = json["usage"] as? [String: Any] {
                if let inputTokens = GeneratorSupport.intValue(usage["input_tokens"]) {
                    state.inputTokens = inputTokens
                }
                if let cached = GeneratorSupport.intValue(usage["cache_read_input_tokens"]) {
                    state.cachedInputTokens = cached
                }
                if let outputTokens = GeneratorSupport.intValue(usage["output_tokens"]) {
                    state.outputTokens = outputTokens
                }
            }
            return .init()

        case "message_stop":
            var events: [RichGenerationEvent] = []
            if includeToolCalls {
                events.append(contentsOf: state.toolCalls.finalizeAll().map { .toolCallCompleted($0) })
            }
            events.append(.finished(state.makeUsage()))
            return .init(events: events, isDone: true)

        default:
            return .init()
        }
    }

    private static func parseError(from data: String, apiKey: Secret?) -> VersaillesError {
        if let jsonData = data.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let errorObject = object["error"] as? [String: Any] {
                return mapErrorObject(errorObject, raw: data, apiKey: apiKey)
            }
            return mapErrorObject(object, raw: data, apiKey: apiKey)
        }
        return GeneratorSupport.mapErrorPayload(
            status: nil,
            message: data,
            fallbackProvider: "Anthropic stream error",
            apiKey: apiKey
        )
    }

    private static func mapErrorObject(
        _ errorObject: [String: Any],
        raw: String,
        apiKey: Secret?
    ) -> VersaillesError {
        let errorType = errorObject["type"] as? String
        let message = (errorObject["message"] as? String) ?? raw
        let combined = errorType.map { "\($0): \(message)" } ?? message
        let status = GeneratorSupport.httpStatusValue(errorObject["status"])
        return GeneratorSupport.mapErrorPayload(
            status: status,
            message: combined,
            fallbackProvider: "Anthropic stream error",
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
