import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

private actor MutablePermissionsFake: PermissionsProvider {
    var statuses: [Permission: PermissionStatus]
    var requestCalls: [Permission] = []
    var openedSettings: [Permission] = []

    init(statuses: [Permission: PermissionStatus] = [:]) {
        self.statuses = statuses
    }

    func setStatus(_ status: PermissionStatus, for permission: Permission) {
        statuses[permission] = status
    }

    func status(_ permission: Permission) async -> PermissionStatus {
        statuses[permission] ?? .notDetermined
    }

    func request(_ permission: Permission) async -> PermissionStatus {
        requestCalls.append(permission)
        let current = statuses[permission] ?? .notDetermined
        return current
    }

    func openSystemSettings(for permission: Permission) async {
        openedSettings.append(permission)
    }

    func recordedRequestCalls() -> [Permission] { requestCalls }
    func recordedOpenedSettings() -> [Permission] { openedSettings }
}

@Suite("Onboarding")
struct OnboardingTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-onboarding-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeHardware(
        chip: String = "Apple M4",
        arch: String = "arm64",
        memoryGB: UInt64 = 16,
        hasNeuralEngine: Bool = true,
        osName: String = "macOS",
        major: Int = 27,
        minor: Int = 3,
        patch: Int = 0
    ) -> HardwareInfo {
        HardwareInfo(
            chip: chip,
            architecture: arch,
            physicalMemoryBytes: memoryGB * 1_073_741_824,
            performanceCores: 4,
            efficiencyCores: 6,
            hasNeuralEngine: hasNeuralEngine,
            osName: osName,
            osVersion: OSVersion(major: major, minor: minor, patch: patch)
        )
    }

    private func makeFlow(
        tempDir: URL,
        permissions: any PermissionsProvider,
        hardware: HardwareInfo,
        secretStore: any SecretStore = InMemorySecretStore(),
        platformFactories: PlatformProviderFactories = PlatformProviderFactories(),
        connectionTester: @escaping OnboardingConnectionTester = OnboardingFlow.defaultConnectionTester
    ) -> OnboardingFlow {
        OnboardingFlow(
            permissions: permissions,
            hardware: FakeHardwareProfile(hardwareInfo: hardware),
            secretStore: secretStore,
            configurationStore: ConfigurationStore(fileURL: tempDir.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            platformFactories: platformFactories,
            connectionTester: connectionTester,
            stateStore: OnboardingStateStore(fileURL: tempDir.appendingPathComponent("onboarding.json"))
        )
    }

    @Test func completesFullFlowEnforcingStepPrerequisites() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
            .microphone: .denied,
            .speechRecognition: .notDetermined,
        ])
        let secrets = InMemorySecretStore()
        let flow = makeFlow(
            tempDir: dir,
            permissions: perms,
            hardware: makeHardware(major: 27, minor: 3)
        )
        let flowWithSecrets = makeFlow(
            tempDir: dir,
            permissions: perms,
            hardware: makeHardware(major: 27, minor: 3),
            secretStore: secrets
        )
        _ = flow

        // Welcome cannot advance before acknowledgment.
        await #expect(throws: VersaillesError.self) {
            try await flowWithSecrets.advance()
        }
        await flowWithSecrets.acknowledgeWelcome()
        #expect(try await flowWithSecrets.advance() == .permissions)

        // Permissions step advances when minimum required permissions are granted (mic/speech optional).
        let items = await flowWithSecrets.refreshPermissions()
        #expect(items.count == 5)
        #expect(await perms.recordedRequestCalls().isEmpty)
        #expect(try await flowWithSecrets.advance() == .voice)

        // Voice step requires selection or skip.
        await #expect(throws: VersaillesError.self) {
            try await flowWithSecrets.advance()
        }
        try await flowWithSecrets.selectSpeechEngine(.appleSpeech)
        #expect(try await flowWithSecrets.advance() == .providers)

        // Providers step requires decision key or FastPath-only mode.
        await #expect(throws: VersaillesError.self) {
            try await flowWithSecrets.advance()
        }
        try await flowWithSecrets.saveAPIKey("jev-secret-value-123", for: SecretRef(name: "provider.jev.apiKey"), isDecisionProvider: true)
        #expect(try await flowWithSecrets.advance() == .shortcutAndDemo)

        // Shortcut & demo step requires shortcut + demo completion.
        await #expect(throws: VersaillesError.self) {
            try await flowWithSecrets.advance()
        }
        try await flowWithSecrets.setGlobalShortcut("Command+Shift+Space")
        #expect(await flowWithSecrets.demoCommand() == "abre a Calculadora")
        try await flowWithSecrets.markDemoCompleted()
        #expect(try await flowWithSecrets.advance() == .completed)
        #expect(await flowWithSecrets.currentDescriptor().isComplete)

        // Ensure key lives only in SecretStore, never in onboarding.json.
        try await flowWithSecrets.persist()
        let savedStateJSON = try String(contentsOf: dir.appendingPathComponent("onboarding.json"), encoding: .utf8)
        #expect(!savedStateJSON.contains("jev-secret-value-123"))
        #expect(try await secrets.secret(for: SecretRef(name: "provider.jev.apiKey"))?.reveal() == "jev-secret-value-123")
    }

    @Test func permissionsDeniedThenGrantedOnForegroundRevalidationAndNeverAutoRequests() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .denied,
            .screenRecording: .notDetermined,
            .inputMonitoring: .denied,
        ])
        let flow = makeFlow(tempDir: dir, permissions: perms, hardware: makeHardware(major: 27, minor: 3))
        await flow.acknowledgeWelcome()
        try await flow.advance()

        let firstCheck = await flow.refreshPermissions()
        #expect(firstCheck.first(where: { $0.permission == .accessibility })?.status == .denied)
        #expect(await flow.hasMinimumPermissions() == false)
        await #expect(throws: VersaillesError.self) {
            try await flow.advance()
        }

        // User taps "Abrir Ajustes" manually.
        await flow.openSystemSettings(for: .accessibility)
        #expect(await perms.recordedOpenedSettings() == [.accessibility])
        #expect(await perms.recordedRequestCalls().isEmpty)

        // User grants permissions in System Settings and returns to foreground -> revalidate.
        await perms.setStatus(.granted, for: .accessibility)
        await perms.setStatus(.granted, for: .screenRecording)
        await perms.setStatus(.granted, for: .inputMonitoring)

        let secondCheck = await flow.refreshPermissions()
        #expect(secondCheck.first(where: { $0.permission == .accessibility })?.status == .granted)
        #expect(await flow.hasMinimumPermissions() == true)
        #expect(await perms.recordedRequestCalls().isEmpty)
        #expect(try await flow.advance() == .voice)
    }

    @Test func adaptsPermissionPanelNameByMacOSVersionAndLocale() {
        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .ptBR) == "Ignorar Proteção do Sistema e dos Apps")
        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .en) == "System & App Protection Override")
        #expect(OnboardingStrings.permissionPanelName(.screenRecording, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .ptBR) == "Ignorar Proteção do Sistema e dos Apps")

        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 27, minor: 2, patch: 1), locale: .ptBR) == "Controle de Dispositivo e Acesso a Dados")
        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 27, minor: 0, patch: 0), locale: .en) == "Device Control and Data Access")

        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 26, minor: 1, patch: 0), locale: .ptBR) == "Acessibilidade")
        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 26, minor: 1, patch: 0), locale: .en) == "Accessibility")
    }

    @Test func recommendsSpeechEngineByHardwareAndOSVersion() async {
        let m4Sixteen = makeHardware(chip: "Apple M4", arch: "arm64", memoryGB: 16, hasNeuralEngine: true, major: 27, minor: 3)
        let rec27 = SpeechRecommendation.recommend(for: m4Sixteen, locale: .ptBR)
        #expect(rec27.recommended == .parakeetLocal)
        let parakeet27 = rec27.options.first { $0.option == .parakeetLocal }
        #expect(parakeet27?.isAvailableNow == true)
        #expect(parakeet27?.isRecommended == true)
        #expect(parakeet27?.badge == "recomendado para o seu Mac")
        #expect(parakeet27?.note?.contains("16 GB") == true)
        #expect(rec27.options.first { $0.option == .appleSpeech }?.isAvailableNow == true)

        let m2Eight = makeHardware(chip: "Apple M2", arch: "arm64", memoryGB: 8, hasNeuralEngine: true, major: 26, minor: 0)
        let rec26 = SpeechRecommendation.recommend(for: m2Eight, locale: .en)
        #expect(rec26.recommended == .appleSpeech)
        #expect(rec26.options.first { $0.option == .appleSpeech }?.badge == "recommended for your Mac")
        #expect(rec26.options.first { $0.option == .parakeetLocal }?.isAvailableNow == true)
        #expect(rec26.options.first { $0.option == .parakeetLocal }?.badge == nil)
        #expect(rec26.options.first { $0.option == .parakeetLocal }?.note?.contains("1.3 GB") == true)

        let macOS15Intel = makeHardware(chip: "Intel i7", arch: "x86_64", memoryGB: 16, hasNeuralEngine: false, major: 15, minor: 4)
        let rec15 = SpeechRecommendation.recommend(for: macOS15Intel, locale: .ptBR)
        #expect(rec15.recommended == .cloudBYOK)
        #expect(rec15.options.first { $0.option == .appleSpeech }?.isAvailableNow == false)
        #expect(rec15.options.first { $0.option == .parakeetLocal }?.isAvailableNow == false)

        // Flow rejects selecting Parakeet while its model is not downloaded (no port wired -> notDownloaded).
        if let dir = try? makeTempDir() {
            defer { try? FileManager.default.removeItem(at: dir) }
            let flow = makeFlow(tempDir: dir, permissions: MutablePermissionsFake(), hardware: m4Sixteen)
            await #expect(throws: VersaillesError.self) {
                try await flow.selectSpeechEngine(.parakeetLocal)
            }
        }
    }

    @Test func allowsSkippingOptionalStepsAndBlocksSkippingRequiredSteps() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        let flow = makeFlow(tempDir: dir, permissions: perms, hardware: makeHardware())

        // Cannot skip welcome or permissions.
        await #expect(throws: VersaillesError.self) {
            try await flow.skipCurrentStep()
        }
        await flow.acknowledgeWelcome()
        try await flow.advance()
        await #expect(throws: VersaillesError.self) {
            try await flow.skipCurrentStep()
        }

        _ = await flow.refreshPermissions()
        try await flow.advance() // -> voice

        // Can skip voice and providers (enables FastPath-only mode).
        #expect(try await flow.skipCurrentStep() == .providers)
        #expect(try await flow.skipCurrentStep() == .shortcutAndDemo)

        let state = await flow.currentState()
        #expect(state.skippedSteps == [.voice, .providers])
        #expect(state.fastPathOnlyMode == true)
    }

    @Test func persistsAndResumesStateWith0600PermissionsAndRejectsUnknownVersion() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        let flow1 = makeFlow(tempDir: dir, permissions: perms, hardware: makeHardware())
        await flow1.acknowledgeWelcome()
        try await flow1.advance()
        _ = await flow1.refreshPermissions()
        try await flow1.advance()
        try await flow1.skipCurrentStep() // voice -> providers
        await flow1.setLocale(.en)
        try await flow1.persist()

        let stateURL = dir.appendingPathComponent("onboarding.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: stateURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let flow2 = makeFlow(tempDir: dir, permissions: perms, hardware: makeHardware())
        #expect(try await flow2.restoreIfPresent() == true)
        let restored = await flow2.currentState()
        #expect(restored.currentStep == .providers)
        #expect(restored.skippedSteps.contains(.voice))
        #expect(restored.locale == .en)
        #expect(await flow2.currentDescriptor().title == "Providers and keys")

        // Unknown schema version throws VersaillesError.unsupported.
        let futureURL = dir.appendingPathComponent("future.json")
        try Data(#"{"version":99,"currentStep":"welcome"}"#.utf8).write(to: futureURL)
        let futureStore = OnboardingStateStore(fileURL: futureURL)
        #expect(throws: VersaillesError.self) {
            _ = try futureStore.loadIfPresent()
        }
    }

    @Test func testsConnectionWithInjectedTesterSuccessAndFailure() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-fake-token"), for: SecretRef(name: "provider.jev.apiKey"))

        let factories = PlatformProviderFactories(
            makeJev: { entry, _, _ in
                FakeDecisionProvider(id: entry.id, displayName: "Jev", capabilities: entry.capabilities)
            }
        )

        let config = ProvidersConfiguration(providers: [.jev()])
        let successFlow = makeFlow(
            tempDir: dir,
            permissions: MutablePermissionsFake(),
            hardware: makeHardware(),
            secretStore: secrets,
            platformFactories: factories,
            connectionTester: { buildResult, _ in
                guard let decision = await buildResult.registry.decisionProvider() else {
                    return .failed(providerID: ProviderID(rawValue: "jev"), message: "Missing")
                }
                return .passed(providerID: decision.id, detail: "OK (fake)")
            }
        )
        let okResult = await successFlow.testConnection(configuration: config)
        #expect(okResult == .passed(providerID: ProviderID(rawValue: "jev"), detail: "OK (fake)"))

        // Failure case using default offline tester when key is absent.
        let failFlow = makeFlow(
            tempDir: dir,
            permissions: MutablePermissionsFake(),
            hardware: makeHardware(),
            secretStore: InMemorySecretStore(),
            platformFactories: factories
        )
        let failResult = await failFlow.testConnection(configuration: config)
        guard case let .failed(providerID, message) = failResult else {
            Issue.record("Expected failed connection test, got \(failResult)")
            return
        }
        #expect(providerID == ProviderID(rawValue: "jev"))
        #expect(!message.contains("jev-fake-token"))
        #expect(message.contains("secretRef"))
    }

    // MARK: - Review Probes & Revalidation Regressions

    @Test func tamperedOnboardingJSONCannotMarkStepsCompleteOnRestore() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stateURL = dir.appendingPathComponent("onboarding.json")
        let tamperedJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "completedSteps": ["welcome", "permissions", "voice", "providers", "shortcutAndDemo", "completed"],
          "skippedSteps": [],
          "welcomeAcknowledged": true,
          "permissionStatuses": {
            "accessibility": "granted",
            "screenRecording": "granted",
            "inputMonitoring": "granted"
          },
          "selectedSpeechEngine": "appleSpeech",
          "fastPathOnlyMode": false,
          "configuredDecisionKeyPresent": true,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(tamperedJSON.utf8).write(to: stateURL)

        // Real world: permissions denied, SecretStore empty, macOS 15/Intel (appleSpeech unavailable).
        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .denied,
            .screenRecording: .denied,
            .inputMonitoring: .denied,
        ])
        let flow = makeFlow(
            tempDir: dir,
            permissions: perms,
            hardware: makeHardware(chip: "Intel i7", arch: "x86_64", memoryGB: 16, hasNeuralEngine: false, major: 15, minor: 4)
        )
        #expect(try await flow.restoreIfPresent() == true)
        let restored = await flow.currentState()
        #expect(restored.currentStep == .permissions)
        #expect(restored.completedSteps == [.welcome])
        #expect(restored.selectedSpeechEngine == nil)
        #expect(restored.configuredDecisionKeyPresent == false)
        #expect(await flow.isStepSatisfied(.completed) == false)
        #expect(await flow.currentDescriptor().isComplete == false)
        #expect(await perms.recordedRequestCalls().isEmpty)

        // Even if permissions ARE granted and voice skipped, fake configuredDecisionKeyPresent=true must be overturned.
        let grantedPerms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        let tamperedKeyJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "completedSteps": ["welcome", "permissions", "providers", "shortcutAndDemo", "completed"],
          "skippedSteps": ["voice"],
          "welcomeAcknowledged": true,
          "permissionStatuses": {
            "accessibility": "granted",
            "screenRecording": "granted",
            "inputMonitoring": "granted"
          },
          "fastPathOnlyMode": false,
          "configuredDecisionKeyPresent": true,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(tamperedKeyJSON.utf8).write(to: stateURL)
        let flow2 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware())
        #expect(try await flow2.restoreIfPresent() == true)
        #expect(await flow2.currentState().currentStep == .providers)
        #expect(await flow2.currentState().configuredDecisionKeyPresent == false)
        #expect(await flow2.isStepSatisfied(.completed) == false)
    }

    @Test func blocksGoToForwardAndOutOfOrderMutators() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let flow = makeFlow(tempDir: dir, permissions: MutablePermissionsFake(), hardware: makeHardware())

        // Fresh flow: cannot jump forward to completed or any later step.
        await #expect(throws: VersaillesError.self) {
            try await flow.goTo(step: .completed)
        }
        await #expect(throws: VersaillesError.self) {
            try await flow.goTo(step: .providers)
        }
        #expect(await flow.currentState().currentStep == .welcome)
        #expect(await flow.isStepSatisfied(.completed) == false)

        // Mutators out of order must fail.
        await #expect(throws: VersaillesError.self) {
            try await flow.selectSpeechEngine(.cloudBYOK)
        }
        await #expect(throws: VersaillesError.self) {
            try await flow.saveAPIKey("jev-secret-value-123", for: SecretRef(name: "provider.jev.apiKey"), isDecisionProvider: true)
        }
        await #expect(throws: VersaillesError.self) {
            try await flow.setFastPathOnlyMode(true)
        }
        await #expect(throws: VersaillesError.self) {
            try await flow.setGlobalShortcut("Command+Shift+Space")
        }
        await #expect(throws: VersaillesError.self) {
            try await flow.markDemoCompleted()
        }

        // Backward navigation remains allowed once past a step.
        await flow.acknowledgeWelcome()
        try await flow.advance() // -> permissions
        try await flow.goTo(step: .welcome)
        #expect(await flow.currentState().currentStep == .welcome)
    }

    @Test func localOnlyChoiceIsOneChoiceWhereWelcomeAndSettingsReadIt() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = OnboardingStateStore(fileURL: dir.appendingPathComponent("onboarding.json"))

        #expect(try LocalOnlyChoice.isOn(in: store) == false)
        try LocalOnlyChoice.set(true, in: store)
        #expect(try LocalOnlyChoice.isOn(in: store) == true)
        #expect(try #require(try store.loadIfPresent()).fastPathOnlyMode == true)

        // Turning it off takes the providers step out of the skipped ones, together with the flags.
        try LocalOnlyChoice.set(true, in: store)
        var state = try #require(try store.loadIfPresent())
        state.skippedSteps.insert(.providers)
        try store.save(state)
        try LocalOnlyChoice.set(false, in: store)
        #expect(try LocalOnlyChoice.isOn(in: store) == false)
        #expect(try #require(try store.loadIfPresent()).skippedSteps.contains(.providers) == false)
    }

    @Test func onboardingStateStoreEnforcesStrictSchemaNoFreeStringsAndFixes0755Dir() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("onboarding-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subDir.path)
        let stateURL = subDir.appendingPathComponent("onboarding.json")
        let store = OnboardingStateStore(fileURL: stateURL)

        // Secret in globalShortcut rejected without writing.
        var badShortcut = OnboardingState(globalShortcut: "sk-proj-forbiddenvalue123456")
        #expect(throws: VersaillesError.self) {
            try store.save(badShortcut)
        }
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))

        // Arbitrary free string in globalShortcut rejected.
        badShortcut.globalShortcut = "press my favorite keys please"
        #expect(throws: VersaillesError.self) {
            try store.save(badShortcut)
        }

        // Arbitrary free string in lastConnectionTest.message rejected.
        let badConnState = OnboardingState(
            lastConnectionTest: .failed(providerID: ProviderID(rawValue: "jev"), message: "arbitrary error with secret")
        )
        #expect(throws: VersaillesError.self) {
            try store.save(badConnState)
        }

        // Extra unknown field in JSON rejected without echoing.
        let extraKeyJSON = #"{"version":1,"currentStep":"welcome","apiKey":"sk-proj-forbiddenvalue123456"}"#
        do {
            _ = try OnboardingStateStore.decode(Data(extraKeyJSON.utf8))
            Issue.record("Expected rejection for unknown apiKey field in onboarding.json")
        } catch let error as VersaillesError {
            guard case let .invalidInput(message) = error else {
                Issue.record("Expected .invalidInput, got \(error)")
                return
            }
            #expect(!message.contains("forbiddenvalue"))
            #expect(!message.contains("apiKey"))
        }

        // Unknown permission key in permissionStatuses rejected.
        let badPermKeyJSON = #"{"version":1,"currentStep":"welcome","permissionStatuses":{"unknownPerm":"granted"}}"#
        #expect(throws: VersaillesError.self) {
            _ = try OnboardingStateStore.decode(Data(badPermKeyJSON.utf8))
        }

        // Duplicate key rejected.
        let dupKeyJSON = #"{"version":1,"currentStep":"welcome","version":2}"#
        #expect(throws: VersaillesError.self) {
            _ = try OnboardingStateStore.decode(Data(dupKeyJSON.utf8))
        }

        // Valid save fixes 0755 dir -> 0700 and writes file as 0600.
        try store.save(OnboardingState(
            globalShortcut: "Command+Shift+Space",
            lastConnectionTest: .passed(providerID: ProviderID(rawValue: "jev"), detail: "decision_ready")
        ))
        let dirMode = (try FileManager.default.attributesOfItem(atPath: subDir.path)[.posixPermissions] as? NSNumber)?.intValue
        let fileMode = (try FileManager.default.attributesOfItem(atPath: stateURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirMode == 0o700)
        #expect(fileMode == 0o600)
    }

    @Test func rejectsUnavailableSpeechEngineAndUnverifiedSaveAPIKey() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        // macOS 15/Intel: Apple Speech is unavailable.
        let intelFlow = makeFlow(
            tempDir: dir,
            permissions: perms,
            hardware: makeHardware(chip: "Intel i7", arch: "x86_64", memoryGB: 16, hasNeuralEngine: false, major: 15, minor: 4)
        )
        await intelFlow.acknowledgeWelcome()
        try await intelFlow.advance()
        _ = await intelFlow.refreshPermissions()
        try await intelFlow.advance() // -> voice

        await #expect(throws: VersaillesError.self) {
            try await intelFlow.selectSpeechEngine(.appleSpeech)
        }
        try await intelFlow.selectSpeechEngine(.cloudBYOK)
        try await intelFlow.advance() // -> providers

        // Lying isDecisionProvider: true with unrelated ref does NOT satisfy decision step.
        try await intelFlow.saveAPIKey("valid-length-key-1234", for: SecretRef(name: "unrelated.ref"), isDecisionProvider: true)
        #expect(await intelFlow.currentState().configuredDecisionKeyPresent == false)
        #expect(await intelFlow.isStepSatisfied(.providers) == false)

        // Generator ref does NOT satisfy decision step either.
        try await intelFlow.saveAPIKey("openai-key-value-1234", for: SecretRef(name: "provider.openai.apiKey"), isDecisionProvider: true)
        #expect(await intelFlow.currentState().configuredDecisionKeyPresent == false)

        // Short 1-char key rejected.
        await #expect(throws: VersaillesError.self) {
            try await intelFlow.saveAPIKey("x", for: SecretRef(name: "provider.jev.apiKey"), isDecisionProvider: true)
        }

        // Silent-drop SecretStore must fail read-back confirmation.
        struct DroppingSecretStore: SecretStore {
            func secret(for ref: SecretRef) async throws -> Secret? { nil }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
            func removeSecret(for ref: SecretRef) async throws {}
        }
        let dropFlow = makeFlow(
            tempDir: dir,
            permissions: perms,
            hardware: makeHardware(),
            secretStore: DroppingSecretStore()
        )
        await dropFlow.acknowledgeWelcome()
        try await dropFlow.advance()
        _ = await dropFlow.refreshPermissions()
        try await dropFlow.advance()
        try await dropFlow.skipCurrentStep() // -> providers
        await #expect(throws: VersaillesError.self) {
            try await dropFlow.saveAPIKey("jev-secret-value-1234", for: SecretRef(name: "provider.jev.apiKey"))
        }
        #expect(await dropFlow.currentState().configuredDecisionKeyPresent == false)
    }

    @Test func refreshDecisionKeyStatusSyncsCompletedStepsAndHandlesCorruptConfig() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let perms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])
        let secrets = InMemorySecretStore()
        let flow = makeFlow(tempDir: dir, permissions: perms, hardware: makeHardware(), secretStore: secrets)
        await flow.acknowledgeWelcome()
        try await flow.advance()
        _ = await flow.refreshPermissions()
        try await flow.advance()
        try await flow.skipCurrentStep() // -> providers
        try await flow.saveAPIKey("jev-secret-value-1234", for: SecretRef(name: "provider.jev.apiKey"))
        #expect(await flow.currentState().completedSteps.contains(.providers))

        // Generator-only config: decision key absent AND completedSteps must not falsely retain .providers.
        let generatorOnly = ProvidersConfiguration(providers: [.openAI()])
        #expect(await flow.refreshDecisionKeyStatus(configuration: generatorOnly) == false)
        let afterGenOnly = await flow.currentState()
        #expect(afterGenOnly.configuredDecisionKeyPresent == false)
        #expect(!afterGenOnly.completedSteps.contains(.providers))

        // Corrupt providers.json must be treated as undetermined (false), not silently falling back to .defaults.
        try Data("{corrupt".utf8).write(to: dir.appendingPathComponent("providers.json"))
        #expect(await flow.refreshDecisionKeyStatus() == false)
        #expect(await flow.currentState().configuredDecisionKeyPresent == false)
    }

    @Test func defaultConnectionTesterFailsWhenDecisionMissingAndUsesZeroNetwork() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let secrets = InMemorySecretStore()
        // Only OpenAI key present; Jev (decision) is missing its key.
        try await secrets.setSecret(Secret("openai-key-value-1234"), for: SecretRef(name: "provider.openai.apiKey"))
        let transport = MockHTTPTransport()
        let flow = OnboardingFlow(
            permissions: MutablePermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: makeHardware()),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: transport,
            stateStore: OnboardingStateStore(fileURL: dir.appendingPathComponent("onboarding.json"))
        )

        let config = ProvidersConfiguration(providers: [.jev(), .openAI()])
        let result = await flow.testConnection(configuration: config)
        guard case let .failed(providerID, _) = result else {
            Issue.record("Expected failure when configured decision provider is missing key, got \(result)")
            return
        }
        #expect(providerID == ProviderID(rawValue: "jev"))
        #expect(transport.recordedRequests().isEmpty)

        // Persisted lastConnectionTest uses only closed status code, never free message text.
        guard case let .failed(_, persistedCode) = await flow.currentState().lastConnectionTest else {
            Issue.record("Expected persisted failed status code")
            return
        }
        #expect(OnboardingStateValidator.allowedConnectionTestCodes.contains(persistedCode))
    }

    @Test func checksPermissionPanelBoundariesFor27_2And27_3AndIntelSTT() {
        // Screen Recording & Input Monitoring boundaries.
        #expect(OnboardingStrings.permissionPanelName(.screenRecording, osVersion: OSVersion(major: 27, minor: 2, patch: 9), locale: .ptBR) == "Gravação do Áudio do Sistema e da Tela")
        #expect(OnboardingStrings.permissionPanelName(.inputMonitoring, osVersion: OSVersion(major: 27, minor: 2, patch: 9), locale: .ptBR) == "Monitoração de Entrada")
        #expect(OnboardingStrings.permissionPanelName(.inputMonitoring, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .ptBR) == "Ignorar Proteção do Sistema e dos Apps")
        #expect(OnboardingStrings.permissionPanelName(.accessibility, osVersion: OSVersion(major: 28, minor: 0, patch: 0), locale: .ptBR) == "Ignorar Proteção do Sistema e dos Apps")
        #expect(OnboardingStrings.permissionPanelName(.microphone, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .ptBR) == "Microfone")
        #expect(OnboardingStrings.permissionPanelName(.speechRecognition, osVersion: OSVersion(major: 27, minor: 3, patch: 0), locale: .ptBR) == "Reconhecimento de Fala")

        // Empty osName falls back to cloudBYOK; 7 GiB warns >= 8 GB.
        let emptyOS = makeHardware(memoryGB: 7, osName: "", major: 26, minor: 0)
        let recEmpty = SpeechRecommendation.recommend(for: emptyOS, locale: .ptBR)
        #expect(recEmpty.recommended == .cloudBYOK)
        #expect(recEmpty.options.first(where: { $0.option == .parakeetLocal })?.note?.contains("8 GB") == true)
    }

    @Test func restoreRecalculatesFastPathOnlyModeAndKeepsUIFlagsCoherent() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stateURL = dir.appendingPathComponent("onboarding.json")
        let grantedPerms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])

        // 1. R3-b probe: forged derived fastPathOnlyMode=true WITHOUT explicit user choice
        // and no decision key in SecretStore -> capped at providers, fastPathOnlyMode=false, demoCompleted reset.
        let forgedFastPathJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "completedSteps": ["welcome", "permissions", "providers", "shortcutAndDemo", "completed"],
          "skippedSteps": ["voice"],
          "welcomeAcknowledged": true,
          "permissionStatuses": {
            "accessibility": "granted",
            "screenRecording": "granted",
            "inputMonitoring": "granted"
          },
          "fastPathOnlyMode": true,
          "configuredDecisionKeyPresent": false,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(forgedFastPathJSON.utf8).write(to: stateURL)

        let flow1 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware())
        #expect(try await flow1.restoreIfPresent() == true)
        let state1 = await flow1.currentState()
        #expect(state1.currentStep == .providers)
        #expect(state1.fastPathOnlyMode == false)
        #expect(state1.fastPathOnlyUserChoice == false)
        #expect(state1.welcomeAcknowledged == true)
        #expect(state1.demoCompleted == false)
        #expect(await flow1.isStepSatisfied(.completed) == false)

        // 2. Explicit user choice (fastPathOnlyUserChoice=true) survives restore even when a valid key exists.
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-real-secret-123"), for: SecretRef(name: "provider.jev.apiKey"))
        let explicitChoiceJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "skippedSteps": ["voice", "providers"],
          "welcomeAcknowledged": true,
          "fastPathOnlyMode": false,
          "fastPathOnlyUserChoice": true,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(explicitChoiceJSON.utf8).write(to: stateURL)

        let flow2 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware(), secretStore: secrets)
        #expect(try await flow2.restoreIfPresent() == true)
        let state2 = await flow2.currentState()
        #expect(state2.currentStep == .completed)
        #expect(state2.configuredDecisionKeyPresent == true)
        #expect(state2.fastPathOnlyUserChoice == true)
        #expect(state2.fastPathOnlyMode == true)

        // 3. Valid key + fastPathOnlyUserChoice=false recalculates derived fastPathOnlyMode to false.
        let derivedFalseJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "skippedSteps": ["voice"],
          "welcomeAcknowledged": true,
          "fastPathOnlyMode": true,
          "fastPathOnlyUserChoice": false,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(derivedFalseJSON.utf8).write(to: stateURL)

        let flow3 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware(), secretStore: secrets)
        #expect(try await flow3.restoreIfPresent() == true)
        let state3 = await flow3.currentState()
        #expect(state3.currentStep == .completed)
        #expect(state3.configuredDecisionKeyPresent == true)
        #expect(state3.fastPathOnlyUserChoice == false)
        #expect(state3.fastPathOnlyMode == false)

        // 4. Restored step at welcome resets both welcomeAcknowledged and demoCompleted.
        let atWelcomeJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "welcome",
          "welcomeAcknowledged": true,
          "demoCompleted": true,
          "globalShortcut": "Option+Space",
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(atWelcomeJSON.utf8).write(to: stateURL)

        let flow4 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware())
        #expect(try await flow4.restoreIfPresent() == true)
        let state4 = await flow4.currentState()
        #expect(state4.currentStep == .welcome)
        #expect(state4.welcomeAcknowledged == false)
        #expect(state4.demoCompleted == false)
        #expect(state4.completedSteps.isEmpty)

        // 5. Restored step at permissions keeps welcomeAcknowledged=true but resets demoCompleted=false.
        let atPermissionsJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "permissions",
          "welcomeAcknowledged": true,
          "demoCompleted": true,
          "globalShortcut": "Option+Space",
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(atPermissionsJSON.utf8).write(to: stateURL)

        let flow5 = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware())
        #expect(try await flow5.restoreIfPresent() == true)
        let state5 = await flow5.currentState()
        #expect(state5.currentStep == .permissions)
        #expect(state5.welcomeAcknowledged == true)
        #expect(state5.demoCompleted == false)
    }

    @Test func restoreAllowsExplicitLocalOnlyChoiceWithoutKeyByDesign() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stateURL = dir.appendingPathComponent("onboarding.json")
        let grantedPerms = MutablePermissionsFake(statuses: [
            .accessibility: .granted,
            .screenRecording: .granted,
            .inputMonitoring: .granted,
        ])

        // Review finding 1 probe, locked as intentional design:
        // `fastPathOnlyUserChoice=true` with `demoCompleted=true` and no decision key
        // represents the user's explicit local-only mode. The file belongs to the user,
        // so restoring it as completed introduces no privilege escalation.
        let localOnlyJSON = """
        {
          "version": 1,
          "locale": "pt-BR",
          "currentStep": "completed",
          "completedSteps": ["welcome", "permissions", "providers", "shortcutAndDemo", "completed"],
          "skippedSteps": ["voice", "providers"],
          "welcomeAcknowledged": true,
          "permissionStatuses": {
            "accessibility": "granted",
            "screenRecording": "granted",
            "inputMonitoring": "granted"
          },
          "fastPathOnlyMode": true,
          "fastPathOnlyUserChoice": true,
          "configuredDecisionKeyPresent": false,
          "globalShortcut": "Option+Space",
          "demoCompleted": true,
          "lastConnectionTest": { "idle": {} }
        }
        """
        try Data(localOnlyJSON.utf8).write(to: stateURL)

        let flow = makeFlow(tempDir: dir, permissions: grantedPerms, hardware: makeHardware())
        #expect(try await flow.restoreIfPresent() == true)
        let state = await flow.currentState()
        #expect(state.currentStep == .completed)
        #expect(state.configuredDecisionKeyPresent == false)
        #expect(state.fastPathOnlyUserChoice == true)
        #expect(state.fastPathOnlyMode == true)
        #expect(state.demoCompleted == true)
        #expect(await flow.isStepSatisfied(.providers) == true)
        #expect(await flow.isStepSatisfied(.completed) == true)
    }

    // Darwin branch of the default directory (Application Support),
    // exercised on any host through the injectable resolver; the Linux
    // XDG branch is covered in ConfigurationTests.
    @Test func darwinDefaultDirectoryUsesApplicationSupport() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

        let withAppSupport = PortableStorageDirectory.versaillesDirectory(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg-config"],
            homeDirectory: home,
            isLinux: false,
            applicationSupportDirectory: URL(fileURLWithPath: "/Users/tester/Library/Application Support", isDirectory: true)
        )
        #expect(withAppSupport.path == "/Users/tester/Library/Application Support/Versailles")

        // Nil Application Support falls back to ~/Library/Application Support;
        // XDG variables are ignored on Darwin.
        let fallback = PortableStorageDirectory.versaillesDirectory(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg-config"],
            homeDirectory: home,
            isLinux: false,
            applicationSupportDirectory: nil
        )
        #expect(fallback.path == "/Users/tester/Library/Application Support/Versailles")

        #if os(macOS)
            #expect(
                OnboardingStateStore.defaultURL.path.hasSuffix(
                    "Library/Application Support/Versailles/onboarding.json"
                )
            )
        #endif
    }
}
