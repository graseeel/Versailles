import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What is asked of the application itself before a step, and what is done with the answer. For most steps nothing is asked.
@Suite("What the reading does not say is asked again, and only that")
struct StepRereadTests {
    private static func id(_ id: String) -> ElementID { ElementID(rawValue: id) }

    private static func ask(_ action: Action, on screen: StepScreen, _ prepare: (FakeAccessibilityReader) -> Void = { _ in }) async -> (again: StepReread?, asked: [String]) {
        let reader = FakeAccessibilityReader()
        prepare(reader)
        let again = await StepReread.of(action, on: screen.snapshot, with: reader, of: screen.system)
        return (again, reader.elementsAskedAgain().map(\.rawValue))
    }

    // MARK: The fields around a button

    private static func mail(leftOut: Bool = true, _ button: String = "Responder") -> StepScreen {
        StepScreen.page([StepScreen.button("go", button, at: 0, 200), StepScreen.box("shown", "Resposta", "", at: 0, 400)]).with { $0.leftOut = leftOut }
    }
    private static func field(_ value: String?, role: ElementRole = .textArea) -> ScreenElement {
        ScreenElement(id: id("f"), role: role, rawRole: "AXTextArea", label: "Resposta", value: value, app: StepScreen.safari)
    }

    @Test("a button that answers, on a page read in part")
    func fields() async {
        for action in [Action.on("go"), .click(target: .element(Self.id("go")), button: .left, count: 1)] {
            for (value, isWritten) in [("", false), ("Resposta", false), ("Que lindo", true), ("<hidden len=0>", false), ("<hidden len=4>", true), (nil, true)] as [(String?, Bool)] {
                let (again, asked) = await Self.ask(action, on: Self.mail()) { $0.setTextFields([Self.field(value)]) }
                #expect(again?.isSomethingWritten == isWritten && asked == ["go"], "\(value ?? "-")")
            }
            #expect(await Self.ask(action, on: Self.mail()).again == nil, "a part of them did not answer")
            // Fewer than the screen shows: they are not all there.
            #expect(await Self.ask(action, on: Self.mail()) { $0.setTextFields([]) }.again == nil)
        }
        // A key asks where a part was not read, and nobody is asked again for it.
        var focused = Self.mail()
        focused.nodes[1].kids[0].isFocused = true
        for key in ["return", "space"] { #expect(await Self.ask(.pressing(key), on: focused) { $0.setTextFields([Self.field("")]) }.asked.isEmpty) }
    }

    @Test("nothing is asked for a page read whole, for another button, or for another way to press")
    func noFields() async {
        let double = Action.click(target: .element(Self.id("go")), button: .left, count: 2)
        for (screen, action) in [
            (Self.mail(leftOut: false), Action.on("go")), (Self.mail("Enviar"), .on("go")), (Self.mail("Compartilhar"), .on("go")), (Self.mail(), .on("go", "AXShowMenu")),
            (Self.mail(), double), (Self.mail(), .on("gone")), (Self.mail(), .on("shown")), (Self.mail(), .scroll(target: .focused, dx: 0, dy: 4)),
        ] {
            let (again, asked) = await Self.ask(action, on: screen) { $0.setTextFields([Self.field("")]) }
            #expect(again == nil && asked.isEmpty)
        }
    }

    // MARK: Whether it has a bin to go to

    @Test("only a step that deletes asks whether there is a bin, and only a place with none is told")
    func noBin() async {
        let files = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 9)
        let row = ScreenElement(id: Self.id("row"), role: .row, rawRole: "AXRow", label: "Contas.xlsx", isFocused: true, isSelected: true, app: files)
        let screen = AccessibilitySnapshot(app: files, windowTitle: "Documentos", elements: [row], capturedAt: Date(timeIntervalSince1970: 0), focusedElement: row.id)
        for (action, deletes) in [
            (Action.pressing("forward-delete"), true), (.pressing("cmd+d"), true), (.pressing("cmd+delete"), true), (.on("row", "Excluir"), true),
            (.pressing("f2"), false), (.pressing("cmd+c"), false), (.on("row"), false), (.typeText(text: "a", into: .focused), false),
        ] {
            for hasNoBin in [true, false] {
                let reader = LiveTreeAccessibilityReader(app: files, nodes: [])
                reader.withState { $0.hasNoBin = hasNoBin }
                #expect(await StepReread.of(action, on: screen, with: reader, of: .windows) == (deletes && hasNoBin ? StepReread(hasNoBin: true) : nil), "\(action)")
            }
        }
    }

