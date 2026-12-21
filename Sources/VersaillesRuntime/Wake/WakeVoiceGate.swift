import Foundation
import VersaillesCore

/// Settings of the cheap voice gate that runs while the app waits for its name.
public struct WakeVoiceGateConfiguration: Hashable, Sendable {
    /// Lowest RMS (0...1) that can start voice, whatever the measured room noise.
    public var minimumOnsetLevel: Float
    /// Voice starts above `onsetFactor ×` the room noise floor.
    public var onsetFactor: Float
    /// Voice continues above `holdFactor ×` the noise floor (lower than onset, so it does not
    /// flicker on soft syllables).
    public var holdFactor: Float
    /// How long the level must stay above onset before it counts as voice: clicks, bumps and
    /// keystrokes are shorter.
    public var minimumVoiceDuration: Duration
    /// How long the level must stay below hold before the voice counts as ended.
    public var hangover: Duration
    /// The noise floor never goes above this, so a loud room cannot lift the gate out of reach.
    public var maximumNoiseFloor: Float
    /// The floor the gate starts with.
    public var initialNoiseFloor: Float

    public init(
        minimumOnsetLevel: Float = 0.012,
        onsetFactor: Float = 2.5,
        holdFactor: Float = 1.5,
        minimumVoiceDuration: Duration = .milliseconds(120),
        hangover: Duration = .milliseconds(500),
        maximumNoiseFloor: Float = 0.02,
        initialNoiseFloor: Float = 0.004
    ) {
        self.minimumOnsetLevel = minimumOnsetLevel
        self.onsetFactor = onsetFactor
        self.holdFactor = holdFactor
        self.minimumVoiceDuration = minimumVoiceDuration
        self.hangover = hangover
        self.maximumNoiseFloor = maximumNoiseFloor
        self.initialNoiseFloor = initialNoiseFloor
    }
}

/// What the gate saw change.
public enum WakeGateEvent: Hashable, Sendable {
    case voiceStarted
    case voiceEnded
}

/// Energy-based voice detection: the only thing that runs on every audio buffer while the app
/// waits for its name. A few comparisons and one multiply-add per buffer; no allocation, no
/// timer. The recognizer starts only when this says someone is talking.
///
/// The noise floor follows the room while it is quiet (fast down, slow up) and is frozen while
/// voice is on, so a long sentence does not teach the gate that speech is noise.
public struct WakeVoiceGate: Sendable {
    public let configuration: WakeVoiceGateConfiguration
    public private(set) var noiseFloor: Float
    public private(set) var isVoiceActive = false
    private var aboveOnsetSince: ContinuousClock.Instant?
    private var belowHoldSince: ContinuousClock.Instant?

    public init(configuration: WakeVoiceGateConfiguration = WakeVoiceGateConfiguration()) {
        self.configuration = configuration
        self.noiseFloor = min(configuration.maximumNoiseFloor, configuration.initialNoiseFloor)
    }

    public var onsetLevel: Float {
        max(configuration.minimumOnsetLevel, noiseFloor * configuration.onsetFactor)
    }

    public var holdLevel: Float {
        max(configuration.minimumOnsetLevel * configuration.holdFactor / configuration.onsetFactor,
            noiseFloor * configuration.holdFactor)
    }

    /// Feeds one buffer's RMS level heard at `now`; returns a change, if any.
    public mutating func process(level rawLevel: Float, at now: ContinuousClock.Instant) -> WakeGateEvent? {
        let level = rawLevel.isFinite ? min(1, max(0, rawLevel)) : 0
        if isVoiceActive {
            if level >= holdLevel {
                belowHoldSince = nil
                return nil
            }
            let since = belowHoldSince ?? now
            belowHoldSince = since
            if now - since >= configuration.hangover {
                isVoiceActive = false
                belowHoldSince = nil
                aboveOnsetSince = nil
                return .voiceEnded
            }
            return nil
        }

        if level >= onsetLevel {
            let since = aboveOnsetSince ?? now
            aboveOnsetSince = since
            if now - since >= configuration.minimumVoiceDuration {
                isVoiceActive = true
                aboveOnsetSince = nil
                return .voiceStarted
            }
            return nil
        }
        aboveOnsetSince = nil
        adaptFloor(to: level)
        return nil
    }

    /// Forgets voice in progress (after the microphone was stopped), keeping the learned floor.
    public mutating func reset() {
        isVoiceActive = false
        aboveOnsetSince = nil
        belowHoldSince = nil
    }

    private mutating func adaptFloor(to level: Float) {
        let alpha: Float = level < noiseFloor ? 0.1 : 0.01
        let next = noiseFloor * (1 - alpha) + level * alpha
        noiseFloor = min(configuration.maximumNoiseFloor, max(0.0005, next))
    }
}

/// The last moments of microphone audio, kept so the recognizer hears the start of the name:
/// the gate needs ``WakeVoiceGateConfiguration/minimumVoiceDuration`` (and the recognizer a
/// moment to start) after the first syllable.
///
/// Bounded by duration: at 16 kHz mono 16-bit, one second is 32 KB.
public struct WakePreRollBuffer: Sendable {
    public let capacity: Duration
    private var chunks: [AudioChunk] = []
    private var bufferedSeconds: Double = 0

    public init(capacity: Duration = .milliseconds(1_000)) {
        self.capacity = capacity
    }

    public var duration: Duration { .milliseconds(Int((bufferedSeconds * 1_000).rounded())) }
    public var byteCount: Int { chunks.reduce(0) { $0 + $1.data.count } }
    public var isEmpty: Bool { chunks.isEmpty }

    public mutating func append(_ chunk: AudioChunk) {
        let seconds = Self.seconds(of: chunk)
        guard seconds > 0 else { return }
        chunks.append(chunk)
        bufferedSeconds += seconds
        let limit = Double(capacity.components.seconds) + Double(capacity.components.attoseconds) / 1e18
        while chunks.count > 1, bufferedSeconds - Self.seconds(of: chunks[0]) >= limit {
            bufferedSeconds -= Self.seconds(of: chunks.removeFirst())
        }
    }

    /// Hands over everything buffered, oldest first, and empties the buffer.
    public mutating func drain() -> [AudioChunk] {
        defer { removeAll() }
        return chunks
    }

    public mutating func removeAll() {
        chunks.removeAll(keepingCapacity: true)
        bufferedSeconds = 0
    }

    static func seconds(of chunk: AudioChunk) -> Double {
        let format = chunk.format
        let bytesPerSample = format.encoding == .pcmInt16 ? 2 : 4
        let frameBytes = bytesPerSample * max(1, format.channelCount)
        guard format.sampleRate > 0 else { return 0 }
        return Double(chunk.data.count / frameBytes) / format.sampleRate
    }
}
