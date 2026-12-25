import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("The text of a field, whatever objects hold its parts")
struct FieldTextTests {
    static func object(_ name: String) -> Accessible { Accessible(program: ":1.1", path: "/\(name)") }
    static let root = object("root"), first = object("first"), second = object("second"), link = object("link"), empty = object("empty"), last = object("last")

    /// The editor of a page: a paragraph, one with a link in the middle, an empty one and another.
    static let editor = FieldText(TextNode(object: root, text: "\u{FFFC}\u{FFFC}\u{FFFC}\u{FFFC}", held: [
        TextNode(object: first, text: "Olá Marta,", isBlock: true),
        TextNode(object: second, text: "veja \u{FFFC} aqui", held: [TextNode(object: link, text: "o link")], isBlock: true),
        TextNode(object: empty, text: "\n", isBlock: true),
        TextNode(object: last, text: "Abraço\n", isBlock: true),
    ]))

    @Test func paragraphsAreLinesAndALinkIsPartOfItsLine() {
        #expect(Self.editor.whole == "Olá Marta,\nveja o link aqui\n\nAbraço")
    }

    @Test func aTextOfOneObjectIsLeftAsItIs() {
        let field = FieldText(TextNode(object: Self.root, text: "um\n\ndois\n"))
        #expect(field.whole == "um\n\ndois\n")
        #expect(field.target(of: 4..<8)! == (Self.root, 4..<8))
        #expect(field.cursor(at: 9, of: Self.root) == 9)
    }

    @Test func theCursorGoesInTheObjectWithTheWords() {
        #expect(Self.editor.target(of: 4..<4)! == (Self.first, 4..<4))
        #expect(Self.editor.target(of: 11..<11)! == (Self.second, 0..<0))
        #expect(Self.editor.target(of: 18..<18)! == (Self.link, 2..<2))
        // After the link: the mark in its place counts as one character.
        #expect(Self.editor.target(of: 27..<27)! == (Self.second, 11..<11))
        #expect(Self.editor.target(of: 28..<28)! == (Self.empty, 0..<0))
    }

    @Test func aPartIsSelectedOnlyInsideOneObject() {
        #expect(Self.editor.target(of: 4..<9)! == (Self.first, 4..<9))
        #expect(Self.editor.target(of: 16..<22)! == (Self.link, 0..<6))
        // Around the link, in the paragraph that has it.
        #expect(Self.editor.target(of: 11..<27)! == (Self.second, 0..<11))
        // From a paragraph to another, and from outside a link to its middle: nobody can be asked.
        #expect(Self.editor.target(of: 4..<14) == nil)
        #expect(Self.editor.target(of: 11..<18) == nil)
        #expect(Self.editor.target(of: 0..<Self.editor.whole.utf16.count)! == (Self.root, 0..<4))
    }

    @Test func whatIsSelectedIsReadFromEveryObject() {
        #expect(Self.editor.selection([Self.first: 4..<9]) == 4..<9)
        #expect(Self.editor.selection([Self.second: 3..<6, Self.link: 0..<6]) == 14..<22)
        #expect(Self.editor.selection([Self.first: 4..<10, Self.second: 0..<4]) == 4..<15)
        #expect(Self.editor.selection([:]) == nil)
        #expect(Self.editor.cursor(at: 2, of: Self.link) == 18)
        // The ones inside are asked first: the paragraph also says where its cursor is, by the mark of the link.
        #expect(Self.editor.objects.last == Self.root)
        #expect(Self.editor.objects.firstIndex(of: Self.link)! < Self.editor.objects.firstIndex(of: Self.first)!)
    }

    @Test func anEmojiCountsAsOneCharacterForThePrograms() {
        let field = FieldText(TextNode(object: Self.root, text: "café 😀 hoje"))
        #expect(field.target(of: 8..<12)! == (Self.root, 7..<11))
        #expect(field.selection([Self.root: 7..<11]) == 8..<12)
        #expect(field.target(of: 6..<6) == nil, "in the middle of the emoji")
    }

    @Test func chromeTellsWrongWhatIsSelectedAfterAnEmoji() {
        let field = FieldText(TextNode(object: Self.root, text: "Comprar pão e café 😀 hoje"))
        #expect(field.isWide(Self.root))
        #expect(field.selected(20..<24, cursor: 25, of: Self.root) == 21..<25)
        // Before the emoji it is right, and so are the other programs.
        #expect(field.selected(8..<18, cursor: 18, of: Self.root) == 8..<18)
        #expect(field.selected(21..<25, cursor: 25, of: Self.root) == 21..<25)
        #expect(field.selected(21..<25, cursor: nil, of: Self.root) == 21..<25)
    }

    @Test func theFillingOfFirefoxIsNotPartOfTheText() {
        let field = FieldText(TextNode(object: Self.root, text: "café 😀\u{FEFF} hoje"))
        #expect(field.whole == "café 😀 hoje")
        #expect(field.target(of: 8..<12)! == (Self.root, 8..<12))
        #expect(field.selection([Self.root: 8..<12]) == 8..<12)
    }

    @Test func onlyTheTwoItemsOfFullScreenAreTheShells() {
        #expect(LinuxWindowCommand.entersFullScreen(ScreenIntentResolver.fullScreenMenuTitles(enter: true)) == true)
        #expect(LinuxWindowCommand.entersFullScreen(ScreenIntentResolver.fullScreenMenuTitles(enter: false)) == false)
        #expect(LinuxWindowCommand.entersFullScreen(["Delete"]) == nil)
    }

    @Test("A command with nothing to tell is no failure")
    func nothingToTell() throws {
        #expect((try? JSONDecoder().decode(GnomeShell.None.self, from: Data("null".utf8))) != nil)
        #expect(String(decoding: try JSONEncoder().encode(GnomeShell.None()), as: UTF8.self) == "{}")
    }

    @Test func halfOfTheScreenIsSuperAndAnArrow() throws {
        #expect(try LinuxInputDriver.symbols(for: KeyCombo(key: "left", modifiers: [.control, .function])) == [0xFFEB, 0xFF51])
        #expect(try LinuxInputDriver.symbols(for: KeyCombo(key: "right", modifiers: [.control, .function])) == [0xFFEB, 0xFF53])
        #expect(try LinuxInputDriver.symbols(for: KeyCombo(key: "f", modifiers: [.control, .function])) == [0xFFEB, 0xFF52])
        #expect(try LinuxInputDriver.symbols(for: KeyCombo(key: "left", modifiers: [.control])) == [0xFFE3, 0xFF51])
    }
}
