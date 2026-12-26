import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

private func pcmChunk(_ samples: [Int16], sampleRate: Double = 16_000, hostTimeNanos: UInt64 = 0) -> AudioChunk {
    var bytes = [UInt8]()
    for sample in samples {
        let bits = UInt16(bitPattern: sample)
        bytes.append(UInt8(bits & 0xFF))
        bytes.append(UInt8((bits >> 8) & 0xFF))
    }
    return AudioChunk(
        format: AudioFormat(sampleRate: sampleRate, channelCount: 1, encoding: .pcmInt16),
        data: Data(bytes),
        hostTimeNanos: hostTimeNanos
    )
}

@Suite("OpenAI-compatible speech providers (BYOK, fake transport)")
struct OpenAISpeechProviderTests {
    @Test("the silence of a microphone left open is not uploaded, except the second before the voice")
    func dropsLeadingSilence() {
        let quiet = pcmChunk([Int16](repeating: 20, count: 8_000)), voice = pcmChunk([Int16](repeating: 9_000, count: 8_000))
        let kept = OpenAISpeechToTextSession.withoutLeadingSilence([AudioChunk](repeating: quiet, count: 40) + [voice, quiet, voice])
        #expect(kept.count == 5)
        #expect(OpenAISpeechToTextSession.withoutLeadingSilence([voice, quiet]).count == 2)
        #expect(OpenAISpeechToTextSession.withoutLeadingSilence([quiet, quiet]).count == 2)
        #expect(OpenAISpeechToTextSession.withoutLeadingSilence([]).isEmpty)
    }

    private let base = URL(string: "https://example.com")!
    private let sttURL = URL(string: "https://example.com/v1/audio/transcriptions")!
    private let ttsURL = URL(string: "https://example.com/v1/audio/speech")!

    private func configuration(apiKey: String? = "sk-test") -> OpenAISpeechConfiguration {
        OpenAISpeechConfiguration(
            baseURL: base,
            apiKey: apiKey.map(Secret.init),
            sttModel: "whisper-1",
            ttsModel: "tts-1",
            defaultVoice: "alloy",
            ttsResponseFormat: "pcm",
            ttsSampleRate: 24_000
        )
    }

    @Test("STT buffers chunks and uploads one WAV on finishInput")
    func sttUploadsWAVOnFinish() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(
                url: sttURL,
                response: HTTPResponse(statusCode: 200, body: Data(#"{"text":"olá, Versailles"}"#.utf8))
            ),
        ])
        let provider = OpenAISpeechToTextProvider(configuration: configuration(), transport: transport)
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let session = try await provider.makeSession(locale: "pt-BR", format: format)
        #expect(await provider.supportedLocales() == ["pt-BR", "en-US"])

        let collect = Task { () throws -> [Transcript] in
            var results: [Transcript] = []
            for try await transcript in session.transcripts {
                results.append(transcript)
            }
            return results
        }
        try await session.append(pcmChunk([100, -100]))
        try await session.append(pcmChunk([200]))
        try await session.finishInput()
        await session.cancel()
        let transcripts = try await collect.value

        #expect(transcripts.count == 1)
        #expect(transcripts.first?.text == "olá, Versailles")
        #expect(transcripts.first?.isFinal == true)
        #expect(transcripts.first?.locale == "pt-BR")
        #expect(transcripts.first?.providerID == "openai-stt")

