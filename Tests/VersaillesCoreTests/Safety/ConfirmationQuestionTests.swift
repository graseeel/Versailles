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
        secure: Bool = false,
        selected: (count: Int, first: String?)? = nil
    ) -> SafetyContext {
        var context = SafetyContext(
            target: TargetContext(
                app: app,
                windowTitle: windowTitle,
                url: url,
                element: element,
                isSecureTextField: secure
            ),
            now: Date(timeIntervalSince1970: 1)
        )
        context.target.surroundings.selectedItems = selected.map { .init(count: $0.count, firstName: $0.first) }
        return context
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
            context: context(Self.notes, element: noteRow, selected: (1, "Teste Versailles"))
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

    /// A text gives way to another. The pill shows what goes and what comes; what goes was read in the field, so no voice reads it aloud.
    @Test func aTextInThePlaceOfAnotherNamesBoth() {
        let body = element(.textArea, label: "Corpo", app: Self.notes), place = context(Self.notes, element: body)
        func asked(_ placement: TextPlacement, _ new: String, _ language: String, _ place: SafetyContext) -> (said: String, shown: String?) {
            var step = ActionStep(id: UUID(), action: .typeText(text: new, into: .focused), origin: .planner)
            step.textPlacement = placement
            return (ConfirmationQuestion.text(for: step.typed, replacing: step.replacement, context: place, preferredLanguages: [language]),
                    ConfirmationQuestion.shown(for: step.typed, replacing: step.replacement, context: place, preferredLanguages: [language]))
        }
        let poem = "O mar acorda cedo\ne chama a lua", other = "A chuva desce"
        let portuguese = asked(.replacing(poem), other, "pt-BR", place), english = asked(.replacing(poem), other, "en-US", place)
        #expect(portuguese.shown == "Trocar “O mar acorda cedo e chama a lua” por “A chuva desce” no campo “Corpo” em Notas?")
        #expect(english.shown == "Replace “O mar acorda cedo e chama a lua” with “A chuva desce” in the “Corpo” field in Notas?")
        #expect(portuguese.said == "Trocar o texto por “A chuva desce” no campo “Corpo” em Notas?")
        #expect(english.said == "Replace the text with “A chuva desce” in the “Corpo” field in Notas?")
        // Of the person's own text only what changes, and one question alone when it is also what they have selected.
        let mine = "Ontem eu comprei pão na padaria", changed = "Ontem eu comprei leite na padaria"
        var selected = place
        selected.target.surroundings.selectedText = .something(mine)
        for place in [place, selected] {
            let theirs = asked(.instead(of: mine), changed, "pt-BR", place)
            #expect(theirs.shown == "Trocar “pão” por “leite” no campo “Corpo” em Notas?" && theirs.said == "Trocar o texto por “leite” no campo “Corpo” em Notas?")
        }
        let long = String(repeating: "palavra ", count: 60)
        for language in ["pt-BR", "en-US"] {
            let asked = asked(.replacing(long), long + "fim", language, place)
            #expect(asked.said.count < 130 && (asked.shown?.count ?? 0) > 400 && (asked.shown?.count ?? 0) < 500, "both are cut")
        }
        // Return sends in a chat, and the question goes on saying that it will be pressed.
        let chat = SafetyContext(target: TargetContext(app: Self.browser, element: body, sensitiveFlows: [.messaging]), now: Date(timeIntervalSince1970: 1))
        #expect(asked(.replacing(other), poem, "pt-BR", chat).said.contains("e apertar Return") && asked(.replacing(other), poem, "en-US", chat).said.contains("and press Return"))
        #expect(!asked(.replacing(other), poem, "pt-BR", place).said.contains("Return") && !asked(.replacing(other), poem, "en-US", place).said.contains("Return"))
        // With nothing to take away it is the question of any text.
        #expect(asked(.replacing(poem + "\n"), poem, "pt-BR", place).said.hasPrefix("Escrever “O mar acorda cedo") && asked(.replacing(""), other, "en-US", place).said.hasPrefix("Type “A chuva desce”"))
        #expect(asked(.instead(of: other), other + " devagar", "pt-BR", place).said.hasPrefix("Escrever “devagar”"), "only what is typed")
        // Of what the person wrote no Return is pressed, so none is named, and the text is shown on one line.
        let list = asked(.instead(of: "pão, leite\ncafé"), "pão\nleite\ncafé", "pt-BR", chat)
        #expect(!list.said.contains("Return") && list.shown?.contains("\n") == false && list.shown?.contains("café") == false)
        let secret = asked(.replacing("hunter2"), "abacaxi", "pt-BR", context(Self.browser, element: element(.textField, label: "Senha", app: Self.browser), secure: true))
        #expect(secret.shown == nil && !secret.said.contains("hunter2") && !secret.said.contains("abacaxi"))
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

    /// "Apertar ⌘Q em “Editar campo” em Calculadora?" said the key, and a field that has nothing to do with it.
    @Test func aKeyEverybodyKnowsSaysWhatItDoes() throws {
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1)
        let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 2)
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 3)
        let subject = element(.textField, label: "Assunto", app: mail)
        let edit = element(.other, label: "Editar campo", app: Self.calculator)
        let file = element(.row, label: "foto.png", app: finder), list = element(.list, label: "visualização em lista", app: finder)
        let rows: [(String, SafetyContext, String, String)] = [
            ("q", context(Self.calculator, element: edit), "Encerrar o app Calculadora?", "Quit the app Calculadora?"),
            ("q", context(Self.calculator, element: nil), "Encerrar o app Calculadora?", "Quit the app Calculadora?"),
            ("q", context(safari, element: nil, url: URL(string: "https://exemplo.test")), "Encerrar o app Safari?", "Quit the app Safari?"),
            ("w", context(safari, element: edit), "Fechar a aba em Safari?", "Close the tab in Safari?"),
            ("w", context(Self.notes, element: noteRow), "Fechar a janela em Notas?", "Close the window in Notas?"),
            ("delete", context(finder, element: file, selected: (1, "foto.png")), "Mover “foto.png” para o Lixo?", "Move “foto.png” to the Trash?"),
            ("delete", context(finder, element: list), "Mover os itens selecionados para o Lixo?", "Move the selected items to the Trash?"),
            ("delete", context(finder, element: nil), "Mover os itens selecionados para o Lixo?", "Move the selected items to the Trash?"),
            ("v", context(mail, element: subject), "Colar no campo “Assunto” em Mail?", "Paste in the “Assunto” field in Mail?"),
            ("c", context(mail, element: subject), "Copiar do campo “Assunto” em Mail?", "Copy from the “Assunto” field in Mail?"),
            ("x", context(mail, element: subject), "Recortar do campo “Assunto” em Mail?", "Cut from the “Assunto” field in Mail?"),
            ("c", context(Self.notes, element: noteRow), "Copiar da nota “Teste Versailles”?", "Copy from the note “Teste Versailles”?"),
            ("v", context(mail, element: nil), "Colar num campo de destino desconhecido em Mail?", "Paste in an unknown target field in Mail?"),
            ("x", context(mail, element: nil), "Recortar de um campo desconhecido em Mail?", "Cut from an unknown field in Mail?"),
        ]
        for (key, context, portuguese, english) in rows {
            let action = Action.press(try KeyCombo(key: key, modifiers: [.command]))
            #expect(Self.portuguese(for: action, context: context) == portuguese)
            #expect(ConfirmationQuestion.text(for: action, context: context, preferredLanguages: ["en-US"]) == english)
        }
    }

    @Test func aKnownKeyWithoutTheNameOfTheApp() throws {
        let nameless = AppRef(bundleID: "com.example.x", name: "", pid: 5)
        let unnamed = SafetyContext(target: TargetContext(app: nameless, element: element(.group, label: nil, app: nameless)), now: .now)
        for (key, portuguese, english) in [
            ("q", "Encerrar o app da frente?", "Quit the app in front?"), ("w", "Fechar a janela da frente?", "Close the window in front?"),
            ("v", "Colar no app da frente?", "Paste in the app in front?"), ("c", "Copiar no app da frente?", "Copy in the app in front?"),
        ] {
            let action = Action.press(try KeyCombo(key: key, modifiers: [.command]))
            #expect(Self.portuguese(for: action, context: unnamed) == portuguese)
            #expect(ConfirmationQuestion.text(for: action, context: unnamed, preferredLanguages: ["en-US"]) == english)
        }
    }

    /// Only what is known: another modifier, a name being edited or the Trash itself keep the old words.
    @Test func otherKeysStayAsTheyWere() throws {
        let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1)
        let file = element(.row, label: "foto.png", app: finder), name = element(.textField, label: "nome", app: finder)
        func press(_ key: String, _ modifiers: Set<Modifier>, _ context: SafetyContext) throws -> String {
            Self.portuguese(for: .press(try KeyCombo(key: key, modifiers: modifiers)), context: context)
        }
        let one = (count: 1, first: String?.some("foto.png"))
        #expect(try press("delete", [.command], context(finder, element: file, windowTitle: "Lixo", selected: one)) == "Apagar o item “foto.png” em Finder?")
        #expect(try press("delete", [.command], context(finder, element: file, windowTitle: "Apagar permanentemente", selected: one)) == "Apagar o item “foto.png” em Finder?")
        #expect(try press("delete", [.command], context(finder, element: name)) == "Apagar texto no campo “nome” em Finder?")
        #expect(try press("delete", [.command], context(Self.notes, element: noteRow, selected: (1, "Teste Versailles"))) == "Apagar a nota “Teste Versailles”?")
        #if os(Windows) || os(Linux)
        let (quitAll, save) = ("Ctrl+Shift+Q", "Ctrl+S")
        #else
        let (quitAll, save) = ("⇧⌘Q", "⌘S")
        #endif
        #expect(try press("q", [.command, .shift], context(Self.calculator, element: nil)).hasPrefix("Apertar \(quitAll)"))
        #expect(try press("s", [.command], context(Self.notes, element: noteRow)) == "Apertar \(save) na nota “Teste Versailles”?")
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
        #expect(english(.press(try KeyCombo(key: "delete")), context(Self.notes, element: noteRow, selected: (1, "Teste Versailles")))
            == "Delete the note “Teste Versailles”?")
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
            context: context(Self.notes, element: noteRow, selected: (1, "Teste Versailles")),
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
