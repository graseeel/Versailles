import Foundation
import VersaillesCore

/// Configuration for end-of-speech (endpointing) and barge-in detection.
///
/// The defaults follow the Phase 2 brief: a 700 ms silence window (inside the
/// 600–800 ms band) and a minimum RMS silence threshold of 0.02 (about -34 dBFS).
/// A shorter silence window feels snappier but risks cutting mid-sentence
/// pauses; a longer one is safer but adds that much latency to every turn.
public struct VoiceEndpointingConfiguration: Hashable, Sendable {
    /// RMS level at or below which audio counts as silence in an ordinary room. The detector raises the
    /// effective level from noise measured at the start of listening and slowly while quiet, and lowers it in a quiet
    /// room (``quietRoomFactor``).
    public var noiseFloorThreshold: Float
    /// In a quiet room the floor is `quietRoomFactor ×` its measured noise, if that is below ``noiseFloorThreshold``: a word
    /// said very low, or into a microphone with little gain, never reaches a fixed one (issue #28).
    public var quietRoomFactor: Float
    /// That low floor only starts a turn. Once somebody speaks, silence is also what stays below this part of how loud they
    /// speak, never more than the ordinary floor: a key or a television far away does not hold the turn of a normal voice.
    /// Called by name, the person showed how loud they speak before it: the turn starts only above the same part.
    public var voicePart: Float
    /// Whether measured background noise may raise the floor above ``noiseFloorThreshold``.
    /// Enabled by default, preserving the existing estimator. `false` restores the fixed floor
    /// for A/B measurement; no new cap or estimator is introduced.
    public var adaptiveNoiseFloorEnabled: Bool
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
    ///.
    public var finalDrainTimeout: Duration
    /// How much speech-level audio must be heard before the user counts as
    /// having started to speak. Clicks, bumps and most keystrokes are shorter
    /// than this and do not start a turn; `.zero` disables the check.
    ///
    /// The audio is counted in windows of about 20 ms, and a burst counts every
    /// window it touches, so the edge is soft by up to one window: with 150 ms a
    /// burst of 120 ms or less never qualifies, one of 160 ms or more always does,
    /// and in between it depends on where the burst falls (measured in
    ///).
    public var minimumSpeechDuration: Duration
    /// The longest dip below the noise floor that still counts as part of the
    /// same stretch of speech while `minimumSpeechDuration` is being measured
    /// (a stop consonant, a breath between syllables). A longer pause starts
    /// the count over, so clicks further apart than this do not add up to speech.
    /// Only windows that are entirely below the floor count as pause, so the
    /// tolerance is soft by up to one window as well.
    public var speechPauseTolerance: Duration
    /// How long microphone energy above `speechThreshold` must last before interrupting TTS.
    /// `.zero` restores single-sample barge-in.
    public var bargeInMinimumSpeechDuration: Duration
    /// How much louder than the echo of the assistant's own voice the microphone must be for a
    /// sample to count toward barge-in while the assistant speaks.
    ///
    /// The pipeline keeps an echo reference for every utterance: the loudest level heard while
    /// the assistant speaks that did not count toward barge-in (the echo-suppression window
    /// included), fading by half every ``BargeInGate/echoReferenceHalfLife``. A sample counts
    /// only above `max(speechThreshold, bargeInEchoMargin × reference)`. When the system voice
    /// processing cancels the echo the reference stays near zero and the gate is just
    /// `speechThreshold`; when it does not ("Reduzir ruído" off, the voice played outside the
    /// microphone's engine), the person must be clearly louder than the echo. `0` turns the
    /// reference off (the behavior before it existed).
    public var bargeInEchoMargin: Float

