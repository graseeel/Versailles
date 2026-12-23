import AVFoundation
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Checks the wake phrase with Apple's recognizer, which runs on this Mac: no audio leaves it before the call.
/// The phrases of the settings go along as context, so the recognizer leans toward the name.
public struct AppleWakeRecognizer: WakeRecognizer {
    public let isOnDevice = true

    public init() {}

    public func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession {
        guard #available(macOS 26, *) else {
            throw VersaillesError.unsupported("Wake by voice requires macOS 26")
        }
        return try await AppleSpeechSession(locale: locale, format: format, providerRawID: "apple-speech",
                                            contextualStrings: contextualPhrases)
    }

    /// Why the listening cannot run on this Mac now, or nil. It never asks for a permission and never downloads a model;
    /// one that is on this Mac is reserved for the app. Asked only with the listening on.
    /// `opensMicrophone`: false with a recording in its place, which needs no permission.
    public static func unavailability(locale: String, opensMicrophone: Bool = true) async -> WakeUnavailability? {
        await unavailability(
            locale: locale,
            mayOpenMicrophone: { !opensMicrophone || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
            readiness: AppleSpeechAssets.system.readiness)
    }

    /// Downloads the model of a language, which the person asked for by turning the listening on.
    public static func download(locale: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26, *) else { throw VersaillesError.unsupported("Wake by voice requires macOS 26") }
        guard try await AppleSpeechProvider.installAssets(forBCP47: locale, progress: progress) == .installed else {
            throw VersaillesError.providerUnavailable("The speech model is still missing")
        }
    }

    static func unavailability(
        locale: String, mayOpenMicrophone: @Sendable () -> Bool,
        readiness: @Sendable (String) async -> AppleSpeechReadiness
    ) async -> WakeUnavailability? {
        // The system's answer first: a permission would not help on a Mac that cannot do it.
        switch await readiness(locale) {
        case .requiresNewerMacOS: return .requiresNewerSystem
        case .languageUnsupported: return .languageNotSupported
        case .needsDownload: return mayOpenMicrophone() ? .speechModelNotInstalled : .microphonePermission
        case .ready, .unknown: return mayOpenMicrophone() ? nil : .microphonePermission
        }
    }
}
