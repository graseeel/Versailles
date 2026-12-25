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

/// Incremental delta extracted from one or more `NSMetadataQueryDidUpdate` notifications.
struct SpotlightUpdateDelta: Sendable, Equatable {
    var added: Set<URL> = []
    var changed: Set<URL> = []
    var removed: Set<URL> = []
    var requiresFullScan = false

    var isEmpty: Bool {
        added.isEmpty && changed.isEmpty && removed.isEmpty && !requiresFullScan
    }

    mutating func merge(_ other: SpotlightUpdateDelta) {
        if other.requiresFullScan {
            requiresFullScan = true
        }
        for rawURL in other.added {
            let url = rawURL.standardizedFileURL
            removed.remove(url)
            changed.remove(url)
            added.insert(url)
        }
        for rawURL in other.changed {
            let url = rawURL.standardizedFileURL
            removed.remove(url)
            if !added.contains(url) {
                changed.insert(url)
            }
        }
        for rawURL in other.removed {
            let url = rawURL.standardizedFileURL
            added.remove(url)
            changed.remove(url)
            removed.insert(url)
        }
    }

    /// URLs whose bundles must be re-read from disk.
    var urlsToRead: Set<URL> {
        added.union(changed)
    }
}

/// Coalesces bursts of Spotlight update deltas into a single flush after a quiet interval.
final class SpotlightUpdateCoalescer: @unchecked Sendable {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private struct State {
        var pending = SpotlightUpdateDelta()
        var generation: UInt64 = 0
        var sleepTask: Task<Void, Never>?
        var stopped = false
    }

    private let state = MacLockedState(State())
    private let debounceInterval: Duration
    private let sleep: Sleep
    private let onFlush: @Sendable (SpotlightUpdateDelta) async -> Void

    init(
        debounceInterval: Duration = .milliseconds(1500),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        onFlush: @escaping @Sendable (SpotlightUpdateDelta) async -> Void
    ) {
        self.debounceInterval = debounceInterval
        self.sleep = sleep
        self.onFlush = onFlush
    }

    deinit {
        stop()
    }

    func submit(_ delta: SpotlightUpdateDelta) {
        guard !delta.isEmpty else { return }
        let launch: (generation: UInt64, previous: Task<Void, Never>?)? = state.withValue { state in
            guard !state.stopped else { return nil }
            state.pending.merge(delta)
            state.generation += 1
            let generation = state.generation
            let previous = state.sleepTask
            state.sleepTask = nil
            return (generation, previous)
        }
        guard let launch else { return }
        launch.previous?.cancel()
        let generation = launch.generation
        let task = Task { [weak self, sleep, debounceInterval] in
            do {
                try await sleep(debounceInterval)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            let batch = self.state.withValue { state -> SpotlightUpdateDelta? in
                guard !state.stopped, state.generation == generation, !state.pending.isEmpty else {
                    return nil
                }
                let batch = state.pending
                state.pending = SpotlightUpdateDelta()
                state.sleepTask = nil
                return batch
            }
            guard let batch else { return }
            await self.onFlush(batch)
        }
        let cancelled = state.withValue { state -> Bool in
            if state.stopped || state.generation != generation {
                return true
            }
            state.sleepTask = task
            return false
        }
        if cancelled {
            task.cancel()
        }
    }

    func stop() {
        let task = state.withValue { state -> Task<Void, Never>? in
            guard !state.stopped else { return nil }
            state.stopped = true
            state.generation += 1
            state.pending = SpotlightUpdateDelta()
            let task = state.sleepTask
            state.sleepTask = nil
            return task
        }
        task?.cancel()
    }
}

/// Keeps discovered application bundle candidates keyed by standardized URL so
/// Spotlight update deltas only re-read added or changed bundles.
final class SpotlightIncrementalCatalogState: @unchecked Sendable {
    typealias CandidateReader = @Sendable (URL, Int) -> ApplicationBundleCandidate?

    private let lock = NSLock()
    private let roots: [URL]
    private let rootRanksByParentPath: [String: Int]
    private let candidateReader: CandidateReader
    private var candidatesByURL: [URL: ApplicationBundleCandidate] = [:]

