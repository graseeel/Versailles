import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

@Suite("OpenCode and QuebraGalho in Settings", .timeLimit(.minutes(5))) @MainActor
struct SharedKeyProviderTests {
    @MainActor private final class Harness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shared-key-\(UUID().uuidString)")
        let suite = "Versailles.SharedKeyProviderTests." + UUID().uuidString
        let shortcut = GlobalShortcut {}
        let secrets = InMemorySecretStore()
        let transport = MockHTTPTransport()
        let model: ShellModel

        /// `go`: the ids the account of the key has on in the Go plan. Nil for an account without it.
        init(online: Bool = true, go: [String]? = nil) throws {
            if online {
                let ping = #"{"answers":{"ping":{"type":"noul","noul":0.71}},"usage":{"input_tokens":5}}"#
                let on = ServiceModelLists.openCode.split(separator: "\n").filter { line in
                    go?.contains { line.contains(#""id":"\#($0)""#) } == true
                }.map { $0.hasSuffix(",") ? String($0.dropLast()) : String($0) }
                for (address, status, body) in [
                    ("https://opencode.ai/inference/systemone/v1/systemone", 200, ping),
                    ("https://opencode.ai/inference/go/v1/usage", go == nil ? 401 : 200, #"{"usage":{"rolling":{"status":"ok","percent":0}}}"#),
                    ("https://opencode.ai/inference/go/v1/models", 200, #"{"data":[\#(on.joined(separator: ","))]}"#),
                ] {
                    transport.addResponse(HTTPResponse(statusCode: status, body: Data(body.utf8)), for: try #require(URL(string: address)))
                }
                for (address, body) in [("https://opencode.ai/inference/v1/models", ServiceModelLists.openCode),
                                        ("https://api.quebragalho.dev/v1/models", ServiceModelLists.quebraGalho)] {
                    transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: try #require(URL(string: address)))
                }
            }
            model = ShellModel(
                permissions: FakePermissionsProvider(statuses: Dictionary(
                    uniqueKeysWithValues: OnboardingFlow.minimumRequiredPermissions.map { ($0, .granted) })),
                hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                    chip: "Test", architecture: "arm64", physicalMemoryBytes: 8 << 30, hasNeuralEngine: true,
                    osName: "macOS", osVersion: OSVersion(major: 26, minor: 0, patch: 0))),
                secrets: secrets, transport: transport,
                factories: PlatformProviderFactories(makeJev: { entry, key, transport in
                    JevDecisionProvider(configuration: .init(
                        id: entry.id, baseURL: try #require(entry.baseURL), model: entry.model, apiKey: key,
                        capabilities: entry.capabilities), transport: transport)
                }),
                shortcut: shortcut,
                store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
                progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
                defaults: try #require(UserDefaults(suiteName: suite)), reopen: { true },
                runDemo: { _ in .succeeded }, onMute: { _ in })
        }

        func reachProviders() async throws {
            await model.load()
            try await model.next()
            try await model.next()
            try await model.next(skip: true)
        }

        func add(_ service: SharedKeyService, _ uses: [SharedKeyService.Use] = [.decision, .text], key: String? = "fake-key-for-tests") async throws {
            try await model.save(uses.map { model.entry(turningOn: $0, of: service) }, key: key.map { Secret($0) })
        }

        func entry(_ id: String) throws -> ConfiguredProvider {
            try #require(model.configuration.providers.first { $0.id.rawValue == id })
        }

        func clean() {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    @Test(arguments: SharedKeyService.allCases)
    func oneKeyFinishesTheSetupWithBothModelsWorking(service: SharedKeyService) async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        #expect(!model.canContinue)
        try await harness.add(service)
        #expect(await harness.secrets.allRefs() == [service.secretRef])
        #expect(model.state.configuredDecisionKeyPresent && model.canContinue)
        #expect(DecisionKeyHelp.missing(in: .decision, keyPresent: model.state.configuredDecisionKeyPresent, keyUnreadable: false) == nil)
        #expect(!model.issues.contains { $0.providerID.rawValue.hasPrefix(service.rawValue) })
        try await model.next()
        // Straight through the flow: the system gives a shortcut to only one test at a time.
        try await model.flow.skipDemo()
        await model.refreshPermissions()
        #expect(model.state.currentStep == .completed)
        // The presets without a key stay above in the list and out of the way.
        let services = await model.routingServices()
        let decision = try #require(await services.registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]))
        #expect(decision.id.rawValue == service.rawValue + "-decision")
        #expect(decision.answerTimeout == .milliseconds(2500))
        #expect(await services.registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]).map(\.id.rawValue) == [service.rawValue])
    }

    @Test func whoAlreadyWritesWithQuebraGalhoOnlyTurnsDecidingOn() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        try await harness.add(.quebraGalho, [.text])
        #expect(!model.state.configuredDecisionKeyPresent)
        #expect(model.writerThatCanDecide == .quebraGalho)
        #expect(await model.hasSavedKey(for: .quebraGalhoDecision(), of: .quebraGalho))
        let names = await model.availableModels(model.configuration.entry(turningOn: .decision, of: .quebraGalho), key: nil)
        #expect(names == ["gpt-6-luna-decisions", "jev-1.13", "jev-1.14"])
        try await model.turnOn(.decision, of: .quebraGalho)
        #expect(model.state.configuredDecisionKeyPresent)
        #expect(model.writerThatCanDecide == nil)
        #expect(await harness.secrets.allRefs().count == 1)
    }

    /// Two QuebraGalho entries from before, and only the second has a key that works.
    @Test(arguments: [true, false]) func decidingUsesTheKeyThatWorks(oldIsOn: Bool) async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        var old = try model.newProvider(.quebraGalho, title: "", address: "", name: "muse-ember-1.1")
        old.enabled = oldIsOn
        try await model.save(old)
        let working = try model.newProvider(.quebraGalho, title: "", address: "", name: "muse-ember-1.1")
        #expect(working.secretRef != old.secretRef)
        try await model.save(working, key: Secret("fake-key-for-tests"))
        #expect(model.writerThatCanDecide == .quebraGalho)
        #expect(await model.hasSavedKey(for: .quebraGalhoDecision(), of: .quebraGalho))
        try await model.turnOn(.decision, of: .quebraGalho)
        #expect(try harness.entry("quebragalho-decision").secretRef == working.secretRef)
        #expect(model.state.configuredDecisionKeyPresent)
    }

    @Test func theKeyOfTheOpenEditorIsTheOneUsed() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        for key in ["fake-key-of-home", "fake-key-of-work"] {
            try await model.save(try model.newProvider(.quebraGalho, title: "", address: "", name: "muse-ember-1.1"), key: Secret(key))
        }
        let work = try harness.entry("quebragalho-b")
        try await model.turnOn(.decision, of: .quebraGalho, withKeyOf: work)
        #expect(try harness.entry("quebragalho-decision").secretRef == work.secretRef)
    }

