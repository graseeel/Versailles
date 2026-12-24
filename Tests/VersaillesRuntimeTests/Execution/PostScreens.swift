import Foundation
import VersaillesCore
@testable import VersaillesRuntime

/// Invented screens in the shape browsers and apps give them: a list of posts, a post by itself, a video, a shop, an inbox and
/// a repository. Each button's id says whose it is ("like.1"), so a test reads which item was pressed.
enum PostScreens {
    static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
    static let page = Rect(x: 0, y: 80, width: 1_440, height: 820)

    struct Node {
        var id: String
        var role: ElementRole
        var raw: String
        var label: String?
        var value: String?
        var subrole: String?
        var frame: Rect
        var isEnabled = true
        var isFocused = false
        var placeholder: String?
        var kids: [Node] = []
    }

    static func button(_ id: String, _ label: String, at x: Double, _ y: Double, pressed: Bool? = nil, opensMenu: Bool = false, enabled: Bool = true) -> Node {
        let role: ElementRole = pressed != nil ? .checkbox : opensMenu ? .popUpButton : .button
        let raw = pressed != nil ? "AXCheckBox" : opensMenu ? "AXPopUpButton" : "AXButton"
        return Node(id: id, role: role, raw: raw, label: label, value: pressed.map { $0 ? "1" : "0" }, frame: Rect(x: x, y: y, width: 60, height: 30), isEnabled: enabled)
    }

    static func text(_ id: String, _ words: String, at x: Double, _ y: Double) -> Node {
        Node(id: id, role: .staticText, raw: "AXStaticText", value: words, frame: Rect(x: x, y: y, width: 400, height: 20))
    }

    static func link(_ id: String, _ words: String, at x: Double, _ y: Double) -> Node {
        Node(id: id, role: .link, raw: "AXLink", label: words, frame: Rect(x: x, y: y, width: 100, height: 20))
    }

    static func group(_ id: String, _ frame: Rect, label: String? = nil, subrole: String? = nil, raw: String = "AXGroup", _ kids: [Node]) -> Node {
        Node(id: id, role: raw == "AXRow" ? .row : raw == "AXList" ? .list : raw == "AXGroup" ? .group : .other, raw: raw, label: label, subrole: subrole, frame: frame, kids: kids)
    }

