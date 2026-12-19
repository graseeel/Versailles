import Foundation

/// Download state of the local Parakeet speech model, as reported by the injected port.
///
/// The app layer adapts `ParakeetModelManager` (`VersaillesMac/Speech/Parakeet/`, see
/// `docs/arquitetura/notas-2/lully-parakeet.md`) to this port: manager `.notDownloaded`
/// -> `.notDownloaded`, `.downloading(progress:)` -> `.downloading` (progress is a UI
/// concern, dropped here), `.ready` -> `.ready`, `.error(_)` -> `.error`. The Runtime
/// only asks "is the model ready?", it never downloads anything and never imports CoreML.
public enum ParakeetModelState: String, Hashable, Codable, Sendable {
    case notDownloaded = "not_downloaded"
    case downloading
    case ready
    case error
}

/// Injectable source of truth for the local Parakeet model state.
///
/// The app layer (Lully's provider, once wired) implements this by inspecting the
/// model directory; tests use the static provider below. The Runtime treats a
/// missing provider (nil) exactly like `.notDownloaded`.
public protocol ParakeetModelAvailabilityProvider: Sendable {
    /// Current Parakeet model state on this machine.
    func parakeetModelState() async -> ParakeetModelState
}

/// Constant-state provider, useful for tests and as a safe default before the
/// real provider is wired in the app composition.
public struct StaticParakeetModelAvailabilityProvider: ParakeetModelAvailabilityProvider, Sendable {
    public var state: ParakeetModelState

    public init(state: ParakeetModelState) {
        self.state = state
    }

    public func parakeetModelState() async -> ParakeetModelState {
        state
    }
}
