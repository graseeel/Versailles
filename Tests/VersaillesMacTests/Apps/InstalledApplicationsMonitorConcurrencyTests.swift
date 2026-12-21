import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

@Suite("InstalledApplicationsMonitorConcurrency")
struct InstalledApplicationsMonitorConcurrencyTests {
    private let first = InstalledApp(displayName: "First", bundleID: "test.first", path: "/tmp/First.app")
    private let late = InstalledApp(displayName: "Late", bundleID: "test.late", path: "/tmp/Late.app")

    @Test(.timeLimit(.minutes(1))) func concurrentStartsShareOneUpdateSubscription() async {
        let source = BlockingScanSource(apps: [first])
        let catalog = InstalledAppsCatalog()
        let monitor = InstalledApplicationsMonitor(catalog: catalog, source: source)
        let stream = catalog.updates()
        let received = Task {
            var snapshots: [[InstalledApp]] = []
            for await snapshot in stream {
                snapshots.append(snapshot)
                if !snapshot.isEmpty { break }
            }
            return snapshots
        }

        async let firstStart: Void = monitor.start()
        async let secondStart: Void = monitor.start()
        await source.waitUntilSubscribed()
        await source.waitUntilScanStarted()
        _ = await (firstStart, secondStart)
        source.openScan()

        #expect(await received.value == [[], [first]])
        #expect(await source.scanCount == 1)
        #expect(await source.subscriptionCount == 1)
        await monitor.stop()
    }

    @Test(.timeLimit(.minutes(1))) func monitorRestartsAfterScanFailureAndClearsError() async throws {
        let source = FailOnceScanSource(apps: [first])
        let catalog = InstalledAppsCatalog()
        let monitor = InstalledApplicationsMonitor(catalog: catalog, source: source)

        await monitor.start()
        try await waitUntil { await monitor.lastError != nil }
        #expect(catalog.snapshot().isEmpty)

        await monitor.start()
        try await waitUntil { catalog.snapshot() == [first] }
        #expect(await monitor.lastError == nil)
        #expect(await source.scanCount == 2)
        await monitor.stop()
    }

    @Test(.timeLimit(.minutes(1))) func staleTaskCannotPublishAfterStopAndRestart() async {
        let oldSource = BlockingScanSource(apps: [late])
        let newSource = BlockingScanSource(apps: [first])
        let catalog = InstalledAppsCatalog()
        let oldMonitor = InstalledApplicationsMonitor(catalog: catalog, source: oldSource)

        async let oldStart: Void = oldMonitor.start()
        await oldSource.waitUntilScanStarted()
        async let oldStop: Void = oldMonitor.stop()
        await oldSource.waitUntilCancelled()

        let newMonitor = InstalledApplicationsMonitor(catalog: catalog, source: newSource)
        async let newStart: Void = newMonitor.start()
        await newSource.waitUntilSubscribed()
        await newSource.waitUntilScanStarted()
        newSource.openScan()
        _ = await newStart
        try? await waitUntil { catalog.snapshot() == [first] }

        oldSource.openScan()
        _ = await (oldStart, oldStop)
        #expect(catalog.snapshot() == [first])
        await newMonitor.stop()
    }

    @Test(.timeLimit(.minutes(1))) func stopDuringInitialScanPreventsLatePublication() async {
        let source = BlockingScanSource(apps: [late])
        let catalog = InstalledAppsCatalog()
        let monitor = InstalledApplicationsMonitor(catalog: catalog, source: source)

        async let start: Void = monitor.start()
        await source.waitUntilScanStarted()
        async let stop: Void = monitor.stop()
        await source.waitUntilCancelled()
        source.openScan()
        _ = await (start, stop)

        #expect(catalog.snapshot().isEmpty)
        #expect(await source.subscriptionCount == 1)
    }
}

private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    if await condition() { return }
    Issue.record("Condition was not met before timeout")
}

private final class FailOnceScanSource: InstalledApplicationScanSourcing, @unchecked Sendable {
    private enum TestError: Error { case failed }
    private let apps: [InstalledApp]
    private let lock = NSLock()
    private var scans = 0

    init(apps: [InstalledApp]) {
        self.apps = apps
    }

    var scanCount: Int {
        get async { lock.withLock { scans } }
    }

    func scan() async throws -> [InstalledApp] {
        let shouldFail = lock.withLock { () -> Bool in
            scans += 1
            return scans == 1
        }
        if shouldFail { throw TestError.failed }
        return apps
    }

    func updates() -> AsyncThrowingStream<[InstalledApp], Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(apps)
            continuation.finish()
        }
    }
}

private actor ScanGate {
    private var started = false
    private var subscribed = false
    private var cancelled = false
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var subscriptionWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func markStarted() {
        started = true
        let current = waiters
        waiters = []
        for waiter in current { waiter.resume() }
    }

    func waitUntilSubscribed() async {
        if subscribed { return }
        await withCheckedContinuation { subscriptionWaiters.append($0) }
    }

    func markSubscribed() {
        subscribed = true
        let current = subscriptionWaiters
        subscriptionWaiters = []
        for waiter in current { waiter.resume() }
    }

    func waitUntilCancelled() async {
        if cancelled { return }
        await withCheckedContinuation { cancellationWaiters.append($0) }
    }

    func markCancelled() {
        cancelled = true
        let current = cancellationWaiters
        cancellationWaiters = []
        for waiter in current { waiter.resume() }
    }

    func waitUntilOpen() async {
        if isOpen { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    func open() {
        isOpen = true
        let current = openWaiters
        openWaiters = []
        for waiter in current { waiter.resume() }
    }
}

private final class BlockingScanSource: InstalledApplicationScanSourcing, @unchecked Sendable {
    private let apps: [InstalledApp]
    private let gate = ScanGate()
    private let lock = NSLock()
    private var scans = 0
    private var subscriptions = 0

    init(apps: [InstalledApp]) {
        self.apps = apps
    }

    var scanCount: Int {
        get async { lock.withLock { scans } }
    }

    var subscriptionCount: Int {
        get async { lock.withLock { subscriptions } }
    }

    func scan() async throws -> [InstalledApp] {
        lock.withLock { scans += 1 }
        await gate.markStarted()
        try await withTaskCancellationHandler {
            await gate.waitUntilOpen()
            try Task.checkCancellation()
        } onCancel: {
            Task { await gate.markCancelled() }
        }
        return apps
    }

    func updates() -> AsyncThrowingStream<[InstalledApp], Error> {
        lock.withLock { subscriptions += 1 }
        return AsyncThrowingStream { continuation in
            continuation.yield(self.apps)
            Task { await self.gate.markSubscribed() }
        }
    }

    func waitUntilScanStarted() async {
        await gate.waitUntilStarted()
    }

    func waitUntilSubscribed() async {
        await gate.waitUntilSubscribed()
    }

    func waitUntilCancelled() async {
        await gate.waitUntilCancelled()
    }

    func openScan() {
        Task { await gate.open() }
    }
}
