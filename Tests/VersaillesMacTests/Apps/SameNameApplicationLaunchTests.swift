import AppKit
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesRuntime
import VersaillesTestSupport

/// What failed on the test Mac on 20/12/2026 ("identity is unresolved or ambiguous"), run for real: scanner,
/// catalog, fast path, the real executor and real Launch Services. The Mac holds an app and a development copy
/// of it whose FILE has the same name; the person names the app, and the app opens, not the copy.
///
/// Only a throwaway app of the test's own is ever opened or ended (`TemporaryApp`); the person's apps never are.
@Suite("SameNameApplicationLaunch")
struct SameNameApplicationLaunchTests {
    /// Launches a real app (`TemporaryApp`).
    @Test(.timeLimit(.minutes(2)), .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func theAppNamedOpensAndNotTheCopyWhoseFileNameMatches() async throws {
        let app = try TemporaryApp(name: "Lavolier")
        defer { app.remove() }
        // Nothing of the person's may answer to this name or identifier: the controller would pick it first.
        try #require(!TemporaryApp.somethingElseRuns(named: app.name))
        try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) == nil)

        // The copy sits outside the application folders; its Info.plist says "<name> Dev", its FILE is "<name>.app".
        // It is only scanned, never launched.
        let copy = try makeCopy(in: app.root.appendingPathComponent("build", isDirectory: true),
                                file: app.name, display: "\(app.name) Dev")
        let found = try await InstalledApplicationScanner().scanFolders(roots: [app.folder], spotlightApps: [copy.url])
        #expect(Set(found.map(\.bundleID)) == [app.bundleID, copy.bundleID])
        let catalog = InstalledAppsCatalog(initialApps: found)

        // The fast path opens it without asking which one, and the safety check calls that harmless.
        let engine = FastPathEngine(appResolver: catalog)
        for text in ["abre o \(app.name)", "Abre o \(app.name).", "open \(app.name)"] {
            let decision = engine.evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                       startedAt: Date(), updatedAt: Date(), providerID: "test"),
                sessionOpen: true, snapshot: nil, lastActionLine: nil
            )
            #expect(decision.clarification == nil, "\(text)")
            #expect(decision.route == .local, "\(text)")
            #expect(decision.actions == [.openApplication(name: app.name)], "\(text)")
        }
        let step = ActionStep(id: UUID(), action: .openApplication(name: app.name), origin: .fastPath)
        let risk = RiskClassifier.classify(step: step, context: SafetyContext(target: TargetContext(), now: Date()))
        #expect(risk.risk == .low)

        // The real executor and the real controller: the app opens, and it is the one that was named.
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: WorkspaceApplicationController(searchRoots: [app.folder]),
            accessibility: FakeAccessibilityReader(),
            applicationResolver: catalog,
            // The reader is a fake with no window to find: looking for one takes no real time.
            clock: RecordingClock()
        )
        let result = await executor.executeStep(step)
        #expect(result.outcome == .success, "\(result.outcome)")
        let opened = try #require(result.openedApplication)
        #expect(opened.bundleID == app.bundleID, "\(opened)")
        #expect(app.terminate(pid: opened.pid), "only the process this test launched is ended")
        try await Task.sleep(for: .milliseconds(300))
        #expect(app.ownProcesses().isEmpty, "nothing of the test's own stays running")
    }

    /// A bundle without a program: it is scanned, never launched.
    private func makeCopy(in parent: URL, file: String, display: String) throws -> (url: URL, bundleID: String) {
        let bundleID = "dev.versailles.tests.temporary.\(UUID().uuidString.prefix(8).lowercased())"
        let url = parent.appendingPathComponent("\(file).app", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleName": display, "CFBundleDisplayName": display, "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": file, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return (url, bundleID)
    }
}
