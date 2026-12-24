import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The system corrects what is typed as it comes: what was written last is what stayed in the field, not what was sent to it.
@Suite("Texts written one after another in an editor that corrects what is typed")
struct CorrectedTextTests {
    private struct Talk: Sendable, CustomTestStringConvertible {
        var locale: String, said: [String], texts: [String], left: [String]
        var testDescription: String { locale }
    }

    /// The first word of each line gets its capital letter, but for the one of a single letter; quotes, dashes and dots change too.
    private static let talks = [
        Talk(
            locale: "pt-BR", said: ["Escreva um poema sobre o mar.", "Deixa mais curto.", "Escreve mais.", "Faça um poema maior."],
            texts: [
                "o mar não guarda o que recebe,\ndevolve em espuma -- o que lhe damos.\ncada onda \"chega\", beija a areia\ne volta, sem pressa... para o fundo.",
                "o mar devolve em \"espuma\"\no que -- sem pressa -- lhe damos.",
                "de noite ele \"escreve\" na areia\ne apaga antes que alguém leia...",
                "o mar tem uma carta \"antiga\"\nque escreve -- e que rasga -- na areia.\n\nquem chega cedo lê o começo,\nquem chega tarde... lê a espuma.",
            ],
            left: [
                "o mar não guarda o que recebe,\nDevolve em espuma \u{2014} o que lhe damos.\nCada onda \u{201C}chega\u{201D}, beija a areia\ne volta, sem pressa\u{2026} Para o fundo.",
                "o mar devolve em \"espuma\"\no que -- sem pressa -- lhe damos.",
                "De noite ele \u{201C}escreve\u{201D} na areia\ne apaga antes que alguém leia\u{2026}",
                "o mar tem uma carta \"antiga\"\nque escreve -- e que rasga -- na areia.\n\nquem chega cedo lê o começo,\nquem chega tarde... lê a espuma.",
            ]),
        Talk(
            locale: "en-US", said: ["Write a poem about the sea.", "Make it shorter.", "Write more.", "Make a longer poem."],
            texts: [
                "the sea doesn't keep what it is given,\nit returns -- in foam -- what we let go.\neach wave \"arrives\", kisses the sand\nand goes back... unhurried, to the deep.",
                "the sea returns \"in foam\"\nwhat we -- unhurried -- let go.",
                "at night it \"writes\" on the sand\nand wipes it out before we read...",
                "the sea has a letter it \"keeps\",\nwritten -- and torn -- on the sand.\n\nwho comes early reads the beginning,\nwho comes late... reads the foam.",
            ],
            left: [
                "The sea doesn\u{2019}t keep what it is given,\nIt returns \u{2014} in foam \u{2014} what we let go.\nEach wave \u{201C}arrives\u{201D}, kisses the sand\nAnd goes back\u{2026} Unhurried, to the deep.",
                "the sea returns \"in foam\"\nwhat we -- unhurried -- let go.",
                "At night it \u{201C}writes\u{201D} on the sand\nAnd wipes it out before we read\u{2026}",
                "the sea has a letter it \"keeps\",\nwritten -- and torn -- on the sand.\n\nwho comes early reads the beginning,\nwho comes late... reads the foam.",
            ]),
    ]

    private static func lines(_ texts: String...) -> [Substring] { texts.flatMap { $0.split(separator: "\n") } }

