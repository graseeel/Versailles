import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let poem = "O mar acorda cedo\ne chama a lua"
/// As it is typed: what the model writes ends its last line.
private let written = poem + "\n"

/// What is asked right after a new item, or after words kept in a place, knows whose words are there and which item they are in.
@Suite("After a new item, and after words kept in a place")
struct NewItemAndItsTextTests {
    private static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 4_106)

    private static func editor(_ text: String = "") -> EditorOnScreen { EditorOnScreen(text, corrections: .none, app: notes) }
    private static func room(front: String = "Ardia", plans: [String] = [], texts: [String] = [poem]) -> ItemRoom {
        let apps = [ItemMac.browser, ItemMac.notes]
        return ItemRoom(ItemMac(front: front, apps), installed: apps, plans: plans, texts: texts)
    }
    private static func lines(_ texts: String...) -> [String] {
        texts.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }.filter { !$0.isEmpty }
    }

    // MARK: - The person's own words

    struct Dictated: Sendable, CustomTestStringConvertible {
        var said: String, kept: String, asked: String, half: String, locale = "pt-BR"
        var testDescription: String { said + " | " + asked }
    }
    private static let list = "comprar pão, leite, ovos e café"
    static let dictated = [
        Dictated(said: "Anota nas notas: \(list)", kept: list, asked: "Em inglês.", half: "buy bread"),
        Dictated(said: "Anota nas notas: \(list)", kept: list, asked: "Corrige.", half: "comprar pão"),
        Dictated(said: "Escreve nas notas: \(list)", kept: list, asked: "Mais formal.", half: "comprar pão"),
        Dictated(said: "Write this down in my notes: buy bread, milk, eggs and coffee", kept: "buy bread, milk, eggs and coffee", asked: "Translate it into Portuguese.",
                 half: "comprar pão", locale: "en-US"),
    ]

    /// Words kept where they were said to go are the person's, as those of "anota comprar pão" are: no version of them that leaves some out is
    /// typed, and they are told.
    @Test(arguments: dictated) func whatTheyKeepInAPlaceLosesNothing(_ talk: Dictated) async {
        for before in ["", "Mercado"] {
            let editor = Self.editor(before), desk = Desk(editor, texts: [talk.half, talk.half])
            await desk.say(talk.said, locale: talk.locale)
            #expect(Self.lines(editor.text) == Self.lines(before, talk.kept))
            await desk.say(talk.asked, locale: talk.locale)
            #expect(Self.lines(editor.text) == Self.lines(before, talk.kept))
            #expect(desk.model.requests.count == 2 && desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
        }
    }

    /// "Mais curto" asks to lose some: the model is told whose text it is, and that only what was asked changes.
    @Test(arguments: [
        ("Anota nas notas: \(list)", "Mais curto.", "pão, leite, ovos, café", "o texto é da pessoa", "pt-BR"),
        ("Write this down in my notes: buy bread, milk, eggs and coffee", "Make it shorter.", "bread, milk, eggs, coffee", "the text is the person's", "en-US"),
    ]) func shorterIsAskedOfTheirText(said: String, asked: String, short: String, told: String, locale: String) async throws {
        let editor = Self.editor("Mercado"), desk = Desk(editor, texts: [short])
        await desk.say(said, locale: locale)
        await desk.say(asked, locale: locale)
        #expect(try #require(desk.told(0)).contains(told))
        #expect(Self.lines(editor.text) == ["Mercado", short])
    }

    /// The same in a note made for them, and with the words in its title: what nobody can read back is not written over.
    @Test(arguments: [
        ("Anota nas notas: \(list)", list, "Mais curto.", "comprar pão", "pt-BR"), ("Cria uma nota chamada Pão e leite", "Pão e leite", "Mais curto.", "Pão", "pt-BR"),
        ("Write this down in my notes: buy bread, milk and eggs", "buy bread, milk and eggs", "Make it shorter.", "buy bread", "en-US"),
        ("Create a note called Bread and milk", "Bread and milk", "Make it shorter.", "Bread", "en-US"),
    ]) func norInANewNote(said: String, kept: String, asked: String, half: String, locale: String) async {
        for front in ["Ardia", "Notas"] {
            let room = Self.room(front: front, plans: ["done"], texts: [half, half])
            await room.say(said, locale: locale)
            #expect(room.mac.pages("Notas") == [ItemMac.oldNote, kept], "\(room.mac.done) \(room.lines)")
            await room.say(asked, locale: locale)
            #expect(room.mac.pages("Notas") == [ItemMac.oldNote, kept] && room.textsAsked == 0, "\(room.mac.done) \(room.lines)")
        }
    }

    /// Words that only got to the pill, when no new note came, are as much theirs: all of them go where they say next, whatever they say, and
    /// stay whole there. The poem before them is not what goes.
    @Test(arguments: [
        (["Anota nas notas: quem leva o bolo?"], "quem leva o bolo?", "Escreve nas notas.", "Mais curto.", "pt-BR"),
        (["cria uma nota", "e digita", "comprar pão"], "comprar pão", "Escreve isso nas notas.", "Mais curto.", "pt-BR"),
        (["Write this down in my notes: who brings the cake?"], "who brings the cake?", "Write it in my notes.", "Make it shorter.", "en-US"),
    ]) func whatOnlyGotToThePillIsTheirsToo(said: [String], kept: String, put: String, asked: String, locale: String) async {
        var notes = ItemMac.notes
        notes.making = .nothing
        let apps = [ItemMac.browser, notes], room = ItemRoom(ItemMac(front: "Ardia", apps), installed: apps, plans: ["answer \"O mar acorda cedo\"", "done"], texts: ["bolo", "bolo"])
        await room.say(locale == "pt-BR" ? "Escreve um poema sobre o mar." : "Write a poem about the sea.", locale: locale)
        await room.hold(said, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote], "\(room.mac.done) \(room.lines)")
        #expect(await room.shown().last?.contains(kept) == true, "\(room.mac.done) \(room.lines)")
        room.mac.change("Notas") { $0.making = .page() }
        await room.say(put, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, kept], "\(room.mac.done) \(room.lines)")
        await room.say(asked, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, kept], "\(room.mac.done) \(room.lines)")
    }

    /// What they dictate next, in that note, is on a line of its own, as it is after a text of the assistant's.
    @Test(arguments: [
        ("Anota nas notas: comprar pão", "Digita: queijo", "comprar pão\nqueijo", "pt-BR"), ("Cria uma nota chamada Compras", "Digita: queijo", "Compras\nqueijo", "pt-BR"),
        ("Write this down in my notes: buy bread", "Type: cheese", "buy bread\ncheese", "en-US"),
    ]) func theNextLineIsAnother(first: String, next: String, note: String, locale: String) async {
        let room = Self.room()
        await room.say(first, locale: locale)
        await room.say(next, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, note], "\(room.mac.done) \(room.lines)")
    }

    /// Below a poem of the assistant's, their line is no part of it: "mais curto" is of the line, and the poem stays.
    @Test(arguments: [
        ("Escreve um poema.", "Anota nas notas: ligar pra Ana amanhã de manhã", "ligar pra Ana amanhã de manhã", "Mais curto.", "ligar pra Ana amanhã", "pt-BR"),
        ("Write a poem.", "Write this down in my notes: call Ana tomorrow morning", "call Ana tomorrow morning", "Make it shorter.", "call Ana tomorrow", "en-US"),
    ]) func theirLineIsNoPartOfThePoemAboveIt(first: String, said: String, kept: String, asked: String, short: String, locale: String) async throws {
        let editor = Self.editor(), desk = Desk(editor, texts: [poem, short, short])
        await desk.say(first, locale: locale)
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(poem, kept))
        await desk.say(asked, locale: locale)
        #expect(Self.lines(editor.text).starts(with: Self.lines(poem)), "\(editor.text)")
        #expect(try #require(desk.told(1)).contains("chama a lua") == false)
    }

    /// What the assistant wrote and then put in the notes is still its own: "mais curto" takes the place of it, with nothing to guard.
    @Test func whatItWroteItselfIsStillItsOwn() async {
        let room = Self.room(plans: [#"answer "O mar acorda cedo\ne chama a lua""#], texts: ["O mar acorda"])
        await room.say("Escreve um poema.")
        await room.say("Escreve nas notas.")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, poem], "\(room.mac.done) \(room.lines)")
        await room.say("Mais curto.")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, "O mar acorda"], "\(room.mac.done) \(room.lines)")
    }

    // MARK: - One more

    struct Another: Sendable, CustomTestStringConvertible {
        var first: String, said: String, whole: String, locale = "pt-BR"
        var testDescription: String { first + " | " + said }
    }
    /// The verb tells it: an item is created or opened, and a text is made or written.
    static let others = [
        Another(first: "Cria uma nota com um poema sobre o mar", said: "Cria outra.", whole: "Cria outra nota."),
        Another(first: "Cria uma nota com um poema sobre o mar", said: "Versailles, abre mais uma, por favor.", whole: "Abre outra nota."),
        Another(first: "Cria uma nota com um poema sobre o mar", said: "Cria uma nova.", whole: "Cria outra nota."),
        Another(first: "Anota nas notas: comprar pão", said: "Cria outra.", whole: "Cria outra nota."),
        Another(first: "Escreve um poema sobre o mar nas notas", said: "Agora cria outra", whole: "Cria outra nota."),
        Another(first: "Cria uma nota", said: "Cria outra.", whole: "Cria outra nota."),
        Another(first: "Create a note with a poem about the sea", said: "Create another one.", whole: "Create another note.", locale: "en-US"),
        Another(first: "Create a note with a poem about the sea", said: "New one, please.", whole: "Create another note.", locale: "en-US"),
        Another(first: "Write a poem about the sea in Notes", said: "Open a new one", whole: "Open another note.", locale: "en-US"),
    ]

    /// "Cria outra", with the new note still in front, makes another as "cria outra nota" does, and nothing more goes in the one there is.
    @Test(arguments: others, ["Ardia", "Notas"]) func oneMoreIsAnotherItem(_ talk: Another, front: String) async {
        var left: [[String]] = []
        for said in [talk.said, talk.whole] {
            let room = Self.room(front: front, plans: ["done"], texts: [poem, "Outro texto"])
            await room.say(talk.first, locale: talk.locale)
            let texts = room.textsAsked, first = room.mac.pages("Notas")
            await room.say(said, locale: talk.locale)
            #expect(room.mac.pages("Notas") == first + [""], "\(said): \(room.mac.done) \(room.lines)")
            #expect(room.textsAsked == texts && room.plansAsked == 0)
            // And another after that.
            await room.say(said, locale: talk.locale)
            #expect(room.mac.pages("Notas") == first + ["", ""], "\(said): \(room.mac.done) \(room.lines)")
            left.append(room.mac.done)
        }
        #expect(left[0] == left[1])
    }

    /// Between the two, "mais curto" is of the text in it.
    @Test func afterItsTextWasChangedToo() async {
        let room = Self.room(texts: [poem, "O mar acorda", "Outro texto"])
        for said in ["Cria uma nota com um poema sobre o mar", "Mais curto.", "Cria outra."] { await room.say(said) }
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, "O mar acorda\n", ""], "\(room.mac.done) \(room.lines)")
    }

    /// Another poem, when the words are of the text, or of something the note is not; and with no item before, nothing is made.
    @Test(arguments: [
        ("Cria uma nota com um poema sobre o mar", "Faz outra."), ("Cria uma nota com um poema sobre o mar", "Escreve outra."), ("Cria uma nota com um poema sobre o mar", "Mais uma."),
        ("Cria uma nota com um poema sobre o mar", "Cria outro."), ("Create a note with a poem about the sea", "Make another one."), ("Create a note with a poem about the sea", "Another one."),
    ]) func anotherTextIsNoItem(first: String, said: String) async {
        let room = Self.room(plans: ["done"], texts: [poem, "Outro texto"]), locale = first.hasPrefix("Create") ? "en-US" : "pt-BR"
        await room.say(first, locale: locale)
        await room.say(said, locale: locale)
        #expect(room.mac.pages("Notas").count == 2 && room.mac.pages("Notas").last?.contains("Outro texto") == true, "\(room.mac.done) \(room.lines)")
    }

    // MARK: - What one request leaves for the next

    /// Stopped once it was known that the application makes no such item, and before the model was told: the next request is not told of it, and
    /// makes its page.
    @Test(arguments: [
        ("Abre as Notas e cria uma planilha", "Abre as Notas e escreve um poema sobre o mar", "pt-BR"),
        ("Open Notes and create a spreadsheet", "Open Notes and write a poem about the sea", "en-US"),
    ]) func whatAnApplicationLacksIsForgottenWithItsRequest(stopped: String, next: String, locale: String) async {
        let room = Self.room(plans: ["done"]), coordinator = room.coordinator
        room.mac.whileReading = { mac in
            guard mac.done == ["abre Notas"], mac.menusAsked.contains("Notas") else { return }
            mac.whileReading = nil
            await coordinator.interrupt(source: .escapeKey)
        }
        await room.say(stopped, locale: locale)
        #expect(room.mac.whileReading == nil && room.model.requests.isEmpty, "\(room.lines)")
        await room.say(next, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, written], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked == 0)
    }

    // MARK: - An item with the text there is

    private static let answer = "O mar é a água salgada que cobre a maior parte da Terra e que junta todos os continentes. Ele guarda calor, move as chuvas e dá casa a "
        + "milhões de seres. As marés sobem e descem duas vezes por dia, puxadas pela Lua e pelo Sol."

    /// What the app asked after an answer is no text. The answer goes whole to a note of its own, with no model, and the one they had stays.
    @Test(arguments: [
        (["O que é o mar?", "Divide por 3.", "Põe isso nas notas."], "Divide por 3 o quê?", "pt-BR"),
        (["What is the sea?", "Divide by 3.", "Put that in the notes."], "Divide what by 3?", "en-US"),
    ], ["Ardia", "Notas"]) func theAnswerBeforeAQuestionGetsItsOwnNote(_ talk: (said: [String], question: String, locale: String), front: String) async {
        let room = Self.room(front: front, plans: ["answer \"\(Self.answer)\"", "ask \"\(talk.question)\"", "done"])
        for text in talk.said { await room.say(text, locale: talk.locale) }
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, Self.answer], "\(room.mac.done) \(room.lines)")
        #expect(room.plansAsked == 2 && room.textsAsked == 0, "\(room.lines)")
    }

    /// "Isso" is the last answer or the last text, whole, as in "põe isso nas notas": no model tells it again from the beginning it was given.
    @Test(arguments: [
        ("O que é o mar?", answer, "Cria uma nota com isso.", "pt-BR"), ("Escreve um poema sobre o mar.", poem, "Abre uma nota nova com esse poema, por favor.", "pt-BR"),
        ("Escreve um poema sobre o mar.", poem, "Cria um documento com isso.", "pt-BR"), ("What is the sea?", answer, "Create a note with that.", "en-US"),
        ("Write a poem about the sea.", poem, "Make a new note with this poem.", "en-US"),
    ], ["Ardia", "Notas"]) func anItemWithThatHoldsAllOfIt(_ talk: (first: String, told: String, said: String, locale: String), front: String) async {
        var notes = ItemMac.notes
        notes.cursor = 0
        let pages = ItemMac.editor("Pages", "com.apple.Pages", pid: 512, menu: "Novo…"), apps = [ItemMac.browser, notes, pages]
        let room = ItemRoom(ItemMac(front: front, apps), installed: apps, plans: ["answer \"\(talk.told.replacingOccurrences(of: "\n", with: "\\n"))\"", "done"], texts: ["Outro texto"])
        // Shown, and typed nowhere.
        if front == "Notas" { room.mac.change("Notas") { $0.cursor = nil } }
        await room.say(talk.first, locale: talk.locale)
        if front == "Notas" { room.mac.change("Notas") { $0.cursor = 0 } }
        let asked = room.model.requests.count
        #expect(room.mac.done.isEmpty && asked == 1, "\(room.mac.done) \(room.lines)")
        await room.say(talk.said, locale: talk.locale)
        let isADocument = talk.said.contains("documento")
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote] + (isADocument ? [] : [talk.told]), "\(room.mac.done) \(room.lines)")
        #expect(room.mac.pages("Pages") == (isADocument ? [talk.told] : []), "\(room.mac.done) \(room.lines)")
        #expect(room.model.requests.count == asked)
    }

    /// With nothing for "isso" to be, after what the app could not do, and of what the screen shows, the model that sees it is asked.
    @Test(arguments: [(nil, "Cria uma nota com isso."), (#"cannot "Não consigo ver isso""#, "Cria uma nota com isso."), (#"answer "O mar acorda cedo""#, "Cria uma nota com essa página.")] as [(String?, String)])
    func thatWithNoTextIsForTheModel(first: String?, said: String) async {
        let room = Self.room(plans: [first].compactMap { $0 } + ["done"])
        if first != nil { await room.say("Escreve um poema sobre o mar.") }
        let asked = room.model.requests.count
        await room.say(said)
        #expect(room.model.requests.count > asked && room.mac.pages("Notas") == [ItemMac.oldNote], "\(room.mac.done) \(room.lines)")
    }

    // MARK: - A text made from the page

    /// What the model types for the notes: first where the application opened, and then in a new one.
    private static let plans = ["open \"Notas\"\ntype \"Resumo\" focused\ndone", "press cmd+n\ntype \"Resumo\" focused\ndone", "done"]

    /// Only the model reads the page, and what it writes for the notes is a new one: never the one they open on.
    @Test(arguments: [
        ("Resume essa página nas notas.", "pt-BR"), ("Escreve um resumo dessa página nas notas.", "pt-BR"), ("Põe um resumo desse artigo nas notas.", "pt-BR"),
        ("Summarize this page in my notes.", "en-US"), ("Write a summary of this page in Notes.", "en-US"),
        ("Cria outra nota com o resumo desta página.", "pt-BR"), ("Create another note with a summary of this page.", "en-US"),
    ]) func aTextMadeFromThePageIsANewNote(said: String, locale: String) async {
        var notes = ItemMac.notes
        notes.cursor = 0
        let apps = [ItemMac.browser, notes], room = ItemRoom(ItemMac(front: "Ardia", apps), installed: apps, plans: Self.plans)
        await room.say(said, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote, "Resumo"], "\(room.mac.done) \(room.lines)")
    }

    /// Of the note that is there, or with the person writing in one: that one.
    @Test(arguments: [("Resume a nota que está aberta nas notas.", "Ardia", "pt-BR"), ("Resume essa página nas notas.", "Notas", "pt-BR"), ("Summarize the note that is open in Notes.", "Ardia", "en-US")])
    func ofTheNoteThatIsThere(said: String, front: String, locale: String) async {
        var notes = ItemMac.notes
        notes.cursor = 0
        let apps = [ItemMac.browser, notes], room = ItemRoom(ItemMac(front: front, apps), installed: apps, plans: Self.plans)
        await room.say(said, locale: locale)
        #expect(room.mac.pages("Notas") == [ItemMac.oldNote + "Resumo"], "\(room.mac.done) \(room.lines)")
    }
}
