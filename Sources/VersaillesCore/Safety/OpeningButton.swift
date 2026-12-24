import Foundation

/// A button whose whole name may only open something: the place to write an answer ("Responder", "Reply All"), or the menu that
/// shares ("Compartilhar"). The lists are closed: "Enviar convite", "Compartilhar tela" and "Reply and pay" are not here.
///
/// The name alone proves nothing: with an answer written beside it, the same button sends it. Whoever reads the screen says
/// that nothing is (`StepSurroundings.onlyOpens`), and the gate believes it only for these names.
public enum OpeningButton {
    public enum Kind: Sendable, Hashable { case writing, sharing }

    public static func kind(of element: ScreenElement?) -> Kind? {
        // A row or a text is content: a message may be called "Responder".
        guard let element, ![.row, .cell, .list, .staticText, .textField, .textArea, .comboBox].contains(element.role) else { return nil }
        // An answer ready to go may be in the value: "Responder", with "Obrigado!" or with a thumb up.
        let shown = [element.title, element.label, element.value].compactMap { $0.map(ShortcutHint.removed) }
        let names = shown.map(words).filter { !$0.isEmpty }
        // What it explains besides its name may say that it does more.
        guard !names.isEmpty, !shown.joined().unicodeScalars.contains(where: { $0.properties.generalCategory == .otherSymbol }),
              sending.isDisjoint(with: element.help.map(words) ?? []) else { return nil }
        if names.allSatisfy({ writing.contains($0.joined(separator: " ")) }) { return .writing }
        return names.allSatisfy(onlyShares) ? .sharing : nil
    }

    /// Whether the name begins as one that opens, whatever comes after it: "Responder a Ana". The press may still be the one that sends.
    public static func mayOpen(_ element: ScreenElement?) -> Bool {
        RequestIntent.words(SafetyTextAnalysis.visibleLabel(element)).first.map(openers.contains) == true
    }
    private static let openers = ActionVerbs.forward.union(ActionVerbs.forms(["responder", "comentar"])).union(["reply", "comment"])

    /// "Compartilhar", "Share this article": nobody in particular, and nothing that gives access to a file or shows the screen.
    /// "Share post" may be what publishes the one being made; "Share this post" speaks of one that is there.
    private static func onlyShares(_ words: [String]) -> Bool {
        guard let verb = words.first, ["compartilhar", "share"].contains(verb) else { return false }
        switch words.count {
        case 1: return true
        case 2: return pages.contains(words[1])
        case 3: return pages.contains(words[2]) && ["o", "a", "the"].contains(words[1])
            || pages.union(posts).contains(words[2]) && ["este", "esta", "this"].contains(words[1])
        default: return false
        }
    }

    /// Without how many there are already: "Comentar (12)".
    private static func words(_ text: String) -> [String] {
        RequestIntent.words(SafetyTextAnalysis.normalized(text)).filter { !$0.allSatisfy(\.isNumber) }
    }

    private static let writing: Set<String> = [
        "responder", "responder a todos", "responder para todos", "responder mensagem", "responder a mensagem", "responder e mail",
        "responder na conversa", "responder no topico", "encaminhar", "encaminhar mensagem", "encaminhar e mail", "comentar",
        "reply", "reply all", "reply to all", "reply to message", "reply in thread", "forward", "forward message", "forward email", "comment",
    ]
    private static let pages: Set<String> = ["pagina", "artigo", "noticia", "page", "article"]
    private static let posts: Set<String> = [
        "post", "publicacao", "postagem", "tweet", "video", "foto", "imagem", "photo", "picture", "image",
    ]
    private static let sending: Set<String> = ActionVerbs.forms(["enviar", "mandar", "publicar", "postar", "tuitar", "tweetar"])
        .union(["send", "sends", "publish", "publishes", "post", "posts", "submit", "submits", "tweet", "tweets"])
}