        let requests = transport.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests.first?.method == "POST")
        #expect(requests.first?.headers["Authorization"] == "Bearer sk-test")
        let body = requests.first?.body ?? Data()
        // The WAV payload is binary: decode lossily so the textual
        // multipart headers survive for assertion.
        let bodyText = String(decoding: body, as: UTF8.self)
        #expect(bodyText.contains("name=\"file\""))
        #expect(bodyText.contains("audio.wav"))
        #expect(bodyText.contains("whisper-1"))
        #expect(bodyText.contains(">pt<") == false) // language is sent as a plain field value
        #expect(bodyText.contains("\r\npt\r\n") || bodyText.contains("pt\r\n"))
    }

    #if os(Windows)
    @Test("STT goes to Opper's own address as JSON when the base is Opper's")
    func sttOpper() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(
                url: URL(string: "https://api.opper.ai/v3/audio/transcriptions")!,
                response: HTTPResponse(statusCode: 200, body: Data(#"{"text":" olá"}"#.utf8))
            ),
        ])
        let provider = OpenAISpeechToTextProvider(
            configuration: OpenAISpeechConfiguration(
                baseURL: URL(string: "https://api.opper.ai/v3/compat")!, apiKey: Secret("op-test"),
                sttModel: "groq/whisper-large-v3-turbo", sttPrompt: "Versailles"
            ),
            transport: transport
        )
        let session = try await provider.makeSession(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        try await session.append(pcmChunk([1, 2]))
        try await session.finishInput()
        await session.cancel()
        var texts: [String] = []
        for try await transcript in session.transcripts { texts.append(transcript.text) }
        #expect(texts == ["olá"])

        let request = try #require(transport.recordedRequests().first)
        #expect(request.headers["Authorization"] == "Bearer op-test")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: String])
        #expect(body["model"] == "groq/whisper-large-v3-turbo")
        #expect(body["language"] == "pt")
        #expect(body["prompt"] == "Versailles")
        let audio = try #require(body["audio"])
        #expect(audio.hasPrefix("data:audio/wav;base64,"))
        #expect(Data(base64Encoded: String(audio.dropFirst(22)))?.prefix(4) == Data("RIFF".utf8))
    }
    #endif

    @Test("STT surfaces HTTP errors as VersaillesError.http with a redacted preview")
    func sttHTTPError() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: sttURL, response: HTTPResponse(statusCode: 401, body: Data("invalid api key sk-live-12345678".utf8))),
        ])
        let provider = OpenAISpeechToTextProvider(configuration: configuration(), transport: transport)
        let session = try await provider.makeSession(locale: "en-US", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        try await session.append(pcmChunk([1]))

        do {
            try await session.finishInput()
            Issue.record("Expected finishInput to throw")
        } catch let error as VersaillesError {
            guard case let .http(status, preview) = error else {
                Issue.record("Expected .http error, got \(error)")
                return
            }
            #expect(status == 401)
            #expect(!preview.contains("sk-live-12345678"))
        }
        await session.cancel()
    }

    @Test("STT finishInput with no audio is a no-op (no request)")
    func sttEmptyFinishIsNoOp() async throws {
        let transport = MockHTTPTransport()
        let provider = OpenAISpeechToTextProvider(configuration: configuration(), transport: transport)
        let session = try await provider.makeSession(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        try await session.finishInput()
        #expect(transport.recordedRequests().isEmpty)
        await session.cancel()
    }

    @Test("TTS streams PCM chunks from the transport")
    func ttsStreamsPCM() async throws {
        let first = pcmChunk([1, 2], hostTimeNanos: 0).data
        let second = pcmChunk([3], hostTimeNanos: 1).data
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: ttsURL, streamChunks: [first, second]),
        ])
        let provider = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)

        var chunks: [AudioChunk] = []
        for try await chunk in provider.synthesize("olá", voice: nil, locale: "pt-BR") {
            chunks.append(chunk)
        }
        #expect(chunks.count == 2)
        #expect(chunks[0].data == first)
        #expect(chunks[1].data == second)
        #expect(chunks[0].format == AudioFormat(sampleRate: 24_000, channelCount: 1, encoding: .pcmInt16))

        let requests = transport.recordedRequests()
        #expect(requests.count == 1)
        let body = requests.first?.body ?? Data()
        let json = String(data: body, encoding: .utf8) ?? ""
        #expect(json.contains("\"model\":\"tts-1\"") || json.contains("\"model\": \"tts-1\""))
        #expect(json.contains("alloy"))
        #expect(json.contains("\"pcm\""))
    }

    @Test("TTS empty text finishes without a request")
    func ttsEmptyText() async throws {
        let transport = MockHTTPTransport()
        let provider = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)
        var chunks: [AudioChunk] = []
        for try await chunk in provider.synthesize("   ", voice: nil, locale: "pt-BR") {
            chunks.append(chunk)
        }
        #expect(chunks.isEmpty)
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test("TTS honours an explicit voice over the default")
    func ttsExplicitVoice() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: ttsURL, streamChunks: [Data([1, 0])]),
        ])
        let provider = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)
        for try await _ in provider.synthesize("hi", voice: "echo", locale: "en-US") {}
        let json = String(data: transport.recordedRequests().first?.body ?? Data(), encoding: .utf8) ?? ""
        #expect(json.contains("echo"))
    }

    @Test("BYOK providers advertise the contracted capabilities")
    func capabilities() async {
        let transport = MockHTTPTransport()
        let stt = OpenAISpeechToTextProvider(configuration: configuration(), transport: transport)
        let tts = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)
        #expect(stt.kind == .speechToText)
        #expect(stt.capabilities.contains(.speechToText))
        #expect(!stt.capabilities.contains(.streamingSpeechToText))
        #expect(tts.kind == .textToSpeech)
        #expect(tts.capabilities.contains(.textToSpeech))
        #expect(tts.capabilities.contains(.streamingOutput))
        _ = await stt.supportedLocales()
    }

    @Test("Fake speech providers record requests and stream scripted chunks")
    func fakesRecordAndStream() async throws {
        let stt = FakeOpenAISpeechToTextProvider(finalText: "olá, Versailles")
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let session = try await stt.makeSession(locale: "pt-BR", format: format)
        let collect = Task { () throws -> [Transcript] in
            var results: [Transcript] = []
            for try await transcript in session.transcripts {
                results.append(transcript)
            }
            return results
        }
        try await session.append(pcmChunk([1]))
        try await session.finishInput()
        await session.cancel()
        #expect(try await collect.value.map(\.text) == ["olá, Versailles"])
        #expect(stt.recordedRequests().count == 1)
        #expect(stt.createdSessions().first?.appendedChunks().count == 1)

        let spoken = pcmChunk([7], hostTimeNanos: 3)
        let tts = FakeOpenAISpeechTextToSpeechProvider(chunks: [spoken])
        var heard: [AudioChunk] = []
        for try await chunk in tts.synthesize("olá", voice: "alloy", locale: "pt-BR") {
            heard.append(chunk)
        }
        #expect(heard == [spoken])
        #expect(tts.recordedRequests() == [FakeSpeechRequest(text: "olá", voice: "alloy", locale: "pt-BR")])
    }
}
