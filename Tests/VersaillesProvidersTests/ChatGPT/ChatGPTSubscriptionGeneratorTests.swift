import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestServer
import VersaillesTestSupport

@Suite("ChatGPT subscription generator", .timeLimit(.minutes(5)))
struct ChatGPTSubscriptionGeneratorTests {
    private static let token = "fake-access-token-for-tests"

    private static let helloStream = """
    event: response.created
    data: {"type":"response.created","response":{"model":"gpt-6.2-sol"}}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"Olá, "}

    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"mundo"}

    event: response.completed
    data: {"type":"response.completed","response":{"model":"gpt-6.2-sol","usage":{"input_tokens":12,"output_tokens":3}}}


    """

    private func generator(_ transport: any HTTPTransport, baseURL: URL? = nil) -> ChatGPTSubscriptionGenerator {
        var configuration = ChatGPTSubscriptionGenerator.Configuration(model: "gpt-6.2-sol")
        if let baseURL { configuration.baseURL = baseURL }
        return ChatGPTSubscriptionGenerator(
            configuration: configuration,
            tokens: TokenStub(),
            transport: transport
        )
    }

    private func run(
        _ generator: ChatGPTSubscriptionGenerator, _ request: GenerationRequest = .hello
    ) async throws -> (text: String, usage: GenerationUsage?) {
        var text = ""
        var usage: GenerationUsage?
        for try await event in generator.generate(request) {
            switch event {
            case let .textDelta(delta): text += delta
            case let .finished(value): usage = value
            }
        }
        return (text, usage)
    }

    private func failure(_ steps: [ScriptedSSEStep]) async -> ChatGPTSubscriptionError? {
        do {
            _ = try await run(generator(ScriptedSSEHTTPTransport(steps: steps)))
            return nil
        } catch { return error as? ChatGPTSubscriptionError }
    }

    @Test func readsCachedInputTokens() async throws {
        // The Responses API reports cache hits in `usage.input_tokens_details.cached_tokens`.
        let stream = """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","delta":"done"}

        event: response.completed
        data: {"type":"response.completed","response":{"model":"gpt-6.2-sol","usage":{"input_tokens":1200,"input_tokens_details":{"cached_tokens":1024},"output_tokens":1}}}


        """
        let result = try await run(generator(ScriptedSSEHTTPTransport(steps: [.text(stream)])))
        #expect(result.usage?.cachedInputTokens == 1024)
        #expect(result.usage?.wasCut == false)
        let plain = try await run(generator(ScriptedSSEHTTPTransport(steps: [.text(Self.helloStream)])))
        #expect(plain.usage?.cachedInputTokens == nil)
    }

    @Test func bodyStaysInsideThePreviewLimits() async throws {
        let transport = ScriptedSSEHTTPTransport(steps: [.text(Self.helloStream)])
        let image = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1)
        let result = try await run(generator(transport), GenerationRequest(
            messages: [
                ChatMessage(role: .system, content: [.text("Seja breve.")]),
                ChatMessage(role: .user, content: [.text("Veja"), .image(image)]),
                ChatMessage(role: .assistant, content: [.text("Vi.")]),
                ChatMessage(role: .user, content: [.text("Diga olá")]),
            ],
            maxOutputTokens: 100, temperature: 0.2, reasoningEffort: "low", stopSequences: ["FIM"]
        ))

