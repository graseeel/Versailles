import VersaillesCore

/// Whether the words of a request, heard while this Mac plays, were said by somebody in the room (``VoiceEvidence``).
public enum VoiceInTheRoom {
    /// False when they may be the loudspeaker's, and when nobody can tell.
    public static func said(_ words: Transcript) -> Bool {
        MusicFilter.shared.voiceOrigin(ofWordsAt: words.wordTimes) == .room
    }
}
