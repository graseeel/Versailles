import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The panel's voice when the request was already heard: "Versailles, abre o YouTube" brings its own request, so
/// no microphone opens. The panel gets the words as if they had just been said to it, and does the rest as always.
public struct HeardVoice: InvocationVoiceControlling {
    public let events: AsyncStream<VoiceEvent>
    public let errors = AsyncStream<VersaillesError> { _ in }
    public let level: AsyncStream<Float>
    private let transcript: Transcript
    private let speak: AsyncStream<VoiceEvent>.Continuation
    private let sound: AsyncStream<Float>.Continuation

    public init(request: String, origin: RequestOrigin, locale: String) {
        let now = Date()
        transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                                startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin)
        (events, speak) = AsyncStream.makeStream()
        (level, sound) = AsyncStream.makeStream()
    }

    public func startListening(locale: String, format: AudioFormat) async throws {
        sound.yield(0)
        speak.yield(.userSpeechStarted)
        speak.yield(.transcript(transcript))
        speak.yield(.endpointReached)
    }

    /// Whether words heard in the open window, without the assistant's name, are for it. Decided on this Mac, before
    /// anything opens or leaves it: talk with somebody else in the room goes nowhere.
    public static func isForTheAssistant(_ request: String, fastPath: FastPathEngine, locale: String) -> Bool {
        let now = Date()
        let heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                               startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .openMicrophone)
        return fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).route != .ignore
    }

    public func stopListening() async {
        speak.finish()
        sound.finish()
    }
}
