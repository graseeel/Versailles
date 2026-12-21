import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("InstalledAppsCatalog")
struct InstalledAppsCatalogTests {
    private let chrome = InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app")
    private let arc = InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app")

    @Test func storesOnlyApplicationMetadataAndResolvesLocally() {
        let catalog = InstalledAppsCatalog(initialApps: [chrome, arc])
        let snapshot = catalog.snapshot()
        #expect(snapshot.map(\.bundleID) == ["company.browser.Arc", "com.google.Chrome"])
        #expect(catalog.resolve(name: "chrome")?.bundleID == "com.google.Chrome")
        #expect(catalog.resolve(command: "abre o arc")?.bundleID == "company.browser.Arc")

        let vocabulary = catalog.onDeviceSpeechVocabulary()
        #expect(vocabulary.count == 2)
        #expect(!vocabulary.isEmpty)
        #expect(vocabulary.names(for: .onDeviceRecognizer) == ["Arc", "Google Chrome"])
        #expect(vocabulary.names(for: .cloudRecognizer) == nil)
        #expect(!conformsToCodable(vocabulary))
        #expect(!conformsToEncodable(vocabulary))
        #expect(!conformsToDecodable(vocabulary))
        let description = String(describing: vocabulary)
        let debugDescription = String(reflecting: vocabulary)
        #expect(!description.contains("Arc"))
        #expect(!description.contains("Google Chrome"))
        #expect(!debugDescription.contains("Arc"))
        #expect(!debugDescription.contains("Google Chrome"))
        #expect(description.contains("redacted"))
    }

    @Test func cachedResolverUpdatesOnlyWhenCatalogChanges() {
        let catalog = InstalledAppsCatalog(initialApps: [chrome])
        #expect(catalog.resolve(name: "chrome")?.bundleID == "com.google.Chrome")
        #expect(catalog.resolve(name: "arc") == nil)

        catalog.replaceApps([chrome])
        #expect(catalog.resolve(name: "chrome")?.bundleID == "com.google.Chrome")

        catalog.replaceApps([arc])
        #expect(catalog.resolve(name: "chrome") == nil)
        #expect(catalog.resolve(name: "arc")?.bundleID == "company.browser.Arc")
    }

    @Test(.timeLimit(.minutes(1))) func publishesRealTimeReplacements() async {
        let catalog = InstalledAppsCatalog(initialApps: [chrome])
        let stream = catalog.updates()
        let received = Task {
            var snapshots: [[InstalledApp]] = []
            for await snapshot in stream {
                snapshots.append(snapshot)
                if snapshots.count == 2 { break }
            }
            return snapshots
        }

        catalog.replaceApps([arc, chrome])
        let snapshots = await received.value
        #expect(snapshots.count == 2)
        #expect(snapshots[0].map(\.bundleID) == ["com.google.Chrome"])
        #expect(snapshots[1].map(\.bundleID) == ["company.browser.Arc", "com.google.Chrome"])
    }

    @Test(.timeLimit(.minutes(1))) func doesNotPublishUnchangedSnapshot() async {
        let catalog = InstalledAppsCatalog(initialApps: [chrome])
        let stream = catalog.updates()
        let received = Task {
            var count = 0
            for await _ in stream {
                count += 1
                if count == 2 { break }
            }
            return count
        }
        catalog.replaceApps([chrome])
        catalog.replaceApps([arc])
        #expect(await received.value == 2)
    }

    @Test(.timeLimit(.minutes(1))) func concurrentReplacementsPublishLatestSnapshotLast() async {
        let catalog = InstalledAppsCatalog(initialApps: [chrome])
        let stream = catalog.updates()
        let received = Task {
            var latest: [InstalledApp] = []
            for await snapshot in stream {
                latest = snapshot
                if snapshot.map(\.bundleID).contains("test.final") { break }
            }
            return latest
        }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask {
                    let app = InstalledApp(
                        displayName: "App \(index)", bundleID: "test.\(index)", path: "/tmp/\(index).app"
                    )
                    catalog.replaceApps([app])
                }
            }
        }
        let final = InstalledApp(displayName: "Final", bundleID: "test.final", path: "/tmp/final.app")
        catalog.replaceApps([final])
        #expect(await received.value == [final])
        #expect(catalog.snapshot() == [final])
    }
}

private func conformsToCodable<T>(_ value: T) -> Bool {
    value is any Codable
}

private func conformsToEncodable<T>(_ value: T) -> Bool {
    value is any Encodable
}

private func conformsToDecodable<T>(_ value: T) -> Bool {
    value is any Decodable
}

@Suite("InstalledAppsCatalog miss handler")
struct InstalledAppsCatalogMissHandlerTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func bump() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }

    @Test func handlerFiresOnlyWhenALookupFindsNothing() {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notes", bundleID: "com.apple.Notes", path: "/Applications/Notes.app")
        ])
        let misses = Counter()
        catalog.setMissHandler { misses.bump() }
        #expect(catalog.resolve(name: "Notes") != nil)
        #expect(misses.value == 0)
        #expect(catalog.resolve(name: "Zzyzx Studio") == nil)
        #expect(misses.value == 1)
    }
}
