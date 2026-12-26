import Foundation
import VersaillesCore

/// Text generator billed to the person's own ChatGPT plan ("Sign in with ChatGPT").
///
/// Speaks the public Responses API at `api.openai.com`, within the preview limits: `store: false`,
/// `stream: true`, system text in `instructions`, and none of the unsupported fields. From a
/// `GenerationRequest`, `temperature` and `maxOutputTokens` are unsupported by the preview and
/// `stopSequences` does not exist in the Responses API, so those three are not sent.
/// https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations
public struct ChatGPTSubscriptionGenerator: GeneratorProvider, Sendable {
    public struct Configuration: Sendable {
        public static let defaultID = ProviderID(rawValue: "chatgpt")
        public static let defaultDisplayName = localizedText("ChatGPT (seu plano)", "ChatGPT (your plan)")
        // Invariant: static compile-time URL literal.
        public static let defaultBaseURL = URL(string: "https://api.openai.com/v1")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var timeout: Duration?
        public var capabilities: Set<Capability>
        /// Reasoning effort sent when a request sets none (`reasoning.effort`). Nil sends nothing.
        ///
        /// `none` where the model takes it, then `low` (every reasoning model does), then no field: each refusal
        /// (HTTP 400) is answered by one more request with the next, and remembered per model.
        /// https://platform.openai.com/docs/guides/reasoning
        public var reasoningEffort: String?

        public init(
            id: ProviderID = defaultID,
            displayName: String = defaultDisplayName,
            baseURL: URL = defaultBaseURL,
            model: String,
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
            reasoningEffort: String? = "none"
        ) {
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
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
    private let tokens: any ChatGPTTokenSource
    private let transport: any HTTPTransport
    private let effortMemory: GeneratorSupport.EffortMemory

    /// `tokens` is asked once per request, so a renewed token is always picked up.
    public init(
        configuration: Configuration,
        tokens: any ChatGPTTokenSource,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.init(configuration: configuration, tokens: tokens, transport: transport, effortMemory: .process)
    }

    /// With a memory of its own, so one test's refusals do not reach another's.
    init(
        configuration: Configuration,
        tokens: any ChatGPTTokenSource,
        transport: any HTTPTransport,
        effortMemory: GeneratorSupport.EffortMemory
    ) {
        self.configuration = configuration
        self.tokens = tokens
        self.transport = transport
        self.effortMemory = effortMemory
    }

    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let sent = SentToken()
        let configuration = configuration
        let tokens = tokens
        let transport = transport
        return GeneratorSupport.withEffortFallback(
            ladder: Self.effortLadder(for: request, configuration: configuration),
            baseURL: configuration.baseURL,
            model: request.modelOverride ?? configuration.model,
            memory: effortMemory,
            isRefusal: { error in
                if case .requestRejected(400, _)? = error as? ChatGPTSubscriptionError { return true }
                return false
            }
        ) { effort in
            var attempt = request
            if request.reasoningEffort == nil { attempt.reasoningEffort = effort }
            let sentRequest = attempt
            return GeneratorSupport.runStream(
                providerName: "ChatGPT",
                requiredTerminator: "response.completed",
                buildRequest: {
                    let body = try Self.makeBody(for: sentRequest, configuration: configuration)
                    let token = try await tokens.accessToken()
                    await sent.set(token)
                    return HTTPRequest(
                        url: try GeneratorSupport.makeURL(baseURL: configuration.baseURL, suffix: ["responses"]),
                        method: "POST",
                        headers: [
                            "Authorization": "Bearer \(token.reveal())",
                            "Content-Type": "application/json",
                            "Accept": "text/event-stream",
                        ],
                        body: body,
                        timeout: configuration.timeout
                    )
                },
                transport: transport,
                initialModel: sentRequest.modelOverride ?? configuration.model,
                reasoningEffort: sentRequest.reasoningEffort,
                httpErrorMapper: { error in
                    let token = await sent.value
                    if let mapped = Self.mapError(error, token: token) {
                        if mapped == .signInRequired, let token { await tokens.reject(token) }
                        return mapped
                    }
                    return GeneratorSupport.normalizeError(error, cancelled: false, apiKey: token)
                },
                processEvent: Self.process,
                finalize: { _ in [] }
            )
        }
    }

