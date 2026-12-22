import Foundation
import VersaillesRuntime

/// A source of full local application snapshots and live replacements.
public protocol InstalledApplicationScanSourcing: Sendable {
    func scan() async throws -> [InstalledApp]
    func updates() -> AsyncThrowingStream<[InstalledApp], Error>
}

/// Keeps an `InstalledAppsCatalog` current from a folder/Spotlight source.
public actor InstalledApplicationsMonitor {
    private let catalog: InstalledAppsCatalog
    private let source: any InstalledApplicationScanSourcing
    private var updateTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lastRefresh: ContinuousClock.Instant?
    public private(set) var lastError: String?
    /// Whether a scan has already filled the catalog (agent test mode waits for it before its request).
    public private(set) var hasLoaded = false
    public var isRunning: Bool { updateTask != nil }

    public init(
        catalog: InstalledAppsCatalog,
        source: any InstalledApplicationScanSourcing
    ) {
        self.catalog = catalog
        self.source = source
    }

    public func updates() -> AsyncStream<[InstalledApp]> {
        catalog.updates()
    }

    public func snapshot() -> [InstalledApp] {
        catalog.snapshot()
    }

    public func start() async {
        guard updateTask == nil else { return }
        generation += 1
        let currentGeneration = generation
        lastError = nil
        updateTask = Task { [source, weak self] in
            let updates = source.updates()
            let outcome: Error?
            do {
                try Task.checkCancellation()
                // Once, at the start: "abre as notas" is known at once, and Spotlight adds the rest when it answers.
                if let folders = source as? any InstalledApplicationFolderScanning,
                   let quick = try? await folders.scanFoldersOnly(), !quick.isEmpty {
                    await self?.publish(quick, generation: currentGeneration)
                }
                try Task.checkCancellation()
                let initial = try await source.scan()
                await self?.publish(initial, generation: currentGeneration)
                for try await apps in updates {
                    try Task.checkCancellation()
                    await self?.publish(apps, generation: currentGeneration)
                }
                outcome = nil
            } catch is CancellationError {
                outcome = nil
            } catch {
                outcome = error
            }
            await self?.finish(generation: currentGeneration, error: outcome)
        }
        await Task.yield()
    }

    /// Requests a fresh scan (panel opened, or a lookup missed). Rate-limited so a run of
    /// misses cannot keep Spotlight busy; a no-op when the source cannot refresh.
    public func refresh(minimumInterval: Duration = .seconds(5)) {
        guard updateTask != nil, let source = source as? any InstalledApplicationRefreshing else { return }
        let now = ContinuousClock.now
        if let last = lastRefresh, now - last < minimumInterval { return }
        lastRefresh = now
        source.refresh()
    }

    public func stop() async {
        generation += 1
        let task = updateTask
        updateTask = nil
        task?.cancel()
        await task?.value
    }

    private func publish(_ apps: [InstalledApp], generation: UInt64) {
        guard generation == self.generation, !Task.isCancelled else { return }
        catalog.replaceApps(apps)
        hasLoaded = true
        lastError = nil
    }

    private func finish(generation: UInt64, error: Error?) {
        guard generation == self.generation else { return }
        lastError = error?.localizedDescription
        updateTask = nil
    }
}
