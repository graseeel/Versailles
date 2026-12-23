import Foundation
import VersaillesCore
import VersaillesProviders

/// One microphone buffer for the wake listening, with its RMS level already measured.
public struct WakeAudioFrame: Hashable, Sendable {
    public var chunk: AudioChunk
    /// RMS level, 0...1, as the listening animation uses it.
    public var level: Float
    /// How long ago it was heard. Not zero for what was said before this microphone opened, heard by the one before it.
    public var age: Duration

    public init(chunk: AudioChunk, level: Float, age: Duration = .zero) {
        self.chunk = chunk
        self.level = level
        self.age = age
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
    /// The request's own microphone is about to open and ``stopWakeListening()`` follows once it did: hand over no
    /// more audio, and do not reopen the device if its configuration changes meanwhile. Returns at once.
    /// ``startWakeListening()`` instead of the stop takes it back.
    func yieldWakeMicrophone()
}

public extension WakeAudioSource {
    func yieldWakeMicrophone() {}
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
    /// The phrase was heard and the person still speaks: show it, with the request so far (`call.request`), and nothing
    /// else. Called again as the words grow. ``openVoiceMode(_:)`` or ``dismissPreparedVoiceMode()`` follows.
    func prepareVoiceMode(_ call: WakeActivation) async
    /// Undo ``prepareVoiceMode(_:)``: the phrase turned out to be a mention.
    func dismissPreparedVoiceMode() async
    /// How loud the microphone is, 0...1, only between ``prepareVoiceMode(_:)`` and what follows it. Must return at once.
    func voiceLevelChanged(_ level: Float)
    /// Open the app in speech mode. With a request, send it as the first command; without one,
    /// listen for it. The app reports back with ``WakeListener/requestStarted()`` (optional
    /// here: the listener already counts itself busy) and ``WakeListener/requestFinished()``.
    func openVoiceMode(_ activation: WakeActivation) async
    /// The utterance opens with the name and reads as a mention, with its sound: a request only if somebody else hears one in
    /// it. The listening goes on meanwhile. Must return at once.
    func hearAgain(_ mention: WakeActivation) async
    /// The open window started or ended: show or hide the microphone indicator.
    func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async
    /// What the microphone hears, only with the open window or while ``WakeListener/setTesting(_:)`` is on, and only when it
    /// changes. `minimumLevel`: what a voice must pass to count; nil when nobody looks any more.
    func hearingChanged(_ hearing: WakeHearing, minimumLevel: Float?) async
}

public extension WakeActivationHandler {
    func voiceLevelChanged(_ level: Float) {}
    func hearAgain(_ mention: WakeActivation) async {}
    func hearingChanged(_ hearing: WakeHearing, minimumLevel: Float?) async {}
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

/// Why the wake listening is on in the settings and still cannot listen. Ajustes shows the reason.
public enum WakeUnavailability: String, CaseIterable, Hashable, Sendable {
    /// The app does not have the microphone permission. It is never asked for from here.
    case microphonePermission
    /// The on-device speech model of the language is not installed.
    case speechModelNotInstalled
    /// The on-device recognizer does not offer the language.
    case languageNotSupported
    /// The on-device recognizer needs a newer system.
    case requiresNewerSystem
    /// The microphone did not open, or went away.
    case microphoneUnavailable
    /// The on-device recognizer is installed and fails on this Mac.
    case recognizerFailed
}

/// What ``WakeListener`` tells whoever owns it. Never carries what was heard.
public enum WakeListenerReport: Hashable, Sendable {
    case state(WakeListeningState)
    /// Sent just before ``state(_:)``: how long the state that ends lasted, why it ended, and the gate's levels then.
    case left(WakeListeningState, by: WakeChangeReason, after: Duration, levels: WakeGateLevels)
    case microphoneOpened
    /// The microphone did not open, or its stream ended without being asked to.
    case microphoneFailed
    /// The recognizer did not start, or stopped with an error.
    case recognizerFailed(WakeRecognizerError)
    /// How much a sentence sounded like the name, and whether it was over before all of its start was heard.
    case nameScored(Float, isOver: Bool)
    /// The recognizer wrote something: said once, and again after each failure.
    case recognizerWorks
}

/// What the log may say of an error of the recognizer. Its description is left out: it could quote what was heard.
public struct WakeRecognizerError: Hashable, Sendable, CustomStringConvertible {
    public var type: String
    public var domain: String
    public var code: Int

    public init(_ error: any Error) {
        type = String(describing: Swift.type(of: error))
        domain = (error as NSError).domain
        code = (error as NSError).code
    }

    public var description: String { "type=\(type) domain=\(domain) code=\(code)" }
}
