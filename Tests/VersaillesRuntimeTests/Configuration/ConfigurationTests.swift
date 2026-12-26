import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

@Suite("Configuration")
struct ConfigurationTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-config-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func roundTripsDefaultsJSONAndMinimalEntry() throws {
        let defaults = ProvidersConfiguration.defaults
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(defaults)

        let decoded = try ConfigurationStore.decode(data)
        #expect(decoded == defaults)
        #expect(decoded.version == 1)

        // Minimal hand-authored JSON without `enabled` or `options`.
        let minimalJSON = """
        {
          "version": 1,
          "providers": [
            {
              "id": "ollama-local",
              "type": "openAICompatible",
              "capabilities": ["textInput", "textGeneration", "streamingOutput"],
              "priority": 50,
              "baseURL": "http://127.0.0.1:11434/v1",
              "model": "qwen2.5:7b"
            }
          ]
        }
        """
        let minimal = try ConfigurationStore.decode(Data(minimalJSON.utf8))
        #expect(minimal.providers.count == 1)
        #expect(minimal.providers[0].enabled == true)
        #expect(minimal.providers[0].options.isEmpty)
        #expect(minimal.providers[0].toProviderConfig().vendor == "openAICompatible")
    }

    @Test func verifiesAllPresets() throws {
        let jev = ConfiguredProvider.jev()
        #expect(jev.id.rawValue == "jev")
        #expect(jev.type == .jev)
        #expect(jev.model == "jev-1.16.0")
        #expect(jev.capabilities.contains(.decisionBox))
        #expect(jev.secretRef == SecretRef(name: "provider.jev.apiKey"))
        #expect(jev.effectiveKind == .decision)

        let geminiDecision = ConfiguredProvider.geminiDecision()
        #expect(geminiDecision.id.rawValue == "gemini-decision")
        #expect(geminiDecision.model == "gemini-decision-2")
        #expect(geminiDecision.limits?.maxQuestions == 1000)
        #expect(geminiDecision.limits?.contextTokens == 262_144)
        #expect(!geminiDecision.capabilities.contains(.decisionBox))
        #expect(geminiDecision.priority < jev.priority)

        let openAI = ConfiguredProvider.openAI()
        #expect(openAI.type == .openAICompatible)
        #expect(openAI.secretRef == SecretRef(name: "provider.openai.apiKey"))

        let openRouter = ConfiguredProvider.openRouter(appURL: "https://github.com/graseeel/Versailles")
        #expect(openRouter.type == .openAICompatible)
        #expect(openRouter.options["httpReferer"] == "https://github.com/graseeel/Versailles")

        let ollama = ConfiguredProvider.ollama()
        #expect(ollama.secretRef == nil)
        #expect(ollama.isLoopbackBaseURL)

        let lmStudio = ConfiguredProvider.lmStudio()
        #expect(lmStudio.secretRef == nil)
        #expect(lmStudio.isLoopbackBaseURL)

        let gemini = ConfiguredProvider.gemini()
        #expect(gemini.type == .gemini)
        #expect(gemini.secretRef == SecretRef(name: "provider.gemini.apiKey"))

        let anthropic = ConfiguredProvider.anthropic()
        #expect(anthropic.type == .anthropic)
        #expect(anthropic.secretRef == SecretRef(name: "provider.anthropic.apiKey"))

        let apple = ConfiguredProvider.appleSpeech()
        #expect(apple.type == .apple)
        #expect(apple.secretRef == nil)
        #expect(apple.capabilities.contains(.streamingSpeechToText))

        let openAISTT = ConfiguredProvider.openAISpeechToText()
        #expect(openAISTT.effectiveKind == .speechToText)

        let openAITTS = ConfiguredProvider.openAITextToSpeech(voice: "nova")
        #expect(openAITTS.effectiveKind == .textToSpeech)
        #expect(openAITTS.options["voice"] == "nova")

        try ConfigurationValidator.validate(.defaults)
    }

    @Test func rejectsUnknownConfigurationVersion() {
        let v2JSON = """
        { "version": 2, "providers": [] }
        """
        do {
            _ = try ConfigurationStore.decode(Data(v2JSON.utf8))
            Issue.record("Expected unsupported error for schema version 2")
        } catch let error as VersaillesError {
            guard case let .unsupported(message) = error else {
                Issue.record("Expected .unsupported, got \(error)")
                return
            }
            #expect(message.contains("2"))
        } catch {
            Issue.record("Expected VersaillesError, got \(error)")
        }
    }

    @Test func factoryBuildsRegistryWithPrioritiesAndCapabilities() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-test-token"), for: SecretRef(name: "provider.jev.apiKey"))
        try await secrets.setSecret(Secret("gemini-test-token"), for: SecretRef(name: "provider.gemini.apiKey"))
        try await secrets.setSecret(Secret("openai-test-token"), for: SecretRef(name: "provider.openai.apiKey"))
        try await secrets.setSecret(Secret("anthropic-test-token"), for: SecretRef(name: "provider.anthropic.apiKey"))

        let transport = MockHTTPTransport()
        let factories = PlatformProviderFactories(
            makeJev: { entry, _, _ in
                FakeDecisionProvider(id: entry.id, displayName: "Jev", capabilities: entry.capabilities)
            },
            makeGeminiDecision: { entry, _, _ in
                FakeDecisionProvider(id: entry.id, displayName: "Gemini Decision", capabilities: entry.capabilities)
            },
            makeAppleSpeech: { entry in
                FakeSpeechToText(id: entry.id, displayName: "Apple Speech", capabilities: entry.capabilities)
            }
        )

        let config = ProvidersConfiguration(providers: [
            .jev(priority: 100),
            .geminiDecision(priority: 120), // Higher priority, but lacks decisionBox
            .anthropic(priority: 95),
            .openAI(priority: 90),
            .ollama(priority: 40, enabled: true),
            .lmStudio(priority: 30, enabled: false),
            .openAISpeechToText(priority: 50, enabled: true),
            .openAITextToSpeech(priority: 60, enabled: true),
            .appleSpeech(priority: 100, enabled: true),
        ])

        let factory = ProviderFactory(
            secretStore: secrets,
            transport: transport,
            platformFactories: factories
        )
        let result = await factory.build(configuration: config)

        #expect(result.issues.isEmpty)
        #expect(result.skippedDisabledIDs == [ProviderID(rawValue: "lmstudio")])
        #expect(result.registeredIDs.count == 8)

        // Decision routing: highest priority overall is gemini-decision, but decisionBox selects jev.
        #expect(await result.registry.decisionProvider(requiring: [.decisionNoul])?.id == ProviderID(rawValue: "gemini-decision"))
        #expect(await result.registry.decisionProvider(requiring: [.decisionBox])?.id == ProviderID(rawValue: "jev"))

        // Generator routing: anthropic (95) > openai (90) > ollama (40).
        #expect(await result.registry.generatorProvider(requiring: [.textGeneration, .imageInput])?.id == ProviderID(rawValue: "anthropic"))
        await result.registry.setEnabled(false, id: ProviderID(rawValue: "anthropic"), kind: .generator)
        #expect(await result.registry.generatorProvider(requiring: [.textGeneration, .imageInput])?.id == ProviderID(rawValue: "openai"))
        await result.registry.setEnabled(false, id: ProviderID(rawValue: "openai"), kind: .generator)
        #expect(await result.registry.generatorProvider(requiring: [.textGeneration])?.id == ProviderID(rawValue: "ollama"))

        // Speech routing: apple-speech (100) wins streaming STT; openai-tts serves TTS.
        #expect(await result.registry.speechToTextProvider(requiring: [.streamingSpeechToText])?.id == ProviderID(rawValue: "apple-speech"))
        #expect(await result.registry.textToSpeechProvider(requiring: [.textToSpeech])?.id == ProviderID(rawValue: "openai-tts"))
    }

    @Test func factorySkipsMissingKeysAndFactoriesWithoutFailingOthers() async throws {
        let secrets = InMemorySecretStore()
        // Only configure OpenAI key; Jev, Gemini, Anthropic keys are absent.
        try await secrets.setSecret(Secret("openai-only-secret"), for: SecretRef(name: "provider.openai.apiKey"))

        let config = ProvidersConfiguration(providers: [
            .jev(),
            .gemini(),
            .openAI(),
            .ollama(enabled: true),
            .appleSpeech(enabled: true),
        ])

        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport())
        let result = await factory.build(configuration: config)

        #expect(result.registeredIDs == [ProviderID(rawValue: "openai"), ProviderID(rawValue: "ollama")])
        #expect(await result.registry.generatorProvider(requiring: [.textGeneration])?.id == ProviderID(rawValue: "openai"))

        let missingKeys = result.issues.filter { $0.kind == .missingSecret }.map(\.providerID)
        #expect(missingKeys == [ProviderID(rawValue: "jev"), ProviderID(rawValue: "gemini")])

        let missingFactories = result.issues.filter { $0.kind == .missingFactory }.map(\.providerID)
        #expect(missingFactories == [ProviderID(rawValue: "apple-speech")])
    }

    @Test func factoryRedactsSecretsFromInitializationErrors() async throws {
        let opaqueSecret = "factorycustomopaque123456"
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(opaqueSecret), for: SecretRef(name: "provider.jev.apiKey"))

        let factories = PlatformProviderFactories(
            makeJev: { _, secret, _ in
                throw VersaillesError.invalidInput("failed with \(secret.reveal())")
            }
        )
        let factory = ProviderFactory(
            secretStore: secrets,
            transport: MockHTTPTransport(),
            platformFactories: factories
        )
        let result = await factory.build(configuration: ProvidersConfiguration(providers: [.jev()]))

        #expect(result.registeredIDs.isEmpty)
        let issue = try #require(result.issues.first)
        #expect(issue.kind == .initializationFailed)
        #expect(!issue.message.contains(opaqueSecret))
        #expect(issue.message.contains("<redacted>"))
    }

    @Test func validatesURLsModelsAndDuplicates() throws {
        let httpRemote = try #require(URL(string: "http://api.example.com/v1"))
        #expect(ConfigurationValidator.validateBaseURL(httpRemote, for: .openAICompatible) != nil)

        let httpLocalhost = try #require(URL(string: "http://localhost:11434/v1"))
        let httpLoopback = try #require(URL(string: "http://127.0.0.1:1234/v1"))
        #expect(ConfigurationValidator.validateBaseURL(httpLocalhost, for: .openAICompatible) == nil)
        #expect(ConfigurationValidator.validateBaseURL(httpLoopback, for: .openAICompatible) == nil)
        #expect(ConfigurationValidator.validateBaseURL(httpLocalhost, for: .gemini) != nil)
        #expect(ConfigurationValidator.validateBaseURL(httpLocalhost, for: .anthropic) != nil)
        #expect(ConfigurationValidator.validateBaseURL(httpLocalhost, for: .jev) != nil)

        let withQuery = try #require(URL(string: "https://generativelanguage.googleapis.com/v1beta?api_key=secret"))
        let withUserInfo = try #require(URL(string: "https://user:pass@api.openai.com/v1"))
        let ftp = try #require(URL(string: "ftp://api.openai.com/v1"))
        #expect(ConfigurationValidator.validateBaseURL(withQuery, for: .gemini) != nil)
        #expect(ConfigurationValidator.validateBaseURL(withUserInfo, for: .openAICompatible) != nil)
        #expect(ConfigurationValidator.validateBaseURL(ftp, for: .openAICompatible) != nil)

        var emptyModel = ConfiguredProvider.openAI()
        emptyModel.model = "   "
        #expect(ConfigurationValidator.validate(emptyModel) != nil)

        var badGemini = ConfiguredProvider.gemini()
        badGemini.model = "../evil"
        #expect(ConfigurationValidator.validate(badGemini) != nil)

        let duplicate = ProvidersConfiguration(providers: [.openAI(), .openAI()])
        #expect(throws: VersaillesError.self) {
            try ConfigurationValidator.validate(duplicate)
        }
    }

    @Test func rejectsPlaintextKeysWithoutEchoingThem() {
        let payloads: [(String, String)] = [
            (
                "apiKey field",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","apiKey":"sk-proj-forbiddenvalue123456"}]}"#
            ),
            (
                "sk- value in secretRef",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","secretRef":{"name":"sk-proj-forbiddenvalue123456"}}]}"#
            ),
            (
                "AIza value in options",
                #"{"version":1,"providers":[{"id":"gemini","type":"gemini","capabilities":["textGeneration"],"priority":1,"baseURL":"https://generativelanguage.googleapis.com/v1beta","model":"gemini-2.5-flash","options":{"note":"AIzaSyForbiddenGeminiKey123456"}}]}"#
            ),
            (
                "Bearer token in options",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","options":{"header":"Bearer supersecretbearertoken123"}}]}"#
            ),
        ]

        for (label, json) in payloads {
            do {
                _ = try ConfigurationStore.decode(Data(json.utf8))
                Issue.record("Expected rejection for \(label)")
            } catch let error as VersaillesError {
                guard case let .invalidInput(message) = error else {
                    Issue.record("Expected .invalidInput for \(label), got \(error)")
                    return
                }
                #expect(!message.contains("forbiddenvalue"))
                #expect(!message.contains("AIzaSyForbidden"))
                #expect(!message.contains("supersecretbearertoken"))
            } catch {
                Issue.record("Expected VersaillesError for \(label), got \(error)")
            }
        }
    }

    @Test func savesAtomicallyWith0600PermissionsAndNoTempLeftovers() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nestedDir = tempDir.appendingPathComponent("nested", isDirectory: true)
        let configURL = nestedDir.appendingPathComponent("providers.json", isDirectory: false)
        let store = ConfigurationStore(fileURL: configURL)

        #expect(try store.loadIfPresent() == nil)

        try store.save(.defaults)
        let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: nestedDir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirMode == 0o700)

        // Loosen existing permissions and re-save: must stay 0600 after atomic replace.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configURL.path)
        var updated = ProvidersConfiguration.defaults
        updated.providers.append(ConfiguredProvider.ollama(model: "llama3.2", baseURL: try #require(URL(string: "http://127.0.0.1:11434/v1")), priority: 45, enabled: true)
            .withID("ollama-2"))
        try store.save(updated)

        let updatedAttrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        let updatedMode = (updatedAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(updatedMode == 0o600)

        let files = try FileManager.default.contentsOfDirectory(atPath: nestedDir.path)
        #expect(files == ["providers.json"])

        let loaded = try store.load()
        #expect(loaded == updated)
    }

    // MARK: - Review Probes & Strict Schema Regressions

    @Test func rejectsUnknownKeysAtEveryLevelWithoutEchoing() {
        let payloads: [(String, String, String)] = [
            (
                "root unknown key",
                #"{"version":1,"providers":[],"extraRootField":"secretish"}"#,
                "extraRootField"
            ),
            (
                "provider credentialBlob",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","credentialBlob":"ZmxvYmFyMTIzNDU2Nzg5MDEyMzQ1Njc4OTA="}]}"#,
                "credentialBlob"
            ),
            (
                "provider apiKeyValue",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","apiKeyValue":"opaquevalue999999999"}]}"#,
                "apiKeyValue"
            ),
            (
                "limits unknown key",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","limits":{"maxQuestions":1,"mysteryField":42}}]}"#,
                "mysteryField"
            ),
            (
                "option x-api-key",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","options":{"x-api-key":"opaquevalue1234567890"}}]}"#,
                "x-api-key"
            ),
            (
                "secret as JSON key name",
                #"{"version":1,"providers":[{"sk-proj-forbiddenvalue123456":"hello"}]}"#,
                "sk-proj-forbiddenvalue123456"
            ),
        ]

        for (label, json, forbiddenEcho) in payloads {
            do {
                _ = try ConfigurationStore.decode(Data(json.utf8))
                Issue.record("Expected rejection for \(label)")
            } catch let error as VersaillesError {
                guard case let .invalidInput(message) = error else {
                    Issue.record("Expected .invalidInput for \(label), got \(error)")
                    continue
                }
                #expect(!message.contains(forbiddenEcho), "Error leaked raw key/value for \(label): \(message)")
                #expect(!message.contains("ZmxvYmFy"), "Error leaked value for \(label): \(message)")
                #expect(!message.contains("opaquevalue"), "Error leaked value for \(label): \(message)")
            } catch {
                Issue.record("Expected VersaillesError for \(label), got \(error)")
            }
        }
    }

    @Test func rejectsBase64HexHighEntropyShortBearerAndEncodedQueryProbes() {
        let keyBase64 = Data("sk-proj-forbiddenvalue123456".utf8).base64EncodedString()
        let hex64 = String(repeating: "a1b2c3d4", count: 8)
        let opaqueToken = "ZmxvYmFyMTIzNDU2Nzg5MDEyMzQ1Njc4OTA="

        let cases: [(String, String, String)] = [
            (
                "base64 of sk- key in model",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"\#(keyBase64)"}]}"#,
                keyBase64
            ),
            (
                "hex-64 in options.note",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","options":{"note":"\#(hex64)"}}]}"#,
                hex64
            ),
            (
                "short Bearer in options.note",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"gpt-6-luna","options":{"note":"Bearer abc1234"}}]}"#,
                "abc1234"
            ),
            (
                "opaque token in baseURL path",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://example.com/\#(opaqueToken)","model":"gpt-6-luna"}]}"#,
                opaqueToken
            ),
            (
                "percent-encoded query in baseURL path",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://example.com/v1%3Fapi_key%3Dmysecretvalue","model":"gpt-6-luna"}]}"#,
                "mysecretvalue"
            ),
            (
                "high-entropy opaque in model",
                #"{"version":1,"providers":[{"id":"openai","type":"openAICompatible","capabilities":["textGeneration"],"priority":1,"baseURL":"https://api.openai.com/v1","model":"Ab3dEf6gHi9jKl2mNo5pQr8s"}]}"#,
                "Ab3dEf6gHi9jKl2mNo5pQr8s"
            ),
        ]

        for (label, json, forbiddenEcho) in cases {
            do {
                _ = try ConfigurationStore.decode(Data(json.utf8))
                Issue.record("Expected rejection for \(label)")
            } catch let error as VersaillesError {
                guard case let .invalidInput(message) = error else {
                    Issue.record("Expected .invalidInput for \(label), got \(error)")
                    continue
                }
                #expect(!message.contains(forbiddenEcho), "Error leaked value for \(label): \(message)")
            } catch {
                Issue.record("Expected VersaillesError for \(label), got \(error)")
            }
        }
    }

    @Test func enforcesClosedFormatsForIdSecretRefModelURLAndLimits() throws {
        // id format: ^[a-z0-9][a-z0-9._-]{0,63}$
        var badID = ConfiguredProvider.openAI()
        badID.id = ProviderID(rawValue: "BadID!")
        #expect(ConfigurationValidator.validate(badID, path: "providers[0]")?.contains("providers[0].id") == true)

        var secretID = ConfiguredProvider.openAI()
        secretID.id = ProviderID(rawValue: "sk-proj-forbiddenvalue123456")
        let idErr = try #require(ConfigurationValidator.validate(secretID, path: "providers[0]"))
        #expect(idErr.contains("providers[0].id"))
        #expect(!idErr.contains("forbiddenvalue"))

        var tooLongID = ConfiguredProvider.openAI()
        tooLongID.id = ProviderID(rawValue: String(repeating: "a", count: 65))
        #expect(ConfigurationValidator.validate(tooLongID) != nil)

        // secretRef format: closed lowercase regex OR frozen EnvironmentSecretStore contract ref.
        #expect(ConfigurationValidator.isValidSecretRef(SecretRef(name: "provider.jev.apiKey")))
        #expect(ConfigurationValidator.isValidSecretRef(SecretRef(name: "provider.custom.key")))
        #expect(!ConfigurationValidator.isValidSecretRef(SecretRef(name: "Provider.Custom.Key")))
        #expect(!ConfigurationValidator.isValidSecretRef(SecretRef(name: "sk-proj-forbiddenvalue123456")))
        #expect(!ConfigurationValidator.isValidSecretRef(SecretRef(name: "has space")))

        // model format: no spaces, max 128 chars, valid chars.
        var spaceModel = ConfiguredProvider.openAI()
        spaceModel.model = "gpt 6 luna"
        #expect(ConfigurationValidator.validate(spaceModel, path: "providers[2]")?.contains("providers[2].model") == true)

        var longModel = ConfiguredProvider.openAI()
        longModel.model = String(repeating: "m", count: 129)
        #expect(ConfigurationValidator.validate(longModel) != nil)

        // Gemini single path segment.
        var badGeminiSlash = ConfiguredProvider.gemini()
        badGeminiSlash.model = "a/b"
        #expect(ConfigurationValidator.validate(badGeminiSlash) != nil)
        var emptyGeminiPrefix = ConfiguredProvider.gemini()
        emptyGeminiPrefix.model = "models/"
        #expect(ConfigurationValidator.validate(emptyGeminiPrefix) != nil)

        // Limits must be positive and finite.
        var badLimits = ConfiguredProvider.openAI()
        badLimits.limits = ProviderLimits(maxQuestions: 0, contextTokens: -1, maxOutputTokens: 0, timeoutSeconds: .nan)
        #expect(ConfigurationValidator.validate(badLimits) != nil)

        // URL loopback & adversarial host checks.
        let rejectedHTTP = [
            "http://localhost.evil.com/v1",
            "http://127.0.0.1.nip.io/v1",
            "http://localhost%2eevil.com/v1",
            "http://127.1/v1",
            "http://2130706433/v1",
            "http://0.0.0.0/v1",
            "http://user:pass@localhost:11434/v1",
            "http://localhost:11434/v1#frag",
            "http://localhost:11434/v1?a=b",
        ]
        for raw in rejectedHTTP {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) != nil, "Should reject \(raw)")
        }
        let acceptedLoopback = [
            "http://LOCALHOST:11434/v1",
            "http://localhost./v1",
            "http://127.0.0.1:1234/v1",
            "http://[::1]:11434/v1",
        ]
        for raw in acceptedLoopback {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) == nil, "Should accept \(raw)")
        }
    }

    @Test func saveWritesNothingWhenValidationFailsAndFixes0755Directory() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Invalid save against non-existent directory must not create directory or file.
        let missingDir = tempDir.appendingPathComponent("should-not-exist", isDirectory: true)
        let missingURL = missingDir.appendingPathComponent("providers.json", isDirectory: false)
        let missingStore = ConfigurationStore(fileURL: missingURL)

        var invalidEntry = ConfiguredProvider.openAI()
        invalidEntry.options["x-api-key"] = "opaquevalue1234567890"
        #expect(throws: VersaillesError.self) {
            try missingStore.save(ProvidersConfiguration(providers: [invalidEntry]))
        }
        #expect(!FileManager.default.fileExists(atPath: missingDir.path))
        #expect(!FileManager.default.fileExists(atPath: missingURL.path))

        // 2. Invalid save against existing valid file must leave the existing file untouched.
        let existingDir = tempDir.appendingPathComponent("existing", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existingDir.path)
        let existingURL = existingDir.appendingPathComponent("providers.json", isDirectory: false)
        let existingStore = ConfigurationStore(fileURL: existingURL)

        let beforeMode = (try FileManager.default.attributesOfItem(atPath: existingDir.path)[.posixPermissions] as? NSNumber)?.intValue
