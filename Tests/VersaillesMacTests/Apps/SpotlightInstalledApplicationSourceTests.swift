import AppKit
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

@Suite("SpotlightInstalledApplicationSource", .timeLimit(.minutes(5)))
struct SpotlightInstalledApplicationSourceTests {
    @Test(.timeLimit(.minutes(2))) func transientStartFailureCanBeRetried() async throws {
        try await withTemporarySpotlightDirectory { root in
            let applications = root.appendingPathComponent("Applications", isDirectory: true)
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            try makeSpotlightTestApp(at: applications, name: "Example", bundleID: "test.example")

            let attempts = LockedAttempts()
            let source = SpotlightInstalledApplicationSource(
                scanner: InstalledApplicationScanner(),
                roots: [applications],
                startQuery: { query in
                    attempts.increment()
                    if attempts.value == 1 { return false }
                    return query.start()
                }
            )
            defer { source.stop() }

            do {
                _ = try await source.scan()
                Issue.record("Expected the injected first start to fail")
            } catch {
                // Expected transient failure.
            }
            let apps = try await source.scan()
            #expect(attempts.value >= 2)
            #expect(apps.contains { $0.bundleID == "test.example" })
        }
    }

    @Test(.timeLimit(.minutes(5))) func everyScanUsesAShortLivedQueryAndRefreshTriggersRescan() async throws {
        let attempts = LockedAttempts()
        let source = SpotlightInstalledApplicationSource(
            scanner: InstalledApplicationScanner(), roots: [],
            startQuery: { query in attempts.increment(); return finishGatheringAtOnce(query) })
        defer { source.stop() }
        var updates = source.updates().makeAsyncIterator()
        _ = try await source.scan()
        #expect(attempts.value == 1)
        // Nothing live: no rescan happens until someone asks for one.
        try await Task.sleep(for: .milliseconds(300))
        #expect(attempts.value == 1)
        source.refresh()
        _ = try await updates.next()
        #expect(attempts.value == 2)
    }

