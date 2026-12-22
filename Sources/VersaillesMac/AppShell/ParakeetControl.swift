import Foundation
import Observation
import VersaillesCore
import VersaillesProviders
import protocol VersaillesRuntime.ParakeetModelAvailabilityProvider
import enum VersaillesRuntime.ParakeetModelState
import func VersaillesRuntime.appText

/// The model belongs to the application, so leaving the voice page never
/// restarts a transfer. Only the explicit download button starts a request.
@MainActor @Observable
final class ParakeetControl {
    typealias Status = ParakeetCard.Status
    let service: ParakeetService
    private let defaults: UserDefaults
    private(set) var status: Status = .unavailable
    private(set) var keepVoiceModelLoaded: Bool
    private var transfer: Task<Void, Never>?
    private var residencyUpdate: Task<Void, Never>?
    private(set) var pendingRemoval = false
    enum PreparationError: Error { case timedOut }
    private var cancelWarmup: (() -> Void)?
    var preparing: Bool { cancelWarmup != nil }

    init(service: ParakeetService, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
        keepVoiceModelLoaded = VoiceModelResidency.keepVoiceModelLoaded(in: defaults)
    }

    func refreshVoiceResidency() {
        keepVoiceModelLoaded = VoiceModelResidency.keepVoiceModelLoaded(in: defaults)
    }

    /// Writes `keepVoiceModelLoaded` immediately and notifies the loaded Parakeet provider in order.
    @discardableResult
    func setKeepVoiceModelLoaded(_ keep: Bool) -> Task<Void, Never>? {
        guard keepVoiceModelLoaded != keep else { return nil }
        keepVoiceModelLoaded = keep
        VoiceModelResidency.setKeepVoiceModelLoaded(keep, in: defaults)
        let previous = residencyUpdate
        let notify = service.voiceResidencyChanged
        let task = Task {
            await previous?.value
            await notify()
        }
        residencyUpdate = task
        return task
    }

    func observe() async {
        refreshVoiceResidency()
        // The manager stream yields its cached value first. Validate the
        // files before subscribing so a previous installation starts ready.
        let verified = await service.current()
        guard !Task.isCancelled else { return }
        status = verified
        let changes = await service.changes()
        for await change in changes {
            guard !Task.isCancelled else { return }
            status = change
        }
    }

    func prepare(timeout: Duration = .seconds(60)) async throws {
        guard !pendingRemoval, !preparing, status == .ready else {
            throw VersaillesError.providerUnavailable("Model is not ready")
        }
        // Never join an overdue Core ML load on the UI path. Only the first
        // result can authorize selection, even if a cancelled load finishes later.
        let (results, sink) = AsyncStream<Result<Void, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        cancelWarmup = { sink.yield(.failure(CancellationError())) }
        let work = Task { [service] in
            do {
                try Task.checkCancellation()
                try await service.warmUp()
                sink.yield(.success(()))
            } catch { sink.yield(.failure(error)) }
        }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            sink.yield(.failure(PreparationError.timedOut))
        }
        defer {
            sink.finish()
            cancelWarmup = nil
            timer.cancel()
            work.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        try result.get()
    }

    func cancelPreparation() { cancelWarmup?() }

    // MARK: Compiled-cache warmth

    /// Core ML keeps the compiled Neural Engine programs on disk, outside the app's control, in
    /// `~/Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache`. That cache costs no RAM and
    /// survives restarts, but it is rebuilt after an app or OS update and the system may purge
    /// it. One background load puts it back so the ~19 s cold load happens at most once.
    static let warmStampKey = "Versailles.parakeetWarmStamp"