        #expect(result.text == "Olá, mundo")
        #expect(result.usage?.inputTokens == 12)
        #expect(result.usage?.outputTokens == 3)

        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.method == "POST")
        #expect(request.headers["Authorization"] == "Bearer \(Self.token)")
        #expect(request.headers.keys.allSatisfy { $0.lowercased() != "user-agent" })

        let data = try #require(request.body)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        // Closed set: anything else (temperature, max_output_tokens, top_p...) is rejected by the preview.
        #expect(Set(body.keys) == ["model", "instructions", "input", "store", "stream", "reasoning"])
        #expect(body["store"] as? Bool == false)
        #expect(body["stream"] as? Bool == true)
        #expect(body["instructions"] as? String == "Seja breve.")
        let input = try #require(body["input"] as? [[String: Any]])
        #expect(input.compactMap { $0["role"] as? String } == ["user", "assistant", "user"])
        let parts = try #require(input[0]["content"] as? [[String: Any]])
        #expect(parts.compactMap { $0["type"] as? String } == ["input_text", "input_image"])
        #expect(parts[1]["image_url"] as? String == "data:image/png;base64,AQID")
    }

    @Test func streamsOverARealSocket() async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        server.setResponse(.init(status: 200, contentType: "text/event-stream", body: Self.helloStream), for: "/v1/responses")
        let result = try await run(generator(URLSessionTransport(), baseURL: server.url("/v1")))
        #expect(result.text == "Olá, mundo")
        #expect(server.recordedRequests.map(\.path) == ["/v1/responses"])
    }

    @Test(arguments: [
        (401, #"{"detail":"nope"}"#, ChatGPTSubscriptionError.signInRequired),
        (403, #"{"error":{"code":"subscription_sharing_user_not_eligible"}}"#, .planNotEligible),
        (403, #"{"detail":"region"}"#, .planNotEligible),
        (403, #"{"error":{"code":"subscription_sharing_route_not_supported"}}"#, .requestRejected(status: 403, reason: localizedText("rota ou recurso não suportado pela integração", "route or feature not supported by the integration"))),
        (429, #"{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#, .usageLimitReached),
        (503, #"{"error":{"code":"subscription_sharing_usage_unavailable"}}"#, .temporarilyUnavailable),
        (400, #"{"error":{"code":"subscription_sharing_unsupported_capability"}}"#, .requestRejected(status: 400, reason: localizedText("entrada ou ajuste não suportado por este modelo", "input or setting not supported by this model"))),
    ])
    func httpFailuresBecomeClearErrors(status: Int, body: String, expected: ChatGPTSubscriptionError) async throws {
        let server = try LocalHTTPServer()
        defer { server.stop() }
        server.setResponse(.init(status: status, contentType: "application/json", body: body), for: "/v1/responses")
        await #expect(throws: expected) {
            try await run(generator(URLSessionTransport(), baseURL: server.url("/v1")))
        }
    }

    @Test func usageLimitCanArriveAfterTheStreamOpened() async {
        let error = await failure([.text("""
        data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"x"}}}


        """)])
        #expect(error == .usageLimitReached)
    }

    @Test func incompleteOrTruncatedStreamsAreNotSuccess() async {
        let incomplete = await failure([.text("""
        data: {"type":"response.output_text.delta","delta":"meia"}

        data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}


        """)])
        #expect(incomplete == .cutResponse)
        #expect(incomplete?.messagePtBR == ChatGPTSubscriptionError.incompleteResponse.messagePtBR)
        let unexplained = await failure([.text("""
        data: {"type":"response.incomplete","response":{}}


        """)])
        #expect(unexplained == .incompleteResponse)
        let truncated = await failure([.text("""
        data: {"type":"response.output_text.delta","delta":"meia"}


        """)])
        #expect(truncated == .incompleteResponse)
    }

    @Test func missingSignInNeverReachesTheNetwork() async {
        let transport = ScriptedSSEHTTPTransport()
        let signedOut = ChatGPTSubscriptionGenerator(
            configuration: .init(model: "gpt-6.2-sol"),
            tokens: TokenStub(token: nil),
            transport: transport
        )
        await #expect(throws: ChatGPTSubscriptionError.signInRequired) { try await run(signedOut) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func onlyAnInferenceRefusalRejectsTheToken() async {
        func rejected(_ error: VersaillesError) async -> [Secret] {
            let tokens = TokenStub()
            _ = try? await run(ChatGPTSubscriptionGenerator(
                configuration: .init(model: "gpt-6.2-sol"), tokens: tokens,
                transport: ScriptedSSEHTTPTransport(steps: [.fail(error)])
            ))
            return await tokens.rejected
        }
        #expect(await rejected(.http(status: 401, bodyPreview: "")) == [Secret(Self.token)])
        #expect(await rejected(.http(status: 503, bodyPreview: "")).isEmpty)
        #expect(await rejected(.network("offline")).isEmpty)
    }

    @Test func messagesAreReadyForThePerson() {
        // The session loop publishes foreign errors through `String(describing:)`.
        #expect(String(describing: ChatGPTSubscriptionError.signInRequired) == localizedText("Entre de novo com o ChatGPT.", "Sign in with ChatGPT again."))
        #expect(ChatGPTSubscriptionError.signInRequired.messagePtBR == localizedText("Entre de novo com o ChatGPT.", "Sign in with ChatGPT again."))
        #expect(ChatGPTSubscriptionError.planNotEligible.messagePtBR.contains(localizedText("plano", "plan")))
        #expect(ChatGPTSubscriptionError.usageLimitReached.messagePtBR.contains(localizedText("limite", "limit")))
    }

    @Test func eligibilityURLPointsToOpenAIPlanEligibilityPage() {
        #expect(ChatGPTSubscriptionError.eligibilityURL.absoluteString == "https://help.openai.com/articles/20001542")
    }

    @Test func fourXXErrorsShowSanitizedTruncatedServerReasonWithoutLeakingToken() async {
        // Message from OpenAI is surfaced on 400.
        let withMessage = await failure([.fail(VersaillesError.http(
            status: 400,
            bodyPreview: #"{"error":{"message":"Model does not support images"}}"#
        ))])
        #expect(withMessage?.messagePtBR == localizedText(
            "O ChatGPT recusou o pedido (400): Model does not support images",
            "ChatGPT rejected the request (400): Model does not support images"))

        // Long server reason is truncated to 140 characters.
        let longText = String(repeating: "a", count: 220)
        let truncated = await failure([.fail(VersaillesError.http(
            status: 400,
            bodyPreview: #"{"error":{"message":"\#(longText)"}}"#
        ))])
        guard case let .requestRejected(400, longReason?) = truncated else {
            Issue.record("expected requestRejected with truncated reason, got \(String(describing: truncated))")
            return
        }
        #expect(longReason.count == 140)
        #expect(longReason.hasSuffix("…"))

        // Literal sent token, Bearer form, and JWT are scrubbed from the surfaced reason.
        let jwt = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signaturevalue123456"
        let leaked = await failure([.fail(VersaillesError.http(
            status: 400,
            bodyPreview: #"{"error":{"message":"Bad token \#(Self.token) and \#(jwt)"}}"#
        ))])
        let leakedMessage = leaked?.messagePtBR ?? ""
        #expect(!leakedMessage.contains(Self.token))
        #expect(!leakedMessage.contains(jwt))
        #expect(leakedMessage.contains("<redacted>"))

        // HTML bodies are ignored instead of dumped to the user.
        let html = await failure([.fail(VersaillesError.http(status: 400, bodyPreview: "<html><body>Bad Request</body></html>"))])
        #expect(html == ChatGPTSubscriptionError.requestRejected(status: 400, reason: nil))
        #expect(html?.messagePtBR == localizedText(
            "O ChatGPT recusou o pedido (400). Confira o modelo escolhido.",
            "ChatGPT rejected the request (400). Check the selected model."))
    }

    @Test func chatGPTSourcesNeverLogOrLeakTokens() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ChatGPT
            .deletingLastPathComponent() // VersaillesProvidersTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let files = [
            "Sources/VersaillesProviders/ChatGPT/ChatGPTIDToken.swift",
            "Sources/VersaillesProviders/ChatGPT/ChatGPTSession.swift",
            "Sources/VersaillesProviders/ChatGPT/ChatGPTSignIn.swift",
            "Sources/VersaillesProviders/ChatGPT/ChatGPTSubscriptionError.swift",
            "Sources/VersaillesProviders/ChatGPT/ChatGPTTokenClient.swift",
            "Sources/VersaillesProviders/Generators/ChatGPTSubscriptionGenerator.swift",
            "Sources/VersaillesRuntime/Configuration/ChatGPTSubscriptionSupport.swift",
            "Sources/VersaillesMac/AppShell/ChatGPTSignIn.swift",
        ]
        let loggingPattern = try NSRegularExpression(
            pattern: #"\b(print|debugPrint|dump|NSLog|Logger|os_log|StderrLogSink|standardOutput|standardError)\b"#
        )
        let descriptionLeakPattern = try NSRegularExpression(
            pattern: #"var\s+(?:description|debugDescription|errorDescription)\s*:\s*String\??\s*\{([^}]*)\}"#
        )
        let secretTermPattern = try NSRegularExpression(
            pattern: #"\b(token|tokens|access|refresh|identity|idToken|secret|verifier|state|nonce)\b|\.reveal\("#
        )
        let errorRevealPattern = try NSRegularExpression(
            pattern: #"(?:\bthrow\b|VersaillesError\.|ChatGPTSubscriptionError\.|ChatGPTSignInError\.)[^\n]*\.reveal\("#
        )

        for relativePath in files {
            let source = try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
            let code = stripSwiftComments(source)
            let range = NSRange(code.startIndex..<code.endIndex, in: code)

            #expect(
                loggingPattern.firstMatch(in: code, range: range) == nil,
                "Unexpected logging/stdout API in \(relativePath)"
            )
            #expect(
                errorRevealPattern.firstMatch(in: code, range: range) == nil,
                "Secret revealed in thrown error in \(relativePath)"
            )
            for match in descriptionLeakPattern.matches(in: code, range: range) {
                if let bodyRange = Range(match.range(at: 1), in: code) {
                    let body = String(code[bodyRange])
                    let bodyNSRange = NSRange(body.startIndex..<body.endIndex, in: body)
                    #expect(
                        secretTermPattern.firstMatch(in: body, range: bodyNSRange) == nil,
                        "Description property references secret term in \(relativePath): \(body)"
                    )
                }
            }
        }
    }
}