    @Test(.timeLimit(.minutes(5))) func serializerRunsScansOneAtATimeInSubmissionOrder() async throws {
        let serializer = SpotlightScanSerializer()
        let gate = SerializerTestGate()
        let events = LockedEvents()

        let first = Task {
            try await serializer.scan {
                await gate.markFirstStarted()
                await gate.waitUntilOpen()
                events.append("first-end")
                return []
            }
        }
        await gate.waitUntilFirstStarted()
        let second = Task {
            try await serializer.scan {
                events.append("second-end")
                return []
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(events.values.isEmpty)
        await gate.open()
        _ = try await (first.value, second.value)
        #expect(events.values == ["first-end", "second-end"])
    }

    @available(macOS 15, *)
    @Test(.timeLimit(.minutes(5))) func cancellingQueuedScanSkipsItsBodyAndReleasesNext() async throws {
        let executor = OneJobAtATimeExecutor()
        let serializer = SpotlightScanSerializer()
        let gate = SerializerTestGate()
        let events = LockedEvents()

        let first = Task {
            try await serializer.scan {
                await gate.markFirstStarted()
                await gate.waitUntilOpen()
                return []
            }
        }
        await gate.waitUntilFirstStarted()
        let cancelled = Task(executorPreference: executor) {
            try await serializer.scan {
                events.append("cancelled-ran")
                return []
            }
        }
        // Cancelled any earlier, it could still be on its way into the queue.
        await executor.waitForQueuedJobs()
        let last = Task {
            try await serializer.scan {
                events.append("last-ran")
                return []
            }
        }
        cancelled.cancel()
        await gate.open()
        _ = try await first.value
        _ = try? await cancelled.value
        _ = try await last.value
        #expect(events.values == ["last-ran"])
    }

    @available(macOS 15, *)
    @Test(.timeLimit(.minutes(5))) func alreadyCancelledScanIsRefusedWithoutQueueing() async throws {
        let executor = OneJobAtATimeExecutor()
        let serializer = SpotlightScanSerializer()
        let gate = SerializerTestGate()
        let events = LockedEvents()

        let first = Task {
            try await serializer.scan {
                await gate.markFirstStarted()
                await gate.waitUntilOpen()
                return []
            }
        }
        await gate.waitUntilFirstStarted()
        let late = Task(executorPreference: executor) {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await serializer.scan {
                    events.append("late-ran")
                    return []
                }
            } catch {
                events.append("late-refused")
            }
        }
        await executor.waitForQueuedJobs()
        // Refused with the read ahead still running: nothing of this scan is left to start later.
        #expect(events.values == ["late-refused"])
        await gate.open()
        _ = try await first.value
        await late.value
        #expect(events.values == ["late-refused"])
    }

    @Test(.timeLimit(.minutes(5))) func cancellingActiveScanCancelsBodyAndReleasesNext() async throws {
        let serializer = SpotlightScanSerializer()
        let gate = SerializerTestGate()
        let events = LockedEvents()

        let first = Task {
            try await serializer.scan {
                await gate.markFirstStarted()
                try await withTaskCancellationHandler {
                    await gate.waitUntilOpen()
                    try Task.checkCancellation()
                } onCancel: {
                    Task { await gate.markCancelled() }
                }
                events.append("first-ran")
                return []
            }
        }
        await gate.waitUntilFirstStarted()
        let second = Task {
            try await serializer.scan {
                events.append("second-ran")
                return []
            }
        }
        first.cancel()
        await gate.waitUntilCancelled()
        await gate.open()
        _ = try? await first.value
        _ = try await second.value
        #expect(events.values == ["second-ran"])
    }

    @Test(.timeLimit(.minutes(2))) func cancellingOneStartDoesNotPoisonAnother() async throws {
        let attempts = LockedAttempts()
        let source = SpotlightInstalledApplicationSource(
            scanner: InstalledApplicationScanner(),
            roots: [],
            startQuery: { query in
                attempts.increment()
                return query.start()
            }
        )
        defer { source.stop() }

        let first = Task { try await source.scan() }
        let second = Task { try await source.scan() }
        first.cancel()
        _ = try? await first.value
        _ = try await second.value
        #expect(attempts.value >= 1)
    }

    @Test(.timeLimit(.minutes(5))) func burstOfUpdatesCoalescesIntoSingleFlushUsingInjectableClock() async {
        let clock = VirtualSpotlightClock()
        let flushed = LockedDeltas()
        let coalescer = SpotlightUpdateCoalescer(
            debounceInterval: .milliseconds(1500),
            sleep: clock.sleep,
            onFlush: { delta in
                flushed.append(delta)
            }
        )
        defer { coalescer.stop() }

        let a = URL(fileURLWithPath: "/Applications/A.app")
        let b = URL(fileURLWithPath: "/Applications/B.app")
        let c = URL(fileURLWithPath: "/Applications/C.app")

        coalescer.submit(SpotlightUpdateDelta(added: [a]))
        await clock.waitUntilPending(count: 1)

        coalescer.submit(SpotlightUpdateDelta(changed: [b]))
        await clock.waitUntilPending(count: 1)

        coalescer.submit(SpotlightUpdateDelta(removed: [c]))
        await clock.waitUntilPending(count: 1)

        #expect(flushed.values.isEmpty)
        #expect(clock.recordedDurations.allSatisfy { $0 == .milliseconds(1500) })

        await clock.advanceAll()
        await flushed.waitUntilCount(1)

        #expect(flushed.values.count == 1)
        let batch = flushed.values[0]
        #expect(batch.added == [a.standardizedFileURL])
        #expect(batch.changed == [b.standardizedFileURL])
        #expect(batch.removed == [c.standardizedFileURL])
    }

    @Test(.timeLimit(.minutes(5))) func coalescingOppositeUpdatesSkipsReadingDeletedAddedBundle() async {
        let clock = VirtualSpotlightClock()
        let flushed = LockedDeltas()
        let coalescer = SpotlightUpdateCoalescer(
            debounceInterval: .milliseconds(1500),
            sleep: clock.sleep,
            onFlush: { flushed.append($0) }
        )
        defer { coalescer.stop() }

        let temp = URL(fileURLWithPath: "/Applications/Temp.app")
        let revived = URL(fileURLWithPath: "/Applications/Revived.app")

        coalescer.submit(SpotlightUpdateDelta(added: [temp], removed: [revived]))
        await clock.waitUntilPending(count: 1)
        coalescer.submit(SpotlightUpdateDelta(added: [revived], removed: [temp]))
        await clock.waitUntilPending(count: 1)

        await clock.advanceAll()
        await flushed.waitUntilCount(1)

        let batch = flushed.values[0]
        #expect(batch.urlsToRead == [revived.standardizedFileURL])
        #expect(batch.removed == [temp.standardizedFileURL])
    }

    @Test(.timeLimit(.minutes(5))) func stoppingCoalescerCancelsPendingFlush() async {
        let clock = VirtualSpotlightClock()
        let flushed = LockedDeltas()
        let coalescer = SpotlightUpdateCoalescer(
            debounceInterval: .milliseconds(1500),
            sleep: clock.sleep,
            onFlush: { flushed.append($0) }
        )

        coalescer.submit(SpotlightUpdateDelta(added: [URL(fileURLWithPath: "/Applications/A.app")]))
        await clock.waitUntilPending(count: 1)
        coalescer.stop()
        await clock.waitUntilCancelled(atLeast: 1)
        #expect(flushed.values.isEmpty)
    }

    @Test(.timeLimit(.minutes(5))) func deltaReloadsOnlyChangedAndAddedItemsAndRemovesDeletedItem() async throws {
        try await withTemporarySpotlightDirectory { root in
            let applications = root.appendingPathComponent("Applications", isDirectory: true)
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            let appA = try makeSpotlightTestApp(at: applications, name: "Alpha", bundleID: "test.alpha")
            let appB = try makeSpotlightTestApp(at: applications, name: "Beta", bundleID: "test.beta")

            let clock = VirtualSpotlightClock()
            let readURLs = LockedURLs()
            let scanner = InstalledApplicationScanner()
            let source = SpotlightInstalledApplicationSource(
                scanner: scanner,
                roots: [applications],
                liveUpdates: true,
                debounceInterval: .milliseconds(1500),
                sleep: clock.sleep,
                candidateReader: { url, rank in
                    readURLs.append(url.standardizedFileURL)
                    return scanner.candidate(at: url, sourceRank: rank)
                },
                startQuery: finishGatheringAtOnce
            )
            defer { source.stop() }

            let initial = try await source.scan()
            let initialIDs = Set(initial.map(\.bundleID))
            #expect(initialIDs.isSuperset(of: ["test.alpha", "test.beta"]))
            #expect(readURLs.values.isEmpty)

            var updates = source.updates().makeAsyncIterator()

            // Add Gamma and update Alpha in a burst; Beta must NOT be re-read.
            let appC = try makeSpotlightTestApp(at: applications, name: "Gamma", bundleID: "test.gamma")
            let updatedAlphaPlist: [String: Any] = [
                "CFBundleName": "Alpha Two",
                "CFBundleIdentifier": "test.alpha",
                "CFBundlePackageType": "APPL",
            ]
            let alphaData = try PropertyListSerialization.data(fromPropertyList: updatedAlphaPlist, format: .xml, options: 0)
            try alphaData.write(to: appA.appendingPathComponent("Contents/Info.plist"))

            source.submitDelta(SpotlightUpdateDelta(added: [appC]))
            await clock.waitUntilPending(count: 1)
            source.submitDelta(SpotlightUpdateDelta(changed: [appA]))
            await clock.waitUntilPending(count: 1)
            await clock.advanceAll()

            let afterAddChange = try #require(await updates.next())
            let afterAddChangeIDs = Set(afterAddChange.map(\.bundleID))
            #expect(afterAddChangeIDs.isSuperset(of: ["test.alpha", "test.beta", "test.gamma"]))
            #expect(afterAddChange.first { $0.bundleID == "test.alpha" }?.displayName == "Alpha Two")
            // Scope the check to our temporary root so unrelated live Spotlight updates
            // from the host OS (e.g., Chrome auto-updates) cannot flake the assertion.
            let testRootReads = Set(readURLs.values.filter { $0.path.hasPrefix(applications.standardizedFileURL.path) })
            #expect(testRootReads == [appA.standardizedFileURL, appC.standardizedFileURL])
            #expect(!readURLs.values.contains(appB.standardizedFileURL))

            // Remove Beta: must drop Beta from the catalog with zero disk reads in our root.
            readURLs.reset()
            source.submitDelta(SpotlightUpdateDelta(removed: [appB]))
            await clock.waitUntilPending(count: 1)
            await clock.advanceAll()

            let afterRemove = try #require(await updates.next())
            let afterRemoveIDs = Set(afterRemove.map(\.bundleID))
            #expect(afterRemoveIDs.isSuperset(of: ["test.alpha", "test.gamma"]))
            #expect(!afterRemoveIDs.contains("test.beta"))
            let removeRootReads = readURLs.values.filter { $0.path.hasPrefix(applications.standardizedFileURL.path) }
            #expect(removeRootReads.isEmpty)
        }
    }

    @Test func incrementalStateReadsOnlyAddedAndChangedURLsAndRemovesDeleted() {
        let root = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let alpha = root.appendingPathComponent("Alpha.app")
        let beta = root.appendingPathComponent("Beta.app")
        let gamma = root.appendingPathComponent("Gamma.app")
        let readURLs = LockedURLs()

        let state = SpotlightIncrementalCatalogState(
            roots: [root],
            candidateReader: { url, rank in
                readURLs.append(url)
                if url == alpha.standardizedFileURL {
                    return ApplicationBundleCandidate(
                        url: url,
                        displayName: "Alpha Two",
                        bundleID: "test.alpha",
                        isNestedInApplication: false,
                        isBackgroundOnly: false,
                        isUIElement: false,
                        sourceRank: rank
                    )
                }
                if url == gamma.standardizedFileURL {
                    return ApplicationBundleCandidate(
                        url: url,
                        displayName: "Gamma",
                        bundleID: "test.gamma",
                        isNestedInApplication: false,
                        isBackgroundOnly: false,
                        isUIElement: false,
                        sourceRank: rank
                    )
                }
                return nil
            }
        )

        _ = state.replace(with: [
            ApplicationBundleCandidate(
                url: alpha,
                displayName: "Alpha",
                bundleID: "test.alpha",
                isNestedInApplication: false,
                isBackgroundOnly: false,
                isUIElement: false,
                sourceRank: 0
            ),
            ApplicationBundleCandidate(
                url: beta,
                displayName: "Beta",
                bundleID: "test.beta",
                isNestedInApplication: false,
                isBackgroundOnly: false,
                isUIElement: false,
                sourceRank: 0
            ),
        ])
        #expect(readURLs.values.isEmpty)

        let afterDelta = state.apply(SpotlightUpdateDelta(added: [gamma], changed: [alpha], removed: [beta]))
        #expect(Set(readURLs.values) == [alpha.standardizedFileURL, gamma.standardizedFileURL])
        #expect(Set(afterDelta.map(\.bundleID)) == ["test.alpha", "test.gamma"])
        #expect(afterDelta.first { $0.bundleID == "test.alpha" }?.displayName == "Alpha Two")
    }

    @Test func removingHigherPrecedenceCopyPromotesLowerPrecedenceCopyWithoutReadingDisk() throws {
        let primary = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let secondary = URL(fileURLWithPath: "/Users/test/Applications", isDirectory: true)
        let primaryApp = primary.appendingPathComponent("Browser.app")
        let secondaryApp = secondary.appendingPathComponent("Browser.app")
        let readURLs = LockedURLs()
        let state = SpotlightIncrementalCatalogState(
            roots: [primary, secondary],
            candidateReader: { url, _ in
                readURLs.append(url)
                return nil
            }
        )

        let initial = state.replace(with: [
            ApplicationBundleCandidate(
                url: primaryApp,
                displayName: "Browser",
                bundleID: "test.browser",
                isNestedInApplication: false,
                isBackgroundOnly: false,
                isUIElement: false,
                sourceRank: 0
            ),
            ApplicationBundleCandidate(
                url: secondaryApp,
                displayName: "Browser",
                bundleID: "test.browser",
                isNestedInApplication: false,
                isBackgroundOnly: false,
                isUIElement: false,
                sourceRank: 1
            ),
        ])
        #expect(initial.first?.path == primaryApp.standardizedFileURL.path)

        let afterRemoval = state.apply(SpotlightUpdateDelta(removed: [primaryApp]))
        #expect(afterRemoval.first?.path == secondaryApp.standardizedFileURL.path)
        #expect(readURLs.values.isEmpty)
    }

    @Test(.timeLimit(.minutes(5))) func unresolvedRemovalDeltaTriggersFullRescan() async throws {
        try await withTemporarySpotlightDirectory { root in
            let applications = root.appendingPathComponent("Applications", isDirectory: true)
            try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
            try makeSpotlightTestApp(at: applications, name: "Initial", bundleID: "test.initial")

            let clock = VirtualSpotlightClock()
            let attempts = LockedAttempts()
            let source = SpotlightInstalledApplicationSource(
                scanner: InstalledApplicationScanner(),
                roots: [applications],
                liveUpdates: true,
                debounceInterval: .milliseconds(1500),
                sleep: clock.sleep,
                startQuery: { query in
                    attempts.increment()
                    return finishGatheringAtOnce(query)
                }
            )
            defer { source.stop() }

            _ = try await source.scan()
            #expect(attempts.value == 1)

            var updates = source.updates().makeAsyncIterator()
            try makeSpotlightTestApp(at: applications, name: "Rescanned", bundleID: "test.rescanned")
            source.submitDelta(SpotlightUpdateDelta(requiresFullScan: true))
            await clock.waitUntilPending(count: 1)
            await clock.advanceAll()

            let refreshed = try #require(await updates.next())
            #expect(Set(refreshed.map(\.bundleID)).isSuperset(of: ["test.initial", "test.rescanned"]))
        }
    }
}

/// Tells the source at once that gathering finished, by the query's own notification, so the test does not wait for
/// the Mac's Spotlight. The query is never started and finds nothing: the temporary apps come from the folder scan.
private func finishGatheringAtOnce(_ query: NSMetadataQuery) -> Bool {
    NotificationCenter.default.post(name: .NSMetadataQueryDidFinishGathering, object: query)
    return true
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var values: [String] { lock.withLock { stored } }

    func append(_ event: String) {
        lock.withLock { stored.append(event) }
    }
}

/// Runs one job at a time, in order. A block queued behind a task's first job therefore runs once that task
/// has finished or suspended, which tells a test how far it got without waiting on the clock.
@available(macOS 15, *)
private final class OneJobAtATimeExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "spotlight-serializer-test")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }

    func waitForQueuedJobs() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }
}

