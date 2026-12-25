import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Suite("GeminiGenerator")
struct GeminiGeneratorTests {
    @Test func buildsStreamGenerateContentRequestWithHeaderAuth() throws {
        let secret = Secret("AIzaSySuperSecretGeminiKey12345")
        let imageBytes = Data([0xFF, 0xD8, 0xFF])
        let request = RichGenerationRequest(
            base: GenerationRequest(
                messages: [
                    ChatMessage(role: .system, content: [.text("Output one action per line.")]),
                    ChatMessage(role: .user, content: [
                        .text("Inspect this screen"),
                        .image(ImagePayload(data: imageBytes, mimeType: "image/jpeg", pixelWidth: 10, pixelHeight: 10)),
                    ]),
                    ChatMessage(role: .assistant, content: [.text("click @e1")]),
                ],
                modelOverride: "models/gemini-2.5-flash",
                maxOutputTokens: 512,
                temperature: 0.1,
                stopSequences: ["STOP"]
            )
        )

        let httpRequest = try GeminiGenerator.makeHTTPRequest(
            for: request,
            configuration: .init(model: "gemini-2.5-pro", apiKey: secret)
        )

        #expect(httpRequest.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        #expect(httpRequest.headers["x-goog-api-key"] == "AIzaSySuperSecretGeminiKey12345")
        #expect(!httpRequest.url.absoluteString.contains("AIzaSy"))
        #expect(httpRequest.headers["Accept"] == "text/event-stream")

        let body = try #require(httpRequest.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(((json["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String == "Output one action per line.")

        let contents = try #require(json["contents"] as? [[String: Any]])
        #expect(contents.count == 2)
        #expect(contents[0]["role"] as? String == "user")
        #expect(contents[1]["role"] as? String == "model")
        let userParts = try #require(contents[0]["parts"] as? [[String: Any]])
        let inlineData = try #require(userParts[1]["inlineData"] as? [String: Any])
        #expect(inlineData["mimeType"] as? String == "image/jpeg")
        #expect(inlineData["data"] as? String == imageBytes.base64EncodedString())

        let generationConfig = try #require(json["generationConfig"] as? [String: Any])
        #expect(generationConfig["maxOutputTokens"] as? Int == 512)
        #expect(generationConfig["temperature"] as? Double == 0.1)
        #expect(generationConfig["stopSequences"] as? [String] == ["STOP"])
    }

