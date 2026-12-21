import AVFoundation
import Foundation
import LocalAuthentication
import Speech
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

@Test func macPermissionSettingsURLsUseExpectedPrivacyAnchors() {
    let version = OSVersion(major: 27, minor: 3, patch: 0)
    let expected: [Permission: String] = [
        .accessibility: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        .screenRecording: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        .microphone: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone",
        .speechRecognition: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_SpeechRecognition",
        .inputMonitoring: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
    ]

    for (permission, url) in expected {
        #expect(MacPermissionsProvider.settingsURL(for: permission, osVersion: version)?.absoluteString == url)
    }
    #expect(MacPermissionsProvider.settingsURL(for: .accessibility, osVersion: version)?.absoluteString.contains("Privacy_AccessibilityApps") == false)
}

@Test func macAccessibilityPanelNamesReflectMacOS27Renames() {
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 27, minor: 3, patch: 0)) == "System & App Protection Override")
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 27, minor: 2, patch: 1)) == "Device Control and Data Access")
    #expect(MacPermissionsProvider.accessibilityPanelName(osVersion: OSVersion(major: 14, minor: 0, patch: 0)) == "Accessibility")
}

@Test func macBooleanPreflightPermissionMappingIsFailClosedUnknown() {
    #expect(MacPermissionsProvider.preflightPermissionStatus(granted: true) == .granted)
    #expect(MacPermissionsProvider.preflightPermissionStatus(granted: false) == .unknown)
}

@Test func macPermissionStatusMappingsCoverAllFrameworkStates() {
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.authorized) == .granted)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.denied) == .denied)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.notDetermined) == .notDetermined)
    #expect(MacPermissionsProvider.permissionStatus(AVAuthorizationStatus.restricted) == .restricted)

    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.authorized) == .granted)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.denied) == .denied)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.notDetermined) == .notDetermined)
    #expect(MacPermissionsProvider.permissionStatus(SFSpeechRecognizerAuthorizationStatus.restricted) == .restricted)
}

private final class URLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func record(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func recorded() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

@Test func macPermissionsProviderOpensSettingsThroughInjectedOpenerOnly() async {
    let recorder = URLRecorder()
    let provider = MacPermissionsProvider(
        urlOpener: { url in recorder.record(url) },
        osVersion: OSVersion(major: 27, minor: 3, patch: 0)
    )

    await provider.openSystemSettings(for: .accessibility)
    await provider.openSystemSettings(for: .inputMonitoring)

    #expect(recorder.recorded().map(\.absoluteString) == [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
    ])
}

@Test func macHardwareProfileReportsCurrentMachineBasics() async {
    let info = await MacHardwareProfileProvider().current()

    #expect(!info.chip.isEmpty)
    #expect(info.chip != "unknown")
    #expect(!info.architecture.isEmpty)
    #expect(info.physicalMemoryBytes > 0)
    #expect(info.osName == "macOS")
    #expect(info.osVersion.major >= 14)
    if info.architecture == "arm64" {
        #expect(info.hasNeuralEngine)
        #expect((info.performanceCores ?? 0) + (info.efficiencyCores ?? 0) > 0)
    }
}

@Test func macHardwareSysctlHelpersReadStableValues() {
    #expect(MacHardwareProfileProvider.sysctlString("hw.machine")?.isEmpty == false)
    #expect((MacHardwareProfileProvider.sysctlUInt64("hw.memsize") ?? 0) > 0)
    #expect(MacHardwareProfileProvider.sysctlString("definitely.no.such.sysctl") == nil)
}

@Test func keychainSecretStoreMapsOSStatusFailuresToSystemErrors() {
    let error = KeychainSecretStore.keychainError("write", status: -34_018)

    #expect(error == .system(operation: "keychain.write", code: -34_018))
    #expect(String(describing: error).contains("keychain.write"))
    #expect(String(describing: error).contains("-34018"))
}

