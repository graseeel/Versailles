import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A new version of what the person wrote goes in whole, or what they wrote stays: from the request to the pill, in a box that takes
/// a text only by keys.
@Suite("A change goes in whole or not at all")
struct WholeChangeTests {
    // MARK: - In a chat, where Return sends

    private static let draft = "oi ana\ntudo bem?\nlevo o bolo amanha", better = "Oi, Ana!\n\nTudo bem?\nLevo o bolo amanhã."

    @Test(arguments: [("Corrige o texto.", "pt-BR"), ("Fix the text.", "en-US")], [60.0, 400])
    func aDraftWithLinesIsCorrectedAndNotSent(_ talk: (String, String), _ height: Double) async {
        for takesInsertion in [false, true] {
            let chat = EditorOnScreen(Self.draft, height: height, corrections: .none, takesInsertion: takesInsertion, returnSends: true)
            let desk = Desk(chat, texts: [Self.better])
            await desk.say(talk.0, locale: talk.1)
            #expect(chat.text == Self.better && chat.messages.isEmpty)
            #expect(desk.asked.isEmpty && !chat.sent.contains("return"), "\(desk.asked) \(chat.sent)")
        }
    }

    /// No line of the draft says which key breaks one there. The new text is on the pill, in its lines, and the draft is as it was.
    @Test(arguments: [("Corrige o texto.", "pt-BR"), ("Fix the text.", "en-US")], [60.0, 400])
    func theFirstLineBreakOfADraftIsLeftToThePerson(_ talk: (String, String), _ height: Double) async {
        let line = "pao, leite e cafe para sabado", list = "Para sábado:\npão\nleite\ncafé"
        let box = EditorOnScreen(line, height: height, corrections: .none, takesInsertion: false, returnSends: true), desk = Desk(box, texts: [list])
        #expect(await desk.say(talk.0, locale: talk.1) == [list])
        #expect(box.text == line && box.sent.isEmpty && box.messages.isEmpty && desk.asked.isEmpty)
        // A box that takes a text at once needs no key for it.
        let other = EditorOnScreen(line, height: height, corrections: .none, returnSends: true)
        #expect(await Desk(other, texts: [list]).say(talk.0, locale: talk.1).isEmpty)
        #expect(other.text == list && other.sent.isEmpty && other.messages.isEmpty)
    }

    // MARK: - Stopped in the middle

    private static let mine = "O mar acorda cedo e chama a lua para dançar.", english = "The sea wakes up early and calls the moon to dance!"

    @Test(arguments: [true, false]) func aStopWaitsForTheWholeOfIt(_ clicking: Bool) async {
        let editor = EditorOnScreen(Self.mine, corrections: .none, takesInsertion: false), desk = Desk(editor, texts: [Self.english])
        await desk.say("Traduz isso pro inglês.", stopsAt: 1, clicking: clicking)
        #expect(editor.text == Self.english)
        #expect(!desk.notices.contains(SpokenMessages.stoppedHalfway()) && desk.steps.last?.outcome == .cancelled)
        editor.undo()
        #expect(editor.text == Self.mine)
    }

    /// What is asked for in the middle of it finds it whole, and its keys come after.
    @Test func theNextRequestWaitsForTheWholeOfIt() async {
        let editor = EditorOnScreen(Self.mine, corrections: .none, takesInsertion: false), desk = Desk(editor, texts: [Self.english])
        await desk.say("Traduz isso pro inglês.", stopsAt: 1, next: "aperta command a")
        #expect(editor.text == Self.english && editor.selectedText == Self.english, "\(editor.sent) \(editor.text)")
    }

    enum Cut: CaseIterable, Sendable { case byTheScreen, withAStop, withAClick }

    /// The focus went to another field: nothing is typed there, and the pill says how to have the old text back.
    @Test(arguments: Cut.allCases) func aChangeThatCannotGoOnIsTold(_ cut: Cut) async {
        let search = EditorOnScreen.Field(key: "search", role: .textField, rawRole: "AXTextField", label: "Buscar", frame: Rect(x: 0, y: 0, width: 300, height: 24))
        let editor = EditorOnScreen(Self.mine, others: [search], corrections: .none, takesInsertion: false), desk = Desk(editor, texts: [Self.english])
        if cut == .byTheScreen {
            editor.after(block: 1) { editor.focus(on: "search") }
            await desk.say("Traduz isso pro inglês.")
        } else {
            await desk.say("Traduz isso pro inglês.", stopsAt: 1, clicking: cut == .withAClick) { editor.focus(on: "search") }
        }
        #expect(desk.notices.last == SpokenMessages.stoppedHalfway(), "\(desk.notices)")
        #expect(editor.text(in: "search").isEmpty && editor.text != Self.mine && Self.english.hasPrefix(editor.text))
        editor.focus(on: "body")
        editor.undo()
        #expect(editor.text == Self.mine)
    }

    /// The last key went out, and the session has yet to read how it went when the stop comes. The pill still says that only half of it is
    /// there, and the step is written down before anything else goes on.
    @Test(arguments: [true, false]) func aStopBeforeTheResultIsReadWaitsForIt(_ isCut: Bool) async {
        let search = EditorOnScreen.Field(key: "search", role: .textField, rawRole: "AXTextField", label: "Buscar", frame: Rect(x: 0, y: 0, width: 300, height: 24))
        let editor = EditorOnScreen(Self.mine, others: [search], corrections: .none, takesInsertion: false), desk = Desk(editor, texts: [Self.english])
        if isCut { editor.after(block: 1) { editor.focus(on: "search") } }
        await desk.say("Traduz isso pro inglês.", stopsBeforeTheResult: true)
        #expect((editor.text != Self.english) == isCut && editor.stopping != nil)
        #expect((desk.notices.last == SpokenMessages.stoppedHalfway()) == isCut, "\(desk.notices)")
        #expect(desk.steps.count == 1 && (desk.steps.last?.outcome == .success) != isCut, "\(desk.steps)")
    }

    @Test func whatIsSaidIsInBothLanguages() {
        #if os(Windows) || os(Linux)
        let undo = "Ctrl+Z"
        #else
        let undo = "⌘Z"
        #endif
        #expect(SpokenMessages.stoppedHalfway(preferredLanguages: ["pt-BR"]) == "Parei no meio da troca. \(undo) traz o texto de antes.")
        #expect(SpokenMessages.stoppedHalfway(preferredLanguages: ["en-US"]) == "I stopped halfway through. \(undo) brings the old text back.")
        #expect(["pt-BR", "en-US"].allSatisfy { !SpokenMessages.stoppedHalfway(isSpoken: true, preferredLanguages: [$0]).contains(undo) })
    }
}