    init(
        roots: [URL],
        candidateReader: @escaping CandidateReader
    ) {
        self.roots = roots
        var ranks: [String: Int] = [:]
        for (index, root) in roots.enumerated() {
            let key = root.standardizedFileURL.path
            if ranks[key] == nil {
                ranks[key] = index
            }
        }
        self.rootRanksByParentPath = ranks
        self.candidateReader = candidateReader
    }

    func replace(with candidates: [ApplicationBundleCandidate]) -> [InstalledApp] {
        var next: [URL: ApplicationBundleCandidate] = [:]
        for candidate in candidates {
            let url = candidate.url.standardizedFileURL
            if let existing = next[url] {
                if candidate.sourceRank < existing.sourceRank {
                    next[url] = candidate
                }
            } else {
                next[url] = candidate
            }
        }
        lock.withLock {
            candidatesByURL = next
        }
        return InstalledApplicationFilter.filter(Array(next.values))
    }

    func apply(_ delta: SpotlightUpdateDelta) -> [InstalledApp] {
        let toRead = delta.urlsToRead
        var updated: [URL: ApplicationBundleCandidate?] = [:]
        for url in toRead {
            let standardized = url.standardizedFileURL
            let rank = sourceRank(for: standardized)
            updated[standardized] = candidateReader(standardized, rank)
        }
        let snapshot = lock.withLock { () -> [ApplicationBundleCandidate] in
            for url in delta.removed {
                candidatesByURL.removeValue(forKey: url.standardizedFileURL)
            }
            for (url, candidate) in updated {
                if let candidate {
                    candidatesByURL[url] = candidate
                } else {
                    candidatesByURL.removeValue(forKey: url)
                }
            }
            return Array(candidatesByURL.values)
        }
        return InstalledApplicationFilter.filter(snapshot)
    }

    func sourceRank(for url: URL) -> Int {
        let parent = url.standardizedFileURL.deletingLastPathComponent().standardizedFileURL.path
        return rootRanksByParentPath[parent] ?? roots.count
    }

    func clear() {
        lock.withLock {
            candidatesByURL.removeAll()
        }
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
    }

    private let state = MacLockedState(State())
    private let queue: OperationQueue
    private let startQuery: @Sendable (NSMetadataQuery) -> Bool
    private let observeUpdates: Bool
    private let onDelta: (@Sendable (SpotlightUpdateDelta) -> Void)?
    /// Queue-confined map from live `NSMetadataItem` identity to its last known URL.
    /// Needed because macOS clears `kMDItemURL`/`kMDItemPath` on removed items in
    /// `NSMetadataQueryDidUpdate` notifications.
    private var itemURLs: [ObjectIdentifier: URL] = [:]