@Test(.tags(.requiresTCC)) func keychainSecretStoreRoundTripsAndDeletesTestSecret() async throws {
    let store = KeychainSecretStore(service: "dev.versailles.tests")
    let ref = SecretRef(name: "versailles.test.roundtrip")
    let testValue = Secret("test-only-not-a-real-secret")

    do {
        try await store.setSecret(testValue, for: ref)
    } catch {
        try Test.cancel("Data-protection keychain is unavailable in this session (expected over SSH): \(error)")
    }

    let stored = try await store.secret(for: ref)
    #expect(stored == testValue)

    try await store.removeSecret(for: ref)
    let removed = try await store.secret(for: ref)
    #expect(removed == nil)
}

@Test func keychainBackendQueriesMatchTheDocumentedModes() {
    let ref = SecretRef(name: "versailles.test.query")
    let store = KeychainSecretStore(service: "dev.versailles.tests", accessGroup: "TEAMID.dev.versailles")

    let dataProtection = store.baseQuery(for: ref, implementation: .dataProtection)
    #expect(dataProtection[kSecUseDataProtectionKeychain as String] as? Bool == true)
    #expect(dataProtection[kSecAttrAccessGroup as String] as? String == "TEAMID.dev.versailles")
    #expect(dataProtection[kSecAttrService as String] as? String == "dev.versailles.tests")
    #expect(dataProtection[kSecAttrAccount as String] as? String == "versailles.test.query")
    #expect(dataProtection[kSecClass as String] as? String == kSecClassGenericPassword as String)
    #expect(dataProtection[kSecAttrSynchronizable as String] as? Bool == false)
    let dpContext = dataProtection[kSecUseAuthenticationContext as String] as? LAContext
    #expect(dpContext?.interactionNotAllowed == true)

    let legacy = store.baseQuery(for: ref, implementation: .legacyLogin)
    #expect(legacy[kSecUseDataProtectionKeychain as String] == nil)
    #expect(legacy[kSecAttrAccessGroup as String] == nil)
    #expect(legacy[kSecAttrService as String] as? String == "dev.versailles.tests")
    #expect(legacy[kSecAttrAccount as String] as? String == "versailles.test.query")
    #expect(legacy[kSecAttrSynchronizable as String] as? Bool == false)
    let legacyContext = legacy[kSecUseAuthenticationContext as String] as? LAContext
    #expect(legacyContext?.interactionNotAllowed == true)
}

@Test func keychainFallbackOnlyHappensForMissingEntitlement() {
    #expect(KeychainSecretStore.shouldFallBackToLegacyLogin(status: errSecMissingEntitlement))
    #expect(KeychainSecretStore.shouldFallBackToLegacyLogin(status: -34018))
    #expect(!KeychainSecretStore.shouldFallBackToLegacyLogin(status: errSecInteractionNotAllowed))
    #expect(!KeychainSecretStore.shouldFallBackToLegacyLogin(status: errSecUserCanceled))
    #expect(!KeychainSecretStore.shouldFallBackToLegacyLogin(status: -128))
    #expect(!KeychainSecretStore.shouldFallBackToLegacyLogin(status: errSecItemNotFound))
    #expect(!KeychainSecretStore.shouldFallBackToLegacyLogin(status: errSecSuccess))
}

@Test func keychainPerformWriteRetriesUpdateOnceOnDuplicateItemRace() {
    var updateCalls = 0
    var addCalls = 0
    let status = KeychainSecretStore.performWrite(
        update: {
            updateCalls += 1
            return updateCalls == 1 ? errSecItemNotFound : errSecSuccess
        },
        add: {
            addCalls += 1
            return errSecDuplicateItem
        }
    )
    #expect(status == errSecSuccess)
    #expect(updateCalls == 2)
    #expect(addCalls == 1)

    // Non-duplicate add failure is surfaced without a spurious retry.
    var failUpdateCalls = 0
    let failStatus = KeychainSecretStore.performWrite(
        update: {
            failUpdateCalls += 1
            return errSecItemNotFound
        },
        add: { errSecInteractionNotAllowed }
    )
    #expect(failStatus == errSecInteractionNotAllowed)
    #expect(failUpdateCalls == 1)
}

