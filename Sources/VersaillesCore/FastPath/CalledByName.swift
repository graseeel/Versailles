import Foundation

/// Whether a sentence that starts with the assistant's name talks **to** it or **about** it.
///
/// "Versailles, abre as Notas" and "Versailles qual a previsão do tempo" are requests; "Versailles recebeu dez milhões de
/// visitantes" and "Versailles, a antiga residência dos reis, …" are talk about the palace. The words after the name
/// decide, by grammar: a request opens with an imperative, a question, or the person's own wish; a statement goes on
/// with a verb that has the name for its subject, or with what the name is. In doubt it is no request: saying it again
/// costs less than obeying a documentary.
///
/// Known limit: in Portuguese "mostra" is both "show me" and "shows". A verb the assistant is asked for every day counts
/// as an order unless what follows is a timetable ("abre às nove").
public enum CalledByName {
    public enum Reading: Hashable, Sendable {
        /// Said to the assistant.
        case request
        /// Said about the name: more words will not change it.
        case about
        /// Neither shows, yet.
        case unclear
    }

    /// Reads `rest`, the words after the name. `paused`: a comma or another pause mark separates them from it.
    public static func reading(of rest: String, paused: Bool) -> Reading {
        let asks = rest.contains("?")
        let hasComma = rest.dropLast().contains(",")
        var words = Self.words(rest)
        while let word = words.first {
            if word == "por", words.dropFirst().first == "favor" { words.removeFirst(2) } else if courtesy.contains(word) {
                words.removeFirst()
            } else { break }
        }
        guard let first = words.first else { return .request }
        let next = words.count > 1 ? words[1] : ""

        if isAboutTheScreenOrTheMac(words) || asksAboutSomebody(words, paused: paused, asks: asks) { return .request }
        let isFor = first == "para" && !asks && saysForWhom(rest)
        if !isFor, opensWish(words) || opensQuestion(words, paused: paused, asks: asks) || opensCommandWithoutVerb(words, paused: paused) {
            return .request
        }
        // "Follow Ana Luz", "like Ana's video": the whole of it asks for an item of the screen. "Curtiu o vídeo da Ana" tells.
        let item = ItemRequest.read(rest).flatMap { $0.isGuess || ItemRequest.heardAsPast.contains(first) ? nil : $0 }
        if isAPageOrder(words) || gives(words) || putsOnASide(words) || item.map({ isOnAPage($0, words) }) == true { return .request }
        if imperatives.contains(first) {
            guard !asks, tells(words) || isWhatThePlaceDoes(words) else { return isFor ? .unclear : .request }
            // "Set…" and "put…" may still end on a side of the screen: the words heard so far settle nothing.
            return ["set", "put"].contains(first) ? .unclear : .about
        }
        // "Se inscreve na Copa do Mundo" is what a team does.
        if item != nil, first != "se" { return .request }
        // "Versailles, aceita", and nothing else. "Versailles, assina acordo com patrocinador novo" is news.
        if paused, words.count == 1, pageOrders.contains(first) { return .request }
        if paused, asks { return .request }
        // "Versailles, a antiga residência…", "Versailles, símbolo do poder, …".
        if paused {
            if ["nao", "don't", "dont"].contains(first), imperatives.contains(next) { return .request }
            return isUnknownImperative(first, before: next) && !hasComma ? .request : .unclear
        }
        // "dá pra…", "tem como…": the verb that settles it is still to come.
        if (first == "da" && ["pra", "para"].contains(next)) || (first == "tem" && next == "como") { return .unclear }
        if subjectFollowers.contains(first) || isPast(first) { return .about }
        return .unclear
    }

    /// "Para" stops something, and is "for" too. It is "for" where it presents people, a purpose or a year and what comes past the comma tells what the
    /// name is there: "para muitos, é o mais bonito", "para visitar, é preciso reservar". "Para um pouco que eu já volto", "para a música, é muito alta"
    /// and "para quem faltou, manda o resumo" ask for something, and so does whatever leaves a doubt.
    private static func saysForWhom(_ rest: String) -> Bool {
        let parts = rest.split(separator: ",", maxSplits: 1)
        guard parts.count == 2, let who = words(String(parts[0])).dropFirst().first, let written = parts[1].split(whereSeparator: \.isWhitespace).first?.lowercased(),
              let verb = words(written).first else { return false }
        let isAPurpose = who.count > 3 && ["ar", "er", "ir"].contains { who.hasSuffix($0) }
        guard isAPurpose || peopleInGeneral.contains(who) || who.count == 4 && who.allSatisfy(\.isNumber) else { return false }
        return written == "é" || verb == "ha" || subjectVerbs.contains(verb) || isPast(verb)
    }
    private static let peopleInGeneral: Set<String> = ["quem", "muitos", "muitas", "alguns", "algumas", "varios", "varias", "todos", "todas", "cada"]

