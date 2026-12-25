import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

private final class RecordingHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sentRequests: [HTTPRequest] = []
    private var streamedRequests: [HTTPRequest] = []

    var sendCount: Int { lock.withLock { sentRequests.count } }
    var streamCount: Int { lock.withLock { streamedRequests.count } }
    var totalCount: Int { lock.withLock { sentRequests.count + streamedRequests.count } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { sentRequests.append(request) }
        return HTTPResponse(statusCode: 200, headers: [:], body: Data("ok".utf8))
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        lock.withLock { streamedRequests.append(request) }
        return AsyncThrowingStream { continuation in
            continuation.yield(Data("chunk".utf8))
            continuation.finish()
        }
    }
}

private actor RecordingSecretStore: SecretStore {
    private var storage: [SecretRef: Secret] = [:]
    var setCalls = 0
    var removeCalls = 0

    func seed(_ value: String, for ref: SecretRef) {
        storage[ref] = Secret(value)
    }

    func secret(for ref: SecretRef) async throws -> Secret? {
        storage[ref]
    }

    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        setCalls += 1
        storage[ref] = secret
    }

    func removeSecret(for ref: SecretRef) async throws {
        removeCalls += 1
        storage.removeValue(forKey: ref)
    }
}

@Suite("AgentTestKeys")
struct AgentTestKeysTests {
    private func makeTempKeysFile(content: String, permissions: Int = 0o600) throws -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-keys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("keys.env")
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        return (dir, file)
    }

    @Test func parsesWithAndWithoutExportAndIgnoresNonVersaillesNames() throws {
        let content = """
        # Comment line
        export VERSAILLES_TYPESAFE_API_KEY="ts-secret-123"
        VERSAILLES_GEMINI_API_KEY='gem-secret-456'
        export VERSAILLES_OPENROUTER_API_KEY=or-secret-789
        TYPESAFE_API_KEY=should-be-ignored
        OPENAI_API_KEY=should-also-be-ignored
        PATH=/usr/bin
        export UNPREFIXED=nope
        VERSAILLES_EMPTY=
        """
        let (dir, file) = try makeTempKeysFile(content: content, permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }

        let env = try AgentTestKeys.loadEnvironment(from: file)
        #expect(env == [
            "VERSAILLES_TYPESAFE_API_KEY": "ts-secret-123",
            "VERSAILLES_GEMINI_API_KEY": "gem-secret-456",
            "VERSAILLES_OPENROUTER_API_KEY": "or-secret-789",
        ])
    }

#if os(Windows)
    // POSIX mode bits do not exist on Windows filesystems; the loader
    // substitutes a profile-containment check (see rejectsKeysFileOutsideUserProfile).
    @Test(.disabled("keys-file permission bits are POSIX-only; Windows loader requires the file inside the user profile instead"))
    func rejectsWrongPermissions() throws {
        for badMode in [0o644, 0o660, 0o666, 0o400, 0o700] {
            let (dir, file) = try makeTempKeysFile(content: "VERSAILLES_GEMINI_API_KEY=secret\n",
                                                   permissions: badMode)
            defer { try? FileManager.default.removeItem(at: dir) }

            #expect(throws: (any Error).self) {
                try AgentTestKeys.loadEnvironment(from: file)
            }
        }
    }

    @Test func rejectsKeysFileOutsideUserProfile() throws {
        let outside = URL(fileURLWithPath: "C:\\Users\\Public", isDirectory: true)
            .appendingPathComponent("versailles-keys-outside-\(UUID().uuidString).env")
        try "VERSAILLES_GEMINI_API_KEY=secret\n".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }

        #expect(throws: (any Error).self) {
            try AgentTestKeys.loadEnvironment(from: outside)
        }

        // The same file referenced via a `..` hop out of the profile must
        // also be refused after standardization/resolution.
        let viaTraversal = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path
            + "\\..\\Public\\" + outside.lastPathComponent)
        #expect(throws: (any Error).self) {
            try AgentTestKeys.loadEnvironment(from: viaTraversal)
        }
    }
