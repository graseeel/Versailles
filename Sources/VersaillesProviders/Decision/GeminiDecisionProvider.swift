import Foundation
import VersaillesCore

/// Portable decision provider for Google Gemini Decision (`POST /v1beta/decisions`).
///
/// Wire (measured in `bench/DecisionBench`):
/// - Body: `{ "model", "input", "questions" }`
/// - `input` is a plain string for text-only evidence, or an array of blocks
///   `{ "type", "data", "mime_type" }` for multimodal evidence (pure base64).
/// - Auth via `x-goog-api-key` header (never in the URL).
public struct GeminiDecisionProvider: DecisionProvider, Sendable {
    /// Configuration for a Gemini decision endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the Gemini endpoint.
        public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var extraHeaders: [String: String]
        public var timeout: Duration?
        public var limits: DecisionLimits
        public var capabilities: Set<Capability>

        public init(
            id: ProviderID = ProviderID(rawValue: "gemini-decision"),
            displayName: String = "Google Gemini Decision",
            baseURL: URL = defaultBaseURL,
            model: String = "gemini-decision-2",
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = .seconds(30),
            limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000),
            // Live wire fact (D3): Gemini Decision supports only
            // choice/noul/score — `box` is rejected with 400. Advertising
            // `.decisionBox` would make the registry route box questions
            // here and fail; video blocks are encoded but unadvertised
            // until measured live.
            capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .textInput, .imageInput, .audioInput]
        ) {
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

    public init(configuration: Configuration = Configuration(), transport: any HTTPTransport = URLSessionTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    public func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        let started = ContinuousClock.now
        let model = (request.modelOverride ?? configuration.model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try DecisionSupport.validatePreflight(
            request: request, model: model,
            maxQuestions: configuration.limits.maxQuestions, providerName: "Gemini decision"
        )
        // Live wire fact (D3): `box` is not a supported question type here.
        // Fail pre-flight as unsupported instead of spending a call on a 400.
        for (key, question) in request.questions {
            if case .box = question.kind {
                throw VersaillesError.unsupported(
                    "Gemini decision provider does not support `box` questions; route them to a box-capable provider (e.g. Jev)"
                )
            }
            _ = key
        }
        let httpRequest = try Self.makeHTTPRequest(for: request, model: model, configuration: configuration)
        let response: HTTPResponse
        do {
            response = try await transport.send(httpRequest)
        } catch let error as VersaillesError {
            throw error
        } catch {
            throw DecisionSupport.networkError(error.localizedDescription, apiKey: configuration.apiKey)
        }
        guard (200..<300).contains(response.statusCode) else {
            let status = GoogleKeyRefusal.status(response.statusCode, body: String(decoding: response.body, as: UTF8.self))
            throw DecisionSupport.httpError(status: status, body: response.body, apiKey: configuration.apiKey)
        }
        let root = try DecisionSupport.parseJSONObject(response.body, providerName: "Gemini")
        let answers = try DecisionSupport.decodeAnswers(root: root, questions: request.questions, providerName: "Gemini")
        let usage = parseUsage(root: root, model: model, latency: started.duration(to: ContinuousClock.now))
        return DecisionResponse(answers: answers, usage: usage)
    }

    /// Opens the shared transport's connection to the Gemini host without a key or a model call (see Jev's).
    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    // MARK: - request building

    /// Builds the Gemini decision wire request: `{model, input, questions}`.
    /// Text-only evidence collapses to a plain string; any image/audio/video
    /// evidence switches `input` to the block array form.
    static func makeHTTPRequest(
        for request: DecisionRequest,
        model: String,
        configuration: Configuration
    ) throws -> HTTPRequest {
        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty {
                headers["x-goog-api-key"] = revealed
            }
        }

        let input: Any
        let hasMultimodal = request.evidence.contains { evidence in
            switch evidence.value {
            case .text, .json: return false
            case .image, .audio, .video: return true
            }
        }
        if hasMultimodal {
            var blocks: [[String: Any]] = []
            for evidence in request.evidence {
                switch evidence.value {
                case let .text(text):
                    blocks.append(["type": "text", "text": text])
                case let .json(json):
                    blocks.append(["type": "text", "text": json])
                case let .image(image):
                    blocks.append([
                        "type": "image",
                        "data": image.data.base64EncodedString(),
                        "mime_type": image.mimeType,
                    ])
                case let .audio(audio):
                    blocks.append([
                        "type": "audio",
                        "data": audio.data.base64EncodedString(),
                        "mime_type": audio.mimeType,
                    ])
                case let .video(data, mimeType):
                    blocks.append([
                        "type": "video",
                        "data": data.base64EncodedString(),
                        "mime_type": mimeType,
                    ])
                }
            }
            input = blocks
        } else {
            let texts = request.evidence.compactMap { evidence -> String? in
                switch evidence.value {
                case let .text(text): return text
                case let .json(json): return json
                default: return nil
                }
            }
            input = texts.joined(separator: "\n")
        }

        let payload: [String: Any] = [
            "model": model,
            "input": input,
            "questions": try DecisionSupport.encodeQuestions(request.questions, providerName: "Gemini decision"),
        ]
        let endpoint = configuration.baseURL.appendingPathComponent("decisions")
        return HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: try DecisionSupport.encodeJSON(payload),
            timeout: request.timeout ?? configuration.timeout
        )
    }

    private func parseUsage(root: [String: Any], model: String, latency: Duration) -> DecisionUsage {
        let usage = root["usage"] as? [String: Any] ?? [:]
        let inputTokens = DecisionSupport.intValue(usage["total_input_tokens"])
            ?? DecisionSupport.intValue(usage["input_tokens"])
        return DecisionUsage(model: model, inputTokens: inputTokens, latency: latency, estimatedCostUSD: nil)
    }
}
