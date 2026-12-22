import Foundation
import VersaillesRuntime

extension ParakeetService {
    static func using(_ manager: ParakeetModelManager) -> Self {
        let provider = ParakeetSpeechToTextProvider(modelManager: manager)
        return Self(attribution: ParakeetModelAttribution.displayText, size: manager.expectedDownloadSize,
                    current: { await status(manager.state) },
                    changes: {
                        let states = await manager.states
                        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                            let listener = Task {
                                for await state in states {
                                    continuation.yield(status(state))
                                }
                                continuation.finish()
                            }
                            continuation.onTermination = { _ in listener.cancel() }
                        }
                    },
                    download: { try await manager.download() },
                    cancel: { await manager.cancelDownload() },
                    remove: { try await manager.remove() },
                    warmUp: { try await provider.warmUp() },
                    readyProvider: {
                        // Selection and restore already validated the model. Read only the
                        // manager's initial cached snapshot here. makeSession checks disk.
                        var states = await manager.states.makeAsyncIterator()
                        guard await states.next() == .ready else { return nil }
                        return provider
                    },
                    voiceResidencyChanged: { await provider.voiceResidencyChanged() },
                    listeningNotNeeded: { await provider.listeningNotNeeded() })
    }

    private static func status(_ state: ParakeetModelState) -> Status {
        switch state {
        case .notDownloaded: .missing
        case .downloading(let progress): .downloading(progress)
        case .ready: .ready
        case .error: .failed(appText("Falha ao baixar o modelo. Confira a conexão e o espaço livre e tente de novo.", "The model download failed. Check your connection and free space, then try again."))
        }
    }
}
