import VersaillesCore
import VersaillesPlatform

/// Whether somebody is still talking, for the moment the shortcut comes up: many people let go with the last syllable.
///
/// The end of a word is far below the level that starts a turn (``VoiceEndpointingConfiguration/noiseFloorThreshold``),
/// so it is told from the quietest moment heard since the key went down.
struct VoiceAtTheRelease: Sendable {
    /// The longest the microphone goes on after the shortcut came up.
    static let limit: Duration = .milliseconds(250)
    /// A silence this long ends it. Shorter ones are inside words: before the "t" of "YouTube".
    static let pause = 0.1
    /// A microphone later than this has the last words still on the way when the shortcut comes up. The one of the Mac
    /// says 32 ms: there, silence is silence.
    static let late: Duration = .milliseconds(60)
    private static let lowestVoice: Float = 0.006
    /// This loud it counts as somebody talking even over music or noise.
    private static let surelyVoice = VoiceEndpointingConfiguration.default.noiseFloorThreshold
    private static let window = 0.02

    private var quietest = Float.infinity
    private var quiet = pause

    var isTalking: Bool { quiet < Self.pause - 0.001 }

    mutating func hear(_ chunk: AudioChunk) {
        let samples = ChunkRMSLevel.samples(of: chunk), rate = chunk.format.sampleRate * Double(max(1, chunk.format.channelCount))
        guard !samples.isEmpty, rate.isFinite, rate >= 1_000 else { return }
        let count = max(1, Int((Double(samples.count) / rate / Self.window).rounded()))
        for index in 0..<count {
            let part = samples[index * samples.count / count..<(index + 1) * samples.count / count]
            guard !part.isEmpty else { continue }
            let level = ChunkRMSLevel.rms(of: part)
            quietest = min(quietest, level)
            quiet = level > min(max(Self.lowestVoice, quietest * 2.5), Self.surelyVoice) ? 0 : quiet + Double(part.count) / rate
        }
    }
}

extension AudioChunk {
    /// Without what came after `moment`; nil when nothing is left.
    func until(_ moment: UInt64) -> AudioChunk? {
        MicrophoneTail.Heard(chunk: self, level: 0, microphone: .request).until(moment)?.chunk
    }
}
