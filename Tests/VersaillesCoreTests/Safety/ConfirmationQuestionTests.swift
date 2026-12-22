import Foundation
import Testing
@testable import VersaillesCore

/// M10 (field test, 21/12/2026): confirmations said the raw action or a cut window title, never the item or the value.
@Suite("Confirmation question in plain words")
struct ConfirmationQuestionTests {
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 274)
    private static let browser = AppRef(bundleID: "com.example.ardia", name: "Ardia", pid: 900)
    private static let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 77)

    private func context(
        _ app: AppRef,
        element: ScreenElement?,
        url: URL? = nil,
        windowTitle: String? = nil,
        secure: Bool = false
    ) -> SafetyContext {
        SafetyContext(
            target: TargetContext(
                app: app,
                windowTitle: windowTitle,
                url: url,
                element: element,
                isSecureTextField: secure
            ),
            now: Date(timeIntervalSince1970: 1)
        )
    }

    private func element(_ role: ElementRole, label: String?, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e9"), role: role, rawRole: "AX", label: label, app: app)
    }

    private static func portuguese(for action: Action, context: SafetyContext) -> String {
        ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["pt-BR"])
    }

    private var noteRow: ScreenElement { element(.row, label: "Teste Versailles", app: Self.notes) }

    @Test func deleteKeyOnANoteNamesTheNote() throws {
        let question = Self.portuguese(
            for: .press(try KeyCombo(key: "delete")),
            context: context(Self.notes, element: noteRow)
        )
        #expect(question == "Apagar a nota “Teste Versailles”?")
    }

    /// 6.1c: "executar a ação de acessibilidade Name:lixo Target:0x0 Selector:".
    @Test func appOwnTrashActionReadsAsDelete() {
        let question = Self.portuguese(
            for: .performElementAction(noteRow.id, name: "Name:lixo Target:0x0 Selector:(null)"),
            context: context(Self.notes, element: noteRow)
        )
        #expect(question == "Apagar a nota “Teste Versailles”?")
    }

    @Test func anotherAppOwnActionIsNamedWithoutItsPlumbing() {
        let question = Self.portuguese(
            for: .performElementAction(noteRow.id, name: "Name:Fixar Target:0x0 Selector:(null)"),
            context: context(Self.notes, element: noteRow)
        )
        #expect(question == "Usar “Fixar” na nota “Teste Versailles”?")
    }

    /// 7.2: "definir o valor de um campo em Ardia (Maria: página de teste de…".
    @Test func valueSaysWhatWhereAndInWhichApp() throws {
        let field = element(.textField, label: "Nome", app: Self.browser)
        let question = Self.portuguese(
            for: .setValue(field.id, value: "Maria"),
            context: context(
                Self.browser,
                element: field,
                url: URL(string: "https://exemplo.test/form"),
                windowTitle: "Maria: página de teste de formulário com um título comprido"
            )
        )
        #expect(question == "Escrever “Maria” no campo “Nome” em Ardia (exemplo.test)?")
    }

    @Test func onlyALongValueIsCut() {
        let field = element(.textArea, label: "Mensagem", app: Self.browser)
        let long = String(repeating: "palavra ", count: 30)
        let question = Self.portuguese(for: .setValue(field.id, value: long), context: context(Self.browser, element: field))
        #expect(question.hasPrefix("Escrever “palavra palavra"))
        #expect(question.contains("…” no campo “Mensagem” em Ardia?"))
        #expect(question.count < 100)
    }

    @Test func passwordValueIsNeverShown() {
        let field = element(.textField, label: "Senha", app: Self.browser)
        let question = Self.portuguese(
            for: .typeText(text: "hunter2", into: .element(field.id)),
            context: context(Self.browser, element: field, secure: true)
        )
        #expect(!question.contains("hunter2"))
        #expect(question == "Escrever um texto no campo “Senha” em Ardia?")
    }

    @Test func aSecretInTheValueIsRedacted() {
        let field = element(.textField, label: "Token", app: Self.browser)
        let secret = "sk-ant-api03-" + String(repeating: "a", count: 24)
        let question = Self.portuguese(for: .setValue(field.id, value: secret), context: context(Self.browser, element: field))
        #expect(!question.contains(secret))
    }

    /// 4.1: "pressionar return em Calculadora (Calculadora) – Editar campo".
    @Test func keyOnAFieldNamesTheField() throws {
        let field = element(.textField, label: "Editar campo", app: Self.calculator)
        let question = Self.portuguese(
            for: .press(try KeyCombo(key: "return")),
            context: context(Self.calculator, element: field, windowTitle: "Calculadora")
        )
        #expect(question == "Apertar Return no campo “Editar campo” em Calculadora?")
    }

    @Test func keyWithoutAKnownFieldSaysSo() throws {
        let question = Self.portuguese(for: .press(try KeyCombo(key: "a")), context: context(Self.calculator, element: nil))
        #expect(question == "Apertar A num campo de destino desconhecido em Calculadora?")
    }

    @Test func clickNamesTheButton() {
        let button = element(.button, label: "Enviar", app: Self.browser)
        let question = Self.portuguese(
            for: .click(target: .element(button.id), button: .left, count: 1),
            context: context(Self.browser, element: button)
        )
        #expect(question == "Clicar no botão “Enviar” em Ardia?")
    }

    @Test func theSameQuestionsInEnglish() throws {
        func english(_ action: Action, _ context: SafetyContext) -> String {
            ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["en-US"])
        }
        #expect(english(.press(try KeyCombo(key: "delete")), context(Self.notes, element: noteRow)) == "Delete the note “Teste Versailles”?")
        let button = element(.button, label: "Send", app: Self.browser)
        #expect(english(.click(target: .element(button.id), button: .left, count: 1), context(Self.browser, element: button))
            == "Click the “Send” button in Ardia?")
        let field = element(.textField, label: "Name", app: Self.browser)
        #expect(english(.setValue(field.id, value: "Ana"), context(Self.browser, element: field))
            == "Type “Ana” in the “Name” field in Ardia?")
        #expect(english(.press(try KeyCombo(key: "a")), context(Self.calculator, element: nil))
            == "Press A in an unknown target field in Calculadora?")
        #expect(english(.openApplication(name: "Ardia"), context(Self.browser, element: nil)) == "Open the app Ardia?")
    }

    /// A model's Delete on a note the person did not ask to delete: asked, in plain words, at medium risk.
    @Test func gateAsksThePlainQuestionWhenItConfirms() throws {
        let evaluation = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete")), origin: .planner),
            context: context(Self.notes, element: noteRow),
            taint: .clean,
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers],
            requestText: "organiza as minhas notas"
        )
        #expect(evaluation.verdict == .confirm)
        #expect(evaluation.risk == .medium)
        #expect(evaluation.summary == localizedText("Apagar a nota “Teste Versailles”?", "Delete the note “Teste Versailles”?"))
    }

    /// "apaga a nota Teste Versailles": a recoverable deletion the person asked for goes without a question
    /// (product decision of 20/12/2026); the deleting-key guard decides where the key may land.
    @Test func deletionThePersonAskedForIsNotAskedAgain() throws {
        let evaluation = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete")), origin: .planner),
            context: context(Self.notes, element: noteRow),
            taint: .clean,
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers],
            requestText: "apaga a nota Teste Versailles"
        )
        #expect(evaluation.verdict == .allow)
        #expect(evaluation.risk == .medium)
    }

    /// In a text field Delete removes a letter: low risk, as before.
    @Test func deleteInATextFieldStaysLow() throws {
        let field = element(.textArea, label: "Editor", app: Self.notes)
        let evaluation = SafetyGate().evaluate(
            step: ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete")), origin: .planner),
            context: context(Self.notes, element: field),
            taint: .clean
        )
        #expect(evaluation.risk == .low)
    }
}
