import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Who said words heard while this Mac had an output open: what the sound shows (``VoiceEvidence``) and, when that is not
/// enough, whether this Mac was playing those very words (``PlayedWords``). Nil when nobody can tell.
public enum VoiceInTheRoom {
    private static let player = MacLockedState<PlayedSpeech?>(nil)

    /// The recognizer the person chose. Only one that answers in time compares words: Apple's takes from 0.17 s to 0.42 s
    /// for a request of 3 s, and the person is waiting.
    static func compareWords(with speech: any SpeechToTextProvider) {
        let chosen = (speech as? ParakeetSpeechToTextProvider).map(PlayedSpeech.parakeet)
        player.withValue { $0 = chosen }
    }

    /// Of a request's microphone: the shortcut's, the one the name opens, and the one open while a request runs.
    public static func measure(_ words: Transcript) async -> MeasuredVoice? { await measure(words.text, at: words.wordTimes) }

    public static func measure(_ words: String, at times: [UInt64]?) async -> MeasuredVoice? {
        await MusicFilter.shared.whoSaid(words, at: times, from: .request, comparingWith: player.read { $0 })
    }

    /// The same by the sound alone, at once.
    public static func measureBySound(_ words: Transcript) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: words.wordTimes, from: .request).measured
    }

    /// Of the microphone that waits for the name, in the open window after a request.
    public static func measure(inTheWindow call: WakeActivation) async -> MeasuredVoice? {
        await MusicFilter.shared.whoSaid([call.phrase, call.request].compactMap { $0 }.joined(separator: " "), at: call.wordTimes,
                                         from: .wake, comparingWith: player.read { $0 })
    }

    /// The same by the sound alone, at once.
    public static func measureBySound(inTheWindow call: WakeActivation) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: call.wordTimes, from: .wake).measured
    }
}