    @Test func streamsSplitSSEAndSkipsThoughtParts() async throws {
        let fixture = """
        data: {"candidates":[{"content":{"parts":[{"text":"internal thinking","thought":true}]}}],"modelVersion":"gemini-2.5-flash-001"}

        data: {"candidates":[{"content":{"parts":[{"text":"type \\"olá "}]}}],"modelVersion":"gemini-2.5-flash-001"}

        data: {"candidates":[{"content":{"parts":[{"text":"Lisboa\\" @e7"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":55,"candidatesTokenCount":9,"totalTokenCount":64},"modelVersion":"gemini-2.5-flash-001"}

        """
        let transport = ScriptedSSEHTTPTransport(
            steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 9)
        )
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash", apiKey: Secret("AIzaSyFakeKey123456789")),
            transport: transport
        )

        var text = ""
        var usage: GenerationUsage?
        for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("type")])])) {
            switch event {
            case let .textDelta(delta): text.append(delta)
            case let .finished(item): usage = item
            }
        }

        #expect(text == #"type "olá Lisboa" @e7"#)
        #expect(usage?.model == "gemini-2.5-flash-001")
        #expect(usage?.inputTokens == 55)
        #expect(usage?.outputTokens == 9)
        #expect(usage?.timeToFirstToken != nil)
    }

    @Test func emitsFunctionCallsInRichMode() async throws {
        let fixture = """
        data: {"candidates":[{"content":{"parts":[{"functionCall":{"id":"g1","name":"open_app","args":{"name":"Mail"}}}]}}],"usageMetadata":{"promptTokenCount":20,"candidatesTokenCount":6}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash", apiKey: Secret("AIzaSyFakeKey123456789")),
            transport: transport
        )

        var completed: [ToolCall] = []
        for try await event in generator.generateRich(RichGenerationRequest(
            base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("open Mail")])]),
            tools: [ToolDefinition(name: "open_app", description: "Opens app")]
        )) {
            if case let .toolCallCompleted(call) = event {
                completed.append(call)
            }
        }

        #expect(completed == [ToolCall(id: "g1", name: "open_app", argumentsJSON: #"{"name":"Mail"}"#)])
    }

    @Test func mapsMidStreamErrorRedactedAndTruncated() async {
        let secret = "AIzaSyLeakTestSecret99999999"
        let filler = String(repeating: "z", count: 380)
        let fixture = """
        data: {"candidates":[{"content":{"parts":[{"text":"open "}]}}]}

        data: {"error":{"code":503,"message":"Unavailable key=\(secret) \(filler)","status":"UNAVAILABLE"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash", apiKey: Secret(secret)),
            transport: transport
        )

        var text = ""
        var caught: VersaillesError?
        do {
            for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("open")])])) {
                if case let .textDelta(chunk) = event { text.append(chunk) }
            }
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        #expect(text == "open ")
        guard case let .http(status, preview) = caught else {
            Issue.record("Expected VersaillesError.http, got \(String(describing: caught))")
            return
        }
        #expect(status == 503)
        #expect(preview.count <= 300)
        #expect(!preview.contains(secret))
    }

    @Test func mapsTransport404ModelNotFoundToTypedError() async {
        // Message shape returned by Google for a retired model (HTTP 404, status
        // NOT_FOUND), as surfaced by URLSessionTransport as VersaillesError.http.
        let bodyPreview = """
        {"error":{"code":404,"message":"This model models/gemini-2.5-flash is no longer available to new users.","status":"NOT_FOUND"}}
        """
        let secret = "AIzaSyTransport404Secret9999"
        let transport = ScriptedSSEHTTPTransport(steps: [
            .fail(VersaillesError.http(status: 404, bodyPreview: bodyPreview)),
        ])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash", apiKey: Secret(secret)),
            transport: transport
        )

        var caught: GeminiGeneratorError?
        do {
            for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
        } catch let error as GeminiGeneratorError {
            caught = error
        } catch {
            Issue.record("Expected GeminiGeneratorError, got \(error)")
        }

        #expect(caught == .modelNotFound(model: "gemini-2.5-flash"))
        #expect(caught?.description == "Gemini model not found: gemini-2.5-flash")
        // The typed error carries only the model name: no URL, no body preview, no secret.
        #expect(!(caught?.description.contains("https://") ?? true))
        #expect(!(caught?.description.contains(secret) ?? true))
        #expect(!(caught?.description.contains("NOT_FOUND") ?? true))
    }

    @Test func mapsMidStream404NotFoundToTypedError() async {
        let fixture = """
        data: {"error":{"code":404,"message":"This model models/gemini-2.5-flash is no longer available to new users.","status":"NOT_FOUND"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = GeminiGenerator(
            configuration: .init(model: "models/gemini-2.5-flash", apiKey: Secret("AIzaSyFakeKey123456789")),
            transport: transport
        )

        var caught: GeminiGeneratorError?
        do {
            for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
        } catch let error as GeminiGeneratorError {
            caught = error
        } catch {
            Issue.record("Expected GeminiGeneratorError, got \(error)")
        }

        // `models/` prefix is stripped so the error names the bare model only.
        #expect(caught == .modelNotFound(model: "gemini-2.5-flash"))
    }

    @Test func keepsGenericHTTPErrorFor404WithoutModelNotFoundMarkers() async {
        let transport = ScriptedSSEHTTPTransport(steps: [
            .fail(VersaillesError.http(status: 404, bodyPreview: "missing route")),
        ])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-3.5-flash-lite", apiKey: Secret("AIzaSyFakeKey123456789")),
            transport: transport
        )

        var caught: VersaillesError?
        do {
            for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        guard case let .http(status, preview) = caught else {
            Issue.record("Expected VersaillesError.http, got \(String(describing: caught))")
            return
        }
        #expect(status == 404)
        #expect(preview == "missing route")
    }

    @Test(.timeLimit(.minutes(5))) func cancelsImmediately() async {
        let transport = ScriptedSSEHTTPTransport(steps: [
            .text("data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"wait\"}]}}]}\n\n"),
            .waitUntilCancelled,
        ])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash"),
            transport: transport
        )

        // Cancel only once the stream is open. A fixed sleep raced the generator: under load the cancel came
        // before the transport stream was opened, nothing was ever cancelled and waitForCancellation() never returned.
        let (firstEvent, firstEventSeen) = AsyncStream.makeStream(of: Void.self)
        let consumer = Task {
            defer { firstEventSeen.finish() }
            var caught: VersaillesError?
            do {
                for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {
                    firstEventSeen.yield()
                }
            } catch let error as VersaillesError {
                caught = error
            } catch {
                Issue.record("Expected VersaillesError, got \(error)")
            }
            return caught
        }

        var firstEvents = firstEvent.makeAsyncIterator()
        guard await firstEvents.next() != nil else {
            Issue.record("The generator ended before its first event")
            return
        }
        consumer.cancel()
        await transport.waitForCancellation()
        let caught = await consumer.value

        // Swift's AsyncThrowingStream returns nil when the consumer task is cancelled mid-await,
        // or surfaces .cancelled if the producer finishes throwing first.
        #expect(caught == nil || caught == .cancelled)
        #expect(transport.cancelledStreamCount() == 1)
    }

    @Test func discardsSensitiveQueryFromBaseURL() throws {
        let baseURL = try #require(URL(string: "https://generativelanguage.googleapis.com/v1beta?api_key=supersecretqueryvalue"))
        let httpRequest = try GeminiGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])),
            configuration: .init(baseURL: baseURL, model: "gemini-2.5-flash", apiKey: Secret("AIzaSyFakeKey123456789"))
        )
        #expect(httpRequest.url.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        #expect(!httpRequest.url.absoluteString.contains("supersecretqueryvalue"))
    }

    @Test func scrubsOpaqueLiteralSecretFromMidStreamError() async {
        let opaqueSecret = "plaingeminisecret123456"
        let fixture = """
        data: {"error":{"code":400,"message":"rejected: \(opaqueSecret) for this account"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash", apiKey: Secret(opaqueSecret)),
            transport: transport
        )

        var caught: VersaillesError?
        do {
            for try await _ in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {}
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        guard case let .http(status, preview) = caught else {
            Issue.record("Expected VersaillesError.http, got \(String(describing: caught))")
            return
        }
        #expect(status == 400)
        #expect(!preview.contains(opaqueSecret))
        #expect(preview.contains("<redacted>"))
    }

    @Test func failsWhen200ResponseIsNotSSE() async {
        let transport = ScriptedSSEHTTPTransport(steps: [.text("{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"hi\"}]}}]}\n")])
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-2.5-flash"),
            transport: transport
        )

        var sawFinished = false
        var caught: VersaillesError?
        do {
            for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])) {
                if case .finished = event { sawFinished = true }
            }
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        #expect(!sawFinished)
        guard case .decoding = caught else {
            Issue.record("Expected VersaillesError.decoding, got \(String(describing: caught))")
            return
        }
    }

    @Test func rejectsInvalidModelPathSegments() {
        let invalidModels = [
            "",
            "   ",
            "models/",
            "../evil?alt=plain#frag",
            ".",
            "..",
            "a/b",
            "models/foo bar",
            "gemini..flash",
            "gemini\\flash",
        ]

        for model in invalidModels {
            do {
                _ = try GeminiGenerator.makeHTTPRequest(
                    for: RichGenerationRequest(base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])),
                    configuration: .init(model: model)
                )
                Issue.record("Expected invalidInput for model '\(model)'")
            } catch let error as VersaillesError {
                guard case .invalidInput = error else {
                    Issue.record("Expected invalidInput for model '\(model)', got \(error)")
                    return
                }
            } catch {
                Issue.record("Expected VersaillesError for model '\(model)', got \(error)")
            }
        }
    }
}
