import AppKit
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

@Suite("InstalledApplicationScanner")
struct InstalledApplicationScannerTests {
    @Test func scansFakeFoldersAndFiltersNestedBackgroundAndDuplicateApps() async throws {
        try await withTemporaryDirectory { root in
            let applications = try makeDirectory(root, "Applications")
            let utilities = try makeDirectory(root, "System/Applications/Utilities")
            let userApplications = try makeDirectory(root, "Home/Applications")
            let safari = try makeApp(applications, "Safari", "com.apple.Safari")
            try makeApp(applications, "Google Chrome", "com.google.Chrome")
            try makeApp(utilities, "Terminal", "com.apple.Terminal")
            try makeApp(userApplications, "Safari", "com.apple.Safari")
            let nested = safari.appendingPathComponent("Contents/Helpers", isDirectory: true)
            let nestedApp = try makeApp(nested, "Helper", "test.helper")
            try makeApp(applications, "Background Agent", "test.agent", backgroundOnly: true)
            try makeApp(applications, "Menu Bar Agent", "test.menu", uiElement: true)
            FileManager.default.createFile(atPath: applications.appendingPathComponent("notes.txt").path, contents: Data())

            let scanner = InstalledApplicationScanner()
            let apps = try await scanner.scanFolders(
                roots: [applications, utilities, userApplications],
                spotlightApps: [nestedApp]
            )

            #expect(Set(apps.map(\.bundleID)) == ["com.apple.Safari", "com.google.Chrome", "com.apple.Terminal"])
            #expect(apps.allSatisfy { !$0.path.contains("Helper") && !$0.path.contains("Agent") })
            let selectedSafari = try #require(apps.first { $0.bundleID == "com.apple.Safari" })
            #expect(selectedSafari.path == safari.path)
            #expect(apps.allSatisfy { $0.path.hasSuffix(".app") })
        }
    }

    @Test func spotlightAddsApplicationsOutsideStandardFolders() async throws {
        try await withTemporaryDirectory { root in
            let standard = try makeDirectory(root, "Applications")
            let elsewhere = try makeDirectory(root, "Developer/Tools")
            let standardApp = try makeApp(standard, "Safari", "com.apple.Safari")
            let external = try makeApp(elsewhere, "Orbital", "test.orbital")

            let scanner = InstalledApplicationScanner()
            let apps = try await scanner.scanFolders(roots: [standard], spotlightApps: [external])
            #expect(Set(apps.map(\.bundleID)) == ["com.apple.Safari", "test.orbital"])
            #expect(apps.first { $0.bundleID == "com.apple.Safari" }?.path == standardApp.path)
        }
    }

    @Test func missingIconDropsAnAppOnlyInsideTheSystemFolders() async throws {
        try await withTemporaryDirectory { root in
            let applications = try makeDirectory(root, "Applications")
            // Stands in for /System/Library/CoreServices: the real folder is never touched.
            let coreServices = try makeDirectory(root, "System/Library/CoreServices")
            let nested = try makeDirectory(root, "System/Library/CoreServices/Sub")
            let privateFrameworks = try makeDirectory(root, "System/Library/PrivateFrameworks")
            try makeApp(applications, "Orbital", "test.orbital")
            try makeApp(applications, "Agent", "test.agent", backgroundOnly: true)
            try makeApp(applications, "Menu", "test.menu", uiElement: true)
            try makeApp(coreServices, "Helper", "test.helper")
            try makeApp(nested, "Deep Helper", "test.deep")
            try makeApp(privateFrameworks, "Private Helper", "test.private")
            try makeApp(coreServices, "Finder", "test.finder", icon: true)
            let outside = try makeApp(root, "Elsewhere", "test.elsewhere")

            let scanner = InstalledApplicationScanner(iconRequiredRoots: [
                coreServices.standardizedFileURL.path,
                privateFrameworks.standardizedFileURL.path,
            ])
            let apps = try await scanner.scanFolders(
                roots: [applications, coreServices, nested, privateFrameworks],
                spotlightApps: [outside]
            )
            #expect(Set(apps.map(\.bundleID)) == ["test.orbital", "test.finder", "test.elsewhere"])
        }
    }

