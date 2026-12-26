import Foundation
import VersaillesCore

/// Settings of the cheap voice gate that runs while the app waits for its name.
public struct WakeVoiceGateConfiguration: Hashable, Sendable {
    /// RMS (0...1) that starts voice in an ordinary room. A quieter one, or a voice known to arrive lower, starts it below.
    public var minimumOnsetLevel: Float
    /// In a room quieter than `minimumOnsetLevel / quietRoomFactor`, voice starts at `quietRoomFactor ×` its noise: a
    /// microphone with little gain, or somebody who speaks low, never reaches a fixed level. Lower than 4 the talk of
    /// another room is checked much more often where the noise is ordinary (0.003 to 0.007).
    public var quietRoomFactor: Float
    /// Nothing below this starts voice.
    public var lowestOnsetLevel: Float
    /// Voice starts at most at this part of ``WakeVoiceGate/knownVoiceLevel``.
    public var knownVoiceFactor: Float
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
    /// The floor is the lowest level of the last one to two of these.
    public var floorWindow: Duration
    /// Over a sound that does not stop, somebody starts to speak at `riseFactor ×` its recent level.
    public var riseFactor: Float
    /// Below hold for this long and then speech again: a new sentence, though the voice did not end.
    public var shortPause: Duration
    /// As quiet as the room for this long: a pause, which may turn out to be the end. Counted from the first buffer with no voice at
    /// all, so with 85 ms in each the person has been silent for 170 to 255 ms.
    public var settle: Duration

    public init(
        minimumOnsetLevel: Float = 0.012,
        quietRoomFactor: Float = 4,
        lowestOnsetLevel: Float = 0.003,
        knownVoiceFactor: Float = 0.4,
        onsetFactor: Float = 2,
        holdFactor: Float = 1.6,
        minimumVoiceDuration: Duration = .milliseconds(120),
        hangover: Duration = .milliseconds(500),
        maximumNoiseFloor: Float = 0.03,
        initialNoiseFloor: Float = 0.004,
        floorWindow: Duration = .milliseconds(800),
        riseFactor: Float = 1.8,
        shortPause: Duration = .milliseconds(250),
        settle: Duration = .milliseconds(160)
    ) {
        self.minimumOnsetLevel = minimumOnsetLevel
        self.quietRoomFactor = quietRoomFactor
        self.lowestOnsetLevel = lowestOnsetLevel
        self.knownVoiceFactor = knownVoiceFactor
        self.onsetFactor = onsetFactor
        self.holdFactor = holdFactor
        self.minimumVoiceDuration = minimumVoiceDuration
        self.hangover = hangover
        self.maximumNoiseFloor = maximumNoiseFloor
        self.initialNoiseFloor = initialNoiseFloor
        self.floorWindow = floorWindow
        self.riseFactor = riseFactor
        self.shortPause = shortPause
        self.settle = settle
    }
}

/// What the gate saw change.
public enum WakeGateEvent: Hashable, Sendable {
    case voiceStarted
    case voiceEnded
    /// The sound goes on, and somebody started to speak over it, or again after a short pause.
    case voiceRose(WakeRise)
    /// The person is silent, and the voice did not end yet (``WakeVoiceGateConfiguration/settle``). ``voiceEnded`` follows, or one
    /// of the other two.
    case voicePaused
    /// A sound after ``voicePaused``, also one too low to count as voice.
    case voiceWentOn
}

/// The start of new speech inside a sound that goes on.
public struct WakeRise: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Well above the recent average. Music does it too, at every strong beat.
        case louder
        /// After a pause too short to end the voice.
        case afterPause
        /// Louder than anything of the last seconds: somebody nearer than the sound around.
        case loudest
    }
    public var kind: Kind
    /// When it began.
    public var since: ContinuousClock.Instant

    public init(kind: Kind, since: ContinuousClock.Instant) {
        self.kind = kind
        self.since = since
    }
}

/// The levels the gate decides by, for the log.
public struct WakeGateLevels: Hashable, Sendable {
    public var floor: Float
    /// Voice starts here.
    public var onset: Float
    /// Voice goes on above this.
    public var hold: Float
}

/// Energy-based voice detection: the only thing that runs on every audio buffer while the app
/// waits for its name. A few comparisons and one multiply-add per buffer; no allocation, no
/// timer. The recognizer starts only when this says someone is talking.
///
/// The noise floor is the lowest level of the last moments, during voice too: speech has gaps between its syllables, and
/// a fan does not. So the end of speech is heard in a noisy room, and a long sentence is not taken for noise.
public struct WakeVoiceGate: Sendable {
    public let configuration: WakeVoiceGateConfiguration
    public private(set) var noiseFloor: Float
    public private(set) var isVoiceActive = false
    /// How loud this person's voice arrives at this microphone, when requests with the shortcut told. Nil until one did.
    public var knownVoiceLevel: Float?
    private var aboveOnsetSince: ContinuousClock.Instant?
    private var belowHoldSince: ContinuousClock.Instant?
    /// When the last voice began: the start of the first buffer above onset, before it was told.
    public private(set) var voiceBegan: ContinuousClock.Instant?

