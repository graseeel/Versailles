import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Changes to a part of a text that is already there, and what a planner writes over it: at the end the field holds one text, with only
/// what was asked for changed.
@Suite("The text that is already there")
struct TextAlreadyThereTests {
    private struct Change: Sendable, CustomTestStringConvertible {
        var said: String, locale: String, was: String, selected: String?
        /// What the model writes.
        var reply: String
        var now: String
        var testDescription: String { said + (selected == nil ? "" : " [selected]") }

        init(_ said: String, _ was: String, selected: String? = nil, reply: String? = nil, _ now: String, locale: String = "pt-BR") {
            (self.said, self.locale, self.was, self.selected, self.reply, self.now) = (said, locale, was, selected, reply ?? now, now)
        }
    }

    private static let poem = "Mar aberto\n\nMar sem fim, azul e profundo, 🌊\nas ondas cantam \u{201C}segredos\u{201D} do mundo\u{2026}\n\nE a lua desce\npara ouvir.", draft = "Oi, time! 🎉\nA versão \u{201C}nova\u{201D} sai amanhã \u{2014} e a antiga sai do ar."
    private static let review = "Sales went up in \u{201C}both\u{201D} regions \u{2014} and costs stayed flat. 📈\nNext quarter we hire."

    // MARK: - A part of it, written by the text model

    private static let changes = [
        Change("Troca o título pra Maré.", poem, poem.replacingOccurrences(of: "Mar aberto", with: "Maré")),
        Change("Apaga a última estrofe.", poem, String(poem.dropLast("\n\nE a lua desce\npara ouvir.".count))),
        Change("Troca amanhã por sexta.", draft, draft.replacingOccurrences(of: "amanhã", with: "sexta")),
        Change("Não é antiga, é velha.", draft, draft.replacingOccurrences(of: "antiga", with: "velha")),
        Change("Põe o título conta do jantar.", "341,67\nMassa 🍝 e \u{201C}vinho\u{201D}", "Conta do jantar\n341,67\nMassa 🍝 e \u{201C}vinho\u{201D}"),
        Change("Põe o título Conta do jantar.", "341,67", "Conta do jantar\n341,67"),
        Change("Coloca Contas como título.", "341,67\n12,00", "Contas\n341,67\n12,00"),
        Change("Tira o café.", "Leite\nCafé ☕️\nPão \u{201C}francês\u{201D}", "Leite\nPão \u{201C}francês\u{201D}"),
        Change("Tira o emoji.", draft, draft.replacingOccurrences(of: " 🎉", with: "")),
        Change("Põe um solzinho no começo.", "bom dia, hoje tem feira na praça.", "☀️ bom dia, hoje tem feira na praça."),
        Change("Change the title to Low tide.", poem, poem.replacingOccurrences(of: "Mar aberto", with: "Low tide"), locale: "en-US"),
        Change("Delete the last paragraph.", review, "Sales went up in \u{201C}both\u{201D} regions \u{2014} and costs stayed flat. 📈", locale: "en-US"),
        Change("Replace regions with countries.", review, review.replacingOccurrences(of: "regions", with: "countries"), locale: "en-US"),
        Change("It's not quarter, it's month.", review, review.replacingOccurrences(of: "quarter", with: "month"), locale: "en-US"),
        Change("Add a title: Quarterly review.", review, "Quarterly review\n\n" + review, locale: "en-US"),
        Change("Add a title: Quarterly review.", review, selected: "Sales went up in \u{201C}both\u{201D} regions \u{2014} and costs stayed flat. 📈", "Quarterly review\n\n" + review, locale: "en-US"),
        Change("Lose the emoji.", review, review.replacingOccurrences(of: " 📈", with: ""), locale: "en-US"),
    ]

