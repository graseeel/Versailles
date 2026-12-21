import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
@testable import VersaillesProviders
import VersaillesCore
import VersaillesPlatform

// Regression group for speech review 1b (achados 4, 9, 11 — P1/P2/P3 probes).
// These tests assert the CORRECT behaviour; they fail on the pre-fix code.

@Suite("Speech regression: stereo interleaved (P1)")
struct StereoInterleavedRegressionTests {
    private func pcm16Interleaved(frames: [(Int16, Int16)]) -> (AVAudioFormat, Data) {
        var bytes = [UInt8]()
        for (left, right) in frames {
            for sample in [left, right] {
                let bits = UInt16(bitPattern: sample)
                bytes.append(UInt8(bits & 0xFF))
                bytes.append(UInt8((bits >> 8) & 0xFF))
            }
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: true)!
        return (format, Data(bytes))
    }

    private func pcm16NonInterleaved(frames: [(Int16, Int16)]) -> (AVAudioFormat, Data) {
        var bytes = [UInt8]()
        // Contract bytes are always interleaved by frame; only the AV buffer differs.
        for (left, right) in frames {
            for sample in [left, right] {
                let bits = UInt16(bitPattern: sample)
                bytes.append(UInt8(bits & 0xFF))
                bytes.append(UInt8((bits >> 8) & 0xFF))
            }
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: false)!
        return (format, Data(bytes))
    }

    @Test("PCMBufferDecoder keeps interleaved stereo channels apart")
    func decoderInterleavedStereo() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 2, encoding: .pcmInt16)
        let (_, data) = pcm16Interleaved(frames: [(1000, -1000), (2000, -2000)])
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: true),
              let decoded = PCMBufferDecoder.decode(data: data, format: format, targetFormat: target)
        else {
            Issue.record("decode returned nil")
            return
        }
        #expect(decoded.frameLength == 2)
        // Convert back through the encoder and compare bytes: channel order must survive.
        let roundTrip = PCMDataEncoder.data(from: decoded, format: format)
        #expect(roundTrip == data)
    }

    @Test("EngineAudioOutput.decode keeps interleaved stereo channels apart")
    func outputDecoderInterleavedStereo() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 2, encoding: .pcmInt16)
        let (avFormat, data) = pcm16Interleaved(frames: [(1000, -1000), (2000, -2000)])
        guard let decoded = EngineAudioOutput.decode(data: data, format: format, sourceFormat: avFormat) else {
            Issue.record("decode returned nil")
            return
        }
        #expect(decoded.frameLength == 2)
        let roundTrip = PCMDataEncoder.data(from: decoded, format: format)
        #expect(roundTrip == data)
    }

    @Test("PCMDataEncoder encodes interleaved stereo without shuffling")
    @available(macOS 26, *)
    func encoderInterleavedStereo() throws {
        let formatAV = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: formatAV, frameCapacity: 2))
        buffer.frameLength = 2
        let contract = AudioFormat(sampleRate: 16_000, channelCount: 2, encoding: .pcmInt16)
        let (_, expected) = pcm16Interleaved(frames: [(1000, -1000), (2000, -2000)])
        // Feed the buffer through the decoder and re-encode: bytes must match input.
        guard let channelData = buffer.int16ChannelData else {
            Issue.record("no int16 channel data")
            return
        }
        let samples: [(Int16, Int16)] = [(1000, -1000), (2000, -2000)]
        for i in 0..<2 {
            // Writing via channelData[ch][i] on an interleaved buffer writes frame i*2+ch —
            // which mimics what hardware does. Read back with the same addressing the
            // encoder uses; the encoder must agree.
            channelData[0][i * 2] = samples[i].0
            channelData[0][i * 2 + 1] = samples[i].1
        }
        let encoded = PCMDataEncoder.data(from: buffer, format: contract)
        #expect(encoded == expected)
    }

    @Test("Float32 stereo interleaved decodes without channel shuffle")
    func decoderFloatStereo() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 2, encoding: .pcmFloat32)
        var bytes = [UInt8]()
        for sample in [Float(0.25), Float(-0.25), Float(0.5), Float(-0.5)] {
            var bits = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
        }
        guard let _ = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true),
              let decoded = PCMBufferDecoder.decode(data: Data(bytes), format: format, targetFormat: target)
        else {
            Issue.record("decode returned nil")
            return
        }
        #expect(decoded.frameLength == 2)
        let roundTrip = PCMDataEncoder.data(from: decoded, format: format)
        #expect(roundTrip == Data(bytes))
    }

    @Test("safeAnalyzerFormat normalizes Int32 instead of passing it through")
    func safeAnalyzerFormatInt32() {
        guard let int32 = AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 16_000, channels: 1, interleaved: true) else {
            Issue.record("could not build Int32 format")
            return
        }
        let safe = PCMBufferDecoder.safeAnalyzerFormat(for: int32)
        #expect(safe.commonFormat == .pcmFormatInt16)
        #expect(safe.isInterleaved)
    }
}

