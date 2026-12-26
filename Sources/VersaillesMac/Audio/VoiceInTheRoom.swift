import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Who said words heard while this Mac had an output open: what the sound shows (``VoiceEvidence``) and, when that is not
/// enough, whether this Mac was playing those very words (``PlayedWords``). Nil when nobody can tell.
public enum VoiceInTheRoom {
    // The recognizer of what this Mac played is the one of the microphone: a video in another language becomes the same
    // wrong words only when the same one hears both.
    private static let chosen = MacLockedState<[MusicFilter.Microphone: PlayedSpeech]>([:])
    #if canImport(Speech)
    /// The microphone that waits for the name, and is open after a request, has Apple's whatever the person chose.
    private static let window = PlayedSpeech.apple { WakeSettings.load().phrases }
    private static let dictated = PlayedSpeech.apple { PersonalWords.load().words }
    #endif

    /// The recognizer of a microphone. On a Mac only a request's may change.
    static func compareWords(with speech: any SpeechToTextProvider, from microphone: MusicFilter.Microphone = .request) {
        let player = player(of: speech)
        chosen.withValue { $0[microphone] = player }
        #if canImport(Speech)
        if !(speech is AppleSpeechProvider) { dictated?.keepReady(false) }
        #endif
    }

    private static func player(of speech: any SpeechToTextProvider) -> PlayedSpeech? {
        #if canImport(Speech)
        if speech is AppleSpeechProvider { return dictated }
        #endif
        return (speech as? any PlayedSpeechReading).map(PlayedSpeech.parakeet)
    }

    static func player(for microphone: MusicFilter.Microphone) -> PlayedSpeech? {
        #if canImport(Speech)
        if microphone == .wake { return window }
        #endif
        return chosen.read { $0[microphone] }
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
