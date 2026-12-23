import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

@Suite("One key that decides and writes")
struct SharedKeyServiceTests {
    private let key = "fake-key-for-tests"

    private func tester(_ body: String, status: Int = 200, savedFor entry: ConfiguredProvider? = nil) async throws
        -> (ProviderConnectionTester, StubTransport) {
        let secrets = InMemorySecretStore()
        if let ref = entry?.secretRef { try await secrets.setSecret(Secret(key), for: ref) }
        let transport = StubTransport { _ in HTTPResponse(statusCode: status, body: Data(body.utf8)) }
        return (ProviderConnectionTester(secretStore: secrets, transport: transport), transport)
    }

    private func names(_ result: ModelListResult) -> [String] {
        guard case let .loaded(models) = result else { return [] }
        return models.map(\.id)
    }

    private func model(_ id: String) throws -> ProviderModelInfo {
        let all = try #require(ProviderConnectionTester.parseModels(from: Data(ServiceModelLists.openCode.utf8)))
        return try #require(all.first { $0.id == id })
    }

    // MARK: Lists

    @Test func openCodeListsOnlyWhatEachTabUses() async throws {
        let (tester, transport) = try await tester(ServiceModelLists.openCode, savedFor: .openCode())
        #expect(names(await tester.listModels(for: .openCodeDecision()))
            == ["gemini-decision-2", "gpt-6-luna-decision", "jev-1.13-free", "jev-1.16"])
        // Out: media, voice, embeddings, the routes the app does not speak, and what is free only inside OpenCode.
        #expect(names(await tester.listModels(for: .openCode()))
            == ["claude-haiku-5-5", "glm-5.3", "glm-5.3-flash", "qwen3.8-flash"])
        let requests = transport.recordedRequests()
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.url.absoluteString == "https://opencode.ai/inference/v1/models")
            #expect(request.headers["Authorization"] == "Bearer \(key)" && request.headers["x-api-key"] == nil)
            #expect(request.headers[OpenCodeSession.header] == nil)
        }
        // Without a key the list still opens.
        let (keyless, open) = try await self.tester(ServiceModelLists.openCode)
        #expect(!names(await keyless.listModels(for: .openCode())).isEmpty)
        #expect(open.recordedRequests().allSatisfy { $0.headers["Authorization"] == nil })
    }

    @Test func quebraGalhoListsOnlyWhatEachTabUses() async throws {
        let (tester, transport) = try await tester(ServiceModelLists.quebraGalho, savedFor: .quebraGalho())
        #expect(names(await tester.listModels(for: .quebraGalhoDecision())) == ["gpt-6-luna-decisions", "jev-1.13", "jev-1.14"])
        #expect(names(await tester.listModels(for: .quebraGalho())) == ["claude-haiku-5.5", "muse-ember-1.1"])
        for request in transport.recordedRequests() {
            #expect(request.url.absoluteString == "https://api.quebragalho.dev/v1/models")
            #expect(request.headers["Authorization"] == "Bearer \(key)")
        }
    }

    @Test func anotherServiceIsFilteredOnlyByADeclaredType() async throws {
        let body = #"{"data":[{"id":"plain"},{"id":"writer","type":"llm"},{"id":"pictures","type":"image"},{"id":"vectors","type":"embeddings"}]}"#
        let entry = ConfiguredProvider.openRouter()
        let (tester, _) = try await tester(body, savedFor: entry)
        #expect(names(await tester.listModels(for: entry)) == ["plain", "writer"])
    }

    @Test func aListWithNothingForTheTabSaysSo() async throws {
        let entry = ConfiguredProvider.quebraGalhoDecision()
        let (tester, _) = try await tester(#"{"data":[{"id":"muse-ember-1.1"}]}"#, savedFor: entry)
        guard case let .unavailable(report) = await tester.listModels(for: entry) else {
            Issue.record("expected no list")
            return
        }
        #expect(!report.messagePtBR.isEmpty)
    }

    // MARK: An address typed by hand

    private static func typed(_ address: String, _ type: ConfiguredProviderType) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "typed"), type: type, displayName: "Meu", capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: 1, baseURL: URL(string: address), model: "m", secretRef: SecretRef(name: "provider.typed.apiKey"))
    }

    @Test("OpenCode is known by its address, however it was typed", arguments: [
        ("https://opencode.ai/inference/anthropic/v1", ConfiguredProviderType.anthropic, OpenCodePlan.balance), ("https://opencode.ai/inference/anthropic/v1/", .anthropic, .balance),
        ("https://opencode.ai/inference/go/anthropic/v1", .anthropic, .go), ("https://OpenCode.ai/Inference/Anthropic/V1", .anthropic, .balance),
        ("HTTPS://OPENCODE.AI/INFERENCE/GO/ANTHROPIC", .anthropic, .go), ("https://opencode.ai/inference/openai/v1/", .openAICompatible, .balance),
        ("https://opencode.ai/inference/go/OpenAI/V1", .openAICompatible, .go), ("https://opencode.ai/Inference/SystemOne/V1/", .jev, .balance),
        ("https://opencode.ai/inference/openai/v1", .openAICompatible, .balance), ("https://opencode.ai/inference/anthropic", .anthropic, .balance),
    ])
    func typedByHand(_ address: String, _ type: ConfiguredProviderType, _ plan: OpenCodePlan) async throws {
        let entry = Self.typed(address, type)
        #expect(entry.sharedKeyService == .openCode && entry.openCodePlan == plan)
        #expect(!entry.needsPaidTest)
        // The test proves the key and says what OpenCode's refusal means.
        let (tester, _) = try await tester("{}", status: 402, savedFor: entry)
        let report = await tester.test(entry)
        #expect(report.failure == .insufficientBalance, "\(report.messagePtBR)")
    }

    @Test("another address is not OpenCode", arguments: [
        "https://opencode.ai/v1", "https://opencode.ai/inference/anthropic/v2", "https://opencode.ai/inference/anthropic/v1/v1",
        "https://opencode.ai.example.com/inference/anthropic/v1", "https://example.com/inference/anthropic/v1", "https://opencode.ai/inference/openai",
    ])
    func notOpenCode(_ address: String) {
        #expect(Self.typed(address, .anthropic).sharedKeyService == nil)
    }

    @Test("only OpenCode's path loses its capitals")
    func capitals() throws {
        func normalized(_ address: String) throws -> String? {
            try ConfigurationValidator.normalizeBaseURL(#require(URL(string: address)))?.absoluteString
        }
        #expect(try normalized("https://OpenCode.ai/Inference/Go/Anthropic/V1/") == "https://opencode.ai/inference/go/anthropic/v1")
        #expect(try normalized("https://example.com/Inference/V1/") == "https://example.com/Inference/V1")
        #expect(try normalized("https://api.quebragalho.dev/V1") == "https://api.quebragalho.dev/V1")
    }

    // MARK: Route and capabilities

    @Test func theListChoosesTheRouteAndTheNameDoesWithoutIt() throws {
        let messages = ConfiguredProvider.openCode()
        #expect(messages.type == .anthropic)
        #expect(messages.baseURL?.absoluteString == "https://opencode.ai/inference/anthropic")
        #expect(messages.capabilities.contains(.imageInput))

        let chat = messages.withModel("glm-5.3").fitted(to: try model("glm-5.3"))
        #expect(chat.type == .openAICompatible)
        #expect(chat.baseURL?.absoluteString == "https://opencode.ai/inference/openai/v1")
        #expect(!chat.capabilities.contains(.imageInput))
        #expect(chat.options["apiVersion"] == nil)
        #expect((chat.id, chat.secretRef, chat.priority) == (messages.id, messages.secretRef, messages.priority))
        #expect(messages.withModel("glm-5.3-flash").fitted(to: try model("glm-5.3-flash")).capabilities.contains(.imageInput))

        // The list says `messages` for this one; the name alone would not.
        #expect(chat.withModel("qwen3.8-flash").fitted(to: try model("qwen3.8-flash")).type == .anthropic)
        #expect(chat.withModel("qwen3.8-flash").fitted().type == .openAICompatible)
        #expect(chat.withModel("claude-sonnet-5-6").fitted() == messages.withModel("claude-sonnet-5-6"))
        for entry in [messages, chat, .openCodeDecision(), .quebraGalhoDecision()] {
            #expect(ConfigurationValidator.validate(entry) == nil)
        }
    }

    @Test func onlyJevTakesImagesAndBoxes() {
        #expect(ConfiguredProvider.openCodeDecision().capabilities == ConfiguredProvider.jev().capabilities)
        #expect(ConfiguredProvider.quebraGalhoDecision().capabilities == ConfiguredProvider.jev().capabilities)
        for model in ["gemini-decision-2", "gpt-6-luna-decision"] {
            #expect(ConfiguredProvider.openCodeDecision(model: model).capabilities
                == [.decisionNoul, .decisionChoice, .decisionScore, .textInput])
        }
        #expect(ConfiguredProvider.jev().fitted() == .jev())
        #expect(ConfiguredProvider.quebraGalho().fitted() == .quebraGalho())
        #expect(ConfiguredProvider.quebraGalhoAnthropic().sharedKeyService == nil)
    }

    // MARK: One key

    @Test func bothUsesReadOneKeyAndComeBackWithIt() throws {
        for service in SharedKeyService.allCases {
            var configuration = ProvidersConfiguration.defaults
            #expect(configuration.missingUses(of: service) == [.decision, .text])
            let decision = try configuration.add(configuration.entry(turningOn: .decision, of: service))
            let text = try configuration.add(configuration.entry(turningOn: .text, of: service))
            #expect(decision.secretRef == service.secretRef && text.secretRef == service.secretRef)
            #expect(decision.id != text.id)
            #expect(configuration.missingUses(of: service).isEmpty)
            #expect(configuration.groupedForUI().first?.entries.last?.provider == decision)

            configuration.remove(providerID: decision.id)
            #expect(configuration.mayUseSavedKey(configuration.entry(turningOn: .decision, of: service)))
            #expect(configuration.entry(turningOn: .decision, of: service) == decision)

            let index = try #require(configuration.providers.firstIndex { $0.id == text.id })
            configuration.providers[index].enabled = false
            #expect(configuration.missingUses(of: service) == [.decision, .text])
            #expect(configuration.entry(turningOn: .text, of: service) == text)
        }
    }

    @Test func aKeyNeverGoesToAnotherHost() throws {
        let elsewhere = try #require(URL(string: "https://proxy.example.com/v1"))
        // A provider the person had named like the service owns that reference.
        var configuration = ProvidersConfiguration()
        let own = try configuration.addOpenAICompatible(displayName: "OpenCode", baseURL: elsewhere, model: "m")
        #expect(own.secretRef == SharedKeyService.openCode.secretRef)
        let decision = try configuration.add(configuration.entry(turningOn: .decision, of: .openCode))
        #expect(decision.secretRef != own.secretRef)
        #expect(!configuration.mayUseSavedKey(own.withBaseURL(decision.baseURL)))
        let text = configuration.entry(turningOn: .text, of: .openCode)
        #expect(text.secretRef == decision.secretRef && text.id != own.id)
        #expect(ConfigurationValidator.validate(decision) == nil && ConfigurationValidator.validate(text) == nil)

        // And the other way round: a new address does not start on the service's key.
        var reversed = ProvidersConfiguration()
        try reversed.add(reversed.entry(turningOn: .decision, of: .openCode))
        let later = try reversed.addOpenAICompatible(displayName: "OpenCode", baseURL: elsewhere, model: "m")
        #expect(later.secretRef != SharedKeyService.openCode.secretRef)
        #expect(!reversed.mayUseSavedKey(later.withSecret(SharedKeyService.openCode.secretRef)))
    }

    // MARK: Test of the key

    /// OpenCode as measured: the free model answers any good key, and the usage page only a key with Go.
    private func openCode(
        go: Bool, usage: String = OpenCodeSamples.usage, keyIsGood: Bool = true, entry: ConfiguredProvider
    ) async throws -> (ProviderConnectionTester, StubTransport) {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(key), for: try #require(entry.secretRef))
        let transport = StubTransport { request in
            guard keyIsGood else { return HTTPResponse(statusCode: 401) }
            guard request.url.path.hasSuffix("/usage") else {
                return HTTPResponse(statusCode: 200, body: Data(OpenCodeSamples.ping.utf8))
            }
            return go ? HTTPResponse(statusCode: 200, body: Data(usage.utf8)) : HTTPResponse(statusCode: 404)
        }
        return (ProviderConnectionTester(secretStore: secrets, transport: transport), transport)
    }

    @Test func openCodeProvesTheKeyForFreeFromEitherTab() async throws {
        for entry in [ConfiguredProvider.openCode(), .openCodeDecision(), .openCode(model: "glm-5.3").paid(by: .go)] {
            let (tester, transport) = try await openCode(go: true, entry: entry)
            let (report, account) = await tester.checkOpenCodeKey(entry)
            #expect(report.isSuccess && report.providerID == entry.id && !report.mayCostMoney && !report.performedPaidCall)
            #expect(account == .init(plan: .go))
            let requests = transport.recordedRequests()
            #expect(Set(requests.map(\.url.absoluteString)) == [
                "https://opencode.ai/inference/systemone/v1/systemone", "https://opencode.ai/inference/go/v1/usage",
            ])
            for request in requests { #expect(request.headers["Authorization"] == "Bearer \(key)") }
            let asked = try #require(requests.first { $0.method == "POST" }?.body)
            #expect(String(decoding: asked, as: UTF8.self).contains("jev-1.13-free"))
        }
        let (refusing, _) = try await openCode(go: false, keyIsGood: false, entry: .openCode())
        #expect(await refusing.test(.openCode()).failure == .rejectedKey)
    }

    @Test func theTestSaysWhenThePlanIsNotTheOneChosen() async throws {
        let balance = ConfiguredProvider.openCode(), go = balance.paid(by: .go)
        let (withGo, _) = try await openCode(go: true, entry: go)
        #expect(await withGo.test(go).isSuccess)
        let other = await withGo.test(balance)
        #expect(other.isSuccess && other.messagePtBR.contains("Go"))
        let (withoutGo, _) = try await openCode(go: false, entry: go)
        #expect(await withoutGo.openCodeAccount(for: go) == .init(plan: .balance))
        #expect(await withoutGo.test(balance).isSuccess)
        #expect(await withoutGo.test(go).failure == .insufficientBalance)
        let used = OpenCodeSamples.usage.replacingOccurrences(of: #""percent":0"#, with: #""percent":100"#)
        let (atLimit, _) = try await openCode(go: true, usage: used, entry: go)
        #expect(await atLimit.test(go).failure == .rateLimited)
    }

    @Test func noAnswerIsNotTheSameAsNoPlan() async throws {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(key), for: SharedKeyService.openCode.secretRef)
        let offline = StubTransport { _ in throw URLError(.notConnectedToInternet) }
        #expect(await ProviderConnectionTester(secretStore: secrets, transport: offline).openCodeAccount(for: .openCode()) == nil)
        // No key, or a provider somewhere else: nothing is asked.
        let silent = StubTransport { _ in HTTPResponse(statusCode: 200) }
        #expect(await ProviderConnectionTester(secretStore: InMemorySecretStore(), transport: silent).openCodeAccount(for: .openCode()) == nil)
        #expect(await ProviderConnectionTester(secretStore: secrets, transport: silent).openCodeAccount(for: .quebraGalho()) == nil)
        #expect(silent.recordedRequests().isEmpty)
    }

    // MARK: Go plan

    @Test func theGoPlanChangesOnlyTheAddress() throws {
        let addresses = [
            (ConfiguredProvider.openCodeDecision(), "systemone/v1"), (.openCode(), "anthropic"), (.openCode(model: "glm-5.3"), "openai/v1"),
        ]
        for (entry, path) in addresses {
            let go = entry.paid(by: .go)
            #expect(entry.openCodePlan == .balance && go.openCodePlan == .go)
            #expect(go.baseURL?.absoluteString == "https://opencode.ai/inference/go/" + path)
            #expect(go.sharedKeyService == .openCode && go.fitted() == go && go.paid(by: .balance) == entry)
            #expect(ConfigurationValidator.validate(go) == nil)
        }
        // Another model takes the other route and stays on the plan.
        let glm = ConfiguredProvider.openCode().paid(by: .go).withModel("glm-5.3").fitted(to: try model("glm-5.3"))
        #expect(glm.baseURL?.absoluteString == "https://opencode.ai/inference/go/openai/v1")
        #expect(ConfiguredProvider.quebraGalho().paid(by: .go) == .quebraGalho())
    }

    @Test func theGoListIsAskedWithTheKeyAndMayBeEmpty() async throws {
        let entry = ConfiguredProvider.openCode().paid(by: .go)
        let (tester, transport) = try await tester(#"{"object":"list","data":[]}"#, savedFor: entry)
        #expect(await tester.catalog(for: entry) == .loaded([]))
        guard case .unavailable = await tester.listModels(for: entry) else {
            Issue.record("expected no list")
            return
        }
        #expect(transport.recordedRequests().allSatisfy {
            $0.url.absoluteString == "https://opencode.ai/inference/go/v1/models" && $0.headers["Authorization"] == "Bearer \(key)"
        })
    }

    @Test func theFirstModelIsOneTheAccountHas() throws {
        let all = try #require(ProviderConnectionTester.parseModels(from: Data(ServiceModelLists.openCode.utf8)))
        #expect(all.suggestion(for: .openCode()) == "claude-haiku-5-5")
        let withoutHaiku = all.filter { $0.id != "claude-haiku-5-5" }
        #expect(withoutHaiku.suggestion(for: .openCode()) == "qwen3.8-flash")
        #expect(all.filter { $0.id == "glm-5.3" }.suggestion(for: .openCode()) == "glm-5.3")
        #expect(all.filter { $0.id == "gpt-image-2.5-sunburst" }.suggestion(for: .openCode()) == nil)
        #expect(all.suggestion(for: .openCodeDecision()) == "jev-1.16")
        let chat = { ProviderModelInfo(id: $0, kind: "chat", textRoute: .chatCompletions) }
        #expect([chat("gemini-4-pro"), chat("glm-5-mini")].suggestion(for: .openCode()) == "glm-5-mini")
    }

    @Test func aSecondUseFollowsThePlanOfItsKey() throws {
        var configuration = ProvidersConfiguration()
        try configuration.add(configuration.entry(turningOn: .decision, of: .openCode, plan: .go))
        #expect(configuration.entry(turningOn: .text, of: .openCode).openCodePlan == .go)
        #expect(configuration.entry(turningOn: .text, of: .openCode, plan: .balance).openCodePlan == .balance)
        #expect(configuration.entry(turningOn: .text, of: .quebraGalho) == .quebraGalho(priority: configuration.entry(turningOn: .text, of: .quebraGalho).priority))
    }

    @Test func anotherKeyHasItsOwnReference() throws {
        let zen = try #require(URL(string: "https://opencode.ai/zen/v1"))
        var configuration = ProvidersConfiguration()
        let old = try configuration.addOpenAICompatible(displayName: "OpenCode", baseURL: zen, model: "m")
        #expect(configuration.entry(turningOn: .text, of: .openCode).secretRef == old.secretRef)
        let decision = configuration.entry(turningOn: .decision, of: .openCode, ownKey: true)
        let text = configuration.entry(turningOn: .text, of: .openCode, ownKey: true)
        #expect(decision.secretRef == text.secretRef && decision.secretRef != old.secretRef)
        #expect(!configuration.mayUseSavedKey(text))
        #expect(ConfigurationValidator.validate(text) == nil)
    }

    // MARK: Refusals

    @Test func eachRefusalSaysWhatToDo() {
        let go = OpenCodePlan.go.chat
        for language in ["pt-BR", "en-US"] {
            let texts = OpenCodeRefusal.allCases.map { SpokenMessages.openCodeRefusal($0, preferredLanguages: [language]) }
            #expect(Set(texts).count == 3)
            for refusal in OpenCodeRefusal.allCases {
                let error = VersaillesError.http(status: 402, bodyPreview: refusal.rawValue)
                let text = SpokenMessages.openCodeRefusal(refusal, preferredLanguages: [language])
                #expect(SpokenMessages.textModelFailure(error, preferredLanguages: [language]) == text)
                #expect(SpokenMessages.decisionUnavailable(.init(failure: error), preferredLanguages: [language]) == text)
            }
        }
        #expect(OpenCodeRefusal(status: 402, body: "", url: go) == .goLimit)
        #expect(OpenCodeRefusal(status: 402, body: "", url: OpenCodePlan.balance.chat) == .noBalance)
        #expect(OpenCodeRefusal(status: 403, body: "no", url: go) == nil)
        #expect(OpenCodeRefusal(status: 402, body: "", url: SharedKeyService.quebraGalhoAPI) == nil)
    }

    @Test func quebraGalhoProvesTheDecisionKeyForFree() async throws {
        let entry = ConfiguredProvider.quebraGalhoDecision()
        let (tester, transport) = try await tester(ServiceModelLists.quebraGalho, savedFor: entry)
        let report = await tester.test(entry)
        #expect(report.isSuccess && !report.mayCostMoney)
        #expect(transport.recordedRequests().map(\.method) == ["GET"])
        let (refusing, _) = try await self.tester("{}", status: 401, savedFor: entry)
        #expect(await refusing.test(entry).failure == .rejectedKey)
    }

    @Test func theKeyPagesAreKnown() {
        #expect(ProviderKeyPage.url(for: .openCode())?.absoluteString == "https://opencode.ai/console")
        #expect(ProviderKeyPage.url(for: .openCodeDecision()) == ProviderKeyPage.url(for: .openCode()))
        #expect(ProviderKeyPage.url(for: .quebraGalhoDecision()) == ProviderKeyPage.url(for: .quebraGalho()))
    }

    // MARK: Saved files

    @Test func aFileFromBeforeStillOpensAndOnlyGainsTheDecision() throws {
        let before = #"""
        {"version":1,"providers":[
          {"id":"jev","type":"jev","displayName":"Jev 1.16","capabilities":["decisionNoul","decisionChoice","decisionScore","decisionBox","textInput","imageInput"],
           "priority":100,"enabled":true,"baseURL":"https://api.typesafe.ai/v1","model":"jev-1.16.0","secretRef":"provider.jev.apiKey","limits":{"timeoutSeconds":10},"options":{}},
          {"id":"quebragalho","type":"openAICompatible","displayName":"QuebraGalho","capabilities":["textInput","textGeneration","streamingOutput"],
           "priority":70,"enabled":true,"baseURL":"https://api.quebragalho.dev/v1","model":"muse-ember-1.1","secretRef":"provider.quebragalho.apiKey","limits":{"timeoutSeconds":60},"options":{}}
        ]}
        """#
        var configuration = try decoded(before)
        #expect(configuration.providers.first == .jev())
        #expect(configuration.providers.last == .quebraGalho(priority: 70))
        #expect(configuration.missingUses(of: .quebraGalho) == [.decision])
        let old = configuration.providers
        try configuration.add(configuration.entry(turningOn: .decision, of: .quebraGalho))
        try configuration.add(configuration.entry(turningOn: .text, of: .openCode))
        let file = FileManager.default.temporaryDirectory.appending(path: "shared-key-\(UUID().uuidString)/providers.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = ConfigurationStore(fileURL: file)
        try store.save(configuration)
        let read = try store.load()
        #expect(read == configuration)
        #expect(Array(read.providers.prefix(2)) == old)
    }

    private func decoded(_ text: String) throws -> ProvidersConfiguration {
        // `SecretRef` is written as an object by some versions; take the shape this build writes.
        let sample = try JSONEncoder().encode(SecretRef(name: "x"))
        let isObject = sample.first == UInt8(ascii: "{")
        let body = isObject ? text.replacingOccurrences(of: #""secretRef":"([^"]+)""#, with: #""secretRef":{"name":"$1"}"#, options: .regularExpression) : text
        return try ConfigurationStore.decode(Data(body.utf8))
    }
}

private enum OpenCodeSamples {
    static let ping = #"{"answers":{"ping":{"type":"noul","noul":0.71}},"usage":{"input_tokens":5}}"#
    static let usage = #"{"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"x"},"weekly":{"status":"ok","percent":12},"monthly":{"status":"ok","percent":3}}}"#
}

private extension ConfiguredProvider {
    func withBaseURL(_ url: URL?) -> ConfiguredProvider { var copy = self; copy.baseURL = url; return copy }
    func withSecret(_ ref: SecretRef) -> ConfiguredProvider { var copy = self; copy.secretRef = ref; return copy }
}
