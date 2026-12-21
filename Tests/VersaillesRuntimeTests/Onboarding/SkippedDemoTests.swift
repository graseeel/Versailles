import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("SkippedDemo")
struct SkippedDemoTests {
    @Test func oldJSONWithoutDemoSkippedStillDecodes() throws {
        let json = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "completedSteps": ["welcome", "permissions", "voice", "providers", "shortcutAndDemo", "completed"],
          "skippedSteps": [],
          "welcomeAcknowledged": true,
          "permissionStatuses": {},
          "fastPathOnlyMode": false,
          "fastPathOnlyUserChoice": false,
          "configuredDecisionKeyPresent": false,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} },
          "providerConnectionRecords": []
        }
        """

        let state = try OnboardingStateStore.decode(Data(json.utf8))

        #expect(state.demoCompleted)
        #expect(!state.demoSkipped)
    }

    @Test func completedAndSkippedAreMutuallyExclusive() {
        let state = OnboardingState(demoCompleted: true, demoSkipped: true)

        #expect(throws: VersaillesError.self) {
            try OnboardingStateValidator.validate(state)
        }
    }

    @Test func skipLabelIsAvailableForFinalStep() {
        #expect(OnboardingStrings.skipActionLabel(.shortcutAndDemo, locale: .ptBR) == "Pular teste")
    }

    @Test func skipDemoCompletesWithoutMarkingTestDone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let permissions = FakePermissionsProvider(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        let hardware = FakeHardwareProfile(hardwareInfo: HardwareInfo(
            chip: "Test",
            architecture: "arm64",
            physicalMemoryBytes: 8 << 30,
            hasNeuralEngine: true,
            osName: "macOS",
            osVersion: OSVersion(major: 27, minor: 3, patch: 0)
        ))
        let store = OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
        let flow = OnboardingFlow(
            permissions: permissions,
            hardware: hardware,
            secretStore: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            stateStore: store
        )
        await flow.acknowledgeWelcome()
        try await flow.advance()
        _ = await flow.refreshPermissions()
        try await flow.advance()
        try await flow.skipCurrentStep()
        try await flow.skipCurrentStep()
        try await flow.setGlobalShortcut("Command+Shift+Space")

        #expect(try await flow.skipDemo() == .completed)
        #expect(await flow.currentState().demoSkipped)
        #expect(!(await flow.currentState().demoCompleted))
        #expect(!(await flow.currentState().completedSteps.contains(.shortcutAndDemo)))

        try await flow.persist()
        let restored = OnboardingFlow(
            permissions: permissions,
            hardware: hardware,
            secretStore: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            stateStore: store
        )
        #expect(try await restored.restoreIfPresent())
        #expect(await restored.currentState().currentStep == .completed)
        #expect(await restored.currentState().demoSkipped)
        #expect(!(await restored.currentState().demoCompleted))

        try await restored.goTo(step: .shortcutAndDemo)
        try await restored.markDemoCompleted()
        #expect(await restored.currentState().demoCompleted)
        #expect(!(await restored.currentState().demoSkipped))
    }
}