    // The lowest level in two windows, this one and the one before: a running minimum without keeping the levels.
    private var windowSince: ContinuousClock.Instant?
    private var lowest = Float.infinity
    private var lowestBefore = Float.infinity

    /// The average of about the last second.
    private var recentLevel: Float = 0
    private var lastHeard: ContinuousClock.Instant?
    private var rising: WakeRise?
    private var calmerSince: ContinuousClock.Instant?
    /// The level came back to the recent average since the last start, so another one can be told.
    private var mayRise = false
    private var paused = false
    // The highest level of the last four to eight seconds, kept as the lowest is.
    private var peakSince: ContinuousClock.Instant?
    private var peak: Float = 0
    private var peakBefore: Float = 0
    /// When the last voice fell silent, before the hangover.
    public private(set) var quietSince: ContinuousClock.Instant?
    /// Since when the room is all there is to hear, and the highest level since then.
    private var settling: (since: ContinuousClock.Instant, peak: Float)?
    /// When the pause that was told began; nil when there is none.
    public private(set) var pausedSince: ContinuousClock.Instant?
    /// What was said ran at a pause, and until then a sound is still the same sentence, however short: "não" may be all of it. No
    /// ``reset()`` forgets this.
    var goesOnUntil: ContinuousClock.Instant?

    public init(configuration: WakeVoiceGateConfiguration = WakeVoiceGateConfiguration()) {
        self.configuration = configuration
        self.noiseFloor = min(configuration.maximumNoiseFloor, configuration.initialNoiseFloor)
    }

    /// The onset level that does not come from ``WakeVoiceGateConfiguration/onsetFactor``.
    private var leastOnset: Float {
        let known = knownVoiceLevel.map { $0 * configuration.knownVoiceFactor } ?? .infinity
        let least = min(configuration.minimumOnsetLevel, noiseFloor * configuration.quietRoomFactor, known)
        return max(configuration.lowestOnsetLevel, least)
    }

    public var onsetLevel: Float { max(leastOnset, noiseFloor * configuration.onsetFactor) }

    public var holdLevel: Float {
        max(leastOnset * configuration.holdFactor / configuration.onsetFactor,
            noiseFloor * configuration.holdFactor)
    }

    /// Below this nobody speaks, not even low: a "não" under ``holdLevel`` is still heard here.
    private var roomLevel: Float { max(noiseFloor * configuration.holdFactor, configuration.lowestOnsetLevel / 2) }

    public var levels: WakeGateLevels { WakeGateLevels(floor: noiseFloor, onset: onsetLevel, hold: holdLevel) }

    /// Feeds one buffer's RMS level heard at `now`; returns a change, if any.
    public mutating func process(level rawLevel: Float, at now: ContinuousClock.Instant) -> WakeGateEvent? {
        let level = rawLevel.isFinite ? min(1, max(0, rawLevel)) : 0
        learnFloor(from: level, at: now)
        // A buffer is handed over when it ends: its sound began when the one before it did.
        let began = lastHeard ?? now
        let rise = rise(level, at: now)
        if isVoiceActive {
            let pause = pause(level, from: began, at: now)
            if level >= holdLevel {
                belowHoldSince = nil
                return rise.map(WakeGateEvent.voiceRose) ?? pause
            }
            let since = belowHoldSince ?? now
            belowHoldSince = since
            if now - since >= configuration.shortPause { paused = true }
            if now - since >= configuration.hangover {
                isVoiceActive = false
                quietSince = since
                belowHoldSince = nil
                aboveOnsetSince = nil
                forgetPause()
                return .voiceEnded
            }
            return pause
        }

        let goesOn = goesOnUntil.map { (aboveOnsetSince ?? began) < $0 } == true
        guard level >= (goesOn ? roomLevel : onsetLevel) else {
            aboveOnsetSince = nil
            return nil
        }
        let since = aboveOnsetSince ?? began
        aboveOnsetSince = since
        guard goesOn || now - since >= configuration.minimumVoiceDuration else { return nil }
        isVoiceActive = true
        voiceBegan = since
        aboveOnsetSince = nil
        // This start is told already.
        forgetRise()
        recentLevel = max(recentLevel, level)
        learnPeak(from: level, at: now)
        return .voiceStarted
    }

