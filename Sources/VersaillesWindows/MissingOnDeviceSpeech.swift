import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Used when the listening is on and no local model is there: every session fails, and nothing goes to the internet.
public struct MissingOnDeviceSpeech: OnDeviceSpeechRecognizing {
    public let id = ProviderID(rawValue: "windows-parakeet-missing")
    public let kind = ProviderKind.speechToText
    public let displayName = "Parakeet (local)"
    public let capabilities: Set<Capability> = [.speechToText]

    public init() {}

    public func supportedLocales() async -> [String] { [] }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        throw VersaillesError.providerUnavailable(appText("O modelo de voz ainda não foi baixado", "The speech model is still missing"))
    }
}
