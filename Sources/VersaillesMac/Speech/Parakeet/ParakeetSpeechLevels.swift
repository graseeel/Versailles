import Foundation

/// How loud each 50 ms of an utterance is, and what counts as silence in that recording.
///
/// Silence is relative to the recording itself: a quiet voice in a quiet room is speech, and a fan behind a normal
/// voice is not. The background is the 10th percentile of the levels so far and the voice is the loudest level held
/// for 100 ms; the threshold sits a quarter of the way (in decibels) from the first to the second. When the two are
/// less than 12 dB apart (nobody spoke yet, or music plays), no such line can be drawn and the fixed level applies.
/// Checked 21/12/2026 on 24 `say` utterances (pt-BR and en-US) at two volumes, with a fan and with music.
struct ParakeetSpeechLevels: Sendable {
    static let windowSamples = 800
    /// Background to voice, as a ratio, below which the fixed level applies (12 dB).
    static let minimumContrast: Float = 4
    /// A voice quieter than this is the room moving, not somebody talking.
    static let minimumVoice: Float = 0.004
    static let minimumThreshold: Float = 0.0025
    /// Digital silence (a microphone still opening, a noise gate) says nothing about the room.
    private static let digitalSilence: Float = 0.00001

    private let fixedLevel: Float
    private var levels: [Float] = []
    private var pendingEnergy: Float = 0
    private var pendingCount = 0
    /// Loudest level held for two windows in a row: a click does not set it.
    private var voice: Float = 0

    init(fixedLevel: Float) {
        self.fixedLevel = fixedLevel
    }

    mutating func append(_ samples: [Float]) {
        for sample in samples {
            pendingEnergy += sample * sample
            pendingCount += 1
            guard pendingCount == Self.windowSamples else { continue }
            let level = (pendingEnergy / Float(Self.windowSamples)).squareRoot()
            if let last = levels.last { voice = max(voice, min(last, level)) }
            levels.append(level)
            pendingEnergy = 0
            pendingCount = 0
        }
    }

    mutating func removeAll() {
        self = ParakeetSpeechLevels(fixedLevel: fixedLevel)
    }

    /// The level from which a window is speech, with what was heard so far.
    var threshold: Float { ownThreshold ?? fixedLevel }

    /// The voice stands out from what is behind it, so its silences can be heard. With music it does not.
    var tellVoiceFromBackground: Bool { ownThreshold != nil }

    private var ownThreshold: Float? {
        let heard = levels.filter { $0 > Self.digitalSilence }.sorted()
        guard heard.count >= 4 else { return nil }
        let background = heard[heard.count / 10]
        guard voice >= Self.minimumVoice, voice >= background * Self.minimumContrast else { return nil }
        return max(Self.minimumThreshold, background * (voice / background).squareRoot().squareRoot())
    }

    /// Whether 100 ms in a row after `sample` reach `threshold`.
    func hasSpeech(after sample: Int, threshold: Float) -> Bool {
        let first = (sample + Self.windowSamples - 1) / Self.windowSamples
        guard first < levels.count else { return false }
        return zip(levels[first...], levels[first...].dropFirst()).contains { min($0, $1) >= threshold }
    }

    /// Whether the last `samples` are all below `threshold`.
    func isSilent(last samples: Int, threshold: Float) -> Bool {
        let count = max(1, samples / Self.windowSamples)
        return levels.count >= count && levels.suffix(count).allSatisfy { $0 < threshold }
    }
}