    @Test func theDefaultScannerKeepsAnIconlessAppOutsideTheRealSystemFolders() async throws {
        try await withTemporaryDirectory { root in
            let applications = try makeDirectory(root, "Applications")
            try makeApp(applications, "Orbital", "test.orbital")
            let apps = try await InstalledApplicationScanner().scanFolders(roots: [applications], spotlightApps: [])
            #expect(apps.map(\.bundleID) == ["test.orbital"])
        }
    }

    /// The system's file manager declares "FNDR", not "APPL", and is an application all the same.
    @Test func keepsAnApplicationThatDeclaresTheFileManagerPackageType() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try makeApp(root, "Arquivos", "test.files", packageType: "FNDR", icon: true)
        try makeApp(root, "Plugin", "test.plugin", packageType: "BNDL", icon: true)

        let apps = try await InstalledApplicationScanner().scanFolders(roots: [root], spotlightApps: [])

        #expect(apps.map(\.bundleID) == ["test.files"])
    }

    @Test(.timeLimit(.minutes(5))) func liveSourcePublishesChangedCatalog() async throws {
        try await withTemporaryDirectory { root in
            let folder = try makeDirectory(root, "Applications")
            let firstURL = try makeApp(folder, "First", "test.first")
            _ = try makeApp(folder, "Second", "test.second")
            let first = InstalledApp(displayName: "First", bundleID: "test.first", path: firstURL.path)
            let second = InstalledApp(displayName: "Second", bundleID: "test.second", path: folder.appendingPathComponent("Second.app").path)
            let source = FakeApplicationScanSource(initial: [first])
            let catalog = InstalledAppsCatalog()
            let monitor = InstalledApplicationsMonitor(catalog: catalog, source: source)
            let stream = await monitor.updates()
            let received = Task {
                var values: [[InstalledApp]] = []
                for await value in stream {
                    values.append(value)
                    if values.count == 3 { break }
                }
                return values
            }

            async let start: Void = monitor.start()
            await source.waitUntilSubscribed()
            try await waitUntil { catalog.snapshot() == [first] }
            source.emit([first, second])
            await start

            let values = await received.value
            #expect(values.count == 3)
            #expect(values[0].isEmpty)
            #expect(values[1].map(\.bundleID) == ["test.first"])
            #expect(values[2].map(\.bundleID) == ["test.first", "test.second"])
            await monitor.stop()
        }
    }

    @Test func filtersEmptyIdentifiersNamesMissingPlistAndNonAppPackageTypes() async throws {
        try await withTemporaryDirectory { root in
            let applications = try makeDirectory(root, "Applications")
            let validApp = try makeApp(applications, "Valid", "test.valid")
            try makeApp(applications, "EmptyBundle", "")
            try makeApp(applications, "FrameworkBundle", "test.framework", packageType: "FMWK")

            let missingPlist = applications.appendingPathComponent("MissingPlist.app", isDirectory: true)
            try FileManager.default.createDirectory(
                at: missingPlist.appendingPathComponent("Contents", isDirectory: true),
                withIntermediateDirectories: true
            )

            let scanner = InstalledApplicationScanner()
            let scanned = try await scanner.scanFolders(roots: [applications], spotlightApps: [])
            #expect(scanned.map(\.bundleID) == ["test.valid"])
            #expect(scanned.first?.path == validApp.path)

            // Direct filter coverage for empty bundleID and empty displayName candidates.
            let filtered = InstalledApplicationFilter.filter([
                ApplicationBundleCandidate(
                    url: validApp,
                    displayName: "Valid",
                    bundleID: "test.valid",
                    isNestedInApplication: false,
                    isBackgroundOnly: false,
                    isUIElement: false,
                    sourceRank: 0
                ),
                ApplicationBundleCandidate(
                    url: applications.appendingPathComponent("NoID.app"),
                    displayName: "No ID",
                    bundleID: "",
                    isNestedInApplication: false,
                    isBackgroundOnly: false,
                    isUIElement: false,
                    sourceRank: 0
                ),
                ApplicationBundleCandidate(
                    url: applications.appendingPathComponent("NoName.app"),
                    displayName: "",
                    bundleID: "test.noname",
                    isNestedInApplication: false,
                    isBackgroundOnly: false,
                    isUIElement: false,
                    sourceRank: 0
                ),
            ])
            #expect(filtered.map(\.bundleID) == ["test.valid"])
        }
    }

    @Test func defaultRootsContainStandardApplicationDirectories() {
        let paths = InstalledApplicationScanner.defaultRoots.map(\.path)
        let expectedUserApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true).path
        #expect(paths == [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            expectedUserApps,
        ])
    }

    @Test func iconIsLoadedOnDemandAndNotStoredInCatalog() async throws {
        try await withTemporaryDirectory { root in
            let folder = try makeDirectory(root, "Applications")
            let appURL = try makeApp(folder, "Example", "test.example")
            let app = InstalledApp(displayName: "Example", bundleID: "test.example", path: appURL.path)
            let icons = await MainActor.run { InstalledApplicationIconLoader() }
            #expect(await icons.cachedIcon(for: app) == nil)
            let icon = await icons.icon(for: app)
            #expect(icon != nil)
            #expect(await icons.cachedIcon(for: app) != nil)
        }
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

private func withTemporaryDirectory(_ body: (URL) async throws -> Void) async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("apps-apps-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    try await body(url)
}

private func makeDirectory(_ root: URL, _ path: String) throws -> URL {
    let url = root.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@discardableResult
private func makeApp(
    _ parent: URL,
    _ name: String,
    _ bundleID: String,
    packageType: String = "APPL",
    backgroundOnly: Bool = false,
    uiElement: Bool = false,
    icon: Bool = false
) throws -> URL {
    let app = parent.appendingPathComponent("\(name).app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var plist: [String: Any] = [
        "CFBundleName": name,
        "CFBundleDisplayName": name,
        "CFBundleIdentifier": bundleID,
        "CFBundleExecutable": name,
        "CFBundlePackageType": packageType,
        "LSBackgroundOnly": backgroundOnly,
        "LSUIElement": uiElement,
    ]
    if icon { plist["CFBundleIconFile"] = "AppIcon" }
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return app
}

private final class FakeApplicationScanSource: InstalledApplicationScanSourcing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: [InstalledApp]
    private var continuations: [UUID: AsyncThrowingStream<[InstalledApp], Error>.Continuation] = [:]
    private var subscriptionWaiters: [CheckedContinuation<Void, Never>] = []

    init(initial: [InstalledApp]) {
        current = initial
    }

    func scan() async throws -> [InstalledApp] {
        lock.withLock { current }
    }

    func updates() -> AsyncThrowingStream<[InstalledApp], Error> {
        let id = UUID()
        var registered: AsyncThrowingStream<[InstalledApp], Error>.Continuation?
        let stream = AsyncThrowingStream<[InstalledApp], Error> { continuation in
            registered = continuation
            continuation.onTermination = { [weak self] _ in
                self?.remove(id)
            }
        }
        guard let continuation = registered else {
            return AsyncThrowingStream { $0.finish() }
        }
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            continuations[id] = continuation
            let waiters = subscriptionWaiters
            subscriptionWaiters = []
            return waiters
        }
        for waiter in waiters { waiter.resume() }
        return stream
    }

    func waitUntilSubscribed() async {
        let shouldWait = lock.withLock { () -> Bool in
            if continuations.isEmpty {
                return true
            }
            return false
        }
        guard shouldWait else { return }
        await withCheckedContinuation { continuation in
            lock.withLock {
                if continuations.isEmpty {
                    subscriptionWaiters.append(continuation)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func emit(_ apps: [InstalledApp]) {
        let subscribers = lock.withLock { () -> [AsyncThrowingStream<[InstalledApp], Error>.Continuation] in
            current = apps
            return Array(continuations.values)
        }
        for continuation in subscribers { continuation.yield(apps) }
    }

    private func remove(_ id: UUID) {
        _ = lock.withLock { continuations.removeValue(forKey: id) }
    }
}