    public init(
        noiseFloorThreshold: Float = 0.02,
        quietRoomFactor: Float = 3,
        voicePart: Float = 0.4,
        adaptiveNoiseFloorEnabled: Bool = true,
        silenceDuration: Duration = .milliseconds(700),
        speechThreshold: Float = 0.08,
        echoSuppressionWindow: Duration = .milliseconds(300),
        finalDrainTimeout: Duration = .milliseconds(500),
        minimumSpeechDuration: Duration = .milliseconds(150),
        speechPauseTolerance: Duration = .milliseconds(100),
        bargeInMinimumSpeechDuration: Duration = .milliseconds(150),
        bargeInEchoMargin: Float = 2.0
    ) {
        self.noiseFloorThreshold = noiseFloorThreshold
        self.quietRoomFactor = quietRoomFactor
        self.voicePart = voicePart
        self.adaptiveNoiseFloorEnabled = adaptiveNoiseFloorEnabled
        self.silenceDuration = silenceDuration
        self.speechThreshold = speechThreshold
        self.echoSuppressionWindow = echoSuppressionWindow
        self.finalDrainTimeout = finalDrainTimeout
        self.minimumSpeechDuration = minimumSpeechDuration
        self.speechPauseTolerance = speechPauseTolerance
        self.bargeInMinimumSpeechDuration = bargeInMinimumSpeechDuration
        self.bargeInEchoMargin = bargeInEchoMargin
    }

    /// The default endpointing configuration (700 ms silence).
    public static let `default` = VoiceEndpointingConfiguration()

    // MARK: - Tuning without a rebuild (issues #28 and #29)

    /// `UserDefaults` key overriding ``minimumSpeechDuration``, in whole milliseconds (50...400).
    public static let minimumSpeechMillisecondsKey = "Versailles.voice.minimumSpeechMilliseconds"
    /// `UserDefaults` key overriding ``bargeInMinimumSpeechDuration``, in whole milliseconds (0...600).
    public static let bargeInMinimumSpeechMillisecondsKey = "Versailles.voice.bargeInMinimumSpeechMilliseconds"
    /// `UserDefaults` key overriding ``bargeInEchoMargin`` (0, or 1...8).
    public static let bargeInEchoMarginKey = "Versailles.voice.bargeInEchoMargin"
    /// `UserDefaults` key overriding ``adaptiveNoiseFloorEnabled`` (Boolean, default true).
    public static let adaptiveNoiseFloorKey = "Versailles.voice.adaptiveNoiseFloor"

    /// The defaults, with any override saved under the keys above. A missing key, a value of
    /// another type or one out of range keeps the default, so a typo cannot make listening
    /// unusable. Meant for the real-microphone measurement of #28/#29:
    /// change a value with `defaults write`, restart
    /// the app, measure. No override is shipped; without one this equals ``default``.
    public static func load(from defaults: UserDefaults = .standard) -> VoiceEndpointingConfiguration {
        var configuration = VoiceEndpointingConfiguration()
        if let ms = integer(defaults, minimumSpeechMillisecondsKey), (50...400).contains(ms) {
            configuration.minimumSpeechDuration = .milliseconds(ms)
        }
        if let ms = integer(defaults, bargeInMinimumSpeechMillisecondsKey), (0...600).contains(ms) {
            configuration.bargeInMinimumSpeechDuration = .milliseconds(ms)
        }
        if let margin = number(defaults, bargeInEchoMarginKey), margin == 0 || (1...8).contains(margin) {
            configuration.bargeInEchoMargin = Float(margin)
        }
        if let enabled = number(defaults, adaptiveNoiseFloorKey), enabled == 0 || enabled == 1 {
            configuration.adaptiveNoiseFloorEnabled = enabled == 1
        }
        return configuration
    }

    /// A whole number stored under `key`.
    private static func integer(_ defaults: UserDefaults, _ key: String) -> Int? {
        guard let value = number(defaults, key), value.rounded() == value else { return nil }
        return Int(value)
    }

    /// A finite number stored under `key`: a number (`defaults write … -int 125`, `-float 2.5`) or a
    /// string holding one. Anything else, or a magnitude past a million, reads as absent.
    private static func number(_ defaults: UserDefaults, _ key: String) -> Double? {
        let value: Double?
        switch defaults.object(forKey: key) {
        case let number as NSNumber: value = number.doubleValue
        case let string as String: value = Double(string.trimmingCharacters(in: .whitespaces))
        default: value = nil
        }
        guard let value, value.isFinite, abs(value) < 1e6 else { return nil }
        return value
    }
}

