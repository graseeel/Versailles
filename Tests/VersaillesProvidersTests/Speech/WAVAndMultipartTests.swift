import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore

@Suite("WAVEncoder")
struct WAVEncoderTests {
    @Test("WAV header is well formed and payload survives a round trip")
    func wavRoundTrip() {
        let pcm = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        let wav = WAVEncoder.wav(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16, pcmData: pcm)

        #expect(wav.count == 44 + pcm.count)
        #expect(String(data: wav[0..<4], encoding: .ascii) == "RIFF")
        #expect(String(data: wav[8..<12], encoding: .ascii) == "WAVE")
        #expect(String(data: wav[12..<16], encoding: .ascii) == "fmt ")
        // fmt payload: audioFormat=1, channels=1, sampleRate=16000, byteRate=32000, blockAlign=2, bits=16
        #expect(wav[20] == 1 && wav[21] == 0)
        #expect(wav[22] == 1 && wav[23] == 0)
        #expect(wav[24] == 0x80 && wav[25] == 0x3E) // 16000 little-endian
        #expect(wav[34] == 16 && wav[35] == 0)
        #expect(String(data: wav[36..<40], encoding: .ascii) == "data")
        #expect(Data(wav[44...]) == pcm)
    }

    @Test("Chunks are concatenated; a mismatched format makes the whole WAV nil (never silently dropped)")
    func wavFromChunksConcatenates() {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let other = AudioFormat(sampleRate: 44_100, channelCount: 2, encoding: .pcmFloat32)
        let chunks = [
            AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0),
            AudioChunk(format: other, data: Data([9, 9]), hostTimeNanos: 1),
            AudioChunk(format: format, data: Data([2, 0]), hostTimeNanos: 2),
        ]
        #expect(WAVEncoder.wav(from: chunks) == nil)
        // Homogeneous chunks still concatenate.
        let homogeneous = [
            AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0),
            AudioChunk(format: format, data: Data([2, 0]), hostTimeNanos: 2),
        ]
        guard let wav = WAVEncoder.wav(from: homogeneous) else {
            Issue.record("Expected a WAV for matching chunks")
            return
        }
        #expect(Data(wav[44...]) == Data([1, 0, 2, 0]))
    }

    @Test("Empty chunk list yields nil")
    func wavFromEmptyChunksIsNil() {
        #expect(WAVEncoder.wav(from: []) == nil)
    }
}

// Dangeau residual A3 (probe M2): byteRate and RIFF/data sizes overflowed
// UInt32 (and blockAlign overflowed UInt16), trapping with SIGTRAP on
// inputs the header validation accepted. Unrepresentable sizes must come
// back as empty Data / nil, never a trap. Restoring the unchecked
// arithmetic makes the M2 case kill the test process.
@Suite("WAVEncoder overflow (A3)")
struct WAVEncoderOverflowTests {
    @Test("probe M2: maximum sample rate does not trap; byteRate overflow yields empty Data")
    func probeM2MaxSampleRate() {
        let wav = WAVEncoder.wav(sampleRate: Int(UInt32.max), channelCount: 2, encoding: .pcmInt16, pcmData: Data([1, 0]))
        #expect(wav.isEmpty)
    }

