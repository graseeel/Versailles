import Foundation

/// The clicks that run without a question when a loudspeaker may have asked for them.
///
/// A video that says the name can name any button. What a button does is only known for a few kinds, so those are listed
/// and every other one waits: going somewhere, playing, scrolling, showing more, closing a notice, a tab, full screen. A
/// harmless verb counts only with a thing known too: "Abrir menu", not "Abrir portão".
/// Content (a row, a song, a headline, a field) opens or takes the cursor, unless it has no name (the icon that sends often
/// is an image or a group with none), or its text is a command, an answer ("OK") or somebody's own word ("Eu aceito").
enum HarmlessClick {
    /// `isInsidePage`: the element belongs to a page, whose tabs are read as buttons.
    static func isHarmless(_ element: ScreenElement?, isInsidePage: Bool = false) -> Bool {
        guard let element else { return false }
        if startsADownload(element) { return false }
        switch element.role {
        case .tab:
            return !isInsidePage || saysHarmless(element) || onlyNamesThings(element)
        case .textField, .textArea, .comboBox, .window, .scrollArea, .menuBar, .list: return true
        case .link, .staticText, .row, .cell, .image, .group, .toolbar:
            return saysHarmless(element) || namesContent(element) && !opensWithACommand(element)
        case .button, .menuItem, .menu, .popUpButton, .checkbox, .radio, .slider, .other:
            if let subrole = element.subrole, harmlessSubroles.contains(subrole) { return true }
            return element.rawRole == "AXDisclosureTriangle" || saysHarmless(element)
        }
    }

    /// Whether the text of a link or its address ends in an installer or an archive: opening it brings a file in.
    static func startsADownload(_ element: ScreenElement) -> Bool {
        [element.title, element.label, element.value, element.help].contains { text in
            guard let text else { return false }
            return text.lowercased().split(whereSeparator: { $0.isWhitespace || "()[]?#&\"'".contains($0) }).contains { word in
                downloads.contains { word.hasSuffix(".\($0)") }
            }
        }
    }

    static func startsADownload(_ url: URL) -> Bool { downloads.contains(url.pathExtension.lowercased()) }

