import AVFoundation
import Testing
@testable import VersaillesMac
import VersaillesCore

@Suite("RMSLevel")
struct RMSLevelTests {
    private func buffer(samples: [Float], sampleRate: Double = 16_000) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else {
            Issue.record("Could not allocate test buffer")
            throw VersaillesError.decoding("test buffer allocation failed")
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        guard let channelData = buffer.floatChannelData else {
            Issue.record("No float channel data")
            throw VersaillesError.decoding("test buffer has no channel data")
        }
        for (index, sample) in samples.enumerated() {
            channelData[0][index] = sample
        }
        return buffer
    }

    @Test("RMS of silence is zero, of full scale is one")
    func silenceAndFullScale() throws {
        #expect(RMSLevel.level(of: try buffer(samples: [0, 0, 0, 0])) == 0)
        #expect(RMSLevel.level(of: try buffer(samples: [1, 1, 1, 1])) == 1)
        #expect(RMSLevel.level(of: try buffer(samples: [-1, -1])) == 1)
    }

    @Test("RMS matches the textbook value")
    func textbookRMS() throws {
        // sqrt((0.5^2 + 0.5^2) / 2) == 0.5
        let level = RMSLevel.level(of: try buffer(samples: [0.5, -0.5, 0.5, -0.5]))
        #expect(abs(level - 0.5) < 0.001)
    }

    @Test("Chunk RMS works for PCM16 and PCM32 encodings")
    func chunkEncodings() {
        func pcm16(_ samples: [Int16]) -> AudioChunk {
            var bytes = [UInt8]()
            for sample in samples {
                let bits = UInt16(bitPattern: sample)
                bytes.append(UInt8(bits & 0xFF))
                bytes.append(UInt8((bits >> 8) & 0xFF))
            }
            return AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(bytes), hostTimeNanos: 0)
        }
        func pcmF32(_ samples: [Float]) -> AudioChunk {
            var bytes = [UInt8]()
            for sample in samples {
                let bits = sample.bitPattern
                bytes.append(UInt8(bits & 0xFF))
                bytes.append(UInt8((bits >> 8) & 0xFF))
                bytes.append(UInt8((bits >> 16) & 0xFF))
                bytes.append(UInt8((bits >> 24) & 0xFF))
            }
            return AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32), data: Data(bytes), hostTimeNanos: 0)
        }
        #expect(RMSLevel.level(of: pcm16([])) == 0)
        #expect(RMSLevel.level(of: pcm16([0, 0])) == 0)
        #expect(abs(RMSLevel.level(of: pcm16([16384, -16384])) - 0.5) < 0.001)
        #expect(RMSLevel.level(of: pcmF32([0, 0])) == 0)
        #expect(abs(RMSLevel.level(of: pcmF32([0.25, 0.25])) - 0.25) < 0.001)
    }
}
