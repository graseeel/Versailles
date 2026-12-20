import Foundation
import VersaillesCore

/// Destination allowed to consume the installed-application speech vocabulary.
public enum SpeechVocabularyDestination: Sendable, Equatable {
    /// Local speech recognition running strictly on this Mac.
    case onDeviceRecognizer
    /// Remote speech recognition; never receives the installed-application list.
    case cloudRecognizer
}

/// On-device-only vocabulary of installed application display names.
///
/// This type intentionally does not conform to `Codable`, and its descriptions
/// redact all names so the full application list cannot leak into logs, prompts,
/// or cloud payloads.
public struct OnDeviceSpeechVocabulary: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    private let terms: [String]

    public init(names: [String]) {
        terms = names
    }

    public var count: Int { terms.count }
    public var isEmpty: Bool { terms.isEmpty }

    /// Returns the names only when targeting an on-device recognizer.
    /// Cloud destinations always receive `nil`.
    public func names(for destination: SpeechVocabularyDestination) -> [String]? {
        switch destination {
        case .onDeviceRecognizer:
            return terms
        case .cloudRecognizer:
            return nil
        }
    }

    public var description: String {
        "OnDeviceSpeechVocabulary(<redacted count=\(terms.count)>)"
    }

    public var debugDescription: String {
        description
    }
}

/// Thread-safe local catalog. Other modules consume snapshots or live updates
/// solely on this Mac; only the single app selected by the resolver leaves this
/// boundary toward actions, prompts, or external services.
public final class InstalledAppsCatalog: InstalledAppResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [InstalledApp]
    private var cachedResolver: InstalledAppResolver
    private var subscribers: [UUID: AsyncStream<[InstalledApp]>.Continuation] = [:]

    public init(initialApps: [InstalledApp] = []) {
        let sorted = initialApps.sortedForCatalog()
        apps = sorted
        cachedResolver = InstalledAppResolver(apps: sorted)
    }

    /// Local-only snapshot of installed applications.
    /// Never serialize this list into prompts, logs, telemetry, or cloud requests.
    public func snapshot() -> [InstalledApp] {
        lock.withLock { apps }
    }

    public func resolver() -> InstalledAppResolver {
        lock.withLock { cachedResolver }
    }

    public func resolve(name: String) -> InstalledApp? {
        resolver().resolve(name: name)
    }

    public func resolveExact(name: String) -> InstalledApp? {
        resolver().resolveExact(name: name)
    }

    public func resolve(command: String) -> InstalledApp? {
        resolver().resolve(command: command)
    }

    public func hasApplicationAlias(_ normalizedName: String) -> Bool {
        resolver().hasApplicationAlias(normalizedName)
    }

    /// Vocabulary restricted to on-device speech recognition engines.
    /// Never send the full application list to cloud STT providers or prompts.
    public func onDeviceSpeechVocabulary() -> OnDeviceSpeechVocabulary {
        lock.withLock { OnDeviceSpeechVocabulary(names: apps.map(\.displayName)) }
    }

    /// Emits the current snapshot immediately and each distinct replacement thereafter.
    public func updates() -> AsyncStream<[InstalledApp]> {
        let id = UUID()
        var registered: AsyncStream<[InstalledApp]>.Continuation?
        let stream = AsyncStream<[InstalledApp]> { continuation in
            registered = continuation
            continuation.onTermination = { [weak self] _ in
                self?.removeSubscriber(id)
            }
        }
        guard let continuation = registered else {
            return AsyncStream { $0.finish() }
        }
        lock.withLock {
            continuation.yield(apps)
            subscribers[id] = continuation
        }
        return stream
    }

    public func replaceApps(_ newApps: [InstalledApp]) {
        let sorted = newApps.sortedForCatalog()
        lock.withLock {
            guard sorted != apps else { return }
            apps = sorted
            cachedResolver = InstalledAppResolver(apps: sorted)
            for continuation in subscribers.values {
                continuation.yield(sorted)
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        _ = lock.withLock { subscribers.removeValue(forKey: id) }
    }
}
