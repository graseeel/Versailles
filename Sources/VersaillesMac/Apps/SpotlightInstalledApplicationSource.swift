import Foundation
import VersaillesRuntime

private enum SpotlightQueryError: LocalizedError {
    case failedToStart
    case stopped

    var errorDescription: String? {
        switch self {
        case .failedToStart: "Spotlight application query failed to start"
        case .stopped: "Spotlight application query was stopped"
        }
    }
}

/// Queue-confined reference; every query access is scheduled on SpotlightApplicationQuery.queue.
private final class SpotlightQueryReference: @unchecked Sendable {
    let query: NSMetadataQuery

    init(_ query: NSMetadataQuery) {
        self.query = query
    }
}

/// Serializes NSMetadataQuery startup, result access, and live notifications off MainActor.
private final class SpotlightApplicationQuery: @unchecked Sendable {
    private struct Waiter {
        var id: UUID
        var continuation: CheckedContinuation<Void, Error>
    }

    private struct State {
        var query: NSMetadataQuery?
        var observers: [NSObjectProtocol] = []
        var started = false
        var finished = false
        var stopped = false
        var startError: Error?
        var generation: UInt64 = 0
        var waiters: [Waiter] = []
        var cancelledWaiters: Set<UUID> = []
        var changeSubscribers: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    private let state = MacLockedState(State())
    private let queue: OperationQueue
    private let startQuery: @Sendable (NSMetadataQuery) -> Bool

    init(startQuery: @escaping @Sendable (NSMetadataQuery) -> Bool = { $0.start() }) {
        let queue = OperationQueue()
        queue.name = "dev.versailles.installed-apps.spotlight"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        self.queue = queue
        self.startQuery = startQuery
    }

    deinit {
        stop()
    }

    func start() async throws {
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                var immediate: Result<Void, Error>?
                var launchGeneration: UInt64?
                state.withValue { state in
                    if state.cancelledWaiters.remove(waiterID) != nil {
                        immediate = .failure(CancellationError())
                        return
                    }
                    if state.stopped {
                        immediate = .failure(SpotlightQueryError.stopped)
                        return
                    }
                    if state.finished {
                        if let error = state.startError {
                            immediate = .failure(error)
                        } else {
                            immediate = .success(())
                        }
                        return
                    }

                    state.waiters.append(Waiter(id: waiterID, continuation: continuation))
                    guard !state.started else { return }
                    state.started = true
                    state.generation += 1
                    launchGeneration = state.generation
                }
                if let immediate {
                    continuation.resume(with: immediate)
                    return
                }
                guard let generation = launchGeneration else { return }

                // Confine NSMetadataQuery creation, configuration, observer registration,
                // and start() to the dedicated serial queue (NSMetadata.h requires
                // startQuery on operationQueue or the main thread).
                queue.addOperation { [weak self] in
                    guard let self else { return }
                    guard self.state.read({ !$0.stopped && $0.generation == generation }) else {
                        return
                    }

                    let query = NSMetadataQuery()
                    query.predicate = NSPredicate(
                        format: "kMDItemContentType == %@",
                        "com.apple.application-bundle"
                    )
                    query.operationQueue = self.queue
                    query.notificationBatchingInterval = 0.2

                    let center = NotificationCenter.default
                    let observers = [
                        center.addObserver(
                            forName: .NSMetadataQueryDidFinishGathering,
                            object: query,
                            queue: self.queue
                        ) { [weak self] _ in
                            self?.finishStart(error: nil, generation: generation)
                        },
                        center.addObserver(
                            forName: .NSMetadataQueryDidUpdate,
                            object: query,
                            queue: self.queue
                        ) { [weak self] _ in
                            self?.emitChange(generation: generation)
                        },
                    ]

                    let accepted = self.state.withValue { state -> Bool in
                        guard !state.stopped, state.generation == generation else { return false }
                        state.query = query
                        state.observers = observers
                        return true
                    }
                    guard accepted else {
                        for observer in observers {
                            center.removeObserver(observer)
                        }
                        return
                    }
                    guard self.state.read({ !$0.stopped && $0.generation == generation }) else {
                        return
                    }
                    if !self.startQuery(query) {
                        self.finishStart(error: SpotlightQueryError.failedToStart, generation: generation)
                    }
                }
            }
        } onCancel: {
            cancelStart(waiterID: waiterID)
        }
    }

    func applicationURLs() async -> [URL] {
        await withCheckedContinuation { continuation in
            queue.addOperation { [weak self] in
                guard let self, let query = self.state.read({ $0.query }) else {
                    continuation.resume(returning: [])
                    return
                }
                query.disableUpdates()
                var urls: [URL] = []
                for index in 0..<query.resultCount {
                    guard let item = query.result(at: index) as? NSMetadataItem else { continue }
                    if let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
                        urls.append(url.standardizedFileURL)
                    } else if let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                        urls.append(URL(fileURLWithPath: path).standardizedFileURL)
                    }
                }
                query.enableUpdates()
                continuation.resume(returning: Array(Set(urls)))
            }
        }
    }

    func changes() -> AsyncStream<Void> {
        let id = UUID()
        var registered: AsyncStream<Void>.Continuation?
        let stream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            registered = continuation
            continuation.onTermination = { [weak self] _ in
                self?.removeChangeSubscriber(id)
            }
        }
        guard let continuation = registered else {
            return AsyncStream { $0.finish() }
        }
        let accepted = state.withValue { state -> Bool in
            guard !state.stopped else { return false }
            state.changeSubscribers[id] = continuation
            return true
        }
        if !accepted { continuation.finish() }
        return stream
    }

    func stop() {
        let result = state.withValue { state -> (NSMetadataQuery?, [NSObjectProtocol], [AsyncStream<Void>.Continuation]) in
            guard !state.stopped else { return (nil, [], []) }
            state.stopped = true
            state.generation += 1
            let query = state.query
            let observers = state.observers
            let subscribers = Array(state.changeSubscribers.values)
            state.query = nil
            state.observers = []
            state.changeSubscribers = [:]
            return (query, observers, subscribers)
        }
        for observer in result.1 {
            NotificationCenter.default.removeObserver(observer)
        }
        for continuation in result.2 {
            continuation.finish()
        }
        finishStart(error: SpotlightQueryError.stopped, generation: nil)
        if let query = result.0 {
            let reference = SpotlightQueryReference(query)
            queue.addOperation {
                reference.query.stop()
            }
        }
    }

    private func finishStart(error: Error?, generation: UInt64?) {
        let result = state.withValue { state -> (waiters: [Waiter], query: NSMetadataQuery?, observers: [NSObjectProtocol]) in
            if let generation, generation != state.generation {
                return ([], nil, [])
            }
            if state.stopped, error == nil {
                return ([], nil, [])
            }
            if let error {
                state.startError = error
                state.finished = true
            } else {
                state.startError = nil
                state.finished = true
            }
            let waiters = state.waiters
            state.waiters = []
            state.cancelledWaiters = []
            guard error != nil, !state.stopped else {
                return (waiters, nil, [])
            }

            // A transient start failure is retryable. Tear down the failed query;
            // the next start creates a fresh NSMetadataQuery and fresh observers.
            let query = state.query
            let observers = state.observers
            state.query = nil
            state.observers = []
            state.started = false
            state.finished = false
            state.startError = nil
            state.generation += 1
            return (waiters, query, observers)
        }
        for observer in result.observers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let query = result.query {
            let reference = SpotlightQueryReference(query)
            queue.addOperation { reference.query.stop() }
        }
        for waiter in result.waiters {
            if let error {
                waiter.continuation.resume(throwing: error)
            } else {
                waiter.continuation.resume()
            }
        }
    }

    private func cancelStart(waiterID: UUID) {
        let waiter = state.withValue { state -> Waiter? in
            guard !state.finished, !state.stopped else { return nil }
            if let index = state.waiters.firstIndex(where: { $0.id == waiterID }) {
                return state.waiters.remove(at: index)
            }
            state.cancelledWaiters.insert(waiterID)
            return nil
        }
        waiter?.continuation.resume(throwing: CancellationError())
    }

    private func emitChange(generation: UInt64) {
        let subscribers = state.read { state -> [AsyncStream<Void>.Continuation] in
            guard generation == state.generation, !state.stopped else { return [] }
            return Array(state.changeSubscribers.values)
        }
        for continuation in subscribers {
            continuation.yield(())
        }
    }

    private func removeChangeSubscriber(_ id: UUID) {
        _ = state.withValue { $0.changeSubscribers.removeValue(forKey: id) }
    }
}

