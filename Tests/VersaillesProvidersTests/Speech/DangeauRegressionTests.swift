import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

// Regression group for Dangeau review 1b (achados 6, 7, 8 — Q1/Q2/Q4 probes).

@Suite("Dangeau regression: WAVEncoder malformed format (Q4)")
struct WAVEncoderMalformedTests {
    @Test("NaN sample rate does not trap")
    func nanSampleRate() {
        let format = AudioFormat(sampleRate: .nan, channelCount: 1, encoding: .pcmInt16)
        let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0)
        #expect(WAVEncoder.wav(from: [chunk]) == nil)
    }

    @Test("infinite and out-of-range formats do not trap")
    func infiniteAndNegative() {
        for format in [
            AudioFormat(sampleRate: .infinity, channelCount: 1, encoding: .pcmInt16),
            AudioFormat(sampleRate: -16000, channelCount: 1, encoding: .pcmInt16),
            AudioFormat(sampleRate: 0, channelCount: 1, encoding: .pcmInt16),
            AudioFormat(sampleRate: 16000, channelCount: -1, encoding: .pcmInt16),
            AudioFormat(sampleRate: 16000, channelCount: 0, encoding: .pcmInt16),
            AudioFormat(sampleRate: 16000, channelCount: 70000, encoding: .pcmInt16),
            AudioFormat(sampleRate: Double(UInt32.max) + 1, channelCount: 1, encoding: .pcmInt16),
        ] {
            let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0)
            #expect(WAVEncoder.wav(from: [chunk]) == nil)
        }
        #expect(WAVEncoder.wav(sampleRate: -1, channelCount: 1, encoding: .pcmInt16, pcmData: Data([1, 0])).isEmpty)
        #expect(WAVEncoder.wav(sampleRate: 16000, channelCount: 0, encoding: .pcmInt16, pcmData: Data([1, 0])).isEmpty)
        #expect(WAVEncoder.wav(sampleRate: 16000, channelCount: -2, encoding: .pcmInt16, pcmData: Data([1, 0])).isEmpty)
    }

    @Test("valid format still encodes")
    func validStillEncodes() {
        let format = AudioFormat(sampleRate: 16000, channelCount: 1, encoding: .pcmInt16)
        let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0)
        #expect(WAVEncoder.wav(from: [chunk]) != nil)
    }
}

@Suite("Dangeau regression: OpenAI TTS odd-byte splits (Q1)")
struct OpenAITTSOddSplitTests {
    private let base = URL(string: "https://example.com")!
    private let ttsURL = URL(string: "https://example.com/v1/audio/speech")!

    private func configuration() -> OpenAISpeechConfiguration {
        OpenAISpeechConfiguration(
            baseURL: base, apiKey: Secret("sk-test"),
            sttModel: "whisper-1", ttsModel: "tts-1", defaultVoice: "alloy",
            ttsResponseFormat: "pcm", ttsSampleRate: 24_000
        )
    }

    @Test("TTS rejoins odd byte splits; every chunk has even byte count; concatenation is byte-exact")
    func oddByteSplitsRejoined() async throws {
        // 3+3+3+3 bytes = 12 bytes of PCM16 samples [1,2,3,4,5,6]
        let expected = Data([1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0])
        let splits = [Data(expected[0..<3]), Data(expected[3..<6]), Data(expected[6..<9]), Data(expected[9..<12])]
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: ttsURL, streamChunks: splits),
        ])
        let provider = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)
        var chunks: [AudioChunk] = []
        for try await chunk in provider.synthesize("olá", voice: nil, locale: "pt-BR") {
            chunks.append(chunk)
        }
        for chunk in chunks {
            #expect(chunk.data.count % 2 == 0)
        }
        var joined = Data()
        for chunk in chunks { joined.append(chunk.data) }
        #expect(joined == expected)
    }

    @Test("TTS hostTimeNanos is monotonic non-decreasing")
    func hostTimeMonotonic() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: ttsURL, streamChunks: [Data([1, 0]), Data([2, 0])]),
        ])
        let provider = OpenAISpeechTextToSpeechProvider(configuration: configuration(), transport: transport)
        var times: [UInt64] = []
        for try await chunk in provider.synthesize("olá", voice: nil, locale: "pt-BR") {
            times.append(chunk.hostTimeNanos)
        }
        #expect(times == times.sorted())
        #expect(times.count == 2)
    }
}

@Suite("Dangeau regression: OpenAI STT format validation (Q2)")
struct OpenAISTTFormatValidationTests {
    private let base = URL(string: "https://example.com")!
    private let sttURL = URL(string: "https://example.com/v1/audio/transcriptions")!

    private func configuration() -> OpenAISpeechConfiguration {
        OpenAISpeechConfiguration(
            baseURL: base, apiKey: Secret("sk-test"),
            sttModel: "whisper-1", ttsModel: "tts-1", defaultVoice: "alloy",
            ttsResponseFormat: "pcm", ttsSampleRate: 24_000
        )
    }

    private func pcmChunk(_ samples: [Int16], sampleRate: Double = 16_000, channels: Int = 1, encoding: AudioFormat.Encoding = .pcmInt16) -> AudioChunk {
        var bytes = [UInt8]()
        for sample in samples {
            let bits = UInt16(bitPattern: sample)
            bytes.append(UInt8(bits & 0xFF))
            bytes.append(UInt8((bits >> 8) & 0xFF))
        }
        if encoding == .pcmFloat32 {
            var floatBytes = Data()
            for sample in samples {
                var f = Float(Double(sample) / 32768.0)
                floatBytes.append(Data(bytes: &f, count: 4))
            }
            return AudioChunk(format: AudioFormat(sampleRate: sampleRate, channelCount: channels, encoding: encoding), data: floatBytes, hostTimeNanos: 0)
        }
        return AudioChunk(format: AudioFormat(sampleRate: sampleRate, channelCount: channels, encoding: encoding), data: Data(bytes), hostTimeNanos: 0)
    }

    @Test("append rejects a chunk whose format differs from the session format")
    func mismatchedChunkRejected() async throws {
        let transport = MockHTTPTransport(routes: [
            MockHTTPRoute(url: sttURL, response: HTTPResponse(statusCode: 200, body: Data(#"{"text":"ok"}"#.utf8))),
        ])
        let provider = OpenAISpeechToTextProvider(configuration: configuration(), transport: transport)
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let session = try await provider.makeSession(locale: "pt-BR", format: format)

        do {
            try await session.append(pcmChunk([100], sampleRate: 48_000, channels: 2, encoding: .pcmFloat32))
            Issue.record("Expected mismatched chunk to throw")
        } catch let error as VersaillesError {
            guard case .invalidInput = error else {
                Issue.record("Expected .invalidInput, got \(error)")
                return
            }
        }
        // The well-formed chunk still works.
        try await session.append(pcmChunk([100]))
        try await session.finishInput()
        await session.cancel()
    }

    @Test("locale pt_BR normalizes to pt")
    func localeUnderscore() async throws {
        #expect(OpenAISpeechToTextProvider.languageCode(for: "pt_BR") == "pt")
        #expect(OpenAISpeechToTextProvider.languageCode(for: "pt-BR") == "pt")
        #expect(OpenAISpeechToTextProvider.languageCode(for: "EN_us") == "en")
    }
}
