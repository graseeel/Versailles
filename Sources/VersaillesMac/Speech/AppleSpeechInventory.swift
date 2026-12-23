import Foundation
import Speech
import VersaillesRuntime

/// What the system says of the Apple speech models, and the reservation an app makes of a language.
///
/// A model that is on this Mac reads as "supported" (that is, to be downloaded) to an app that did not reserve its
/// language, and as "installed" once it did. Reserving is instant and downloads nothing. Measured on macOS 27.2.1; it is
/// per app, so a Mac where another app uses the language still needs it.
struct AppleSpeechInventory: Sendable {
    var isSupported: @Sendable (_ identifier: String) async -> Bool
    var status: @Sendable (_ identifier: String) async -> AppleSpeechAssetStatus
    var installed: @Sendable () async -> [String]
    var reserved: @Sendable () async -> [String]
    var reserve: @Sendable (_ identifier: String) async throws -> Void
    var release: @Sendable (_ identifier: String) async -> Void

    @available(macOS 26, *)
    static let system = AppleSpeechInventory(
        isSupported: { identifier in await SpeechTranscriber.supportedLocales.contains { $0.identifier == identifier } },
        status: { identifier in
            let transcriber = SpeechTranscriber(locale: Locale(identifier: identifier), preset: .progressiveTranscription)
            return AppleSpeechAssetStatus.map(await AssetInventory.status(forModules: [transcriber]))
        },
        installed: { await SpeechTranscriber.installedLocales.map(\.identifier) },
        reserved: { await AssetInventory.reservedLocales.map(\.identifier) },
        reserve: { _ = try await AssetInventory.reserve(locale: Locale(identifier: $0)) },
        release: { _ = await AssetInventory.release(reservedLocale: Locale(identifier: $0)) })

    /// The state of the model of a language, reserving it when it is on this Mac. Downloads nothing.
    func state(ofBCP47 locale: String) async -> AppleSpeechAssetStatus {
        let identifier = AppleSpeechLocales.speechIdentifier(forBCP47: locale)
        guard await isSupported(identifier) else { return .unsupported }
        let status = await status(identifier)
        guard status == .needsDownload, await installed().contains(where: { Self.isSame($0, identifier) }) else { return status }
        do {
            try await reserve(identifier)
        } catch {
            // There is a limit of languages for each app, and this one uses one at a time.
            for other in await reserved() where !Self.isSame(other, identifier) { await release(other) }
            do {
                try await reserve(identifier)
            } catch {
                // It transcribes without the reservation too.
                ShortcutTrace.log("speech model not reserved \(WakeRecognizerError(error))", level: .warning, category: "wake")
            }
        }
        return .installed
    }

    /// The same for a report: reads only, and reserves nothing.
    func reported(ofBCP47 locale: String) async -> FailureReportVoice.AppleModel {
        let identifier = AppleSpeechLocales.speechIdentifier(forBCP47: locale)
        guard await isSupported(identifier) else { return .unsupported }
        guard await installed().contains(where: { Self.isSame($0, identifier) }) else { return .missing }
        return await reserved().contains { Self.isSame($0, identifier) } ? .reserved : .ready
    }

    private static func isSame(_ one: String, _ other: String) -> Bool {
        AppleSpeechLocales.normalized(one) == AppleSpeechLocales.normalized(other)
    }
}
