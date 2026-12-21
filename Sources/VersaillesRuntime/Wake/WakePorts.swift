import Foundation
import VersaillesCore
import VersaillesProviders

/// One microphone buffer for the wake listening, with its RMS level already measured.
public struct WakeAudioFrame: Hashable, Sendable {
    public var chunk: AudioChunk
    /// RMS level, 0...1, as the listening animation uses it.
    public var level: Float

    public init(chunk: AudioChunk, level: Float) {
        self.chunk = chunk
        self.level = level
    }
}

/// The microphone while the app waits for its name. The Mac side implements it on its audio
/// engine, in the cheapest mode it has: no voice processing, the smallest format the recognizer
/// accepts (16 kHz mono), level computed on the audio thread.
public protocol WakeAudioSource: Sendable {
    /// Opens the microphone and returns its buffers. Finishing the stream means the microphone
    /// stopped (for example, the device went away).
    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame>
    /// Closes the microphone. Safe to call when it is not open.
    func stopWakeListening() async
}

/// A short recognizer session started on demand, a few seconds at a time.
public protocol WakeRecognizer: Sendable {
    /// Whether recognition runs on this device. ``WakeListener`` refuses one that does not:
    /// no audio leaves the device before the wake phrase.
    var isOnDevice: Bool { get }
    /// Starts a session for one utterance. `contextualPhrases` are the wake phrases, for a
    /// recognizer that can be biased toward them.
    func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession
}

/// The app side of a call: open the panel in speech mode.
public protocol WakeActivationHandler: Sendable {
    /// Get speech mode ready without showing anything (warm the recognizer, the engine).
    func prepareVoiceMode() async
    /// Undo ``prepareVoiceMode()``: the phrase turned out to be a mention.
    func dismissPreparedVoiceMode() async
    /// Open the app in speech mode. With a request, send it as the first command; without one,
    /// listen for it. The app reports back with ``WakeListener/requestStarted()`` (optional
    /// here: the listener already counts itself busy) and ``WakeListener/requestFinished()``.
    func openVoiceMode(_ activation: WakeActivation) async
    /// The open window started or ended: show or hide the microphone indicator.
    func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async
}

/// Any speech provider used as the wake recognizer. `isOnDevice` must be stated by whoever
/// builds it: only an on-device provider (Apple Speech on the Mac) may be marked so.
public struct SpeechProviderWakeRecognizer: WakeRecognizer {
    public let provider: any SpeechToTextProvider
    public let isOnDevice: Bool

    public init(provider: any SpeechToTextProvider, isOnDevice: Bool) {
        self.provider = provider
        self.isOnDevice = isOnDevice
    }

    public func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession {
        try await provider.makeSession(locale: locale, format: format)
    }
}