#if !os(Windows)
        // POSIX mode bits do not round-trip through corelibs-foundation on Windows.
        #expect(beforeMode == 0o755)
#endif

        try existingStore.save(.defaults)
        let afterMode = (try FileManager.default.attributesOfItem(atPath: existingDir.path)[.posixPermissions] as? NSNumber)?.intValue
#if !os(Windows)
        #expect(afterMode == 0o700)
#endif
        let originalBytes = try Data(contentsOf: existingURL)

        #expect(throws: VersaillesError.self) {
            try existingStore.save(ProvidersConfiguration(providers: [invalidEntry]))
        }
        #expect(try Data(contentsOf: existingURL) == originalBytes)
        let files = try FileManager.default.contentsOfDirectory(atPath: existingDir.path)
        #expect(files == ["providers.json"])
    }

    // Linux branch of the default directory (XDG), exercised on any host
    // through the injectable resolver; the Darwin branch is covered in
    // OnboardingTests.
    @Test func linuxDefaultDirectoryUsesXDGConfigHome() {
        let home = URL(fileURLWithPath: "/home/tester", isDirectory: true)

        // Absolute $XDG_CONFIG_HOME wins.
        let xdg = PortableStorageDirectory.versaillesDirectory(
            environment: ["XDG_CONFIG_HOME": "/tmp/xdg-config"],
            homeDirectory: home,
            isLinux: true,
            applicationSupportDirectory: nil
        )
        #expect(xdg.path == "/tmp/xdg-config/versailles")

        // Unset, empty, or relative XDG_CONFIG_HOME falls back to ~/.config.
        for env in [[String: String](), ["XDG_CONFIG_HOME": ""], ["XDG_CONFIG_HOME": "relative/path"]] {
            let fallback = PortableStorageDirectory.versaillesDirectory(
                environment: env,
                homeDirectory: home,
                isLinux: true,
                applicationSupportDirectory: nil
            )
            #expect(fallback.path == "/home/tester/.config/versailles")
        }

        #if os(Linux)
            #expect(ConfigurationStore.defaultURL.path.hasSuffix("/versailles/providers.json"))
        #endif
    }

    @Test func wrapsDecodingErrorsAndRejectsDuplicateJSONKeys() {
        let cases: [(String, String)] = [
            ("version string", #"{"version":"1","providers":[]}"#),
            ("missing version", #"{"providers":[]}"#),
            ("missing providers", #"{"version":1}"#),
            ("top-level array", #"[]"#),
            ("empty json", #""#),
            ("duplicate version key", #"{"version":1,"providers":[],"version":2}"#),
            ("duplicate provider id key", #"{"version":1,"providers":[{"id":"a","id":"b"}]}"#),
        ]
        for (label, json) in cases {
            do {
                _ = try ConfigurationStore.decode(Data(json.utf8))
                Issue.record("Expected VersaillesError for \(label)")
            } catch is VersaillesError {
                // Expected typed VersaillesError (never raw DecodingError).
            } catch {
                Issue.record("Expected VersaillesError for \(label), got \(type(of: error)): \(error)")
            }
        }
    }

    @Test func factoryRejectsWrongVersionDuplicatesAndNeverEchoesSecretsInIssues() async throws {
        let opaqueToken = "secretstoreopaquetoken123456"
        let base64Key = Data("sk-proj-forbiddenvalue123456".utf8).base64EncodedString()

        struct ThrowingSecretStore: SecretStore {
            let token: String
            func secret(for ref: SecretRef) async throws -> Secret? {
                throw VersaillesError.invalidInput("boom \(token)")
            }
            func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
            func removeSecret(for ref: SecretRef) async throws {}
        }

        // Wrong version & duplicate IDs in build().
        let badConfig = ProvidersConfiguration(version: 99, providers: [.jev(priority: 10), .jev(priority: 20)])
        let badFactory = ProviderFactory(secretStore: InMemorySecretStore(), transport: MockHTTPTransport())
        let badResult = await badFactory.build(configuration: badConfig)
        #expect(badResult.registeredIDs.isEmpty)
        #expect(badResult.issues.contains(where: { $0.kind == .invalidConfiguration }))

        let dupConfig = ProvidersConfiguration(version: 1, providers: [.jev(priority: 10), .jev(priority: 20)])
        let dupResult = await badFactory.build(configuration: dupConfig)
        #expect(dupResult.registeredIDs.isEmpty)
        #expect(dupResult.issues.contains(where: { $0.kind == .invalidConfiguration && $0.message.contains("providers[1]") }))

        // SecretStore error containing opaque token must never leak token.
        let storeErrFactory = ProviderFactory(secretStore: ThrowingSecretStore(token: opaqueToken), transport: MockHTTPTransport())
        let storeErrResult = await storeErrFactory.build(configuration: ProvidersConfiguration(providers: [.jev()]))
        let storeIssue = try #require(storeErrResult.issues.first)
        #expect(storeIssue.kind == .secretStoreError)
        #expect(!storeIssue.message.contains(opaqueToken))
        #expect(storeIssue.message.contains("<redacted>"))

        // Initialization error containing base64-encoded key must never leak base64.
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("sk-proj-forbiddenvalue123456"), for: SecretRef(name: "provider.jev.apiKey"))
        let b64Factory = ProviderFactory(
            secretStore: secrets,
            transport: MockHTTPTransport(),
            platformFactories: PlatformProviderFactories(
                makeJev: { _, _, _ in
                    throw VersaillesError.invalidInput("failed with \(base64Key)")
                }
            )
        )
        let b64Result = await b64Factory.build(configuration: ProvidersConfiguration(providers: [.jev()]))
        let initIssue = try #require(b64Result.issues.first)
        #expect(initIssue.kind == .initializationFailed)
        #expect(!initIssue.message.contains(base64Key))
        #expect(initIssue.message.contains("<redacted>"))

        // Option key containing secret must never leak into ProviderBuildIssue.
        var badOptionEntry = ConfiguredProvider.openAI()
        badOptionEntry.options["sk-proj-forbiddenvalue123456"] = "Bearer abc12345"
        let optResult = await badFactory.build(configuration: ProvidersConfiguration(providers: [badOptionEntry]))
        let optIssue = try #require(optResult.issues.first)
        #expect(optIssue.kind == .invalidConfiguration)
        #expect(!optIssue.message.contains("forbiddenvalue"))
        #expect(!optIssue.message.contains("abc12345"))
    }

    @Test func factoryRejectsOnlyDuplicateEntriesWhileKeepingValidProvidersAndVersionRejection() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-test-token-123"), for: SecretRef(name: "provider.jev.apiKey"))
        try await secrets.setSecret(Secret("openai-test-token-123"), for: SecretRef(name: "provider.openai.apiKey"))

        let factories = PlatformProviderFactories(
            makeJev: { entry, _, _ in
                FakeDecisionProvider(id: entry.id, displayName: "Jev", capabilities: entry.capabilities)
            }
        )
        let factory = ProviderFactory(
            secretStore: secrets,
            transport: MockHTTPTransport(),
            platformFactories: factories
        )

        // [jev, jev, jev, openAI]: only duplicate occurrences at [1] and [2] are rejected;
        // first jev and openAI still register.
        let multiDupConfig = ProvidersConfiguration(
            version: 1,
            providers: [.jev(priority: 100), .jev(priority: 90), .jev(priority: 80), .openAI(priority: 70)]
        )
        let multiDupResult = await factory.build(configuration: multiDupConfig)
        #expect(multiDupResult.registeredIDs == [ProviderID(rawValue: "jev"), ProviderID(rawValue: "openai")])
        #expect(await multiDupResult.registry.decisionProvider()?.id == ProviderID(rawValue: "jev"))
        #expect(await multiDupResult.registry.generatorProvider()?.id == ProviderID(rawValue: "openai"))
        let dupMessages = multiDupResult.issues
            .filter { $0.kind == .invalidConfiguration }
            .map(\.message)
        #expect(dupMessages == [
            "Duplicate provider at providers[1]",
            "Duplicate provider at providers[2]",
        ])

        // [jev, jev(disabled), openAI]: disabled entries are excluded from duplicate detection,
        // so disabled jev is recorded in skippedDisabledIDs and both valid providers stay registered.
        let disabledDupConfig = ProvidersConfiguration(
            version: 1,
            providers: [.jev(priority: 100), .jev(priority: 50, enabled: false), .openAI(priority: 70)]
        )
        let disabledDupResult = await factory.build(configuration: disabledDupConfig)
        #expect(disabledDupResult.registeredIDs == [ProviderID(rawValue: "jev"), ProviderID(rawValue: "openai")])
        #expect(disabledDupResult.skippedDisabledIDs == [ProviderID(rawValue: "jev")])
        #expect(disabledDupResult.issues.isEmpty)

        // Unknown schema version still rejects everything, including valid providers with keys.
        let badVersionConfig = ProvidersConfiguration(version: 99, providers: [.jev(), .openAI()])
        let badVersionResult = await factory.build(configuration: badVersionConfig)
        #expect(badVersionResult.registeredIDs.isEmpty)
        #expect(badVersionResult.skippedDisabledIDs.isEmpty)
        #expect(badVersionResult.issues.count == 1)
        #expect(badVersionResult.issues[0].kind == .invalidConfiguration)
    }

    @Test func factoryIgnoresInvalidAndDisabledEntriesForDuplicateDetection() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("openai-test-token-123"), for: SecretRef(name: "provider.openai.apiKey"))
        let factory = ProviderFactory(
            secretStore: secrets,
            transport: MockHTTPTransport(),
            platformFactories: PlatformProviderFactories()
        )

        // 1. probe: [openAI invalid (model with spaces), openAI valid] -> valid entry registers.
        var invalidOpenAI = ConfiguredProvider.openAI(priority: 100)
        invalidOpenAI.model = "bad model"
        let validOpenAI = ConfiguredProvider.openAI(priority: 50)
        let invalidFirstResult = await factory.build(
            configuration: ProvidersConfiguration(version: 1, providers: [invalidOpenAI, validOpenAI])
        )
        #expect(invalidFirstResult.registeredIDs == [ProviderID(rawValue: "openai")])
        #expect(invalidFirstResult.skippedDisabledIDs.isEmpty)
        #expect(invalidFirstResult.issues.count == 1)
        #expect(invalidFirstResult.issues[0].kind == .invalidConfiguration)
        #expect(!invalidFirstResult.issues[0].message.contains("Duplicate"))

        // 2. probe: [openAI disabled, openAI enabled] -> disabled entry is skipped, enabled entry registers.
        let disabledFirstResult = await factory.build(
            configuration: ProvidersConfiguration(
                version: 1,
                providers: [.openAI(priority: 100, enabled: false), .openAI(priority: 50, enabled: true)]
            )
        )
        #expect(disabledFirstResult.registeredIDs == [ProviderID(rawValue: "openai")])
        #expect(disabledFirstResult.skippedDisabledIDs == [ProviderID(rawValue: "openai")])
        #expect(disabledFirstResult.issues.isEmpty)

        // 3. First valid enabled entry wins; a later valid duplicate is rejected.
        let mixedResult = await factory.build(
            configuration: ProvidersConfiguration(
                version: 1,
                providers: [invalidOpenAI, .openAI(priority: 80, enabled: false), .openAI(priority: 70), .openAI(priority: 60)]
            )
        )
        #expect(mixedResult.registeredIDs == [ProviderID(rawValue: "openai")])
        #expect(mixedResult.skippedDisabledIDs == [ProviderID(rawValue: "openai")])
        #expect(mixedResult.issues.count == 2)
        #expect(!mixedResult.issues[0].message.contains("Duplicate"))
        #expect(mixedResult.issues[1].message == "Duplicate provider at providers[3]")
    }

    @Test func validatesAndNormalizesBaseURLPath() throws {
        // Traversal segments (raw and percent-encoded), encoded separators, userinfo, query, fragment, backslash, NUL.
        let rejectedURLs = [
            "https://example.com/v1/../admin",
            "https://example.com/v1/%2e%2e/admin",
            "https://example.com/v1/.%2e/admin",
            "https://example.com/v1%2f..%2fadmin",
            "https://example.com/..",
            "https://example.com/v1%5csecret",
            "https://example.com/v1%00tail",
            "https://@example.com/v1",
            "https://user:pass@example.com/v1",
            "https://example.com/v1?x=1",
            "https://example.com/v1#frag",
        ]
        for raw in rejectedURLs {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) != nil, "Should reject \(raw)")
        }

        // Invalid percent-encoding checks.
        #expect(!ConfigurationValidator.hasValidPercentEncoding("/v1%"))
        #expect(!ConfigurationValidator.hasValidPercentEncoding("/v1%2"))
        #expect(!ConfigurationValidator.hasValidPercentEncoding("/v1%2G"))
        #expect(!ConfigurationValidator.hasValidPercentEncoding("/v1%zz"))
        #expect(ConfigurationValidator.hasValidPercentEncoding("/v1/hello%20world"))

        // Max path length (exact boundary accepted, +1 rejected). Use non-hex characters to test length independently of hex heuristics.
        let exactPath = "/" + String(repeating: "p", count: ConfigurationValidator.maxBaseURLPathLength - 1)
        let tooLongPath = "/" + String(repeating: "p", count: ConfigurationValidator.maxBaseURLPathLength)
        let exactURL = try #require(URL(string: "https://example.com\(exactPath)"))
        let tooLongURL = try #require(URL(string: "https://example.com\(tooLongPath)"))
        #expect(ConfigurationValidator.validateBaseURL(exactURL, for: .openAICompatible) == nil)
        let tooLongErr = try #require(ConfigurationValidator.validateBaseURL(tooLongURL, for: .openAICompatible))
        #expect(tooLongErr.contains("maximum length"))

        // Segments starting with `..` are rejected; other dot-containing segments remain valid.
        let dotdotPrefix = try #require(URL(string: "https://example.com/..foo/v1"))
        #expect(ConfigurationValidator.validateBaseURL(dotdotPrefix, for: .openAICompatible) != nil)
        let allowedDots = try #require(URL(string: "https://example.com/.hidden/a..b/v1"))
        #expect(ConfigurationValidator.validateBaseURL(allowedDots, for: .openAICompatible) == nil)

        // Normalization collapses `.`, duplicate `//`, trailing `/`, and lowercases scheme/host.
        let messyURL = try #require(URL(string: "HTTPS://EXAMPLE.COM/v1/./sub//chat/"))
        #expect(ConfigurationValidator.validateBaseURL(messyURL, for: .openAICompatible) == nil)
        #expect(ConfigurationValidator.normalizeBaseURL(messyURL)?.absoluteString == "https://example.com/v1/sub/chat")

        // ConfigurationStore.decode normalizes baseURL as well.
        let json = """
        {
          "version": 1,
          "providers": [
            {
              "id": "proxy",
              "type": "openAICompatible",
              "capabilities": ["textGeneration"],
              "priority": 10,
              "baseURL": "HTTPS://PROXY.EXAMPLE.COM/gateway/./v1//",
              "model": "gpt-6-luna"
            }
          ]
        }
        """
        let decoded = try ConfigurationStore.decode(Data(json.utf8))
        #expect(decoded.providers[0].baseURL?.absoluteString == "https://proxy.example.com/gateway/v1")
    }

    @Test func rejectsDoubleEncodingDotDotPrefixAndIPv6ZoneIdentifiers() throws {
        // 1. Double percent-encoding (`%25` followed by two hex digits), including probes.
        let doubleEncodedURLs = [
            "https://example.com/v1/%252e%252e/admin",
            "https://example.com/%252e%252e%252fadmin",
            "https://example.com/v1%252f..%252fadmin",
            "https://example.com/v1%255c..%255cadmin",
            "https://example.com/v1/%252E/admin",
            "https://example.com/v1/%2525/admin",
        ]
        for raw in doubleEncodedURLs {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) != nil, "Should reject double-encoded \(raw)")
            #expect(ConfigurationValidator.normalizeBaseURL(url) == nil, "normalizeBaseURL should reject \(raw)")
            #expect(throws: Error.self) {
                _ = try decodeSingleProviderBaseURL(raw)
            }
        }
        // Single `%25` not followed by two hex digits is not double-encoding.
        #expect(!ConfigurationValidator.hasDoublePercentEncoding("/v1/100%25/chat"))
        #expect(!ConfigurationValidator.hasDoublePercentEncoding("/v1/a%252/chat"))
        #expect(ConfigurationValidator.hasDoublePercentEncoding("/v1/%252e/chat"))

        // 2. Decoded segments starting with `..` (including `..;` and probes).
        let dotDotPrefixURLs = [
            "https://example.com/v1/..;/admin",
            "https://example.com/v1/..%3b/admin",
            "https://example.com/v1/%2e%2e%3b/admin",
            "https://example.com/v1/..%09/admin",
            "https://example.com/v1/..%20/admin",
            "https://example.com/v1/.../admin",
            "https://example.com/..foo/v1",
        ]
        for raw in dotDotPrefixURLs {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) != nil, "Should reject '..'-prefixed segment in \(raw)")
            #expect(ConfigurationValidator.normalizeBaseURL(url) == nil, "normalizeBaseURL should reject \(raw)")
            #expect(throws: Error.self) {
                _ = try decodeSingleProviderBaseURL(raw)
            }
        }

        // 3. IPv6 zone identifiers (`%25` or `%` inside brackets) in any scheme, including probes.
        let ipv6ZoneURLs = [
            "https://[fe80::1%25en0]/v1",
            "https://[::1%25en0]/v1",
            "http://[fe80::1%25en0]/v1",
            "http://[::1%25en0]/v1",
            "https://[fe80::1%25en0]:8443/v1",
        ]
        for raw in ipv6ZoneURLs {
            let url = try #require(URL(string: raw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) != nil, "Should reject IPv6 zone in \(raw)")
            #expect(ConfigurationValidator.normalizeBaseURL(url) == nil, "normalizeBaseURL should reject \(raw)")
            #expect(throws: Error.self) {
                _ = try decodeSingleProviderBaseURL(raw)
            }
        }
        // Raw `%` inside brackets is also detected directly by helper.
        #expect(ConfigurationValidator.hasIPv6ZoneIdentifier(in: "https://[fe80::1%en0]/v1", host: "fe80::1", percentEncodedHost: nil))

        // Valid IPv6 loopback and encoded localhost remain accepted.
        for validRaw in ["https://[::1]/v1", "http://[::1]:11434/v1", "http://%6cocalhost:11434/v1"] {
            let url = try #require(URL(string: validRaw))
            #expect(ConfigurationValidator.validateBaseURL(url, for: .openAICompatible) == nil, "Should keep valid \(validRaw)")
        }
        let encodedLocalhost = try #require(URL(string: "http://%6cocalhost:11434/v1"))
        #expect(ConfigurationValidator.normalizeBaseURL(encodedLocalhost)?.absoluteString == "http://localhost:11434/v1")
    }

    private func decodeSingleProviderBaseURL(_ rawBaseURL: String) throws -> ProvidersConfiguration {
        let json = """
        {
          "version": 1,
          "providers": [
            {
              "id": "proxy",
              "type": "openAICompatible",
              "capabilities": ["textGeneration"],
              "priority": 10,
              "baseURL": "\(rawBaseURL)",
              "model": "gpt-6-luna"
            }
          ]
        }
        """
        return try ConfigurationStore.decode(Data(json.utf8))
    }
}

private extension ConfiguredProvider {
    func withID(_ raw: String) -> ConfiguredProvider {
        var copy = self
        copy.id = ProviderID(rawValue: raw)
        return copy
    }
}
