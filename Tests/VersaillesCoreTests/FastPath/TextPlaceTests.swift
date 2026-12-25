import Foundation
import Testing
@testable import VersaillesCore

/// "Escreve um poema nas notas": a new item in the application the words name.
@Suite("A text for a place said by name")
struct TextPlaceTests {
    private let engine = FastPathEngine(appResolver: MacWithItemApps(), system: .mac)

    private func place(_ text: String) -> TextPlace? { engine.textPlace(in: text) }

    @Test("A text to be written there", arguments: [
        ("Cria um poema pra mim nas notas.", "com.apple.Notes", "Cria um poema pra mim"),
        ("escreve um poema nas notas", "com.apple.Notes", "escreve um poema"),
        ("Versailles, faz uma lista de compras no bloco de notas", "com.apple.Notes", "faz uma lista de compras"),
        ("nas minhas notas, escreve uma carta curta", "com.apple.Notes", "escreve uma carta curta"),
        ("Escreve no aplicativo de notas um poema sobre o vento", "com.apple.Notes", "Escreve um poema sobre o vento"),
        ("escreve uma carta curta no Word", "com.microsoft.Word", "escreve uma carta curta"),
        ("Write a poem in Notes", "com.apple.Notes", "Write a poem"),
        ("make a shopping list in my notes", "com.apple.Notes", "make a shopping list"),
        ("write a short letter in Pages, please", "com.apple.Pages", "write a short letter"),
        ("anota nas notas uma lista de presentes", "com.apple.Notes", "anota uma lista de presentes"),
    ])
    func written(_ text: String, _ bundleID: String, _ asked: String) {
        let place = place(text)
        #expect(place?.application?.bundleID == bundleID, "\(text): \(String(describing: place))")
        #expect(place?.content == .toWrite(asked), "\(text): \(String(describing: place?.content))")
        #expect(place?.title == nil, "\(text)")
    }

    @Test("An application said by what it is for is called as the others are", arguments: [
        ("escreve um poema no app de notas", "notas"), ("escreve um poema no aplicativo de notas", "notas"), ("write a poem in the notes app", "notes"),
        ("escreve um poema no bloco de notas", "bloco de notas"), ("escreve um poema no Word", "word"),
    ])
    func called(_ text: String, _ name: String) {
        #expect(place(text)?.name == name, "\(text): \(String(describing: place(text)))")
    }

    @Test("Words to be kept as they were said", arguments: [
        ("anota nas notas: comprar pão", "comprar pão"), ("Anota comprar pão nas notas.", "comprar pão"),
        ("anota nas notas que a chave ficou na gaveta", "a chave ficou na gaveta"),
        ("escreve nas notas: comprar pão. Ligar para a loja.", "comprar pão. Ligar para a loja."),
        ("write this down in my notes: call the bank", "call the bank"),
    ])
    func kept(_ text: String, _ words: String) {
        #expect(place(text)?.content == .words(words), "\(text): \(String(describing: place(text)))")
        #expect(place(text)?.application?.bundleID == "com.apple.Notes", "\(text)")
    }

    @Test("The text there already is", arguments: ["escreva nas notas", "põe isso nas notas", "put it in my notes", "escreve isso nas notas", "write it in my notes"])
    func theLastText(_ text: String) {
        #expect(place(text)?.content == .lastText, "\(text): \(String(describing: place(text)))")
    }

    @Test("A title said with it goes on the first line", arguments: [
        ("escreve um poema nas notas com o título Mar", "Mar", "escreve um poema"),
        ("escreve um poema com o título Mar nas notas", "Mar", "escreve um poema"),
        ("escreve nas notas uma lista chamada Feira", "Feira", "escreve uma lista"),
        ("write a poem titled Tides in Notes", "Tides", "write a poem"),
    ])
    func titled(_ text: String, _ title: String, _ asked: String) {
        #expect(place(text)?.title == title, "\(text): \(String(describing: place(text)))")
        #expect(place(text)?.content == .toWrite(asked), "\(text): \(String(describing: place(text)?.content))")
    }