    /// Written in a stream, shortened, gone on with and written again: one version at the end, below what the person had. In an
    /// empty note its first line is the name of the note.
    @Test(arguments: talks, ["Comprar pão -- e leite", ""])
    private func oneVersionIsLeftOfEverything(_ talk: Talk, _ mine: String) async {
        let editor = EditorOnScreen(mine), desk = Desk(editor, texts: talk.texts)
        await desk.say(talk.said[0], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.left[0]))
        await desk.say(talk.said[1], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.left[1]))
        #expect(desk.told(1)?.contains(talk.left[0]) == true, "what is written again is what stayed there")
        await desk.say(talk.said[2], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.left[1], talk.left[2]))
        await desk.say(talk.said[3], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.left[3]))
        #expect(desk.model.requests.count == 4 && desk.asked.isEmpty)
    }

    /// The person's line is not in what the assistant wrote: the new version goes below, and nothing of theirs is lost.
    @Test(arguments: talks, [1, 2, 3])
    private func aLineOfThePersonIsNeverLost(_ talk: Talk, _ next: Int) async {
        let editor = EditorOnScreen("Comprar pão"), desk = Desk(editor, texts: [talk.texts[0], talk.texts[next]])
        await desk.say(talk.said[0], locale: talk.locale)
        let theirs = "aqui eu lembrei do meu avô", written = Self.lines(talk.left[0])
        editor.change { $0.replacingOccurrences(of: written[1], with: theirs) }
        let changed = editor.text
        #expect(Self.lines(changed).count == 5 && changed.contains(theirs))
        await desk.say(talk.said[next], locale: talk.locale)
        #expect(editor.text.hasPrefix(changed), "all of it stays")
        #expect(Self.lines(editor.text).count == 5 + Self.lines(talk.texts[next]).count, "and the new one is below, once")
    }

    /// A line of theirs in the middle, or below, stays where it is while the text around it is another.
    @Test func whatIsAroundTheTextStays() async {
        let talk = Self.talks[0], editor = EditorOnScreen("Lista \u{201C}de casa\u{201D} 🧺\n- pão\n"), desk = Desk(editor, texts: talk.texts)
        await desk.say(talk.said[0])
        editor.change { $0 + "\n\nLigar pra Ana 🌊 às 10" }
        await desk.say(talk.said[1])
        #expect(Self.lines(editor.text) == Self.lines("Lista \u{201C}de casa\u{201D} 🧺\n- pão", talk.left[1], "Ligar pra Ana 🌊 às 10"))
        await desk.say(talk.said[3])
        #expect(Self.lines(editor.text) == Self.lines("Lista \u{201C}de casa\u{201D} 🧺\n- pão", talk.texts[2], "Ligar pra Ana 🌊 às 10"))
    }

    /// A letter the person put right is in what is written again. It is no other text, and no version is left over.
    @Test func aLetterPutRightIsInTheNewVersion() async {
        let talk = Self.talks[0], editor = EditorOnScreen(), desk = Desk(editor, texts: talk.texts)
        await desk.say(talk.said[0])
        editor.change { $0.replacingOccurrences(of: "areia", with: "areias") }
        await desk.say(talk.said[1])
        #expect(desk.told(1)?.contains("beija a areias") == true)
        #expect(Self.lines(editor.text) == Self.lines(talk.texts[1]))
    }

    /// The last word is put right only when something is typed after it, by whoever types it; words written out change too.
    @Test func wordsTheSystemPutsRightChangeNothing() async {
        let editor = EditorOnScreen(corrections: .init(words: ["voce": "você", "praca": "praça", "abs": "Abraços a todos"]))
        let desk = Desk(editor, texts: [
            "Oi Ana, voce viu a feira nova?\nTem de tudo, abs e até breve, na praca", "Ana, viu a feira?", "Tem feira na praca",
        ])
        await desk.say("Escreve um texto sobre a feira.")
        #expect(Self.lines(editor.text) == Self.lines("Oi Ana, você viu a feira nova?\nTem de tudo, Abraços a todos e até breve, na praça"))
        await desk.say("Mais curto.")
        #expect(Self.lines(editor.text) == Self.lines("Ana, viu a feira?"))
        #expect(desk.told(1)?.contains("Abraços a todos e até breve, na praça") == true)
    }

    /// What is kept is only the text that was asked for: not what the person has around it, in the next request nor in a log.
    @Test func whatThePersonHasAroundItGoesNowhere() async {
        let talk = Self.talks[0], secret = "O cofre abre com girassol", editor = EditorOnScreen(secret), desk = Desk(editor, texts: talk.texts)
        for said in talk.said { await desk.say(said) }
        #expect(desk.model.requests.count == 4)
        #expect(desk.model.requests.contains { WritingByVoiceTests.Model.says($0).contains("girassol") } == false)
        #expect(desk.steps.contains { $0.line.contains("girassol") } == false)
    }
}