/// Decides when the microphone level, while the assistant speaks, is the person interrupting
/// (barge-in) rather than the echo of the assistant's own voice (issue #29).
///
/// A pure value type driven by explicit instants, so every decision is testable without audio or
/// real time. ``VoicePipeline`` feeds it every level sample while TTS plays:
///
/// 1. During `echoSuppressionWindow` after playback starts nothing barges in; the levels heard
///    there seed the echo reference (the start of an utterance is mostly echo).
/// 2. After it, a sample *counts* only above `max(speechThreshold, bargeInEchoMargin × reference)`.
///    A sample that does not count ends the current run and feeds the reference.
/// 3. Barge-in fires once counting samples last `bargeInMinimumSpeechDuration` without a break
///    (or on the first one when that duration is `.zero`).
///
/// The reference is the loudest non-counting level of this utterance, fading by half every
/// ``echoReferenceHalfLife`` so one loud click does not raise the bar for the whole reply. Samples
/// of a run never feed it, so the person's voice does not hide itself. With the system voice
/// processing cancelling the echo the reference stays low and only `speechThreshold` matters.
public struct BargeInGate: Sendable {
    /// How fast the echo reference fades when the echo gets quieter. Two seconds covers the pause
    /// between two sentences of a reply without the next loud syllable looking like a person.
    public static let echoReferenceHalfLife: Duration = .seconds(2)

    public private(set) var configuration: VoiceEndpointingConfiguration
    private var speechStartedAt: ContinuousClock.Instant?
    private var runStartedAt: ContinuousClock.Instant?
    private var reference: Float = 0
    private var referenceAt: ContinuousClock.Instant?

