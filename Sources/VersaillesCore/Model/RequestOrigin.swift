import Foundation

/// How the words of a transcript came to the assistant: whether the person called it, or it only overheard.
///
/// Whoever opens the way in says so (the panel's voice for the shortcut, the field for the keyboard); nothing
/// downstream guesses it from the words. It grants nothing: every step still goes through the safety gate, which
/// asks more when the words may have come from a loudspeaker (`speaker(soundPlaying:)`).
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

    /// Who may have said the words. A key was pressed for `typed` and `shortcut`. A name can also be said by a video,
    /// so it counts only when this Mac plays nothing. Speech in an open microphone could be anybody's.
    ///
    /// `soundPlaying`: whether another process of this Mac was playing sound when the words arrived, calls and games
    /// included; nil when nobody could tell, which is read as playing.
    public func speaker(soundPlaying: Bool?) -> RequestSpeaker {
        switch self {
        case .typed, .shortcut: .person
        case .wakePhrase: soundPlaying == false ? .caller : .loudspeaker
        case .openMicrophone: soundPlaying == true ? .loudspeaker : .anyone
        }
    }
}

/// Whether this Mac was playing sound while an open conversation heard some words.
///
/// The person opened that microphone and asked to be listened to, so in silence the words are theirs. While another
/// process plays, they may be what the loudspeaker said.
public enum ConversationSound: String, Hashable, Codable, Sendable {
    case silence
    case playing
}

/// What the microphone itself measured of words heard while another process of this Mac had its output open. It does not
/// say who the person is, nor that nobody else spoke.
public enum MeasuredVoice: String, Hashable, Sendable {
    /// Somebody near this Mac said all of them, over what it was playing.
    case room
    /// The output was open and played nothing that could be heard, from a little before them to their end; an alert too short to
    /// say them does not count.
    case silence
    /// The words are the ones this Mac was playing at that moment: nobody asked for anything.
    case loudspeaker
    /// Nobody can tell: none of them was played, but they are too few to compare, or came and went as what was playing did.
    case partly
    /// Up to half of them are the ones this Mac was playing: somebody may have spoken together with it.
    case mixed

    /// Whether they are proven not to come out of the loudspeaker, and so are read as words said in silence.
    public var isSomebodyNear: Bool { self == .room || self == .silence }
    /// Whether it proves neither somebody near nor the loudspeaker: what they ask for may still tell (`TargetHere`).
    public var isInDoubt: Bool { self == .partly || self == .mixed }
}

/// Words with no name, said right after something was done, asked or answered: the model is told what that was, whatever they say.
public enum GoingOn: String, Hashable, Sendable {
    /// They are for the assistant.
    case surely
    /// Nothing in them says whom they are for. Only the model decides, and it may answer that they are not for it.
    case perhaps
}

/// Who the safety gate may take the words of a request for.
public enum RequestSpeaker: String, Hashable, Codable, Sendable {
    /// The person at this Mac.
    case person
    /// Whoever said the name with this Mac silent: the person, or a voice in the room. What that asks about is
    /// `ConfirmationCategoryPolicy.asksWhenCalledInSilence`.
    case caller
    /// Somebody near a microphone that was left open: the person, or somebody else in the room.
    case anyone
    /// The same, when nobody can tell whether this Mac was playing, or whether the words were for the assistant at all. It asks all that
    /// `anyone` does, whatever the person chose in Ajustes.
    case overheard
    /// Possibly what this Mac was playing: a video, a call, a voice message, and any words over it that nobody proved a person said
    /// (`MeasuredVoice.isInDoubt`), whatever they ask for. It asks all that `anyone` does, and before
    /// pressing any button not known to be harmless.
    case loudspeaker

    /// Who counts for a request two voices made, one asking and the other saying which: the less trusted of them, so that
    /// asking in two goes is never easier than asking at once.
    public func lessTrusted(_ other: RequestSpeaker) -> RequestSpeaker { doubt >= other.doubt ? self : other }

    private var doubt: Int {
        switch self {
        case .person: 0
        case .caller: 1
        case .anyone: 2
        case .overheard: 3
        case .loudspeaker: 4
        }
    }
}