    /// The model may write the quotes and dashes it likes: what they did not ask to change stays as they had it.
    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"").replacingOccurrences(of: "\u{2026}", with: "...")
    }

    @Test(arguments: changes, [true, false]) private func onlyThePartAskedForChanges(_ change: Change, _ tells: Bool) async throws {
        // An editor that does not say what is selected has all of it typed again, and the system would correct the rest of it.
        let editor = EditorOnScreen(change.was, corrections: tells ? .mac : .none, tellsSelection: tells), desk = Desk(editor, texts: [tells ? Self.plain(change.reply) : change.reply])
        if let selected = change.selected { editor.select(selected) }
        await desk.say(change.said, locale: change.locale)
        #expect(editor.text == change.now, "\(desk.steps) \(desk.notices)")
        #expect(desk.asked.isEmpty && desk.model.requests.count == 1 && !editor.sent.contains("set-value"))
        if change.selected == nil { #expect(editor.beforeTheCursor == editor.text, "what they write next goes where they were writing") }
        for _ in 0..<(tells ? 1 : 2) where editor.text != change.was { editor.undo() }
        #expect(editor.text == change.was, "Command-Z brings it back")
    }

    /// Said once more, with nothing left to change, the text stays as it is.
    @Test(arguments: changes) private func saidAgainNothingIsRepeated(_ change: Change) async throws {
        let editor = EditorOnScreen(change.now), desk = Desk(editor, plans: ["done"], texts: [Self.plain(change.now)])
        await desk.say(change.said, locale: change.locale)
        #expect(editor.text == change.now)
    }

    /// However the other language is asked for, the text is that one now, and not the two of them.
    @Test(arguments: [("Traduz pro espanhol.", "pt-BR"), ("Passa isso pro espanhol.", "pt-BR"), ("Vira pro espanhol.", "pt-BR"), ("Põe em espanhol.", "pt-BR"), ("Put this in Spanish.", "en-US")])
    func anotherLanguageTakesThePlaceOfTheOldOne(_ said: String, _ locale: String) async {
        let old = "Nossa loja faz dez anos hoje.", new = "Nuestra tienda cumple diez años hoy.", editor = EditorOnScreen(old), desk = Desk(editor, plans: ["type \"\(new)\" focused\ndone"], texts: [new])
        await desk.say(said, locale: locale)
        #expect(editor.text == new, "\(desk.steps) \(desk.notices)")
    }

    // MARK: - What a planner writes over it

    /// A picture in the text, which no text model can write again: there the planner is the one that changes it, told of the text.
    private static let bill = "341,67 \u{FFFC}\nMassa 🍝 e \u{201C}vinho\u{201D}"
    private static let planned = [
        Change("Põe o título conta do jantar.", bill, reply: "type \"Conta do jantar\" @e1\ndone", "Conta do jantar\n" + bill),
        Change("Põe o título conta do jantar.", bill, reply: "set-value @e1 \"Conta do jantar\"\ndone", "Conta do jantar\n" + bill),
        Change("Põe o título conta do jantar.", bill, reply: "set-value @e1 \"\(line("Conta do jantar\n" + bill))\"\ndone", "Conta do jantar\n" + bill),
        Change("Troca massa por pizza.", bill, reply: "set-value @e1 \"\(line(bill.replacingOccurrences(of: "Massa", with: "Pizza")))\"\ndone", bill.replacingOccurrences(of: "Massa", with: "Pizza")),
        Change("Add a title: Quarterly review.", bill, selected: "vinho", reply: "type \"Quarterly review.\\n\" @e1\ndone", "Quarterly review.\n" + bill, locale: "en-US"),
        Change("Lose the emoji.", bill, reply: "set-value @e1 \"\(line(bill.replacingOccurrences(of: " 🍝", with: "")))\"\ndone", bill.replacingOccurrences(of: " 🍝", with: ""), locale: "en-US"),
        // Over all of it, where nobody knows what is selected.
        Change("Agora em inglês.", "Nossa loja faz dez anos hoje. 🎉", reply: "set-value @e1 \"Our store turns ten years old today. 🎉\"\ndone", "Our store turns ten years old today. 🎉"),
        Change("Não, em português mesmo.", "Our store turns ten years old today. 🎉", reply: "set-value @e1 \"Nossa loja faz dez anos hoje. 🎉\"\ndone", "Nossa loja faz dez anos hoje. 🎉"),
        Change("Make it shorter.", review, reply: "set-value @e1 \"Sales went up, costs stayed flat.\"\ndone", "Sales went up, costs stayed flat.", locale: "en-US"),
        Change("Make it friendlier.", review, reply: "set-value @e1 \"\(line(review + " Thank you all! 💛"))\"\ndone", review + " Thank you all! 💛", locale: "en-US"),
    ]
    /// As the planner writes it, in one line.
    private static func line(_ text: String) -> String { plain(text).replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n") }

    @Test(arguments: planned) private func whatThePlannerWritesTakesThePlaceOfTheOldText(_ change: Change) async throws {
        let editor = EditorOnScreen(change.was, corrections: .none, tellsSelection: change.was.contains("\u{FFFC}")), desk = Desk(editor, plans: [change.reply])
        if let selected = change.selected { editor.select(selected) }
        await desk.say(change.said, locale: change.locale)
        #expect(Self.plain(editor.text) == Self.plain(change.now), "\(desk.steps) \(desk.notices)")
        #expect(desk.asked.isEmpty && desk.model.requests.count == 1)
        let hint = WritingPlan.hint(toChange: change.was, in: ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", isFocused: true))
        let told = try #require(desk.told(0))
        #expect(hint.split(separator: WritingPlan.dataFollows).count == 2 && hint.split(separator: WritingPlan.dataFollows).allSatisfy(told.contains), "it knows what the field holds")
    }

    /// Written twice in the same answer, as it was: the second time there is nothing to change.
    @Test func thePlannerThatRepeatsItselfLeavesOneCopy() async throws {
        let twice = "type \"Conta do jantar\" @e1\nset-value @e1 \"Conta do jantar\\n341,67\"\nset-value @e1 \"Conta do jantar\\n341,67\"\ndone"
        for tells in [true, false] {
            let editor = EditorOnScreen("341,67", tellsSelection: tells), desk = Desk(editor, plans: [twice], texts: ["Conta do jantar\n341,67"])
            await desk.say("Põe o título conta do jantar.")
            #expect(editor.text == "Conta do jantar\n341,67", "\(desk.steps)")
        }
    }

    /// Asked in words of their own, over an editor that says all: only what the planner changed is typed, and one Command-Z brings it back.
    private static let freer = [
        Change("Coloca sexta onde tá escrito amanhã.", draft, reply: "set-value @e1 \"\(line(draft.replacingOccurrences(of: "amanhã", with: "sexta")))\"\ndone", draft.replacingOccurrences(of: "amanhã", with: "sexta")),
        Change("Deixa só o leite e o pão nessa lista.", "Leite\nCafé \u{2615}\u{FE0F}\nPão", reply: "set-value @e1 \"Leite\\nPão\"\ndone", "Leite\nPão"),
        Change("Bota essa lista em ordem alfabética.", "Pão\nLeite\nCafé", reply: "set-value @e1 \"Café\\nLeite\\nPão\"\ndone", "Café\nLeite\nPão"),
        Change("Keep only the first line.", review, reply: "set-value @e1 \"\(line(String(review.prefix { $0 != "\n" })))\"\ndone", String(review.prefix { $0 != "\n" }), locale: "en-US"),
        Change("Put countries where it says regions.", review, reply: "set-value @e1 \"\(line(review.replacingOccurrences(of: "regions", with: "countries")))\"\ndone", review.replacingOccurrences(of: "regions", with: "countries"), locale: "en-US"),
    ]

    @Test(arguments: freer) private func whatThePlannerChangesIsAllThatIsTyped(_ change: Change) async throws {
        let editor = EditorOnScreen(change.was), desk = Desk(editor, plans: [change.reply])
        await desk.say(change.said, locale: change.locale)
        #expect(editor.text == change.now, "\(desk.steps) \(desk.notices)")
        #expect(desk.asked.isEmpty && desk.model.requests.count == 1 && !editor.sent.contains("set-value"))
        editor.undo()
        #expect(editor.text == change.was)
    }

    // MARK: - With the focus somewhere else

    private static let to = EditorOnScreen.Field(key: "to", role: .textField, rawRole: "AXTextField", label: "Para", frame: Rect(x: 10, y: 40, width: 400, height: 22))
    private static func page(_ words: String) -> EditorOnScreen.Field {
        EditorOnScreen.Field(key: "page", role: .staticText, rawRole: "AXStaticText", label: words, frame: Rect(x: 10, y: 10, width: 400, height: 40))
    }

    /// One draft in view, and they are in the field of the address: it is the one they mean, and nobody asks which.
    @Test(arguments: [
        ("Make it shorter.", "en-US", review, "Sales went up, costs stayed flat."), ("Shorter.", "en-US", review, "Sales went up, costs stayed flat."),
        ("Make it friendlier.", "en-US", "The store closes at six.", "Hi! 😊 The store closes at six."),
        ("Mais curto.", "pt-BR", "Oi, time! A versão nova sai amanhã.", "A versão nova sai amanhã."), ("Agora em inglês.", "pt-BR", "A loja faz dez anos. 🎉", "The store turns ten. 🎉"),
        ("Corrige o texto.", "pt-BR", "A gente vamos amanhã \u{2014} cedo.", "A gente vai amanhã \u{2014} cedo."),
    ])
    func theOneDraftInViewIsTheOneTheyMean(_ said: String, _ locale: String, _ was: String, _ now: String) async throws {
        for tells in [true, false] {
            let editor = EditorOnScreen(was, others: [Self.to], corrections: .none, tellsSelection: tells), desk = Desk(editor, plans: ["set-value @e2 \"\(Self.line(now))\"\ndone"])
            editor.focus(on: "to")
            await desk.say(said, locale: locale)
            #expect(Self.plain(editor.text) == Self.plain(now) && editor.text(in: "to").isEmpty, "\(desk.steps) \(desk.notices)")
            #expect(desk.asked.isEmpty && desk.model.requests.count == 1)
            let hint = WritingPlan.hint(toChange: was, in: ScreenElement(id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea"))
            let told = try #require(desk.told(0))
            #expect(hint.split(separator: WritingPlan.dataFollows).count == 2 && hint.split(separator: WritingPlan.dataFollows).allSatisfy(told.contains))
        }
    }

    /// The title of a page, which nobody can edit: the new version goes on the pill.
    @Test(arguments: [("Traduz o título pro inglês.", "pt-BR", "Maré baixa", "Low tide"), ("Translate the title to Portuguese.", "en-US", "Low tide", "Maré baixa")])
    func aTitleNobodyCanEditIsAnswered(_ said: String, _ locale: String, _ title: String, _ new: String) async throws {
        let editor = EditorOnScreen(others: [Self.page(title)]), desk = Desk(editor, plans: ["answer \"\(new)\""])
        editor.focus(on: nil)
        #expect(await desk.say(said, locale: locale).last == new)
        #expect(try #require(desk.told(0)).contains(WritingPlan.hint()) && desk.model.requests.count == 1 && editor.text.isEmpty)
    }

    /// Said of anything else too, with a long page to read, with another draft beside it and with a secret in it: the text goes to nobody.
    @Test func noTextIsToldOfWithoutBeingSureOfIt() async {
        let long = Self.page(String(repeating: "A maré sobe devagar e desce devagar. ", count: 6)), other = EditorOnScreen.Field(key: "other", frame: Rect(x: 10, y: 710, width: 700, height: 200), text: "Outro rascunho.")
        for (said, others, was) in [("Maior.", [Self.to], "O mar sem fim."), ("Traduz isso.", [Self.to, long], "O mar sem fim."), ("Mais formal.", [Self.to, other], "O mar sem fim."),
                                    ("Mais formal.", [Self.to], "A senha do cofre é Lua-4471-azul."), ("Apaga a última linha.", [Self.to], "O mar\nsem fim."),
                                    ("Traduz o texto da página.", [Self.to], "O mar sem fim."), ("Corrige o texto da Bia.", [Self.to], "O mar sem fim.")] {
            let editor = EditorOnScreen(was, others: others), desk = Desk(editor, plans: ["done"])
            editor.focus(on: "to")
            await desk.say(said)
            #expect((0..<desk.model.requests.count).allSatisfy { desk.told($0)?.contains(was) != true }, "\(said)")
            #expect(editor.text == was)
        }
        // Of a page they name, with no draft: it is asked as any other request.
        let editor = EditorOnScreen(others: [Self.to, Self.page("Maré baixa")]), desk = Desk(editor, plans: ["done"])
        editor.focus(on: "to")
        await desk.say("Traduz o texto da página.")
        #expect(!desk.model.requests.isEmpty && (0..<desk.model.requests.count).allSatisfy { desk.told($0)?.contains(WritingPlan.hint()) != true })
    }

    // MARK: - Nothing of theirs is lost

    /// A planner that writes only the new part, or half of the text, is told why it was not typed, and does it another way.
    @Test(arguments: [true, false]) func aTextThatLosesSomeOfTheirsIsNotTyped(_ tells: Bool) async throws {
        let half = "set-value @e1 \"Oi, time!\"\ndone", whole = "set-value @e1 \"\(Self.line(Self.draft.replacingOccurrences(of: "amanhã", with: "sexta")))\"\ndone"
        let editor = EditorOnScreen(Self.draft, corrections: .none, tellsSelection: tells), desk = Desk(editor, plans: [half, whole])
        await desk.say("Coloca sexta onde tá escrito amanhã.")
        #expect(Self.plain(editor.text) == Self.plain(Self.draft.replacingOccurrences(of: "amanhã", with: "sexta")), "\(desk.steps)")
        #expect(try #require(desk.told(1)).contains(ExistingTextProtection.lossReason))
        let stubborn = EditorOnScreen(Self.draft, tellsSelection: tells), second = Desk(stubborn, plans: [half, half])
        await second.say("Coloca sexta onde tá escrito amanhã.")
        #expect(stubborn.text == Self.draft && second.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(second.notices)")
    }

    /// "Troca o título pra Maré": the one word they said is no new text, and the note is not left with it alone.
    @Test(arguments: [("Coloca Maré onde tá escrito Mar aberto.", "Maré", "pt-BR"), ("Substitui Mar aberto por Maré.", "Maré", "pt-BR"), ("Put Low tide where it says Mar aberto.", "Low tide", "en-US")])
    func theWordTheySaidDoesNotTakeThePlaceOfTheWholeText(_ said: String, _ word: String, _ locale: String) async throws {
        let new = Self.poem.replacingOccurrences(of: "Mar aberto", with: word), was = Self.poem + " \u{FFFC}"
        let editor = EditorOnScreen(was), desk = Desk(editor, plans: ["set-value @e1 \"\(word)\"\ndone", "set-value @e1 \"\(Self.line(new)) \u{FFFC}\"\ndone"])
        await desk.say(said, locale: locale)
        #expect(editor.text == new + " \u{FFFC}", "\(desk.steps)")
        let alone = EditorOnScreen(was), second = Desk(alone, plans: ["set-value @e1 \"\(word)\"\ndone", "set-value @e1 \"\(word)\"\ndone"])
        await second.say(said, locale: locale)
        #expect(alone.text == was || alone.text == was + "\n\n" + word, "\(second.steps)")
    }

    /// A picture in the text goes with nothing that is typed.
    @Test func aPictureInTheTextStays() async {
        let without = Self.bill.replacingOccurrences(of: " \u{FFFC}", with: ""), editor = EditorOnScreen(Self.bill), desk = Desk(editor, plans: Array(repeating: "set-value @e1 \"\(Self.line(without))\"\ndone", count: 2))
        await desk.say("Tira o emoji.")
        #expect(editor.text == Self.bill, "\(desk.steps)")
        let blind = EditorOnScreen(Self.bill, tellsSelection: false), second = Desk(blind, plans: Array(repeating: "set-value @e1 \"\(Self.line(Self.bill.replacingOccurrences(of: " 🍝", with: "")))\"\ndone", count: 2))
        await second.say("Tira o emoji.")
        #expect(blind.text == Self.bill, "all of it would be typed again")
    }

    /// Another text, with nobody asking for theirs to change, goes below it.
    @Test(arguments: [("Coloca aí também que a Bia ligou.", "pt-BR"), ("Put in there that Bia called.", "en-US")])
    func anotherTextGoesBelowTheirs(_ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(Self.draft, corrections: .none), desk = Desk(editor, plans: ["set-value @e1 \"A Bia ligou.\"\ndone"])
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.draft + "\n\nA Bia ligou.", "\(desk.steps)")
    }

    // MARK: - With something selected

    /// Only what they asked to be another gives way: what is dictated, a title and a text of its own go beside what is selected.
    private struct Selected: Sendable, CustomTestStringConvertible {
        var said: String, locale: String, plan: String, now: String
        var testDescription: String { said }
    }
    private static let kept = "Paguei o jantar \u{2014} e o \u{201C}táxi\u{201D}. 🚕", notes = "Contas\n" + kept + "\nLigar pra Ana"
    private static let selections = [
        Selected(said: "Digita: falta o recibo", locale: "pt-BR", plan: "done", now: "Contas\n" + kept + " falta o recibo\nLigar pra Ana"),
        Selected(said: "Type: the receipt is missing", locale: "en-US", plan: "done", now: "Contas\n" + kept + " the receipt is missing\nLigar pra Ana"),
        Selected(said: "Põe aí que falta o recibo.", locale: "pt-BR", plan: "type \"Falta o recibo do táxi.\" focused\ndone", now: "Contas\n" + kept + "\nFalta o recibo do táxi.\nLigar pra Ana"),
        Selected(said: "Substitui isso por uma frase curta.", locale: "pt-BR", plan: "type \"Tudo pago.\" focused\ndone", now: "Contas\nTudo pago.\nLigar pra Ana"),
        Selected(said: "Replace this with one short sentence.", locale: "en-US", plan: "type \"All paid.\" focused\ndone", now: "Contas\nAll paid.\nLigar pra Ana"),
    ]

    @Test(arguments: selections) private func whatIsSelectedStaysUnlessTheyAskForItToChange(_ one: Selected) async throws {
        let editor = EditorOnScreen(Self.notes, corrections: .none), desk = Desk(editor, plans: [one.plan])
        editor.select(Self.kept)
        await desk.say(one.said, locale: one.locale)
        #expect(editor.text.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == one.now, "\(desk.steps) \(desk.notices)")
        editor.undo()
        #expect(editor.text == Self.notes)
    }

    // MARK: - A bar above the text

    /// The size of the letters goes to its field. A Return after it, with the focus back in the text, would erase what is selected.
    @Test(arguments: [("Aumenta a letra.", "pt-BR", "set-value @e1 \"14\"\npress return\ndone"), ("Make the font bigger.", "en-US", "set-value @e1 \"14\"\npress return\ndone"),
                      ("Aumenta a letra.", "pt-BR", "click @e1\npress cmd+a\ntype \"14\" @e1\npress return\npress return\ndone")])
    func theReturnOfABarNeverFallsInTheText(_ said: String, _ locale: String, _ plan: String) async throws {
        let size = EditorOnScreen.Field(key: "size", role: .textField, rawRole: "AXTextField", label: "Tamanho", frame: Rect(x: 10, y: 40, width: 60, height: 22), text: "12", applies: true)
        for selects in [true, false] {
            let editor = EditorOnScreen(Self.notes, others: [size]), desk = Desk(editor, plans: [plan, "done"])
            if selects { editor.select(Self.notes) }
            await desk.say(said, locale: locale, approves: true)
            #expect(editor.applied["size"] == "14", "\(desk.steps) \(editor.applied)")
            // A second one, with nothing filled before it and nothing selected, is for the text.
            guard selects || !plan.contains("return\npress return") else { continue }
            #expect(editor.text == Self.notes)
            #expect(desk.steps.contains { $0.outcome == .failed(reason: ExistingTextProtection.returnReason) }, "\(desk.steps)")
            #expect(desk.told(1)?.contains(ExistingTextProtection.returnReason) == true, "the model is told why")
        }
    }

    /// One the planner means for the text, or that nothing was filled before, goes out.
    @Test func aReturnForTheTextStillGoesOut() async throws {
        let editor = EditorOnScreen("Leite", corrections: .none), desk = Desk(editor, plans: ["press cmd+down\npress return\ntype \"Pão\" focused\ndone"])
        await desk.say("Inclui pão embaixo do leite.", approves: true)
        #expect(editor.text == "Leite\nPão", "\(desk.steps)")
    }

    // MARK: - Whole conversations

    /// Said one after another over the same field. `plans` and `texts`: what the models write, in order.
    private struct Talk: Sendable, CustomTestStringConvertible {
        var was = "", locale = "pt-BR", said: [(words: String, now: String)], plans: [String] = [], texts: [String] = []
        var testDescription: String { said.map(\.words).joined(separator: " ") }
    }
    private static let talks = [
        Talk(said: [("Escreve que a versão nova sai amanhã.", "A versão nova sai amanhã."), ("Troca amanhã por sexta.", "A versão nova sai sexta.")],
             plans: ["type \"A versão nova sai amanhã.\" focused\ndone"], texts: ["A versão nova sai sexta."]),
        Talk(said: [("Escreve: A nossa loja faz dez anos hoje.", "A nossa loja faz dez anos hoje."), ("Agora em inglês.", "Our store turns ten today."), ("Não, em português mesmo.", "A nossa loja faz dez anos hoje.")],
             texts: ["Our store turns ten today.", "A nossa loja faz dez anos hoje."]),
        Talk(said: [("Escreve: Eu te ligo de noite.", "Eu te ligo de noite."), ("Não, melhor amanhã cedo.", "Eu te ligo amanhã cedo.")], texts: ["Eu te ligo amanhã cedo."]),
        Talk(was: "Reunião de segunda\n", said: [("Escreve pauta, dois pontos, orçamento, prazo e equipe.", "Reunião de segunda\npauta: orçamento, prazo e equipe."),
                                                 ("Ih, não é equipe, é fornecedores.", "Reunião de segunda\npauta: orçamento, prazo e fornecedores.")], texts: ["pauta: orçamento, prazo e fornecedores."]),
        Talk(locale: "en-US", said: [("Write a packing list for the beach.", "Towel\nHat\nWater\nBeach chair"), ("Lose the hat.", "Towel\nWater\nBeach chair"), ("Make it shorter.", "Towel\nWater")],
             texts: ["Towel\nHat\nWater\nBeach chair", "Towel\nWater\nBeach chair", "Towel\nWater"]),
        Talk(locale: "en-US", said: [("Write: I'll call later.", "I'll call later."), ("Make it friendlier.", "I'll call you later! 😊"), ("Shorter.", "Call you later! 😊")],
             texts: ["I'll call you later! 😊", "Call you later! 😊"]),
        // The planner types what is to be added with no look at where the cursor is.
        Talk(locale: "en-US", said: [("Write a packing list for the beach.", "Towel\nHat\nWater"), ("Add sunscreen.", "Towel\nHat\nWater\nSunscreen"), ("Make it shorter.", "Towel\nSunscreen")],
             plans: ["type \"Sunscreen\" @e1\ndone"], texts: ["Towel\nHat\nWater", "Towel\nSunscreen"]),
        Talk(was: "Reunião de segunda\n", said: [("Escreve pauta, dois pontos, orçamento, prazo e equipe.", "Reunião de segunda\npauta: orçamento, prazo e equipe."),
                                                 ("Não é equipe, é fornecedores.", "Reunião de segunda\npauta: orçamento, prazo e fornecedores."),
                                                 ("Acrescenta a data.", "Reunião de segunda\npauta: orçamento, prazo e fornecedores. Dia 10.")],
             plans: ["type \"Dia 10.\" focused\ndone"], texts: ["pauta: orçamento, prazo e fornecedores."]),
        Talk(was: "Reunião de segunda\nPauta: orçamento", said: [("Troca o título pra Reunião de quarta.", "Reunião de quarta\nPauta: orçamento")], texts: ["Reunião de quarta\nPauta: orçamento"]),
        // The title is of the note, and not of the line that was dictated in it.
        Talk(was: "Reunião de segunda\n", said: [("Escreve pauta, dois pontos, orçamento.", "Reunião de segunda\npauta: orçamento."), ("Põe o título Contas de maio.", "Contas de maio\nReunião de segunda\npauta: orçamento."),
                                                 ("Troca o título pra Contas de junho.", "Contas de junho\nReunião de segunda\npauta: orçamento.")],
             texts: ["Contas de maio\nReunião de segunda\npauta: orçamento.", "Contas de junho\nReunião de segunda\npauta: orçamento."]),
        // One line of the list more, which it had already: it is still the list.
        Talk(locale: "en-US", said: [("Write a packing list for the beach.", "Sunscreen\nHat\nTowel"), ("Add sunscreen.", "Sunscreen\nHat\nTowel\nSunscreen"), ("Make it shorter.", "Sunscreen\nHat")],
             plans: ["type \"Sunscreen\" @e1\ndone"], texts: ["Sunscreen\nHat\nTowel", "Sunscreen\nHat"]),
        // A line more in a list of theirs, and in one that is not kept for what it names: what comes next is of all the list.
        Talk(was: "Leite\nPão integral\nOvos", said: [("Adiciona café.", "Leite\nPão integral\nOvos\nCafé"), ("Mais curto.", "Leite\nPão\nCafé")], plans: ["type \"Café\" focused\ndone"], texts: ["Leite\nPão\nCafé"]),
        Talk(locale: "en-US", said: [("Write a packing list for the beach.", "Sunscreen\nHat\nCash or card"), ("Add sunscreen.", "Sunscreen\nHat\nCash or card\nSunscreen"), ("Make it shorter.", "Sunscreen\nHat")],
             plans: ["type \"Sunscreen\" @e1\ndone"], texts: ["Sunscreen\nHat\nCash or card", "Sunscreen\nHat"]),
        // A sentence of its own is a text, and theirs stays.
        Talk(was: "Comprar pão", said: [("Põe aí que a Bia ligou.", "Comprar pão\nA Bia ligou agora há pouco."), ("Mais curto.", "Comprar pão\nA Bia ligou.")],
             plans: ["type \"A Bia ligou agora há pouco.\" focused\ndone"], texts: ["A Bia ligou."]),
        Talk(was: "Comprei o pão.", said: [("Põe aí que a Bia ligou.", "Comprei o pão. A Bia ligou agora há pouco."), ("Mais curto.", "Comprei o pão. A Bia ligou.")],
             plans: ["type \"A Bia ligou agora há pouco.\" focused\ndone"], texts: ["A Bia ligou."]),
        // The planner writes over it once, and what it left is what comes next.
        Talk(was: "Nossa loja faz dez anos hoje. 🎉", said: [("Traduz o texto pro inglês e deixa em maiúsculas.", "OUR STORE TURNS TEN TODAY. 🎉"), ("Mais curto.", "TEN TODAY! 🎉")],
             plans: ["set-value @e1 \"OUR STORE TURNS TEN TODAY. 🎉\"\ndone"], texts: ["TEN TODAY! 🎉"]),
    ]

    @Test(arguments: talks) private func oneTextIsLeftAtTheEndOfTheTalk(_ talk: Talk) async throws {
        let editor = EditorOnScreen(talk.was, corrections: .none), desk = Desk(editor, plans: talk.plans, texts: talk.texts)
        for (words, now) in talk.said {
            await desk.say(words, locale: talk.locale)
            // The made-up model ends what it writes with a line break.
            #expect(editor.text.trimmingCharacters(in: .newlines) == now, "\(words) \(desk.steps) \(desk.notices)")
        }
        #expect(desk.model.requests.count == talk.plans.count + talk.texts.count)
    }

    /// With the cursor in the middle of the text, it goes on there after a change before it, after it and around it.
    @Test func theCursorStaysWhereTheyWereWriting() async {
        let was = "Oi, time!\nA versão nova sai amanhã.\nAté lá."
        for (said, new, before) in [
            ("Troca oi por olá.", was.replacingOccurrences(of: "Oi", with: "Olá"), "Olá, time!\nA versão nova"), ("Troca amanhã por sexta.", was.replacingOccurrences(of: "amanhã", with: "sexta"), "Oi, time!\nA versão nova"),
        ] {
            let editor = EditorOnScreen(was), desk = Desk(editor, texts: [new])
            editor.select("nova")
            _ = try? await editor.execute(.press(KeyCombo(key: "right")))
            await desk.say(said)
            #expect(editor.text == new && editor.beforeTheCursor == before, "\(said)")
        }
    }

    /// Changed by hand since it was dictated, it is all theirs: the words are of what the field holds now.
    @Test func whatTheyChangedByHandIsWhatIsRead() async throws {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: ["Prezados, a nova versão será lançada amanhã às dez."])
        await desk.say("Escreve: que a versão nova sai amanhã.")
        editor.change { $0.replacingOccurrences(of: "amanhã", with: "amanhã às dez") }
        await desk.say("Mais formal.")
        #expect(editor.text == "Prezados, a nova versão será lançada amanhã às dez.", "\(desk.steps)")
        #expect(try #require(desk.told(0)).contains("A versão nova sai amanhã às dez."))
    }

    /// "Chama de Viagem": the name goes in the field of the name, and not the order.
    @Test(arguments: [("Chama de Viagem.", "Chama de Viagem", "Viagem", "pt-BR"), ("Call it Trip.", "Call it Trip", "Trip", "en-US")])
    func theNameIsTypedAndNotTheOrder(_ said: String, _ typed: String, _ name: String, _ locale: String) async {
        let field = EditorOnScreen.Field(key: "name", role: .textField, rawRole: "AXTextField", label: "Nome", frame: Rect(x: 10, y: 40, width: 200, height: 22), text: "pasta sem título", applies: true)
        let editor = EditorOnScreen(others: [field]), desk = Desk(editor, plans: ["press cmd+a\ntype \"\(typed)\" focused\npress return\ndone"])
        editor.focus(on: "name")
        await desk.say(said, locale: locale, approves: true)
        #expect(editor.applied["name"] == name, "\(desk.steps) \(editor.applied)")
    }
}