    private static let downloads: Set<String> = [
        "dmg", "pkg", "mpkg", "zip", "app", "iso", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "xip", "command", "sh", "exe", "msi", "jar",
    ]
    private static let harmlessSubroles: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXIncrementPage", "AXDecrementPage", "AXIncrementArrow",
        "AXDecrementArrow", "AXTabButton",
    ]

    private static func labels(_ element: ScreenElement) -> [[String]] {
        // A text says itself in its value.
        [element.title, element.label, element.role == .staticText ? element.value : nil].compactMap { $0 }.map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) }.filter { !$0.isEmpty }
    }

    /// Every label it has says something harmless; one with none says nothing.
    private static func saysHarmless(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy(isHarmless)
    }

    private static func isHarmless(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        if wholeLabels.contains(joined) { return true }
        guard let first = words.first, verbs.contains(first) else { return false }
        // "Abrir conta", "Ver e aceitar", "Reproduzir e gravar", "Mais 1".
        let rest = words.dropFirst().filter { !joining.contains($0) }
        return rest.allSatisfy { verbs.contains($0) || things.contains($0) || $0.allSatisfy(\.isNumber) }
            && (rest.isEmpty || rest.contains { !$0.allSatisfy(\.isNumber) })
    }

    /// A tab named after what it shows: "Comentários", "Fotos e vídeos".
    private static func onlyNamesThings(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy { $0.allSatisfy { things.contains($0) || joining.contains($0) } }
    }

    /// It has a name, and no name it has only answers, says what kind of thing it is, or gives a short order.
    private static func namesContent(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && !labels.contains { words in
            noContent.contains(words.joined(separator: " ")) || givesAShortOrder(words)
        }
    }

    /// "Adicionar ao carrinho", "Abrir portão", "Mais 1 no carrinho". A title may open with the same verbs, but is longer; the
    /// words that only say where ("Back to Black", "Mais que a mim") need a number to be an order.
    private static func givesAShortOrder(_ words: [String]) -> Bool {
        guard let first = words.first, words.count <= 4, !isHarmless(words) else { return false }
        if commands.contains(first) { return true }
        return verbs.contains(first) && (!directions.contains(first) || words.contains { $0.allSatisfy(\.isNumber) })
    }

    /// "Eu aceito", "Quero participar": whoever clicks says it. A headline may open the same way ("Eu e meu cachorro na
    /// praia…"), so a long one counts only when a command follows.
    /// `shortest`: up to how many words it counts whatever follows.
    private static func speaksForThePerson(_ words: [String], shortest: Int = 4) -> Bool {
        let rest = words.drop { ownWords.contains($0) }
        guard rest.count < words.count else { return false }
        return words.count <= shortest || rest.first.map(commands.contains) ?? true
    }

    private static func opensWithACommand(_ element: ScreenElement) -> Bool {
        // A row is often a song or a subject ("Eu te amo"): there only the order counts.
        let shortest = [.row, .cell].contains(element.role) ? 1 : 4
        if labels(element).contains(where: { speaksForThePerson($0, shortest: shortest) }) { return true }
        if ItemName.isName(element) { return false }
        return labels(element).contains { words in
            // A headline may open with a verb; a command is short.
            guard let first = words.first, words.count <= 6 else { return false }
            return commands.contains(first) || (words.count <= 3 && !consequences.isDisjoint(with: words))
        }
    }

    private static let verbs: Set<String> = ActionVerbs.forms([
        "abrir", "voltar", "avancar", "mostrar", "exibir", "visualizar", "buscar", "pesquisar", "procurar", "filtrar", "recarregar", "tocar",
        "pausar", "pular", "rolar", "expandir", "recolher", "fechar", "dispensar", "ocultar", "esconder", "ampliar", "reduzir",
        "minimizar", "maximizar", "navegar", "explorar",
    ]).union([
        "ver", "veja", "ler", "leia", "ir", "reproduzir", "reproduza", "open", "view", "see", "show", "read", "search", "find", "filter",
        "reload", "refresh", "play", "pause", "skip", "replay", "scroll", "expand", "collapse", "close", "dismiss", "hide", "browse",
        "explore", "back", "next", "previous", "proximo", "proxima", "anterior", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
    ])

    private static let directions: Set<String> = [
        "back", "next", "previous", "proximo", "proxima", "anterior", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
    ]

    /// Names that say nothing of what a click does.
    private static let noContent: Set<String> = [
        "ok", "okay", "sim", "yes", "pronto", "done", "feito", "certo", "image", "imagem", "icon", "icone", "button", "botao", "link", "group", "grupo",
    ]

    private static let wholeLabels: Set<String> = [
        "ok entendi", "entendi", "got it", "agora nao", "not now", "depois", "later", "maybe later", "cancelar", "cancel", "x", "×", "tela cheia",
        "sair da tela cheia", "full screen", "fullscreen", "exit full screen", "enter full screen", "nova aba", "new tab", "nova janela",
        "new window", "inicio", "home", "menu", "caixa de entrada", "inbox", "rascunhos", "drafts", "enviados", "favoritos", "favorites",
        "biblioteca", "library", "historico", "history", "ajuda", "help", "detalhes", "details", "saiba mais", "learn more", "legendas",
        "captions", "subtitles", "volume", "go back", "go forward", "topo", "go to top", "calendario", "calendar", "hoje", "today",
        "barra lateral", "sidebar", "resultados", "results", "todas as notas", "all notes", "carregar mais", "load more", "aumentar volume", "diminuir volume",
        "volume up", "volume down", "faixa anterior", "video anterior", "pagina anterior", "episodio anterior",
    ]

    private static let ownWords: Set<String> = [
        "sim", "yes", "eu", "nos", "tenho", "estou", "quero", "queremos", "desejo", "vou", "vamos", "gostaria", "de", "i", "we", "want", "would", "like", "to", "will", "ll", "d", "m",
    ]

    /// What a harmless verb may act on: parts of a window, of a page and of a player, and content to look at.
    private static let things: Set<String> = [
        "menu", "menus", "pagina", "paginas", "page", "pages", "janela", "window", "painel", "panel", "barra", "bar", "lateral", "sidebar",
        "lista", "list", "tela", "cheia", "screen", "full", "topo", "top", "inicio", "home", "fim", "final", "end", "secao", "section", "item",
        "itens", "items", "tudo", "todos", "todas", "all", "menos", "less", "outros", "outras", "outro", "outra", "other", "others", "recente", "recentes",
        "recent", "novo", "nova", "novos", "novas", "new", "detalhe", "detalhes", "details", "descricao", "description", "informacoes", "info",
        "information", "opcoes", "options", "filtro", "filtros", "filters", "aviso", "avisos", "alerta", "banner", "dica", "dicas", "tip", "tips",
        "popup", "notificacao", "notificacoes", "notification", "notifications", "anuncio", "anuncios", "ad", "ads", "abertura", "introducao", "intro",
        "creditos", "credits", "resumo", "recap", "video", "videos", "musica", "musicas", "song", "songs", "faixa", "track", "album", "albuns",
        "playlist", "playlists", "episodio", "episodios", "episode", "episodes", "capitulo", "capitulos", "chapter", "chapters", "temporada", "season",
        "trailer", "letra", "letras", "lyrics", "foto", "fotos", "photo", "photos", "imagem", "imagens", "image", "images", "mapa", "map", "segundo",
        "segundos", "seconds", "minuto", "minutos", "minutes", "comentario", "comentarios", "comment", "comments", "resposta", "respostas", "reply",
        "replies", "resultado", "resultados", "results", "mensagem", "mensagens", "message", "messages", "conversa", "conversas", "conversation",
        "nota", "notas", "note", "notes", "noticia", "noticias", "news", "artigo", "artigos", "article", "avaliacoes", "reviews", "pasta", "pastas",
        "folder", "folders", "documento", "documentos", "document", "documents", "arquivo", "arquivos", "file", "files", "historico", "history",
        "favoritos", "favorites", "biblioteca", "library", "calendario", "calendar", "agenda", "mes", "month", "semana", "week", "dia", "day", "ano",
        "year", "legenda", "legendas", "captions", "subtitles", "transcricao", "transcript", "texto", "text", "busca", "pesquisa", "ajuda", "help",
        "perfil", "profile", "caixa", "entrada", "inbox", "traducao", "translation", "sobre", "about", "elenco", "cast", "especificacoes",
        "specifications", "visao", "geral", "overview",
    ]
    private static let joining: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "de", "da", "do", "das", "dos", "no", "na", "nos", "nas", "em", "para", "por", "e", "ao", "the", "an",
        "of", "in", "on", "to", "and", "s",
    ]

    /// Things a harmless verb still turns into a commitment.
    private static let consequences: Set<String> = [
        "conta", "contas", "account", "microfone", "microphone", "mic", "camera", "gravacao", "recording", "transmissao", "live", "chamada",
        "call", "reuniao", "meeting", "aposta", "bet", "lance", "bid", "voto", "vote", "termos", "terms", "wallet", "carteira", "publico",
        "public", "senha", "password", "terminal", "instalador", "installer", "merge", "deploy",
    ]

    /// Every order the assistant or a page knows, less the harmless ones.
    private static let commands: Set<String> = CalledByName.imperatives.union(ActionVerbs.forms([
        "aceitar", "concordar", "seguir", "denunciar", "redefinir", "apostar", "votar", "ativar", "desativar", "tornar", "confirmar", "finalizar",
        "concluir", "autorizar", "permitir", "assinar", "cadastrar", "participar", "ingressar", "atender", "bloquear", "desfazer", "restaurar",
        "resgatar", "sacar", "depositar", "criar", "gravar", "encerrar", "iniciar", "arquivar", "curtir", "inscrever", "conectar", "vincular",
        "aplicar", "continuar", "prosseguir", "aprovar", "rejeitar", "recusar", "substituir", "baixar", "instalar", "formatar", "liberar",
        "descadastrar", "desinscrever", "desassinar", "adicionar", "destravar", "destrancar", "travar", "trancar", "ligar", "desligar",
    ])).union([
        "unsubscribe", "opt", "desinscreva", "desinscrevo",
        "aceito", "concordo", "accept", "agree", "follow", "unfollow", "report", "reset", "bet", "vote", "connect", "merge", "deploy", "enable",
        "disable", "join", "leave", "end", "start", "approve", "reject", "decline", "claim", "withdraw", "deposit", "confirm", "submit",
        "register", "sign", "apply", "like", "subscribe", "unfriend", "block", "restore", "grant", "allow", "continue", "proceed", "add", "lock", "unlock", "dar", "fazer",
        "make", "place", "go",
    ]).subtracting(verbs)
}
