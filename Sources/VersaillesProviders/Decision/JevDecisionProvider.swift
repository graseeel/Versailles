import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Portable decision provider for Jev (`POST /v1/systemone`).
///
/// Wire (measured in `bench/DecisionBench` + `docs/pesquisa/latencia-jev.md`):
/// - Body: `{ "model", "state", "questions", "assets"? }`
/// - `state` is the shared evidence both questions grade; keep all questions in
///   one request about the same subject (the grouping rule).
/// - Images go to `assets` as `{ "type": "image", "format", "data_base64" }`
///   with **pure** base64 (no `data:` prefix) and the
///   `TypeSafe-Danger-Zone-Images: true` header.
/// - One shared `URLSessionTransport` keeps the HTTP/2 connection warm.
public struct JevDecisionProvider: DecisionProvider, Sendable {
    /// Configuration for a Jev decision endpoint.
    public struct Configuration: Sendable {
        // Invariant: static compile-time URL literal for the Jev endpoint.
        public static let defaultBaseURL = URL(string: "https://api.typesafe.ai/v1")!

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
            id: ProviderID = ProviderID(rawValue: "jev"),
            displayName: String = "Jev",
            baseURL: URL = defaultBaseURL,
            model: String = "jev-1.16.0",
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            timeout: Duration? = .seconds(30),
            limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000),
            capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox, .textInput, .imageInput]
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
    public var answerTimeout: Duration? {
        configuration.baseURL.host?.lowercased() == Configuration.defaultBaseURL.host ? nil : DecisionLimits.slowerAnswerTimeout
    }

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
            maxQuestions: configuration.limits.maxQuestions, providerName: "Jev"
        )
        try Self.validateBoxAndImages(request)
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
            throw OpenCodeRefusal.explaining(
                DecisionSupport.httpError(status: response.statusCode, body: response.body, apiKey: configuration.apiKey),
                from: httpRequest.url
            )
        }
        let root = try DecisionSupport.parseJSONObject(response.body, providerName: "Jev")
        let answers = try DecisionSupport.decodeAnswers(root: root, questions: request.questions, providerName: "Jev")
        let usage = parseUsage(root: root, model: model, latency: started.duration(to: ContinuousClock.now))
        return DecisionResponse(answers: answers, usage: usage)
    }

    /// Opens the shared transport's connection to the Jev host: a HEAD with no key, no body and no model run.
    ///
    /// It used to ask a real one-question decision ("oi"), which spent a paid call every time the pill opened.
    /// What the warm-up buys is the connection (TLS + HTTP/3 with the edge, 20–90 ms measured 20/12/2026); the
    /// HEAD on the same session gets that for free, and the transport keeps it open while the app is in use.
    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    // MARK: - request building

    /// Builds the Jev wire request: `{model, state, questions, assets?}`.
    /// - Text/json evidence becomes the `state` value (single entry) or a
    ///   keyed object (several entries — the grouping rule keeps one subject).
    /// - Image evidence becomes `assets` with pure base64 and flips the
    ///   `TypeSafe-Danger-Zone-Images` header on.
    /// - Audio/video evidence is not part of the Jev wire measured here.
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
                headers["Authorization"] = "Bearer \(revealed)"
            }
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
                let format = image.mimeType
                    .split(separator: "/")
                    .last
                    .map(String.init) ?? "png"
                assets[evidence.key] = [
                    "type": "image",
                    "format": format,
                    "data_base64": image.data.base64EncodedString(),
                ]
            case .audio, .video:
                throw VersaillesError.unsupported("Jev decision provider does not accept audio/video evidence")
            }
        }
        if !assets.isEmpty {
            headers["TypeSafe-Danger-Zone-Images"] = "true"
        }

        // Wire fact (live, D2): with image assets present, `state` must be an
        // object mapping every evidence key to its asset key — the bench form
        // `{"screen": "screen_img", "target": "..."}`. A bare string state
        // alongside assets is rejected (`400 Invalid image request`).
        let state: Any
        if assets.isEmpty, stateEntries.count == 1, let only = stateEntries.first {
            state = only.1
        } else {
            var object: [String: Any] = [:]
            for (key, value) in stateEntries { object[key] = value }
            for assetKey in assets.keys.sorted() {
                let evidenceKey = assetKey
                object[evidenceKey] = assetKey
            }
            state = object
        }

        var payload: [String: Any] = [
            "model": model,
            "state": state,
            "questions": try DecisionSupport.encodeQuestions(request.questions, providerName: "Jev"),
        ]
        if !assets.isEmpty { payload["assets"] = assets }

        let endpoint = configuration.baseURL.appendingPathComponent("systemone")
        return HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: try DecisionSupport.encodeJSON(payload),
            timeout: request.timeout ?? configuration.timeout
        )
    }

    /// Box questions must reference an existing image evidence entry; image
    /// dimensions must sit in the range Jev accepts (bench measured
    /// 280–1568 px per side; a 1×1 image gets a generic 400).
    static func validateBoxAndImages(_ request: DecisionRequest) throws {
        var imageKeys = Set<String>()
        for evidence in request.evidence {
            if case let .image(image) = evidence.value {
                imageKeys.insert(evidence.key)
                guard image.pixelWidth >= 16, image.pixelHeight >= 16,
                      image.pixelWidth <= 4096, image.pixelHeight <= 4096 else {
                    throw VersaillesError.invalidInput(
                        "Jev image evidence `\(evidence.key)` is \(image.pixelWidth)×\(image.pixelHeight); expected 16–4096 px per side"
                    )
                }
                guard !image.data.isEmpty else {
                    throw VersaillesError.invalidInput("Jev image evidence `\(evidence.key)` has no data")
                }
            }
        }
        for (key, question) in request.questions {
            if case let .box(imageEvidenceKey) = question.kind {
                guard imageKeys.contains(imageEvidenceKey) else {
                    throw VersaillesError.invalidInput(
                        "Jev box question `\(key)` references image evidence `\(imageEvidenceKey)`, which is not present"
                    )
                }
            }
        }
    }

    private func parseUsage(root: [String: Any], model: String, latency: Duration) -> DecisionUsage {
        let usage = root["usage"] as? [String: Any] ?? [:]
        let inputTokens = DecisionSupport.intValue(usage["input_tokens"])
            ?? DecisionSupport.intValue(usage["total_input_tokens"])
        return DecisionUsage(model: model, inputTokens: inputTokens, latency: latency, estimatedCostUSD: nil)
    }
}