    init(
        observeUpdates: Bool = false,
        onDelta: (@Sendable (SpotlightUpdateDelta) -> Void)? = nil,
        startQuery: @escaping @Sendable (NSMetadataQuery) -> Bool = { $0.start() }
    ) {
        let queue = OperationQueue()
        queue.name = "dev.versailles.installed-apps.spotlight"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        self.queue = queue
        self.observeUpdates = observeUpdates
        self.onDelta = onDelta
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
                    let queryReference = SpotlightQueryReference(query)
                    var observers: [NSObjectProtocol] = [
                        center.addObserver(
                            forName: .NSMetadataQueryDidFinishGathering,
                            object: query,
                            queue: self.queue
                        ) { [weak self] _ in
                            self?.recordInitialItems(queryReference.query, generation: generation)
                            self?.finishStart(error: nil, generation: generation)
                        },
                    ]
                    if self.observeUpdates {
                        observers.append(
                            center.addObserver(
                                forName: .NSMetadataQueryDidUpdate,
                                object: query,
                                queue: self.queue
                            ) { [weak self] notification in
                                self?.handleUpdate(notification, query: queryReference.query, generation: generation)
                            }
                        )
                    }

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
                defer { query.enableUpdates() }
                var urls: [URL] = []
                for index in 0..<query.resultCount {
                    guard let item = query.result(at: index) as? NSMetadataItem else { continue }
                    if let url = Self.url(for: item) {
                        if self.observeUpdates {
                            self.itemURLs[ObjectIdentifier(item)] = url
                        }
                        urls.append(url)
                    }
                }
                continuation.resume(returning: Array(Set(urls)))
            }
        }
    }

    func stop() {
        let result = state.withValue { state -> (NSMetadataQuery?, [NSObjectProtocol]) in
            guard !state.stopped else { return (nil, []) }
            state.stopped = true
            state.generation += 1
            let query = state.query
            let observers = state.observers
            state.query = nil
            state.observers = []
            return (query, observers)
        }
        for observer in result.1 {
            NotificationCenter.default.removeObserver(observer)
        }
        finishStart(error: SpotlightQueryError.stopped, generation: nil)
        let reference = result.0.map(SpotlightQueryReference.init)
        queue.addOperation { [weak self] in
            self?.itemURLs.removeAll()
            reference?.query.stop()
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

    private func recordInitialItems(_ query: NSMetadataQuery, generation: UInt64) {
        guard observeUpdates, state.read({ !$0.stopped && $0.generation == generation }) else {
            return
        }
        query.disableUpdates()
        defer { query.enableUpdates() }
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let url = Self.url(for: item) else { continue }
            itemURLs[ObjectIdentifier(item)] = url
        }
    }

    private func handleUpdate(_ notification: Notification, query: NSMetadataQuery, generation: UInt64) {
        guard state.read({ !$0.stopped && $0.generation == generation }) else { return }
        guard let onDelta else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        let delta = extractDelta(from: notification.userInfo)
        guard !delta.isEmpty else { return }
        onDelta(delta)
    }

    private func extractDelta(from userInfo: [AnyHashable: Any]?) -> SpotlightUpdateDelta {
        guard let userInfo else {
            return SpotlightUpdateDelta(requiresFullScan: true)
        }
        var delta = SpotlightUpdateDelta()
        if let added = userInfo[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] {
            for item in added {
                if let url = Self.url(for: item) {
                    itemURLs[ObjectIdentifier(item)] = url
                    delta.added.insert(url)
                } else {
                    delta.requiresFullScan = true
                }
            }
        }
        if let changed = userInfo[NSMetadataQueryUpdateChangedItemsKey] as? [NSMetadataItem] {
            for item in changed {
                let id = ObjectIdentifier(item)
                if let url = Self.url(for: item) ?? itemURLs[id] {
                    itemURLs[id] = url
                    delta.changed.insert(url)
                } else {
                    delta.requiresFullScan = true
                }
            }
        }
        if let removed = userInfo[NSMetadataQueryUpdateRemovedItemsKey] as? [NSMetadataItem] {
            for item in removed {
                let id = ObjectIdentifier(item)
                if let url = itemURLs.removeValue(forKey: id) ?? Self.url(for: item) {
                    delta.removed.insert(url)
                } else {
                    delta.requiresFullScan = true
                }
            }
        }
        return delta
    }

    private static func url(for item: NSMetadataItem) -> URL? {
        if let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL {
            return url.standardizedFileURL
        }
        if let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        return nil
    }
}

final class SpotlightScanSerializer: @unchecked Sendable {
    private let lock = NSLock()
    private var tail: Task<[InstalledApp], Error>?

