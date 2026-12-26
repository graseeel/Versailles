import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

@Suite("JevOnly: switch and clauses")
struct JevOnlyBasicsTests {
    @Test func theSwitchIsOffByDefaultAndOnlyOnForExplicitValues() {
        #expect(!JevOnlySettings.isEnabled(environment: [:], defaults: nil))
        #expect(!JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": "0"], defaults: nil))
        #expect(!JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": ""], defaults: nil))
        #expect(!JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": "maybe"], defaults: nil))
        #expect(JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": "1"], defaults: nil))
        #expect(JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": " TRUE "], defaults: nil))
    }

    @Test func theAppPreferenceTurnsItOnForAnAppOpenedFromTheDock() throws {
        let suite = "dev.versailles.tests.jevonly.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!JevOnlySettings.isEnabled(environment: [:], defaults: defaults))
        defaults.set(true, forKey: "VERSAILLES_JEV_ONLY")
        #expect(JevOnlySettings.isEnabled(environment: [:], defaults: defaults))
        // The environment variable wins when both are present.
        #expect(!JevOnlySettings.isEnabled(environment: ["VERSAILLES_JEV_ONLY": "0"], defaults: defaults))
        defaults.set("yes", forKey: "VERSAILLES_JEV_ONLY")
        #expect(JevOnlySettings.isEnabled(environment: [:], defaults: defaults))
        defaults.set(false, forKey: "VERSAILLES_JEV_ONLY")
        #expect(!JevOnlySettings.isEnabled(environment: [:], defaults: defaults))
    }

    @Test func aJoinerSplitsOnlyBeforeAStepVerb() {
        #expect(JevOnlyClauses.split("pesquisa no YouTube lo-fi e clica no primeiro vídeo")
            == ["pesquisa no YouTube lo-fi", "clica no primeiro vídeo"])
        // "e" inside a query is not a boundary.
        #expect(JevOnlyClauses.split("pesquisa rock e roll") == ["pesquisa rock e roll"])
        #expect(JevOnlyClauses.split("pesquisa receita de bolo, chocolate") == ["pesquisa receita de bolo, chocolate"])
    }

    @Test func commasAndWordsSplitStepsAndKeepTheOriginalSpelling() {
        #expect(JevOnlyClauses.split("Abre o Notas, cria uma nova nota e digita Olá, Mundão")
            == ["Abre o Notas", "cria uma nova nota", "digita Olá, Mundão"])
        #expect(JevOnlyClauses.split("open the page and then click Save")
            == ["open the page", "click Save"])
        #expect(JevOnlyClauses.split("   ") == [])
    }

    @Test func onlyAmbiguousWritingVerbsAskTheComposeQuestion() {
        #expect(JevOnlyClauses.mayComposeText("escreve uma lista de compras"))
        #expect(JevOnlyClauses.mayComposeText("Resuma este e-mail"))
        #expect(!JevOnlyClauses.mayComposeText("clica no primeiro vídeo"))
        #expect(!JevOnlyClauses.mayComposeText("digita olá"))
    }
}

@Suite("JevOnly: options built from the screen")
struct JevOnlyOptionTests {
    private let builder = JevOnlyOptionBuilder()

    @Test func optionsComeBackInReadingOrderWithRolesAndLabels() {
        let options = builder.build(
            clause: "clica no primeiro vídeo", snapshot: JevOnlyFixtures.resultsPage(),
            metadata: nil, typedText: nil, fieldsOnly: false
        )
        let labels = options.map(\.label)
        let first = labels.firstIndex { $0.contains("lofi hip hop radio") }
        let second = labels.firstIndex { $0.contains("Lofi Girl") }
        #expect(first != nil && second != nil && first! < second!)
        #expect(options.allSatisfy { $0.key.hasPrefix("id_") })
        #expect(Set(options.map(\.key)).count == options.count)
        #expect(labels.contains { $0.hasPrefix("link \"lofi hip hop radio") })
    }

    @Test func neverMoreThanTheCapAndTheKeptOnesAreTheBest() {
        var elements: [ScreenElement] = []
        for index in 0..<120 {
            elements.append(JevOnlyFixtures.element("e\(index)", .button, "Item \(index)", y: Double(index)))
        }
        elements.append(JevOnlyFixtures.element("e500", .button, "Enviar mensagem", y: 999))
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: elements, capturedAt: Date())
        let options = builder.build(clause: "clica em enviar mensagem", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        #expect(options.count == 40)
        #expect(options.contains { $0.label.contains("Enviar mensagem") })
    }

