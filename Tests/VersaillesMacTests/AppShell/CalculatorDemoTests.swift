import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

private struct CalculatorDemoRouter: TurnRouter {
    let steps: [ActionStep]

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: steps)
    }
}

@Suite @MainActor
struct CalculatorDemoTests {
    private func makeAssembly(
        apps: FakeApplicationController,
        catalog: InstalledAppsCatalog
    ) -> SessionAssembly {
        let screen = FakeAccessibilityReader(snapshots: [
            AccessibilitySnapshot(
                app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 10),
                elements: [],
                capturedAt: Date()
            ),
        ])
        return SessionAssembly(
            screen: FakeScreenSource(),
            accessibility: screen,
            input: FakeInputDriver(),
            applications: LaunchingApplications(base: apps, screen: screen),
            microphone: FakeAudioInput(),
            speakers: FakeAudioOutput(),
            overlay: FakeOverlay(),
            installedApplications: catalog, confirmationPreferences: InMemoryConfirmationPreferencesStore(),
            mediaPlayback: FakeMediaPlayback()
        )
    }

    @Test func localizedDisplayNameSucceedsOnlyForRealCalculatorBundleID() async throws {
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app"),
        ])
        let assembly = makeAssembly(apps: apps, catalog: catalog)
        let services = RoutingServices(registry: ProviderRegistry(), applications: catalog)
        let session = try assembly.makeSession(
            router: await services.makeRouter(),
            speech: FakeSpeechToText(),
            synthesis: FakeTextToSpeech(),
            silent: true,
            events: EventBus()
        )
        await session.start()

        #expect(await assembly.runCalculator(using: session, command: "abre a Calculadora"))
        #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
        #expect(await assembly.journal.last()?.redactedLine == "open \"Calculator\"")
        await session.stop()
    }

    @Test(arguments: ["com.apple.calculator", "com.example.calculator"])
    func openedBundleIDIsAuthoritative(bundleID: String) async throws {
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: bundleID, path: "/Applications/Calculator.app"),
        ])
        let assembly = makeAssembly(apps: apps, catalog: catalog)
        let router = CalculatorDemoRouter(steps: [
            ActionStep(id: UUID(), action: .openApplication(name: "Calculator"), origin: .fastPath),
        ])
        let session = try assembly.makeSession(
            router: router,
            speech: FakeSpeechToText(),
            synthesis: FakeTextToSpeech(),
            silent: true,
            events: EventBus()
        )
        await session.start()

        let result = await assembly.runCalculatorResult(using: session, command: "abre a Calculadora")

        #expect(result == (bundleID == "com.apple.calculator" ? .succeeded : .actionFailed))
        #expect(apps.recordedOpenedApplications() == [bundleID])
        #expect(await assembly.journal.last()?.redactedLine == "open \"Calculator\"")
        await session.stop()
    }

    @Test func skippedActionIsReportedAsDidNotRun() async throws {
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app"),
        ])
        let assembly = makeAssembly(apps: apps, catalog: catalog)
        let router = CalculatorDemoRouter(steps: [])
        let session = try assembly.makeSession(
            router: router,
            speech: FakeSpeechToText(),
            synthesis: FakeTextToSpeech(),
            silent: true,
            events: EventBus()
        )
        await session.start()

        let result = await assembly.runCalculatorResult(using: session, command: "abre a Calculadora")

        #expect(result == .actionDidNotRun)
        #expect(apps.recordedOpenedApplications().isEmpty)
        await session.stop()
    }
}
