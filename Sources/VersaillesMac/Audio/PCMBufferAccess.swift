#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import VersaillesCore

/// Shared sample-addressing helpers for `AVAudioPCMBuffer` access.
///
/// `AVAudioPCMBuffer.channelData` is `UnsafeMutablePointer<UnsafeMutablePointer<T>>`
/// where element 0 points at the first channel's storage. For interleaved
/// buffers every channel's samples live in that single array, frame-major:
/// index `frame * channelCount + channel`. For non-interleaved buffers each
/// array element points at its own per-channel storage.
///
/// The read helpers take the raw `channelData` array (`[0]` is channel 0's
/// base) so callers pass `buffer.int16ChannelData` / `buffer.floatChannelData`
/// directly. The write helpers take the channel-0 mutable pointer plus the
/// layout flags. Every encoder, decoder and level meter in this target must
/// go through these helpers so interleaved stereo is never shuffled
///.
enum PCMBufferAccess {
    // MARK: - Int16

    static func int16Sample(_ channelData: UnsafePointer<UnsafeMutablePointer<Int16>>, interleaved: Bool, frame: Int, channel: Int, channelCount: Int) -> Int16 {
        interleaved
            ? channelData[0][frame * channelCount + channel]
            : channelData[channel][frame]
    }

    static func setInt16(_ value: Int16, channelData: UnsafePointer<UnsafeMutablePointer<Int16>>, interleaved: Bool, frame: Int, channel: Int, channelCount: Int) {
        if interleaved {
            channelData[0][frame * channelCount + channel] = value
        } else {
            channelData[channel][frame] = value
        }
    }

    // MARK: - Float

    static func floatSample(_ channelData: UnsafePointer<UnsafeMutablePointer<Float>>, interleaved: Bool, frame: Int, channel: Int, channelCount: Int) -> Float {
        interleaved
            ? channelData[0][frame * channelCount + channel]
            : channelData[channel][frame]
    }

    static func setFloat(_ value: Float, channelData: UnsafePointer<UnsafeMutablePointer<Float>>, interleaved: Bool, frame: Int, channel: Int, channelCount: Int) {
        if interleaved {
            channelData[0][frame * channelCount + channel] = value
        } else {
            channelData[channel][frame] = value
        }
    }

    // MARK: - Conversion

    /// Converts a float sample to PCM16 with rounding and clamping.
    ///
    /// −1.0 maps to −32767 (not −32768): the scale is symmetric with +1.0 →
    /// 32767, and `RMSLevel` divides by 32768 on read. One scale, one home
    /// (this helper; used by `PCMDataEncoder`).
    static func pcm16(fromFloat value: Float) -> Int16 {
        // NaN becomes silence, never full scale: min/max with NaN would
        // otherwise return an extreme and turn one bad sample into a click
        // at full scale. Infinities are not
        // NaN and saturate through the clamp below.
        if value.isNaN { return 0 }
        let clamped = max(-1.0, min(1.0, Double(value)))
        let rounded = (clamped * 32767.0).rounded()
        let bounded = max(-32767.0, min(32767.0, rounded))
        return Int16(bounded)
    }
}

#if canImport(AVFoundation)
/// One-shot holder for the single input buffer of an `AVAudioConverter`
/// conversion.
///
/// The converter input block is `@Sendable` on SDK 26 but non-Sendable on
/// SDK 27, and `AVAudioPCMBuffer` is not `Sendable`, so the block may not
/// capture the buffer (nor a captured `var` flag) directly on the older
/// SDK. This box is the one justified `@unchecked Sendable` here:
/// `convert(to:error:withInputFrom:)` invokes the block synchronously on
/// the calling thread, the lock serializes `take()`, and the buffered
/// buffer is never mutated through the box after creation (the converter
/// only reads it). `take()` returns the buffer on the first call and
/// `nil` afterwards, replacing the old captured `consumed` flag.
final class ConverterInputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    /// Returns the buffered buffer exactly once; `nil` on later calls.
    func take() -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let taken = buffer
        buffer = nil
        return taken
    }
}

/// Where a converter writes, kept from one buffer to the next: making a new one for every piece of sound took more than half of the
/// work of converting it (#774).
///
/// `@unchecked Sendable`: each one belongs to one converter, which is used serially, and what is in it is read before the next
/// conversion.
final class ConverterOutput: @unchecked Sendable {
    private var kept: AVAudioPCMBuffer?

    /// Empty, with room for `frames`.
    func buffer(of format: AVAudioFormat, for frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        if kept?.format != format || (kept?.frameCapacity ?? 0) < frames {
            kept = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        }
        kept?.frameLength = 0
        return kept
    }
}
#endif