    @Test func disabledAndUnlabeledElementsAreNotOffered() {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .button, "Salvar", enabled: false),
            JevOnlyFixtures.element("e2", .button, nil),
            JevOnlyFixtures.element("e3", .button, "Cancelar"),
            JevOnlyFixtures.element("e4", .staticText, "Texto solto", actions: []),
        ], capturedAt: Date())
        let options = builder.build(clause: "clica", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        #expect(options.map(\.label) == ["button \"Cancelar\""])
    }

    @Test func secureFieldsAreNeverATypingTargetAndNeverShowTheirValueOrPlaceholder() throws {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .textField, "Senha", rawRole: "AXSecureTextField", placeholder: "segredo-no-placeholder", value: "hunter2"),
        ], capturedAt: Date())
        let typing = builder.build(clause: "digita", snapshot: snapshot, metadata: nil, typedText: "oi", fieldsOnly: true)
        #expect(typing.isEmpty, "dictated text is never typed into a secure field by this path")
        let clicking = builder.build(clause: "clica no campo de senha", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        let shown = clicking.map(\.label).joined()
        #expect(!shown.contains("hunter2") && !shown.contains("segredo-no-placeholder"))
    }

    @Test func aLoginFormShowsLabelsOnlyForItsHiddenValueFields() throws {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .textField, "Senha", rawRole: "AXSecureTextField", value: "hunter2"),
            JevOnlyFixtures.element("e2", .textField, "Usuário", placeholder: "seu-usuario-aqui", value: "marina"),
        ], capturedAt: Date())
        let options = builder.build(clause: "clica", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        let shown = options.map(\.label).joined(separator: "|")
        #expect(shown.contains("Usuário"))
        #expect(!shown.contains("hunter2") && !shown.contains("marina") && !shown.contains("seu-usuario-aqui"))
    }

    @Test func theObserversHiddenValueIDsAreUsedAsTheyComeAndTheirPlaceholderNeverLeaves() throws {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .textField, "Código de acesso", placeholder: "123456 expira em 5 min"),
            JevOnlyFixtures.element("e2", .textField, "Nome", placeholder: "nome-do-cliente"),
        ], capturedAt: Date())
        let metadata = ObservationMetadata(hiddenValueElementIDs: [ElementID(rawValue: "e1")])
        let options = builder.build(clause: "clica", snapshot: snapshot, metadata: metadata, typedText: nil, fieldsOnly: false)
        let shown = options.map(\.label).joined(separator: "|")
        #expect(shown.contains("Código de acesso"))
        #expect(!shown.contains("123456"))
        #expect(shown.contains("Nome"))
    }

    @Test func metadataSecureIDsAreNeverATypingTarget() throws {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .textField, "Código"),
            JevOnlyFixtures.element("e2", .textField, "Nome"),
        ], capturedAt: Date())
        let metadata = ObservationMetadata(secureElementIDs: [ElementID(rawValue: "e1")])
        let options = builder.build(clause: "digita", snapshot: snapshot, metadata: metadata, typedText: "x", fieldsOnly: true)
        #expect(options.map(\.label).allSatisfy { !$0.contains("Código") })
        #expect(options.contains { $0.label.contains("Nome") })
    }

    @Test func typedTextBecomesATypeActionIntoTheField() {
        let options = builder.build(
            clause: "pesquisa lo-fi", snapshot: JevOnlyFixtures.resultsPage(),
            metadata: nil, typedText: "lo-fi", fieldsOnly: true
        )
        #expect(options.count == 2)
        for option in options {
            guard case let .typeText(text, target?) = option.action, case .element = target else {
                Issue.record("expected a type action into an element, got \(option.action)")
                return
            }
            #expect(text == "lo-fi")
            #expect(option.label.hasPrefix("type \"lo-fi\" into textField"))
        }
    }

    @Test func paymentDataInALabelIsRedactedBeforeItGoesToTheJev() throws {
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .link, "Fatura paga com o cartão 4111 1111 1111 1111 ontem"),
        ], capturedAt: Date())
        let options = builder.build(clause: "abre a mensagem", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        let label = try #require(options.first).label
        #expect(options.count == 1)
        #expect(!label.contains("4111 1111 1111 1111"))
    }

    @Test func aCardNumberThatStraddlesTheShownLengthIsRedactedWholeNotCutInHalf() throws {
        // The number starts at character 70 of a label shown with 80: cutting first would leave "4111 1111".
        let label = String(repeating: "x", count: 70) + " 4111 1111 1111 1111 e mais texto depois"
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .link, label),
        ], capturedAt: Date())
        let shown = try #require(builder.build(clause: "abre", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false).first).label
        #expect(!shown.contains("4111"))
        #expect(!shown.contains("1111"))
    }

    @Test func longLabelsAreShortenedAndQuotesEscaped() throws {
        let long = "\"início\"\nparte\\texto " + String(repeating: "palavra ", count: 40)
        let snapshot = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [
            JevOnlyFixtures.element("e1", .link, long),
        ], capturedAt: Date())
        let label = try #require(builder.build(clause: "abre", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false).first).label
        #expect(label.count <= 100)
        #expect(label.contains(#"\"início\" parte\\texto"#))
        #expect(!label.contains("\n"))
    }
}
