import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The model behind the confirmation tab of Ajustes, its store, its texts, and the gate
/// reading it at every evaluation.
@Suite("ConfirmationPreferences", .serialized)
struct ConfirmationPreferencesTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let suite = "versailles.tests.confirmation.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    // MARK: Model and store

    @Test func defaultAsksOnlyBeforePermanentDeletionAndPasswordsOrInstallers() {
        #expect(ConfirmationPreferences.default.asksBefore == [.deletePermanently, .passwordManagersAndInstallers])
    }

    @Test func missingOrUnreadableValueReadsAsTheDefault() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: defaults)
        #expect(store.load() == .default)
        defaults.set("not json", forKey: UserDefaultsConfirmationPreferencesStore.key)
        #expect(store.load() == .default)
        defaults.set(42, forKey: UserDefaultsConfirmationPreferencesStore.key)
        #expect(store.load() == .default)
        defaults.set(#"{"other":[]}"#, forKey: UserDefaultsConfirmationPreferencesStore.key)
        #expect(store.load() == .default)
    }

    @Test func savedPreferencesRoundTripAsJSONUnderTheAgreedKey() throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: defaults)
        let chosen = ConfirmationPreferences(asksBefore: [.sendOrPublish, .terminalAndSystemSettings])
        store.save(chosen)
        #expect(UserDefaultsConfirmationPreferencesStore.key == "confirmationPreferences")
        let raw = try #require(defaults.string(forKey: "confirmationPreferences"))
        #expect(raw == #"{"asksBefore":["sendOrPublish","terminalAndSystemSettings"]}"#)
        #expect(store.load() == chosen)
        // Nothing asked is a valid choice, not "unreadable".
        store.save(ConfirmationPreferences(asksBefore: []))
        #expect(store.load().asksBefore.isEmpty)
    }

    @Test func aCategoryWrittenByANewerVersionIsSkippedNotFatal() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(#"{"asksBefore":["payOrBuy","somethingNew"]}"#, forKey: UserDefaultsConfirmationPreferencesStore.key)
        #expect(UserDefaultsConfirmationPreferencesStore(defaults: defaults).load().asksBefore == [.payOrBuy])
    }

    @Test func whatWasSavedBeforeTheChoiceAboutTheShortcutReadsAsOn() throws {
        func decode(_ json: String) throws -> ConfirmationPreferences { try JSONDecoder().decode(ConfirmationPreferences.self, from: Data(json.utf8)) }
        #expect(ConfirmationPreferences.default.asksWithoutShortcut)
        #expect(try decode(#"{"asksBefore":["payOrBuy"]}"#).asksWithoutShortcut)
        // Only a plain "false" turns it off, and a value nobody understands does not lose the rest.
        for value in ["null", "0", #""false""#, "[]"] {
            let read = try decode(#"{"asksBefore":["payOrBuy"],"asksWithoutShortcut":\#(value)}"#)
            #expect(read.asksWithoutShortcut && read.asksBefore == [.payOrBuy], "\(value)")
        }
        #expect(try !decode(#"{"asksBefore":["payOrBuy"],"asksWithoutShortcut":false}"#).asksWithoutShortcut)
    }

    @Test func theChoiceAboutTheShortcutIsSavedAlone() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: defaults)
        var chosen = ConfirmationPreferences.default
        chosen.asksWithoutShortcut = false
        store.save(chosen)
        #expect(store.load() == chosen && chosen != .default)
        #expect(store.load().asksBefore == ConfirmationPreferences.default.asksBefore)
        store.save(.default)
        #expect(store.load() == .default)
    }

    @Test func whoAsksBeforeEverySendAsksWithoutTheShortcutToo() {
        for chosen in [true, false] {
            #expect(ConfirmationPreferences(asksBefore: [.sendOrPublish], asksWithoutShortcut: chosen).asksWhenSaidWithoutShortcut)
            #expect(ConfirmationPreferences(asksBefore: [.payOrBuy], asksWithoutShortcut: chosen).asksWhenSaidWithoutShortcut == chosen)
        }
    }

    // MARK: Texts

    @Test func theLineAboutTheShortcutIsNamedAfterTheOneAboveIt() {
        typealias Strings = ConfirmationPreferencesStrings
        for locale in OnboardingLocale.allCases {
            #expect(Strings.withoutShortcutTitle(locale: locale).hasPrefix(Strings.title(.sendOrPublish, locale: locale) + ", "))
        }
        #expect(Strings.withoutShortcutTitle(locale: .ptBR) == "Enviar ou publicar, quando eu falar sem o atalho")
        #expect(Strings.withoutShortcutTitle(locale: .en) == "Send or publish, when I speak without the shortcut")
        #expect(Strings.withoutShortcutDetails(isCovered: false, locale: .ptBR)
            == "Desligado, qualquer pessoa perto do \(SystemNames.computer) pode publicar ou enviar por você.")
        #expect(Strings.withoutShortcutDetails(isCovered: false, locale: .en) == "When this is off, anyone near the \(SystemNames.computer) can post or send for you.")
        #expect(Strings.withoutShortcutDetails(isCovered: true, locale: .ptBR) == "Já incluído em “Enviar ou publicar”.")
        #expect(Strings.withoutShortcutDetails(isCovered: true, locale: .en) == "Already covered by the line above.")
    }

    @Test func everyCategoryHasATitleAndAnExampleInBothLanguages() {
        for locale in OnboardingLocale.allCases {
            #expect(!ConfirmationPreferencesStrings.sectionTitle(locale: locale).isEmpty)
            #expect(!ConfirmationPreferencesStrings.sectionFooter(locale: locale).isEmpty)
            var titles = Set<String>()
            for category in ConfirmationCategory.allCases {
                let title = ConfirmationPreferencesStrings.title(category, locale: locale)
                #expect(!title.isEmpty && title.count <= 40, "\(category) \(locale)")
                #expect(!ConfirmationPreferencesStrings.example(category, locale: locale).isEmpty)
                titles.insert(title)
            }
            #expect(titles.count == ConfirmationCategory.allCases.count)
        }
    }

    // MARK: The gate reads the store at every evaluation

    @Test func aChangeAppliesToTheNextStepWithoutRestarting() async {
        let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 501)
        let send = ScreenElement(id: ElementID(rawValue: "eSend"), role: .button, rawRole: "AXButton", title: "Enviar",
                                 frame: Rect(x: 0, y: 0, width: 80, height: 30), isEnabled: true, actions: ["AXPress"],
                                 app: mail)
        let store = InMemoryConfirmationPreferencesStore()
        let gate = SafetyStepGate(preferencesStore: store)
        let step = ActionStep(id: UUID(), action: .click(target: .element(send.id), button: .left, count: 1),
                              origin: .planner)
        let context = StepGateContext(
            snapshot: AccessibilitySnapshot(app: mail, windowTitle: "Nova mensagem", elements: [send], capturedAt: Date()),
            focusedApp: mail, screenTextInPrompt: true, sensitiveFlows: [.messaging],
            userRequestText: "responde pra Ana que eu topo"
        )
        guard case .allow = await gate.evaluate(step: step, context: context) else {
            Issue.record("the default does not ask before a send the person asked for")
            return
        }
        store.save(ConfirmationPreferences(asksBefore: [.sendOrPublish]))
        guard case .confirm = await gate.evaluate(step: step, context: context) else {
            Issue.record("after turning sendOrPublish on, the next step asks")
            return
        }
        // The same send, the person did not ask for it: asks whatever the preference.
        store.save(ConfirmationPreferences(asksBefore: []))
        var fromScreen = context
        fromScreen.userRequestText = "resume esse e-mail"
        guard case .confirm = await gate.evaluate(step: step, context: fromScreen) else {
            Issue.record("a send the person did not ask for still asks")
            return
        }
    }

    @Test func theWebPageSignalReachesTheGateAndMakesPersonalDataAsk() async {
        struct WebEnrichment: StepGateContextEnrichmentProvider {
            func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
                StepGateContextEnrichment(isWebPage: true)   // address unreadable: url stays nil
            }
        }
        let gate = FakeStepGate()
        let step = LoopTestFixtures.step(.press(try! KeyCombo(key: "w", modifiers: [.command])), risk: .medium)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter { _, _ in .local(steps: [step]) }, gate: gate, executor: FakeStepExecutor(),
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(),
                eventBus: EventBus(), gateContextEnrichmentProvider: WebEnrichment()
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50))
        )
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("fecha essa aba"))
        _ = await waitUntil(timeout: .seconds(5).ceilingOnCI) { await !gate.evaluatedContexts.isEmpty }
        let context = await gate.evaluatedContexts.first
        #expect(context?.isWebPage == true)
        #expect(context?.url == nil)
        await coordinator.stop()

        // The official gate, same signal, an app outside its own browser list: typed personal data asks.
        let shell = AppRef(bundleID: "com.example.webshell", name: "WebShell", pid: 502)
        let field = ScreenElement(id: ElementID(rawValue: "eF"), role: .textField, rawRole: "AXTextField", label: "Campo",
                                  frame: Rect(x: 0, y: 0, width: 200, height: 30), isEnabled: true, isFocused: true,
                                  app: shell)
        let typing = ActionStep(id: UUID(), action: .typeText(text: "maria.silva@example.com", into: nil), origin: .planner)
        let official = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        func gateContext(web: Bool) -> StepGateContext {
            StepGateContext(
                snapshot: AccessibilitySnapshot(app: shell, windowTitle: "Página", elements: [field], capturedAt: Date(),
                                                focusedElement: field.id),
                focusedApp: shell, screenTextInPrompt: true, userRequestText: "pesquisa receitas", isWebPage: web)
        }
        guard case .confirm = await official.evaluate(step: typing, context: gateContext(web: true)) else {
            Issue.record("personal data typed on a web page must ask")
            return
        }
        guard case .allow = await official.evaluate(step: typing, context: gateContext(web: false)) else {
            Issue.record("outside a web page the same field is not connected")
            return
        }
    }

    @Test func theCoordinatorHandsThePersonsWordsToTheGate() async {
        let gate = FakeStepGate()
        let step = LoopTestFixtures.step(.press(try! KeyCombo(key: "w", modifiers: [.command])), risk: .medium)
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let harness = LoopTestHarness(router: router, gate: gate)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("fecha essa aba"))
        _ = await waitUntil(timeout: .seconds(5).ceilingOnCI) { await !gate.evaluatedContexts.isEmpty }
        #expect(await gate.evaluatedContexts.first?.userRequestText == "fecha essa aba")
        await harness.coordinator.stop()
    }
}

