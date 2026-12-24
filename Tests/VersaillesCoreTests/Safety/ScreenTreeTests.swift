import Foundation
import Testing
@testable import VersaillesCore

/// Who holds whom on a screen, and which text is a document: what tells a button that opens from one that sends, and a line break
/// from a message that goes.
private func element(
    _ id: String, _ raw: String, _ role: ElementRole = .group, depth: Int, in parent: String? = nil, subrole: String? = nil,
    label: String? = nil, frame: Rect? = Rect(x: 0, y: 0, width: 100, height: 20), isEnabled: Bool = true
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: role, rawRole: raw, subrole: subrole, label: label, frame: frame, isEnabled: isEnabled,
        actions: role == .button ? ["AXPress"] : [], parent: parent.map(ElementID.init(rawValue:)), depth: depth)
}

private func screen(_ elements: [ScreenElement], title: String? = nil) -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 1), windowTitle: title, elements: elements,
        capturedAt: Date(timeIntervalSince1970: 1))
}

@Suite("Who holds whom on a screen that was read")
struct ScreenTreeTests {
    /// A window with a bar, and a page that holds a post with its button and, in a box, a page of its own.
    private static let whole = [
        element("window", "AXWindow", .window, depth: 0), element("bar", "AXToolbar", depth: 1, in: "window"),
        element("reload", "AXButton", .button, depth: 2, in: "bar"), element("page", "AXWebArea", .other, depth: 1, in: "window"),
        element("post", "AXGroup", depth: 2, in: "page"), element("reply", "AXButton", .button, depth: 3, in: "post"),
        element("box", "AXGroup", depth: 2, in: "page"), element("inner", "AXWebArea", .other, depth: 3, in: "box"),
        element("send", "AXButton", .button, depth: 4, in: "inner"),
    ]

    @Test("by the parent each one names, or by the order and the depth when that one was left out")
    func holders() throws {
        let silent = Self.whole.map { one in
            var one = one
            one.parent = nil
            return one
        }
        let leftOut = Self.whole.filter { !["bar", "post", "inner"].contains($0.id.rawValue) }
        func names(_ id: String, in elements: [ScreenElement]) throws -> [String] {
            let one = try #require(elements.first { $0.id.rawValue == id })
            return ScreenTree(screen(elements)).holders(of: one).map(\.id.rawValue)
        }
        for elements in [Self.whole, silent] {
            #expect(try names("reload", in: elements) == ["bar", "window"])
            #expect(try names("reply", in: elements) == ["post", "page", "window"])
            #expect(try names("send", in: elements) == ["inner", "box", "page", "window"])
            #expect(try names("window", in: elements).isEmpty)
        }
        #expect(try names("reload", in: leftOut) == ["window"])
        #expect(try names("reply", in: leftOut) == ["page", "window"])
        #expect(try names("send", in: leftOut) == ["box", "page", "window"])
    }

