import Foundation
import VersaillesCore
import VersaillesRuntime

/// Keeps the installed-application catalog current when the person calls or a name is missed.
/// There is no timer or subscription while the app is idle: a refresh reads the system only when asked.
public final class WindowsInstalledApplicationsMonitor: @unchecked Sendable {
    private struct State {
        var lastRefresh: ContinuousClock.Instant?
        var reading: Task<Void, Never>?
        var generation = 0
    }

    private let catalog: InstalledAppsCatalog
    private let read: @Sendable () -> [InstalledApp]
    private let now: @Sendable () -> ContinuousClock.Instant
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(catalog: InstalledAppsCatalog, read: @escaping @Sendable () -> [InstalledApp],
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.catalog = catalog
        self.read = read
        self.now = now
    }

    /// The reading in progress, for a session that needs the first catalog before it opens.
    public var currentReading: Task<Void, Never>? {
        state.withLock { $0.reading }
    }

    /// The current apps immediately, and every distinct replacement thereafter.
    public func updates() -> AsyncStream<[InstalledApp]> {
        catalog.updates()
    }

    /// Reads again at most once in `minimumInterval`. The previous reading stays available while this one runs.
    public func refresh(minimumInterval: Duration = .seconds(5)) {
        let reading = state.withLock { state -> (task: Task<Void, Never>, generation: Int)? in
            if state.reading != nil { return nil }
            let now = now()
            if let last = state.lastRefresh, now - last < minimumInterval { return nil }
            state.lastRefresh = now
            state.generation += 1
            let generation = state.generation
            let task = Task.detached(priority: .utility) { [catalog, read] in
                catalog.replaceApps(read())
            }
            state.reading = task
            return (task, generation)
        }
        guard let reading else { return }
        let (task, generation) = reading
        Task {
            await task.value
            state.withLock { state in
                if state.generation == generation { state.reading = nil }
            }
        }
    }
}
