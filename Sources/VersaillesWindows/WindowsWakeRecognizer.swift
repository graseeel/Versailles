import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Checks the wake phrase with the local model only: no audio leaves the computer before the call.
/// The internet reserve of a request is never used here.
public struct WindowsWakeRecognizer: WakeRecognizer {
    public let isOnDevice = true
    private let provider: any OnDeviceSpeechRecognizing
    private let log: @Sendable (String) -> Void

    public init(provider: any OnDeviceSpeechRecognizing) {
        self.init(provider: provider, log: { ShortcutTrace.log($0, category: "wake") })
    }

    init(provider: any OnDeviceSpeechRecognizing, log: @escaping @Sendable (String) -> Void) {
        self.provider = provider
        self.log = log
    }

    static func onDeviceProvider(inference: any ParakeetTranscribing) -> WindowsOnDeviceParakeetProvider {
        WindowsOnDeviceParakeetProvider(inference: inference, partials: WindowsOnDeviceParakeetProvider.wakePartials)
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
        return WindowsWakeRecognizer(provider: onDeviceProvider(inference: engine))
    }

    public func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws
        -> any SpeechToTextSession {
        _ = contextualPhrases
        let inner = try await provider.makeSession(locale: locale, format: format)
        let session = MeasuredWakeSession(inner: inner, format: format, log: log)
        await session.begin()
        return session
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

/// Records redacted wake-recognition diagnostics (audio duration, counts, latency and outcome) without spoken text.
private actor MeasuredWakeSession: SpeechToTextSession {
    private let inner: any SpeechToTextSession
    private let sampleRate: Int
    private let log: @Sendable (String) -> Void
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated let marksPauses: Bool
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    private var forwardingTask: Task<Void, Never>?
    private var chunks = 0
    private var totalFrames = 0
    private var partials = 0
    private var lastPartialChars = 0
    private var finishStart: ContinuousClock.Instant?
    private var finishing = false
    private var finishCompleted = false
    private var cancelled = false
    private var logged = false

    init(inner: any SpeechToTextSession, format: AudioFormat, log: @escaping @Sendable (String) -> Void) {
        self.inner = inner
        self.sampleRate = Int(format.sampleRate.rounded())
        self.log = log
        self.marksPauses = inner.marksPauses
    }

    func begin() {
        forwardingTask = Task { [weak self, stream = inner.transcripts] in
            do {
                for try await transcript in stream {
                    await self?.forward(transcript)
                }
                await self?.streamFinished(error: nil)
            } catch {
                await self?.streamFinished(error: error)
            }
        }
    }

    func append(_ chunk: AudioChunk) async throws {
        let bytesPerSample = chunk.format.encoding == .pcmInt16 ? 2 : 4
        let bytesPerFrame = bytesPerSample * max(1, chunk.format.channelCount)
        chunks += 1
        totalFrames += chunk.data.count / bytesPerFrame
        try await inner.append(chunk)
    }

    func finishInput() async throws {
        if finishStart == nil { finishStart = .now }
        finishing = true
        do {
            try await inner.finishInput()
            finishing = false
            finishCompleted = true
        } catch {
            finishing = false
            if !logged { emit(outcome: "error", finalChars: nil) }
            throw error
        }
    }

    func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        if !logged {
            let outcome = finishing ? "late" : (finishCompleted ? "noFinal" : "aborted")
            emit(outcome: outcome, finalChars: nil)
        }
        await inner.cancel()
        forwardingTask?.cancel()
        forwardingTask = nil
        pair.continuation.finish()
    }

    private func forward(_ transcript: Transcript) {
        guard !cancelled else { return }
        pair.continuation.yield(transcript)
        let length = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).count
        if transcript.isFinal {
            if !logged { emit(outcome: length == 0 ? "empty" : "final", finalChars: length) }
        } else {
            partials += 1
            lastPartialChars = length
        }
    }

    private func streamFinished(error: (any Error)?) {
        if let error {
            pair.continuation.finish(throwing: error)
        } else {
            pair.continuation.finish()
        }
    }

    private func emit(outcome: String, finalChars: Int?) {
        logged = true
        let audioMs = sampleRate > 0 ? totalFrames * 1_000 / sampleRate : 0
        let finishMs = finishStart.map { String(Int($0.duration(to: .now) / .milliseconds(1))) } ?? "-"
        let chars = finalChars.map(String.init) ?? "-"
        log("wake recognition end=\(outcome) audioMs=\(audioMs) chunks=\(chunks) partials=\(partials) lastPartialChars=\(lastPartialChars) finalChars=\(chars) finishMs=\(finishMs)")
    }
}