private func stripSwiftComments(_ source: String) -> String {
    var output = ""
    output.reserveCapacity(source.count)
    let chars = Array(source)
    var i = 0
    var blockDepth = 0
    var inString = false
    while i < chars.count {
        let ch = chars[i]
        let next = i + 1 < chars.count ? chars[i + 1] : "\0"
        if blockDepth > 0 {
            if ch == "/" && next == "*" { blockDepth += 1; i += 2 }
            else if ch == "*" && next == "/" { blockDepth -= 1; i += 2 }
            else { if ch == "\n" { output.append(ch) }; i += 1 }
            continue
        }
        if inString {
            output.append(ch)
            if ch == "\\" && i + 1 < chars.count {
                output.append(next)
                i += 2
            } else {
                if ch == "\"" { inString = false }
                i += 1
            }
            continue
        }
        if ch == "/" && next == "*" { blockDepth = 1; i += 2; continue }
        if ch == "/" && next == "/" {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if ch == "\"" { inString = true }
        output.append(ch)
        i += 1
    }
    return output
}

private actor TokenStub: ChatGPTTokenSource {
    private let token: String?
    private(set) var rejected: [Secret] = []

    init(token: String? = "fake-access-token-for-tests") { self.token = token }

    func accessToken() async throws -> Secret {
        guard let token else { throw ChatGPTSubscriptionError.signInRequired }
        return Secret(token)
    }

    func reject(_ access: Secret) async { rejected.append(access) }
}

private extension GenerationRequest {
    static let hello = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("Diga olá")])])
}
