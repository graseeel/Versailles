import Foundation
import VersaillesCore

/// Configuration for end-of-speech (endpointing) and barge-in detection.
///
/// The defaults follow the Phase 2 brief: a 700 ms silence window (inside the
/// 600–800 ms band) and an RMS silence threshold of 0.02 (about -34 dBFS).
/// A shorter silence window feels snappier but risks cutting mid-sentence
/// pauses; a longer one is safer but adds that much latency to every turn.
public struct VoiceEndpointingConfiguration: Hashable, Sendable {
    /// RMS level at or below which audio counts as silence: judged per window of about 20 ms
    /// while waiting for speech, and per chunk once speech has started.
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
    /// How much speech-level audio must be heard before the user counts as
    /// having started to speak. Clicks, bumps and most keystrokes are shorter
    /// than this and do not start a turn; `.zero` disables the check.
    ///
    /// The audio is counted in windows of about 20 ms, and a burst counts every
    /// window it touches, so the edge is soft by up to one window: with 150 ms a
    /// burst of 120 ms or less never qualifies, one of 160 ms or more always does,
    /// and in between it depends on where the burst falls (measured in
    /// `docs/arquitetura/notas-2/lalande.md`).
    public var minimumSpeechDuration: Duration
    /// The longest dip below the noise floor that still counts as part of the
    /// same stretch of speech while `minimumSpeechDuration` is being measured
    /// (a stop consonant, a breath between syllables). A longer pause starts
    /// the count over, so clicks further apart than this do not add up to speech.
    /// Only windows that are entirely below the floor count as pause, so the
    /// tolerance is soft by up to one window as well.
    public var speechPauseTolerance: Duration

    public init(
        noiseFloorThreshold: Float = 0.02,
        silenceDuration: Duration = .milliseconds(700),
        speechThreshold: Float = 0.08,
        echoSuppressionWindow: Duration = .milliseconds(300),
        finalDrainTimeout: Duration = .milliseconds(500),
        minimumSpeechDuration: Duration = .milliseconds(150),
        speechPauseTolerance: Duration = .milliseconds(100)
    ) {
        self.noiseFloorThreshold = noiseFloorThreshold
        self.silenceDuration = silenceDuration
        self.speechThreshold = speechThreshold
        self.echoSuppressionWindow = echoSuppressionWindow
        self.finalDrainTimeout = finalDrainTimeout
        self.minimumSpeechDuration = minimumSpeechDuration
        self.speechPauseTolerance = speechPauseTolerance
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
        rms(of: samples(of: chunk)[...])
    }

    /// The samples of `chunk` as -1…1 values, interleaved when there are several channels.
    /// A trailing partial sample is ignored.
    static func samples(of chunk: AudioChunk) -> [Double] {
        let bytes = [UInt8](chunk.data)
        var samples: [Double] = []
        switch chunk.format.encoding {
        case .pcmInt16:
            samples.reserveCapacity(bytes.count / 2)
            var index = 0
            while index + 1 < bytes.count {
                let unsigned = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                samples.append(Double(Int16(bitPattern: unsigned)) / 32768.0)
                index += 2
            }
        case .pcmFloat32:
            samples.reserveCapacity(bytes.count / 4)
            var index = 0
            while index + 3 < bytes.count {
                let bits = UInt32(bytes[index]) |
                    (UInt32(bytes[index + 1]) << 8) |
                    (UInt32(bytes[index + 2]) << 16) |
                    (UInt32(bytes[index + 3]) << 24)
                samples.append(Double(Float(bitPattern: bits)))
                index += 4
            }
        }
        return samples
    }

    /// RMS of `samples`, or 0 when there are none.
    static func rms(of samples: ArraySlice<Double>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in samples { sumSquares += sample * sample }
        return Float(min(1, sqrt(sumSquares / Double(samples.count))))
    }
}