    @Test("everything inside, in reading order, and nothing beside")
    func inside() throws {
        let tree = ScreenTree(screen(Self.whole))
        func names(_ id: String) throws -> [String] { tree.inside(try #require(Self.whole.first { $0.id.rawValue == id })).map(\.id.rawValue) }
        #expect(try names("page") == ["post", "reply", "box", "inner", "send"])
        #expect(try names("post") == ["reply"])
        #expect(try names("send").isEmpty)
        #expect(tree.inside(element("another", "AXGroup", depth: 1)).isEmpty)
        #expect(tree.holders(of: element("another", "AXGroup", depth: 1)).isEmpty)
    }

    /// What says that it is inside itself, or inside something read later, is inside nothing: the walk always ends.
    @Test("a parent that comes after is none")
    func impossible() {
        let around = [element("one", "AXGroup", depth: 0, in: "two"), element("two", "AXGroup", depth: 1, in: "one"), element("self", "AXGroup", depth: 0, in: "self")]
        let tree = ScreenTree(screen(around))
        #expect(tree.holders(of: around[0]).isEmpty && tree.holders(of: around[2]).isEmpty)
        #expect(tree.holders(of: around[1]).map(\.id.rawValue) == ["one"])
        #expect(tree.inside(around[2]).isEmpty)
    }

    @Test("the page an element is in is the whole one")
    func page() {
        let tree = ScreenTree(screen(Self.whole))
        #expect(tree.page(of: Self.whole[8])?.id.rawValue == "page" && tree.page(of: Self.whole[5])?.id.rawValue == "page")
        #expect(tree.page(of: Self.whole[2]) == nil, "the bar of the browser is in none")
    }

    @Test("of a page, what the window shows")
    func area() {
        func area(_ page: Rect?, scroll: Rect?) -> Rect? {
            let around = [
                element("window", "AXWindow", .window, depth: 0, frame: Rect(x: 0, y: 0, width: 1_000, height: 700)),
                element("scroll", "AXScrollArea", depth: 1, in: "window", frame: scroll), element("page", "AXWebArea", .other, depth: 2, in: "scroll", frame: page),
            ]
            return ScreenTree(screen(around)).visibleArea(of: around[2])
        }
        let long = Rect(x: 0, y: -2_000, width: 1_000, height: 9_000)
        #expect(area(long, scroll: Rect(x: 0, y: 80, width: 1_000, height: 620)) == Rect(x: 0, y: 80, width: 1_000, height: 620))
        #expect(area(long, scroll: nil) == Rect(x: 0, y: 0, width: 1_000, height: 700))
        #expect(area(long, scroll: Rect(x: 0, y: 0, width: 0, height: 0)) == Rect(x: 0, y: 0, width: 1_000, height: 700), "it says nothing")
        #expect(area(nil, scroll: nil) == nil)
    }

    @Test("dialogs, of the system and of a page")
    func dialogs() {
        for raw in ["AXSheet", "AXPopover"] { #expect(ScreenTree.isDialog(element("d", raw, depth: 1))) }
        for subrole in ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"] {
            #expect(ScreenTree.isDialog(element("d", "AXGroup", depth: 1, subrole: subrole)), "\(subrole)")
        }
        for subrole in ["AXApplicationAlert", "AXLandmarkMain", "AXDocumentArticle", nil] {
            #expect(!ScreenTree.isDialog(element("d", "AXGroup", depth: 1, subrole: subrole)), "\(subrole ?? "none")")
        }
    }
}

@Suite("A text that fills its page is a document")
struct DocumentPageTests {
    /// A page as a browser gives it: `page` is how it is called, and `more` what is in it besides the text.
    private static func isADocument(
        _ field: ScreenElement? = nil, page: String? = "Relatório", more: [ScreenElement] = [text], title: String? = nil,
        change: (inout AccessibilitySnapshot) -> Void = { _ in }
    ) -> Bool {
        let field = field ?? body()
        var snapshot = screen([
            element("window", "AXWindow", .window, depth: 0, frame: Rect(x: 0, y: 0, width: 1_000, height: 700)),
            element("page", "AXWebArea", .other, depth: 1, in: "window", label: page, frame: Rect(x: 0, y: 80, width: 1_000, height: 620)), field,
        ] + more, title: title)
        change(&snapshot)
        return DocumentPage.isADocument(field, in: snapshot, tree: ScreenTree(snapshot))
    }
    private static func body(_ label: String? = "Conteúdo do documento", _ role: ElementRole = .textArea, height: Double = 540, isEnabled: Bool = true) -> ScreenElement {
        element("body", "AXTextArea", role, depth: 2, in: "page", label: label, frame: Rect(x: 0, y: 160, width: 1_000, height: height), isEnabled: isEnabled)
    }
    private static let text = element("text", "AXStaticText", .staticText, depth: 2, in: "page", label: "Salvo agora")
    private static func button(_ name: String, subrole: String? = nil) -> ScreenElement {
        element("button", "AXButton", .button, depth: 2, in: "page", subrole: subrole, label: name, frame: Rect(x: 880, y: 100, width: 100, height: 30))
    }

    @Test("by its shape, whatever it is called")
    func shape() {
        for name in ["Relatório", nil] { #expect(Self.isADocument(page: name) && Self.isADocument(Self.body(nil), page: name), "\(name ?? "none")") }
        for name in ["Negrito", "Compartilhar", "Imprimir", "Adicionar comentário", "Bold", "Share", "Print", "Add comment"] {
            #expect(Self.isADocument(more: [Self.text, Self.button(name)]), "\(name)")
        }
        #expect(!Self.isADocument(Self.body(height: 300)), "less than half of the page")
        #expect(!Self.isADocument(Self.body(nil, .textField)) && !Self.isADocument(Self.body(nil, .comboBox)), "one line")
        #expect(!Self.isADocument(Self.body(isEnabled: false)))
        #expect(!Self.isADocument(Self.body("Pesquisar no documento", .textArea)) || !SafetyTextAnalysis.isSearchField(Self.body("Pesquisar no documento")))
    }

    @Test("not beside a button that sends, publishes, comments, pays, confirms or accepts", arguments: [
        "Enviar", "Publicar", "Comentar", "Responder", "Pagar", "Comprar", "Confirmar", "Aceitar", "Concordo", "Salvar e enviar", "Revisar e publicar",
        "Finalizar pedido", "Send", "Publish", "Comment", "Reply", "Pay", "Buy now", "Confirm", "Accept", "I agree", "Submit", "Save and send",
        "Review & publish", "Place order",
    ])
    func buttons(name: String) {
        #expect(!Self.isADocument(more: [Self.text, Self.button(name)]))
    }

    @Test("not where somebody is written to, nor where Return runs a command", arguments: [
        "Mensagem", "Escreva um comentário", "Sua resposta", "Message", "Add a comment", "Your reply", "Terminal", "Console", "Linha de comando", "Command line",
    ])
    func names(name: String) {
        #expect(!Self.isADocument(Self.body(name)))
    }

    @Test("the name of the page or of the window may say that it is a terminal")
    func terminals() {
        #expect(!Self.isADocument(page: "Terminal web") && !Self.isADocument(title: "bash em servidor") && !Self.isADocument(page: "Cloud Shell"))
        #expect(Self.isADocument(title: "Relatório de vendas"))
    }

    @Test("not on a page that was not read whole, or with something open over it")
    func unread() {
        #expect(!Self.isADocument { $0.truncated = true })
        // Only the controls: a dialog would not be known. A page that has nothing else was still read whole.
        #expect(!Self.isADocument(more: [Self.button("Negrito")]) { $0.offscreenLeftOut = true })
        #expect(Self.isADocument { $0.offscreenLeftOut = true } && Self.isADocument(more: [Self.button("Negrito")]) && Self.isADocument(more: []))
        #expect(!Self.isADocument(more: [Self.text, element("open", "AXGroup", depth: 2, in: "page", subrole: "AXApplicationDialog")]))
        #expect(!Self.isADocument(more: [Self.text, element("open", "AXMenu", .menu, depth: 2, in: "page")]))
        // Out of any page, it is the text of an application, which has rules of its own.
        #expect(!Self.isADocument { $0.elements.remove(at: 1) })
    }

    /// What is written in the text, and the button of a comment away from it, do not send the document.
    @Test("a comment beside it, and its own words, are not its buttons")
    func comments() {
        let comment = element("comment", "AXGroup", depth: 2, in: "page", subrole: "AXDocumentArticle")
        var reply = Self.button("Responder")
        (reply.parent, reply.depth, reply.frame) = (comment.id, 3, Rect(x: 880, y: 20, width: 100, height: 30))
        #expect(Self.isADocument(more: [Self.text, comment, reply]))
        reply.parent = nil
        reply.depth = 2
        #expect(!Self.isADocument(more: [Self.text, reply]), "of the page itself")
        let words = element("words", "AXLink", .link, depth: 3, in: "body", label: "Enviar o relatório na sexta")
        #expect(Self.isADocument(more: [words, Self.text]))
    }
}
