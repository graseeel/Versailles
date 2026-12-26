import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

/// A saved key that cannot be read must never look like "no key saved".
@Suite("Secret read problems")
struct SecretReadProblemTests {
    /// Every read fails like a key saved by another build of the app (`errSecAuthFailed`).
    private struct UnreadableSecretStore: SecretStore {
        var code: Int32 = -25293
        func secret(for ref: SecretRef) async throws -> Secret? {
            throw VersaillesError.system(operation: "keychain.read", code: code)
        }
        func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
        func removeSecret(for ref: SecretRef) async throws {}
    }

    private struct NoPermissions: PermissionsProvider {
        func status(_ permission: Permission) async -> PermissionStatus { .granted }
        func request(_ permission: Permission) async -> PermissionStatus { .granted }
        func openSystemSettings(for permission: Permission) async {}
    }

    private func makeFlow(directory: URL, secretStore: any SecretStore) -> OnboardingFlow {
        OnboardingFlow(
            permissions: NoPermissions(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M4", architecture: "arm64", physicalMemoryBytes: 16 * 1_073_741_824,
                performanceCores: 4, efficiencyCores: 6, hasNeuralEngine: true,
                osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0)
            )),
            secretStore: secretStore,
            configurationStore: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            transport: MockHTTPTransport(),
            stateStore: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
        )
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-secret-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func restoreKeepsTheReasonWhenTheSavedKeyCannotBeRead() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await makeFlow(directory: directory, secretStore: InMemorySecretStore()).persist()

        let flow = makeFlow(directory: directory, secretStore: UnreadableSecretStore())
        #expect(try await flow.restoreIfPresent())

        #expect(await flow.currentState().configuredDecisionKeyPresent == false)
        #expect(await flow.decisionKeyReadProblem() == .savedByAnotherBuild(code: -25293))
    }

    @Test func refreshReportsTheReasonAndClearsItOnceAKeyReads() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let unreadable = makeFlow(directory: directory, secretStore: UnreadableSecretStore(code: -25308))
        #expect(await unreadable.refreshDecisionKeyStatus(configuration: .defaults) == false)
        #expect(await unreadable.decisionKeyReadProblem() == .keychainUnavailable(code: -25308))

        let absent = makeFlow(directory: directory, secretStore: InMemorySecretStore())
        #expect(await absent.refreshDecisionKeyStatus(configuration: .defaults) == false)
        #expect(await absent.decisionKeyReadProblem() == nil)

        let saved = makeFlow(directory: directory, secretStore: InMemorySecretStore(secrets: [
            SecretRef(name: "provider.jev.apiKey"): Secret("test-only-jev-key-123"),
        ]))
        #expect(await saved.refreshDecisionKeyStatus(configuration: .defaults) == true)
        #expect(await saved.decisionKeyReadProblem() == nil)
    }

    @Test func providerIssuesCarryTheKeychainStatus() async {
        let factory = ProviderFactory(secretStore: UnreadableSecretStore(), transport: MockHTTPTransport())
        let issues = await factory.build(configuration: .init(providers: [.jev()])).issues

        #expect(issues.count == 1)
        #expect(issues.first?.kind == .secretStoreError)
        #expect(issues.first?.secretAccessProblem == .savedByAnotherBuild(code: -25293))
    }

    @Test func messagesExplainTheCauseAndNeverLookLikeAMissingKey() {
        #expect(SecretAccessProblem(code: -25293) == .savedByAnotherBuild(code: -25293))
        #expect(SecretAccessProblem(code: -25244) == .savedByAnotherBuild(code: -25244))
        #expect(SecretAccessProblem(code: -25308) == .keychainUnavailable(code: -25308))
        #expect(SecretAccessProblem(code: -128) == .cancelled(code: -128))
        #expect(SecretAccessProblem(code: -50) == .other(code: -50))
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "keychain.read", code: -25293)) != nil)
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "sysctl", code: -1)) == nil)
        #expect(SecretAccessProblem(error: VersaillesError.timeout) == nil)

        for code: Int32 in [-25293, -25308, -128, -50] {
            let problem = SecretAccessProblem(code: code)
            #expect(problem.messagePtBR.contains("\(code)"))
            #expect(!problem.messagePtBR.contains(appText("Falta", "missing")))
            #expect(!problem.messagePtBR.contains(appText("Falta", "hasn't been added")))
            #expect(!problem.shortLabelPtBR.contains(appText("Falta", "missing")))
        }
        #expect(SecretAccessProblem(code: -25293).message(on: .mac).contains(appText("outra versão do Versailles", "another version of Versailles")))
    }
}