    /// A pause that begins to count, or that a sound ended.
    private mutating func pause(_ level: Float, from began: ContinuousClock.Instant, at now: ContinuousClock.Instant) -> WakeGateEvent? {
        guard level < roomLevel else {
            defer { forgetPause() }
            return pausedSince == nil ? nil : .voiceWentOn
        }
        // The first buffer still had the end of a word, as the floor it went down to now shows.
        let quiet: (since: ContinuousClock.Instant, peak: Float) = if let settling, settling.peak < roomLevel {
            (settling.since, max(settling.peak, level))
        } else {
            (began, level)
        }
        settling = quiet
        guard pausedSince == nil, configuration.settle < configuration.hangover, now - quiet.since >= configuration.settle else { return nil }
        pausedSince = quiet.since
        return .voicePaused
    }

    private mutating func forgetPause() {
        settling = nil
        pausedSince = nil
    }

    /// Forgets voice in progress (after the microphone was stopped), keeping the learned floor.
    public mutating func reset() {
        forgetPause()
        isVoiceActive = false
        aboveOnsetSince = nil
        belowHoldSince = nil
        windowSince = nil
        lowest = .infinity
        lowestBefore = .infinity
        lastHeard = nil
        quietSince = nil
        peakSince = nil
        peak = 0
        peakBefore = 0
        forgetRise()
    }

    private mutating func forgetRise() {
        rising = nil
        calmerSince = nil
        mayRise = false
        paused = false
    }

    private mutating func learnFloor(from level: Float, at now: ContinuousClock.Instant) {
        // Not a room: a microphone that is still opening gives zeros.
        guard level > 0.0001 else { return }
        lowest = min(lowest, level)
        guard let since = windowSince else {
            windowSince = now
            return
        }
        if now - since >= configuration.floorWindow {
            lowestBefore = lowest
            lowest = level
            windowSince = now
        }
        // The floor known so far stands until one whole window was heard.
        guard lowestBefore.isFinite else { return }
        noiseFloor = min(configuration.maximumNoiseFloor, max(0.0005, min(lowest, lowestBefore)))
    }

    /// Somebody who starts to speak now over a sound that goes on: louder than all of the last seconds, or well above the
    /// recent level after the level had been back to it, or above onset after a short pause; for as long as voice takes to
    /// count.
    private mutating func rise(_ level: Float, at now: ContinuousClock.Instant) -> WakeRise? {
        guard let last = lastHeard else {
            lastHeard = now
            recentLevel = level
            return nil
        }
        lastHeard = now
        let isLoudest = level >= max(peak, peakBefore) * 1.25
        if level >= onsetLevel, paused || isLoudest || (mayRise && level >= recentLevel * configuration.riseFactor) {
            // The average waits meanwhile, or the voice would raise its own bar.
            var current = rising ?? WakeRise(kind: paused ? .afterPause : .loudest, since: last)
            if current.kind == .loudest, !isLoudest { current.kind = .louder }
            rising = current
            guard now - current.since >= configuration.minimumVoiceDuration else { return nil }
            forgetRise()
            learnPeak(from: level, at: now)
            return current
        }
        rising = nil
        if level <= recentLevel {
            let since = calmerSince ?? now
            calmerSince = since
            if now - since >= .milliseconds(80) { mayRise = true }
        } else {
            calmerSince = nil
        }
        recentLevel += min(1, Float((now - last) / .milliseconds(1)) / 1_000) * (level - recentLevel)
        learnPeak(from: level, at: now)
        return nil
    }

    private mutating func learnPeak(from level: Float, at now: ContinuousClock.Instant) {
        peak = max(peak, level)
        guard let since = peakSince else {
            peakSince = now
            return
        }
        if now - since >= .seconds(4) {
            peakBefore = peak
            peak = level
            peakSince = now
        }
    }
}

/// The last moments of microphone audio, kept so the recognizer hears the start of the name:
/// the gate needs ``WakeVoiceGateConfiguration/minimumVoiceDuration`` (and the recognizer a
/// moment to start) after the first syllable.
///
/// Bounded by duration: at 16 kHz mono 16-bit, one second is 32 KB. In memory only.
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
    var all: [AudioChunk] { chunks }

    public mutating func append(_ chunk: AudioChunk) {
        let seconds = Self.seconds(of: chunk)
        guard seconds > 0 else { return }
        chunks.append(chunk)
        bufferedSeconds += seconds
        let limit = capacity / .seconds(1)
        while chunks.count > 1, bufferedSeconds - Self.seconds(of: chunks[0]) >= limit {
            bufferedSeconds -= Self.seconds(of: chunks.removeFirst())
        }
    }

    /// The last `duration` of audio, oldest first, without taking it out.
    public func last(_ duration: Duration) -> [AudioChunk] {
        var seconds = duration / .seconds(1), start = chunks.count
        while start > 0, seconds > 0 {
            start -= 1
            seconds -= Self.seconds(of: chunks[start])
        }
        return Array(chunks[start...])
    }

    /// What was heard from `moment` on. A buffer counts by its middle: the clock rounds where one ends and the next begins.
    func since(_ moment: UInt64) -> [AudioChunk] {
        chunks.filter { $0.hostTimeNanos > moment + UInt64(Self.seconds(of: $0) * 5e8) }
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
