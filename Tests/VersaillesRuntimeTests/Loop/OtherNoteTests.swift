import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A text written in one note, and then a request in another one of the same application: it is about what is there, and the first one
/// goes nowhere because of it.
@Suite("A request in another note")
struct OtherNoteTests {
    private static func lines(_ texts: String...) -> [Substring] { texts.flatMap { $0.split(separator: "\n") } }
    private static let poem = "O mar acorda cedo\ne chama a lua para dançar.\nA areia guarda o passo\nde quem não quis voltar."
    private static let theirs = "Oi Ana, voce viu o relatorio de maio?\nEle atrasou, me desculpa aí."
    private static let corrected = "Oi, Ana, você viu o relatório de maio?\nEle atrasou, me desculpa aí."

    /// Whether some request to the model tells of the poem.
    private static func saysThePoem(_ desk: Desk, from first: Int) -> Bool {
        desk.model.requests.dropFirst(first).contains { request in poem.split(separator: "\n").contains { WritingByVoiceTests.Model.says(request).contains($0) } }
    }

    @Test(arguments: [
        ("Escreva um poema.", "Corrige o texto.", "pt-BR"), ("Escreva um poema.", "Corrige o poema.", "pt-BR"), ("Escreva um poema.", "Mais curto.", "pt-BR"),
        ("Escreva um poema.", "Deixa mais formal.", "pt-BR"), ("Escreva um poema.", "Traduz pro inglês.", "pt-BR"),
        ("Write a poem.", "Fix the text.", "en-US"), ("Write a poem.", "Make it shorter.", "en-US"), ("Write a poem.", "Translate it.", "en-US"),
    ])
    func whatIsThereIsWhatChanges(_ first: String, _ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, Self.corrected])
        await desk.say(first, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.poem))
        // Another note, in the same field of the window.
        editor.change { _ in Self.theirs }
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.corrected), "\(desk.notices)")
        #expect(try #require(desk.told(1)).contains(Self.theirs) && !Self.saysThePoem(desk, from: 1))
    }

    @Test(arguments: [("Escreva um poema.", "Escreve mais.", "pt-BR"), ("Escreva um poema.", "Continua o texto.", "pt-BR"), ("Write a poem.", "Write more.", "en-US")])
    func whatIsThereIsWhatGoesOn(_ first: String, _ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, "Chega na sexta."])
        await desk.say(first, locale: locale)
        editor.change { _ in Self.theirs }
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.theirs, "Chega na sexta."))
        #expect(try #require(desk.told(1)).contains(Self.theirs) && !Self.saysThePoem(desk, from: 1))
    }

    /// Corrected in one, and right after it in the other.
    @Test(arguments: [("Corrige o texto.", "pt-BR"), ("Fix the text.", "en-US")]) func oneNoteAfterTheOther(_ said: String, _ locale: String) async throws {
        let other = "a chuva veio de tarde\ne molhou a roupa toda", right = "A chuva veio de tarde\ne molhou a roupa toda."
        let editor = EditorOnScreen(Self.theirs, corrections: .none), desk = Desk(editor, texts: [Self.corrected, right, Self.corrected])
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.corrected)
        editor.change { _ in other }
        await desk.say(said, locale: locale)
        #expect(editor.text == right && !desk.notices.contains(SpokenMessages.textChangedMeanwhile()), "\(desk.notices)")
        #expect(try #require(desk.told(1)).contains(other) && desk.told(1)?.contains("relatório") == false)
    }

    /// What is asked of another kind of text, or of nothing in so many words, changes nothing of theirs, and the model is not told of the poem.
    @Test(arguments: [("Escreva um poema.", "Refaz.", "pt-BR"), ("Escreva um poema.", "Maior.", "pt-BR"), ("Escreva um poema.", "Tira o último item.", "pt-BR"), ("Write a poem.", "Redo it.", "en-US")])
    func looseWordsAreOfNoOtherNote(_ first: String, _ said: String, _ locale: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: ["done"], texts: [Self.poem, "Outro poema, que ninguém pediu aqui."])
        await desk.say(first, locale: locale)
        editor.change { _ in Self.theirs }
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.theirs && !Self.saysThePoem(desk, from: 1))
    }

    /// A new one is asked for, whatever is there.
    @Test(arguments: [("Escreva um poema.", "Escreva outro poema.", "pt-BR"), ("Write a poem.", "Write another poem.", "en-US")])
    func aNewTextIsStillANewText(_ first: String, _ said: String, _ locale: String) async {
        let new = "A chuva desce a rua\ne lava o chão.", editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, new])
        await desk.say(first, locale: locale)
        editor.change { _ in Self.theirs }
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.theirs, new))
    }

    /// With nothing in the other note, the last text is still what the words are about.
    @Test func anEmptyNoteIsAsBefore() async throws {
        let short = "O mar acorda cedo.", editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, short])
        await desk.say("Escreva um poema.")
        editor.change { _ in "" }
        await desk.say("Mais curto.")
        #expect(Self.lines(editor.text) == Self.lines(short))
        #expect(try #require(desk.told(1)).contains("chama a lua"))
    }

    /// Back where it was written, it is the last text again.
    @Test func backInTheFirstNoteItIsItsOwnAgain() async throws {
        let short = "O mar chama a lua.", editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, Self.corrected, short])
        await desk.say("Escreva um poema.")
        let written = editor.text
        editor.change { _ in Self.theirs }
        await desk.say("Corrige o texto.")
        editor.change { _ in written }
        await desk.say("Mais curto.")
        #expect(Self.lines(editor.text) == Self.lines(short))
        #expect(try #require(desk.told(2)).contains("chama a lua") && desk.told(2)?.contains("relatório") == false)
    }

    /// A few words of a text of the assistant's, which the other note has too, in the middle of theirs: all of theirs is the text.
    @Test(arguments: [("Escreva uma lista.", "Corrige o texto.", "pt-BR"), ("Write a list.", "Fix the text.", "en-US")])
    func theSameFewWordsInBothAreNotTheText(_ first: String, _ said: String, _ locale: String) async throws {
        let note = "Coisas da casa\nPão\nLeite\nfalar com a sindica\npagar a luz", right = "Coisas da casa\nPão\nLeite\nFalar com a síndica\nPagar a luz"
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: ["Pão\nLeite", right])
        await desk.say(first, locale: locale)
        editor.change { _ in note }
        await desk.say(said, locale: locale)
        #expect(editor.text == right)
        #expect(try #require(desk.told(1)).contains(note))
    }
}
