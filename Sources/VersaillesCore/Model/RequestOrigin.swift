import Foundation

/// How the words of a transcript came to the assistant: whether the person called it, or it only overheard.
///
/// Whoever opens the way in says so (the panel's voice for the shortcut, the field for the keyboard); nothing
/// downstream guesses it from the words. It only answers "is this for the assistant?". It grants nothing: every
/// step still goes through the safety gate.
public enum RequestOrigin: String, Hashable, Codable, Sendable, CaseIterable {
    /// Typed into the assistant's own field.
    case typed
    /// Spoken after pressing the shortcut, held or tapped.
    case shortcut
    /// Spoken after calling the assistant by its name.
    case wakePhrase
    /// Heard by a microphone nobody opened for this sentence: one left open after a request. The default, so
    /// that words with no stated origin still go through the side-conversation filter.
    case openMicrophone

    /// The person called the assistant for these words: they are a request, whatever their first word.
    public var isDeliberate: Bool { self != .openMicrophone }
}

/// Whether this Mac was playing sound while an open conversation heard some words.
///
/// The person opened that microphone and asked to be listened to, so in silence the words are theirs. While another
/// process plays, they may be what the loudspeaker said.
public enum ConversationSound: String, Hashable, Codable, Sendable {
    case silence
    case playing
}

/// Who the safety gate may take the words of a request for.
public enum RequestSpeaker: String, Hashable, Codable, Sendable {
    /// The person at this Mac.
    case person
    /// Possibly a video, a call or somebody else in the room.
    case anyone
}