    /// "(Versailles,) agora em inglês", "sem emoji", "um por linha": all of it says how a text is to be, with no verb. It is for the assistant only when there
    /// is a text to change, which the words do not tell: `reading` leaves it unclear, and whoever sees the screen decides. "Versailles em inglês"
    /// may be a book, and the "now" of "Versailles agora em inglês" is of an order.
    public static func saysOnlyHow(_ rest: String, paused: Bool) -> Bool {
        guard paused || ["agora", "now"].contains(words(rest).first ?? ""), !rest.contains("?"), reading(of: rest, paused: paused) != .request,
              let asked = FastPathEngine().writing(in: rest, afterText: true) else { return false }
        return asked.kind == .remake && asked.isOfAText && asked.isWhole && asked.swapped == nil && asked.told.isEmpty
    }

    /// Requests that name a thing of this Mac, or of the day, and no verb: "battery level", "modo não perturbe", "brightness
    /// down", "e o tempo amanhã", "any new emails", "lembrete pra regar as plantas".
    private static func isAboutTheScreenOrTheMac(_ words: [String]) -> Bool {
        var rest = words[...]
        if ["e", "and", "any", "algum", "alguma", "o", "a", "the", "what", "about", "new", "novo", "nova", "novos", "novas", "tem"].contains(rest.first ?? ""),
           rest.count > 1 {
            let opened = rest.first ?? ""
            rest = rest.drop { ["e", "and", "any", "algum", "alguma", "o", "a", "the", "what", "about", "new", "novo", "nova", "novos", "novas", "tem"].contains($0) }
            // "a agenda do palácio" is the palace's; "e a agenda de hoje" asks.
            if ["o", "a", "the"].contains(opened), rest.count != 1 { return false }
        }
        guard let first = rest.first, macNouns.contains(first), words.count <= 8 else { return false }
        return !rest.dropFirst().contains { isPast($0) || subjectVerbs.contains($0) }
    }

    /// Verbs that make the noun before them the subject of a statement.
    private static let subjectVerbs: Set<String> = ["is", "are", "was", "were", "has", "foi", "era", "sao", "tem", "fica"]
    static let macNouns: Set<String> = [
        "battery", "bateria", "volume", "brightness", "brilho", "modo", "mode", "lembrete", "reminder", "alarme", "alarm", "timer", "cronometro",
        "wifi", "wi-fi", "bluetooth", "weather", "clima", "tempo", "previsao", "forecast", "noticias", "news", "agenda", "calendario", "calendar",
        "screenshot", "email", "emails", "e-mail", "e-mails", "mail", "mensagem", "mensagens", "message", "messages", "notificacoes", "notifications",
        "dolar", "euro", "placar", "score", "cotacao", "tela", "screen", "microfone", "microphone", "dark",
    ]

