import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

private actor ParakeetPermissionsFake: PermissionsProvider {
    func status(_ permission: Permission) async -> PermissionStatus { .granted }
    func request(_ permission: Permission) async -> PermissionStatus { .granted }
    func openSystemSettings(for permission: Permission) async {}
}

@Suite("Parakeet local onboarding")
struct ParakeetOnboardingTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-parakeet-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func hardware(
        chip: String = "Apple M4",
        arch: String = "arm64",
        memoryGB: UInt64 = 16,
        hasNeuralEngine: Bool = true,
        major: Int = 27,
        minor: Int = 3
    ) -> HardwareInfo {
        HardwareInfo(
            chip: chip,
            architecture: arch,
            physicalMemoryBytes: memoryGB * 1_073_741_824,
            performanceCores: 4,
            efficiencyCores: 6,
            hasNeuralEngine: hasNeuralEngine,
            osName: "macOS",
            osVersion: OSVersion(major: major, minor: minor, patch: 0)
        )
    }

    private func makeFlow(
        tempDir: URL,
        hardware: HardwareInfo,
        parakeetModelProvider: (any ParakeetModelAvailabilityProvider)? = nil,
        withStateStore: Bool = false
    ) -> OnboardingFlow {
        OnboardingFlow(
            permissions: ParakeetPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: hardware),
            secretStore: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: tempDir.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            stateStore: withStateStore
                ? OnboardingStateStore(fileURL: tempDir.appendingPathComponent("onboarding.json"))
                : nil,
            parakeetModelProvider: parakeetModelProvider
        )
    }

    /// Drives a fresh flow to the voice step with the minimum permissions granted.
    private func flowAtVoiceStep(flow: OnboardingFlow) async {
        await flow.acknowledgeWelcome()
        _ = await flow.refreshPermissions()
        try? await flow.goTo(step: .voice)
    }

    @Test func parakeetAvailableOnAppleSiliconWithNeuralEngineButNeverDefault() {
        let rec = SpeechRecommendation.recommend(for: hardware(), locale: .ptBR)
        let parakeet = rec.options.first { $0.option == .parakeetLocal }
        #expect(parakeet?.isAvailableNow == true)
        #expect(parakeet?.badge == nil)
        #expect(parakeet?.isRecommended == false)
        // Default recommendation stays Apple Speech until pt-BR numbers exist.
        #expect(rec.recommended == .appleSpeech)
        #expect(parakeet?.note?.contains("16 GB") == true)
    }

    @Test func parakeetUnavailableWithoutNeuralEngineOrOnIntel() {
        let noANE = SpeechRecommendation.recommend(
            for: hardware(hasNeuralEngine: false), locale: .ptBR
        )
        #expect(noANE.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(noANE.options.first { $0.option == .parakeetLocal }?.badge == "em breve")

        let intel = SpeechRecommendation.recommend(
            for: hardware(chip: "Intel i7", arch: "x86_64", hasNeuralEngine: false, major: 15, minor: 4),
            locale: .en
        )
        #expect(intel.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(intel.options.first { $0.option == .parakeetLocal }?.badge == "coming soon")
        #expect(intel.recommended == .cloudBYOK)
    }

    @Test func parakeetKeepsCompactAndLowMemoryNotesWhileAvailable() {
        let eightGB = SpeechRecommendation.recommend(for: hardware(memoryGB: 8), locale: .en)
        let parakeet8 = eightGB.options.first { $0.option == .parakeetLocal }
        #expect(parakeet8?.isAvailableNow == true)
        #expect(parakeet8?.note?.contains("compact") == true)
    }

    @Test func selectParakeetSucceedsOnlyWhenModelReady() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let flow = makeFlow(
            tempDir: dir,
            hardware: hardware(),
            parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: .ready)
        )
        await flowAtVoiceStep(flow: flow)
        try await flow.selectSpeechEngine(.parakeetLocal)
        #expect(await flow.currentState().selectedSpeechEngine == .parakeetLocal)
    }

    @Test func selectParakeetRefusedWhenModelNotDownloaded() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for state in [ParakeetModelState.notDownloaded, .downloading, .error] {
            let flow = makeFlow(
                tempDir: dir,
                hardware: hardware(),
                parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: state)
            )
            await flowAtVoiceStep(flow: flow)
            do {
                try await flow.selectSpeechEngine(.parakeetLocal)
                Issue.record("Expected refusal for state \(state.rawValue)")
            } catch let error as VersaillesError {
                #expect("\(error)".contains("modelo não baixado"))
            }
            #expect(await flow.currentState().selectedSpeechEngine == nil)
        }
    }

    @Test func selectParakeetRefusedWhenNoPortWired() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let flow = makeFlow(tempDir: dir, hardware: hardware())
        await flowAtVoiceStep(flow: flow)
        await #expect(throws: VersaillesError.self) {
            try await flow.selectSpeechEngine(.parakeetLocal)
        }
        #expect(await flow.currentState().selectedSpeechEngine == nil)
    }

    @Test func appleSpeechSelectionUnaffectedByMissingParakeetPort() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let flow = makeFlow(tempDir: dir, hardware: hardware())
        await flowAtVoiceStep(flow: flow)
        try await flow.selectSpeechEngine(.appleSpeech)
        #expect(await flow.currentState().selectedSpeechEngine == .appleSpeech)
    }

    @Test func restoreDropsParakeetSelectionWhenModelNoLongerReady() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // First run: model ready, user selects Parakeet, state persists.
        let first = makeFlow(
            tempDir: dir,
            hardware: hardware(),
            parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: .ready),
            withStateStore: true
        )
        await flowAtVoiceStep(flow: first)
        try await first.selectSpeechEngine(.parakeetLocal)
        try await first.persist()

        // Second run: model gone (never downloaded on this install) -> selection dropped.
        let second = makeFlow(
            tempDir: dir,
            hardware: hardware(),
            parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: .notDownloaded),
            withStateStore: true
        )
        let restored = try await second.restoreIfPresent()
        #expect(restored == true)
        #expect(await second.currentState().selectedSpeechEngine == nil)
    }

    @Test func restoreKeepsParakeetSelectionWhenModelReady() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = makeFlow(
            tempDir: dir,
            hardware: hardware(),
            parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: .ready),
            withStateStore: true
        )
        await flowAtVoiceStep(flow: first)
        try await first.selectSpeechEngine(.parakeetLocal)
        try await first.persist()

        let second = makeFlow(
            tempDir: dir,
            hardware: hardware(),
            parakeetModelProvider: StaticParakeetModelAvailabilityProvider(state: .ready),
            withStateStore: true
        )
        _ = try await second.restoreIfPresent()
        #expect(await second.currentState().selectedSpeechEngine == .parakeetLocal)
    }
}