    /// `generation` goes in every id: a new reading numbers its elements anew.
    static func screen(_ title: String, _ nodes: [Node], generation: Int = 1, page: Rect = page) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        func add(_ node: Node, depth: Int, parent: ElementID?) {
            let id = ElementID(rawValue: "\(generation)/\(node.id)")
            elements.append(ScreenElement(
                id: id, role: node.role, rawRole: node.raw, subrole: node.subrole, label: node.label, value: node.value, placeholder: node.placeholder,
                frame: node.frame, isEnabled: node.isEnabled, isFocused: node.isFocused, actions: ["AXPress"], parent: parent, depth: depth, app: app))
            for kid in node.kids { add(kid, depth: depth + 1, parent: id) }
        }
        add(Node(id: "window", role: .window, raw: "AXWindow", label: title, frame: Rect(x: 0, y: 0, width: 1_440, height: 900),
                 kids: [button("browser", "Adicionar aos favoritos", at: 1_300, 40),
                        Node(id: "address", role: .textField, raw: "AXTextField", label: "Barra de endereço", value: "site.example/inicio",
                             frame: Rect(x: 200, y: 40, width: 900, height: 30)),
                        Node(id: "page", role: .other, raw: "AXWebArea", label: title, frame: page, kids: nodes)]), depth: 0, parent: nil)
        return AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000),
                                     focusedElement: elements.first(where: \.isFocused)?.id)
    }

    static func name(_ id: ElementID) -> String { String(id.rawValue.drop { $0 != "/" }.dropFirst()) }

    // MARK: - Posts

    struct Post: Sendable {
        var author: String
        var handle: String
        var words: String
        var liked = false
        var saved = false
        var reposted = false
        var top: Double
        var height: Double = 260
        var time = "2 h"
        var reposts = 6
    }

    static let posts = [
        Post(author: "Débora Lima", handle: "debora", words: "Hoje eu testei um foguete de papel no parque", top: 120),
        Post(author: "Davi Rocha", handle: "davi", words: "Receita de pão de queijo que nunca falha", top: 390),
        Post(author: "Caio Prado", handle: "caio", words: "O telescópio novo chegou e a lua está linda", top: 660),
    ]

    static func article(_ index: Int, _ post: Post, english: Bool = false) -> Node {
        let bar = post.top + post.height - 40, x = 420.0
        return group("item.\(index)", Rect(x: 400, y: post.top, width: 600, height: post.height),
                     label: "\(post.author) \(english ? "Verified account" : "Conta verificada") @\(post.handle) \(post.time) \(post.words)", subrole: "AXDocumentArticle", [
            button("more.\(index)", english ? "More" : "Mais", at: 940, post.top + 10, opensMenu: true),
            link("time.\(index)", post.time, at: x + 200, post.top + 10), link("author.\(index)", "@\(post.handle)", at: x + 100, post.top + 10),
            text("words.\(index)", post.words, at: x, post.top + 60),
            group("bar.\(index)", Rect(x: x, y: bar, width: 500, height: 30), label: english ? "10 replies, \(post.reposts) reposts, 488 likes" : "10 respostas, \(post.reposts) reposts, 488 gostos, 451 itens salvos", [
                button("reply.\(index)", english ? "10 Replies. Reply" : "10 Respostas. Responder", at: x, bar),
                button("repost.\(index)", post.reposted ? (english ? "7 reposts. Reposted" : "7 reposts. Repostado") : "\(post.reposts) reposts. Repost", at: x + 80, bar, opensMenu: true),
                button("like.\(index)", post.liked ? (english ? "489 Likes. Liked" : "489 curtidas. Curtiu") : (english ? "488 Likes. Like" : "488 curtidas. Curtir"), at: x + 160, bar, pressed: post.liked),
                button("explain.\(index)", english ? "Explain this post" : "Explique este post", at: x + 240, bar),
            ]),
            button("save.\(index)", post.saved ? (english ? "Remove from saved items" : "Remover dos itens salvos") : (english ? "Bookmark" : "Salvar post"), at: x + 320, bar, pressed: post.saved),
            button("share.\(index)", english ? "Share" : "Compartilhar", at: x + 400, bar, opensMenu: true),
        ])
    }

    static func feed(_ posts: [Post] = posts, english: Bool = false, generation: Int = 1) -> AccessibilitySnapshot {
        screen(english ? "Home" : "Página inicial", posts.enumerated().map { article($0, $1, english: english) }, generation: generation)
    }

    /// The page of one post, with the replies under it, and the field to reply that is always there.
    static func single() -> AccessibilitySnapshot {
        var main = posts[0]
        main.height = 420
        var replies = [posts[1], posts[2]]
        (replies[0].top, replies[1].top) = (620, 890)
        let composer = group("composer", Rect(x: 400, y: 550, width: 600, height: 60), [
            Node(id: "composer.field", role: .textArea, raw: "AXTextArea", label: "Postar sua resposta", frame: Rect(x: 420, y: 560, width: 400, height: 40)),
            button("composer.send", "Responder", at: 900, 560, enabled: false),
        ])
        return screen("Débora Lima no Mural: “Hoje eu testei um foguete de papel no parque”", [article(0, main), composer, article(1, replies[0]), article(2, replies[1])])
    }

    // MARK: - Others

    static func video(liked: Bool = false, following: Bool = false) -> AccessibilitySnapshot {
        screen("Como dobrar um origami - Vídeos", [
            group("main", Rect(x: 0, y: 80, width: 960, height: 820), [
                text("title", "Como dobrar um origami", at: 20, 600),
                group("owner", Rect(x: 20, y: 640, width: 400, height: 40), [
                    link("channel", "Oficina da Lia", at: 20, 640),
                    button("follow", following ? "Inscrito" : "Inscrever-se em Oficina da Lia", at: 300, 640),
                ]),
                group("thumbs", Rect(x: 500, y: 640, width: 200, height: 40), [
                    button("like", "Gostei", at: 500, 640, pressed: liked), button("dislike", "Não gostei", at: 580, 640, pressed: false),
                ]),
                button("save", "Salvar", at: 720, 640),
            ]),
            group("comments", Rect(x: 0, y: 860, width: 960, height: 400), (0..<2).map { index in
                let top = 870 + Double(index) * 80
                return group("comment.\(index)", Rect(x: 0, y: top, width: 900, height: 70), [
                    text("who.\(index)", index == 0 ? "Muito bom o passo final" : "Consegui de primeira", at: 20, top),
                    button("commentLike.\(index)", "Marcar este comentário como \"Gostei\"", at: 20, top + 30, pressed: false),
                    button("commentReply.\(index)", "Responder", at: 100, top + 30),
                ])
            }),
        ])
    }

    static func shop(kept: Set<Int> = []) -> AccessibilitySnapshot {
        screen("Loja", ["Caneca azul", "Caneca verde", "Prato fundo"].enumerated().map { index, name in
            let x = 40 + Double(index) * 400
            // No article and no list: the item is the group that repeats.
            return group("item.\(index)", Rect(x: x, y: 200, width: 360, height: 400), [
                group("info.\(index)", Rect(x: x, y: 420, width: 360, height: 60), [link("name.\(index)", name, at: x, 420), text("price.\(index)", "R$ 39,90", at: x, 450)]),
                group("actions.\(index)", Rect(x: x, y: 500, width: 360, height: 40), [
                    button("save.\(index)", kept.contains(index) ? "Remover dos favoritos" : "Adicionar aos favoritos", at: x, 500),
                    button("buy.\(index)", "Comprar", at: x + 100, 500),
                ]),
            ])
        })
    }

    static func inbox(starred: Set<Int> = []) -> AccessibilitySnapshot {
        screen("Entrada", [group("list", Rect(x: 0, y: 100, width: 1_000, height: 300), raw: "AXTable", ["Ana Luz", "Bento Reis", "Clara Dias"].enumerated().map { index, name in
            let y = 100 + Double(index) * 60
            return group("row.\(index)", Rect(x: 0, y: y, width: 1_000, height: 60), raw: "AXRow", [
                button("save.\(index)", starred.contains(index) ? "Com estrela" : "Sem estrela", at: 10, y, pressed: starred.contains(index)),
                text("from.\(index)", name, at: 100, y), text("subject.\(index)", index == 1 ? "Orçamento da festa" : "Fotos da viagem", at: 300, y),
            ])
        })])
    }

    static func repository(starred: Bool = false) -> AccessibilitySnapshot {
        screen("lia/origami", [group("head", Rect(x: 0, y: 100, width: 1_200, height: 60), [
            link("name", "lia/origami", at: 20, 100), button("watch", "Watch", at: 800, 100),
            button("save", starred ? "Unstar this repository (120)" : "Star this repository (119)", at: 900, 100),
        ])])
    }
}