    @Test("The name of what the text is about is no title", arguments: [
        ("escreve nas notas um poema sobre uma gata chamada Lua", "escreve um poema sobre uma gata chamada Lua"),
        ("escreve um poema para uma gata de nome Lua nas notas", "escreve um poema para uma gata de nome Lua"),
        ("escreve nas notas uma lista com nome e telefone", "escreve uma lista com nome e telefone"),
        ("write a poem about a cat named Moon in my notes", "write a poem about a cat named Moon"),
    ])
    func somethingCalled(_ text: String, _ asked: String) {
        #expect(place(text)?.content == .toWrite(asked), "\(text): \(String(describing: place(text)?.content))")
        #expect(place(text)?.title == nil, "\(text)")
    }

    @Test("A document of any application")
    func anyDocument() {
        let place = place("escreve uma carta curta num documento")
        #expect(place?.kind == .document && place?.application == nil && place?.content == .toWrite("escreve uma carta curta"))
    }

    @Test("What is open, one that exists, what needs the screen, and other things", arguments: [
        "escreve um poema", "escreve um poema aqui", "escreve um poema nessa nota", "escreve um poema na nota", "escreve nesta nota um poema",
        "escreve um poema nas notas da reunião", "escreve nas notas de rodapé", "escreve um resumo desta página nas notas",
        "escreve um poema no quadro", "escreve um poema na cozinha", "o que tem nas notas?", "abre as notas", "apaga o poema nas notas",
        "escreve um poema nas notas e manda para a Ana", "write a poem in this note", "write a summary of this page in Notes",
        "ele tirou dez nas notas", "tá anotado nas notas", "cria uma nota nas notas",
        // The place goes on: another thing, or a note that exists.
        "escreve um poema nas notas de rodapé", "escreve um poema nas notas musicais", "write a poem in notes form",
        "anota nas notas da reunião que o prazo mudou", "write down in the notes of the meeting that it moved",
        // Nothing to keep.
        "anota tudo nas notas", "anota nas notas isso", "note down everything in my notes",
    ])
    func none(_ text: String) {
        #expect(place(text) == nil, "\(text): \(String(describing: place(text)))")
    }

    @Test("An item asked for with the text there is", arguments: [
        ("Cria uma nota com isso.", .note), ("Versailles, abre uma nota nova com esse poema, por favor", .note), ("faz um documento com esse texto", .document),
        ("Create a note with that", .note), ("new note with this", .note), ("make a new document with this text", .document), ("Agora cria um arquivo de texto com a resposta", .file),
    ] as [(String, NewItemKind)])
    func anItemWithThat(_ text: String, _ kind: NewItemKind) {
        let place = place(text)
        #expect(place?.kind == kind && place?.content == .lastText && place?.asPut != nil && place?.title == nil, "\(text): \(String(describing: place))")
    }

    @Test("Of the screen, with more to it, of an item that holds no text, or of one that exists", arguments: [
        "cria uma nota com essa página", "cria uma nota com isso e manda para a Ana", "cria uma nota com isso resumido", "cria uma nota com pão e leite", "cria uma nota chamada Mar com isso", "cria uma nota com o título", "create a note with the title",
        "cria uma planilha com isso", "cria uma mensagem com isso", "abre a nota com isso", "abre uma nota com isso", "uma nota com isso", "create a note with this page", "open the note with that",
    ])
    func noItemWithThat(_ text: String) {
        #expect(place(text) == nil, "\(text): \(String(describing: place(text)))")
    }

    @Test("A text made from what is on the screen", arguments: [
        ("Resume essa página nas notas.", .note), ("Versailles, escreve um resumo dessa página nas notas, por favor", .note), ("nas notas, faz uma lista do que tem nesse site", .note),
        ("põe um resumo desse artigo no bloco de notas", .note), ("salva um resumo da página nas notas", .note), ("traduz esse artigo num documento", .document), ("resume isso nas notas", .note),
        ("Summarize this page in my notes", .note), ("write a summary of this article in Notes", .note), ("put a summary of that in a document", .document),
    ] as [(String, NewItemKind)])
    func madeFromTheScreen(_ text: String, _ kind: NewItemKind) {
        #expect(engine.placeForWhatIsShown(in: text)?.kind == kind, "\(text): \(String(describing: engine.placeForWhatIsShown(in: text)))")
    }