final class SpotlightScanSerializer: @unchecked Sendable {
    private let lock = NSLock()
    private var tail: Task<[InstalledApp], Error>?

    func scan(_ body: @escaping @Sendable () async throws -> [InstalledApp]) async throws -> [InstalledApp] {
        let task = lock.withLock { () -> Task<[InstalledApp], Error> in
            let previous = tail
            let task = Task {
                if let previous {
                    _ = await previous.result
                }
                try Task.checkCancellation()
                return try await body()
            }
            tail = task
            return task
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// Folder + Spotlight source. The full list stays local and is filtered by the scanner.
public final class SpotlightInstalledApplicationSource: InstalledApplicationScanSourcing, @unchecked Sendable {
    private let scanner: InstalledApplicationScanner
    private let roots: [URL]
    private let query: SpotlightApplicationQuery
    private let serializer = SpotlightScanSerializer()

    public init(
        scanner: InstalledApplicationScanner = InstalledApplicationScanner(),
        roots: [URL] = InstalledApplicationScanner.defaultRoots
    ) {
        self.scanner = scanner
        self.roots = roots
        query = SpotlightApplicationQuery()
    }

    init(
        scanner: InstalledApplicationScanner,
        roots: [URL],
        startQuery: @escaping @Sendable (NSMetadataQuery) -> Bool
    ) {
        self.scanner = scanner
        self.roots = roots
        query = SpotlightApplicationQuery(startQuery: startQuery)
    }

    public func scan() async throws -> [InstalledApp] {
        let query = self.query
        let scanner = self.scanner
        let roots = self.roots
        return try await serializer.scan {
            try await query.start()
            try Task.checkCancellation()
            let spotlightApps = await query.applicationURLs()
            try Task.checkCancellation()
            let apps = try await scanner.scanFolders(roots: roots, spotlightApps: spotlightApps)
            try Task.checkCancellation()
            return apps
        }
    }

    public func updates() -> AsyncThrowingStream<[InstalledApp], Error> {
        let changes = query.changes()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // The monitor subscribes before its initial scan. Changes during
                    // that scan stay buffered and trigger a fresh scan here.
                    for await _ in changes {
                        try Task.checkCancellation()
                        continuation.yield(try await scan())
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func stop() {
        query.stop()
    }
}