#else
    @Test
    func rejectsWrongPermissions() throws {
        for badMode in [0o644, 0o660, 0o666, 0o400, 0o700] {
            let (dir, file) = try makeTempKeysFile(content: "VERSAILLES_GEMINI_API_KEY=secret\n",
                                                   permissions: badMode)
            defer { try? FileManager.default.removeItem(at: dir) }

            #expect(throws: (any Error).self) {
                try AgentTestKeys.loadEnvironment(from: file)
            }
        }
    }
#endif

    @Test func rejectsWrongOwner() throws {
        let (dir, file) = try makeTempKeysFile(content: "VERSAILLES_GEMINI_API_KEY=secret\n",
                                               permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Bogus expected owner ID must always fail without echoing secret content.
        do {
            _ = try AgentTestKeys.loadEnvironment(from: file, expectedOwnerID: UInt64.max - 1)
            Issue.record("expected owner mismatch error")
        } catch {
            let description = String(describing: error)
            #expect(description.contains("owned by the current user"))
            #expect(!description.contains("secret"))
        }
    }

    @Test func rejectsSymlinkKeysFile() throws {
        let (dir, target) = try makeTempKeysFile(content: "VERSAILLES_GEMINI_API_KEY=secret\n",
                                                 permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }

        let link = dir.appendingPathComponent("keys-link.env")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(throws: (any Error).self) {
            try AgentTestKeys.loadEnvironment(from: link)
        }
    }

    @Test func layeredStoreOverridesBaseInMemoryAndNeverWritesToBase() async throws {
        // Test-local overlay reading VERSAILLES_* so this suite does not depend on the
        // pending EnvironmentSecretStore prefix change in SecretsAndHardware.swift.
        struct PrefixedOverlay: SecretStore {
            let env: [String: String]
            func secret(for ref: SecretRef) async throws -> Secret? {
                switch ref.name {
                case "provider.gemini.apiKey": return env["VERSAILLES_GEMINI_API_KEY"].map(Secret.init)
                case "provider.jev.apiKey": return env["VERSAILLES_TYPESAFE_API_KEY"].map(Secret.init)
                default: return nil
                }
            }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
                throw VersaillesError.unsupported("read-only")
            }
            func removeSecret(for ref: SecretRef) async throws {
                throw VersaillesError.unsupported("read-only")
            }
        }
        let (dir, file) = try makeTempKeysFile(content: "export VERSAILLES_GEMINI_API_KEY=from-overlay\n",
                                               permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }
        let loaded = try AgentTestKeys.loadEnvironment(from: file)
        let overlay = PrefixedOverlay(env: loaded)
        let base = RecordingSecretStore()
        let geminiRef = SecretRef(name: "provider.gemini.apiKey")
        let jevRef = SecretRef(name: "provider.jev.apiKey")
        await base.seed("from-keychain-gemini", for: geminiRef)
        await base.seed("from-keychain-jev", for: jevRef)

        let layered = LayeredSecretStore(overlay: overlay, base: base)
        #expect(try await layered.secret(for: geminiRef)?.reveal() == "from-overlay")
        #expect(try await layered.secret(for: jevRef)?.reveal() == "from-keychain-jev")

        do {
            try await layered.setSecret(Secret("new-secret"), for: geminiRef)
            Issue.record("expected setSecret to throw")
        } catch {}
        do {
            try await layered.removeSecret(for: geminiRef)
            Issue.record("expected removeSecret to throw")
        } catch {}
        #expect(await base.setCalls == 0)
        #expect(await base.removeCalls == 0)
    }

    @Test func paidCallLimitedTransportBlocksFourthCallLocallyAcrossSendAndStream() async throws {
        let base = RecordingHTTPTransport()
        let notified = LockedCounter()
        let transport = PaidCallLimitedTransport(base: base, limit: 3) {
            notified.increment()
        }
        let req = HTTPRequest(url: try #require(URL(string: "https://example.invalid/v1")),
                              method: "POST",
                              headers: [:], body: Data("{}".utf8))

        _ = try await transport.send(req)
        _ = try await transport.send(req)
        var chunks: [Data] = []
        for try await chunk in transport.stream(req) {
            chunks.append(chunk)
        }
        #expect(chunks.count == 1)
        #expect(base.totalCount == 3)
        #expect(transport.usage == .init(calls: 3, limitExceeded: false))
        #expect(notified.value == 0)

        // 4th call (send) must be refused locally without touching base.
        do {
            _ = try await transport.send(req)
            Issue.record("expected PaidCallLimitError on 4th call")
        } catch is PaidCallLimitError {}
        #expect(base.totalCount == 3)
        #expect(transport.usage == .init(calls: 3, limitExceeded: true))
        #expect(notified.value == 1)

        // 5th call (stream) must also be refused locally and not notify twice.
        do {
            for try await _ in transport.stream(req) {}
            Issue.record("expected PaidCallLimitError on 5th call")
        } catch is PaidCallLimitError {}
        #expect(base.totalCount == 3)
        #expect(transport.usage == .init(calls: 3, limitExceeded: true))
        #expect(notified.value == 1)
    }

    @Test func keyValuesNeverAppearInReportOrRedactedLog() async throws {
        let fakeSecret = "sk-proj-TestSecretValue0123456789ABCDEFGH"
        let (dir, file) = try makeTempKeysFile(content: "export VERSAILLES_GEMINI_API_KEY=\(fakeSecret)\n",
                                               permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }

        let env = try AgentTestKeys.loadEnvironment(from: file)
        #expect(env["VERSAILLES_GEMINI_API_KEY"] == fakeSecret)

        let recorder = AgentTestRecorder(command: "abre o Safari", provider: .configured, startedAt: Date())
        await recorder.record(.failure(.http(status: 401, bodyPreview: "Authorization: Bearer \(fakeSecret)")), at: Date())
        let report = await recorder.finish(succeeded: false, timedOut: false, journal: [],
                                           captures: .init(), finishedAt: Date(),
                                           paidCalls: 1, paidCallLimitExceeded: false)
        let json = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(!json.contains(fakeSecret))
        #expect(!AgentTestReport.redactLog("key=\(fakeSecret)").contains(fakeSecret))
    }

    @Test func environmentSecretStoreReadsVersaillesPrefixedKeysFromFile() async throws {
        let content = """
        export VERSAILLES_TYPESAFE_API_KEY="jev-key"
        VERSAILLES_GEMINI_API_KEY='gem-key'
        export VERSAILLES_OPENROUTER_API_KEY=or-key
        VERSAILLES_QUEBRAGALHO_API_KEY=qg-key
        """
        let (dir, file) = try makeTempKeysFile(content: content, permissions: 0o600)
        defer { try? FileManager.default.removeItem(at: dir) }

        let env = try AgentTestKeys.loadEnvironment(from: file)
        let store = EnvironmentSecretStore(environment: env)
        #expect(try await store.secret(for: SecretRef(name: "provider.jev.apiKey"))?.reveal() == "jev-key")
        #expect(try await store.secret(for: SecretRef(name: "provider.gemini.apiKey"))?.reveal() == "gem-key")
        #expect(try await store.secret(for: SecretRef(name: "provider.openrouter.apiKey"))?.reveal() == "or-key")
        #expect(try await store.secret(for: SecretRef(name: "provider.quebragalho.apiKey"))?.reveal() == "qg-key")
    }

    // MARK: - Provider config source selection (userConfig vs minimal testConfig)

    @Test func selectorPrefersUserConfigWhenOnboardingCompletedOrWithoutTestKeys() async {
        let base = RecordingSecretStore()
        await base.seed("jev-key", for: SecretRef(name: "provider.jev.apiKey"))
        let layered = LayeredSecretStore(overlay: EnvironmentSecretStore(environment: [:]), base: base)

        let completed = await AgentTestProviderConfigSelector.select(
            hasTestKeys: true, onboardingCompleted: true, secretStore: layered)
        #expect(completed.source == .userConfig)
        #expect(completed.configuration == nil)

        let noKeys = await AgentTestProviderConfigSelector.select(
            hasTestKeys: false, onboardingCompleted: false, secretStore: layered)
        #expect(noKeys.source == .userConfig)
        #expect(noKeys.configuration == nil)

        #expect(await base.setCalls == 0)
        #expect(await base.removeCalls == 0)
    }

    @Test func selectorBuildsMinimalJevOrGeminiTestConfigWithoutWriting() async throws {
        // Both keys present -> Jev (jev-1.16.0) only, no generator.
        let bothBase = RecordingSecretStore()
        let bothOverlay = EnvironmentSecretStore(environment: [
            "VERSAILLES_TYPESAFE_API_KEY": "jev-test",
            "VERSAILLES_GEMINI_API_KEY": "gemini-test",
        ])
        let bothLayered = LayeredSecretStore(overlay: bothOverlay, base: bothBase)
        let jevSelection = await AgentTestProviderConfigSelector.select(
            hasTestKeys: true, onboardingCompleted: false, secretStore: bothLayered)
        #expect(jevSelection.source == .testConfig)
        #expect(jevSelection.configuration?.providers.count == 1)
        #expect(jevSelection.configuration?.providers.first?.type == .jev)
        #expect(jevSelection.configuration?.providers.first?.model == "jev-1.16.0")
        #expect(await bothBase.setCalls == 0)
        #expect(await bothBase.removeCalls == 0)

        // Only Gemini present -> Gemini Decision only, no generator.
        let gemBase = RecordingSecretStore()
        let gemOverlay = EnvironmentSecretStore(environment: [
            "VERSAILLES_GEMINI_API_KEY": "gemini-test",
        ])
        let gemLayered = LayeredSecretStore(overlay: gemOverlay, base: gemBase)
        let gemSelection = await AgentTestProviderConfigSelector.select(
            hasTestKeys: true, onboardingCompleted: false, secretStore: gemLayered)
        #expect(gemSelection.source == .testConfig)
        #expect(gemSelection.configuration?.providers.count == 1)
        #expect(gemSelection.configuration?.providers.first?.type == .geminiDecision)
        #expect(await gemBase.setCalls == 0)
        #expect(await gemBase.removeCalls == 0)

        // Neither key present -> empty testConfig.
        let emptyBase = RecordingSecretStore()
        let emptyLayered = LayeredSecretStore(overlay: EnvironmentSecretStore(environment: [:]), base: emptyBase)
        let emptySelection = await AgentTestProviderConfigSelector.select(
            hasTestKeys: true, onboardingCompleted: false, secretStore: emptyLayered)
        #expect(emptySelection.source == .testConfig)
        #expect(emptySelection.configuration?.providers.isEmpty == true)
        #expect(await emptyBase.setCalls == 0)
        #expect(await emptyBase.removeCalls == 0)

        // Building registry via ProviderFactory never writes to base store or disk.
        let registry = await AgentTestProviderConfigSelector.buildTestRegistry(
            secretStore: bothLayered,
            transport: RecordingHTTPTransport(),
            platformFactories: PlatformProviderFactories(
                makeJev: { entry, key, transport in
                    JevDecisionProvider(
                        configuration: .init(id: entry.id, model: entry.model, apiKey: key),
                        transport: transport)
                }))
        let decision = await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul])
        let generator = await registry.generatorProvider(requiring: [.textGeneration])
        #expect(decision?.id.rawValue == "jev")
        #expect(generator == nil)
        #expect(await bothBase.setCalls == 0)
        #expect(await bothBase.removeCalls == 0)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