    /// A question about somebody or something with no question word in front: "o Paulo já confirmou presença?", "já chegou o
    /// e-mail da Ana", "did Marcus write back". After a pause an article goes on about the name ("Versailles, a residência que
    /// abrigou…"), so only a question mark tells it apart.
    private static func asksAboutSomebody(_ words: [String], paused: Bool, asks: Bool) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : "", third = words.count > 2 ? words[2] : ""
        if ["cade", "kd"].contains(first) { return !next.isEmpty }
        if first == "did" { return words.count > 2 && !["not", "indeed", "eventually", "so", "much", "little"].contains(next) }
        // The subject comes after the verb, so it is not the name.
        if first == "ja" || first == "ainda", arrivals.contains(next) {
            return ["o", "a", "os", "as", "algum", "alguma", "meu", "minha", "meus", "minhas", "alguem", "um", "uma"].contains(third)
        }
        guard ["o", "a", "os", "as"].contains(first), words.count > 2 else { return false }
        if asks { return true }
        return !paused && words.dropFirst(2).prefix(2).contains { isPast($0) && !["era", "foi"].contains($0) } && !words.contains("que")
    }

    static let arrivals: Set<String> = [
        "chegou", "chegaram", "saiu", "sairam", "caiu", "cairam", "veio", "vieram", "terminou", "terminaram", "acabou", "acabaram", "comecou",
        "comecaram", "respondeu", "responderam", "baixou", "carregou",
    ]

    /// An order in form that says what the palace, the town or the team does: in Portuguese the third person is written the
    /// same. What it does it to belongs to such a place, or the sentence says to the world, why or since when, as news do.
    static func isWhatThePlaceDoes(_ words: [String]) -> Bool {
        let rest = words.dropFirst()
        guard let last = words[0].last, last == "a" || last == "e", !rest.isEmpty,
              Set(rest).isDisjoint(with: forTheAssistant) else { return false }
        if searches.contains(words[0]) { return false }
        if !Set(rest).isDisjoint(with: placeNouns) { return true }
        let joined = " " + rest.joined(separator: " ") + " "
        return newsTurns.contains { joined.contains(" \($0) ") }
    }

    /// Words of somebody who asks for something, or of a thing on this Mac.
    private static let forTheAssistant: Set<String> = [
        "me", "mim", "meu", "minha", "meus", "minhas", "aqui", "isso", "esse", "essa", "esses", "essas", "este", "esta", "arquivo", "arquivos",
        "pasta", "pastas", "nota", "notas", "foto", "fotos", "documento", "documentos", "planilha", "site", "pagina", "aba", "janela", "app",
        "aplicativo", "mensagem", "e-mail", "email", "video", "musica", "texto", "linha", "tela", "link", "lista", "lembrete", "reuniao", "google",
        "youtube", "wikipedia", "safari", "maps",
    ]
    private static let searches: Set<String> = [
        "pesquisa", "pesquise", "procura", "procure", "busca", "busque", "acha", "ache", "explica", "explique", "resume", "resuma", "traduz",
        "traduza", "lista", "liste", "calcula", "calcule", "anota", "anote", "toca", "toque",
    ]
    private static let placeNouns: Set<String> = [
        "palacio", "castelo", "jardim", "jardins", "parque", "visitante", "visitantes", "turista", "turistas", "publico", "exposicao", "exposicoes",
        "restauro", "restauracao", "obra", "obras", "quadro", "quadros", "tapecaria", "tapecarias", "estatua", "estatuas", "escultura", "esculturas",
        "fonte", "fontes", "rei", "reis", "rainha", "nobreza", "corte", "museu", "leilao", "seculo", "torcida", "torcedores", "jogador", "atacante",
        "zagueiro", "goleiro", "tecnico", "elenco", "time", "gol", "gols", "campeonato", "lideranca", "temporada", "rodada", "partida", "tratado",
        "patrimonio", "franca", "frances", "francesa", "franceses", "paris", "prefeitura", "moradores", "bilheteria", "cerimonia", "galeria",
        "espelhos", "salao", "saloes", "portoes", "monumento",
    ]
    private static let newsTurns: [String] = [
        "ao mundo", "a partir de", "por causa", "em leilao", "da sua historia", "de sua historia", "sua historia", "apos", "pela primeira vez",
        "ao publico", "de novo as portas", "preco da entrada", "precos da entrada",
    ]

    /// Whether `text`, heard after the name, only goes on telling about it ("recebeu dez milhões de visitantes"): its
    /// first word is a verb in the past and nothing is asked.
    public static func tellsAboutTheName(_ text: String) -> Bool {
        guard !text.contains("?"), let first = words(text).first else { return false }
        return isPast(first) && !imperatives.contains(first) && !LongerSentence.asksAfterARemark(text)
    }

    /// Whether `text`, said without the name, opens with an order for something to be done: "manda um oi pra Ana", but
    /// not "abre às nove da manhã", nor "olha só que legal", whose verb only calls for attention.
    public static func opensWithAnOrder(_ text: String) -> Bool {
        let words = Array(Self.words(text).drop(while: courtesy.contains))
        if isAPageOrder(words) || gives(words) { return true }
        guard let first = words.first, words.count > 1, imperatives.contains(first), !attention.contains(first) else { return false }
        return !tells(words)
    }

    // MARK: - Orders about what a page shows

    /// "Curte este post", "expande os comentários", "follow this account": verbs people also say to each other all day ("curte
    /// a praia", "escolhe logo", "follow me"), so what they are said of has to be on a page. A few are said of nothing else.
    static func isAPageOrder(_ words: [String]) -> Bool {
        var words = words[...]
        // "Me inscreve nesse canal".
        if words.first == "me", words.count > 2 { words = words.dropFirst() }
        guard let verb = words.first, pageOrders.contains(verb) else { return false }
        let rest = Array(words.dropFirst())
        guard !rest.isEmpty else { return onlyOfAPage.contains(verb) }
        if onlyOfAPage.contains(verb) { return true }
        if ofAPost.contains(verb), isOnlyPointedAt(rest) { return true }
        // "Curte a música" is said at a party; "curte essa música" points at one.
        if reactions.contains(verb), !rest.contains(where: pointing.contains) {
            return rest.contains { OpenMicrophoneFilter.isOfAPage($0) && !enjoyed.contains($0) }
        }
        return OpenMicrophoneFilter.namesAPage(rest)
    }

    /// "Salva o post do museu": the page is in what the item is, and not in the name of whose it is ("se inscreve na Lista da
    /// Unesco"). "Guarda a imagem da rainha" may be what the palace does.
    private static func isOnAPage(_ item: ItemRequest, _ words: [String]) -> Bool {
        guard [.post, .comment, .account].contains(item.thing) else { return false }
        var name: [String] = []
        if case let .of(own) = item.which { name = own }
        return OpenMicrophoneFilter.namesAPage(words.filter { !name.contains($0) })
    }

    /// "Dá um like", "dá zoom", "dá play", "dá enter": what "dar" gives on a screen and nowhere else.
    static func gives(_ words: [String]) -> Bool {
        guard let verb = words.first, ["da", "de", "dar"].contains(verb) else { return false }
        let given = words.dropFirst().drop { ["um", "uma", "o", "mais", "outro"].contains($0) }
        return given.first.map(givenOnScreen.contains) == true
    }

    /// Nothing named, only pointed at: "curte isso aqui", "bookmark this one".
    static func isOnlyPointedAt(_ rest: [String]) -> Bool {
        guard let first = rest.first, pointing.contains(first) else { return false }
        return rest.dropFirst().allSatisfy(besidePointing.contains)
    }
    private static let pointing: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "isso", "isto", "nesse", "nessa", "neste", "nesta", "desse", "dessa", "this", "that", "these", "those",
    ]
    private static let besidePointing: Set<String> = [
        "ai", "aqui", "ali", "pra", "para", "mim", "por", "favor", "agora", "one", "here", "now", "please", "for", "me",
    ]
    private static let enjoyed: Set<String> = ["musica", "musicas", "som", "filme", "video", "videos", "music", "song", "songs", "sound"]
    private static let givenOnScreen: Set<String> = [
        "like", "likes", "deslike", "dislike", "curtida", "rt", "retweet", "retuite", "repost", "follow", "unfollow", "zoom", "play", "pause", "enter", "esc", "tab",
        "refresh", "reload", "f5", "print", "scroll", "mute", "clique", "ctrl", "command",
    ]

    /// Kept apart from `imperatives`, which the safety gate reads too, as what a button may commit to: these only say that
    /// something was asked for.
    static let pageOrders: Set<String> = onlyOfAPage.union(ofAPost).union(ActionVerbs.forms([
        "expandir", "recolher", "assinar", "inscrever", "editar", "convidar", "aceitar", "recusar", "rejeitar", "localizar", "escolher", "retomar", "adiantar",
        "reabrir", "deslizar", "somar", "dividir", "multiplicar", "aplicar", "confirmar", "incluir", "substituir", "restaurar", "desbloquear", "avaliar",
    ])).union(["subtrai", "subtraia", "subtrair", "inclui", "inclua"]).union([
        "subscribe", "expand", "collapse", "edit", "sign", "block", "unblock", "choose", "pick", "accept", "decline", "reject", "swipe", "tap", "hit", "locate", "reopen",
        "sum", "divide", "multiply", "subtract", "invite", "apply", "confirm", "restore",
        // "Some people say".
    ]).subtracting(["some"])
    /// Said of nothing but what is on a page.
    private static let onlyOfAPage: Set<String> = ActionVerbs.forms(["descurtir", "repostar", "retuitar", "logar", "desinscrever", "deslogar"])
        .union(["retweeta", "repost", "retweet", "unfollow", "upvote", "downvote", "unsubscribe", "unstar"])
    /// Liked, kept or answered where it is: pointing at it is enough.
    private static let ofAPost: Set<String> = reactions.union(ActionVerbs.forms(["favoritar", "denunciar", "fixar", "desafixar", "expandir", "editar"]))
        .union(["unlike", "bookmark", "follow", "star", "report", "comment", "expand", "edit"])
    private static let reactions: Set<String> = ActionVerbs.forms(["curtir"]).union(["like"])

    /// Whether `text` is an order and could be nothing else, for words after something that may not be the name: an
    /// order to do something, one with no verb ("next song", "nova aba"), a place to go to, the person's own wish, or a
    /// question that ends as one.
    public static func isClearOrder(_ text: String) -> Bool {
        if opensWithAnOrder(text) { return true }
        let words = Array(Self.words(text).drop(while: courtesy.contains))
        guard !words.isEmpty else { return false }
        if [["go", "to"], ["go", "back"], ["take", "me", "to"], ["take", "a", "screenshot"]].contains(where: { words.starts(with: $0) }) { return true }
        if opensWish(words) || text.contains("?") && opensQuestion(words, paused: false, asks: true) { return true }
        return opensCommandWithoutVerb(words, paused: false)
    }

    /// Whether `text`, a single word, is a command: "mute", "próxima". "Me", "quero" and "why" only open one.
    public static func isCommandInOneWord(_ text: String) -> Bool {
        let words = words(text)
        return words.count == 1 && (isAPageOrder(words) || opensCommandWithoutVerb(words, paused: false))
    }

    /// Whether `text` is a clear order after the name heard as `name`. `paused`: a mark or a silence stands between them.
    public static func isClearOrder(_ text: String, after name: SpokenName.Likeness, paused: Bool) -> Bool {
        let words = Array(Self.words(text).drop(while: courtesy.contains))
        guard let first = words.first else { return false }
        switch name {
        case .subject where !paused:
            // "There's I open the door": whatever "I" can do goes on with the sentence. "Next song" and a question do not.
            return ["next", "previous", "last", "full", "new"].contains(first) && opensCommandWithoutVerb(words, paused: false)
                || text.contains("?") && opensQuestion(words, paused: false, asks: true)
        case .thing where words.count > 1 && ["it", "its", "them", "your"].contains(words[1]):
            // "First eye, close it slowly", "first sigh, close your eyes": it goes on about the eye.
            return false
        default:
            return isClearOrder(text)
        }
    }

    /// Verbs that ask for attention or time, or keep a conversation going, more often than for something to be done.
    static let attention: Set<String> = [
        "olha", "olhe", "ve", "veja", "vai", "va", "diz", "diga", "fala", "fale", "conta", "conte", "espera", "espere", "chega", "segue",
        "siga", "aguenta", "continua", "continue", "deixa", "deixe", "lembra", "lembre", "look", "let", "say", "tell", "wait", "go",
        "keep", "get", "take", "do", "try", "come", "give", "listen", "watch",
    ]

    /// An imperative in form that is a statement by what follows: "abre às nove", "vai receber uma mostra", "set the standard".
    static func tells(_ words: [String]) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : ""
        return isTimetable(first, words.dropFirst()) || isStatement(first, words.dropFirst()) || isOldPast(first, next, words)
    }

    // MARK: - What opens a request

    /// "eu quero ouvir Adele", "me mostra", "você pode abrir", "dá pra fechar", "can you", "I need".
    private static func opensWish(_ words: [String]) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : "", third = words.count > 2 ? words[2] : ""
        if ["me", "quero", "queria", "preciso", "gostaria", "vamos", "let's", "lets", "please"].contains(first) { return true }
        switch first {
        case "eu": return ["quero", "queria", "preciso", "gostaria", "vou", "posso", "to", "estou", "tenho", "nao"].contains(next)
        case "i": return ["want", "need", "would", "wanna", "have", "am"].contains(next)
        case "i'd", "i'm": return true
        case "voce", "vc": return ["pode", "consegue", "poderia", "sabe", "podia"].contains(next)
        case "pode", "poderia", "podia", "consegue":
            return next == "me" || (next.hasSuffix("r") && imperatives.contains(next))
        case "da": return ["pra", "para"].contains(next) && third.hasSuffix("r")
        case "tem": return next == "como" ? third.hasSuffix("r") : ["algum", "alguma", "alguem"].contains(next)
        case "can", "could", "would", "will": return next == "you" || next == "i"
        default: return false
        }
    }

    /// "que horas são", "qual a previsão", "onde fica", "is it going to rain".
    private static func opensQuestion(_ words: [String], paused: Bool, asks: Bool) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : "", third = words.count > 2 ? words[2] : ""
        switch first {
        case "qual", "quais", "quanto", "quanta", "quantos", "quantas", "quem", "what", "what's", "whats", "how", "why":
            return true
        case "por", "o": return next == "que"
        case "que": return ["horas", "hora", "dia", "data", "mes", "ano", "temperatura", "musica", "filme"].contains(next)
        case "onde", "quando", "como", "when", "where":
            // "Versailles, onde viveu Luís XIV" is a relative clause.
            return asks || next == "did" || (["was", "were"].contains(next) && ["i", "my", "it", "the", "we", "you"].contains(third))
                || ["fica", "ficam", "esta", "estao", "e", "se", "faco", "faz", "eu", "encontro", "vai", "is", "are", "do",
                            "does", "can", "will"].contains(next)
        case "is", "are", "do", "does", "will", "am", "was":
            return ["it", "there", "i", "you", "my", "we", "anyone", "they"].contains(next)
        // "será que vai chover" asks; "será palco de uma cúpula" tells.
        case "sera": return next == "que"
        // Somebody is speaking to it about themselves: "tá me ouvindo", "está me vendo".
        case "ta", "esta", "tas", "estas": return next == "me"
        // "who won the game". After a pause it goes on about the name: "Versailles, who lost two to nil, …".
        case "who": return asks || (!paused && !next.isEmpty)
        case "which": return asks
        default: return false
        }
    }

    /// Requests with no verb: "nova aba", "tela cheia", "de novo", "próxima", "para".
    private static func opensCommandWithoutVerb(_ words: [String], paused: Bool) -> Bool {
        let joined = words.joined(separator: " ")
        if TabCommands.choosesByPlace(words: words) { return true }
        if words.count <= 3, let first = words.first, bareCommands.contains(first) { return true }
        if joined == "de novo" || joined == "mais uma vez" || joined == "outra vez" { return true }
        return NewItemRequest.match(ArraySlice(words)) != nil || MediaCommands.startsWithIntent(words: words)
            || MediaCommands.isMediaPause(words: words) || StopPhrases.isBarePause(normalized: joined, config: .default)
            || (paused && StopPhrases.isStop(normalized: joined, config: .default))
    }

    /// With a pause after the name, a verb nobody listed: "Versailles, desfragmenta o disco", "Versailles, compress this
    /// folder". What it does is a thing pointed at, so a word that only says what the name is never fits ("Versailles,
    /// cidade da França").
    static func isUnknownImperative(_ word: String, before next: String) -> Bool {
        guard word.count > 3, !functionWords.contains(word), !isPast(word) else { return false }
        if ["o", "a", "os", "as", "esse", "essa", "este", "esta", "isso", "meu", "minha", "meus", "minhas",
            "tudo"].contains(next) {
            // "-dade" only makes nouns: "Versailles, cidade a oeste de Paris".
            return (word.hasSuffix("a") || word.hasSuffix("e")) && !word.hasSuffix("dade")
        }
        return ["the", "this", "that", "these", "my", "all", "it"].contains(next)
            && (!word.hasSuffix("s") || word.hasSuffix("ss")) && !word.hasSuffix("ly") && !word.hasSuffix("ing")
    }

    // MARK: - What makes it the subject

    /// "abre às nove", "fecha às segundas", "abre todos os dias", "toca no domingo": the third person of a timetable.
    /// Only for the verbs a place is the subject of, in the form both readings share.
    private static func isTimetable(_ verb: String, _ rest: ArraySlice<String>) -> Bool {
        guard ["abre", "fecha", "encerra", "comeca", "toca", "funciona", "para", "vai", "volta", "muda"].contains(verb) else {
            return false
        }
        let words = Array(rest)
        return words.indices.contains { index in
            let next = index + 1 < words.count ? words[index + 1] : ""
            switch words[index] {
            case "as", "aos", "das", "em", "no", "na", "nos", "nas", "de", "desde", "ate", "ao":
                return isTime(next) || next == "publico"
            case "durante": return index == 0
            case "todos", "todas": return ["os", "as"].contains(next) && index + 2 < words.count && isTime(words[index + 2])
            case "diariamente", "sempre", "somente", "apenas": return index == 0
            default: return false
            }
        }
    }

    /// The same form with what only a statement puts after it: "vai receber uma mostra", "volta a cobrar entrada", "conta
    /// com 700 quartos", "passa por reforma", "vira museu", "continua fechado".
    private static func isStatement(_ verb: String, _ rest: ArraySlice<String>) -> Bool {
        let next = rest.first ?? "", after = rest.dropFirst().first ?? ""
        switch verb {
        case "vai": return next.count > 3 && next.hasSuffix("r")
        case "volta", "comeca", "chega", "continua", "passa", "ajuda":
            if next == "a", after.count > 2, after.hasSuffix("r") { return true }
            if verb == "passa" { return next == "por" }
            if verb == "chega" { return ["a", "ao", "aos"].contains(next) }
            return verb == "continua" && (next.hasSuffix("ado") || next.hasSuffix("ido") || ["aberto", "sendo"].contains(next))
        case "segue": return next.hasSuffix("ado") || next.hasSuffix("ido") || ["aberto", "sendo"].contains(next)
        case "conta": return next == "com"
        case "vira": return !next.isEmpty && !["a", "o", "as", "os", "para", "pra", "essa", "esse", "de"].contains(next)
        default: return false
        }
    }

    private static func isTime(_ word: String) -> Bool {
        word.first?.isNumber == true || times.contains(word)
    }

    /// "Put Safari on the left", "set Notes on the right half of the screen": a window sent to a side. A statement about
    /// the past does not end there.
    private static func putsOnASide(_ words: [String]) -> Bool {
        guard let verb = words.first, ["set", "put"].contains(verb) else { return false }
        var rest = words[...]
        if rest.last == "please" || rest.last == "now" { rest = rest.dropLast() }
        if rest.suffix(3) == ["of", "the", "screen"] { rest = rest.dropLast(3) }
        if rest.last == "side" || rest.last == "half" { rest = rest.dropLast() }
        guard rest.count > 4, rest.last == "left" || rest.last == "right" else { return false }
        return rest.dropLast().suffix(2) == ["on", "the"]
    }

    /// English verbs whose past is written like the order: "Versailles set the standard", "put France on the map".
    private static func isOldPast(_ verb: String, _ next: String, _ words: [String]) -> Bool {
        guard ["set", "put", "let", "cut", "hit"].contains(verb) else { return false }
        if verb == "let" { return next != "me" }
        // "Put Safari on the left": where a window goes, and nothing that is told.
        let end = words.last == "please" ? words.dropLast() : words[...]
        if verb == "put", ["left", "right"].contains(end.last ?? "") || end.suffix(3).elementsEqual(["side", "by", "side"]) { return false }
        return !["a", "an", "my", "it", "this", "that"].contains(next) && !words.contains("to")
    }

    /// A verb in the past or the imperfect, third person: "recebeu", "virou", "custaram", "abrigava", "opened".
    static func isPast(_ word: String) -> Bool {
        if irregularPast.contains(word) { return true }
        guard word.count >= 4, !notPast.contains(word) else { return false }
        return ["ou", "eu", "iu", "aram", "eram", "iram", "ava", "avam"].contains(where: word.hasSuffix)
            || (word.count >= 5 && word.hasSuffix("ed"))
    }

    /// Words in lowercase, without accents, an apostrophe kept inside ("let's").
    static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" })
            .flatMap { word -> [String] in
                let word = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                // "Fecha-o notas" is "fecha o Notas".
                for article in ["-o", "-a", "-os", "-as"] where word.count > article.count + 3 && word.hasSuffix(article) {
                    return [String(word.dropLast(article.count)), String(article.dropFirst())]
                }
                return [word]
            }
    }

    // MARK: - Words

    /// Said before a request without being part of it, or before a statement ("hoje abre às nove").
    private static let courtesy: Set<String> = [
        "agora", "entao", "ai", "hoje", "ok", "ei", "oi", "now", "so", "just", "rapido", "bom",
        "socorro", "actually",
    ]
    private static let bareCommands: Set<String> = [
        "proxima", "proximo", "anterior", "mais", "next", "previous", "again", "repeat", "zoom", "undo", "redo", "mute",
    ]
    /// Right after the name with no pause, these have it for their subject or describe it.
    private static let subjectFollowers: Set<String> = [
        "e", "foi", "era", "sera", "fica", "ficou", "ficava", "tem", "tinha", "teve", "esta", "estava", "de", "do", "da",
        "dos", "das", "no", "na", "nos", "nas", "em", "que", "ou", "tambem", "nao", "ja", "ainda", "nunca", "sempre", "com",
        "is", "was", "has", "had", "isn't", "wasn't", "of", "in", "that", "which", "who", "and", "or", "too", "will", "can",
        "must", "may", "might", "does", "doesn't", "never", "always", "also", "still", "at", "on", "with", "itself",
    ]
    private static let irregularPast: Set<String> = [
        "deu", "viu", "leu", "fez", "veio", "quis", "pos", "trouxe", "disse", "teve", "foi", "era", "serviu",
        "became", "began", "stood", "took", "gave", "went", "came", "saw", "grew", "kept", "made", "lost", "won", "held",
        "cost", "drew", "fell", "rose", "sat", "got", "was", "were", "had",
    ]
    private static let notPast: Set<String> = [
        "need", "feed", "speed", "embed", "seed", "indeed", "museu", "ateu", "chapeu", "europeu", "estou", "trava", "lava",
        "oitava", "brava",
    ]
    /// Closed classes, never a verb the person orders.
    private static let functionWords: Set<String> = [
        "once", "then", "when", "where", "while", "with", "under", "over", "near", "inside", "outside", "like", "unlike",
        "from", "into", "after", "before", "since", "until", "despite", "during", "behind", "beside", "besides", "through",
        "both", "even", "half", "home", "perhaps", "because", "although", "though", "above", "below", "around", "across",
        "entre", "sobre", "para", "contra", "durante", "onde", "embora", "hoje", "ontem", "agora", "toda", "este", "esta",
        "esse", "essa", "aquela", "aquele", "sede", "obra", "casa", "antiga", "grande",
    ]
    private static let times: Set<String> = [
        "uma", "duas", "tres", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez", "onze", "doze", "meio-dia", "meia-noite",
        "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "segundas", "tercas", "quartas", "quintas",
        "sextas", "sabados", "domingos", "segunda-feira", "terca-feira", "quarta-feira", "quinta-feira", "sexta-feira",
        "segundas-feiras", "janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto", "setembro",
        "outubro", "novembro", "dezembro", "verao", "inverno", "outono", "primavera", "dia", "dias", "ano", "anos", "seculo",
        "feriados", "semana", "semanas", "manhas", "tardes", "noites", "fins",
    ]

    /// Whether `word`, normalized, is a verb that asks for something, however much of the order is still to be said.
    public static func isVerbOfAnOrder(_ word: String) -> Bool { orderVerbs.contains(word) }
    /// Whether `word` opens an order that has no verb: "nova aba", "next song".
    public static func opensWithoutVerb(_ word: String) -> Bool { openersWithoutVerb.contains(word) }
    /// Whether `piece`, the last thing written so far, may be the start of either: "fec" of "fecha".
    public static func mayBecomeAnOrder(_ piece: String) -> Bool {
        orderVerbs.contains { $0.hasPrefix(piece) } || openersWithoutVerb.contains { $0.hasPrefix(piece) }
    }
    private static let orderVerbs = imperatives.union(pageOrders)
    private static let openersWithoutVerb: Set<String> = [
        "proxima", "proximo", "anterior", "nova", "novo", "uma", "tela", "next", "previous", "last", "new", "full",
    ]

    static let regularOrders = [
        "abrir", "fechar", "rolar", "clicar", "digitar", "escrever", "pressionar", "apertar", "salvar", "imprimir",
        "minimizar", "maximizar", "selecionar", "voltar", "avancar", "recarregar", "atualizar", "aumentar", "diminuir",
        "abaixar", "baixar", "tirar", "colar", "copiar", "recortar", "mandar", "enviar", "encaminhar", "responder",
        "lembrar", "criar", "ligar", "desligar", "ativar", "desativar", "reiniciar", "organizar", "resumir", "contar",
        "arrastar", "procurar", "falar", "repetir", "achar", "encontrar", "pesquisar", "buscar", "tocar", "colocar",
        "botar", "entrar", "acessar", "mostrar", "pular", "pausar", "despausar", "continuar", "parar", "cancelar",
        "apagar", "excluir", "eliminar", "deletar", "remover", "arquivar", "mover", "renomear", "traduzir", "corrigir", "marcar",
        "desmarcar", "agendar", "adicionar", "anotar", "ajudar", "explicar", "verificar", "checar", "calcular",
        "converter", "comparar", "comprar", "pagar", "reservar", "publicar", "postar", "comentar", "compartilhar",
        "anexar", "trocar", "mudar", "passar", "deixar", "esperar", "olhar", "virar", "conectar", "desconectar",
        "instalar", "encerrar", "iniciar", "comecar", "terminar", "completar", "preencher", "esvaziar", "limpar",
        "ordenar", "filtrar", "listar", "gravar", "tentar", "chamar", "avisar", "escutar", "silenciar", "alternar",
        "travar", "destravar", "bloquear", "puxar", "levar", "guardar", "juntar", "girar", "ampliar", "reduzir", "navegar", "visitar", "assistir",
        "acordar", "destacar", "sublinhar", "realcar", "esconder", "ocultar", "duplicar", "agrupar", "inserir", "conectar", "emparelhar",
        "soletrar", "formatar", "alinhar", "centralizar", "cronometrar", "descartar",
    ]
    private static let irregularOrders = [
        ["sobe", "suba", "subir"], ["desce", "desca", "descer"], ["le", "leia", "ler"], ["ve", "veja", "ver"], ["vai", "va", "ir"],
        ["faz", "faca", "fazer"], ["diz", "diga", "dizer"], ["poe", "ponha"], ["sai", "saia", "sair"], ["desfaz", "desfaca", "desfazer"],
        ["refaz", "refaca", "refazer"], ["ouve", "ouca", "ouvir"], ["traz", "traga", "trazer"], ["mantem", "mantenha"], ["segue", "siga", "seguir"],
        ["sugere", "sugira"], ["traduz", "traduza", "traduzir"], ["reduz", "reduza", "reduzir"], ["pede", "peca", "pedir"], ["renomeia", "renomeie", "renomear"],
        ["bloqueia", "bloqueie", "bloquear"], ["confere", "confira", "conferir"], ["repete", "repita", "repetir"],
    ]
    /// The verbs each form is of.
    private static let verbs: [String: Set<Int>] = {
        var verbs: [String: Set<Int>] = [:]
        for (number, forms) in (regularOrders.map { Array(ActionVerbs.forms([$0])) } + irregularOrders).enumerated() {
            for form in forms { verbs[form, default: []].insert(number) }
        }
        return verbs
    }()

    /// The first verb of an order in `text`, wherever it is. "Para" is one only where it opens: anywhere else it is where to.
    static func order(in text: String) -> String? {
        let words = words(text)
        return words.indices.first { imperatives.contains(words[$0]) && ($0 == 0 || words[$0] != "para") }.map { words[$0] }
    }

    /// "Fecha" and "feche".
    static func isSameVerb(_ one: String, _ other: String) -> Bool {
        one == other || !(verbs[one] ?? []).isDisjoint(with: verbs[other] ?? [])
    }

    /// Verbs the assistant is asked for, in every form of the order. A form of a verb, never a sentence.
    static let imperatives: Set<String> = {
        let regular = ActionVerbs.forms(regularOrders)
        let irregular: Set<String> = [
            "sobe", "suba", "subir", "desce", "desca", "descer", "le", "leia", "ler", "ve", "veja", "ver", "vai", "va", "ir",
            "faz", "faca", "fazer", "diz", "diga", "dizer", "poe", "ponha", "por", "sai", "saia", "sair", "desfaz", "desfaca",
            "desfazer", "refaz", "refaca", "refazer", "ouve", "ouca", "ouvir", "traz", "traga", "trazer", "da", "de", "dar",
            "mantem", "mantenha", "segue", "siga", "seguir", "sugere", "sugira", "traduz", "traduza", "reduz", "reduza",
            "pede", "peca", "pedir", "renomeia", "renomeie", "bloqueia", "bloqueie", "confere", "confira", "conferir", "forca", "force", "chega", "cancela", "aguenta",
        ]
        let english: Set<String> = [
            "open", "close", "scroll", "click", "type", "write", "press", "select", "undo", "redo", "reload", "refresh",
            "go", "turn", "mute", "unmute", "save", "print", "call", "send", "remind", "create", "make", "add", "search",
            "play", "find", "show", "visit", "enter", "exit", "skip", "jump", "pause", "unpause", "resume", "continue",
            "stop", "cancel", "delete", "remove", "archive", "move", "rename", "translate", "fix", "correct", "mark",
            "schedule", "book", "buy", "order", "pay", "reply", "forward", "email", "text", "tell", "read", "give", "get",
            "help", "explain", "check", "calculate", "convert", "compare", "copy", "paste", "cut", "drag", "drop", "zoom",
            "minimize", "maximize", "switch", "change", "set", "put", "let", "take", "bring", "keep", "wait", "start",
            "launch", "run", "quit", "log", "sign", "share", "post", "publish", "attach", "download", "upload", "install",
            "restart", "shut", "lower", "raise", "increase", "decrease", "summarize", "summarise", "dim", "brighten", "sort", "filter", "list",
            "look", "watch", "listen", "record", "join", "fill", "clear", "empty", "do", "try", "repeat", "organize",
            "organise", "note", "draft", "answer", "ask", "say", "speak", "rewind", "navigate", "draw", "count", "define",
            "lock", "unlock", "spell", "highlight", "underline", "hide", "eject", "connect", "disconnect", "wake", "snooze", "duplicate", "insert",
            "replace", "crop", "rotate", "resize", "shrink", "enlarge", "export", "import", "pin", "unpin", "shuffle", "silence", "reboot", "bold",
        ]
        // Words that are something else far more often: "de" and "por" open what the name is, "da" too.
        return regular.union(irregular).union(english).subtracting(["de", "da", "por", "ordem", "do"])
    }()
}
