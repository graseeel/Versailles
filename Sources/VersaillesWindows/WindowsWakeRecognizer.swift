import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Checks the wake phrase with the local model only: no audio leaves the computer before the call.
/// The internet reserve of a request is never used here.
public struct WindowsWakeRecognizer: WakeRecognizer {
    public let isOnDevice = true
    private let provider: any OnDeviceSpeechRecognizing

    public init(provider: any OnDeviceSpeechRecognizing) {
        self.provider = provider
    }

    /// The model in use on this computer; nil when none is installed.
    public static func live() -> WindowsWakeRecognizer? {
        live(models: WindowsVoiceModels())
    }

    static func live(models: WindowsVoiceModels) -> WindowsWakeRecognizer? {
        guard let model = models.inUse, let folder = models.folder(of: model) else { return nil }
        let engine = WindowsParakeet(
            folder: folder,
            verify: { WindowsVoiceModels.hasValidFiles(of: model, in: folder) },
            onLoadFailed: { Task { await models.markDamaged(folder: folder) } })
        return WindowsWakeRecognizer(provider: WindowsOnDeviceParakeetProvider(inference: engine))
    }

    public func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession {
        _ = contextualPhrases
        return try await provider.makeSession(locale: locale, format: format)
    }

    /// Why the listening cannot run now, or nil. Never asks for a permission and never downloads a model.
    public static func unavailability(locale: String) async -> WakeUnavailability? {
        await unavailability(locale: locale, models: WindowsVoiceModels(),
                             mayOpenMicrophone: { WindowsPermissionsProvider.microphoneMayOpen() })
    }

    static func unavailability(
        locale: String,
        models: WindowsVoiceModels,
        mayOpenMicrophone: @escaping @Sendable () -> Bool,
        opensMicrophone: Bool = true
    ) async -> WakeUnavailability? {
        let language = String(locale.prefix(2)).lowercased()
        if !WindowsParakeetProvider.languages.contains(language) { return .languageNotSupported }
        if models.inUse == nil { return mayOpenMicrophone() || !opensMicrophone ? .speechModelNotInstalled : .microphonePermission }
        if opensMicrophone, !mayOpenMicrophone() { return .microphonePermission }
        return nil
    }

    /// Downloads the model the person asked for by turning the listening on.
    public static func download(locale: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await download(locale: locale, models: WindowsVoiceModels(), progress: progress)
    }

    static func download(
        locale: String,
        models: WindowsVoiceModels,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        _ = locale
        let model = models.inUse ?? models.models.first ?? WindowsVoiceModel.parakeet
        if let folder = models.folder(of: model), models.isInstalled(model),
           WindowsVoiceModels.hasValidFiles(of: model, in: folder) {
            progress(1)
            return
        }
        await models.perform(.download(model.id))
        while true {
            try Task.checkCancellation()
            switch await models.phase {
            case .downloading(_, let percent):
                progress(Double(percent) / 100)
            case .idle:
                if models.isInstalled(model) {
                    progress(1)
                    return
                }
                throw VersaillesError.providerUnavailable(appText("O modelo de voz ainda não foi baixado", "The speech model is still missing"))
            case .failed:
                throw VersaillesError.providerUnavailable(appText("O modelo de voz ainda não foi baixado", "The speech model is still missing"))
            case .removing:
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
