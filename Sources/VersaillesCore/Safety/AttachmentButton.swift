/// A button that takes out, or changes, what was put in an answer besides its words: "Remover foto", "Discard recording",
/// "Remover orçamento.pdf". Beside one there is something to send even with the text box empty; a picture alone proves nothing, since
/// it may be the one of the post.
public enum AttachmentButton {
    /// The name says what it takes out.
    public static func takesOut(_ element: ScreenElement) -> Bool {
        names(of: element).contains { name in
            let words = words(name)
            guard let verb = words.first, verbs.contains(verb), words.allSatisfy({ !ofSomethingElse.contains($0) }) else { return false }
            return namesAFile(name) || words.dropFirst().first { !between.contains($0) && !$0.allSatisfy(\.isNumber) }.map(attachable.contains) == true
        }
    }

    /// "Remover", "Delete": it takes something out, and only the place says what.
    public static func takesOutWithoutSayingWhat(_ element: ScreenElement) -> Bool {
        let names = names(of: element).map(words)
        return !names.isEmpty && names.allSatisfy { $0.count == 1 && bare.contains($0[0]) }
    }

    private static func names(of element: ScreenElement) -> [String] {
        guard ![.row, .cell, .list, .staticText, .textField, .textArea, .comboBox].contains(element.role) else { return [] }
        return [element.title, element.label, element.help].compactMap { $0.map(ShortcutHint.removed) }.filter { !words($0).isEmpty }
    }

    private static func words(_ text: String) -> [String] { RequestIntent.words(SafetyTextAnalysis.normalized(text)) }

    private static func namesAFile(_ name: String) -> Bool {
        SafetyTextAnalysis.normalized(name).split(whereSeparator: \.isWhitespace).contains { word in
            let parts = word.split(separator: ".")
            return parts.count > 1 && parts.last.map { extensions.contains($0.filter(\.isLetter)) || ["mp3", "mp4", "m4a"].contains($0) } == true
        }
    }

    private static let bare = ActionVerbs.forms(["remover", "excluir", "apagar", "eliminar"]).union(["remove", "delete"])
    private static let verbs = bare
        .union(ActionVerbs.forms(["deletar", "descartar", "retirar", "cancelar", "limpar", "trocar", "substituir", "alterar", "mudar"]))
        .union(["discard", "clear", "cancel", "replace", "change", "swap"])
    private static let attachable: Set<String> = [
        "foto", "fotos", "fotografia", "imagem", "imagens", "midia", "midias", "gif", "gifs", "video", "videos", "anexo", "anexos", "arquivo", "arquivos",
        "gravacao", "gravacoes", "audio", "audios", "voz", "figurinha", "figurinhas", "sticker", "stickers", "enquete", "enquetes", "documento", "documentos",
        "previa", "previas", "citacao", "photo", "photos", "picture", "pictures", "image", "images", "media", "attachment", "attachments", "file", "files",
        "recording", "recordings", "voice", "poll", "polls", "document", "documents", "preview", "previews", "quote",
    ]
    /// What may stand between the verb and the thing: "Remover a mensagem de voz", "Remove link preview".
    private static let between: Set<String> = [
        "o", "a", "os", "as", "este", "esta", "esse", "essa", "um", "uma", "de", "do", "da", "mensagem", "nota", "link", "item", "the", "this", "your", "all",
        "attached", "selected", "message", "of",
    ]
    /// The picture of a profile, and what is kept in a list: nothing of an answer.
    private static let ofSomethingElse: Set<String> = [
        "perfil", "capa", "fundo", "favoritos", "salvos", "lista", "playlist", "historico", "album", "colecao", "carrinho", "tarde",
        "profile", "cover", "background", "avatar", "favorites", "favourites", "saved", "list", "history", "collection", "cart", "later",
    ]
    private static let extensions: Set<Substring> = [
        "pdf", "png", "jpg", "jpeg", "gif", "heic", "webp", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "zip", "mov", "wav", "pages", "numbers", "key",
    ]
}
