import AVFoundation
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore

// Dangeau residual A4 (probe M1): a NaN sample became full scale (+32767)
// because min/max against NaN return the extreme. NaN must be silence (0);
// positive/negative infinity saturate.

@Suite("PCMBufferAccess float to PCM16 (A4)")
struct PCMBufferAccessTests {
    @Test("NaN converts to 0, not full scale")
    func nanIsSilence() {
        #expect(PCMBufferAccess.pcm16(fromFloat: .nan) == 0)
        #expect(PCMBufferAccess.pcm16(fromFloat: Float.nan) == 0)
    }

    @Test("infinities saturate to full scale")
    func infinitiesSaturate() {
        #expect(PCMBufferAccess.pcm16(fromFloat: .infinity) == 32767)
        #expect(PCMBufferAccess.pcm16(fromFloat: -.infinity) == -32767)
    }

    @Test("finite values keep rounding and clamping")
    func finiteValuesUnchanged() {
        #expect(PCMBufferAccess.pcm16(fromFloat: 0) == 0)
        #expect(PCMBufferAccess.pcm16(fromFloat: 1.0) == 32767)
        #expect(PCMBufferAccess.pcm16(fromFloat: -1.0) == -32767)
        #expect(PCMBufferAccess.pcm16(fromFloat: 2.0) == 32767)
        #expect(PCMBufferAccess.pcm16(fromFloat: 0.5) == 16384) // 0.5 * 32767 = 16383.5 rounds to 16384
    }

    @Test("a NaN sample in a float buffer encodes as silent bytes, not a full-scale click")
    func nanSampleInBufferIsSilence() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 3))
        buffer.frameLength = 3
        let channelData = try #require(buffer.floatChannelData)
        channelData[0][0] = .nan
        channelData[0][1] = .infinity
        channelData[0][2] = -.infinity

        let contract = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let data = PCMDataEncoder.data(from: buffer, format: contract)
        var samples: [Int16] = []
        var i = 0
        while i + 1 < data.count {
            samples.append(Int16(bitPattern: UInt16(data[i]) | (UInt16(data[i + 1]) << 8)))
            i += 2
        }
        #expect(samples == [0, 32767, -32767])
    }
}
