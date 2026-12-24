import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Suite("AnthropicGenerator")
struct AnthropicGeneratorTests {
    @Test func openCodeGetsTheBearerFormTooAndNobodyElseDoes() throws {
        let request = RichGenerationRequest(base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("oi")])]))
        func sent(to address: String) throws -> HTTPRequest {
            try AnthropicGenerator.makeHTTPRequest(for: request, configuration: .init(
                baseURL: #require(URL(string: address)), model: "claude-haiku-5-5", apiKey: Secret("fake-key-for-tests")))
        }
        let openCode = try sent(to: "https://opencode.ai/inference/anthropic")
        #expect(openCode.url.absoluteString == "https://opencode.ai/inference/anthropic/v1/messages")
        #expect(openCode.headers["Authorization"] == "Bearer fake-key-for-tests")
        #expect(openCode.headers["x-api-key"] == "fake-key-for-tests")
        for other in ["https://api.anthropic.com", "https://api.quebragalho.dev", "https://opencode.ai.example.com"] {
            #expect(try sent(to: other).headers["Authorization"] == nil)
        }
    }

    @Test func buildsMessagesRequestWithBaseURLDeduplication() throws {
        let imageBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let request = RichGenerationRequest(
            base: GenerationRequest(
                messages: [
                    ChatMessage(role: .system, content: [.text("Use canonical lines.")]),
                    ChatMessage(role: .user, content: [
                        .text("Describe action"),
                        .image(ImagePayload(data: imageBytes, mimeType: "image/png", pixelWidth: 4, pixelHeight: 4)),
                    ]),
                ],
                temperature: 0.3,
                stopSequences: ["DONE"]
            )
        )

        let defaultRequest = try AnthropicGenerator.makeHTTPRequest(
            for: request,
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-supersecret123456789"))
        )
        #expect(defaultRequest.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(defaultRequest.headers["x-api-key"] == "sk-ant-supersecret123456789")
        #expect(defaultRequest.headers["anthropic-version"] == AnthropicGenerator.defaultAPIVersion)
        #expect(defaultRequest.headers["Accept"] == "text/event-stream")
        #expect(!String(describing: defaultRequest).contains("sk-ant-supersecret123456789"))

        let v1Request = try AnthropicGenerator.makeHTTPRequest(
            for: request,
            configuration: .init(
                baseURL: #require(URL(string: "https://proxy.example.com/anthropic/v1/")),
                model: "claude-haiku-5-5"
            )
        )
        #expect(v1Request.url.absoluteString == "https://proxy.example.com/anthropic/v1/messages")
        #expect(v1Request.headers["x-api-key"] == nil)

        let body = try #require(defaultRequest.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["stream"] as? Bool == true)
        #expect(json["max_tokens"] as? Int == AnthropicGenerator.defaultMaxOutputTokens)
        // The system prompt goes as one text block marked for the prompt cache.
        let system = try #require(json["system"] as? [[String: Any]])
        #expect(system.first?["text"] as? String == "Use canonical lines.")
        // Haiku 5.5 refuses `temperature` with HTTP 400, so it is left out.
        #expect(json["temperature"] == nil)
        #expect(json["stop_sequences"] as? [String] == ["DONE"])

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        let blocks = try #require(messages[0]["content"] as? [[String: Any]])
        let source = try #require(blocks[1]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == imageBytes.base64EncodedString())
    }

    @Test func thinkingIsTurnedOffOnlyWhenAskedAndOnlyWhereTheModelTakesIt() throws {
        func thinking(_ model: String, _ choice: ThinkingChoice?) throws -> [String: String]? {
            let request = RichGenerationRequest(base: GenerationRequest(
                messages: [ChatMessage(role: .user, content: [.text("go")])], thinking: choice))
            let body = try #require(try AnthropicGenerator.makeHTTPRequest(for: request, configuration: .init(model: model)).body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return json["thinking"] as? [String: String]
        }
        #expect(try thinking("claude-haiku-5-5", .off) == ["type": "disabled"])
        #expect(try thinking("claude-haiku-5-5", nil) == nil)
        for model in ["claude-opus-5-6", "claude-sonnet-5-5", "claude-fable-5-2", "claude-haiku-4-5", "my-proxy-model"] {
            #expect(try thinking(model, .off) == nil, "\(model) answers 400 to it, or does not think by itself")
            #expect(!AnthropicGenerator(configuration: .init(model: model)).canTurnThinkingOff)
        }
        #expect(AnthropicGenerator(configuration: .init(model: "claude-haiku-5-5")).canTurnThinkingOff)
    }

    @Test func samplingParametersGoOnlyToModelsThatAcceptThem() throws {
        for model in ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-2", "claude-opus-4-6", "claude-sonnet-4-7"] {
            #expect(!AnthropicGenerator.acceptsSamplingParameters(model: model), "\(model)")
        }
        for model in ["claude-sonnet-4-5-20250929", "claude-opus-4-1-20250805", "claude-sonnet-4-20250514", "claude-3-5-haiku-latest", "my-proxy-model"] {
            #expect(AnthropicGenerator.acceptsSamplingParameters(model: model), "\(model)")
        }
        let request = RichGenerationRequest(base: GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("go")])], temperature: 0))
        let old = try AnthropicGenerator.makeHTTPRequest(for: request, configuration: .init(model: "claude-sonnet-4-5-20250929"))
        let body = try #require(old.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["temperature"] as? Double == 0)
    }

    @Test func streamsSplitMessagesSSEWithUsageAndSkipsThinking() async throws {
        let fixture = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","model":"claude-haiku-5-5-2026","usage":{"input_tokens":81,"output_tokens":0}}}

        event: ping
        data: {"type":"ping"}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hidden"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"press "}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"cmd+t"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":5}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        let transport = ScriptedSSEHTTPTransport(
            steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 11)
        )
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")),
            transport: transport
        )

        var text = ""
        var usage: GenerationUsage?
        for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("new tab")])])) {
            switch event {
            case let .textDelta(chunk): text.append(chunk)
            case let .finished(item): usage = item
            }
        }

        #expect(text == "press cmd+t")
        #expect(usage?.model == "claude-haiku-5-5-2026")
        #expect(usage?.inputTokens == 81)
        #expect(usage?.outputTokens == 5)
        #expect(usage?.timeToFirstToken != nil)
    }

    @Test func accumulatesFragmentedToolUseBlocksInRichMode() async throws {
        let fixture = """
        event: message_start
        data: {"type":"message_start","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":40}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_01","name":"scroll","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"dy\\":"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"-400}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":12}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        let transport = ScriptedSSEHTTPTransport(steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 13))
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")),
            transport: transport
        )

        var deltas: [ToolCallDelta] = []
        var completed: [ToolCall] = []
        var usage: GenerationUsage?
        for try await event in generator.generateRich(RichGenerationRequest(
            base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("scroll down")])]),
            tools: [ToolDefinition(name: "scroll", description: "Scroll the view")]
        )) {
            switch event {
            case .textDelta: break
            case let .toolCallDelta(delta): deltas.append(delta)
            case let .toolCallCompleted(call): completed.append(call)
            case let .finished(item): usage = item
            }
        }

        #expect(deltas.count == 3)
        #expect(completed == [ToolCall(id: "toolu_01", name: "scroll", argumentsJSON: #"{"dy":-400}"#)])
        #expect(usage?.inputTokens == 40)
        #expect(usage?.outputTokens == 12)
    }

    @Test func mapsMidStreamErrorEventRedactedAndTruncated() async {
        let secret = "sk-ant-midstreamsecret123456"
        let filler = String(repeating: "m", count: 350)
        let fixture = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"wait "}}

        event: error
        data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded key=\(secret) \(filler)"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret(secret)),
            transport: transport
        )

        var text = ""
        var caught: VersaillesError?
        do {
            for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("wait")])])) {
                if case let .textDelta(chunk) = event { text.append(chunk) }
            }
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        #expect(text == "wait ")
        guard case let .providerUnavailable(preview) = caught else {
            Issue.record("Expected VersaillesError.providerUnavailable, got \(String(describing: caught))")
            return
        }
        #expect(preview.count <= 300)
        #expect(!preview.contains(secret))
        #expect(preview.contains("overloaded_error"))
    }

    @Test(.timeLimit(.minutes(5))) func cancelsImmediately() async {
        let transport = ScriptedSSEHTTPTransport(steps: [
            .text("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"a\"}}\n\n"),
            .waitUntilCancelled,
        ])
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5"),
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

    @Test func failsWhenStreamEndsWithoutMessageStop() async {
        let fixture = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"press"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")),
            transport: transport
        )

        var text = ""
        var sawFinished = false
        var caught: VersaillesError?
        do {
            for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("press")])])) {
                switch event {
                case let .textDelta(chunk): text.append(chunk)
                case .finished: sawFinished = true
                }
            }
        } catch let error as VersaillesError {
            caught = error
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }

        #expect(text == "press")
        #expect(!sawFinished)
        guard case let .decoding(message) = caught else {
            Issue.record("Expected VersaillesError.decoding, got \(String(describing: caught))")
            return
        }
        #expect(message.contains("message_stop"))
    }

    @Test func scrubsOpaqueLiteralSecretFromErrorEvent() async {
        let opaqueSecret = "plainanthsecret123456"
        let fixture = """
        event: error
        data: {"type":"error","error":{"type":"authentication_error","message":"rejected \(opaqueSecret) verbatim"}}

        """
        let transport = ScriptedSSEHTTPTransport(steps: [.text(fixture)])
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret(opaqueSecret)),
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

        guard case let .providerUnavailable(preview) = caught else {
            Issue.record("Expected VersaillesError.providerUnavailable, got \(String(describing: caught))")
            return
        }
        #expect(!preview.contains(opaqueSecret))
        #expect(preview.contains("<redacted>"))
    }

    @Test func discardsQueryAndFragmentFromBaseURL() throws {
        let baseURL = try #require(URL(string: "https://proxy.example.com/anthropic/v1/?api_key=supersecretquery#frag"))
        let request = try AnthropicGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("hi")])])),
            configuration: .init(baseURL: baseURL, model: "claude-haiku-5-5")
        )
        #expect(request.url.absoluteString == "https://proxy.example.com/anthropic/v1/messages")
        #expect(!request.url.absoluteString.contains("supersecretquery"))
    }

    @Test func failsWhen200ResponseIsNotSSE() async {
        let transport = ScriptedSSEHTTPTransport(steps: [.text("{\"content\":[{\"text\":\"hi\"}]}\n")])
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5"),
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

    @Test func allThreeGeneratorsRegisterAndRouteInProviderRegistry() async {
        let registry = ProviderRegistry()
        let openAI = OpenAICompatibleGenerator(configuration: .openAI(model: "gpt-6-luna", apiKey: Secret("test")))
        let gemini = GeminiGenerator(configuration: .init(model: "gemini-2.5-flash", apiKey: Secret("test")))
        let anthropic = AnthropicGenerator(configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("test")))

        await registry.register(openAI, priority: 10)
        await registry.register(gemini, priority: 20)
        await registry.register(anthropic, priority: 30)

        let required: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
        #expect(await registry.generatorProvider(requiring: required)?.id == anthropic.id)

        await registry.setEnabled(false, id: anthropic.id, kind: .generator)
        #expect(await registry.generatorProvider(requiring: required)?.id == gemini.id)

        await registry.setEnabled(false, id: gemini.id, kind: .generator)
        #expect(await registry.generatorProvider(requiring: required)?.id == openAI.id)
    }
}
