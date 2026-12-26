import AppKit
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

@MainActor
private struct ShellDemoFixture {
    let model: ShellModel
    let shortcut: GlobalShortcut
    let directory: URL
    let defaults: UserDefaults
    let suite: String

    init(granted: Bool = true, result: CalculatorDemoResult = .actionFailed) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "Versailles.demo-tests." + UUID().uuidString
        defaults = try #require(UserDefaults(suiteName: suite))
        shortcut = GlobalShortcut(registersWithSystem: false) {}
        let permissions = FakePermissionsProvider(statuses: granted
            ? Dictionary(uniqueKeysWithValues: OnboardingFlow.minimumRequiredPermissions.map { ($0, .granted) })
            : [:])
        let hardware = FakeHardwareProfile(hardwareInfo: HardwareInfo(
            chip: "Test",
            architecture: "arm64",
            physicalMemoryBytes: 8 << 30,
            hasNeuralEngine: true,
            osName: "macOS",
            osVersion: OSVersion(major: 27, minor: 3, patch: 0)
        ))
        model = ShellModel(
            permissions: permissions,
            hardware: hardware,
            secrets: InMemorySecretStore(),
            transport: MockHTTPTransport(),
            factories: PlatformProviderFactories(
                makeJev: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                makeAppleSpeech: { entry in FakeSpeechToText(id: entry.id) }
            ),
            shortcut: shortcut,
            store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
            defaults: defaults,
            runDemo: { _ in result },
            onMute: { _ in }
        )
    }

    func reachDemo() async throws {
        await model.load()
        try await model.next()
        try await model.next()
        try await model.choose(.appleSpeech)
        try await model.next()
        try await model.next(skip: true)
    }

    func applyShortcut() async throws {
        model.shortcutDraft = "Ctrl+Opt+V"
        try await model.applyShortcut()
    }

    func clean() {
        shortcut.unregister()
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }
}

private let demoAqua: Bool = {
    let manager = Process()
    let output = Pipe()
    manager.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    manager.arguments = ["managername"]
    manager.standardOutput = output
    do { try manager.run() } catch { return false }
    manager.waitUntilExit()
    let name = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return manager.terminationStatus == 0 && name.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua"
}()

@Suite(.serialized, .tags(.requiresAqua), .enabled(if: demoAqua, "Run via VersaillesTestHost in Aqua."),
       .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct ShellDemoMessageTests {
    init() { _ = NSApplication.shared }
    @Test func missingShortcutHasSpecificInstruction() async throws {
        let fixture = try ShellDemoFixture()
        defer { fixture.clean() }
        await fixture.model.load()

        try await fixture.model.testDemo()

        #expect(fixture.model.notice?.hasPrefix(appText("Salve o atalho", "Save the shortcut")) == true)
        #expect(!fixture.model.state.demoCompleted)
    }

    @Test func missingPermissionsHaveSpecificInstruction() async throws {
        let fixture = try ShellDemoFixture(granted: false)
        defer { fixture.clean() }
        await fixture.model.load()
        fixture.model.shortcutDraft = fixture.model.state.globalShortcut
        try fixture.shortcut.register(fixture.model.state.globalShortcut)

        try await fixture.model.testDemo()

        #expect(fixture.model.notice?.hasPrefix(appText("Libere Acessibilidade", "Allow Accessibility")) == true)
        #expect(!fixture.model.state.demoCompleted)
    }

    @Test(arguments: [
        (CalculatorDemoResult.actionDidNotRun, appText("A ação não rodou.", "The action didn't run.")),
        (CalculatorDemoResult.actionFailed,
         appText("A ação rodou, mas a Calculadora não abriu.", "The action ran, but Calculator didn't open.")),
    ])
    func executionFailureDistinguishesWhetherActionRan(
        result: CalculatorDemoResult,
        prefix: String
    ) async throws {
        let fixture = try ShellDemoFixture(result: result)
        defer { fixture.clean() }
        try await fixture.reachDemo()
        try await fixture.applyShortcut()

        try await fixture.model.testDemo()

        #expect(fixture.model.notice?.hasPrefix(prefix) == true)
        #expect(!fixture.model.state.demoCompleted)
    }

    @Test func skippingCompletesWithoutMarkingDemoAndCanBeRetried() async throws {
        let fixture = try ShellDemoFixture()
        defer { fixture.clean() }
        try await fixture.reachDemo()
        try await fixture.applyShortcut()

        try await fixture.model.skipDemo()
        try await fixture.model.flow.persist()

        #expect(fixture.model.state.currentStep == .completed)
        #expect(fixture.model.state.demoSkipped)
        #expect(!fixture.model.state.demoCompleted)
        #expect(!fixture.model.state.completedSteps.contains(.shortcutAndDemo))

        await fixture.model.load()
        #expect(fixture.model.state.currentStep == .completed)
        #expect(fixture.model.state.demoSkipped)

        try await fixture.applyShortcut()
        try await fixture.model.testDemo()
        #expect(fixture.model.state.demoSkipped)
        #expect(!fixture.model.state.demoCompleted)
    }
}
