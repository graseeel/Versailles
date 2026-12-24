import Foundation
import Testing
import VersaillesCore

@Suite("Where typed text goes in a field")
struct TextPlacementTests {
    /// The field after `text` is typed as an editor would do it.
    private func field(_ value: String, _ placement: TextPlacement, _ text: String, selected: Range<Int>? = nil) -> String {
        let place = placement.selection(in: value, selected: selected)
        var units = Array(value.utf16)
        units.replaceSubrange(place.range, with: Array((place.before + text).utf16))
        return String(decoding: units, as: UTF16.self)
    }

    @Test func itsOwnTextIsReplacedAndNothingElse() {
        #expect(field("Lista\n\nO mar\ne a lua\n\nComprar pão", .replacing("O mar\ne a lua\n"), "O mar maior") == "Lista\n\nO mar maior\n\nComprar pão")
        #expect(field("O mar", .replacing("O mar"), "A lua", selected: 5..<5) == "A lua")
    }

    /// A few words may be the person's own, in another note: they give way only with the cursor still right after them.
    @Test func aFewWordsGiveWayOnlyWhereTheyWereJustTyped() {
        let text = TextPlacement.replacing("obrigado ")
        #expect(field("Oi, Ana\n\nobrigado ", text, "Agradeço", selected: 18..<18) == "Oi, Ana\n\nAgradeço ")
        #expect(field("Oi, obrigado por vir", text, "Agradeço", selected: 20..<20) == "Oi, obrigado por vir\n\nAgradeço")
        #expect(field("obrigado", text, "Agradeço", selected: 0..<0) == "obrigado\n\nAgradeço")
        #expect(field("obrigado", text, "Agradeço") == "obrigado\n\nAgradeço", "nobody says where the cursor is")
        let sentence = "O mar acorda cedo e chama a lua para dançar"
        #expect(field(sentence + "\nPão", .replacing(sentence), "Novo", selected: 0..<0) == "Novo\nPão", "nobody else wrote that one")
        #expect(field("obrigado\nPão", .after("obrigado"), "Ana") == "obrigado\nAna\nPão", "and nothing is taken away to go on")
    }

    /// Changed by hand, there twice, or part of another word: what is there stays, and the new text goes below it.
    @Test(arguments: ["O mar calmo\ne a lua", "O mar\ne a lua\n\nO mar\ne a lua", "O mar\ne a luar", "Outra coisa"])
    func whatIsNotSurelyItsOwnStays(_ value: String) {
        #expect(field(value, .replacing("O mar\ne a lua"), "Novo") == value + "\n\nNovo")
        #expect(TextPlacement.replacing("O mar\ne a lua").selection(in: value, selected: nil).foundText == false)
        #expect(field(value, .after("O mar\ne a lua"), "Novo") == value + "\n\nNovo")
    }

    @Test func moreGoesRightBelowItsOwnText() {
        #expect(field("O mar\ne a lua\n\nComprar pão", .after("O mar\ne a lua"), "e o sol") == "O mar\ne a lua\ne o sol\n\nComprar pão")
        #expect(field("Um\n\nDois", .after("Um\n\nDois"), "Três") == "Um\n\nDois\n\nTrês")
    }

    @Test func newTextHasItsOwnLineAndTakesNothing() {
        #expect(field("", .ownLine, "Novo") == "Novo")
        #expect(field("Lista", .ownLine, "Novo", selected: 5..<5) == "Lista\nNovo")
        #expect(field("Lista\n", .ownLine, "Novo", selected: 6..<6) == "Lista\nNovo")
        #expect(field("Um dois\ntrês", .ownLine, "Novo", selected: 0..<2) == "Um dois\nNovo\ntrês", "what was selected stays")
        #expect(field("Um", .ownLine, "Novo") == "Um\nNovo")
        #expect(field("Um", .ownLine, "Novo", selected: 40..<90) == "Um\nNovo")
    }

    /// "Escreva nas notas", asked again: the cursor goes after the text and nothing is taken or added.
    @Test func aTextThatIsThereIsNotPlacedAgain() {
        for value in ["Lista\n\nO mar\ne a lua\n\nComprar pão", "O mar\ne a lua\n\nO mar\ne a lua"] {
            let place = TextPlacement.unlessThere("O mar\ne a lua").selection(in: value, selected: 0..<3)
            #expect(place.foundText && place.range.isEmpty && place.before.isEmpty)
        }
        #expect(TextPlacement.unlessThere("O mar").selection(in: "Lista\n\nO mar", selected: nil).range == 12..<12)
        #expect(TextPlacement.unlessThere("O mar").selection(in: "O maré", selected: nil).foundText == false)
        #expect(field("Um dois\ntrês", .unlessThere("O mar"), "O mar", selected: 0..<2) == "Um dois\nO mar\ntrês")
    }

    /// Dictated right after the assistant's own text, it is not glued to it. Anywhere else it goes where the cursor is.
    @Test func aDictatedLineIsNotGluedToTheTextBefore() {
        let text = TextPlacement.beside("O mar\ne a lua")
        #expect(field("O mar\ne a lua", text, "obrigado", selected: 13..<13) == "O mar\ne a lua\nobrigado")
        #expect(field("O mar\ne a lua\nPão", text, "obrigado", selected: 13..<13) == "O mar\ne a lua\nobrigado\nPão")
        #expect(field("O mar\ne a lua", text, "azul ", selected: 2..<2) == "O azul mar\ne a lua")
        #expect(field("O mar\ne a lua\n", text, "obrigado", selected: 14..<14) == "O mar\ne a lua\nobrigado")
        #expect(field("O mar\ne a lua", text, "o sol", selected: 8..<13) == "O mar\ne o sol", "what the person selected gives way, as ever")
    }

    /// What an application says is selected, after it was asked to.
    @Test func whatIsSelectedIsWhatWasAskedFor() {
        let value = "Lista\n\n\u{201C}O mar\u{201D}\u{2028}e a lua", place = TextPlacement.replacing("\"O mar\"\ne a lua").selection(in: value, selected: nil)
        #expect(place.isWhat("\u{201C}O mar\u{201D}\ne a lua", selectedIn: value))
        #expect(!place.isWhat("Lista", selectedIn: value) && !place.isWhat("", selectedIn: value) && !place.isWhat("O mar", selectedIn: "O"))
    }

    @Test func whatTheEditorMadeOfTheQuotesAndSpacesIsStillItsOwn() {
        #expect(field("Ele disse \u{201C}oi\u{201D}\u{2028}e\u{A0}foi", .replacing("Ele disse \"oi\"\ne foi"), "Fim") == "Fim")
        #expect(field("🌊 mar 🌙", .replacing("mar"), "sol", selected: 6..<6) == "🌊 sol 🌙")
    }

    @Test func aStoredStepNeverSaysWhereItsTextGoes() throws {
        var step = ActionStep(id: .init(), action: .typeText(text: "oi", into: .focused), origin: .planner)
        step.textPlacement = .replacing("tudo")
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step)).textPlacement == nil)
    }
}