private actor SerializerTestGate {
    private var firstStarted = false
    private var cancelled = false
    private var isOpen = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []
    private var openWaiters: [CheckedContinuation<Void, Never>] = []

    func markFirstStarted() {
        firstStarted = true
        let current = startWaiters
        startWaiters = []
        for waiter in current { waiter.resume() }
    }

    func waitUntilFirstStarted() async {
        if firstStarted { return }
        await withCheckedContinuation { startWaiters.append($0) }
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

private final class LockedAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private func withTemporarySpotlightDirectory(_ body: (URL) async throws -> Void) async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("apps-spotlight-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try await body(url)
}

@discardableResult
private func makeSpotlightTestApp(at root: URL, name: String, bundleID: String) throws -> URL {
    let app = root.appendingPathComponent("\(name).app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleName": name,
        "CFBundleIdentifier": bundleID,
        "CFBundlePackageType": "APPL",
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return app
}

private final class VirtualSpotlightClock: @unchecked Sendable {
    private struct Pending {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var pending: [Pending] = []
    private var durations: [Duration] = []
    private var cancelledCount = 0
    private var pendingWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var cancelWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var recordedDurations: [Duration] {
        lock.withLock { durations }
    }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    durations.append(duration)
                    pending.append(Pending(id: id, continuation: continuation))
                    let ready = pendingWaiters.filter { pending.count >= $0.count }.map(\.continuation)
                    pendingWaiters.removeAll { pending.count >= $0.count }
                    return ready
                }
                for waiter in ready { waiter.resume() }
            }
        } onCancel: {
            let (removed, ready) = lock.withLock { () -> (Pending?, [CheckedContinuation<Void, Never>]) in
                guard let index = pending.firstIndex(where: { $0.id == id }) else {
                    return (nil, [])
                }
                let item = pending.remove(at: index)
                cancelledCount += 1
                let ready = cancelWaiters.filter { cancelledCount >= $0.count }.map(\.continuation)
                cancelWaiters.removeAll { cancelledCount >= $0.count }
                return (item, ready)
            }
            removed?.continuation.resume(throwing: CancellationError())
            for waiter in ready { waiter.resume() }
        }
    }

    func waitUntilPending(count: Int) async {
        let alreadySatisfied = lock.withLock { pending.count >= count }
        if alreadySatisfied { return }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if pending.count >= count { return true }
                pendingWaiters.append((count, continuation))
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func waitUntilCancelled(atLeast count: Int) async {
        let alreadySatisfied = lock.withLock { cancelledCount >= count }
        if alreadySatisfied { return }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if cancelledCount >= count { return true }
                cancelWaiters.append((count, continuation))
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func advanceAll() async {
        let items = lock.withLock { () -> [Pending] in
            let items = pending
            pending.removeAll()
            return items
        }
        for item in items {
            item.continuation.resume()
        }
        await Task.yield()
    }
}

private final class LockedDeltas: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SpotlightUpdateDelta] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    var values: [SpotlightUpdateDelta] {
        lock.withLock { stored }
    }

    func append(_ delta: SpotlightUpdateDelta) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            stored.append(delta)
            let ready = waiters.filter { stored.count >= $0.count }.map(\.continuation)
            waiters.removeAll { stored.count >= $0.count }
            return ready
        }
        for waiter in ready { waiter.resume() }
    }

    func waitUntilCount(_ count: Int) async {
        let alreadySatisfied = lock.withLock { stored.count >= count }
        if alreadySatisfied { return }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if stored.count >= count { return true }
                waiters.append((count, continuation))
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []

    var values: [URL] {
        lock.withLock { stored }
    }

    func append(_ url: URL) {
        lock.withLock { stored.append(url) }
    }

    func reset() {
        lock.withLock { stored.removeAll() }
    }
}

