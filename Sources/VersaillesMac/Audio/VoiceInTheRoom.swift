import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Who said words heard while this Mac had an output open: what the sound shows (``VoiceEvidence``) and, when that is not
/// enough, whether this Mac was playing those very words (``PlayedWords``). Nil when nobody can tell.
public enum VoiceInTheRoom {
    // The recognizer of what this Mac played is the one of the microphone: a video in another language becomes the same
    // wrong words only when the same one hears both.
    /// The microphone that waits for the name, and is open after a request, has Apple's whatever the person chose.
    private static let window = PlayedSpeech.apple { WakeSettings.load().phrases }
    private static let dictated = PlayedSpeech.apple { PersonalWords.load().words }
    private static let chosen = MacLockedState<PlayedSpeech?>(nil)

    /// The recognizer of a request's microphone.
    static func compareWords(with speech: any SpeechToTextProvider) {
        let player = switch speech {
        case let parakeet as ParakeetSpeechToTextProvider: PlayedSpeech.parakeet(parakeet)
        case is AppleSpeechProvider: dictated
        default: PlayedSpeech?.none
        }
        chosen.withValue { $0 = player }
        if !(speech is AppleSpeechProvider) { dictated?.keepReady(false) }
    }

    static func player(for microphone: MusicFilter.Microphone) -> PlayedSpeech? {
        switch microphone {
        case .request: chosen.read { $0 }
        case .wake: window
        }
    }

    /// The agent test mode with a recording: what this Mac plays counts for its words as for those of a microphone.
    public static func hearsARecording(_ isOn: Bool) { MusicFilter.shared.hearsARecording(isOn) }

    /// Of a request's microphone: the shortcut's, the one the name opens, and the one open while a request runs.
    public static func measure(_ words: Transcript) async -> MeasuredVoice? { await measure(words.text, at: words.wordTimes) }

    public static func measure(_ words: String, at times: [UInt64]?) async -> MeasuredVoice? {
        await MusicFilter.shared.whoSaid(words, at: times, from: .request, comparingWith: player(for: .request))
    }

    /// The same by the sound alone, at once.
    public static func measureBySound(_ words: Transcript) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: words.wordTimes, from: .request).measured
    }

    /// Of the microphone that waits for the name, in the open window after a request.
    public static func measure(inTheWindow call: WakeActivation) async -> MeasuredVoice? {
        await MusicFilter.shared.whoSaid([call.phrase, call.request].compactMap { $0 }.joined(separator: " "), at: call.wordTimes,
                                         from: .wake, comparingWith: player(for: .wake))
    }

    /// The same by the sound alone, at once.
    public static func measureBySound(inTheWindow call: WakeActivation) -> MeasuredVoice? {
        MusicFilter.shared.voiceOrigin(ofWordsAt: call.wordTimes, from: .wake).measured
    }
}
