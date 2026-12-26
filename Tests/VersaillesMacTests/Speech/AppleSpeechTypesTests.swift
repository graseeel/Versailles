import AVFoundation
import Testing
@testable import VersaillesMac
import VersaillesCore

@Suite("AppleSpeechLocales")
struct AppleSpeechLocalesTests {
    @Test("BCP-47 and Speech identifiers convert both ways")
    func conversions() {
        #expect(AppleSpeechLocales.speechIdentifier(forBCP47: "pt-BR") == "pt_BR")
        #expect(AppleSpeechLocales.bcp47Identifier(forSpeech: "pt_BR") == "pt-BR")
        #expect(AppleSpeechLocales.speechIdentifier(forBCP47: "en-US") == "en_US")
        #expect(AppleSpeechLocales.bcp47Identifier(forSpeech: "en_US") == "en-US")
    }

    @Test("Normalization canonicalizes case")
    func normalization() {
        #expect(AppleSpeechLocales.normalized("PT_br") == "pt-BR")
        #expect(AppleSpeechLocales.normalized("pt-BR") == "pt-BR")
        #expect(AppleSpeechLocales.normalized("EN-us") == "en-US")
        #expect(AppleSpeechLocales.normalized("pt") == "pt")
    }
}

@Suite("PCM decoding for the analyzer")
struct PCMDecodingTests {
    @Test("Contract chunks decode and convert to the analyzer format")
    @available(macOS 26, *)
    func decodeAndConvert() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var bytes = [UInt8]()
        for sample in [Int16(1000), Int16(-1000), Int16(2000)] {
            let bits = UInt16(bitPattern: sample)
            bytes.append(UInt8(bits & 0xFF))
            bytes.append(UInt8((bits >> 8) & 0xFF))
        }
        // Float32 non-interleaved used to be passed straight to AnalyzerInput,
        // which traps (SIGTRAP) on float buffers. The builder now normalizes
        // to interleaved Int16; this test pins that the trap is gone.
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            Issue.record("Could not build target format")
            return
        }
        guard let input = AnalyzerInputBuilder.input(
            from: AudioChunk(format: format, data: Data(bytes), hostTimeNanos: 0),
            format: target
        ) else {
            Issue.record("AnalyzerInputBuilder returned nil")
            return
        }
        _ = input
        // Float contract chunks must also convert safely (no trap, non-nil).
        var floatBytes = Data()
        for sample in [Float(0.1), Float(-0.1), Float(0.2)] {
            var bits = sample.bitPattern.littleEndian
            floatBytes.append(Data(bytes: &bits, count: 4))
        }
        let floatFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)
        guard let floatInput = AnalyzerInputBuilder.input(
            from: AudioChunk(format: floatFormat, data: floatBytes, hostTimeNanos: 0),
            format: target
        ) else {
            Issue.record("AnalyzerInputBuilder returned nil for float chunk")
            return
        }
        _ = floatInput
    }

    @Test("PCM16 decoding keeps complete frames and ignores a trailing byte")
    @available(macOS 26, *)
    func malformedData() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            Issue.record("Could not build target format")
            return
        }
        let input = AnalyzerInputBuilder.input(
            from: AudioChunk(format: format, data: Data([]), hostTimeNanos: 0),
            format: target
        )
        #expect(input == nil)
        #expect(PCMBufferDecoder.decode(data: Data([1]), format: format, targetFormat: target) == nil)
        #expect(PCMBufferDecoder.decode(data: Data([1, 2, 3]), format: format, targetFormat: target)?.frameLength == 1)
    }
}

@Suite("Apple providers without TCC")
struct AppleSpeechNoTCCTests {
    @Test("Supported locales are pt-BR and en-US; others are rejected eagerly")
    @available(macOS 26, *)
    func localeGate() async throws {
        let provider = AppleSpeechProvider()
        #expect(await provider.supportedLocales() == ["pt-BR", "en-US"])
        do {
            _ = try await provider.makeSession(locale: "fr-FR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            Issue.record("Expected unsupported locale to throw")
        } catch let error as VersaillesError {
            guard case .unsupported = error else {
                Issue.record("Expected .unsupported, got \(error)")
                return
            }
        }
    }

    @Test("TTS voice listing works without any permission")
    func voicesListWithoutTCC() {
        let pt = AppleTextToSpeechProvider.availableVoiceNames(locale: "pt-BR")
        let en = AppleTextToSpeechProvider.availableVoiceNames(locale: "en-US")
        // At least the locale-default voices ship with macOS; on a bare CI
        // image this may be empty, which must not crash — only assert shape.
        #expect(pt.allSatisfy { !$0.isEmpty })
        #expect(en.allSatisfy { !$0.isEmpty })
    }

    @Test("TTS synthesis of empty text finishes immediately without buffers")
    func emptySynthesisFinishes() async throws {
        let provider = AppleTextToSpeechProvider()
        var chunks: [AudioChunk] = []
        for try await chunk in provider.synthesize("   ", voice: nil, locale: "pt-BR") {
            chunks.append(chunk)
        }
        #expect(chunks.isEmpty)
    }
}
