import Foundation

/// The clicks that run without a question when a loudspeaker may have asked for them.
///
/// A video that says the name can name any button. What a button does is only known for a few kinds, so those are listed
/// and every other one waits: going somewhere, playing, scrolling, showing more, closing a notice, a tab, full screen.
/// Content (a row, a song, a headline, a field) opens or takes the cursor, unless its text is a command.
enum HarmlessClick {
    static func isHarmless(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if startsADownload(element) { return false }
        switch element.role {
        case .tab, .textField, .textArea, .comboBox, .window, .scrollArea, .menuBar, .list: return true
        case .link, .staticText, .row, .cell, .image, .group, .toolbar:
            return !opensWithACommand(element) || saysHarmless(element)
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
        [element.title, element.label].compactMap { $0 }.map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) }.filter { !$0.isEmpty }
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
        // "Abrir conta", "Ver e aceitar", "Reproduzir e gravar".
        return words.dropFirst().allSatisfy { !consequences.contains($0) && (verbs.contains($0) || !commands.contains($0)) }
    }

    private static func opensWithACommand(_ element: ScreenElement) -> Bool {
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

    private static let wholeLabels: Set<String> = [
        "ok entendi", "entendi", "got it", "agora nao", "not now", "depois", "later", "maybe later", "cancelar", "cancel", "x", "×", "tela cheia",
        "sair da tela cheia", "full screen", "fullscreen", "exit full screen", "enter full screen", "nova aba", "new tab", "nova janela",
        "new window", "inicio", "home", "menu", "caixa de entrada", "inbox", "rascunhos", "drafts", "enviados", "favoritos", "favorites",
        "biblioteca", "library", "historico", "history", "ajuda", "help", "detalhes", "details", "saiba mais", "learn more", "legendas",
        "captions", "subtitles", "volume", "go back", "go forward", "topo", "go to top", "calendario", "calendar", "hoje", "today",
        "barra lateral", "sidebar", "resultados", "results", "todas as notas", "all notes",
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
    ])).union([
        "aceito", "concordo", "accept", "agree", "follow", "unfollow", "report", "reset", "bet", "vote", "connect", "merge", "deploy", "enable",
        "disable", "join", "leave", "end", "start", "approve", "reject", "decline", "claim", "withdraw", "deposit", "confirm", "submit",
        "register", "sign", "apply", "like", "subscribe", "unfriend", "block", "restore", "grant", "allow", "continue", "proceed", "dar", "fazer",
        "make", "place", "go",
    ]).subtracting(verbs)
}
