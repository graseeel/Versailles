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

    @Test func parakeetRecommendedOnAppleSiliconWith16GBAndNeverPreselected() {
        let rec = SpeechRecommendation.recommend(for: hardware(), locale: .ptBR)
        let parakeet = rec.options.first { $0.option == .parakeetLocal }
        let apple = rec.options.first { $0.option == .appleSpeech }
        #expect(rec.recommended == .parakeetLocal)
        #expect(parakeet?.isAvailableNow == true)
        #expect(parakeet?.isRecommended == true)
        #expect(parakeet?.badge == "recomendado para o seu Mac")
        #expect(parakeet?.note?.contains("16 GB") == true)
        #expect(apple?.isAvailableNow == true)
        #expect(apple?.isRecommended == false)
        #expect(apple?.badge == nil)
        #expect(rec.reason.contains("Apple M4"))
        #expect(rec.reason.contains("16 GB"))
        #expect(rec.installedParakeetBytes == nil)
        #expect(rec.options.filter(\.isRecommended).map(\.option) == [rec.recommended])
    }

    @Test func parakeetRecommendationReflectsMeasuredInstalledModelSize() {
        let installed: Int64 = 632_163_378
        let rec = SpeechRecommendation.recommend(
            for: hardware(memoryGB: 16),
            locale: .ptBR,
            installedParakeetBytes: installed
        )
        #expect(rec.recommended == .parakeetLocal)
        #expect(rec.installedParakeetBytes == installed)
        #expect(rec.reason.contains("632 MB"))
        let parakeet = rec.options.first { $0.option == .parakeetLocal }
        #expect(parakeet?.note?.contains("632 MB") == true)
    }

    @Test func parakeetUnavailableWithoutNeuralEngineOrOnIntel() {
        let noANE = SpeechRecommendation.recommend(
            for: hardware(hasNeuralEngine: false, major: 15, minor: 4), locale: .ptBR
        )
        #expect(noANE.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(noANE.options.first { $0.option == .parakeetLocal }?.badge == "indisponível")
        #expect(noANE.recommended == .cloudBYOK)
        #expect(noANE.options.first { $0.option == .cloudBYOK }?.badge == "recomendado para o seu Mac")

        let noANEMacOS26 = SpeechRecommendation.recommend(
            for: hardware(hasNeuralEngine: false, major: 26, minor: 0), locale: .ptBR
        )
        #expect(noANEMacOS26.recommended == .appleSpeech)
        #expect(noANEMacOS26.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(noANEMacOS26.options.first { $0.option == .parakeetLocal }?.badge == "indisponível")

        let intel = SpeechRecommendation.recommend(
            for: hardware(chip: "Intel i7", arch: "x86_64", hasNeuralEngine: false, major: 15, minor: 4),
            locale: .en
        )
        #expect(intel.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(intel.options.first { $0.option == .parakeetLocal }?.badge == "unavailable")
        #expect(intel.options.first { $0.option == .appleSpeech }?.isAvailableNow == false)
        #expect(intel.options.first { $0.option == .appleSpeech }?.badge == "unavailable")
        #expect(intel.recommended == .cloudBYOK)
        #expect(intel.options.first { $0.option == .cloudBYOK }?.badge == "recommended for your Mac")
    }

    @Test func parakeetRecommendedOnMacOS15AppleSiliconWithSufficientMemory() {
        let m2MacOS15 = SpeechRecommendation.recommend(
            for: hardware(chip: "Apple M2", memoryGB: 8, major: 15, minor: 4),
            locale: .ptBR
        )
        #expect(m2MacOS15.recommended == .parakeetLocal)
        #expect(m2MacOS15.options.first { $0.option == .appleSpeech }?.isAvailableNow == false)
        #expect(m2MacOS15.options.first { $0.option == .parakeetLocal }?.isAvailableNow == true)
        #expect(m2MacOS15.options.first { $0.option == .parakeetLocal }?.badge == "recomendado para o seu Mac")
        #expect(m2MacOS15.reason.contains("macOS 26"))
        #expect(m2MacOS15.reason.contains("Apple M2"))

        let m1LowMemMacOS15 = SpeechRecommendation.recommend(
            for: hardware(chip: "Apple M1", memoryGB: 4, major: 15, minor: 4),
            locale: .ptBR
        )
        #expect(m1LowMemMacOS15.recommended == .cloudBYOK)
        #expect(m1LowMemMacOS15.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)
        #expect(m1LowMemMacOS15.options.first { $0.option == .parakeetLocal }?.badge == "indisponível")
        #expect(m1LowMemMacOS15.options.first { $0.option == .parakeetLocal }?.note?.contains("8 GB") == true)
    }

    @Test func eightGBMacOS26PrefersAppleSpeechWithHonestMemoryNote() {
        let eightGB = SpeechRecommendation.recommend(for: hardware(memoryGB: 8, major: 26, minor: 0), locale: .en)
        #expect(eightGB.recommended == .appleSpeech)
        #expect(eightGB.options.first { $0.option == .appleSpeech }?.isRecommended == true)
        #expect(eightGB.options.first { $0.option == .appleSpeech }?.badge == "recommended for your Mac")
        let parakeet8 = eightGB.options.first { $0.option == .parakeetLocal }
        #expect(parakeet8?.isAvailableNow == true)
        #expect(parakeet8?.isRecommended == false)
        #expect(parakeet8?.note?.contains("1.3 GB") == true)
        #expect(parakeet8?.note?.contains("compact") == false)

        let eightGBPt = SpeechRecommendation.recommend(for: hardware(memoryGB: 8, major: 26, minor: 0), locale: .ptBR)
        #expect(eightGBPt.recommended == .appleSpeech)
        #expect(eightGBPt.options.first { $0.option == .parakeetLocal }?.note?.contains("1,3 GB") == true)
        #expect(eightGBPt.options.first { $0.option == .parakeetLocal }?.note?.contains("compacto") == false)
    }

    @Test func lowMemoryAppleSiliconOnMacOS26DisablesParakeet() {
        let fourGB = SpeechRecommendation.recommend(for: hardware(memoryGB: 4, major: 26, minor: 0), locale: .ptBR)
        #expect(fourGB.recommended == .appleSpeech)
        let parakeet = fourGB.options.first { $0.option == .parakeetLocal }
        #expect(parakeet?.isAvailableNow == false)
        #expect(parakeet?.badge == "indisponível")
        #expect(parakeet?.note?.contains("8 GB") == true)
    }

    @Test func measureModelDirectorySumsNestedFilesAndSkipsSymlinks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(SpeechRecommendation.measureParakeetModelBytes(in: dir) == nil)

        let modelDir = dir.appendingPathComponent(SpeechRecommendation.parakeetModelDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        #expect(SpeechRecommendation.measureParakeetModelBytes(in: dir) == nil)

        let nested = modelDir.appendingPathComponent("Encoder.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_500).write(to: modelDir.appendingPathComponent("config.json"))
        try Data(repeating: 2, count: 2_500).write(to: nested.appendingPathComponent("weight.bin"))

        let outsideFile = dir.appendingPathComponent("outside.bin")
        try Data(repeating: 3, count: 9_999).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: modelDir.appendingPathComponent("escape.bin"),
            withDestinationURL: outsideFile
        )

        #expect(SpeechRecommendation.measureParakeetModelBytes(in: dir) == 4_000)

        let rec = SpeechRecommendation.recommend(for: hardware(), locale: .ptBR, modelsDirectory: dir)
        #expect(rec.installedParakeetBytes == 4_000)
    }

    @Test func flowMeasuresInjectedParakeetDirectoryWithoutPreselecting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelDir = dir.appendingPathComponent("custom-parakeet", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 5_000_000).write(to: modelDir.appendingPathComponent("weights.bin"))

        let flow = OnboardingFlow(
            permissions: ParakeetPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: hardware()),
            secretStore: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            parakeetModelDirectory: modelDir
        )
        #expect(await flow.currentState().selectedSpeechEngine == nil)
        let rec = await flow.evaluateSpeechRecommendation()
        #expect(rec.recommended == .parakeetLocal)
        #expect(rec.installedParakeetBytes == 5_000_000)
        #expect(rec.reason.contains("5 MB"))
        #expect(await flow.currentState().selectedSpeechEngine == nil)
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