    @Test("Of what is in the place itself, or only looked for or shown there", arguments: [
        "resume a nota que está aberta nas notas", "resume essa nota nas notas", "resume o que está nas notas", "faz um resumo do que está escrito nas notas", "resume minhas notas", "resume essa página",
        "procura essa página nas notas", "abre essa página nas notas", "põe isso nas notas", "escreve isso nas notas", "escreve um poema nas notas", "corrige esse texto nas notas",
        "summarize the note that is open in Notes", "summarize what is in my notes", "find this page in my notes", "put it in my notes",
    ])
    func notMadeFromTheScreen(_ text: String) {
        #expect(engine.placeForWhatIsShown(in: text) == nil, "\(text): \(String(describing: engine.placeForWhatIsShown(in: text)))")
    }

    @Test("Sticky Notes is a notes keeper only on Windows")
    func stickyNotesOnlyOnWindows() {
        for name in ["notas autoadesivas", "sticky notes"] {
            #expect(ItemApplications.kind(keptIn: name, on: .mac) == nil, "\(name)")
            #expect(ItemApplications.kind(keptIn: name, on: .windows) == .note, "\(name)")
        }
        let macApps = MacWithItemApps(apps: MacWithItemApps.all + [
            FastPathApplication(displayName: "Notas Autoadesivas", bundleID: "com.apple.Stickies"),
        ])
        let macEngine = FastPathEngine(appResolver: macApps, system: .mac)
        for text in [
            "escreve um poema nas notas autoadesivas",
            "anota comprar pão nas notas autoadesivas",
            "escreve nas notas autoadesivas: comprar pão",
            "write this down in sticky notes: buy bread",
        ] {
            #expect(macEngine.textPlace(in: text) == nil, "\(text)")
        }
        let windowsApps = MacWithItemApps(apps: [
            FastPathApplication(displayName: "Sticky Notes", bundleID: "microsoft.notes.exe"),
        ])
        let windowsEngine = FastPathEngine(appResolver: windowsApps, system: .windows)
        for text in [
            "escreve um poema nas notas autoadesivas",
            "anota nas notas autoadesivas: comprar pão",
            "anota comprar pão nas notas autoadesivas",
            "write this down in sticky notes: buy bread",
        ] {
            let found = windowsEngine.textPlace(in: text)
            #expect(found?.kind == .note && found?.application?.bundleID == "microsoft.notes.exe", "\(text): \(String(describing: found))")
        }
    }

    @Test("With none installed, the kind is known and no application is named")
    func nothingInstalled() {
        let place = FastPathEngine(appResolver: MacWithItemApps(apps: []), system: .mac).textPlace(in: "escreve um poema nas notas")
        #expect(place?.kind == .note && place?.application == nil)
        // Without one that makes notes, another one that does serves "nas notas".
        let bear = MacWithItemApps.all.filter { $0.bundleID == "net.shinyfrog.bear" }
        #expect(FastPathEngine(appResolver: MacWithItemApps(apps: bear), system: .mac).textPlace(in: "escreve um poema nas notas")?.application?.displayName == "Bear")
    }
}

