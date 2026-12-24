import AVFoundation
import Foundation
import os
import VersaillesCore
import VersaillesRuntime

public extension WakeEngineAudioSource {
    /// The agent test mode: hears `room` instead of a device, and everything after the device is the same. No permission is
    /// read and no engine is made. Not through the ``MusicFilter``, which takes out what this Mac plays: the recording has none
    /// of it. Who spoke is still told by whether the Mac plays (``VoiceInTheRoom/hearsARecording(_:)``).
    convenience init(room: AgentTestRoom, tail: MicrophoneTail?) {
        // The moment of the block being handed over; the frame asks for it at once, on the same thread.
        let moment = OSAllocatedUnfairLock(initialState: UInt64(0))
        self.init(driver: Driver(mayOpenMicrophone: { true }, open: { onBuffer, _ in
            let leave = room.listen { chunk in
                guard let buffer = Self.buffer(of: chunk) else { return false }
                moment.withLock { $0 = chunk.hostTimeNanos }
                onBuffer(buffer, nil)
                return true
            }
            return Capture(close: leave)
        }), tail: tail, hostTime: { moment.withLock { $0 } })
    }

    private static func buffer(of chunk: AudioChunk) -> AVAudioPCMBuffer? {
        let frames = chunk.data.count / MemoryLayout<Int16>.size
        guard let format = PCMDataEncoder.avFormat(for: chunk.format),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.int16ChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        chunk.data.withUnsafeBytes { UnsafeMutableRawPointer(samples[0]).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return buffer
    }
}
