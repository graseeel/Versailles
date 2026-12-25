import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Volta como estava" is of the text that was changed: another note, conversation or tab of the same application is not touched, whatever
/// words it has, and what is there goes back in one piece.
@Suite("A text goes back only where it was")
struct OnlyWhereItWasTests {
    private typealias Scene = EditorOnScreen.Scene
    private static let friday = "Reunião na sexta às dez, levar o relatório.", monday = "Reunião na segunda às dez, levar o relatório."

    // MARK: - Another one

    /// Another note, in the same window: it has the word that was changed, and stays as it is. The first one still goes back.
    @Test(arguments: ["Dentista na segunda às 15h.", "Segunda: reunião com o Léo às dez.\nTerça: levar o carro.", "segunda", "arroz\nsegunda\nfeijão"])
    func anotherNoteStays(_ other: String) async {
        let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.monday])
        await desk.say("Troca sexta por segunda.")
        #expect(editor.text == Self.monday)
        editor.open(other)
        await desk.say("Volta como estava.")
        #expect(editor.text == other && desk.model.requests.count == 2)
        editor.open(Self.monday)
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.friday && desk.model.requests.count == 2)
    }

    /// A note of one word is in many others.
    @Test func aWordIsInManyNotes() async {
        let editor = EditorOnScreen("Comprar pão hoje", corrections: .none), desk = Desk(editor, plans: ["press cmd+a\ntype \"Comprar leite hoje\" focused\ndone", "cannot \"Não sei\"", "cannot \"Não sei\""])
        await desk.say("Troca pão por leite.")
        #expect(editor.text == "Comprar leite hoje", "\(desk.steps)")
        for other in ["Comprar arroz, leite e café hoje", "Vender leite hoje"] {
            editor.open(other)
            await desk.say("Volta como estava.")
            #expect(editor.text == other)
        }
    }

    /// The very same words in another window or on another page are another text.
    @Test func theSameWordsInAnotherWindowStay() async {
        for (before, after) in [(Scene(window: 1), Scene(window: 2)), (Scene(window: 1, page: 7), Scene(window: 1, page: 8))] {
            let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\"", "cannot \"Não sei\""], texts: [Self.monday])
            editor.open(Self.friday, before)
            await desk.say("Troca sexta por segunda.")
            editor.open(Self.monday, after)
            await desk.say("Volta como estava.")
            #expect(editor.text == Self.monday)
            editor.open(Self.monday, before)
            await desk.say("Volta como estava.")
            #expect(editor.text == Self.friday)
        }
    }

    /// The draft for one person is typed in the box of no other: an empty box is of the same conversation, or nobody knows.
    @Test func anErasedDraftGoesBackToItsOwnConversation() async {
        let ana = Scene(title: "Conversas", window: 1, page: 7, header: "Ana", row: "Ana, Vou sim", messages: ["Oi, tudo bem?", "Vou sim", "Que bom"]), draft = "Ana, chego às dez."
        var others: [Scene] = []
        for change in [{ $0.window = 2 }, { $0.title = "Recados" }, { $0.page = 8 }, { ($0.header, $0.messages) = ("Bia", ["Cadê o livro?", "Está comigo"]) }, { $0.row = "Bia, Até" }] as [(inout Scene) -> Void] {
            var scene = ana
            change(&scene)
            others.append(scene)
        }
        for other in others {
            let editor = EditorOnScreen("", height: 60, corrections: .none, returnSends: true), desk = Desk(editor, plans: ["press cmd+a\npress delete\ndone", "cannot \"Não sei\""])
            editor.open(draft, ana)
            await desk.say("apaga tudo", approves: true)
            #expect(editor.text.isEmpty, "\(desk.steps)")
            editor.open("", other)
            await desk.say("volta como estava")
            #expect(editor.text.isEmpty && editor.messages.isEmpty, "\(other)")
            // One more message came meanwhile.
            var later = ana
            later.messages.append("Te espero")
            editor.open("", later)
            await desk.say("volta como estava")
            #expect(editor.text == draft, "\(desk.notices)")
        }
    }

    /// "Desfaz tudo" is of the note that is open. What was changed in the others stays, and still goes back there.
    @Test func allOfItIsOfOneText() async {
        let list = "Compras: arroz, feijão e leite.", more = "Compras: arroz, feijão e café.", noon = "Reunião na segunda ao meio-dia, levar o relatório."
        let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, plans: ["press cmd+a\ntype \"\(more)\" focused\ndone"], texts: [Self.monday, noon])
        await desk.say("Troca sexta por segunda.")
        editor.open(list)
        await desk.say("Troca leite por café.")
        #expect(editor.text == more, "\(desk.steps)")
        editor.open(Self.monday)
        await desk.say("Troca às dez por ao meio-dia.")
        #expect(editor.text == noon, "\(desk.steps)")
        let asked = desk.model.requests.count
        await desk.say("Desfaz tudo.")
        #expect(editor.text == Self.friday)
        editor.open(more)
        await desk.say("Volta como estava.")
        #expect(editor.text == list && desk.model.requests.count == asked)
    }

    private static let app = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 720)
    private static func box(_ label: String = "Mensagem", x: Double = 200, width: Double = 400, rawRole: String = "AXTextArea") -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: rawRole, label: label, value: "", frame: Rect(x: x, y: 500, width: width, height: 60), isFocused: true, app: app)
    }
    private static func place(
        _ box: ScreenElement = box(), title: String? = "Conversas", row: String? = "Ana, Vou sim", over: [String] = ["Ana", "Oi, tudo bem?", "Vou sim"], window: UInt64? = 1, holding text: String = ""
    ) -> ChangedText.Place {
        var elements = [box]
        for (index, one) in over.enumerated() {
            elements.append(ScreenElement(id: ElementID(rawValue: "t\(index)"), role: .staticText, rawRole: "AXStaticText", value: one, frame: Rect(x: 220, y: Double(index) * 30, width: 100, height: 20), app: app))
        }
        if let row { elements.append(ScreenElement(id: ElementID(rawValue: "r"), role: .row, rawRole: "AXRow", label: row, frame: Rect(x: 0, y: 40, width: 150, height: 40), isSelected: true, app: app)) }
        var screen = AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
        screen.windowIdentity = window
        return ChangedText.Place(app: app, field: box, on: screen, holding: text)
    }

    /// With no text in it, only what is around a box says which one it is, and all of it has to be as it was.
    @Test func whichEmptyBoxItIs() {
        let was = Self.place(holding: "Ana, chego às dez.")
        #expect(was.isSurely(Self.place()) && was.isSurely(Self.place(Self.box(x: 201))))
        #expect(was.isSurely(Self.place(title: "(2) Conversas", row: "Ana, Te espero", over: ["Ana", "Vou sim", "Te espero", "Lida às 10:42"])), "what came since")
        let others = [
            Self.place(Self.box("Buscar")), Self.place(Self.box(x: 10)), Self.place(Self.box(width: 120)), Self.place(Self.box(rawRole: "AXTextField")), Self.place(title: "Recados"),
            Self.place(row: "Bia, Até"), Self.place(row: nil), Self.place(over: ["Bia", "Cadê o livro?", "Vou sim"]), Self.place(over: []), Self.place(window: 2),
        ]
        for (index, other) in others.enumerated() { #expect(!was.isSurely(other), "\(index)") }
        #expect(!Self.place(over: ["<hidden len=11>", "<hidden len=40>"]).isSurely(Self.place(over: ["<hidden len=18>", "<hidden len=7>"])), "kept from the session, and still another")
        #expect(!Self.place(title: nil, window: nil).isSurely(Self.place(title: nil, window: nil)), "nothing says which window it is")
        // A note, its row and its window are called by its first line, and with no line they have another name.
        let note = Self.place(title: "Levar a mesa", row: "Levar a mesa, 10:42", over: [], holding: "Levar a mesa\nLigar pra Bia")
        #expect(note.isSurely(Self.place(title: "Nova nota", row: "Nova nota, 10:43", over: [])))
        let cut = Self.place(title: "Levar a mesa", row: "Levar a mesa", over: [], holding: "Levar a mesa pra casa da Bia")
        #expect(cut.isSurely(Self.place(title: "Nova nota", row: "Nova nota, 10:43", over: [])))
    }

    /// A place to go to is no text to put back, and the model takes them there.
    @Test(arguments: ["Volta pra nota anterior.", "Volta pra primeira mensagem.", "Go back to the list."]) func aPlaceIsNoWayBack(_ said: String) async {
        let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.monday])
        await desk.say("Troca sexta por segunda.")
        await desk.say(said, locale: said.hasPrefix("G") ? "en-US" : "pt-BR")
        #expect(editor.text == Self.monday && desk.model.requests.count == 2)
    }

    // MARK: - In one piece

    /// Blanks at the two ends of a text, and signs that take more than one unit, move nothing.
    @Test(arguments: [("\n", ""), ("\n\n", ""), ("  ", ""), ("", "\n\n"), ("\n ", " \n"), ("🎉 ", ""), ("\n👩‍👩‍👧 Família!\n", "\n"), ("\u{A0}\n", "")])
    func theCutIsWhereTheWordIs(_ head: String, _ tail: String) async {
        let old = head + "Oi, Ana. A reunião ficou na sexta às dez." + tail, new = old.replacingOccurrences(of: "sexta", with: "segunda")
        let editor = EditorOnScreen(old, corrections: .none), desk = Desk(editor, texts: [new])
        await desk.say("Troca sexta por segunda.")
        #expect(editor.text == new)
        editor.change { $0 + "\nLeva o relatório." }
        await desk.say("Volta como estava.")
        #expect(editor.text == old + "\nLeva o relatório." && desk.model.requests.count == 1, "\(editor.text)")
    }

    // MARK: - A draft of several lines

    /// In a chat the lines go back with the key that made them, and nothing is sent nor asked.
    @Test(arguments: [true, false]) func theLinesOfADraftGoBack(_ takesInsertion: Bool) async {
        let draft = "Oi Ana, tudo bem?\nChego às dez.\nLevo o caderno."
        let editor = EditorOnScreen(draft, height: 60, corrections: .none, takesInsertion: takesInsertion, returnSends: true), desk = Desk(editor, plans: ["press cmd+a\npress delete\ndone"])
        await desk.say("apaga tudo", approves: true)
        #expect(editor.text.isEmpty)
        await desk.say("volta como estava", approves: true)
        #expect(editor.text == draft && editor.messages.isEmpty && desk.asked.isEmpty, "\(editor.messages) \(desk.asked) \(desk.notices)")
    }

    // MARK: - What nobody named

    /// "Já comprei o leite" is of the milk: with one more thing gone the list stays as it was.
    @Test(arguments: ["Já comprei o leite.", "Tira o leite."]) func whatNobodyNamedStaysOnTheList(_ said: String) async {
        let list = "arroz\nfeijão\nleite\ncafé"
        for (answer, isRight) in [("arroz\\nfeijão", false), ("arroz\\nfeijão\\ncafé", true)] {
            let new = answer.replacingOccurrences(of: "\\n", with: "\n"), plan = "press cmd+a\ntype \"\(answer)\" focused\ndone"
            let editor = EditorOnScreen(list, corrections: .none), desk = Desk(editor, plans: [plan, plan], texts: [new, new])
            await desk.say(said)
            #expect(editor.text == (isRight ? new : list), "\(answer) \(desk.steps)")
        }
    }

    // MARK: - Said to somebody there

    /// With no name, and with the mouth to a child: these are said of anything in the house.
    @Test(arguments: ["Põe isso de volta.", "Traz de volta.", "Quero isso de volta.", "Put that back.", "Put it back."])
    func whatMayBeOfAnythingIsNotOfTheText(_ said: String) async {
        let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.monday]), locale = said.hasPrefix("Put") ? "en-US" : "pt-BR"
        await desk.say("Troca sexta por segunda.")
        #expect(desk.recent.conversation.goesOn(said, locale: locale, now: desk.time.source.now()) != true)
        await desk.say(said, locale: locale, after: .seconds(5), origin: .openMicrophone)
        #expect(editor.text == Self.monday)
        // With the shortcut it is for the assistant.
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.friday)
    }

    /// The ones that say what they are of still are, with no name.
    @Test(arguments: ["Volta como estava.", "Volta a versão anterior.", "Desfaz a mudança.", "Deixa como era antes.", "Undo that change.", "Put it back the way it was."])
    func whatSpeaksOfTheTextIs(_ said: String) async {
        let editor = EditorOnScreen(Self.friday, corrections: .none), desk = Desk(editor, texts: [Self.monday]), locale = said.hasPrefix("U") || said.hasPrefix("P") ? "en-US" : "pt-BR"
        await desk.say("Troca sexta por segunda.")
        #expect(desk.recent.conversation.goesOn(said, locale: locale, now: desk.time.source.now()) == true)
        await desk.say(said, locale: locale, after: .seconds(5), origin: .openMicrophone)
        #expect(editor.text == Self.friday)
    }
}
