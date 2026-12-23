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
        return !labels.isEmpty && (labels.allSatisfy(isHarmless) || savesAPost(element)) && !showsAPrice(element)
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
        if reachesOthers(words) || losesOrTakes(words) { return false }
        let words = withoutUpNext(words)
        let joined = words.joined(separator: " ")
        if wholeLabels.contains(joined) || switchesTheView(words) { return true }
        guard let first = words.first else { return false }
        // "Música anterior": in Portuguese the word that says where may come last.
        if words.count > 1, let last = words.last, ["anterior", "seguinte"].contains(last),
           words.dropLast().allSatisfy(isThing) { return true }
        if arranges(words) { return true }
        // "Abrir conta", "Ver e aceitar", "Reproduzir e gravar", "Mais 1".
        let rest = words.dropFirst().filter { !joining.contains($0) }
        if ["repetir", "repeat", "loop"].contains(first) { return !rest.isEmpty && rest.allSatisfy(repeated.contains) }
        guard verbs.contains(first) || first == "go" && !rest.isEmpty else { return false }
        let isLooking = looking.contains(first), reachesLive = watchingLive.contains(first)
        func isKnown(_ word: String) -> Bool {
            verbs.contains(word) || things.contains(word) || isSeconds(word) || isLooking && seen.contains(word) || reachesLive && live.contains(word)
        }
        return rest.allSatisfy { isKnown($0) || isNumber($0) } && (rest.isEmpty || rest.contains { !isNumber($0) })
    }

    /// "Skip forward 10 seconds", "Go forward": ahead in a video or in the pages seen, not a message passed on.
    static func onlyMovesForward(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy { words in
            ["skip", "seek", "fast", "go"].contains(words[0]) && words.count > 1 && words[1] == "forward"
                && words.dropFirst(2).allSatisfy { isNumber($0) || isSeconds($0) || ["second", "seconds", "to", "live"].contains($0) }
        }
    }

    /// "Salvar post", "Like comment", "Explique este post": the post is what something is done to, and nothing is published.
    /// "Post", "Post reply" and "Save and post" publish, and so does a button with one name of each kind.
    static func isDoneToAPost(_ element: ScreenElement?) -> Bool { isDone(to: element, by: { doneToAPost($0) }) }

    /// Kept for the person alone, and taken back by the same button.
    private static func savesAPost(_ element: ScreenElement) -> Bool { isDone(to: element, by: { saving.contains($0) && doneToAPost($0) }) }

    private static func isDone(to element: ScreenElement?, by isKnown: (String) -> Bool) -> Bool {
        guard let element else { return false }
        func normalized(_ texts: [String?]) -> [String] {
            texts.compactMap { $0 }.map { SafetyTextAnalysis.normalized(ShortcutHint.removed(from: $0)) }.filter { $0.contains(where: \.isLetter) }
        }
        let names = normalized([element.title, element.label])
        // The rest of what it says counts when it speaks of a post too.
        let others = normalized([element.value, element.placeholder, element.help]).filter { !posts.union(answers).isDisjoint(with: RequestIntent.words($0)) }
        return !names.isEmpty && (names + others).allSatisfy { name in
            // Only spaces between the verb and the post: "Save & post" is two orders.
            let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let verb = words.first, isKnown(verb) else { return false }
            let object = words.dropFirst().drop { thisOne.contains($0) }
            guard let thing = object.first.map(RequestIntent.words)?.first, object.first?.hasPrefix(thing) == true,
                  posts.contains(thing) || !saving.contains(verb) && answers.contains(thing) else { return false }
            // And nothing after it that goes on to another order.
            let after = RequestIntent.words(object.joined(separator: " ")).dropFirst()
            // "Save post & schedule", "Save post, submit": a sign joins two orders as a word does.
            let isJoined = object.contains { !$0.contains { $0.isLetter || $0.isNumber } } || object.count > 1 && object.first?.last.map { ",;:.!".contains($0) } == true
            // "Show post to everyone", "Exibir post no perfil".
            guard !isJoined, after.isEmpty || !showingToOthers.contains(verb) else { return false }
            return after.allSatisfy { !["e", "and", "ou", "or", "then"].contains($0) && !publishing.contains($0) }
        }
    }

    private static func doneToAPost(_ verb: String) -> Bool { saving.contains(verb) || sendingNothing.contains(verb) }

    private static let saving: Set<String> = ActionVerbs.forms(["salvar", "guardar", "favoritar"])
        .union(["save", "unsave", "bookmark", "unbookmark", "favorite", "unfavorite"])
    private static let sendingNothing: Set<String> = ActionVerbs.forms([
        "curtir", "descurtir", "traduzir", "explicar", "resumir", "ocultar", "esconder", "mostrar", "exibir", "visualizar",
    ]).union([
        "traduz", "ver", "veja", "ler", "leia", "like", "unlike", "translate", "explain", "summarize", "summarise", "hide", "unhide", "show", "view", "see", "read",
    ])
    private static let showingToOthers: Set<String> = ActionVerbs.forms(["mostrar", "exibir"]).union(["show", "unhide"])
    private static let publishing: Set<String> = ActionVerbs.send.union(ActionVerbs.forward)
    private static let thisOne: Set<String> = ["o", "a", "este", "esta", "esse", "essa", "the", "this", "that"]
    private static let posts: Set<String> = ["post", "tweet"]
    /// "Save comment" is also how some pages publish what was just written, so saving one still asks.
    private static let answers: Set<String> = ["comment", "reply", "comentario", "resposta"]

    private static func isNumber(_ word: String) -> Bool { word.allSatisfy(\.isNumber) }

    /// "10s" of "Pular 10s".
    private static func isSeconds(_ word: String) -> Bool { word.count > 1 && word.last == "s" && isNumber(String(word.dropLast())) }

    /// "Entrar em tela cheia", "Exit full screen mode", "Legendas ativadas", "Playback speed": it opens a setting of how a video
    /// is shown, or turns it on or off, and nothing else.
    /// What it turns on is what counts: "Ativar som" may open a microphone in a call, and waits.
    private static func switchesTheView(_ words: [String]) -> Bool {
        let said = Set(words)
        guard views.contains(where: { $0.isSubset(of: said) }) else { return false }
        return words.allSatisfy { viewWords.contains($0) || switching.contains($0) || joining.contains($0) || isPlaybackValue($0) }
    }

    /// "1080p", "2x", "15".
    private static func isPlaybackValue(_ word: String) -> Bool {
        let digits = word.prefix(while: \.isNumber)
        return !digits.isEmpty && ["", "p", "x", "k", "p60", "p50"].contains(word.dropFirst(digits.count))
    }

    /// "Ordenar por data de envio", "Group by artist": the order of a list, whatever it is by, unless it goes on to an order.
    private static func arranges(_ words: [String]) -> Bool {
        guard arranging.contains(words[0]) else { return false }
        if words.count == 1 { return ["ordenar", "sort"].contains(words[0]) }
        // "Classificar" gives stars too, and those are public: only by what a list is put in order by.
        if ratingToo.contains(words[0]) {
            guard let by = words.firstIndex(of: "por"), by <= 2, by == 1 || isThing(words[1]) else { return false }
            let keys = words[(by + 1)...].filter { !joining.contains($0) }
            return !keys.isEmpty && keys.allSatisfy(orderKeys.contains)
        }
        // "Group conversation" may make a group, and "Agrupar itens" one of them.
        if !grouping.contains(words[0]), words.dropFirst().allSatisfy({ isThing($0) || joining.contains($0) }) { return true }
        guard ["por", "by"].contains(words[1]) || words.count > 2 && ["por", "by"].contains(words[2]) && isThing(words[1]) else { return false }
        return commands.union(consequences).isDisjoint(with: words.dropFirst())
    }

    private static func isThing(_ word: String) -> Bool { things.contains(word) || seen.contains(word) }

    /// "Mostrar no perfil", "Assistir com o grupo", "Play for all", "Ocultar comentário": every word is known, and together they do
    /// something other people see or hear.
    private static func reachesOthers(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        // Hiding one comment hides it from everybody; hiding the comments only folds them.
        if hiding.contains(first), words.contains(where: oneOfOthers.contains) { return true }
        if closesToOthers(words) { return true }
        // "Mostrar tela" shares it.
        if showing.contains(first), words.contains(where: ["tela", "screen"].contains), fullOrHome.isDisjoint(with: words) { return true }
        for (index, word) in words.enumerated().dropFirst() {
            // The verb the place or the person belongs to. Going to a group and searching in it reach nobody.
            let verb = words[..<index].last { verbs.contains($0) || $0 == "go" } ?? first
            // Except "Pular para todos", with nobody and nothing after: everybody's video moves.
            let movesForAll = moving.contains(verb) && toward.contains(word) && words[(index + 1)...].count == 1 && people.contains(words[index + 1])
            if movesForAll { return true }
            guard !finding.contains(verb) else { continue }
            let isToward = toward.contains(word) || hiding.contains(verb) && ["do", "da", "de", "from"].contains(word)
            let isAt = ["em", "no", "na", "on", "in"].contains(word)
            guard isToward || isAt else { continue }
            let after = words[(index + 1)...]
            if after.contains(where: circles.contains) { return true }
            let who = after.drop { determiners.contains($0) }
            guard let target = who.first, people.contains(target) else { continue }
            if isToward { return true }
            guard seeingOrHearing.contains(verb) || showing.contains(verb) else { continue }
            // "Reproduzir em todos", "Play on other screen", not "Mostrar em outra janela".
            let next = who.dropFirst().first
            if next.map({ ["tela", "screen"].contains($0) }) ?? seeingOrHearing.contains(verb) { return true }
        }
        return false
    }

    /// "Fechar comentários", "Close conversation": it ends for the others too.
    static func closesToOthers(_ element: ScreenElement?) -> Bool { element.map { labels($0).contains(where: closesToOthers) } ?? false }

    private static func closesToOthers(_ words: [String]) -> Bool {
        words.first.map(closing.contains) == true && words.contains(where: closedToOthers.contains)
    }

    /// Known words that together lead to paying, or undo what was done: "Ir para o caixa", "Mais um", "Voltar ao original",
    /// "Pular semana" (of a delivery), "Pausar anúncios" (a campaign).
    private static func losesOrTakes(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if namesTheCheckout(words) { return true }
        let object = words.dropFirst().filter { !joining.contains($0) || ["um", "uma"].contains($0) }
        if ["mais", "more"].contains(first), let count = object.first {
            if ["um", "uma", "one", "1"].contains(count) { return true }
            if object.drop(while: isNumber).first.map(spans.contains) == true { return true }
        }
        for (index, verb) in words.enumerated() {
            let after = words[(index + 1)...]
            if goingBack.contains(verb), after.contains(where: ["original", "data", "date", "tempo", "time"].contains) { return true }
            if skipping.contains(verb), after.contains(where: spans.contains), !after.contains(where: isNumber), !after.contains("tempo") { return true }
            if pausing.contains(verb), !after.allSatisfy({ media.contains($0) || joining.contains($0) || verbs.contains($0) || ["ou", "or", "this", "este", "esta"].contains($0) || isNumber($0) }) { return true }
            if ["fila", "queue"].contains(where: after.contains), going.contains(verb) { return true }
        }
        return false
    }

    /// "Caixa" is where one pays, unless it is of messages or of text; "entrada" is a down payment or a ticket, unless
    /// it is of messages or the page one starts at.
    private static func namesTheCheckout(_ words: [String]) -> Bool {
        words.indices.contains { index in
            switch words[index] {
            case "caixa":
                let next = words[(index + 1)...].first { $0 != "de" }
                return !(next.map(["entrada", "correio", "texto", "busca", "pesquisa"].contains) ?? false)
            case "entrada":
                return !(index >= 2 && words[index - 1] == "de" && ["caixa", "pagina"].contains(words[index - 2]))
            default:
                return false
            }
        }
    }

    /// "Reproduzir a seguir" is what plays next. Anywhere else "seguir" follows somebody: "Ver e seguir", "Voltar a seguir".
    private static func withoutUpNext(_ words: [String]) -> [String] {
        guard words.count > 2, words.suffix(2) == ["a", "seguir"], !goingBack.contains(words[words.count - 3]),
              !["e", "and"].contains(words[words.count - 3]) else { return words }
        return Array(words.dropLast(2))
    }

    /// A tab named after what it shows: "Comentários", "Fotos e vídeos".
    private static func onlyNamesThings(_ element: ScreenElement) -> Bool {
        let labels = labels(element)
        return !labels.isEmpty && labels.allSatisfy { !namesTheCheckout($0) && $0.allSatisfy { things.contains($0) || joining.contains($0) } }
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
        "minimizar", "maximizar", "navegar", "explorar", "retroceder", "assistir", "escutar",
    ]).union([
        "ver", "veja", "ler", "leia", "ir", "reproduzir", "reproduza", "open", "view", "see", "show", "read", "search", "find", "filter",
        "reload", "refresh", "play", "pause", "skip", "replay", "scroll", "rewind", "seek", "watch", "listen", "ouvir", "ouca", "expand", "collapse", "close", "dismiss", "hide", "browse",
        "explore", "back", "next", "previous", "proximo", "proxima", "anterior", "seguinte", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
    ])

    private static let switching: Set<String> = ActionVerbs.forms(["ativar", "desativar", "alternar", "entrar", "sair"]).union([
        "enter", "exit", "leave", "toggle", "turn", "enable", "disable", "on", "off", "enabled", "disabled",
        "ativado", "ativada", "ativados", "ativadas", "desativado", "desativada", "desativados", "desativadas",
    ])
    /// How a video is shown, by the words that together name it.
    private static let views: [Set<String>] = [
        ["tela", "cheia"], ["tela", "inteira"], ["tela", "normal"], ["full", "screen"], ["fullscreen"], ["modo", "teatro"], ["modo", "cinema"],
        ["theater", "mode"], ["theatre", "mode"], ["cinema", "mode"], ["miniplayer"], ["mini", "player"], ["picture", "in"], ["pip"],
        ["legenda"], ["legendas"], ["captions"], ["subtitles"], ["qualidade"], ["quality"], ["resolucao"], ["resolution"],
        ["velocidade"], ["speed"], ["playback", "rate"], ["reproducao", "automatica"], ["autoplay"],
        ["modo", "ambiente"], ["ambient", "mode"], ["iluminacao", "cinematografica"], ["cinematic", "lighting"],
    ]
    /// What else may stand beside them.
    private static let viewWords: Set<String> = views.reduce(into: Set<String>()) { $0.formUnion($1) }.union([
        "modo", "mode", "video", "player", "padrao", "default", "normal", "auto", "automatica", "automatico", "ocultas", "descritivas", "closed", "cc",
        "reproducao", "playback", "atual", "current", "configuracoes", "settings", "definicoes", "opcoes", "options", "menu", "hd",
    ])

    /// Verbs that only change what is on screen or what is heard: with them more things are known (`seen`). "Abrir" is not one:
    /// it opens doors too.
    private static let looking: Set<String> = showing.union(hiding).union(seeingOrHearing).union(directions).union(ActionVerbs.forms([
        "pausar", "rolar", "expandir", "recolher", "voltar",
    ])).union(["ir", "go", "pause", "scroll", "expand", "collapse", "replay"])
    private static let showing: Set<String> = ActionVerbs.forms(["mostrar", "exibir"]).union(["show"])
    private static let hiding: Set<String> = ActionVerbs.forms(["ocultar", "esconder"]).union(["hide"])
    private static let closing: Set<String> = ActionVerbs.close
    private static let oneOfOthers: Set<String> = ["comentario", "comment", "resposta", "reply"]
    private static let closedToOthers: Set<String> = [
        "comentario", "comentarios", "comment", "comments", "resposta", "respostas", "reply", "replies", "avaliacoes", "reviews", "conversa", "conversas",
        "conversation", "chat", "agenda",
    ]
    private static let fullOrHome: Set<String> = ["cheia", "inteira", "full", "inicio", "home"]
    /// Who receives what is shown or played, and the words that lead to them.
    private static let circles: Set<String> = ["grupo", "group", "perfil", "profile"]
    private static let people: Set<String> = [
        "todos", "todas", "all", "everyone", "everybody", "outro", "outra", "outros", "outras", "other", "others",
    ]
    private static let toward: Set<String> = ["para", "pra", "a", "ao", "com", "to", "with", "for"]
    private static let determiners: Set<String> = ["o", "a", "os", "as", "the", "um", "uma", "an", "este", "esta", "this", "these"]
    private static let goingBack: Set<String> = ActionVerbs.forms(["voltar"]).union(["back"])
    private static let skipping: Set<String> = ActionVerbs.forms(["pular"]).union(["skip"])
    private static let moving: Set<String> = ActionVerbs.forms(["avancar", "retroceder"]).union(skipping).union(["seek", "rewind"])
    private static let pausing: Set<String> = ActionVerbs.forms(["pausar"])
    private static let going: Set<String> = ActionVerbs.forms(["avancar"]).union(["ir", "go"])
    private static let finding: Set<String> = going.union(goingBack).union(skipping).union(ActionVerbs.forms([
        "retroceder", "rolar", "buscar", "pesquisar", "procurar", "filtrar", "navegar", "explorar",
    ])).union(["seek", "rewind", "scroll", "search", "find", "filter", "browse", "explore"])
    private static let spans: Set<String> = [
        "minuto", "minutos", "minutes", "dia", "day", "semana", "week", "mes", "month", "ano", "year", "tempo", "time",
    ]
    private static let media: Set<String> = [
        "video", "videos", "musica", "musicas", "song", "songs", "faixa", "track", "album", "playlist", "episodio", "episode", "podcast", "filme", "movie",
        "programa", "jogo", "game", "estacao", "station", "trailer", "clipe", "clip", "audio", "reproducao", "playback", "apresentacao", "slides",
        "slideshow", "tudo", "all",
    ]
    private static let arranging: Set<String> = ActionVerbs.forms(["ordenar"]).union(grouping).union(ratingToo).union(["sort"])
    private static let grouping: Set<String> = ActionVerbs.forms(["agrupar"]).union(["group"])
    private static let ratingToo: Set<String> = ActionVerbs.forms(["classificar"])
    private static let orderKeys: Set<String> = [
        "data", "hora", "nome", "tamanho", "titulo", "tipo", "autor", "artista", "album", "genero", "ordem", "alfabetica", "relevancia", "prioridade",
        "assunto", "remetente", "duracao", "criacao", "edicao", "modificacao", "adicao", "preco", "mais", "recente", "recentes", "antigo", "antigos",
    ]
    private static let repeated: Set<String> = [
        "video", "musica", "faixa", "song", "track", "album", "playlist", "tudo", "todas", "all", "one", "atual", "current",
    ]
    /// "Pular para transmissão ao vivo", "Assistir ao vivo" go to a live video; "Ir ao vivo", "Go live" start one.
    private static let watchingLive: Set<String> = ActionVerbs.forms(["pular", "avancar", "retroceder", "assistir"]).union(["skip", "seek", "rewind", "fast", "watch"])
    private static let live: Set<String> = ["live", "vivo", "transmissao", "stream", "forward", "backward", "backwards", "ahead", "behind", "currently", "playing"]

    private static let directions: Set<String> = [
        "back", "next", "previous", "proximo", "proxima", "anterior", "seguinte", "mais", "more", "zoom", "aba", "tab", "tabs", "abas",
        "seek", "rewind",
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
        "configuracoes", "settings", "ajustes", "opcoes", "options", "fast forward", "zoom out", "visualizacao padrao", "default view", "parar reproducao", "stop playback",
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
        "specifications", "visao", "geral", "overview", "configuracoes", "settings", "definicoes", "ajustes",
    ]
    /// What `looking` verbs may act on besides: more of the parts of a window, of a library and of a player. Never what says who
    /// the person is ("meu número", "conta", "código", "endereço"), nor what others get to see ("status", "atividade"), nor what is
    /// kept hidden. "Agora" is not here: on a rented film it starts the days of the rental.
    private static let seen: Set<String> = [
        // Parts of a window.
        "visualizacao", "pre", "previa", "previas", "previsualizacao", "preview", "previews", "icone", "icones", "icon", "icons", "coluna", "colunas",
        "column", "columns", "miniatura", "miniaturas", "thumbnail", "thumbnails", "galeria", "gallery", "grade", "grid", "regua", "reguas", "ruler",
        "rulers", "guias", "guides", "ferramentas", "toolbar", "tools", "marcacao", "markup", "inspetor", "inspector", "leitor", "reader", "lupa",
        "magnifier", "navegador", "browser", "controles", "controls", "botoes", "buttons", "campo", "campos", "field", "fields", "caminho", "path",
        "progresso", "progress", "grupo", "group", "conteudo", "content", "fundo", "background", "cabecalho", "cabecalhos", "header", "headers",
        "anexo", "anexos", "attachment", "attachments", "link", "links", "extensoes", "extensions", "finder", "fototeca", "correio", "mailbox",
        "mailboxes", "criterios", "criteria", "contextual",
        // A library, and what is in it.
        "artista", "artistas", "artist", "artists", "compositor", "compositores", "composer", "composers", "genero", "generos", "genre", "genres",
        "categoria", "categorias", "category", "categories", "autor", "autores", "author", "authors", "estacao", "estacoes", "station", "stations",
        "podcast", "podcasts", "filme", "filmes", "movie", "movies", "programa", "programas", "serie", "series", "trailers", "jogo", "jogos", "game",
        "games", "videoclipe", "videoclipes", "colecao", "colecoes", "collection", "collections", "coletanea", "compilation", "temporadas", "seasons",
        "lembrete", "lembretes", "reminder", "reminders", "subtarefa", "subtarefas", "subtask", "subtasks", "slide", "slides", "apresentacao",
        "slideshow", "capa", "capas", "artwork", "cover", "covers", "fila", "queue", "momentos", "moments", "audio", "clipe", "clip",
        "sugestoes", "suggestions", "transcricoes", "transcripts", "estatisticas", "statistics", "stats",
        // How it is written, or which one it is.
        "titulo", "titulos", "title", "titles", "data", "date", "tempo", "time", "tamanho", "size", "cor", "cores",
        "color", "colors", "sugerido", "sugeridos", "sugeridas", "suggested", "relacionado", "relacionados", "relacionada", "relacionadas", "related",
        "original", "atual", "atuais", "current", "completo", "completa", "extra", "extras", "destaque", "destaques", "featured", "seguintes", "anteriores", "cards",
        "restante", "remaining", "concluido", "concluidos", "concluidas",
        "completed", "reproduzido", "reproduzidos", "played", "novamente", "again", "primeiro", "primeira", "first", "ultimo", "ultima",
        "last", "grande", "grandes", "large", "pequena", "pequenas", "small", "principais", "key", "comeco", "beginning", "automaticamente",
        "automatically", "aleatorio", "aleatoria", "aleatoriamente", "shuffle", "duplicados", "duplicates", "2d", "3d", "hd", "posicao", "position",
        "este", "esta", "isto", "desta", "deste", "this", "these", "como", "as", "com", "with", "from", "for", "ou", "or",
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
