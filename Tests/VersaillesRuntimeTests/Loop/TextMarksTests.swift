import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The marks around a text, out of what the model writes back")
struct TextMarksTests {
    /// `reply` cut in two at every place, and letter by letter: what is left of it each time.
    private static func left(of reply: String, around text: String = "O mar acorda cedo\ne chama a lua", asked: String = "Escreve mais.") -> Set<String> {
        let all = Array(reply)
        let cuts = all.indices.map { [String(all[..<$0]), String(all[$0...])] } + [all.map(String.init)]
        return Set(cuts.map { pieces in
            var marks = TextMarks(around: text, asked: asked), whole = ""
            for piece in pieces { whole += marks.take(piece) }
            return whole + marks.end()
        })
    }

    @Test(arguments: [
        (">Assim como a água", "Assim como a água"),
        ("</text>\n\nAssim como a água", "Assim como a água"),
        ("</text>Assim como a água", "Assim como a água"),
        ("\n>\n\nAssim como a água\ndesce", "Assim como a água\ndesce"),
        ("text>\nAssim como", "Assim como"),
        ("/text>\nAssim como", "Assim como"),
        ("xt> Assim como", "Assim como"),
        ("<text>\nAssim como\n\na água\n</text>", "Assim como\n\na água"),
        ("<TEXT>Assim como</TEXT>\n", "Assim como"),
        ("</ text>\nAssim como\n</ text>", "Assim como"),
        ("Assim como\n</tex", "Assim como"),
        ("Assim como\n<", "Assim como"),
        ("Assim como\n</text>\n\nE outra", "Assim como\n\nE outra"),
        ("Assim como</text>E outra", "Assim como\nE outra"),
        ("<text></text>", ""),
    ])
    func aMarkIsTakenOutWhereverItIsCut(_ reply: String, _ text: String) {
        #expect(Self.left(of: reply) == [text])
        #expect(Self.left(of: reply, asked: "Write more.") == [text])
    }

    /// Nothing of them looks like a mark once it is whole.
    @Test(arguments: [
        "Assim como a água\ndesce\n", "Eu <3 o mar", "2 < 3 > 1 <", "texto de amor", "t", "te amo", "/", "<texto>oi</texto>", "a <textarea> b </textarea>", "x -> y > z",
        "Um dia\n\n\nOutro",
    ].filter { !$0.hasSuffix("<") })
    func whatIsNoMarkStays(_ reply: String) {
        #expect(Self.left(of: reply) == [reply])
    }

    /// A quoted mail and code begin with such a sign, and end with one.
    @Test func theSignsOfTheTextAreOfTheText() {
        let mail = "> Oi, Ana\n> Tudo bem?\n\nTudo certo", code = "if a > b && c < d {"
        #expect(Self.left(of: "> Oi, Ana!\n> Tudo bem com você?\n\nTudo ótimo", around: mail) == ["> Oi, Ana!\n> Tudo bem com você?\n\nTudo ótimo"])
        #expect(Self.left(of: ">", around: code) == [">"])
        #expect(Self.left(of: "t> x\ny <", around: code) == ["t> x\ny <"])
        #expect(Self.left(of: "<text>\n> Oi\n</text>", around: mail) == ["> Oi"], "a whole mark is still one")
        #expect(Self.left(of: "> Oi Ana", asked: "Põe como citação.") == ["> Oi Ana"])
        #expect(Self.left(of: "> Hi Ana", asked: "Make it a quote.") == ["> Hi Ana"])
        #expect(Self.left(of: ">Oi Ana", asked: "Faz a solicitação mais formal.") == ["Oi Ana"], "another word with those letters in it")
    }

    /// The text is a drawing with words in it: its marks go to the model written another way, and come back as they were.
    @Test func theMarksOfTheTextComeBack() {
        let drawing = "<svg><text>Olá</text></svg>"
        #expect(Self.left(of: "<svg><text>Oi</ text></svg>", around: drawing, asked: "Troca olá por oi.") == ["<svg><text>Oi</text></svg>"])
        #expect(Self.left(of: "<svg><text>Oi</text></svg>", around: drawing) == ["<svg><text>Oi</text></svg>"])
        #expect(TextMarks.escaped(drawing) == "<svg><text>Olá</ text></svg>")
    }

    /// In the field, with the reply coming word by word.
    @Test(arguments: [("pt-BR", "Escreva um poema.", "Escreve mais.", "Mais curto."), ("en-US", "Write a poem.", "Write more.", "Make it shorter.")])
    func noneIsWritten(_ locale: String, _ write: String, _ more: String, _ shorter: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: ["o mar\nacorda", ">Assim como a água\ndesce\n</text>", "<text>\no mar desce\n</text>"])
        await desk.say(write, locale: locale)
        await desk.say(more, locale: locale)
        #expect(editor.text.split(separator: "\n") == ["o mar", "acorda", "Assim como a água", "desce"])
        await desk.say(shorter, locale: locale)
        #expect(editor.text.split(separator: "\n") == ["o mar desce"])
    }
}
