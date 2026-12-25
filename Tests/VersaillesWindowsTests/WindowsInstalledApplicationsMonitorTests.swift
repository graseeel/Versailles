import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Windows installed applications monitor")
struct WindowsInstalledApplicationsMonitorTests {
    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private var apps: [InstalledApp]
        private(set) var count = 0

        init(_ apps: [InstalledApp]) { self.apps = apps }

        func read() -> [InstalledApp] {
            lock.withLock {
                count += 1
                return apps
            }
        }

        func replace(_ apps: [InstalledApp]) {
            lock.withLock { self.apps = apps }
        }

        var reads: Int { lock.withLock { count } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = ContinuousClock.now

        var now: ContinuousClock.Instant { lock.withLock { instant } }
        func advance(_ duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
    }

    private let notepad = InstalledApp(displayName: "Notepad", bundleID: "test.notepad", path: "C:\\notepad.exe")
    private let editor = InstalledApp(displayName: "Editor", bundleID: "test.editor", path: "C:\\editor.exe")

    @Test(.timeLimit(.minutes(1))) func updatesPublishANewAppAfterRefresh() async {
        let catalog = InstalledAppsCatalog(initialApps: [notepad])
        let reading = Reading([notepad, editor]), clock = Clock()
        let monitor = WindowsInstalledApplicationsMonitor(catalog: catalog, read: reading.read, now: { clock.now })
        // Subscribed before the refresh: one that ends first would leave nothing to wait for.
        let updates = monitor.updates()
        let received = Task {
            var snapshots: [[InstalledApp]] = []
            for await apps in updates {
                snapshots.append(apps)
                if snapshots.count == 2 { break }
            }
            return snapshots
        }
        monitor.refresh()
        let snapshots = await received.value
        #expect(snapshots == [[notepad], [editor, notepad]])
        #expect(reading.reads == 1)
    }

    @Test(.timeLimit(.minutes(1))) func refreshIsLimitedAndUnchangedAppsAreNotPublishedAgain() async {
        let catalog = InstalledAppsCatalog(initialApps: [notepad])
        let reading = Reading([notepad]), clock = Clock()
        let monitor = WindowsInstalledApplicationsMonitor(catalog: catalog, read: reading.read, now: { clock.now })
        monitor.refresh()
        await monitor.currentReading?.value
        monitor.refresh()
        #expect(reading.reads == 1)
        clock.advance(.seconds(5))
        monitor.refresh()
        await monitor.currentReading?.value
        #expect(reading.reads == 2)
        #expect(catalog.snapshot() == [notepad])
    }
}
