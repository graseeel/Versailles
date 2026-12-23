import Foundation

/// What the microphone of the wake listening hears now, for the screen. Said only while somebody looks: with the open
/// window, or with the test of Ajustes. At rest nothing is said. The words are for the screen alone, never for the log.
public enum WakeHearing: Hashable, Sendable {
    case quiet
    /// Somebody speaks, with no words yet: how loud, 0...1, as `WakeAudioFrame.level`.
    case voice(level: Float)
    /// The words so far.
    case words(String)
    /// The words were heard and nothing comes of them. Empty with ``WakeSetAsideReason/noWords``.
    case setAside(String, WakeSetAsideReason)
}

/// Why words heard were left alone.
public enum WakeSetAsideReason: String, CaseIterable, Hashable, Sendable {
    /// Talk, not a request.
    case notARequest
    /// This Mac plays sound, and the name was not said.
    case soundPlaying
    /// In the test: words, and none of them the name.
    case nameNotRecognized
    /// A voice, and the recognizer wrote nothing.
    case noWords
}

/// Why the speech model did not download.
public enum WakeDownloadProblem: String, CaseIterable, Hashable, Sendable {
    case offline
    case noSpace
    case failed
}
