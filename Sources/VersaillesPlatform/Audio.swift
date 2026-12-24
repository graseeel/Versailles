import Foundation
import VersaillesCore

/// Configuration for microphone input.
public struct AudioInputConfiguration: Hashable, Codable, Sendable {
    public var format: AudioFormat?
    public var voiceProcessing: Bool

    public init(format: AudioFormat? = nil, voiceProcessing: Bool) {
        self.format = format
        self.voiceProcessing = voiceProcessing
    }
}

/// Captured microphone input and its live level meter.
public protocol AudioInput: Sendable {
    /// Starts capture and returns audio chunks.
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>
    /// Stops capture.
    func stop() async
    /// RMS input level in the range 0...1 for the listening animation.
    ///
    /// Every access returns a new independent broadcast stream. Implementations must not treat
    /// this property as a single-shot stream consumed by the first observer.
    var level: AsyncStream<Float> { get }
    /// How long after it was said a sound comes out of the open microphone, as the device tells it: a Bluetooth headset
    /// takes much longer than the microphone of the Mac. `AudioChunk.hostTimeNanos` is when it came out.
    var latency: Duration { get }
}

public extension AudioInput {
    var latency: Duration { .zero }
}

/// Plays streamed assistant audio.
public protocol AudioOutput: Sendable {
    /// Plays a stream of audio chunks until it finishes or is stopped.
    func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws
    /// Stops playback immediately.
    func stop() async
    /// Whether audio is currently playing.
    var isPlaying: Bool { get async }
}

/// Whether the machine is playing sound that is not the assistant's.
public protocol MediaPlaybackProbing: Sendable {
    /// Whether there is something to pause, the sign asked for before the system's play/pause key, which toggles: calls
    /// and games do not count. Nil when the system cannot say.
    func isAudioPlaying() async -> Bool?
    /// Whether any other process is sending audio out, calls and games included: then a voice in the microphone may
    /// have come out of this machine. Not what is known to be silent: a muted output, or an open one measured to play
    /// nothing. Nil when the system cannot say.
    func isAnySoundPlaying() async -> Bool?
}