private final class RecordingLogSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(level: LogLevel, category: String, message: String)] = []

    func log(_ level: LogLevel, category: String, _ message: String) {
        lock.lock()
        entries.append((level, category, message))
        lock.unlock()
    }

    func recorded() -> [(level: LogLevel, category: String, message: String)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

@Test(.tags(.requiresTCC)) func keychainRoundTripOverwriteSingleFallbackLogAndConcurrentSameNewKey() async throws {
    let sink = RecordingLogSink()
    let store = KeychainSecretStore(service: "dev.versailles.tests.keychain", logSink: sink)
    let ref = SecretRef(name: "versailles.test.overwrite.\(UUID().uuidString)")
    let raceRef = SecretRef(name: "versailles.test.race.\(UUID().uuidString)")

    // Read of absent item first, then writes that trigger the one-time -34018 fallback (when unsigned).
    do {
        _ = try await store.secret(for: ref)
        try await store.setSecret(Secret("first-test-value"), for: ref)
    } catch {
        try? await store.removeSecret(for: ref)
        try? await store.removeSecret(for: raceRef)
        try Test.cancel("Keychain unavailable in this session (expected over SSH): \(error)")
    }

    do {
        #expect(try await store.secret(for: ref) == Secret("first-test-value"))
        try await store.setSecret(Secret("second-test-value"), for: ref)
        #expect(try await store.secret(for: ref) == Secret("second-test-value"))

        // Concurrent creation of the exact same new key must not fail with -25299.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    try await store.setSecret(Secret("race-value-\(index)"), for: raceRef)
                }
            }
            try await group.waitForAll()
        }
        let raceValue = try await store.secret(for: raceRef)
        #expect(raceValue?.reveal().hasPrefix("race-value-") == true)

        let fallbackLogs = sink.recorded().filter { $0.category == "secrets" }
        if await store.resolvedImplementation() == .legacyLogin {
            #expect(fallbackLogs.count == 1)
        }
        for entry in fallbackLogs {
            #expect(!entry.message.contains("first-test-value"))
            #expect(!entry.message.contains("second-test-value"))
            #expect(!entry.message.contains(ref.name))
            #expect(!entry.message.contains(raceRef.name))
        }

        try await store.removeSecret(for: ref)
        try await store.removeSecret(for: raceRef)
        #expect(try await store.secret(for: ref) == nil)
        // Deleting an already-absent secret is idempotent.
        try await store.removeSecret(for: ref)
    } catch {
        try? await store.removeSecret(for: ref)
        try? await store.removeSecret(for: raceRef)
        throw error
    }
}

@Test func keychainAutomaticBackendStartsUnresolvedAndDefaultsToAutomatic() async {
    let store = KeychainSecretStore(service: "dev.versailles.tests")
    #expect(store.backend == .automatic)
    #expect(store.service == "dev.versailles.tests")
    await #expect(store.resolvedImplementation() == nil)

    let forced = KeychainSecretStore(service: "dev.versailles.tests", backend: .legacyLogin)
    #expect(forced.backend == .legacyLogin)
}

@Test func keychainErrorsNeverContainSecretValuesAndSurfaceAsSystem() async {
    // Whatever the session allows, a thrown keychain error must be `.system` metadata only:
    // operation, OSStatus — never the secret value, account or service contents.
    let secretValue = "test-only-not-a-real-secret"
    let store = KeychainSecretStore(service: "dev.versailles.tests", backend: .legacyLogin)
    let ref = SecretRef(name: "versailles.test.error-shape-\(UUID().uuidString)")
    do {
        try await store.setSecret(Secret(secretValue), for: ref)
        try? await store.removeSecret(for: ref)
    } catch {
        guard case .system = error as? VersaillesError else {
            Issue.record("keychain failure must surface as VersaillesError.system, got \(error)")
            return
        }
        let description = String(describing: error)
        #expect(!description.contains(secretValue))
        #expect(!description.contains(ref.name))
    }
}