    public init(configuration: VoiceEndpointingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Whether an utterance of the assistant is being watched.
    public var isActive: Bool { speechStartedAt != nil }

    /// The echo reference at `instant`: the loudest echo-like level of this utterance, faded.
    public func echoReference(at instant: ContinuousClock.Instant) -> Float {
        guard let referenceAt, reference > 0 else { return 0 }
        let elapsed = Self.seconds(referenceAt.duration(to: instant))
        guard elapsed > 0 else { return reference }
        let halfLife = Self.seconds(Self.echoReferenceHalfLife)
        return reference * Float(pow(0.5, elapsed / halfLife))
    }

    /// The level a sample must exceed at `instant` to count toward barge-in.
    public func threshold(at instant: ContinuousClock.Instant) -> Float {
        let margin = configuration.bargeInEchoMargin
        guard margin > 0 else { return configuration.speechThreshold }
        return max(configuration.speechThreshold, margin * echoReference(at: instant))
    }

    /// The assistant started an utterance at `instant`: a fresh reference and no run.
    public mutating func begin(at instant: ContinuousClock.Instant) {
        speechStartedAt = instant
        runStartedAt = nil
        reference = 0
        referenceAt = nil
    }

    /// The utterance ended (finished, stopped or interrupted).
    public mutating func end() {
        speechStartedAt = nil
        runStartedAt = nil
        reference = 0
        referenceAt = nil
    }

    /// Notes one level sample heard at `instant`. Returns `true` when it completes a barge-in;
    /// the gate then ends, so it fires once per utterance.
    public mutating func note(level: Float, at instant: ContinuousClock.Instant) -> Bool {
        guard let startedAt = speechStartedAt else { return false }
        guard startedAt.duration(to: instant) >= configuration.echoSuppressionWindow else {
            runStartedAt = nil
            feedReference(level, at: instant)
            return false
        }
        guard level > threshold(at: instant) else {
            runStartedAt = nil
            feedReference(level, at: instant)
            return false
        }
        let runStart = runStartedAt ?? instant
        runStartedAt = runStart
        if configuration.bargeInMinimumSpeechDuration > .zero {
            guard runStart.duration(to: instant) >= configuration.bargeInMinimumSpeechDuration else { return false }
        }
        end()
        return true
    }

    private mutating func feedReference(_ level: Float, at instant: ContinuousClock.Instant) {
        guard level.isFinite, level > 0 else { return }
        let faded = echoReference(at: instant)
        reference = max(faded, min(level, 1))
        referenceAt = instant
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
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
/// Speech and silence time are audio time: the duration the chunks carry, judged
/// in windows of about 20 ms inside each chunk, so the result does not depend on
/// how big the producer's chunks are (the microphone tap delivers 100 to 400 ms
/// at a time). A chunk whose format cannot say how long its audio is counts as
/// long enough on its own. Silence also uses host timestamps between chunks: gaps in delivery
/// count as elapsed silence, and an event carries the deciding chunk's stamp as before.
public struct VoiceEndpointingDetector: Sendable {
    public private(set) var configuration: VoiceEndpointingConfiguration
    private var hasSpeech = false
    /// Speech being measured before it counts as a turn.
    private struct Candidate: Sendable {
        var speechNanos: UInt64 = 0
        var pauseNanos: UInt64 = 0
        var onsetNanos: UInt64?
        var loudest = Loudest()
    }
    /// The level the loudest 150 ms stay above: how loud somebody speaks, whatever the pauses, and more than one click.
    private struct Loudest: Sendable {
        private static let measured: UInt64 = 150_000_000
        private var windows: [(level: Float, nanos: UInt64)] = []
        private var total: UInt64 = 0

        mutating func hear(_ window: Window) {
            let nanos = window.nanos ?? Self.measured
            if total >= Self.measured, let last = windows.last, window.level <= last.level { return }
            windows.insert((window.level, nanos), at: windows.firstIndex { $0.level < window.level } ?? windows.endIndex)
            total = total.saturatingAdding(nanos)
            while let last = windows.last, total.saturatingSubtracting(last.nanos) >= Self.measured {
                total = total.saturatingSubtracting(last.nanos)
                windows.removeLast()
            }
        }

        var level: Float? { total >= Self.measured ? windows.last?.level : nil }
    }
    /// Of this turn.
    private var loudest = Loudest()
    /// A sound low enough to be a key, after a silence began: only one that lasts as speech does takes the silence back.
    private var resumed = Candidate()
    /// A short word after a pause, and more than a key.
    private static let resuming: Duration = .milliseconds(100)
    /// A sound as loud as this turn, after a silence: the person again, once it lasts longer than a key.
    private var returned = Candidate()
    private var isBack = false
    private var wasSilent = false
    /// A television far away stays under this part of how loud the person speaks, or under the ordinary floor.
    private static let returnPart: Float = 0.5
    private static let returnTolerance: Duration = .milliseconds(40)
    /// How loud the person called, if they did.
    private var callLevel: Float?
    /// By the ordinary floor, and by the one of a quiet room. The second takes only short dips: each key of somebody who
    /// types is above it, and a voice, however low, does not come in pieces that short.
    private var candidate = Candidate()
    private var lowCandidate = Candidate()
    private static let lowPauseTolerance: Duration = .milliseconds(40)
    private var measuredNoiseFloor: Float?
    private var calibrationNanos: UInt64 = 0
    /// The lowest level of this stretch of ``quietestNanos`` and of the one before: speech has gaps, and a fan does not.
    private var quietest = (now: Float.infinity, before: Float.infinity)
    private var quietestHeard: UInt64 = 0
    private static let quietestNanos: UInt64 = 800_000_000
    private var silenceStartedAtNanos: UInt64?
    private var ended = false
    private var lastChunkNanos: UInt64 = 0

    public init(configuration: VoiceEndpointingConfiguration = .default) {
        self.configuration = configuration
    }

    /// Whether qualified speech (at least `minimumSpeechDuration` of
    /// speech-level audio) was observed since the last reset.
    public var sawSpeech: Bool { hasSpeech }

    /// Speech-level audio now (somebody talks, or something plays), a silence after it, or nothing over the floor yet.
    var background: WordsEndpoint.Background {
        guard hasSpeech else { return .lowVoice }
        guard elapsedNanos(since: silenceStartedAtNanos, at: lastChunkNanos) < Self.dipNanos else { return .silence }
        return isBack ? .voiceAgain : .sound
    }

    /// Shorter than this, a fall below the floor is a dip in what plays (between two beats), not silence.
    private static let dipNanos: UInt64 = 200_000_000

    /// Whether the endpoint already fired for this utterance.
    public var isEnded: Bool { ended }

    /// Feeds one chunk; returns the event it triggered, if any. Each event is
    /// reported at most once per utterance (until ``reset()``).
    public mutating func ingest(_ chunk: AudioChunk) -> VoiceActivityEvent? {
        guard !ended else { return nil }
        lastChunkNanos = chunk.hostTimeNanos
        guard hasSpeech else { return ingestBeforeSpeech(chunk) }
        let windows = windows(of: chunk)
        let chunkDuration = windows.reduce(UInt64(0)) { $0.saturatingAdding($1.nanos ?? 0) }
        var windowOffset: UInt64 = 0
        for window in windows {
            updateNoiseFloorAfterSpeech(window)
            loudest.hear(window)
            let windowStartOffset = windowOffset
            windowOffset = windowOffset.saturatingAdding(window.nanos ?? 0)
            noteReturn(window, at: chunk)
            let isSound = window.level > silenceFloor
            let lasts = silenceStartedAtNanos != nil
                && Self.note(window, isSpeech: isSound, in: &resumed, tolerance: configuration.speechPauseTolerance,
                             minimum: Self.resuming, at: chunk) != nil
            if isSound {
                if lasts || window.level > ordinaryNoiseFloor {
                    silenceStartedAtNanos = nil
                    resumed = Candidate()
                }
            } else {
                if silenceStartedAtNanos == nil {
                    let remaining = chunkDuration.saturatingSubtracting(windowStartOffset)
                    silenceStartedAtNanos = chunk.hostTimeNanos.saturatingSubtracting(remaining)
                }
                let remaining = chunkDuration.saturatingSubtracting(windowOffset)
                let windowEnd = chunk.hostTimeNanos.saturatingSubtracting(remaining)
                let elapsed = elapsedNanos(since: silenceStartedAtNanos, at: windowEnd)
                if elapsed >= Self.dipNanos { (wasSilent, isBack) = (true, false) }
                // A sound just now may still be the person going on.
                guard elapsed >= Self.nanos(of: configuration.silenceDuration), resumed.onsetNanos == nil else { continue }
                ended = true
                return .endpointReached(hostTimeNanos: chunk.hostTimeNanos)
            }
        }
        return nil
    }

    private mutating func noteReturn(_ window: Window, at chunk: AudioChunk) {
        guard wasSilent, let spoken = loudest.level else { return }
        let isAsLoud = window.level > max(spoken * Self.returnPart, ordinaryNoiseFloor)
        guard Self.note(window, isSpeech: isAsLoud, in: &returned, tolerance: Self.returnTolerance, minimum: Self.resuming,
                        at: chunk) != nil else { return }
        (wasSilent, isBack, returned) = (false, true, Candidate())
    }

    /// The silence that just ended the utterance was a pause in the middle of it: waits for another one as long.
    mutating func waitForAnotherSilence() {
        ended = false
        silenceStartedAtNanos = nil
        resumed = Candidate()
    }

    /// The turns that follow come from somebody who called this loud.
    mutating func expectVoice(like level: Float?) {
        callLevel = level
    }

    /// Resets the detector for the next utterance.
    public mutating func reset() {
        hasSpeech = false
        dropCandidateSpeech()
        measuredNoiseFloor = nil
        calibrationNanos = 0
        quietest = (.infinity, .infinity)
        quietestHeard = 0
        silenceStartedAtNanos = nil
        loudest = Loudest()
        resumed = Candidate()
        (returned, isBack, wasSilent) = (Candidate(), false, false)
        ended = false
    }

    /// While the turn has not started, the chunk is judged window by window.
    private mutating func ingestBeforeSpeech(_ chunk: AudioChunk) -> VoiceActivityEvent? {
        for window in windows(of: chunk) {
            updateNoiseFloorBeforeSpeech(window)
            let isLoud = window.level > ordinaryNoiseFloor
            let tolerance = configuration.speechPauseTolerance, minimum = configuration.minimumSpeechDuration
            let loud = Self.note(window, isSpeech: isLoud, in: &candidate, tolerance: tolerance, minimum: minimum, at: chunk)
            let low = Self.note(window, isSpeech: window.isSpeechLevel, in: &lowCandidate,
                                tolerance: min(Self.lowPauseTolerance, tolerance), minimum: minimum, at: chunk)
            if let onset = loud ?? low {
                hasSpeech = true
                loudest = loud == nil ? lowCandidate.loudest : candidate.loudest
                dropCandidateSpeech()
                return .userSpeechStarted(hostTimeNanos: onset)
            }
        }
        return nil
    }

    /// When the speech being measured began, once there is enough of it.
    private static func note(_ window: Window, isSpeech: Bool, in candidate: inout Candidate, tolerance: Duration,
                             minimum: Duration, at chunk: AudioChunk) -> UInt64? {
        guard isSpeech else {
            guard candidate.onsetNanos != nil else { return nil }
            // Short dips are part of the stretch; a longer pause discards what was counted.
            candidate.pauseNanos = candidate.pauseNanos.saturatingAdding(window.nanos ?? .max)
            if candidate.pauseNanos > nanos(of: tolerance) { candidate = Candidate() }
            return nil
        }
        let onset = candidate.onsetNanos ?? chunk.hostTimeNanos
        candidate.onsetNanos = onset
        candidate.pauseNanos = 0
        candidate.loudest.hear(window)
        // A window of unknown length cannot be timed. It counts as enough on its own whatever the
        // minimum: failing open keeps the behavior from before the minimum existed instead of
        // stopping every turn from starting.
        if let nanos = window.nanos {
            candidate.speechNanos = candidate.speechNanos.saturatingAdding(nanos)
            guard candidate.speechNanos >= Self.nanos(of: minimum) else { return nil }
        }
        return onset
    }

    private mutating func dropCandidateSpeech() {
        candidate = Candidate()
        lowCandidate = Candidate()
    }

    /// The first 300 ms are calibration, with conservative caps so immediate speech is not learned
    /// as background. Later, only low-level pauses before a turn starts can move the estimate.
    private mutating func updateNoiseFloorBeforeSpeech(_ window: Window) {
        let level = min(window.level, 0.04)
        if let measured = measuredNoiseFloor {
            let calibrating = calibrationNanos < 300_000_000
            guard calibrating || window.level <= max(effectiveNoiseFloor, measured * 1.5) else { return }
            // Down at once: somebody who spoke as the microphone opened was learned as the room, up to their first gap.
            let weight = calibrating || level < measured ? Float(0.25) : Float(0.02)
            measuredNoiseFloor = measured + weight * (level - measured)
        } else {
            measuredNoiseFloor = level
        }
        calibrationNanos = calibrationNanos.saturatingAdding(window.nanos ?? 0)
    }

    /// After speech starts, only background-level windows contribute. The estimate moves slowly
    /// and never rises past the level of the quiet window being observed.
    private mutating func updateNoiseFloorAfterSpeech(_ window: Window) {
        noteQuietest(window)
        guard let measured = measuredNoiseFloor else {
            measuredNoiseFloor = window.level
            return
        }
        // Not by the floor of the room: a low voice is near it, and would be learned as noise up to being silence itself.
        guard window.level <= max(partOfTheVoice ?? effectiveNoiseFloor, measured * 1.5) else { return }
        measuredNoiseFloor = measured + 0.02 * (window.level - measured)
    }

    /// A sound that began meanwhile and has no gaps is the room now, or its silence would never come. Only as far as the
    /// ordinary floor: what is louder than that was always heard as sound.
    private mutating func noteQuietest(_ window: Window) {
        quietest.now = min(quietest.now, window.level)
        quietestHeard = quietestHeard.saturatingAdding(window.nanos ?? 0)
        guard quietestHeard >= Self.quietestNanos else { return }
        let lowest = min(quietest.now, quietest.before == .infinity ? 0 : quietest.before)
        quietest = (.infinity, quietest.now)
        quietestHeard = 0
        let most = max(0, configuration.noiseFloorThreshold - Self.aboveNoise) / 2
        measuredNoiseFloor = max(measuredNoiseFloor ?? 0, min(lowest, most))
    }

    private static let aboveNoise: Float = 0.002

    private var effectiveNoiseFloor: Float {
        guard configuration.adaptiveNoiseFloorEnabled else { return configuration.noiseFloorThreshold }
        guard let measured = measuredNoiseFloor else { return configuration.noiseFloorThreshold }
        return max(min(configuration.noiseFloorThreshold, measured * configuration.quietRoomFactor + Self.aboveNoise),
                   measured * 2 + Self.aboveNoise)
    }

    /// What a turn must pass to start, by a low voice.
    private var startFloor: Float {
        guard let callLevel, configuration.adaptiveNoiseFloorEnabled else { return effectiveNoiseFloor }
        return max(effectiveNoiseFloor, min(ordinaryNoiseFloor, callLevel * configuration.voicePart))
    }

    /// Silence, once somebody spoke.
    private var silenceFloor: Float {
        guard let partOfTheVoice else { return effectiveNoiseFloor }
        return max(partOfTheVoice, (measuredNoiseFloor ?? 0) * 2 + Self.aboveNoise)
    }

    /// ``VoiceEndpointingConfiguration/voicePart`` of how loud this turn is, up to the ordinary floor.
    private var partOfTheVoice: Float? {
        guard configuration.adaptiveNoiseFloorEnabled else { return nil }
        return loudest.level.map { min(ordinaryNoiseFloor, $0 * configuration.voicePart) }
    }

    /// The floor whatever the quiet of the room.
    private var ordinaryNoiseFloor: Float {
        guard configuration.adaptiveNoiseFloorEnabled else { return configuration.noiseFloorThreshold }
        return max(configuration.noiseFloorThreshold, (measuredNoiseFloor ?? 0) * 2 + Self.aboveNoise)
    }

    private func elapsedNanos(since start: UInt64?, at now: UInt64) -> UInt64 {
        guard let start, now >= start else { return 0 }
        return now - start
    }

    /// A stretch of one chunk judged on its own.
    private struct Window {
        /// Audio time it carries; `nil` when the chunk's format cannot say.
        var nanos: UInt64?
        var level: Float
        /// Enough to start a turn.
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
        let floor = startFloor
        let rate = chunk.format.sampleRate
        guard rate.isFinite, rate >= 1 else {
            let level = ChunkRMSLevel.rms(of: samples[...])
            return [Window(nanos: nil, level: level, isSpeechLevel: level > floor)]
        }
        let framesPerWindow = max(1, Int((min(rate, 1e12) * Self.windowSeconds).rounded()))
        let count = (frames + framesPerWindow - 1) / framesPerWindow
        return (0..<count).map { index in
            let first = index * frames / count
            let end = (index + 1) * frames / count
            let level = ChunkRMSLevel.rms(of: samples[(first * channels)..<(end * channels)])
            return Window(
                nanos: Self.nanos(frames: end - first, sampleRate: rate),
                level: level,
                isSpeechLevel: level > floor
            )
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

    func saturatingSubtracting(_ other: UInt64) -> UInt64 {
        self >= other ? self - other : 0
    }
}
