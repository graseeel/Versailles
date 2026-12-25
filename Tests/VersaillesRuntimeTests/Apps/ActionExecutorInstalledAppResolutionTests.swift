import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

private struct TolerantOnlyResolver: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        FastPathApplication(displayName: "Google Chrome", bundleID: "com.google.Chrome")
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        nil
    }

    func hasApplicationAlias(_ normalizedName: String) -> Bool { false }
}

@Suite("ActionExecutorInstalledAppResolution")
struct ActionExecutorInstalledAppResolutionTests {
    @Test func launchesResolvedBundleIDInsteadOfLocalizedDisplayName() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Senhas", bundleID: "com.apple.passwords", path: "/Applications/Passwords.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Senhas"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["com.apple.passwords"])
    }

    @Test func unresolvedOrAmbiguousNameFailsClosedInsteadOfOpeningAnotherApp() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Chrome", bundleID: "test.chrome", path: "/Applications/Chrome.app"),
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Chrome"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["test.chrome"])

        let missing = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Removed App"),
            origin: .fastPath
        )
        let missingOutcome = await executor.execute(missing)
        guard case .failed = missingOutcome else {
            Issue.record("Expected failure for unresolved application")
            return
        }
        #expect(applications.recordedOpenedApplications() == ["test.chrome"])
    }

    @Test func duplicateDisplayNamesOpenTheFirstInFixedOrderAndTellWhich() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Duplicate", bundleID: "test.second", path: "/Applications/Second.app"),
            InstalledApp(displayName: "Duplicate", bundleID: "test.first", path: "/Applications/First.app"),
        ])
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: catalog,
            clock: RecordingClock()
        )
        // product decision (20/12/2026): no refusal, no question; the likeliest opens and the name says which.
        let named = catalog.resolveExactApplication(named: "Duplicate")
        #expect(named?.displayName == "Duplicate (/Applications/First.app)")
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: named?.displayName ?? ""),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["test.first"])

        // The other one is still reachable by its own label.
        let other = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Duplicate (/Applications/Second.app)"),
            origin: .fastPath
        )
        #expect(await executor.execute(other) == .success)
        #expect(applications.recordedOpenedApplications() == ["test.first", "test.second"])
    }

    @Test func baseProtocolCannotSilentlyUseTolerantResolution() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let resolver = TolerantOnlyResolver()
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            applicationResolver: resolver,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "chrome"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        guard case .failed = outcome else {
            Issue.record("Expected exact-resolution requirement to fail closed")
            return
        }
        #expect(applications.recordedOpenedApplications().isEmpty)
    }

    @Test func unresolvedNameKeepsLegacyControllerBehavior() async {
        let input = FakeInputDriver()
        let applications = FakeApplicationController()
        let accessibility = FakeAccessibilityReader()
        let executor = ActionExecutor(
            input: input,
            applications: applications,
            accessibility: accessibility,
            clock: RecordingClock()
        )
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Safari"),
            origin: .fastPath
        )

        let outcome = await executor.execute(step)
        #expect(outcome == .success)
        #expect(applications.recordedOpenedApplications() == ["Safari"])
    }
}
