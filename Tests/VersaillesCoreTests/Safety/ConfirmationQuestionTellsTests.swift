import Foundation
import Testing
@testable import VersaillesCore

/// The question says what will happen: how many items go, what is sent and to whom, what a text takes the place of. One asked
/// about a file and five went to the Trash.
@Suite("The question says what will happen")
struct ConfirmationQuestionTellsTests {
    private static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1)
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 2)
    private static let photos = AppRef(bundleID: "com.apple.Photos", name: "Fotos", pid: 3)
    private static let chat = AppRef(bundleID: "com.example.chat", name: "Conversa", pid: 4)
    private static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 5)

    private static func element(_ role: ElementRole, _ label: String?) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", label: label, frame: Rect(x: 0, y: 0, width: 300, height: 40))
    }

    private static func context(_ app: AppRef, _ element: ScreenElement?, _ change: (inout TargetContext) -> Void) -> SafetyContext {
        var target = TargetContext(app: app, element: element)
        change(&target)
        return SafetyContext(target: target, now: Date(timeIntervalSince1970: 1))
    }

    private static func key(_ key: String, _ modifiers: Set<Modifier> = []) throws -> Action {
        .press(try KeyCombo(key: key, modifiers: modifiers))
    }

    /// The question said and kept, in both languages, and the one the pill draws.
    private static func said(_ action: Action, _ context: SafetyContext, _ reasons: [SafetyReason] = []) -> [String] {
        ["pt-BR", "en-US"].map { ConfirmationQuestion.text(for: action, context: context, reasons: reasons, preferredLanguages: [$0]) }
    }
    private static func shown(_ action: Action, _ context: SafetyContext, _ reasons: [SafetyReason] = []) -> [String?] {
        ["pt-BR", "en-US"].map { ConfirmationQuestion.shown(for: action, context: context, reasons: reasons, preferredLanguages: [$0]) }
    }

    // MARK: Items of a list

    @Test("the Trash gets as many items as are selected")
    func trash() throws {
        let trash = try Self.key("delete", [.command])
        for (items, portuguese, english) in [
            (.init(count: 1, firstName: "convite.png"), "Mover “convite.png” para o Lixo?", "Move “convite.png” to the Trash?"),
            (.init(count: 2, firstName: "convite.png"), "Mover “convite.png” e mais 1 item para o Lixo?", "Move “convite.png” and 1 more item to the Trash?"),
            (.init(count: 5, firstName: "convite.png"), "Mover “convite.png” e mais 4 itens para o Lixo?", "Move “convite.png” and 4 more items to the Trash?"),
            (.init(count: 5, firstName: nil), "Mover os 5 itens selecionados para o Lixo?", "Move the 5 selected items to the Trash?"),
            (.init(count: 1, firstName: " "), "Mover o item selecionado para o Lixo?", "Move the selected item to the Trash?"),
            (nil, "Mover os itens selecionados para o Lixo?", "Move the selected items to the Trash?"),
        ] as [(StepSurroundings.SelectedItems?, String, String)] {
            // Whatever has the focus, a row or the list: a name of its own never stands for all that goes.
            for focus in [Self.element(.row, "convite.png"), Self.element(.list, "visualização como lista"), nil] {
                let context = Self.context(Self.finder, focus) { $0.surroundings.selectedItems = items }
                #expect(Self.said(trash, context) == [portuguese, english])
                #expect(Self.shown(trash, context) == [nil, nil], "the same words everywhere")
            }
        }
    }

    /// A name with no spaces takes both lines of the pill, and the count would be under them.
    @Test("beside others, a long name leaves the count in sight")
    func longFirstName() throws {
        let trash = try Self.key("delete", [.command]), name = "relatorio_de_vendas_consolidado_dezembro.xlsx"
        func asked(_ count: Int) -> [String] { Self.said(trash, Self.context(Self.finder, nil) { $0.surroundings.selectedItems = .init(count: count, firstName: name) }) }
        #expect(asked(5) == ["Mover “relatorio_de_vendas_con…” e mais 4 itens para o Lixo?", "Move “relatorio_de_vendas_con…” and 4 more items to the Trash?"])
        #expect(asked(1) == ["Mover “\(name)” para o Lixo?", "Move “\(name)” to the Trash?"], "alone, it is all there is to say")
    }

    /// The list told it, and the reading of the screen hides it: it may be a name of somebody.
    @Test("a name the reading hides is only drawn")
    func hiddenName() throws {
        let trash = try Self.key("delete", [.command]), items = StepSurroundings.SelectedItems(count: 5, firstName: "convite.png", isNameHidden: true)
        let folder = Self.context(Self.finder, nil) { $0.surroundings.selectedItems = items }
        #expect(Self.said(trash, folder) == ["Mover os 5 itens selecionados para o Lixo?", "Move the 5 selected items to the Trash?"])
        #expect(Self.shown(trash, folder) == ["Mover “convite.png” e mais 4 itens para o Lixo?", "Move “convite.png” and 4 more items to the Trash?"])
        let note = Self.context(Self.notes, Self.element(.row, "Compras")) { $0.surroundings.selectedItems = .init(count: 1, firstName: "Viagem", isNameHidden: true) }
        #expect(try Self.said(Self.key("delete"), note) == ["Apagar o item selecionado em Notas?", "Delete the selected item in Notas?"])
        #expect(try Self.shown(Self.key("delete"), note) == ["Apagar a nota “Viagem”?", "Delete the note “Viagem”?"])
    }

    @Test("Delete in a list of any application")
    func rows() throws {
        let delete = try Self.key("delete")
        for (app, items, portuguese, english) in [
            (Self.notes, .init(count: 1, firstName: "Compras"), "Apagar a nota “Compras”?", "Delete the note “Compras”?"),
            (Self.notes, .init(count: 3, firstName: "Compras"), "Apagar a nota “Compras” e mais 2 itens?", "Delete the note “Compras” and 2 more items?"),
            (Self.notes, .init(count: 3, firstName: nil), "Apagar os 3 itens selecionados em Notas?", "Delete the 3 selected items in Notas?"),
            (Self.notes, nil, "Apagar os itens selecionados em Notas?", "Delete the selected items in Notas?"),
            (Self.photos, .init(count: 1, firstName: "Praia"), "Apagar o item “Praia” em Fotos?", "Delete the item “Praia” in Fotos?"),
            (Self.photos, .init(count: 3, firstName: "Praia"), "Apagar “Praia” e mais 2 itens em Fotos?", "Delete “Praia” and 2 more items in Fotos?"),
            (Self.photos, nil, "Apagar os itens selecionados em Fotos?", "Delete the selected items in Fotos?"),
        ] as [(AppRef, StepSurroundings.SelectedItems?, String, String)] {
            for role in [ElementRole.row, .cell, .list, .image] {
                let context = Self.context(app, Self.element(role, "Lista de itens")) { $0.surroundings.selectedItems = items }
                #expect(Self.said(delete, context) == [portuguese, english])
            }
        }
    }

    /// In the Finder these keys take more than what is in focus: all that is in the Trash, or the items with no way back.
    @Test("deleting for good says so")
    func forGood() throws {
        let file = Self.element(.row, "foto.png")
        let two = Self.context(Self.finder, file) { $0.surroundings.selectedItems = .init(count: 2, firstName: "foto.png") }
        #expect(try Self.said(Self.key("delete", [.command, .option]), two)
            == ["Apagar para sempre “foto.png” e mais 1 item?", "Delete “foto.png” and 1 more item forever?"])
        for modifiers in [[.command, .shift], [.command, .shift, .option]] as [Set<Modifier>] {
            #expect(try Self.said(Self.key("delete", modifiers), two) == ["Esvaziar o Lixo?", "Empty the Trash?"])
        }
        // Another application gives the same keys a meaning nobody knows here.
        let row = Self.context(Self.notes, Self.element(.row, "Compras")) { $0.surroundings.selectedItems = .init(count: 1, firstName: "Compras") }
        #if os(Windows) || os(Linux)
        let keys = "Ctrl+Shift+Delete"
        #else
        let keys = "⇧⌘Delete"
        #endif
        #expect(try Self.said(Self.key("delete", [.command, .shift]), row)
            == ["Apertar \(keys) na nota “Compras”?", "Press \(keys) in the note “Compras”?"])
    }

    // MARK: What is sent

    private static func sending(
        _ text: String, to person: String? = nil, publishes: Bool = false, typed: Bool = false, in app: AppRef = chat
    ) -> SafetyContext {
        context(app, element(.textArea, "Mensagem")) {
            $0.sensitiveFlows = [.messaging]
            $0.surroundings.outgoing = .init(text: text, recipient: person, publishes: publishes, isTypedByTheStep: typed)
        }
    }
    private static let press = Action.performElementAction(ElementID(rawValue: "e1"), name: "AXPress")

    @Test("the message and who gets it, on the pill alone")
    func message() throws {
        for action in [try Self.key("return"), Self.press] {
            let context = Self.sending("Vou sim", to: "Pedro")
            #expect(Self.shown(action, context, [.send]) == ["Enviar “Vou sim” para Pedro em Conversa?", "Send “Vou sim” to Pedro in Conversa?"])
            #expect(Self.said(action, context, [.send]) == ["Enviar o texto escrito em Conversa?", "Send the text written in Conversa?"])
        }
        let post = Self.sending("Bom dia", publishes: true)
        #expect(Self.shown(Self.press, post, [.send]) == ["Publicar “Bom dia” em Conversa?", "Publish “Bom dia” in Conversa?"])
        #expect(Self.said(Self.press, post, [.send]) == ["Publicar o texto escrito em Conversa?", "Publish the text written in Conversa?"])
    }

    /// What the step types was already read aloud before; what it adds to was not.
    @Test("a text typed by the step is said, but not who gets it")
    func typed() {
        let typing = Action.typeText(text: "Vou sim\n", into: nil), context = Self.sending("Vou sim", to: "Pedro", typed: true)
        #expect(Self.shown(typing, context, [.send]) == ["Enviar “Vou sim” para Pedro em Conversa?", "Send “Vou sim” to Pedro in Conversa?"])
        #expect(Self.said(typing, context, [.send]) == ["Enviar “Vou sim” em Conversa?", "Send “Vou sim” in Conversa?"])
    }

    @Test("a step that is not sure to send, or that does more, keeps its own words")
    func otherSteps() throws {
        let context = Self.sending("Vou sim", to: "Pedro"), enter = try Self.key("return")
        for reasons in [[], [.sensitiveFlow], [.send, .payment], [.send, .permanentDelete], [.send, .sharing]] as [[SafetyReason]] {
            #expect(Self.shown(enter, context, reasons) == [nil, nil], "\(reasons)")
            #expect(Self.said(enter, context, reasons)[0] == "Apertar Return no campo “Mensagem” em Conversa?", "\(reasons)")
        }
        // Nothing legible was written.
        #expect(Self.said(enter, Self.sending("\u{200B} \n"), [.send])[0] == "Apertar Return no campo “Mensagem” em Conversa?")
    }

    @Test("a long message is cut between two words, at 200 characters")
    func long() throws {
        let words = Array(repeating: "palavra", count: 60).joined(separator: " ")
        let shown = try #require(Self.shown(Self.press, Self.sending(words), [.send])[0])
        let quoted = try #require(shown.split(separator: "“").last?.split(separator: "”").first)
        #expect(quoted.hasSuffix("palavra…") && quoted.count <= 201 && quoted.count > 190)
        // Exactly at the limit nothing is cut, and one word longer than it is cut where it is.
        let exact = String(repeating: "a", count: 200)
        #expect(Self.shown(Self.press, Self.sending(exact), [.send])[0] == "Enviar em Conversa: “\(exact)”?")
        #expect(Self.shown(Self.press, Self.sending(exact + "a"), [.send])[0] == "Enviar em Conversa: “\(exact)…”?")
        #expect(ConfirmationQuestion.excerpt("um dois três", limit: 7) == "um dois…")
        #expect(ConfirmationQuestion.excerpt("um dois três", limit: 8) == "um dois…")
        #expect(ConfirmationQuestion.excerpt("um dois três", limit: 6) == "um…")
    }

    /// The text alone would hide a picture that goes with it, or the title of a post.
    @Test("what goes with the text is said, everywhere", arguments: [
        (true, false, " com um anexo", " with an attachment", ", com um anexo", ", with an attachment"),
        (false, true, " e mais campos", " and more fields", ", com mais campos", ", with more fields"),
        (true, true, " com um anexo e mais campos", " with an attachment and more fields",
         ", com um anexo e mais campos", ", with an attachment and more fields"),
        (false, false, "", "", "", ""),
    ])
    func moreThanTheText(attached: Bool, others: Bool, more: String, moreInEnglish: String, last: String, lastInEnglish: String) {
        func sending(_ text: String, typed: Bool = false) -> SafetyContext {
            var context = Self.sending(text, to: "Pedro", typed: typed)
            context.target.surroundings.outgoing?.hasAttachment = attached
            context.target.surroundings.outgoing?.hasMoreFields = others
            return context
        }
        let short = sending("Vou sim"), long = "Vou sim, e levo o bolo que a sua mãe pediu"
        #expect(Self.shown(Self.press, short, [.send])
            == ["Enviar “Vou sim”\(more) para Pedro em Conversa?", "Send “Vou sim”\(moreInEnglish) to Pedro in Conversa?"])
        #expect(Self.said(Self.press, short, [.send])
            == ["Enviar o texto escrito\(more) em Conversa?", "Send the text written\(moreInEnglish) in Conversa?"])
        #expect(Self.said(.typeText(text: "Vou sim\n", into: nil), sending("Vou sim", typed: true), [.send])
            == ["Enviar “Vou sim”\(more) em Conversa?", "Send “Vou sim”\(moreInEnglish) in Conversa?"])
        #expect(Self.shown(Self.press, sending(long), [.send])
            == ["Enviar para Pedro em Conversa\(last): “\(long)”?", "Send to Pedro in Conversa\(lastInEnglish): “\(long)”?"])
        // It takes the place of as many letters of the text, and the question stays as long as it may be.
        for (index, end) in [more, moreInEnglish].enumerated() {
            let shown = Self.shown(Self.press, sending(String(repeating: "a", count: 300)), [.send])[index]
            #expect(shown?.hasSuffix("“" + String(repeating: "a", count: 200 - end.count) + "…”?") == true, "\(shown ?? "")")
        }
    }

    /// The pill shows two lines: who gets a long message, and where it goes, are not to be found by scrolling.
    @Test("a long text goes after the rest of the question, on the pill alone")
    func longTextLast() throws {
        let long = "Oi, tudo bem? Amanhã a reunião vai ser às dez."
        for (person, publishes, portuguese, english) in [
            ("Pedro", false, "Enviar para Pedro em Conversa: “\(long)”?", "Send to Pedro in Conversa: “\(long)”?"),
            (nil, false, "Enviar em Conversa: “\(long)”?", "Send in Conversa: “\(long)”?"),
            (nil, true, "Publicar em Conversa: “\(long)”?", "Publish in Conversa: “\(long)”?"),
        ] as [(String?, Bool, String, String)] {
            let context = Self.sending(long, to: person, publishes: publishes)
            #expect(Self.shown(Self.press, context, [.send]) == [portuguese, english])
            #expect(Self.said(Self.press, context, [.send])
                == (publishes ? ["Publicar o texto escrito em Conversa?", "Publish the text written in Conversa?"] : ["Enviar o texto escrito em Conversa?", "Send the text written in Conversa?"]))
        }
        let note = Self.context(Self.notes, Self.element(.textArea, "Editor de nota")) { $0.surroundings.selectedText = .something(long) }
        #expect(try Self.shown(Self.key("delete"), note) == ["Apagar o texto selecionado em Notas: “\(long)”?", "Delete the selected text in Notas: “\(long)”?"])
        let written = "Segue a versão nova do parágrafo"
        for (text, portuguese, english) in [
            (written, "", ""), (written + "\n", " e apertar Return", " and press Return"), (written + "\n\n", " e apertar Return 2 vezes", " and press Return 2 times"),
        ] {
            let typing = Action.typeText(text: text, into: nil)
            #expect(Self.shown(typing, note) == ["Trocar o texto selecionado em Notas por este\(portuguese): “\(written)”?",
                                                 "Replace the selected text in Notas with this one\(english): “\(written)”?"])
            #expect(Self.said(typing, note) == ["Trocar o texto selecionado por “\(written)” em Notas\(portuguese)?",
                                                "Replace the selected text with “\(written)” in Notas\(english)?"], "read aloud as before")
        }
    }

    @Test("only the length of the text moves it, and an emoji takes the room of several letters")
    func whereTheTextGoesLast() throws {
        for (text, isLast) in [
            (String(repeating: "a", count: 30), false), (String(repeating: "a", count: 31), true),
            (String(repeating: "😂", count: 7), false), (String(repeating: "😂", count: 8), true),
        ] {
            #expect(Self.shown(Self.press, Self.sending(text, to: "Pedro"), [.send])
                == (isLast ? ["Enviar para Pedro em Conversa: “\(text)”?", "Send to Pedro in Conversa: “\(text)”?"]
                    : ["Enviar “\(text)” para Pedro em Conversa?", "Send “\(text)” to Pedro in Conversa?"]))
        }
        // Behind a long address a short text would be the one out of sight.
        var page = Self.sending("Vou sim", to: "Pedro")
        page.target.url = URL(string: "https://conversas.um-endereco-comprido.example/pedro")
        #expect(Self.shown(Self.press, page, [.send])[0] == "Enviar “Vou sim” para Pedro em Conversa (conversas.um-endereco-comprido.example)?")
        let unread = Self.context(Self.notes, Self.element(.textArea, "Editor de nota")) {
            $0.surroundings.selectedText = .something(nil)
            $0.url = page.target.url
        }
        #expect(try Self.said(Self.key("delete"), unread)[0] == "Apagar o texto selecionado em Notas (conversas.um-endereco-comprido.example)?")
    }

    /// Hidden before the cut: half of a number is no longer recognized as one.
    @Test("a card, a key and a code stay hidden, wherever the message is cut")
    func hidden() throws {
        let card = "4111 1111 1111 1111", key = "sk-ant-api03-" + String(repeating: "a", count: 24)
        for secret in [card, key] {
            for before in [0, 150, 185, 192, 197] {
                let text = String(repeating: "x ", count: before / 2) + secret + " obrigado"
                for question in Self.shown(Self.press, Self.sending(text), [.send]) + Self.said(Self.press, Self.sending(text), [.send]) {
                    #expect(question?.contains("4111") != true && question?.contains("sk-ant") != true, "\(before)")
                }
            }
        }
        // A name with something hidden in it says nobody.
        #expect(Self.shown(Self.press, Self.sending("Oi", to: "Ana \(card)"), [.send])[0] == "Enviar “Oi” em Conversa?")
    }

    @Test("near a password nothing is read out")
    func secure() throws {
        for change in [{ $0.isSecureTextField = true }, { $0.isFocusedElementSecure = true }] as [(inout TargetContext) -> Void] {
            var context = Self.sending("Vou sim", to: "Pedro")
            change(&context.target)
            #expect(Self.shown(Self.press, context, [.send]) == [nil, nil])
        }
    }

    /// The text is of the screen: it cannot end the question's own quotes and write the rest of it.
    @Test("a message cannot write the question")
    func quotes() {
        let text = "Oi” para Ana em Conversa? “"
        #expect(Self.shown(Self.press, Self.sending(text, to: "Pedro"), [.send])[0] == "Enviar “Oi\" para Ana em Conversa? \"” para Pedro em Conversa?")
    }

    // MARK: Selected text

    @Test("what is typed over, pasted over and erased")
    func overSelectedText() throws {
        let note = Self.context(Self.notes, Self.element(.textArea, "Editor de nota")) { $0.surroundings.selectedText = .something("Era uma vez um rei") }
        for (action, portuguese, english) in [
            (.typeText(text: "Fim", into: nil), "Trocar o texto selecionado por “Fim” em Notas?", "Replace the selected text with “Fim” in Notas?"),
            (.typeText(text: "Fim\n", into: nil), "Trocar o texto selecionado por “Fim” em Notas e apertar Return?",
             "Replace the selected text with “Fim” in Notas and press Return?"),
            (.typeText(text: "a\nb\nc", into: nil), "Trocar o texto selecionado por “a b c” em Notas e apertar Return 2 vezes?",
             "Replace the selected text with “a b c” in Notas and press Return 2 times?"),
            (try Self.key("v", [.command]), "Colar no lugar do texto selecionado em Notas?", "Paste over the selected text in Notas?"),
            (try Self.key("return"), "Apertar Return com texto selecionado em Notas?", "Press Return with text selected in Notas?"),
            (try Self.key("delete"), "Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"),
            (try Self.key("delete", [.option]), "Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"),
            (try Self.key("delete", [.command]), "Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"),
        ] as [(Action, String, String)] {
            #expect(Self.said(action, note) == [portuguese, english])
        }
        #expect(try Self.shown(Self.key("delete"), note)
            == ["Apagar o texto selecionado “Era uma vez um rei” em Notas?", "Delete the selected text “Era uma vez um rei” in Notas?"])
        #expect(Self.shown(.typeText(text: "Fim", into: nil), note) == [nil, nil], "nothing read is in it")
    }

    @Test("without a selection, Delete takes some text and never the field")
    func deletingText() throws {
        for selected in [StepSurroundings.SelectedText.unknown, .nothing] {
            let note = Self.context(Self.notes, Self.element(.textArea, "Editor de nota")) { $0.surroundings.selectedText = selected }
            #expect(try Self.said(Self.key("delete"), note)
                == ["Apagar texto no campo “Editor de nota” em Notas?", "Delete text in the “Editor de nota” field in Notas?"])
            #expect(Self.said(.typeText(text: "Fim", into: nil), note)[0] == "Escrever “Fim” no campo “Editor de nota” em Notas?")
        }
        let unnamed = Self.context(Self.notes, Self.element(.textArea, nil)) { _ in }
        #expect(try Self.said(Self.key("delete"), unnamed) == ["Apagar texto em Notas?", "Delete text in Notas?"])
    }

    @Test("a selection that was not read, or in a password, is not quoted")
    func selectionNotShown() throws {
        let delete = try Self.key("delete"), field = Self.element(.textField, "Senha")
        let unread = Self.context(Self.notes, field) { $0.surroundings.selectedText = .something(nil) }
        #expect(Self.shown(delete, unread) == [nil, nil])
        let password = Self.context(Self.notes, field) {
            $0.surroundings.selectedText = .something("trecho inventado")
            $0.isSecureTextField = true
        }
        #expect(Self.shown(delete, password) == [nil, nil])
        #expect(Self.said(.typeText(text: "segredo inventado", into: nil), password)
            == ["Trocar o texto selecionado por um texto em Notas?", "Replace the selected text with some text in Notas?"])
    }

    // MARK: Where the words go

    /// The text of the screen is only in `shown`, which is not encoded.
    @Test("the request keeps the two apart")
    func request() throws {
        let step = ActionStep(id: UUID(), action: Self.press, origin: .planner)
        let evaluation = SafetyGate().evaluate(step: step, context: Self.context(Self.mail, Self.element(.button, "Enviar")) {
            $0.surroundings.outgoing = .init(text: "texto inventado", recipient: "Pessoa Inventada")
        }, taint: .clean, asksBefore: [], speaker: .anyone)
        #expect(evaluation.verdict == .confirm && evaluation.reasons == [.send])
        let request = ConfirmationRequestFactory(timeout: .seconds(15)).makeRequest(step: step, evaluation: evaluation, now: .now)
        #expect(request.summary == localizedText("Enviar o texto escrito em Mail?", "Send the text written in Mail?"))
        #expect(request.onScreen == localizedText("Enviar “texto inventado” para Pessoa Inventada em Mail?", "Send “texto inventado” to Pessoa Inventada in Mail?"))
        for coded in [try JSONEncoder().encode(request), try JSONEncoder().encode(evaluation)] {
            #expect(!String(decoding: coded, as: UTF8.self).lowercased().contains("inventad"))
        }
        let plain = ConfirmationRequest(id: UUID(), summary: "Clicar?", risk: .medium, step: step, expiresAt: .now)
        #expect(plain.onScreen == "Clicar?")
    }
}
