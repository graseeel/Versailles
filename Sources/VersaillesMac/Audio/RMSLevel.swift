import AVFoundation
import Foundation
import VersaillesCore

/// Computes the RMS level (0...1) of a PCM buffer for the listening animation.
public enum RMSLevel {
    /// Returns the RMS of the samples in a PCM buffer, clamped to 0...1.
    ///
    /// Float buffers are read directly; Int16 buffers (a possible hardware
    /// format) are scaled by 1/32768 — the inverse of `PCMDataEncoder`'s
    /// float→PCM16 scale. Both interleaved and non-interleaved layouts work.
    public static func level(of buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        let channels = max(1, Int(buffer.format.channelCount))
        guard frameCount > 0 else { return 0 }
        var sumSquares: Double = 0
        if let channelData = buffer.floatChannelData {
            let interleaved = buffer.format.isInterleaved
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let sample = Double(PCMBufferAccess.floatSample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels))
                    sumSquares += sample * sample
                }
            }
        } else if let channelData = buffer.int16ChannelData {
            let interleaved = buffer.format.isInterleaved
            for i in 0..<frameCount {
                for ch in 0..<channels {
                    let sample = Double(PCMBufferAccess.int16Sample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)) / 32768.0
                    sumSquares += sample * sample
                }
            }
        } else {
            return 0
        }
        let total = Double(frameCount * channels)
        return Float(min(1, sqrt(sumSquares / total)))
    }

    /// Returns the RMS of an ``AudioChunk`` in either supported encoding, clamped to 0...1.
    public static func level(of chunk: AudioChunk) -> Float {
        let bytes = [UInt8](chunk.data)
        guard !bytes.isEmpty else { return 0 }
        var sumSquares = 0.0
        var count = 0
        switch chunk.format.encoding {
        case .pcmInt16:
            var i = 0
            while i + 1 < bytes.count {
                let value = UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)
                let sample = Double(Int16(bitPattern: value)) / 32768.0
                sumSquares += sample * sample
                count += 1
                i += 2
            }
        case .pcmFloat32:
            var i = 0
            while i + 3 < bytes.count {
                let bits = UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) |
                    (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
                let sample = Double(Float(bitPattern: bits))
                sumSquares += sample * sample
                count += 1
                i += 4
            }
        }
        guard count > 0 else { return 0 }
        return Float(min(1, sqrt(sumSquares / Double(count))))
    }
}
