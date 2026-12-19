import Foundation
import VersaillesCore

/// Configuration for end-of-speech (endpointing) and barge-in detection.
///
/// The defaults follow the Phase 2 brief: a 700 ms silence window (inside the
/// 600–800 ms band) and an RMS silence threshold of 0.02 (about -34 dBFS).
/// A shorter silence window feels snappier but risks cutting mid-sentence
/// pauses; a longer one is safer but adds that much latency to every turn.
public struct VoiceEndpointingConfiguration: Hashable, Sendable {
    /// RMS level at or below which a chunk counts as silence.
    public var noiseFloorThreshold: Float
    /// How long the input must stay silent before endpointing fires.
    public var silenceDuration: Duration
    /// RMS level above which speech is detected for barge-in.
    public var speechThreshold: Float
    /// Minimum time between the start of TTS playback and barge-in arming.
    /// During this window microphone energy is treated as echo of the
    /// assistant's own speech (see `VoicePipeline`).
    public var echoSuppressionWindow: Duration
    /// Maximum wait after `finishInput()` for a provider's transcript task
    /// to hand off the final transcript before emitting `.endpointReached`.
    /// When the final arrives sooner, the pipeline wakes immediately with no
    /// fixed delay. Kept bounded (rather than waiting indefinitely) because
    /// contract #2 leaves `transcripts` open across utterances; an unbounded
    /// wait would deadlock whenever a provider emits no final for an utterance
    /// (Dangeau R2).
    public var finalDrainTimeout: Duration

    public init(
        noiseFloorThreshold: Float = 0.02,
        silenceDuration: Duration = .milliseconds(700),
        speechThreshold: Float = 0.08,
        echoSuppressionWindow: Duration = .milliseconds(300),
        finalDrainTimeout: Duration = .milliseconds(500)
    ) {
        self.noiseFloorThreshold = noiseFloorThreshold
        self.silenceDuration = silenceDuration
        self.speechThreshold = speechThreshold
        self.echoSuppressionWindow = echoSuppressionWindow
        self.finalDrainTimeout = finalDrainTimeout
    }

    /// The default endpointing configuration (700 ms silence).
    public static let `default` = VoiceEndpointingConfiguration()
}

/// Computes the RMS level (0…1) of one contract audio chunk.
///
/// Works for both PCM16 and PCM32 chunks without any platform framework, so
/// the endpointing logic stays portable and unit-testable.
public enum ChunkRMSLevel {
    /// Returns the RMS level of `chunk`, or 0 for an empty/undecodable chunk.
    public static func level(of chunk: AudioChunk) -> Float {
        let bytes = [UInt8](chunk.data)
        guard !bytes.isEmpty else { return 0 }
        var sumSquares = 0.0
        var sampleCount = 0

        switch chunk.format.encoding {
        case .pcmInt16:
            var index = 0
            while index + 1 < bytes.count {
                let unsigned = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                let sample = Double(Int16(bitPattern: unsigned)) / 32768.0
                sumSquares += sample * sample
                sampleCount += 1
                index += 2
            }
        case .pcmFloat32:
            var index = 0
            while index + 3 < bytes.count {
                let bits = UInt32(bytes[index]) |
                    (UInt32(bytes[index + 1]) << 8) |
                    (UInt32(bytes[index + 2]) << 16) |
                    (UInt32(bytes[index + 3]) << 24)
                let sample = Double(Float(bitPattern: bits))
                sumSquares += sample * sample
                sampleCount += 1
                index += 4
            }
        }

        guard sampleCount > 0 else { return 0 }
        return Float(min(1, sqrt(sumSquares / Double(sampleCount))))
    }
}

/// Pure end-of-speech detector driven by chunk host timestamps.
///
/// Feed it one ``AudioChunk`` per call; it reports whether the endpoint was
/// reached, i.e. speech was seen and then silence lasted at least
/// `configuration.silenceDuration`. Using `hostTimeNanos` (monotonic host
/// time supplied by the producer on each chunk) instead of a sleep-based timer
/// keeps the decision deterministic in tests and independent of task
/// scheduling. Producers must supply monotonically increasing timestamps;
/// constant or zero timestamps never advance the silence window (Dangeau B5).
public struct VoiceEndpointingDetector: Sendable {
    public private(set) var configuration: VoiceEndpointingConfiguration
    private var hasSpeech = false
    private var silenceStartedAtNanos: UInt64?
    private var ended = false

    public init(configuration: VoiceEndpointingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Whether any speech-level chunk was observed since the last reset.
    public var sawSpeech: Bool { hasSpeech }

    /// Whether the endpoint already fired for this utterance.
    public var isEnded: Bool { ended }

    /// Feeds one chunk; returns `true` exactly once, when the silence window
    /// has elapsed after speech.
    public mutating func ingest(_ chunk: AudioChunk) -> Bool {
        guard !ended else { return false }
        let level = ChunkRMSLevel.level(of: chunk)
        if level > configuration.noiseFloorThreshold {
            hasSpeech = true
            silenceStartedAtNanos = nil
            return false
        }
        guard hasSpeech else { return false }
        if silenceStartedAtNanos == nil {
            silenceStartedAtNanos = chunk.hostTimeNanos
            return false
        }
        guard let start = silenceStartedAtNanos else { return false }
        let elapsedNanos = chunk.hostTimeNanos >= start ? chunk.hostTimeNanos - start : 0
        let requiredNanos = UInt64(configuration.silenceDuration.components.seconds) * 1_000_000_000
            + UInt64(configuration.silenceDuration.components.attoseconds) / 1_000_000_000
        if elapsedNanos >= requiredNanos {
            ended = true
            return true
        }
        return false
    }

    /// Resets the detector for the next utterance.
    public mutating func reset() {
        hasSpeech = false
        silenceStartedAtNanos = nil
        ended = false
    }
}
