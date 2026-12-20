import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

@Suite("SpotlightInstalledApplicationSource")
struct SpotlightInstalledApplicationSourceTests {
    @Test(.timeLimit(.minutes(1))) func transientStartFailureCanBeRetried() async throws {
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

    @Test(.timeLimit(.minutes(1))) func serializerRunsScansOneAtATimeInSubmissionOrder() async throws {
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

    @Test(.timeLimit(.minutes(1))) func cancellingQueuedScanSkipsItsBodyAndReleasesNext() async throws {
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
        let cancelled = Task {
            try await serializer.scan {
                events.append("cancelled-ran")
                return []
            }
        }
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

    @Test(.timeLimit(.minutes(1))) func cancellingActiveScanCancelsBodyAndReleasesNext() async throws {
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

    @Test(.timeLimit(.minutes(1))) func cancellingOneStartDoesNotPoisonAnother() async throws {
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
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var values: [String] { lock.withLock { stored } }

    func append(_ event: String) {
        lock.withLock { stored.append(event) }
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
        .appendingPathComponent("vatel-spotlight-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try await body(url)
}

private func makeSpotlightTestApp(at root: URL, name: String, bundleID: String) throws {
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
}