    /// The efforts to try, lowest first, when a request sets none: the configured default, then `low`, then nothing.
    static func effortLadder(for request: GenerationRequest, configuration: Configuration) -> [String?] {
        if let own = request.reasoningEffort, !own.isEmpty { return [own] }
        guard let effort = configuration.reasoningEffort, !effort.isEmpty else { return [nil] }
        var ladder: [String?] = [effort]
        if effort != "low" { ladder.append("low") }
        ladder.append(nil)
        return ladder
    }

    // MARK: - Request

    private static func makeBody(for request: GenerationRequest, configuration: Configuration) throws -> Data {
        let model = request.modelOverride ?? configuration.model
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VersaillesError.invalidInput("ChatGPT model cannot be empty")
        }
        let input = request.messages.filter { $0.role != .system }.map(encodeMessage)
        guard !input.isEmpty else {
            throw VersaillesError.invalidInput("ChatGPT requests need at least one user message")
        }
        var payload: [String: Any] = ["model": model, "input": input, "store": false, "stream": true]
        if let instructions = GeneratorSupport.systemText(from: request.messages) {
            payload["instructions"] = instructions
        }
        if let effort = request.reasoningEffort, !effort.isEmpty {
            payload["reasoning"] = ["effort": effort]
        }
        return try GeneratorSupport.encodeJSON(payload)
    }

    private static func encodeMessage(_ message: ChatMessage) -> [String: Any] {
        let parts: [[String: Any]] = message.content.map { part in
            switch part {
            case let .text(text):
                return ["type": message.role == .assistant ? "output_text" : "input_text", "text": text]
            case let .image(image):
                return ["type": "input_image", "image_url": GeneratorSupport.dataURL(for: image)]
            }
        }
        return ["role": message.role.rawValue, "content": parts]
    }

    // MARK: - Stream

    private static func process(
        _ sseEvent: SSEEvent, state: inout GeneratorSupport.StreamState
    ) throws -> GeneratorSupport.StreamStep<GenerationEvent> {
        let json = try GeneratorSupport.parseSSEJSON(sseEvent.data, provider: "ChatGPT")
        let response = json["response"] as? [String: Any]
        switch json["type"] as? String {
        case "response.output_text.delta":
            guard let delta = json["delta"] as? String, !delta.isEmpty else { return .init() }
            state.recordFirstTokenIfNeeded()
            return .init(events: [.textDelta(delta)])
        case "response.completed":
            if let model = response?["model"] as? String, !model.isEmpty { state.model = model }
            let usage = response?["usage"] as? [String: Any]
            state.inputTokens = GeneratorSupport.intValue(usage?["input_tokens"])
            state.outputTokens = GeneratorSupport.intValue(usage?["output_tokens"])
            state.cachedInputTokens = GeneratorSupport.intValue((usage?["input_tokens_details"] as? [String: Any])?["cached_tokens"])
            state.stopReason = "completed"
            return .init(events: [.finished(state.makeUsage())], isDone: true)
        case "response.incomplete":
            let reason = (response?["incomplete_details"] as? [String: Any])?["reason"] as? String
            throw GeneratorSupport.wasCut(stoppedBy: reason) == true ? ChatGPTSubscriptionError.cutResponse : .incompleteResponse
        case "response.failed":
            let error = response?["error"] as? [String: Any]
            throw ChatGPTSubscriptionError.inference(status: nil, body: error?["code"] as? String ?? "")
        case "error":
            let nested = json["error"] as? [String: Any]
            let code = json["code"] as? String ?? nested?["code"] as? String ?? ""
            throw ChatGPTSubscriptionError.inference(status: nil, body: code)
        default:
            return .init()
        }
    }

    private static func mapError(_ error: any Error, token: Secret?) -> ChatGPTSubscriptionError? {
        if let error = error as? ChatGPTSubscriptionError { return error }
        switch error as? VersaillesError {
        case let .http(status, bodyPreview)?:
            return .inference(status: status, body: bodyPreview, secret: token)
        case .decoding?:
            // Unreadable or cut before `response.completed`: either way there is no full answer.
            return .incompleteResponse
        default:
            return nil
        }
    }
}

/// The token one generation actually sent; empty when it failed before the request.
private actor SentToken {
    private(set) var value: Secret?
    func set(_ token: Secret) { value = token }
}