/// A stored list whose names are all unknown is not "ask about nothing".
@Suite("ConfirmationPreferences unknown names")
struct ConfirmationPreferencesUnknownNamesTests {
    @Test func onlyUnknownNamesReadAsTheDefault() throws {
        let decode = { (json: String) in
            try JSONDecoder().decode(ConfirmationPreferences.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"asksBefore":["permanentDelete"]}"#) == .default)
        #expect(try decode(#"{"asksBefore":["permanentDelete","sendOrPublish"]}"#).asksBefore == [.sendOrPublish])
        #expect(try decode(#"{"asksBefore":[]}"#).asksBefore.isEmpty)
    }
}

/// Rodada 4: a "sim" or "não" to a confirmation is not a new request; the turn's next steps keep the
/// person's original words.
@Suite("Request text across a voice confirmation")
struct RequestTextAcrossConfirmationTests {
    private func run(reply: String) async -> [String?] {
        let first = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1),
                                          risk: .medium)
        let second = LoopTestFixtures.step(.press(try! KeyCombo(key: "w", modifiers: [.command])), risk: .medium)
        let gate = FakeStepGate { step, _ in
            guard step.id == first.id else { return .allow }
            return .confirm(
                request: ConfirmationRequest(id: UUID(), summary: "Confirmar?", risk: .medium, step: step,
                                             expiresAt: Date().addingTimeInterval(600)),
                voiceConfirmationAllowed: true)
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [first, second]) }
        let harness = LoopTestHarness(router: router, gate: gate, overlay: LoopFakeOverlay(confirmationBehavior: .hang))
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("responde a Ana e fecha a aba")) }
        _ = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        var answer = LoopTestFixtures.transcript(reply)
        answer.origin = .shortcut
        await harness.coordinator.handleTranscript(answer)
        await turn.value
        if reply == "sim" { _ = await waitUntil(timeout: .seconds(5).ceilingOnCI) { await gate.evaluatedContexts.count >= 2 } }
        let texts = await gate.evaluatedContexts.map(\.userRequestText)
        await harness.coordinator.stop()
        return texts
    }

    @Test func afterSimTheNextStepKeepsTheOriginalRequest() async {
        let texts = await run(reply: "sim")
        #expect(texts.count == 2)
        #expect(texts.allSatisfy { $0 == "responde a Ana e fecha a aba" }, "\(texts)")
    }

    @Test func afterNaoNoStepIsJudgedWithTheReply() async {
        // A declined step drops the steps that depend on it (política §6.2), so here nothing else reaches the
        // gate; what does is still judged with the person's words, never with "não".
        let texts = await run(reply: "não")
        #expect(!texts.isEmpty)
        #expect(texts.allSatisfy { $0 == "responde a Ana e fecha a aba" }, "\(texts)")
    }
}