/// A speech-activity decision taken by ``VoiceEndpointingDetector``.
///
/// Both cases carry host times in the same clock as ``AudioChunk/hostTimeNanos``.
/// The microphone stamps a chunk with the moment it was *delivered* (the tap hands
/// over 100 to 400 ms of audio at a time), so these times are chunk-granular: they
/// can trail the real sound by up to one chunk.
public enum VoiceActivityEvent: Hashable, Sendable {
    /// The user started to speak: at least
    /// ``VoiceEndpointingConfiguration/minimumSpeechDuration`` of speech-level
    /// audio was heard. Reported once per turn, so it arrives that long after
    /// the onset; `hostTimeNanos` is the stamp of the chunk that held the onset
    /// (the first speech-level audio of the qualified run), not of the chunk that
    /// confirmed it.
    case userSpeechStarted(hostTimeNanos: UInt64)
    /// Silence lasted ``VoiceEndpointingConfiguration/silenceDuration`` after
    /// qualified speech. `hostTimeNanos` is the host time of the chunk that
    /// completed the silence window, that is, when the decision was taken.
    case endpointReached(hostTimeNanos: UInt64)
}

/// Pure speech-activity detector driven by chunk host timestamps.
///
/// Feed it one ``AudioChunk`` per call. It reports ``VoiceActivityEvent``s:
///
/// - ``VoiceActivityEvent/userSpeechStarted(hostTimeNanos:)`` once speech-level
///   audio (RMS above `noiseFloorThreshold`) has accumulated for
///   `minimumSpeechDuration`. A click, a door or a keystroke is usually shorter
///   than that and does not count, and neither does it arm endpointing. Sustained
///   noise, fast typing or a long thud can still qualify: this is a duration
///   filter, not a speech classifier.
/// - ``VoiceActivityEvent/endpointReached(hostTimeNanos:)`` when, after
///   qualified speech, silence lasted at least `silenceDuration`.
///
/// Speech time is audio time: the duration of the audio the chunks carry, judged
/// in windows of about 20 ms inside each chunk, so the result does not depend on
/// how big the producer's chunks are (the microphone tap delivers 100 to 400 ms
/// at a time). A chunk whose format cannot say how long its audio is counts as
/// long enough on its own. Silence is measured with `hostTimeNanos` (monotonic
/// host time supplied by the producer on each chunk) instead of a sleep-based
/// timer, which keeps the decision deterministic in tests and independent of
/// task scheduling. Producers must supply monotonically increasing timestamps;
/// constant or zero timestamps never advance the silence window (Dangeau B5).
public struct VoiceEndpointingDetector: Sendable {
    public private(set) var configuration: VoiceEndpointingConfiguration
    private var hasSpeech = false
    private var candidateSpeechNanos: UInt64 = 0
    private var candidatePauseNanos: UInt64 = 0
    private var candidateOnsetNanos: UInt64?
    private var silenceStartedAtNanos: UInt64?
    private var ended = false

