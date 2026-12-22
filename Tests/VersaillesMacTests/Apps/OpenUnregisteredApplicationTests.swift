import AppKit
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesRuntime

/// "abre o Ardia" failed with "Application not found": the executor hands the controller the bundle
/// identifier, and the controller only asked LaunchServices. An app the scanner found by folder but
/// LaunchServices has not registered could never be opened. A test that launches an app launches only a
/// throwaway one of its own (`TemporaryApp`); the others never launch anything.
@Suite("OpenUnregisteredApplication")
struct OpenUnregisteredApplicationTests {
    /// Only a throwaway app of the test's own is ever opened or ended (`TemporaryApp`): its random name and bundle
    /// identifier belong to nothing of the person's, and only the process it launched is ended, by its pid.
    /// Launches a real app (`TemporaryApp`).
    @Test(.timeLimit(.minutes(2)), .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func scannedAppOpensThroughTheWholePath() async throws {
        let app = try TemporaryApp(name: "Tavelo")
        defer { app.remove() }
        // Nothing of the person's may answer to this name or identifier: the controller would pick it first.
        try #require(!TemporaryApp.somethingElseRuns(named: app.name))
        try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) == nil)
        let found = try await InstalledApplicationScanner().scanFolders(roots: [app.folder], spotlightApps: [])
        let engine = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: found))
        for text in ["abre o \(app.name)", "abre o \(app.name) pra mim", "open \(app.name)"] {
            let decision = engine.evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                       startedAt: Date(), updatedAt: Date(), providerID: "test"),
                sessionOpen: true, snapshot: nil, lastActionLine: nil
            )
            #expect(decision.actions == [.openApplication(name: app.name)], "\(text)")
            let step = ActionStep(id: UUID(), action: try #require(decision.actions.first), origin: .fastPath)
            let risk = RiskClassifier.classify(step: step, context: SafetyContext(target: TargetContext(), now: Date()))
            #expect(risk.risk == .low)
        }
        // The executor passes the bundle identifier; the name also has to work.
        let controller = WorkspaceApplicationController(searchRoots: [app.folder])
        for identifier in [app.bundleID, app.name] {
            let ref = try await controller.open(application: identifier)
            #expect(ref.bundleID == app.bundleID, "\(identifier) \(ref)")
            #expect(app.terminate(pid: ref.pid), "only the process this test launched is ended")
            try await Task.sleep(for: .milliseconds(300))
        }
        #expect(app.ownProcesses().isEmpty, "nothing of the test's own stays running")
    }

    /// What happened on the test Mac: by name, the controller looks among the running apps before any folder,
    /// so the old test got his own running Ardia and force-quit it by pid. A test now ends a process only when it
    /// launched it from its own throwaway bundle: here a stand-in for the person's app is left running.
    /// Launches a real app (`TemporaryApp`).
    @Test(.timeLimit(.minutes(2)), .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func aTestNeverEndsAProcessItDidNotLaunch() async throws {
        let persons = try TemporaryApp(name: "Morvane")
        defer { persons.remove() }
        let theirs = try await persons.launch()
        let fake = try TemporaryApp(name: persons.name)
        defer { fake.remove() }
        #expect(!fake.terminate(pid: theirs.processIdentifier), "same name, but not the test's own app")
        #expect(!fake.terminate(pid: ProcessInfo.processInfo.processIdentifier))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!theirs.isTerminated)
        #expect(persons.ownProcesses() == [theirs.processIdentifier])
    }

    @Test func findsAppByBundleIDNameAndFileNameInsideSubfolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unregistered-app-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("First")
        let second = root.appendingPathComponent("Second/Browsers")
        let app = try makeApp(in: second, name: "Ardia", bundleID: "com.ardia.browser")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        for id in ["com.ardia.browser", "COM.ARDIA.BROWSER", "ardia", "Ardia.app"] {
            let hit = WorkspaceApplicationController.findBundle(identifier: id, in: [first, root.appendingPathComponent("Second")])
            #expect(hit?.standardizedFileURL == app.standardizedFileURL, "\(id)")
        }
        #expect(WorkspaceApplicationController.findBundle(identifier: "outro", in: [root]) == nil)
    }

    @Test func commonWordNameResolvesAndNameMissingFromSpeechDictionaryStillMatches() {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "com.ardia.browser", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Mapa", bundleID: "test.mapa", path: "/Applications/Mapa.app"),
        ])
        let engine = FastPathEngine(appResolver: catalog)
        func open(_ text: String) -> [Action] {
            engine.evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                       startedAt: Date(), updatedAt: Date(), providerID: "test"),
                sessionOpen: true, snapshot: nil, lastActionLine: nil
            ).actions
        }
        #expect(open("abre o mapa") == [.openApplication(name: "Mapa")])
        // Recognizer spellings of an unknown word: one letter off still lands on the app.
        #expect(open("abre o ardea") == [.openApplication(name: "Ardia")])
        #expect(open("abre o Árdia") == [.openApplication(name: "Ardia")])
        #expect(open("abre o ardia por favor") == [.openApplication(name: "Ardia")])
    }

    @Test func failureSentencesSayWhy() {
        let missing = ApplicationOpenFailure.userMessage(
            appName: "Ardia", reason: ApplicationOpenFailure.notFoundReason("com.ardia.browser"))
        #expect(missing == appText("Não achei o app Ardia.", "I couldn't find the app Ardia."))
        let unresolved = ApplicationOpenFailure.userMessage(
            appName: "Ardia", reason: ApplicationOpenFailure.unresolvedReason("Ardia"))
        #expect(unresolved == appText("Não achei o app Ardia.", "I couldn't find the app Ardia."))
        let launch = ApplicationOpenFailure.userMessage(
            appName: "Ardia", reason: ApplicationOpenFailure.launchFailedReason("com.ardia.browser", detail: "x"))
        #expect(launch == appText("Achei o app Ardia, mas o macOS não deixou abrir.", "I found the app Ardia, but macOS didn't let it open."))
        #expect(ApplicationOpenFailure.userMessage(appName: "Ardia", reason: "Element not found: e1") == nil)
    }

    @discardableResult
    private func makeApp(in parent: URL, name: String, bundleID: String) throws -> URL {
        let app = parent.appendingPathComponent("\(name).app", isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": name, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
}