@Suite("Speech regression: RMS Int16 buffer (P3)")
struct RMSInt16RegressionTests {
    @Test("RMSLevel.level(of: AVAudioPCMBuffer) reads Int16 buffers")
    func rmsInt16Buffer() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        guard let channelData = buffer.int16ChannelData else {
            Issue.record("no int16 data")
            return
        }
        for i in 0..<4 { channelData[0][i] = i % 2 == 0 ? 16384 : -16384 }
        let level = RMSLevel.level(of: buffer)
        #expect(abs(level - 0.5) < 0.001)
    }

    @Test("RMSLevel handles non-interleaved Int16 stereo")
    func rmsInt16StereoNonInterleaved() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 2, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        guard let channelData = buffer.int16ChannelData else {
            Issue.record("no int16 data")
            return
        }
        channelData[0][0] = 32767; channelData[0][1] = 32767
        channelData[1][0] = 0; channelData[1][1] = 0
        let level = RMSLevel.level(of: buffer)
        // sqrt((1 + 1 + 0 + 0)/4) = 0.707
        #expect(abs(level - 0.7071) < 0.01)
    }
}

@Suite("Speech regression: float to PCM16 rounding (P2)")
struct FloatToPCM16RoundingTests {
    private func encodeFloat(_ samples: [Float]) throws -> Data {
        let formatAV = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: formatAV, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        guard let channelData = buffer.floatChannelData else {
            Issue.record("no float data")
            return Data()
        }
        for (i, s) in samples.enumerated() { channelData[0][i] = s }
        let contract = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        return PCMDataEncoder.data(from: buffer, format: contract)
    }

    private func samples(from data: Data) -> [Int16] {
        var out: [Int16] = []
        var i = 0
        while i + 1 < data.count {
            out.append(Int16(bitPattern: UInt16(data[i]) | (UInt16(data[i + 1]) << 8)))
            i += 2
        }
        return out
    }

    @Test("float 0.99999 rounds to 32767, 1.6/32767 rounds to 2, -1.0 clamps to -32767")
    func rounding() throws {
        // Rounding (not truncation): truncation would give
        // [32766, 0, -32767, 32767, 0, 1, 2]. Float32 imprecision makes
        // exact .5 boundaries unreliable, so use 0.4/1.6/2.4 fractions.
        let data = try encodeFloat([0.99999, 0.4 / 32767.0, -1.0, 1.0, 0.0, 1.6 / 32767.0, 2.4 / 32767.0])
        #expect(samples(from: data) == [32767, 0, -32767, 32767, 0, 2, 2])
    }
}

@Suite("Speech regression: non-cooperative withTimeout (residual A2)")
struct WithTimeoutRegressionTests {
    @Test("withTimeout returns before an operation that ignores cancellation finishes", .timeLimit(.minutes(1)))
    @available(macOS 26, *)
    func returnsPromptlyOnStuckOperation() async throws {
        let operation = StuckOperation()
        defer { Task { await operation.release() } }
        let result = Task { () -> Bool in
            do {
                _ = try await withTimeout(.milliseconds(1)) {
                    await operation.wait()
                    return true
                }
                return false
            } catch is FinalizeTimeout {
                return true
            } catch {
                return false
            }
        }
        try await operation.waitUntilStarted()
        #expect(await result.value)
        #expect(await !operation.hasFinished, "withTimeout waited for the operation instead of returning at its deadline")
    }
}

private actor StuckOperation {
    private var started = false
    private var finished = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
        finished = true
    }

    var hasFinished: Bool { finished }

    func waitUntilStarted() async throws {
        try await waitForTestSignal("stuck operation") { await self.started }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private struct TestSignalTimeout: Error {}

private func waitForTestSignal(_ description: String, condition: @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
    while await !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("timed out waiting for \(description)")
            throw TestSignalTimeout()
        }
        await Task.yield()
    }
}

@Suite("Speech regression: concrete Apple types conform to frozen protocols (achado 3)")
struct AppleConformanceRegressionTests {
    @Test("Apple providers are usable through SpeechToTextProvider/TextToSpeechProvider",
          .enabled("Locale pt-BR is not supported by SpeechTranscriber on this machine.") {
              guard #available(macOS 26, *) else { return false }
              return await AppleSpeechProvider.isSystemLocaleAvailable("pt-BR")
          })
    @available(macOS 26, *)
    func providersConveyThroughProtocols() async throws {
        let stt: any SpeechToTextProvider = AppleSpeechProvider()
        let tts: any TextToSpeechProvider = AppleTextToSpeechProvider()
        #expect(stt.kind == .speechToText)
        #expect(tts.kind == .textToSpeech)
        #expect(await stt.supportedLocales() == ["pt-BR", "en-US"])
        // Synthesize empty text through the protocol: finishes immediately.
        var count = 0
        for try await _ in tts.synthesize("   ", voice: nil, locale: "pt-BR") { count += 1 }
        #expect(count == 0)
        // Session through the protocol exists (conformance of AppleSpeechSession).
        let session = try await stt.makeSession(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        let _: any SpeechToTextSession = session
        await session.cancel()
    }

    @Test("Apple providers register in ProviderRegistry")
    func providersRegister() async {
        let registry = ProviderRegistry()
        await registry.register(AppleSpeechProvider(), priority: 1)
        await registry.register(AppleTextToSpeechProvider(), priority: 1)
        #expect(await registry.speechToTextProvider() != nil)
        #expect(await registry.textToSpeechProvider() != nil)
        let descriptors = await registry.all()
        #expect(descriptors.contains { $0.id == ProviderID(rawValue: "apple-speech") })
        #expect(descriptors.contains { $0.id == ProviderID(rawValue: "apple-tts") })
    }
}