    /// Both uses are off, and each was left with a key of its own.
    @Test func aPastedKeyServesBothUses() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        var own = try model.newProvider(.openAI, title: "Meu QG", address: "https://api.quebragalho.dev/v1", name: "muse-ember-1.1")
        own.enabled = false
        try await model.save(own)
        var decision = ConfiguredProvider.quebraGalhoDecision()
        decision.enabled = false
        try await model.save(decision)
        #expect(own.secretRef != decision.secretRef)
        try await harness.add(.quebraGalho)
        #expect(try harness.entry("meu-qg").enabled && harness.entry("quebragalho-decision").enabled)
        #expect(!model.issues.contains { ["meu-qg", "quebragalho-decision"].contains($0.providerID.rawValue) })
    }

    /// An entry of another host that took the name and the reference first.
    @Test func aKeyOfAnotherHostIsNeverSentToTheService() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        let other = try model.newProvider(.openAI, title: "OpenCode", address: "https://proxy.example.com/v1", name: "m")
        try await model.save(other, key: Secret("other-host-key-123"))
        #expect(other.secretRef == SharedKeyService.openCode.secretRef)
        #expect(await model.hasSavedKey(for: .openCodeDecision(), of: .openCode) == false)
        try await harness.add(.openCode, key: nil)
        for use in SharedKeyService.Use.allCases {
            let entry = try #require(model.configuration.providers.first { $0.sharedKeyService == .openCode && $0.functionGroup == use.group })
            #expect(entry.secretRef != other.secretRef)
            _ = await model.availableModels(entry, key: nil)
            await model.checkProvider(entry)
        }
        for request in harness.transport.recordedRequests() where request.url.host != "proxy.example.com" {
            #expect(!request.headers.values.contains { $0.contains("other-host-key-123") })
        }
    }

    @Test func theMenuOffersOpenCodeUntilBothUsesAreOn() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        #expect(model.newProviderChoices.filter { $0 == .openCode }.count == 1)
        try await harness.add(.openCode, [.decision])
        #expect(model.newProviderChoices.contains(.openCode))
        try await harness.add(.openCode, [.text], key: nil)
        #expect(!model.newProviderChoices.contains(.openCode))
        var off = try harness.entry("opencode")
        off.enabled = false
        try await model.save(off)
        #expect(model.newProviderChoices.contains(.openCode))
        try await model.turnOn(.text, of: .openCode)
        #expect(try harness.entry("opencode").enabled)
        #expect(model.configuration.providers.filter { $0.sharedKeyService == .openCode }.count == 2)
    }

    @Test func theFormOpensWhereThePersonIs() {
        let selection = ProviderSelection()
        selection.add(.openCode)
        #expect(selection.group == .decision && selection.custom == .openCode)
        selection.group = .text
        selection.add(.quebraGalho)
        #expect(selection.group == .text)
        selection.group = .voice
        selection.add(.openCode)
        #expect(selection.group == .decision)
        selection.add(.openAI)
        #expect(selection.group == .text)
    }

    @Test func changingTheModelInTheEditorChangesTheRoute() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        try await harness.add(.openCode)
        for (name, type) in [("glm-5.3", ConfiguredProviderType.openAICompatible), ("qwen3.8-flash", .anthropic)] {
            let draft = ProviderDraft(try harness.entry("opencode"))
            draft.entry.model = name
            draft.submit(.save, model: model) {}
            await settle(model)
            #expect(try harness.entry("opencode").model == name)
            #expect(try harness.entry("opencode").type == type)
        }
        for request in harness.transport.recordedRequests() { #expect(request.url.host == "opencode.ai") }
        // A model the app cannot speak to is refused with a reason, and nothing changes.
        let draft = ProviderDraft(try harness.entry("opencode"))
        for name in ["gpt-5", "big-pickle", "jev-1.16"] {
            draft.entry.model = name
            draft.submit(.save, model: model) {}
            await settle(model)
            #expect(model.notice?.contains(name) == true)
            #expect(try harness.entry("opencode").model == "qwen3.8-flash")
        }
    }

    // MARK: Go plan

    /// A model still busy drops the next action, and in a full run its work waits seconds for the main actor.
    private func settle(_ model: ShellModel) async { await waitWhile(every: .milliseconds(10)) { model.busy } }

    private func form(_ harness: Harness, key: String = "fake-key-for-tests") async -> SharedKeyDraft {
        let draft = SharedKeyDraft(model: harness.model, service: .openCode, uses: harness.model.configuration.missingUses(of: .openCode))
        await draft.lookForSavedKey(model: harness.model)
        draft.key = key
        return draft
    }

    @Test(arguments: [true, false]) func theFormFindsThePlanAndTheModels(testsFirst: Bool) async throws {
        let harness = try Harness(go: ["jev-1.16", "gemini-decision-2", "glm-5.3", "glm-5.3-flash"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model, draft = await form(harness)
        #expect(draft.plan == .balance && !draft.found)
        if testsFirst {
            draft.test(model: model)
            await settle(model)
            #expect(draft.plan == .go && draft.found)
            #expect(draft.names == [.decision: "jev-1.16", .text: "glm-5.3-flash"])
            #expect(model.notice?.contains("Go") == true)
            #expect(await harness.secrets.allRefs().isEmpty)
        }
        var closed = false
        draft.save(model: model) { closed = true }
        await settle(model)
        #expect(closed)
        #expect(try harness.entry("opencode").baseURL?.absoluteString == "https://opencode.ai/inference/go/openai/v1")
        #expect(try harness.entry("opencode").model == "glm-5.3-flash")
        #expect(try harness.entry("opencode-decision").baseURL?.absoluteString == "https://opencode.ai/inference/go/systemone/v1")
        #expect(await harness.secrets.allRefs() == [SharedKeyService.openCode.secretRef])
        for request in harness.transport.recordedRequests() where request.headers.values.contains(where: { $0.contains("fake-key-for-tests") }) {
            #expect(request.url.host == "opencode.ai")
        }
    }

    @Test func closingTheFormWhileItSavesKeepsTheKey() async throws {
        let harness = try Harness(go: ["jev-1.16", "glm-5.3"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let draft = await form(harness)
        draft.save(model: harness.model) {}
        // What the form does when it leaves the screen.
        draft.key = ""
        await settle(harness.model)
        #expect(try await harness.secrets.secret(for: SharedKeyService.openCode.secretRef)?.reveal() == "fake-key-for-tests")
        #expect(try harness.entry("opencode").openCodePlan == .go)
    }

    @Test func withoutGoTheBalancePays() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        let draft = await form(harness)
        draft.save(model: harness.model) {}
        await settle(harness.model)
        #expect(draft.plan == .balance && draft.found)
        #expect(try harness.entry("opencode").openCodePlan == .balance)
        #expect(try harness.entry("opencode").model == "claude-haiku-5-5")
    }

    @Test func theChoiceOfThePersonStays() async throws {
        let harness = try Harness(go: ["jev-1.16", "glm-5.3"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let draft = await form(harness)
        draft.choose(.balance)
        draft.test(model: harness.model)
        await settle(harness.model)
        #expect(draft.plan == .balance)
        draft.save(model: harness.model) {}
        await settle(harness.model)
        #expect(try harness.entry("opencode").openCodePlan == .balance)
    }

    @Test(arguments: [["jev-1.16"], []]) func anAccountWithNoModelForAUseSaysSo(on: [String]) async throws {
        let harness = try Harness(go: on)
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model, before = model.configuration
        let draft = await form(harness)
        draft.save(model: model) {}
        await settle(model)
        #expect(model.configuration == before && model.notice?.contains("opencode.ai/console") == true)
        #expect(draft.key == "fake-key-for-tests")
        #expect(await harness.secrets.allRefs().isEmpty)
        guard !on.isEmpty else { return }
        draft.chosen = [.decision]
        draft.save(model: model) {}
        await settle(model)
        #expect(try harness.entry("opencode-decision").openCodePlan == .go)
        // Turning the other use on later meets the same account.
        await #expect(throws: UnsuitableModel.self) { try await model.turnOn(.text, of: .openCode) }
    }

    @Test func theEditorKeepsThePlanWhenTheModelChanges() async throws {
        let harness = try Harness(go: ["jev-1.16", "glm-5.3", "qwen3.8-flash"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        (await form(harness)).save(model: model) {}
        await settle(model)
        for (name, address) in [("glm-5.3", "openai/v1"), ("qwen3.8-flash", "anthropic")] {
            let draft = ProviderDraft(try harness.entry("opencode"))
            draft.entry.model = name
            draft.submit(.save, model: model) {}
            await settle(model)
            #expect(try harness.entry("opencode").baseURL?.absoluteString == "https://opencode.ai/inference/go/" + address)
        }
        // On in the balance list, off in this account.
        let draft = ProviderDraft(try harness.entry("opencode"))
        draft.entry.model = "claude-haiku-5-5"
        draft.submit(.save, model: model) {}
        await settle(model)
        #expect(model.notice?.contains("claude-haiku-5-5") == true)
        #expect(try harness.entry("opencode").model == "qwen3.8-flash")
        await model.checkProvider(try harness.entry("opencode"))
        #expect(model.connectionError(for: ProviderID(rawValue: "opencode")) == nil)
    }

    /// Saved before the plan was known: a new key moves both uses, and each keeps a model the account has.
    @Test func aNewKeyInTheEditorMovesWhoeverSharesIt() async throws {
        let harness = try Harness(go: ["jev-1.16", "glm-5.3"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        try await harness.add(.openCode)
        #expect(try harness.entry("opencode").openCodePlan == .balance)
        let draft = ProviderDraft(try harness.entry("opencode-decision"))
        draft.key = "fake-key-of-go"
        draft.submit(.test, model: model) {}
        await settle(model)
        #expect(try harness.entry("opencode-decision").openCodePlan == .go)
        #expect(try harness.entry("opencode").openCodePlan == .go && harness.entry("opencode").model == "glm-5.3")
        #expect(draft.key.isEmpty && draft.entry.openCodePlan == .go)
    }

    // MARK: Another key

    @Test func anotherKeyLeavesTheOldProviderAlone() async throws {
        let harness = try Harness(go: ["jev-1.16", "glm-5.3"])
        defer { harness.clean() }
        try await harness.reachProviders()
        let model = harness.model
        let old = try model.newProvider(.openAI, title: "OpenCode", address: "https://opencode.ai/zen/v1", name: "m")
        try await model.save(old, key: Secret("fake-key-of-zen"))
        let draft = await form(harness, key: "")
        #expect(!draft.needsKey)
        draft.useAnotherKey(true)
        #expect(draft.needsKey && !draft.canSave)
        draft.key = "fake-key-of-go"
        draft.save(model: model) {}
        await settle(model)
        let entries = model.configuration.providers.filter { $0.sharedKeyService == .openCode }
        #expect(entries.count == 2 && Set(entries.map(\.secretRef)).count == 1)
        let ref = try #require(entries.first?.secretRef), oldRef = try #require(old.secretRef)
        #expect(ref != oldRef)
        #expect(try await harness.secrets.secret(for: ref)?.reveal() == "fake-key-of-go")
        #expect(try await harness.secrets.secret(for: oldRef)?.reveal() == "fake-key-of-zen")
        #expect(model.configuration.providers.contains(old))
        #expect(!harness.transport.recordedRequests().contains { $0.headers.values.contains { $0.contains("fake-key-of-zen") } })
    }

    @Test func goingBackToTheSavedKeyForgetsTheTypedOne() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        try await harness.add(.quebraGalho, [.text])
        let draft = SharedKeyDraft(model: harness.model, service: .quebraGalho, uses: [.decision])
        await draft.lookForSavedKey(model: harness.model)
        draft.useAnotherKey(true)
        draft.key = "fake-key-of-work"
        #expect(draft.entry(for: .decision, model: harness.model).secretRef != SharedKeyService.quebraGalho.secretRef)
        draft.useAnotherKey(false)
        #expect(draft.key.isEmpty && draft.secret == nil && draft.canSave)
        #expect(draft.entry(for: .decision, model: harness.model).secretRef == SharedKeyService.quebraGalho.secretRef)
    }

    @Test func withoutTheListTheNameChoosesTheRoute() async throws {
        let harness = try Harness(online: false)
        defer { harness.clean() }
        try await harness.reachProviders()
        try await harness.add(.openCode)
        #expect(try harness.entry("opencode").type == .anthropic)
        var typed = try harness.entry("opencode")
        typed.model = "kimi-k3"
        try await harness.model.save(typed)
        #expect(try harness.entry("opencode").type == .openAICompatible)
    }

    @Test func theDecisionModelChangesWhatIsSentToIt() async throws {
        let harness = try Harness()
        defer { harness.clean() }
        try await harness.reachProviders()
        try await harness.add(.openCode)
        var other = try harness.entry("opencode-decision")
        other.model = "gemini-decision-2"
        try await harness.model.save(other)
        #expect(try !harness.entry("opencode-decision").capabilities.contains(.imageInput))
        other = try harness.entry("opencode-decision")
        other.model = "jev-1.13-free"
        try await harness.model.save(other)
        #expect(try harness.entry("opencode-decision").capabilities.contains(.decisionBox))
    }

    @Test func theHelpNamesTheFourWays() {
        for language in ["pt-BR", "en-US"] {
            for missing in [DecisionKeyHelp.Missing.key, .keyBesideText] {
                let text = DecisionKeyHelp.text(missing, preferredLanguages: [language])
                for name in DecisionKeyHelp.sources.map(\.name) { #expect(text.contains(name)) }
            }
        }
        for source in DecisionKeyHelp.sources { #expect(ProviderKeyPage.url(for: source.entry) != nil) }
    }

    // MARK: Pictures

    /// Draws the screens to `VERSAILLES_SHARED_KEY_SNAPSHOTS`, in the language of the process. Off otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SHARED_KEY_SNAPSHOTS"] != nil))
    func pictures() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SHARED_KEY_SNAPSHOTS"]))
        let language = SpokenMessages.isPortuguese() ? "pt" : "en"
        let harness = try Harness()
        defer { harness.clean() }
        let model = harness.model
        await model.load()
        await model.flow.setLocale(language == "pt" ? .ptBR : .en)
        try await model.next()
        try await model.next()
        try await model.next(skip: true)
        let scene = SetupPresentation()
        func draw(_ name: String, _ content: some View, size: CGSize? = nil) async throws {
            for dark in [false, true] {
                let view = content.environment(\.colorScheme, dark ? .dark : .light)
                    .background(dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                let host = NSHostingView(rootView: view)
                host.frame = CGRect(origin: .zero, size: size ?? host.fittingSize)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(500))
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:]))
                    .write(to: folder.appending(path: "\(name)-\(language)-\(dark ? "dark" : "light").png"))
                window.contentView = nil
            }
        }
        func screen(_ name: String, onboarding: Bool = false, height: CGFloat = 554) async throws {
            try await draw(name, ShellView(model: model, onboarding: onboarding, scene: scene, close: {}),
                           size: CGSize(width: 864, height: height))
        }
        func list(_ name: String, _ entry: ConfiguredProvider) async throws {
            let names = await model.availableModels(entry, key: Secret("fake-key-for-tests"))
            try await draw(name, ModelPicker(catalog: .init(names: names), selected: entry.model) { _ in })
        }
        try await draw("1-menu", NewProviderMenu(model: model, selection: scene.providers) {})
        try await screen("2-aviso-inicial", onboarding: true)
        try await screen("2-aviso-ajustes")
        scene.providers.group = .text
        try await screen("2-aviso-texto")
        scene.providers.group = .decision
        scene.providers.add(.openCode)
        try await screen("3-form-opencode", onboarding: true)
        for (name, go) in [("saldo", nil), ("go", ["jev-1.16", "gemini-decision-2", "glm-5.3", "glm-5.3-flash"])] as [(String, [String]?)] {
            let account = try Harness(go: go)
            defer { account.clean() }
            try await account.reachProviders()
            await account.model.flow.setLocale(language == "pt" ? .ptBR : .en)
            let draft = await form(account)
            draft.test(model: account.model)
            await settle(account.model)
            try await draw("9-form-\(name)", SharedKeyEditor(model: account.model, draft: draft) {}.padding(16), size: CGSize(width: 620, height: 400))
            // Leaving the screen cleared the field.
            draft.key = "fake-key-for-tests"
            draft.save(model: account.model) {}
            await settle(account.model)
            let own = ProviderSelection()
            own.open(try account.entry("opencode"))
            let ownScene = SetupPresentation()
            ownScene.providers = own
            try await draw("9-editor-\(name)", ShellView(model: account.model, onboarding: false, scene: ownScene, close: {}), size: CGSize(width: 864, height: 554))
            guard go == nil else { continue }
            var off = try account.entry("opencode")
            off.enabled = false
            try await account.model.save(off)
            let saved = await form(account, key: "")
            try await draw("9-form-chave-salva", SharedKeyEditor(model: account.model, draft: saved) {}.padding(16), size: CGSize(width: 620, height: 300))
            saved.useAnotherKey(true)
            try await draw("9-form-outra-chave", SharedKeyEditor(model: account.model, draft: saved) {}.padding(16), size: CGSize(width: 620, height: 300))
        }
        scene.providers.add(.quebraGalho)
        try await screen("3-form-quebragalho")
        try await list("4-lista-decisao-opencode", .openCodeDecision())
        try await list("4-lista-decisao-quebragalho", .quebraGalhoDecision())
        try await list("5-lista-texto-opencode", .openCode())
        try await list("5-lista-texto-quebragalho", .quebraGalho())
        scene.providers = ProviderSelection()
        try await harness.add(.quebraGalho, [.text])
        model.notice = nil
        try await screen("6-ja-escreve-com-quebragalho")
        scene.providers.add(.quebraGalho)
        try await screen("6-form-so-decidir")
        scene.providers = ProviderSelection()
        try await harness.add(.quebraGalho, [.decision], key: nil)
        try await harness.add(.openCode)
        model.notice = nil
        try await screen("7-aba-decisao")
        scene.providers.open(try harness.entry("opencode-decision"))
        try await screen("8-editor-opencode")
        scene.providers.open(try harness.entry("quebragalho-decision"))
        try await screen("8-editor-quebragalho")
        scene.providers = ProviderSelection()
        scene.providers.group = .text
        try await screen("7-aba-texto", height: 760)
    }
}
