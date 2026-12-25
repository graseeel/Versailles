import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A model that selects all of the text and types another one means to change it. What the person asked decides whether both stay.
@Suite("A change the person asked for, over all of the text")
struct ChangeAskedForTests {
    private static let glued = "macarrãoLista de compras: arroz, feijão e leite.", dry = "Preciso do relatório hoje."
    private static func overAll(_ new: String) -> String { "press cmd+a\ntype \"\(new)\" focused\ndone" }

    /// One in the place of the other, and no question about it.
    @Test(arguments: [
        ("põe um embaixo do outro", glued, "Lista de compras:\\narroz\\nfeijão\\nleite\\nmacarrão"), ("put one under the other", "rice, beans, milk", "rice\\nbeans\\nmilk"),
        ("tira o feijão da lista", "arroz, feijão, café", "arroz e café"), ("tira o leite e põe café e açúcar", "arroz, feijão e leite", "arroz, feijão, café e açúcar"),
        ("já comprei o leite", "arroz\nfeijão\nleite", "arroz\\nfeijão"), ("tá muito seco", dry, "Oi! Quando puder, me manda o relatório ainda hoje, por favor?"),
        ("that sounds a bit cold", "Send the report today.", "Hi! Could you please send me the report today? Thanks!"),
        ("deixa mais simpático", "Reunião adiada.\nNova data: quinta.\nTragam os papéis.", "Oi, gente! A reunião foi adiada para quinta-feira. Tragam os papéis, por favor!"),
    ])
    func theNewOneTakesItsPlace(_ said: String, _ old: String, _ new: String) async {
        let editor = EditorOnScreen(old, corrections: .none), desk = Desk(editor, plans: [Self.overAll(new)], texts: [new.replacingOccurrences(of: "\\n", with: "\n")])
        await desk.say(said)
        #expect(editor.text == new.replacingOccurrences(of: "\\n", with: "\n"), "\(desk.notices) \(desk.steps)")
    }

    /// The same with all of the text set at once.
    @Test func aValueSetAtOnce() async {
        let editor = EditorOnScreen(Self.glued, corrections: .none), desk = Desk(editor, plans: ["set-value @e1 \"Lista de compras:\\narroz\\nfeijão\\nleite\\nmacarrão\"\ndone"])
        await desk.say("põe um embaixo do outro")
        #expect(editor.text == "Lista de compras:\narroz\nfeijão\nleite\nmacarrão", "\(desk.notices) \(desk.steps)")
    }

    /// Words that this Mac does not read as "volta como estava": the model writes the text there was, and the one after it does not stay.
    @Test func theTextThereWasIsNotPutBesideTheOther() async {
        let old = "Oi Bia, passa lá em casa sábado. Beijo, Rui", english = "Hi Bia, come over on Saturday. Love, Rui"
        let editor = EditorOnScreen(old, corrections: .none), desk = Desk(editor, plans: [Self.overAll(old)], texts: [english])
        await desk.say("Traduz pro inglês.")
        #expect(editor.text == english)
        await desk.say("ficava mais bonito aquele meu, em português mesmo")
        #expect(editor.text == old, "\(desk.steps)")
    }

    /// A new text, a thing more and what was only told are no change of what is there, whatever the model selected.
    @Test(arguments: [
        ("escreve uma lista de compras", "Comprar pão\\nComprar leite"), ("e macarrão", "macarrão"), ("anota que a Ana ligou", "A Ana ligou."), ("faz um convite pra festa", "Venha pra festa no sábado!"),
        ("write a shopping list", "Bread\\nMilk"), ("põe também macarrão", "macarrão"),
    ])
    func whatIsNewLeavesTheirsThere(_ said: String, _ new: String) async {
        let old = "Reunião na sexta às dez.\nLevar o relatório e a chave.", editor = EditorOnScreen(old, corrections: .none)
        let desk = Desk(editor, plans: [Self.overAll(new)], texts: [new.replacingOccurrences(of: "\\n", with: "\n")])
        await desk.say(said)
        #expect(editor.text.contains(old), "\(editor.text)")
    }

    /// The words say nothing of how it is to change. What the model selected or sets another value for gives way to a text that was there
    /// before, to one that tells the same, and to the other one they asked for. What the person selected does not.
    @Test func whichOneGivesWay() {
        func places(_ new: String, over old: String, _ said: String, by cursor: ExistingTextProtection.Cursor = .selecting, before: [String] = []) -> [ExistingTextProtection.Place] {
            let asked = ExistingTextProtection.Asked(said, writing: FastPathEngine().writing(in: said, afterText: true), cursor: cursor, before: before)
            let there = FieldText(whole: old, selected: 0..<old.utf16.count)
            return [.typeText(text: new, into: .focused), .setValue(ElementID(rawValue: "e1"), value: new)].map { ExistingTextProtection.place(for: $0, over: there, asked: asked) }
        }
        let mine = "Oi Bia, passa lá em casa sábado. Beijo, Rui", there = "Hi Bia, come over on Saturday. Love, Rui", said = "gostava mais daquele que eu fiz"
        let gone = ExistingTextProtection.Place.at(.instead(of: there))
        #expect(TextIntent(said) == nil && TextIntent("faz outra versão") == nil && TextIntent("tá muito seco") == nil)
        #expect(places(mine, over: there, said, before: ["Outro", mine]) == [gone, gone])
        #expect(places(mine, over: there, said) == [.at(.ownLine), .below] && places(mine, over: there, said, by: .asTheyLeftIt, before: [mine])[0] == .at(.ownLine))
        #expect(places(mine, over: there, "faz outra versão") == [gone, gone])
        #expect(places("Oi! Quando puder, me manda o relatório ainda hoje, por favor?", over: Self.dry, "tá muito seco")[1] == .at(.instead(of: Self.dry)))
    }

    /// Nothing that the loudspeaker may have said takes the place of anything.
    @Test func whatTheLoudspeakerMayHaveSaid() async {
        for said in ["tá muito seco", "põe um embaixo do outro", "volta como estava"] {
            let editor = EditorOnScreen(Self.dry, corrections: .none), desk = Desk(editor, plans: [Self.overAll("Oi! Me manda o relatório ainda hoje, por favor?")])
            await desk.say(said, origin: .openMicrophone, overSound: true, approves: true)
            #expect(editor.text.contains(Self.dry), "\(said): \(editor.text)")
        }
    }
}