    // MARK: What is selected

    private static func note(_ value: String? = "Era uma vez") -> StepScreen {
        StepScreen(app: StepScreen.notes, title: "Notas", nodes: [
            StepScreen.group("list", "AXTable", [StepScreen.group("row", "AXRow", [])]),
            StepScreen.box("note", "Editor de nota", value).with { $0.isFocused = true }, StepScreen.line("search", "Buscar"),
        ])
    }

    @Test("the text about to be typed over, pasted over or erased")
    func text() async {
        let changes: [Action] = [
            .typeText(text: "Fim", into: nil), .typeText(text: "Fim", into: .focused), .typeText(text: "Fim", into: .element(Self.id("note"))),
            .pressing("delete"), .pressing("cmd+delete"), .pressing("forward-delete"), .pressing("return"), .pressing("cmd+v"),
        ]
        for action in changes {
            for (selected, known) in [("Era", .something("Era")), ("", .nothing)] as [(String, StepSurroundings.SelectedText)] {
                let (again, asked) = await Self.ask(action, on: Self.note()) { $0.setSelection(.text(selected), in: Self.id("note")) }
                #expect(again?.selectedText == known && asked == ["note"])
            }
            // A value the reading hides, or does not have, hides its part too.
            for value in ["<hidden len=11>", nil] as [String?] {
                let hidden = await Self.ask(action, on: Self.note(value)) { $0.setSelection(.text("Era"), in: Self.id("note")) }.again
                #expect(hidden?.selectedText == .something(nil))
            }
            #expect(await Self.ask(action, on: Self.note()).again == nil, "the field did not say")
        }
    }

    @Test("nothing is asked for a step that takes the place of no text")
    func noText() async {
        for action in [Action.typeText(text: "Fim", into: .element(Self.id("search"))), .pressing("cmd+c"), .pressing("down"), .pressing("cmd+z"), .on("note"), .setValue(Self.id("note"), value: "Fim")] {
            let (again, asked) = await Self.ask(action, on: Self.note()) { $0.setSelection(.text("Era"), in: Self.id("note")) }
            #expect(again == nil && asked.isEmpty, "\(action)")
        }
    }

    /// The files of a window, with the focus on one of the parts of the list.
    private static func files(_ focus: String, inPage: Bool = false, on system: HostSystem) -> StepScreen {
        let nodes = [StepScreen.group("list", "AXTable", [StepScreen.group("row", "AXRow", [StepScreen.group("cell", "AXCell", [])])])].map { node in
            node.with { list in
                if focus == "list" { list.isFocused = true } else if focus == "row" { list.kids[0].isFocused = true } else { list.kids[0].kids[0].isFocused = true }
            }
        }
        let screen = inPage ? StepScreen.page(nodes) : StepScreen(app: system == .mac ? StepScreen.finder : StepScreen.explorer, title: "Documentos", nodes: nodes)
        return screen.with { $0.system = system }
    }

    @Test("the list that takes the key, for a key that deletes and nowhere in a page", arguments: HostSystem.allCases)
    func items(_ system: HostSystem) async {
        let told: (FakeAccessibilityReader) -> Void = { $0.setSelection(.items(5, first: "convite.png"), in: Self.id("list")) }
        func list(_ focus: String, inPage: Bool = false) -> StepScreen { Self.files(focus, inPage: inPage, on: system) }
        // On Windows Ctrl+D deletes a file as Del does. On the Mac it copies one, and takes the place of nothing.
        let duplicates = ["cmd+d", "ctrl+d"]
        for focus in ["list", "row", "cell"] {
            for keys in ["cmd+delete", "delete", "forward-delete"] + (system == .windows ? duplicates : []) {
                let (again, asked) = await Self.ask(.pressing(keys), on: list(focus), told)
                #expect(again?.selectedItems == .init(count: 5, firstName: "convite.png", isNameHidden: true) && asked == ["list"], "\(focus)")
            }
            let others = [(list(focus), Action.pressing("return")), (list(focus), .typeText(text: "a", into: nil)), (list(focus, inPage: true), .pressing("delete"))]
            for screen in others + duplicates.map({ (list(focus, inPage: system == .windows), .pressing($0)) }) {
                let (again, asked) = await Self.ask(screen.1, on: screen.0, told)
                #expect(again == nil && asked.isEmpty)
            }
        }
    }
}