    func scan(_ body: @escaping @Sendable () async throws -> [InstalledApp]) async throws -> [InstalledApp] {
        // A caller already cancelled must not create the task: it can start before the handler below cancels it.
        try Task.checkCancellation()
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

/// Sources that can be told to look again (panel opened, or a lookup missed).
public protocol InstalledApplicationRefreshing: Sendable {
    func refresh()
}

/// Sources with a quick first answer, before the full scan.
public protocol InstalledApplicationFolderScanning: Sendable {
    func scanFoldersOnly() async throws -> [InstalledApp]
}

/// Folder + Spotlight source. The full list stays local and is filtered by the scanner.
///
/// By default (`liveUpdates: false`), each scan gathers once with a short-lived
/// `NSMetadataQuery` and tears it down right after, so no live Spotlight query (and no
/// `mds` traffic) stays alive while idle. Fresh scans are requested through `refresh()`.
///
/// When `liveUpdates: true` is opted into, a single live query observes
/// `NSMetadataQueryDidUpdate`, coalesces bursts over `debounceInterval`, and incrementally
/// re-reads only added or changed bundles while removing deleted ones directly.
public final class SpotlightInstalledApplicationSource: InstalledApplicationScanSourcing,
    InstalledApplicationRefreshing, InstalledApplicationFolderScanning, @unchecked Sendable
{
    private struct RefreshState {
        var stopped = false
        var liveQuery: SpotlightApplicationQuery?
        var subscribers: [UUID: AsyncStream<[InstalledApp]>.Continuation] = [:]
        var refreshSubscribers: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    static let defaultDebounceInterval: Duration = .milliseconds(1500)

    private let scanner: InstalledApplicationScanner
    private let roots: [URL]
    private let startQuery: @Sendable (NSMetadataQuery) -> Bool
    private let liveUpdates: Bool
    private let serializer = SpotlightScanSerializer()
    private let refreshState = MacLockedState(RefreshState())
    private let incrementalState: SpotlightIncrementalCatalogState
    private var coalescer: SpotlightUpdateCoalescer?

    public init(
        scanner: InstalledApplicationScanner = InstalledApplicationScanner(),
        roots: [URL] = InstalledApplicationScanner.defaultRoots
    ) {
        self.scanner = scanner
        self.roots = roots
        self.startQuery = { $0.start() }
        self.liveUpdates = false
        self.incrementalState = SpotlightIncrementalCatalogState(
            roots: roots,
            candidateReader: { scanner.candidate(at: $0, sourceRank: $1) }
        )
    }

    init(
        scanner: InstalledApplicationScanner,
        roots: [URL],
        liveUpdates: Bool = false,
        debounceInterval: Duration = SpotlightInstalledApplicationSource.defaultDebounceInterval,
        sleep: @escaping SpotlightUpdateCoalescer.Sleep = { try await Task.sleep(for: $0) },
        candidateReader: SpotlightIncrementalCatalogState.CandidateReader? = nil,
        startQuery: @escaping @Sendable (NSMetadataQuery) -> Bool
    ) {
        self.scanner = scanner
        self.roots = roots
        self.liveUpdates = liveUpdates
        self.startQuery = startQuery
        let reader = candidateReader ?? { scanner.candidate(at: $0, sourceRank: $1) }
        self.incrementalState = SpotlightIncrementalCatalogState(
            roots: roots,
            candidateReader: reader
        )
        if liveUpdates {
            self.coalescer = SpotlightUpdateCoalescer(
                debounceInterval: debounceInterval,
                sleep: sleep
            ) { [weak self] delta in
                await self?.flushDelta(delta)
            }
        }
    }

    /// The application folders alone, without waiting for Spotlight, which can take many seconds on a busy Mac.
    public func scanFoldersOnly() async throws -> [InstalledApp] {
        try await scanner.scanFolders(roots: roots, spotlightApps: [])
    }

    public func scan() async throws -> [InstalledApp] {
        let scanner = self.scanner
        let roots = self.roots
        let startQuery = self.startQuery
        let liveUpdates = self.liveUpdates
        let incrementalState = self.incrementalState
        return try await serializer.scan { [weak self] in
            if liveUpdates, let self {
                let query = try await self.ensureLiveQueryStarted()
                try Task.checkCancellation()
                let spotlightApps = await query.applicationURLs()
                try Task.checkCancellation()
                let candidates = try await scanner.scanCandidates(roots: roots, spotlightApps: spotlightApps)
                try Task.checkCancellation()
                return incrementalState.replace(with: candidates)
            }

            // One-shot gather: the query is stopped as soon as the URLs are read.
            let query = SpotlightApplicationQuery(observeUpdates: false, startQuery: startQuery)
            defer { query.stop() }
            try await query.start()
            try Task.checkCancellation()
            let spotlightApps = await query.applicationURLs()
            try Task.checkCancellation()
            let apps = try await scanner.scanFolders(roots: roots, spotlightApps: spotlightApps)
            try Task.checkCancellation()
            return apps
        }
    }

    /// Submits a coalesced update delta directly (used by live queries and tests).
    func submitDelta(_ delta: SpotlightUpdateDelta) {
        coalescer?.submit(delta)
    }

    /// Asks every subscriber to rescan. Coalesces bursts (newest-one buffer).
    public func refresh() {
        let subscribers = refreshState.read { $0.stopped ? [] : Array($0.refreshSubscribers.values) }
        for continuation in subscribers { continuation.yield(()) }
    }

    public func updates() -> AsyncThrowingStream<[InstalledApp], Error> {
        let id = UUID()
        var registeredRefresh: AsyncStream<Void>.Continuation?
        let requests = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { registeredRefresh = $0 }
        var registeredApps: AsyncStream<[InstalledApp]>.Continuation?
        let deltaApps = AsyncStream<[InstalledApp]>(bufferingPolicy: .bufferingNewest(1)) { registeredApps = $0 }
        guard let refreshContinuation = registeredRefresh, let appsContinuation = registeredApps else {
            return AsyncThrowingStream { $0.finish() }
        }
        let accepted = refreshState.withValue { state -> Bool in
            guard !state.stopped else { return false }
            state.refreshSubscribers[id] = refreshContinuation
            state.subscribers[id] = appsContinuation
            return true
        }
        if !accepted {
            refreshContinuation.finish()
            appsContinuation.finish()
        }
        return AsyncThrowingStream { output in
            let refreshTask = Task { [weak self] in
                do {
                    // The monitor subscribes before its initial scan, so a refresh during
                    // that scan stays buffered and triggers a fresh scan here.
                    for await _ in requests {
                        try Task.checkCancellation()
                        guard let self else { break }
                        output.yield(try await self.scan())
                    }
                    output.finish()
                } catch {
                    output.finish(throwing: error)
                }
            }
            let deltaTask = Task {
                for await apps in deltaApps {
                    output.yield(apps)
                }
            }
            output.onTermination = { [weak self] _ in
                refreshTask.cancel()
                deltaTask.cancel()
                refreshContinuation.finish()
                appsContinuation.finish()
                _ = self?.refreshState.withValue {
                    $0.refreshSubscribers.removeValue(forKey: id)
                    $0.subscribers.removeValue(forKey: id)
                }
            }
        }
    }

    public func stop() {
        coalescer?.stop()
        let result = refreshState.withValue {
            state -> (SpotlightApplicationQuery?, [AsyncStream<Void>.Continuation], [AsyncStream<[InstalledApp]>.Continuation]) in
            state.stopped = true
            let query = state.liveQuery
            state.liveQuery = nil
            let refreshAll = Array(state.refreshSubscribers.values)
            let appsAll = Array(state.subscribers.values)
            state.refreshSubscribers = [:]
            state.subscribers = [:]
            return (query, refreshAll, appsAll)
        }
        result.0?.stop()
        incrementalState.clear()
        for continuation in result.1 { continuation.finish() }
        for continuation in result.2 { continuation.finish() }
    }

    private func ensureLiveQueryStarted() async throws -> SpotlightApplicationQuery {
        let query = refreshState.withValue { state -> SpotlightApplicationQuery? in
            guard !state.stopped else { return nil }
            if let existing = state.liveQuery {
                return existing
            }
            let created = SpotlightApplicationQuery(
                observeUpdates: true,
                onDelta: { [weak self] delta in
                    self?.coalescer?.submit(delta)
                },
                startQuery: startQuery
            )
            state.liveQuery = created
            return created
        }
        guard let query else { throw SpotlightQueryError.stopped }
        do {
            try await query.start()
            return query
        } catch {
            let shouldStop = refreshState.withValue { state -> Bool in
                if state.liveQuery === query {
                    state.liveQuery = nil
                    return true
                }
                return false
            }
            if shouldStop { query.stop() }
            throw error
        }
    }

    private func flushDelta(_ delta: SpotlightUpdateDelta) async {
        guard !refreshState.read({ $0.stopped }) else { return }
        let apps: [InstalledApp]
        if delta.requiresFullScan {
            guard let rescanned = try? await scan() else { return }
            apps = rescanned
        } else {
            let incrementalState = self.incrementalState
            guard let updated = try? await serializer.scan({
                incrementalState.apply(delta)
            }) else {
                return
            }
            apps = updated
        }
        let subscribers = refreshState.read { $0.stopped ? [] : Array($0.subscribers.values) }
        for continuation in subscribers {
            continuation.yield(apps)
        }
    }
}