    static func warmStamp(bundle: Bundle = .main, os: ProcessInfo = .processInfo) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        let binary = bundle.executableURL.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return "\(version)|\(binary?.timeIntervalSince1970 ?? 0)|\(os.operatingSystemVersionString)"
    }

    static func compiledCacheDirectory(bundle: Bundle = .main) -> URL? {
        guard let id = bundle.bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return caches.appendingPathComponent(id).appendingPathComponent("com.apple.e5rt.e5bundlecache")
    }

    static func compiledCacheLooksEmpty(_ directory: URL?) -> Bool {
        guard let directory else { return false }
        let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        return contents?.isEmpty ?? true
    }

    /// Runs one load in the background when the model is installed and the cache is stale
    /// (first run, app/OS updated, or cache gone). The runtime unloads itself afterwards.
    func warmCompiledCacheIfNeeded(defaults: UserDefaults = .standard, stamp: String = ParakeetControl.warmStamp(),
                                   cacheDirectory: URL? = ParakeetControl.compiledCacheDirectory()) async {
        guard !preparing, !pendingRemoval, await service.current() == .ready else { return }
        let stale = defaults.string(forKey: Self.warmStampKey) != stamp
        guard stale || Self.compiledCacheLooksEmpty(cacheDirectory) else { return }
        await warmInBackground(defaults: defaults, stamp: stamp)
    }

    func warmInBackground(defaults: UserDefaults = .standard, stamp: String = ParakeetControl.warmStamp()) async {
        do {
            try await service.warmUp()
            defaults.set(stamp, forKey: Self.warmStampKey)
        } catch {}
    }

    func download() {
        guard transfer == nil && !pendingRemoval else { return }
        switch status {
        case .missing, .failed: break
        default: return
        }
        status = .downloading(nil)
        transfer = Task {
            defer { transfer = nil }
            do {
                try Task.checkCancellation()
                try await service.download()
                status = await service.current()
                if status == .ready { Task.detached(priority: .utility) { [self] in await warmInBackground() } }
            } catch {
                if Task.isCancelled { status = await service.current() }
                else if case .failed = status { return }
                else { status = .failed(appText("O download foi interrompido. Tente novamente.", "The download was interrupted. Try again.")) }
            }
        }
    }

    func cancel() {
        guard case .downloading = status else { return }
        transfer?.cancel()
        Task { await service.cancel() }
    }

    func remove() {
        guard status == .ready, !pendingRemoval, !preparing else { return }
        pendingRemoval = true
        Task {
            defer { pendingRemoval = false }
            do {
                try await service.remove()
                status = await service.current()
            } catch {
                status = .failed(appText("Não foi possível remover o modelo.", "Couldn't remove the model."))
            }
        }
    }
}

struct ParakeetService: Sendable {
    typealias Status = ParakeetCard.Status
    let attribution: String
    let size: Int64
    let current: @Sendable () async -> Status
    let changes: @Sendable () async -> AsyncStream<Status>
    let download: @Sendable () async throws -> Void
    let cancel: @Sendable () async -> Void
    let remove: @Sendable () async throws -> Void
    let warmUp: @Sendable () async throws -> Void
    let readyProvider: @Sendable () async -> (any SpeechToTextProvider)?
    let voiceResidencyChanged: @Sendable () async -> Void
    /// The press that prepared listening did not become speech: what happened to the model it prepared.
    let listeningNotNeeded: @Sendable () async -> ParakeetListeningRelease

    init(
        attribution: String,
        size: Int64,
        current: @escaping @Sendable () async -> Status,
        changes: @escaping @Sendable () async -> AsyncStream<Status>,
        download: @escaping @Sendable () async throws -> Void,
        cancel: @escaping @Sendable () async -> Void,
        remove: @escaping @Sendable () async throws -> Void,
        warmUp: @escaping @Sendable () async throws -> Void,
        readyProvider: @escaping @Sendable () async -> (any SpeechToTextProvider)?,
        voiceResidencyChanged: @escaping @Sendable () async -> Void = {},
        listeningNotNeeded: @escaping @Sendable () async -> ParakeetListeningRelease = { .nothing }
    ) {
        self.attribution = attribution
        self.size = size
        self.current = current
        self.changes = changes
        self.download = download
        self.cancel = cancel
        self.remove = remove
        self.warmUp = warmUp
        self.readyProvider = readyProvider
        self.voiceResidencyChanged = voiceResidencyChanged
        self.listeningNotNeeded = listeningNotNeeded
    }
}

extension ParakeetService: ParakeetModelAvailabilityProvider {
    func parakeetModelState() async -> VersaillesRuntime.ParakeetModelState {
        switch await current() {
        case .ready: .ready
        case .downloading: .downloading
        case .failed: .error
        case .missing, .unavailable: .notDownloaded
        }
    }
}