/// What a new item is filled with, when the words alone do not say it.
@Suite("Requests that point at the screen")
struct PointsAtTheScreenTests {
    @Test("What it is made from has to be read", arguments: [
        "escreve um resumo desta página", "escreve uma lista com isso", "escreve um resumo da reunião", "escreve o que está na tela", "escreve um resumo do texto",
        "write a summary of this page", "write a list of the meetings", "write what is on the screen", "write a summary of the text",
    ])
    func points(_ request: String) { #expect(WritingRequest.pointsAtTheScreen(request), "\(request)") }

    @Test("The words are enough", arguments: [
        "escreve um poema curto sobre o mar", "escreve uma carta para o João", "escreve uma lista de compras com arroz e feijão", "escreve um texto sobre o futebol",
        "write a short poem about the sea", "write a letter to John", "write a shopping list with rice and beans", "write a text about football",
    ])
    func saysItAll(_ request: String) { #expect(!WritingRequest.pointsAtTheScreen(request), "\(request)") }
}

/// The title and the place of a new item, wherever they are said.
@Suite("Title and place of a new item")
struct NewItemTitleAndPlaceTests {
    private let engine = FastPathEngine(appResolver: MacWithItemApps(), system: .mac)
    private let cmdN = try! KeyCombo(key: "n", modifiers: [.command])

    private func evaluate(_ text: String) -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test("Every way to say a title", arguments: [
        "cria uma nota chamada viagem", "cria uma nota com o título viagem", "cria uma nota com título viagem", "cria uma nota intitulada viagem",
        "cria uma nota de nome viagem", "create a note titled viagem", "create a note called viagem", "create a note named viagem",
    ])
    func titles(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.actions == [.press(cmdN)], "\(text): \(decision.actions)")
        #expect(decision.directWriteTitle == "Viagem", "\(text): \(decision.directWriteTitle ?? "nil")")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder).map(DirectWriteRequest.isTitleOnly) == true, "\(text)")
    }

    @Test("A title may hold an \"e\", and stops where another step starts")
    func joinedTitles() {
        #expect(evaluate("cria uma nota chamada pão e leite").directWriteTitle == "Pão e leite")
        #expect(evaluate("create a note called bread and milk").directWriteTitle == "Bread and milk")
        for text in ["cria uma nota chamada pão e leite e escreve um poema sobre a feira", "cria uma nota chamada pão e leite com um poema sobre a feira"] {
            let decision = evaluate(text)
            #expect(decision.directWriteTitle == "Pão e leite", "\(text): \(decision.directWriteTitle ?? "nil")")
            #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder)?.contains("um poema sobre a feira") == true, "\(text)")
        }
        #expect(evaluate("cria uma nota chamada Compras e escreve uma lista de frutas").directWriteTitle == "Compras")
    }

    @Test("The place, before or after the title", arguments: [
        "cria uma nota nas notas com o título viagem", "cria uma nota com o título viagem nas notas", "nas notas, cria uma nota com o título viagem",
        "cria uma nota chamada viagem no bloco de notas", "create a note called viagem in Notes",
    ])
    func titleAndPlace(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)], "\(text): \(decision.actions)")
        #expect(decision.directWriteTitle == "Viagem", "\(text): \(decision.directWriteTitle ?? "nil")")
    }

    @Test("An application that makes no such item is part of the title")
    func aNameInTheTitle() {
        let decision = evaluate("cria uma nota chamada novidades no Word")
        #expect(decision.actions == [.press(cmdN)] && decision.directWriteTitle == "Novidades no Word", "\(decision)")
    }

    @Test("The text said with the item is another step", arguments: [
        ("cria uma nota com um poema sobre o mar", "um poema sobre o mar"), ("create a note with a poem about the sea", "a poem about the sea"),
        ("abre o Notas e cria uma nota com uma lista de frutas", "uma lista de frutas"),
    ])
    func withAText(_ text: String, _ asked: String) {
        let decision = evaluate(text)
        #expect(decision.actions.last == .press(cmdN), "\(text): \(decision.actions)")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder)?.hasSuffix(asked) == true, "\(text): \(decision.remainder ?? "nil")")
    }

    @Test("What has to be read first, and what is no text, are not written blind", arguments: [
        "cria uma nota com um resumo desta página", "cria uma nota com a foto de ontem", "cria uma nota com a Ana",
    ])
    func notAText(_ text: String) {
        #expect(!evaluate(text).actions.contains(.press(cmdN)), "\(text)")
    }

    @Test("The kinds said with \"de texto\"")
    func kindsOfText() {
        #expect(evaluate("cria um documento de texto").actionItemKinds == [.document])
        #expect(evaluate("cria um arquivo de texto").actionItemKinds == [.file])
        #expect(evaluate("create a text file").actionItemKinds == [.file])
    }
}

/// What people say to each other near an open microphone asks for no note.
@Suite("Notes and lists people talk about")
struct NoteTalkTests {
    static let talk = [
        "fiz uma nota de dez reais", "tirei nota boa", "cria uma lista aí, amor", "ela tirou nota boa nas notas", "me dá uma nota de vinte",
        "as notas saíram ontem", "a professora escreveu nas notas dele", "põe na lista do mercado, amor", "viu a nota que ele tirou",
        "he took a lot of notes", "I got a good note from the teacher", "the notes are on the fridge",
    ]

    @Test("The open microphone lets none through", arguments: NoteTalkTests.talk)
    func ignored(_ text: String) {
        #expect(!OpenMicrophoneFilterTests.passes(text), "\(text)")
    }

    @Test("None of it asks for a text somewhere, nor for a new item", arguments: NoteTalkTests.talk)
    func asksForNothing(_ text: String) {
        #expect(FastPathEngine(appResolver: MacWithItemApps(), system: .mac).textPlace(in: text) == nil, "\(text)")
        #expect(NewItemKind.requested(in: text) == nil, "\(text)")
    }
}