@Suite("InstalledApplicationIconLoader cache")
@MainActor
struct InstalledApplicationIconCacheTests {
    @Test func cacheIsBoundedByCount() {
        #expect(InstalledApplicationIconLoader.cacheCountLimit > 0)
        #expect(InstalledApplicationIconLoader.cacheTotalCostLimit > 0)
        let loader = InstalledApplicationIconLoader()
        let app = InstalledApp(displayName: "Finder", bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")
        let icon = loader.icon(for: app)
        #expect(icon != nil)
        #expect(loader.cachedIcon(for: app) != nil)
        if let icon {
            #expect(InstalledApplicationIconLoader.estimatedCost(of: icon) < InstalledApplicationIconLoader.cacheTotalCostLimit)
        }
        loader.removeIcon(for: app)
        #expect(loader.cachedIcon(for: app) == nil)
    }

    @Test func countLimitEvictsEntries() {
        let limit = 3
        let loader = InstalledApplicationIconLoader(
            countLimit: limit,
            totalCostLimit: 1024 * 1024,
            iconProvider: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            costEstimator: { _ in 10 }
        )
        let apps = (0..<20).map {
            InstalledApp(displayName: "App\($0)", bundleID: "test.app\($0)", path: "/Applications/App\($0).app")
        }
        for app in apps {
            _ = loader.icon(for: app)
        }
        let retained = apps.filter { loader.cachedIcon(for: $0) != nil }.count
        #expect(retained <= limit)
    }

    @Test func totalCostLimitEvictsEntries() {
        let loader = InstalledApplicationIconLoader(
            countLimit: 100,
            totalCostLimit: 300,
            iconProvider: { _ in NSImage(size: NSSize(width: 16, height: 16)) },
            costEstimator: { _ in 100 }
        )
        let apps = (0..<20).map {
            InstalledApp(displayName: "CostApp\($0)", bundleID: "test.cost\($0)", path: "/Applications/CostApp\($0).app")
        }
        for app in apps {
            _ = loader.icon(for: app)
        }
        let retained = apps.filter { loader.cachedIcon(for: $0) != nil }.count
        #expect(retained <= 3)
    }

    @Test func memoryPressureClearsAllCachedIcons() {
        let loader = InstalledApplicationIconLoader(
            countLimit: 16,
            totalCostLimit: 1024 * 1024,
            iconProvider: { _ in NSImage(size: NSSize(width: 32, height: 32)) },
            costEstimator: { _ in 64 }
        )
        let apps = (0..<5).map {
            InstalledApp(displayName: "MemApp\($0)", bundleID: "test.mem\($0)", path: "/Applications/MemApp\($0).app")
        }
        for app in apps {
            _ = loader.icon(for: app)
        }
        #expect(apps.allSatisfy { loader.cachedIcon(for: $0) != nil })

        loader.handleMemoryPressure()
        #expect(apps.allSatisfy { loader.cachedIcon(for: $0) == nil })
    }

    @Test func estimatedCostUsesBitmapBytesWhenPresentAndLogicalAreaOtherwise() throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 128,
            bitsPerPixel: 32
        ))
        let bitmapImage = NSImage(size: NSSize(width: 32, height: 32))
        bitmapImage.addRepresentation(bitmap)
        #expect(InstalledApplicationIconLoader.estimatedCost(of: bitmapImage) == 128 * 32)

        let logicalImage = NSImage(size: NSSize(width: 32, height: 32))
        #expect(InstalledApplicationIconLoader.estimatedCost(of: logicalImage) == 32 * 32 * 4)
    }
}
