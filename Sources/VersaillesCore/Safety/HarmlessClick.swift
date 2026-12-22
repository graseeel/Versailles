import Foundation

/// The clicks that run without a question when a loudspeaker may have asked for them.
///
/// A video that says the name can name any button. What a button does is only known for a few kinds, so those are listed
/// and every other one waits: going somewhere, playing, scrolling, showing more, closing a notice, a tab, full screen. A
/// harmless verb counts only with a thing known too: "Abrir menu", not "Abrir portão".
/// Content (a row, a song, a headline, a field) opens or takes the cursor, unless it has no name (the icon that sends often
/// is an image or a group with none), or its text opens with a verb that does something, is an answer ("OK") or somebody's
/// own word ("Eu aceito").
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
        [element.title, element.label, element.role == .staticText ? element.value : nil].compactMap { $0 }.map { RequestIntent.words(SafetyTextAnalysis.normalized(ShortcutHint.removed(from: $0))) }.filter { !$0.isEmpty }
    }

    /// Every label it has says something harmless; one with none says nothing.
    private static func saysHarmless(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy(isHarmless) && !showsAPrice(element)
    }

    /// "Reproduzir ($)": it costs, and the words alone do not say so.
    private static func showsAPrice(_ element: ScreenElement) -> Bool {
        [element.title, element.label].contains { $0?.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol } == true }
    }

    /// Whether all its names only turn on or off the way something is shown ("Sair da tela cheia").
    static func onlySwitchesTheView(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy(switchesTheView)
    }

    private static func isHarmless(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        if wholeLabels.contains(joined) || switchesTheView(words) { return true }
        // "Música anterior": in Portuguese the word that says where may come last.
        if let last = words.last, words.count > 1, ["anterior", "seguinte"].contains(last), words.dropLast().allSatisfy(things.contains) { return true }
        guard let first = words.first, verbs.contains(first) else { return false }
        // "Abrir conta", "Ver e aceitar", "Reproduzir e gravar", "Mais 1".
        let rest = words.dropFirst().filter { !joining.contains($0) }
        return rest.allSatisfy { verbs.contains($0) || things.contains($0) || $0.allSatisfy(\.isNumber) }
            && (rest.isEmpty || rest.contains { !$0.allSatisfy(\.isNumber) })
    }

    /// "Entrar em tela cheia", "Exit full screen mode": it turns on or off only the way a thing is shown.
    /// What it turns on is what counts: "Ativar som" may open a microphone in a call, and waits.
    private static func switchesTheView(_ words: [String]) -> Bool {
        let named = words.drop { switching.contains($0) || joining.contains($0) || modes.contains($0) }.filter { !modes.contains($0) }
        return views.contains(named.joined(separator: " "))
    }

    /// A tab named after what it shows: "Comentários", "Fotos e vídeos".
    private static func onlyNamesThings(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy { $0.allSatisfy { things.contains($0) || joining.contains($0) } }
    }

    /// It has a name, and no name it has only answers, says what kind of thing it is, or gives an order.
    private static func namesContent(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && !labels.contains { words in
            noContent.contains(words.joined(separator: " ")) || givesAnOrder(words)
        }
    }

    /// "Adicionar este item ao carrinho", "Abrir o portão da garagem", "Mais um no carrinho": it opens with a verb that does
    /// something, however long it is. A title may open the same way, and then it asks too: better than a video that clicks.
    /// What is only seen or heard ("Ouvir Trem Bala") is content, unless it goes on to an order ("Toque para confirmar").
    private static func givesAnOrder(_ words: [String]) -> Bool {
        guard let first = words.first, !isHarmless(words) else { return false }
        if givesConsent(words) { return true }
        if choosing.contains(first), !committed.isDisjoint(with: words) { return true }
        // "Pôr na sacola", whatever the verb.
        if words.count == 3, let last = words.last, ["carrinho", "sacola", "cesta", "cart"].contains(last) { return true }
        if seeingOrHearing.contains(first) {
            return words.contains(where: here.contains) || zip(words, words.dropFirst()).contains { linking.contains($0) && commands.contains($1) }
        }
        // The words that only say where ("Back to Black", "Mais que a mim") need a number to be an order.
        if directions.contains(first) {
            return words.contains { numbers.contains($0) || $0.allSatisfy(\.isNumber) } && (words.count <= 4 || !carts.isDisjoint(with: words))
        }
        guard commands.contains(first) || verbs.contains(first) else { return false }
        // Long, "Para onde vai…" and "Liga dos Campeões…" open with no verb.
        return words.count <= 6 || !prepositions.contains(first) && !(nounsToo.contains(first) && ofWords.contains(words[1]))
    }

    /// "Li e aceito os termos", "Já tenho 18 anos": a consent, whatever it opens with.
    private static func givesConsent(_ words: [String]) -> Bool {
        if zip(words, words.dropFirst()).contains(where: { ["e", "and"].contains($0) && consents.contains($1) }) { return true }
        return words.count <= 6 && words.contains("18") && !ageWords.isDisjoint(with: words.prefix(2))
    }

    /// "Eu aceito", "Quero participar": whoever clicks says it. A headline may open the same way ("Eu e meu cachorro na
    /// praia…"), so a long one counts only when a command follows.
    /// `shortest`: up to how many words it counts whatever follows.
    private static func speaksForThePerson(_ words: [String], shortest: Int = 4) -> Bool {
        let rest = words.drop { ownWords.contains($0) }
        guard rest.count < words.count else { return false }
        // "Tenho interesse em receber ofertas" is an answer to the page at any length; "Quero ser grande: trailer…" is a title.
        let ownVerb = words.prefix(words.count - rest.count).contains(where: ownVerbs.contains)
        return words.count <= (ownVerb ? 4 : shortest) || rest.first.map { commands.contains($0) || ownVerb && interest.contains($0) } ?? true
    }

    private static func opensWithACommand(_ element: ScreenElement) -> Bool {
        // A row is often a song or a subject ("Eu te amo"): there only what has a verb of the person's counts.
        let shortest = [.row, .cell].contains(element.role) ? 1 : 4
        if labels(element).contains(where: { speaksForThePerson($0, shortest: shortest) }) { return true }
        if ItemName.isName(element) { return false }
        return labels(element).contains { words in
            words.count <= 3 && !consequences.isDisjoint(with: words)
        }
    }

    private static let verbs: Set<String> = ActionVerbs.forms([
        "abrir", "voltar", "avancar", "mostrar", "exibir", "visualizar", "buscar", "pesquisar", "procurar", "filtrar", "recarregar", "tocar",
        "pausar", "pular", "rolar", "expandir", "recolher", "fechar", "dispensar", "ocultar", "esconder", "ampliar", "reduzir",
        "minimizar", "maximizar", "navegar", "explorar",
    ]).union([
        "ver", "veja", "ler", "leia", "ir", "reproduzir", "reproduza", "open", "view", "see", "show", "read", "search", "find", "filter",
        "reload", "refresh", "play", "pause", "skip", "replay", "scroll", "expand", "collapse", "close", "dismiss", "hide", "browse",
        "explore", "back", "next", "previous", "proximo", "proxima", "anterior", "seguinte", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
    ])

    private static let switching: Set<String> = ActionVerbs.forms(["ativar", "desativar", "alternar", "entrar", "sair"]).union([
        "enter", "exit", "leave", "toggle", "turn", "on", "off",
    ])
    private static let modes: Set<String> = ["modo", "mode"]
    private static let views: Set<String> = ["tela cheia", "tela inteira", "full screen", "fullscreen"]

    private static let directions: Set<String> = [
        "back", "next", "previous", "proximo", "proxima", "anterior", "seguinte", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
    ]

    private static let seeingOrHearing: Set<String> = ActionVerbs.forms(["assistir", "tocar", "escutar", "visualizar"]).union([
        "ver", "ve", "veja", "ouvir", "ouve", "ouca", "ler", "le", "leia", "reproduzir", "reproduz", "reproduza",
        "play", "watch", "listen", "hear", "read", "view", "see",
    ])
    /// "Toque aqui": a tap, not a song.
    private static let here: Set<String> = ["aqui", "here"]
    private static let linking: Set<String> = ["e", "and", "para", "pra", "to"]
    private static let numbers: Set<String> = ["um", "uma", "dois", "duas", "tres", "one", "two", "three"]
    private static let carts: Set<String> = ["carrinho", "sacola", "cesta", "pedido", "cart", "bag", "basket", "order"]
    /// Written as an order ("para", "da") and most often not one.
    private static let prepositions: Set<String> = ["para", "por", "de", "da"]
    /// An order or a thing: "Liga dos Campeões", "Compra de imóveis", "End of the world".
    private static let nounsToo: Set<String> = [
        "liga", "compra", "marca", "conta", "troca", "busca", "pesquisa", "reserva", "ajuda", "lista", "copia", "volta", "fala", "junta", "chama",
        "end", "report", "sign", "place", "start", "claim", "order", "post", "update", "transfer",
    ]
    private static let ofWords: Set<String> = ["de", "do", "da", "dos", "das", "of"]

    /// Names that say nothing of what a click does.
    private static let noContent: Set<String> = [
        "ok", "okay", "sim", "yes", "pronto", "done", "feito", "certo", "image", "imagem", "icon", "icone", "button", "botao", "link", "group", "grupo",
        "isso", "isso mesmo", "claro", "com certeza", "pode ser", "combinado", "fechado", "tudo certo", "beleza", "bora", "bora la", "eu topo",
        "to dentro", "i m in", "me interessa", "interessado", "interessada", "me avise", "gostei", "nao gostei", "amei", "seguindo", "following",
        "inscrito", "subscribed", "easy apply", "candidatura simplificada", "1 click",
    ]

    /// Songs and headlines open with these too ("Use Somebody", "Escolha de Sofia"): an order only with something that commits.
    private static let choosing: Set<String> = [
        "usar", "use", "seja", "torne", "tornar", "escolher", "escolha", "choose", "receber", "receba", "become", "apoie",
    ]
    private static let committed: Set<String> = [
        "cartao", "card", "endereco", "address", "cupom", "coupon", "saldo", "plano", "plan", "membro", "member", "premium", "apoiador", "socio",
        "assinante", "notificacoes", "notifications", "ofertas",
    ]

    /// Said by whoever clicks, in the first person.
    private static let consents: Set<String> = [
        "aceito", "concordo", "autorizo", "permito", "confirmo", "aprovo", "declaro", "assino", "accept", "agree", "consent",
    ]
    private static let ageWords: Set<String> = ["ja", "sou", "tenho", "i", "over"]

    private static let wholeLabels: Set<String> = [
        "ok entendi", "entendi", "got it", "agora nao", "not now", "depois", "later", "maybe later", "cancelar", "cancel", "x", "×", "nova aba", "new tab", "nova janela",
        "new window", "inicio", "home", "menu", "caixa de entrada", "inbox", "rascunhos", "drafts", "enviados", "favoritos", "favorites",
        "biblioteca", "library", "historico", "history", "ajuda", "help", "detalhes", "details", "saiba mais", "learn more", "legendas",
        "captions", "subtitles", "volume", "go back", "go forward", "topo", "go to top", "calendario", "calendar", "hoje", "today",
        "barra lateral", "sidebar", "resultados", "results", "todas as notas", "all notes", "carregar mais", "load more", "aumentar volume", "diminuir volume",
        "volume up", "volume down", "faixa anterior", "video anterior", "pagina anterior", "episodio anterior",
    ]

    private static let ownWords: Set<String> = [
        "sim", "yes", "eu", "nos", "tenho", "estou", "quero", "queremos", "desejo", "vou", "vamos", "gostaria", "de", "i", "we", "want", "would", "like", "to", "will", "ll", "d", "m",
    ]

    private static let ownVerbs: Set<String> = ["tenho", "estou", "quero", "queremos", "desejo", "vou", "vamos", "gostaria", "want"]

    private static let interest: Set<String> = ["interesse", "interessado", "interessada", "interested"]

    /// What a harmless verb may act on: parts of a window, of a page and of a player, and content to look at.
    private static let things: Set<String> = [
        "menu", "menus", "pagina", "paginas", "page", "pages", "janela", "window", "painel", "panel", "barra", "bar", "lateral", "sidebar",
        "lista", "list", "tela", "cheia", "screen", "full", "topo", "top", "inicio", "home", "fim", "final", "end", "secao", "section", "item",
        "itens", "items", "tudo", "todos", "todas", "all", "menos", "less", "outros", "outras", "outro", "outra", "other", "others", "recente", "recentes",
        "recent", "novo", "nova", "novos", "novas", "new", "detalhe", "detalhes", "details", "descricao", "description", "informacoes", "info",
        "information", "opcoes", "options", "filtro", "filtros", "filters", "aviso", "avisos", "alerta", "banner", "dica", "dicas", "tip", "tips",
        "popup", "notificacao", "notificacoes", "notification", "notifications", "anuncio", "anuncios", "ad", "ads", "abertura", "introducao", "intro",
        "creditos", "credits", "resumo", "recap", "video", "videos", "musica", "musicas", "cancao", "cancoes", "song", "songs", "faixa", "track", "album", "albuns",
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
    private static let commands: Set<String> = [
        CalledByName.imperatives, ActionVerbs.send, ActionVerbs.forward, ActionVerbs.pay, ActionVerbs.delete, ActionVerbs.install, ActionVerbs.grant, consents,
    ].reduce(into: Set<String>()) { $0.formUnion($1) }.union(ActionVerbs.forms([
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
    ]).union([
        // Only the forms a button uses: "usa", "entrega" and "arma" open titles.
        "obter", "obtenha", "garantir", "garanta", "aproveitar", "aproveite", "contribuir", "contribua", "apoiar", "presentear", "presenteie",
        "dobrar", "tweetar", "republicar", "candidatar", "candidate", "submeter", "entregar", "solicitar", "solicite", "telefonar", "notificar",
        "notifique", "acionar", "acione", "armar", "desarmar", "acender", "desbloquear", "desbloqueie", "executar", "rodar", "definir", "migrar",
        "rubricar", "validar", "ganhe", "request", "verify", "redeem", "activate", "tap",
    ]).subtracting(verbs)
}
