import Foundation
import VersaillesCore

/// Where the person pauses while they speak, told by the level of the microphone alone: it is the same with every recognizer,
/// and says nothing about what the pause is for.
///
/// Voice and silence are told apart in the audio itself: the line between them is part of the way, in decibels, from the room to
/// the voice. When the two are too close (a fan or music about as loud as the person) there is no line, and it stays quiet
/// instead of guessing. It is not the end of a request, which ``VoiceEndpointingDetector`` decides: whoever thinks in the middle of a
/// sentence pauses too.
///
/// One value per listening: it goes on learning the room from one sentence to the next.
///
/// All times are audio time, counted in windows of 20 ms: neither the size of the chunks nor the load of the machine changes them.
struct SpeechPauseDetector: Sendable {
    /// `resumed` is also said when the pause can no longer be told from the sound around.
    enum Change: Sendable { case paused, resumed }

    private static let window = 0.02
    /// 0.2 s. Shorter silences are inside words: before the "t" of "YouTube", in a long "s".
    private static let pause = 10
    /// 0.1 s. Shorter sounds are keys and clicks.
    private static let speech = 5
    /// Room to voice, as a ratio, below which there is no line (16 dB).
    private static let contrast: Float = 6.3
    /// How far the line is from the room. In a pause it takes more: a breath and the beat of a song are above the first one.
    private static let line: Float = 0.25, lineInAPause: Float = 0.4
    private static let lowestLine: Float = 0.0025
    /// Below this the microphone is still opening, or a filter closed it.
    private static let digitalSilence: Float = 0.00001
    /// The last 10 s: enough to know the room, and a long dictation costs no more than a short one.
    private static let remembered = 500

    private(set) var isPaused = false
    private var hasSpoken = false
    private var hasLine = false
    private var sound = 0, silence = 0
    private var levels: [Float] = []
    /// The loudest level held for two windows: a click does not set it. Whoever has spoken may be silent longer than the memory.
    private var voice: Float = 0
    /// The samples of a window that is not over.
    private var rest: [Double] = []
    private var format: AudioFormat?

    /// Notes one more chunk. What changed in it, in order: a long one may hold a few words between two pauses.
    mutating func hear(_ chunk: AudioChunk) -> [Change] {
        windows(endingIn: chunk).compactMap { hear($0) }
    }

    private mutating func hear(_ level: Float) -> Change? {
        learn(level)
        let wasPaused = isPaused
        if let lines = lines() {
            // Whoever was speaking as the microphone opened is only told from the room now.
            for level in hasLine ? [level] : levels { judge(level, by: lines) }
            // Before the line there may have been a chair and then silence: no pause of whoever is speaking now.
            if !hasLine, sound > 0 { isPaused = false }
            hasLine = true
        } else {
            (isPaused, hasSpoken, hasLine, sound, silence) = (false, false, false, 0, 0)
        }
        return isPaused == wasPaused ? nil : isPaused ? .paused : .resumed
    }

    private mutating func judge(_ level: Float, by lines: Lines) {
        if level >= (isPaused ? lines.inAPause : lines.speaking) {
            (sound, silence) = (sound + 1, 0)
            if sound >= Self.speech { (hasSpoken, isPaused) = (true, false) }
        } else {
            (sound, silence) = (0, silence + 1)
            if hasSpoken, silence >= Self.pause { isPaused = true }
        }
    }

    private mutating func learn(_ level: Float) {
        guard !levels.isEmpty || level > Self.digitalSilence else { return }
        levels.append(level)
        if levels.count > Self.remembered { levels.removeFirst() }
    }

    /// Where sound begins.
    private struct Lines { var speaking: Float, inAPause: Float }

    /// Nil when voice and room cannot be told apart.
    private mutating func lines() -> Lines? {
        guard !levels.isEmpty else { return nil }
        let room = max(levels.sorted()[levels.count / 10], Self.digitalSilence)
        let loudest = zip(levels, levels.dropFirst()).map { min($0, $1) }.max() ?? 0
        if loudest >= room * Self.contrast { voice = loudest } else if !hasSpoken { voice = 0 }
        guard voice >= room * Self.contrast else { return nil }
        func line(_ part: Float) -> Float { max(Self.lowestLine, room * pow(voice / room, part)) }
        return Lines(speaking: line(Self.line), inAPause: line(Self.lineInAPause))
    }

    /// The levels of the windows that end in `chunk`.
    private mutating func windows(endingIn chunk: AudioChunk) -> [Float] {
        if chunk.format != format { (format, rest) = (chunk.format, []) }
        let rate = chunk.format.sampleRate * Double(chunk.format.channelCount)
        guard chunk.format.channelCount > 0, (1_000...1_000_000).contains(rate) else { return [] }
        let samples = rest + ChunkRMSLevel.samples(of: chunk), size = Int(rate * Self.window)
        let ends = stride(from: size, through: samples.count, by: size)
        rest = Array(samples[(samples.count / size * size)...])
        return ends.map { ChunkRMSLevel.rms(of: samples[($0 - size)..<$0]) }
    }
}