    public init(configuration: VoiceEndpointingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Whether qualified speech (at least `minimumSpeechDuration` of
    /// speech-level audio) was observed since the last reset.
    public var sawSpeech: Bool { hasSpeech }

    /// Whether the endpoint already fired for this utterance.
    public var isEnded: Bool { ended }

    /// Feeds one chunk; returns the event it triggered, if any. Each event is
    /// reported at most once per utterance (until ``reset()``).
    public mutating func ingest(_ chunk: AudioChunk) -> VoiceActivityEvent? {
        guard !ended else { return nil }
        guard hasSpeech else { return ingestBeforeSpeech(chunk) }
        guard ChunkRMSLevel.level(of: chunk) <= configuration.noiseFloorThreshold else {
            silenceStartedAtNanos = nil
            return nil
        }
        guard let start = silenceStartedAtNanos else {
            silenceStartedAtNanos = chunk.hostTimeNanos
            return nil
        }
        let elapsedNanos = chunk.hostTimeNanos >= start ? chunk.hostTimeNanos - start : 0
        guard elapsedNanos >= Self.nanos(of: configuration.silenceDuration) else { return nil }
        ended = true
        return .endpointReached(hostTimeNanos: chunk.hostTimeNanos)
    }

    /// Resets the detector for the next utterance.
    public mutating func reset() {
        hasSpeech = false
        dropCandidateSpeech()
        silenceStartedAtNanos = nil
        ended = false
    }

    /// While the turn has not started, the chunk is judged window by window.
    private mutating func ingestBeforeSpeech(_ chunk: AudioChunk) -> VoiceActivityEvent? {
        for window in windows(of: chunk) {
            if window.isSpeechLevel {
                if let event = noteSpeechWindow(window, chunkHostTimeNanos: chunk.hostTimeNanos) { return event }
            } else {
                notePauseWindow(window)
            }
        }
        return nil
    }

    private mutating func noteSpeechWindow(_ window: Window, chunkHostTimeNanos: UInt64) -> VoiceActivityEvent? {
        let onset = candidateOnsetNanos ?? chunkHostTimeNanos
        candidateOnsetNanos = onset
        candidatePauseNanos = 0
        // A window of unknown length cannot be timed. It counts as enough on its own whatever the
        // minimum: failing open keeps the behavior from before the minimum existed instead of
        // stopping every turn from starting.
        if let nanos = window.nanos {
            candidateSpeechNanos = candidateSpeechNanos.saturatingAdding(nanos)
            guard candidateSpeechNanos >= Self.nanos(of: configuration.minimumSpeechDuration) else { return nil }
        }
        hasSpeech = true
        dropCandidateSpeech()
        return .userSpeechStarted(hostTimeNanos: onset)
    }

    /// A below-floor window while a candidate stretch is being measured: short
    /// dips are tolerated, a longer pause discards what was counted.
    private mutating func notePauseWindow(_ window: Window) {
        guard candidateOnsetNanos != nil else { return }
        candidatePauseNanos = candidatePauseNanos.saturatingAdding(window.nanos ?? .max)
        if candidatePauseNanos > Self.nanos(of: configuration.speechPauseTolerance) {
            dropCandidateSpeech()
        }
    }

    private mutating func dropCandidateSpeech() {
        candidateSpeechNanos = 0
        candidatePauseNanos = 0
        candidateOnsetNanos = nil
    }

    /// A stretch of one chunk judged on its own.
    private struct Window {
        /// Audio time it carries; `nil` when the chunk's format cannot say.
        var nanos: UInt64?
        var isSpeechLevel: Bool
    }

    /// The level is judged over windows of about this long, whatever the chunk size.
    private static let windowSeconds = 0.020

    /// `chunk` cut into the fewest windows of at most ~20 ms, as even as whole frames allow
    /// (a 100 ms chunk gives five windows of 20 ms; a 10 ms chunk is a single window).
    private func windows(of chunk: AudioChunk) -> [Window] {
        let samples = ChunkRMSLevel.samples(of: chunk)
        let channels = max(1, chunk.format.channelCount)
        let frames = samples.count / channels
        guard frames > 0 else { return [] }
        let floor = configuration.noiseFloorThreshold
        let rate = chunk.format.sampleRate
        guard rate.isFinite, rate >= 1 else {
            return [Window(nanos: nil, isSpeechLevel: ChunkRMSLevel.rms(of: samples[...]) > floor)]
        }
        let framesPerWindow = max(1, Int((min(rate, 1e12) * Self.windowSeconds).rounded()))
        let count = (frames + framesPerWindow - 1) / framesPerWindow
        return (0..<count).map { index in
            let first = index * frames / count
            let end = (index + 1) * frames / count
            let level = ChunkRMSLevel.rms(of: samples[(first * channels)..<(end * channels)])
            return Window(nanos: Self.nanos(frames: end - first, sampleRate: rate), isSpeechLevel: level > floor)
        }
    }

    /// Audio time of `frames` at `sampleRate`, saturating; `nil` for a rate that cannot time audio.
    private static func nanos(frames: Int, sampleRate: Double) -> UInt64? {
        guard sampleRate.isFinite, sampleRate >= 1 else { return nil }
        let (product, overflowed) = UInt64(frames).multipliedReportingOverflow(by: 1_000_000_000)
        return overflowed ? .max : product / UInt64(min(sampleRate, 1e12).rounded())
    }

    /// `duration` in nanoseconds. Saturates instead of trapping: a negative duration counts as
    /// zero and one too long for 64 bits counts as `UInt64.max`, which no audio of known length reaches.
    private static func nanos(of duration: Duration) -> UInt64 {
        guard duration > .zero else { return 0 }
        let parts = duration.components
        let (wholeSeconds, secondsOverflowed) = UInt64(parts.seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !secondsOverflowed else { return .max }
        let (total, totalOverflowed) = wholeSeconds.addingReportingOverflow(UInt64(parts.attoseconds) / 1_000_000_000)
        return totalOverflowed ? .max : total
    }
}

private extension UInt64 {
    /// `self + other`, or `UInt64.max` when that does not fit.
    func saturatingAdding(_ other: UInt64) -> UInt64 {
        let (sum, overflowed) = addingReportingOverflow(other)
        return overflowed ? .max : sum
    }
}
