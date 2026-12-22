import VersaillesCore
import VersaillesRuntime

/// What the microphone says of words heard while this Mac had an output open (``VoiceEvidence``). Nil when they may be the
/// loudspeaker's, and when nobody can tell.
public enum VoiceInTheRoom {
    /// Of a request's microphone: the shortcut's, the one the name opens, and the one open while a request runs.
    public static func measure(_ words: Transcript) -> MeasuredVoice? { measure(wordsAt: words.wordTimes) }

    /// The same from `Transcript.wordTimes` alone.
    public static func measure(wordsAt times: [UInt64]?) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: times, from: .request).measured
    }

    /// Of the microphone that waits for the name, in the open window after a request.
    public static func measure(inTheWindow call: WakeActivation) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: call.wordTimes, from: .wake).measured
    }
}
