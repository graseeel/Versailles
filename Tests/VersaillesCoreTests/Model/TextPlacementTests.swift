import Foundation
import Testing
import VersaillesCore

@Suite("Where typed text goes in a field")
struct TextPlacementTests {
    /// The field after `text` is typed as an editor would do it.
    private func field(_ value: String, _ placement: TextPlacement, _ text: String, selected: Range<Int>? = nil) -> String {
        let place = placement.selection(in: value, selected: selected)
        var units = Array(value.utf16)
        units.replaceSubrange(place.range, with: Array((place.before + text + place.after).utf16))
        return String(decoding: units, as: UTF16.self)
    }

    @Test func itsOwnTextIsReplacedAndNothingElse() {
        #expect(field("Lista\n\nO mar\ne a lua\n\nComprar pão", .replacing("O mar\ne a lua\n"), "O mar maior", selected: 20..<20) == "Lista\n\nO mar maior\n\nComprar pão")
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

    /// Two short lines may be the person's own as much as a few words: a list of theirs, in another note.
    @Test func twoShortLinesGiveWayOnlyWhereTheyWereJustTyped() {
        let text = TextPlacement.replacing("Pão\nLeite")
        #expect(field("Arroz\nPão\nLeite\nCafé", text, "Ovos", selected: 0..<0) == "Arroz\nPão\nLeite\nCafé\n\nOvos")
        #expect(field("Arroz\n\nPão\nLeite", text, "Ovos", selected: 16..<16) == "Arroz\n\nOvos")
    }

    /// A word of it was changed, and the cursor was left in the middle: where it began says it is the same text.
    @Test func withTheCursorInsideAShortTextGivesWayWhereItBegan() {
        let note = "Lista\n\nPão\nLeite"
        for cursor in [8, 10, 12, 16] { #expect(field(note, .replacing("Pão\nLeite", from: 7), "Ovos", selected: cursor..<cursor) == "Lista\n\nOvos", "\(cursor)") }
        for (start, cursor) in [(7, 7), (7, 2), (0, 10), (nil, 10)] as [(Int?, Int)] {
            #expect(field(note, .replacing("Pão\nLeite", from: start), "Ovos", selected: cursor..<cursor) == note + "\n\nOvos", "\(cursor)")
        }
        #expect(field("obrigado", .replacing("obrigado", from: 0), "Agradeço", selected: 0..<0) == "obrigado\n\nAgradeço", "another note, just opened")
    }

    /// Changed by hand, there twice, or part of another word: what is there stays, and the new text goes below it.
    @Test(arguments: ["O mar calmo\ne a lua", "O mar\ne a lua\n\nO mar\ne a lua", "O mar\ne a luar", "Outra coisa"])
    func whatIsNotSurelyItsOwnStays(_ value: String) {
        #expect(field(value, .replacing("O mar\ne a lua"), "Novo") == value + "\n\nNovo")
        #expect(TextPlacement.replacing("O mar\ne a lua").selection(in: value, selected: nil).foundText == false)
        #expect(field(value, .after("O mar\ne a lua"), "Novo") == value + "\n\nNovo")
    }

    // MARK: - The person's text, which they asked to be another

    /// What they selected, or all there is, whatever the editor made of its quotes and line ends since it was read.
    @Test func whatTheyAskedToBeAnotherGivesWay() {
        #expect(field("Oi, Ana\n\nte ligo amanhã\n", .instead(of: "te ligo amanhã"), "Te ligo sexta.", selected: 9..<23) == "Oi, Ana\n\nTe ligo sexta.\n")
        #expect(field(" \nte ligo\namanhã \n", .instead(of: "te ligo\namanhã"), "Sexta", selected: 0..<0) == " \nSexta \n", "all of it, and the blanks around it stay")
        #expect(field("te ligo\namanhã", .instead(of: "te ligo\namanhã\n"), "Sexta", selected: 3..<5) == "Sexta")
        #expect(field("Ela \u{201C}vem\u{201D}\u{2028}hoje", .instead(of: "Ela \"vem\"\nhoje"), "Vem", selected: nil) == "Vem")
        // No longer selected, and there only once.
        #expect(field("Oi, Ana\n\nte ligo amanhã", .instead(of: "te ligo amanhã"), "Sexta", selected: 0..<0) == "Oi, Ana\n\nSexta")
        // There twice, only the one they selected.
        #expect(field("sim ou sim", .instead(of: "sim"), "não", selected: 7..<10) == "sim ou não")
    }

    /// Something was written, changed or taken out while the new text was made: nothing is to be typed.
    @Test(arguments: ["te ligo amanhã cedo", "te ligo", "te ligo amanhã, te ligo amanhã", "te ligo amanhãzinha", "", "outra coisa"])
    func whatChangedSinceIsNotTouched(_ value: String) {
        let place = TextPlacement.instead(of: "te ligo\namanhã").selection(in: value, selected: nil)
        #expect(!place.foundText && place.range == value.utf16.count..<value.utf16.count)
        guard value != "te ligo amanhã cedo" else { return }
        #expect(!TextPlacement.instead(of: "te ligo amanhã").selection(in: value, selected: nil).foundText)
    }

    /// One stretch of it, counted from its first word.
    @Test func onlyTheStretchThatChangesIsSelected() {
        let text = "Lua 🌙\n\nte ligo amanhã", value = "Ana\n" + text + "\nfim"
        #expect(field(value, .instead(of: "\n" + text + " ", only: 0..<6), "Sol", selected: nil) == "Ana\nSol\n\nte ligo amanhã\nfim")
        #expect(field(value, .instead(of: text, only: 16..<22), "sexta", selected: nil) == "Ana\nLua 🌙\n\nte ligo sexta\nfim")
        #expect(field(value, .instead(of: text, only: 22..<22), " cedo", selected: nil) == "Ana\nLua 🌙\n\nte ligo amanhã cedo\nfim")
        #expect(!TextPlacement.instead(of: text, only: 16..<40).selection(in: value, selected: nil).foundText)
    }

    /// A change that is not typed after all leaves the cursor and the selection as they were.
    @Test(arguments: ["Lua 🌙\nte ligo amanhã", "\n  Lua 🌙\nte ligo amanhã \n"])
    func whatWasSelectedIsSelectedAgain(_ value: String) throws {
        let start = value.prefix { $0.isWhitespace }.utf16.count
        for selected in [start..<start, start + 4..<start + 6, start + 21..<start + 21, start..<start + 21] {
            let back = try #require(TextPlacement.back(to: selected, in: value))
            for now in [nil, start + 7..<start + 14] {
                let place = back.selection(in: value, selected: now)
                #expect(place.foundText && place.range == selected)
            }
        }
        #expect(TextPlacement.back(to: 0..<value.utf16.count, in: value)?.selection(in: value, selected: nil).range == start..<start + 21)
        #expect(TextPlacement.back(to: 0..<0, in: " \n") == nil)
    }

    @Test func allOfAFieldIsToldWhateverBlanksAreAroundIt() {
        #expect(TextPlacement.isAll("O mar\ne a lua", of: "\n O mar\r\ne a lua \n") == false, "one line end is not two units")
        #expect(TextPlacement.isAll("O mar\ne a lua\n", of: " O mar\u{2028}e a lua\t") && TextPlacement.isAll("\"oi\"", of: "\u{201C}oi\u{201D}"))
        #expect(!TextPlacement.isAll("O mar", of: "O mar e a lua") && !TextPlacement.isAll("", of: "") && !TextPlacement.isAll(" ", of: " "))
    }

    /// The words beside the cursor say where it really is: the ones before it, on their line, else the ones after it.
    @Test func theWordsBesideTheCursorTellWhereItIs() {
        func words(_ value: String, at place: Int) -> String? {
            TextSelection(range: place..<place, before: "", foundText: true).words(in: value).map { String(decoding: Array(value.utf16)[$0], as: UTF16.self) }
        }
        #expect(words("Um dois\ntrês", at: 7) == "Um dois" && words("Um dois\ntrês", at: 8) == "Um dois", "the blank before the cursor is skipped")
        #expect(words("Um dois\ntrês", at: 12) == "três" && words("Um dois\ntrês", at: 0) == "Um dois" && words("\n\nUm dois", at: 1) == "Um dois")
        #expect(words("", at: 0) == nil && words(" \n ", at: 2) == nil && words("Um", at: 90) == "Um")
        // Never half of a sign.
        let moons = String(repeating: "🌙", count: 40)
        #expect(words(moons, at: 80) == String(repeating: "🌙", count: 30) && words("a" + moons, at: 81) == String(repeating: "🌙", count: 30))
        #expect(words("a" + moons, at: 0) == "a" + String(repeating: "🌙", count: 29))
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
        let value = "Lista\n\n\u{201C}O mar\u{201D}\u{2028}e a lua", place = TextPlacement.replacing("\"O mar\"\ne a lua").selection(in: value, selected: 22..<22)
        #expect(place.isWhat("\u{201C}O mar\u{201D}\ne a lua", selectedIn: value))
        #expect(!place.isWhat("Lista", selectedIn: value) && !place.isWhat("", selectedIn: value) && !place.isWhat("O mar", selectedIn: "O"))
    }

    @Test func whatTheEditorMadeOfTheQuotesAndSpacesIsStillItsOwn() {
        #expect(field("Ele disse \u{201C}oi\u{201D}\u{2028}e\u{A0}foi", .replacing("Ele disse \"oi\"\ne foi"), "Fim", selected: 20..<20) == "Fim")
        #expect(field("🌊 mar 🌙", .replacing("mar"), "sol", selected: 6..<6) == "🌊 sol 🌙")
    }

    /// What a model types with no look at where the cursor is: never glued to a word, never inside one, on its own line in a list.
    @Test(arguments: [
        ("Leite\nPão|", "Leite\nPão\nCafé"), ("Leite|\nPão", "Leite\nCafé\nPão"), ("Le|ite\nPão", "Leite\nCafé\nPão"), ("Leite\nPão\n|", "Leite\nPão\nCafé"), ("|Leite\nPão", "Café\nLeite\nPão"),
        ("Te ligo|", "Te ligo Café"), ("Te ligo |", "Te ligo Café"), ("Te| ligo", "Te Café ligo"), ("Te li|go já", "Te ligo Café já"), ("|Te ligo", "Café Te ligo"),
        ("A Bia ligou. O Rui não.|\nAté lá.", "A Bia ligou. O Rui não. Café\nAté lá."), ("Oi 🌊|", "Oi 🌊 Café"), ("|", "Café"), ("\n|", "\nCafé"),
    ])
    func whatAModelTypesIsApartFromTheWordsBesideIt(_ value: String, _ after: String) throws {
        let cursor = try #require(value.firstIndex(of: "|")).utf16Offset(in: value)
        #expect(field(value.replacingOccurrences(of: "|", with: ""), .apart, "Café", selected: cursor..<cursor) == after)
    }

    @Test func theCursorAloneGoesWhereItIsPut() {
        for (place, put) in [(0, 0), (3, 3), (99, 5), (-1, 0)] {
            #expect(TextPlacement.cursor(place).selection(in: "O mar", selected: 1..<2) == TextSelection(range: put..<put, before: "", foundText: true))
        }
    }

    @Test func aTitleGoesAboveEverything() {
        for selected in [nil, 0..<0, 3..<5, 0..<13] { #expect(field("O mar\ne a \u{1F319}", .atTop, "Maré", selected: selected) == "Maré\nO mar\ne a \u{1F319}") }
        #expect(field("", .atTop, "Maré") == "Maré" && field(" \n", .atTop, "Maré") == "Maré \n")
    }

    /// Whatever the cursor is in, and with no blank line added.
    @Test func whatGoesAtTheEndIsOnItsOwnLineBelowEverything() {
        for selected in [nil, 0..<0, 1..<2, 9..<9] { #expect(field("Pão\nLeite", .atEnd, "Ovos", selected: selected) == "Pão\nLeite\nOvos") }
        #expect(field("Pão\n", .atEnd, "Ovos", selected: 0..<0) == "Pão\nOvos" && field("", .atEnd, "Ovos") == "Ovos")
    }

    /// Beside what is selected, on the same line, with a space on each side that needs one.
    @Test func whatIsSelectedStaysBesideTheNewWords() {
        #expect(field("Pão e leite", .afterSelected, "fresco", selected: 0..<3) == "Pão fresco e leite")
        #expect(field("Pão\nLeite", .afterSelected, "fresco", selected: 0..<4) == "Pão fresco\nLeite", "a whole line is selected with its end")
        #expect(field("guardanapo", .afterSelected, "de", selected: 0..<6) == "guarda de napo")
        #expect(field("Pão", .afterSelected, "fresco", selected: 0..<3) == "Pão fresco")
        #expect(field("Pão\n", .afterSelected, "Leite", selected: 4..<4) == "Pão\nLeite", "with only the cursor there, it goes where that is")
    }

    @Test func aStoredStepNeverSaysWhereItsTextGoes() throws {
        var step = ActionStep(id: .init(), action: .typeText(text: "oi", into: .focused), origin: .planner)
        step.textPlacement = .replacing("tudo")
        #expect(try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step)).textPlacement == nil)
    }
}