    @Test("byteRate overflow via chunks yields nil")
    func byteRateOverflowFromChunks() {
        let format = AudioFormat(sampleRate: Double(UInt32.max), channelCount: 1, encoding: .pcmInt16)
        let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0)
        #expect(WAVEncoder.wav(from: [chunk]) == nil)
        // Still well-behaved with a large but representable byteRate: 44_100 * 4 * 4 fits.
        let okFormat = AudioFormat(sampleRate: 44_100, channelCount: 4, encoding: .pcmFloat32)
        let okChunk = AudioChunk(format: okFormat, data: Data([1, 0, 0, 0]), hostTimeNanos: 0)
        #expect(WAVEncoder.wav(from: [okChunk]) != nil)
    }

    @Test("blockAlign overflow (channels * bytesPerSample > UInt16.max) yields empty/nil, never traps")
    func blockAlignOverflow() {
        // 65535 channels * 2 bytes = 131070 > UInt16.max; * 4 bytes even larger.
        #expect(WAVEncoder.wav(sampleRate: 16_000, channelCount: 65_535, encoding: .pcmInt16, pcmData: Data([1, 0])).isEmpty)
        #expect(WAVEncoder.wav(sampleRate: 16_000, channelCount: 65_535, encoding: .pcmFloat32, pcmData: Data([1, 0])).isEmpty)
        #expect(WAVEncoder.wav(sampleRate: 16_000, channelCount: 16_384, encoding: .pcmFloat32, pcmData: Data([1, 0])).isEmpty) // 65536 > UInt16.max
        let format = AudioFormat(sampleRate: 16_000, channelCount: 65_535, encoding: .pcmInt16)
        let chunk = AudioChunk(format: format, data: Data([1, 0]), hostTimeNanos: 0)
        #expect(WAVEncoder.wav(from: [chunk]) == nil)
        // Largest representable blockAlign for PCM16: 32767 * 2 = 65534 fits.
        #expect(WAVEncoder.checkedBlockAlign(channelCount: 32_767, encoding: .pcmInt16) == 65_534)
        #expect(WAVEncoder.checkedBlockAlign(channelCount: 32_768, encoding: .pcmInt16) == nil)
    }

    @Test("checked size helpers sit exactly on the UInt32 boundary")
    func sizeBoundaries() {
        // RIFF chunk size: 36 + count must fit UInt32.
        #expect(WAVEncoder.checkedRIFFChunkSize(pcmByteCount: Int(UInt32.max) - 36) == UInt32.max)
        #expect(WAVEncoder.checkedRIFFChunkSize(pcmByteCount: Int(UInt32.max) - 35) == nil)
        #expect(WAVEncoder.checkedRIFFChunkSize(pcmByteCount: -1) == nil)
        #expect(WAVEncoder.checkedRIFFChunkSize(pcmByteCount: 0) == 36)

        // byteRate: UInt32.max * 2 overflows; a realistic product fits exactly.
        #expect(WAVEncoder.checkedByteRate(sampleRate: UInt32.max, channelCount: 2, encoding: .pcmInt16) == nil)
        #expect(WAVEncoder.checkedByteRate(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16) == 32_000)
        // 1_073_741_823 * 4 = 4_294_967_292 <= UInt32.max (4_294_967_295); one more overflows.
        #expect(WAVEncoder.checkedByteRate(sampleRate: 1_073_741_823, channelCount: 1, encoding: .pcmFloat32) == 4_294_967_292)
        #expect(WAVEncoder.checkedByteRate(sampleRate: 1_073_741_824, channelCount: 1, encoding: .pcmFloat32) == nil)
    }
}

@Suite("MultipartFormData")
struct MultipartFormDataTests {
    @Test("Body contains parts, filename, content type and closing boundary")
    func bodyIsWellFormed() {
        let body = MultipartFormData.body(
            parts: [
                MultipartFormData.Part(name: "file", value: Data("WAV".utf8), filename: "audio.wav", contentType: "audio/wav"),
                MultipartFormData.Part(name: "model", value: Data("whisper-1".utf8)),
            ],
            boundary: "TESTBOUNDARY"
        )
        let text = String(data: body, encoding: .utf8) ?? ""
        #expect(text.contains("--TESTBOUNDARY\r\n"))
        #expect(text.contains("name=\"file\"; filename=\"audio.wav\""))
        #expect(text.contains("Content-Type: audio/wav"))
        #expect(text.contains("name=\"model\""))
        #expect(text.contains("whisper-1"))
        #expect(text.hasSuffix("--TESTBOUNDARY--\r\n"))
    }
}
