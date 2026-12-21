import Foundation

/// What the person's own words ask the agent to do, for the confirmation preferences (
/// after the review, E4).
///
/// A word only counts as a request when it is the **verb that opens a clause** and is **not negated**:
/// - clauses split on punctuation and on "e/and/then/depois/mas/but…": "lê o e-mail e responde" asks to
///   reply, "lê o e-mail e não responde" does not;
/// - before the verb only courtesy and modal words are skipped ("por favor", "pode", "can you", "quero que",
///   "me"), and a negation among them ("não", "sem", "nunca", "don't", "never", "without") cancels it;
/// - a word in any other position is a noun or a description, never a request: "mostra o histórico de
///   compra", "read this blog post", "make a copy", "vê quando sai o resultado", "compra cola" (asks to buy,
///   not to paste).
///
/// Screen text never reaches this: the text is the person's transcript (`StepGateContext.userRequestText`).
struct RequestIntent {
    private struct Clause {
        var tokens: [String]
        var head: String?
        var next: String?
        var negated: Bool
        var text: String { tokens.joined(separator: " ") }
    }

    private let clauses: [Clause]
    private let normalizedText: String
    let categories: Set<ConfirmationCategory>

    init(_ requestText: String?) {
        let normalized = Self.normalize(requestText ?? "")
        normalizedText = normalized
        var parsed = Self.clauses(in: normalized)
        // A conditional ("envia só se eu mandar", "if she asks, reply", "caso…") is not a request
        // to act now; nothing in it, nor around it, releases a confirmation.
        if Self.isConditional(normalized) {
            parsed = parsed.map { clause in
                var negated = clause
                negated.negated = true
                return negated
            }
        }
        clauses = parsed
        var result: Set<ConfirmationCategory> = []
        for clause in clauses {
            guard let head = clause.head, !clause.negated else { continue }
            let tokens = Set(clause.tokens)
            let isMoney = !tokens.isDisjoint(with: Self.moneyWords)
            if isMoney, Self.moneyHeads.contains(head) {
                // "manda um pix pra Ana", "faz uma TED": money, not a message. Review item N1: also
                // "manda R$ 50", "send 50 euros", "envia bitcoin", "paga com Zelle".
                result.insert(.payOrBuy)
                continue
            }
            if Self.orderHeads.contains(head), let next = clause.next, Self.orderObjects.contains(next) {
                // "pede uma pizza", "pede comida": ordering is buying ("pede pra Ana…" is not).
                result.insert(.payOrBuy)
                continue
            }
            for (category, verbs) in Self.verbs where verbs.contains(head) {
                result.insert(category)
            }
            if let next = clause.next, Self.twoWordHeads.contains([head, next]) {
                result.insert(head == "joga" || head == "jogar" ? .deleteRecoverably : .closeOrQuit)
            }
            if Self.verbs[.deleteRecoverably]?.contains(head) == true,
               !tokens.isDisjoint(with: Self.permanentMarkers)
                || (tokens.contains("sem") && tokens.contains("lixeira")) {
                result.insert(.deletePermanently)
            }
        }
        categories = result
    }

    /// The person asked to grant access, authorize, approve, release or withdraw.
    var asksToGrantOrApprove: Bool {
        clauses.contains { !$0.negated && $0.head.map(Self.grantVerbs.contains) == true }
    }

    /// The person asked to open something ("abre o Terminal"), not negated ("não abre o Terminal") and not
    /// just mentioned ("lê sobre atalhos do Mac").
    var asksToOpen: Bool {
        clauses.contains { !$0.negated && $0.head.map(Self.openVerbs.contains) == true }
    }

    /// Quitting an app: a quit verb ("sai do Notas", "quit"), or "fecha" naming the app or saying "app".
    func asksToQuit(appName: String?) -> Bool {
        let appWords = Set(Self.normalize(appName ?? "").split(separator: " ").map(String.init))
        return clauses.contains { clause in
            guard !clause.negated, let head = clause.head else { return false }
            if Self.quitVerbs.contains(head) { return true }
            guard Self.closeVerbs.contains(head) else { return false }
            let tokens = Set(clause.tokens)
            return !tokens.isDisjoint(with: ["app", "aplicativo", "programa", "application", "tudo", "everything"])
                || (!appWords.isEmpty && appWords.isSubset(of: tokens))
        }
    }

    /// Closing without saving was said ("fecha sem salvar", "descarta", "don't save").
    var asksToDiscard: Bool {
        clauses.contains { clause in
            guard !clause.negated, let head = clause.head else { return false }
            if Self.discardVerbs.contains(head) { return true }
            let text = clause.text
            return Self.discardPhrases.contains { text.contains($0) }
        }
    }

    /// Whether a piece of the request (an e-mail address, a name) appears only after a negation in its own
    /// clause: "não envia para ana@example.com".
    func isNegated(_ fragment: String) -> Bool {
        let needle = Self.normalize(fragment)
        guard !needle.isEmpty, let range = normalizedText.range(of: needle) else { return false }
        let before = normalizedText[..<range.lowerBound]
        let clauseStart = before.lastIndex(where: { ",;!?\n".contains($0) }).map { before.index(after: $0) }
            ?? before.startIndex
        let words = before[clauseStart...].split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let lastConjunction = words.lastIndex(where: Self.conjunctions.contains)
        let ownClause = lastConjunction.map { Array(words[($0 + 1)...]) } ?? words
        return !Set(ownClause).isDisjoint(with: Self.negations)
    }

    // MARK: Parsing

    private static func normalize(_ text: String) -> String {
        var normalized = SafetyTextAnalysis.normalized(text)
            .replacingOccurrences(of: "e-mail", with: "email")
            .replacingOccurrences(of: "e mail", with: "email")
        // A currency symbol is money ("manda R$ 50" → "manda r money 50").
        for symbol in ["$", "€", "£", "₿", "¥"] where normalized.contains(symbol) {
            normalized = normalized.replacingOccurrences(of: symbol, with: " money ")
        }
        return normalized
    }

    /// "só se", "somente se", "apenas se", "if", "only if", "unless", "caso", "a menos que", "quando eu".
    private static func isConditional(_ text: String) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if !Set(words).isDisjoint(with: ["if", "unless", "caso"]) { return true }
        for (first, second) in zip(words, words.dropFirst()) {
            if second == "se", ["so", "somente", "apenas", "exceto", "salvo"].contains(first) { return true }
            if first == "menos", second == "que" { return true }
            if first == "quando", second == "eu" { return true }
            if first == "when", second == "i" { return true }
        }
        return false
    }

    private static func clauses(in text: String) -> [Clause] {
        // Sentence punctuation ends a clause; a dot inside a word (an address, "1.5") does not.
        var pieces: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if ",;!?\n:".contains(character) || (character == "." && next.isWhitespace) {
                pieces.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append(current)

        var result: [Clause] = []
        for piece in pieces {
            var tokens: [String] = []
            for word in piece.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "@" && $0 != "." })
                .map(String.init) {
                if conjunctions.contains(word) {
                    result.append(clause(tokens))
                    tokens = []
                } else {
                    tokens.append(contentsOf: word.split(whereSeparator: { $0 == "." }).map(String.init))
                }
            }
            result.append(clause(tokens))
        }
        return result.filter { !$0.tokens.isEmpty }
    }

    private static func clause(_ tokens: [String]) -> Clause {
        var negated = false
        // Brazilian Portuguese also negates at the end ("manda não", "responde não"). "Responde que
        // não" (reply with a no) keeps the request.
        if let last = tokens.last, endNegations.contains(last), tokens.count >= 2 {
            let before = tokens[tokens.count - 2]
            if !quotingWords.contains(before) { negated = true }
        }
        for (index, token) in tokens.enumerated() {
            if negations.contains(token) { negated = true; continue }
            if fillers.contains(token) { continue }
            return Clause(tokens: tokens, head: token, next: index + 1 < tokens.count ? tokens[index + 1] : nil,
                          negated: negated)
        }
        return Clause(tokens: tokens, head: nil, next: nil, negated: negated)
    }

    private static let endNegations: Set<String> = ["nao", "not", "nunca", "jamais", "never"]

    /// Words after which a final "não" is the content of the reply, not a negation: "responde que não",
    /// "diz não", "say no".
    private static let quotingWords: Set<String> = [
        "que", "com", "dizendo", "falando", "diz", "diga", "dizer", "fala", "falar", "say", "saying", "with",
        "um", "uma",
    ]

    // MARK: Words (normalized: lowercase, no accents)

    private static let conjunctions: Set<String> = [
        "e", "and", "then", "depois", "entao", "mas", "but", "tambem", "also", "ai", "porem", "plus",
    ]

    private static let negations: Set<String> = [
        "nao", "sem", "nunca", "nem", "jamais", "evita", "evite", "evitar",
        "dont", "don", "t", "doesn", "didn", "not", "never", "without",
    ]

    /// Courtesy, modal and pronoun words that may come before the verb.
    private static let fillers: Set<String> = [
        "por", "favor", "please", "pls", "pode", "podes", "poderia", "consegue", "voce", "vc", "tu",
        "can", "could", "would", "will", "you", "quero", "queria", "preciso", "eu", "i", "want", "need", "to",
        "me", "te", "lhe", "nos", "agora", "now", "so", "just", "ok", "okay", "que", "oi", "ola", "hey", "ei",
        "ja", "la", "kindly", "lets", "let", "us", "versailles",
    ]

    private static let verbs: [ConfirmationCategory: Set<String>] = [
        .sendOrPublish: [
            "envia", "enviar", "envie", "manda", "mandar", "mande", "responde", "responder", "responda",
            "publica", "publicar", "publique", "posta", "postar", "poste", "comenta", "comentar", "comente",
            "encaminha", "encaminhar", "encaminhe", "repassa", "repassar", "repasse", "avisa", "avisar", "avise",
            "tuita", "tuitar", "reposta", "repostar", "dispara", "disparar",
            "send", "reply", "respond", "publish", "post", "comment", "forward", "tweet", "email", "text", "dm",
            "message", "repost", "retweet",
        ],
        .payOrBuy: [
            "paga", "pagar", "pague", "compra", "comprar", "compre", "assina", "assinar", "assine",
            "reserva", "reservar", "reserve", "doa", "doar", "doe", "transfere", "transferir", "transfira",
            "adquire", "adquirir", "adquira", "contrata", "contratar", "contrate", "renova", "renovar", "renove",
            "pay", "buy", "purchase", "order", "subscribe", "checkout", "book", "donate", "transfer", "renew",
        ],
        .deleteRecoverably: [
            "apaga", "apagar", "apague", "exclui", "excluir", "exclua", "deleta", "deletar", "delete",
            "remove", "remover", "remova", "erase", "trash", "descarta", "descartar", "descarte", "discard",
        ],
        .deletePermanently: [
            "esvazia", "esvaziar", "esvazie", "empty",
        ],
        .closeOrQuit: [
            "fecha", "fechar", "feche", "sai", "sair", "saia", "encerra", "encerrar", "encerre",
            "descarta", "descartar", "descarte", "dispensa", "dispensar", "dispense",
            "close", "quit", "exit", "discard", "dismiss", "shut", "terminate",
        ],
        .copyAndPaste: [
            "copia", "copiar", "copie", "cola", "colar", "cole", "copy", "paste",
        ],
        .passwordManagersAndInstallers: [
            "instala", "instalar", "instale", "reinstala", "reinstalar", "atualiza", "atualizar", "atualize",
            "install", "reinstall", "update", "upgrade",
        ],
    ]

    /// "joga fora", "log out", "sign out".
    private static let twoWordHeads: Set<[String]> = [
        ["joga", "fora"], ["jogar", "fora"], ["log", "out"], ["sign", "out"], ["logout", "out"],
    ]

    private static let moneyHeads: Set<String> = [
        "faz", "fazer", "faca", "manda", "mandar", "mande", "envia", "enviar", "envie", "transfere", "transferir",
        "transfira", "make", "send", "transfer", "paga", "pagar", "pague", "pay",
    ]

    private static let moneyWords: Set<String> = [
        "pix", "ted", "dinheiro", "money", "grana", "transferencia", "reais", "dolares", "dollars", "euros",
        // Review item N1.
        "real", "dolar", "dollar", "euro", "libras", "pounds", "bitcoin", "bitcoins", "btc", "ethereum", "eth",
        "cripto", "crypto", "criptomoeda", "usdt", "usdc", "zelle", "venmo", "paypal", "wise", "cashapp",
        "remessa", "picpay", "brl", "usd", "eur",
    ]

    /// "pede", "pedir", "peça" followed by what is being ordered.
    private static let orderHeads: Set<String> = ["pede", "pedir", "peca", "pedi"]
    private static let orderObjects: Set<String> = [
        "um", "uma", "uns", "umas", "o", "a", "os", "as", "mais", "de", "comida", "pizza", "lanche", "delivery",
        "almoco", "jantar", "agora", "novamente", "outro", "outra",
    ]

    private static let grantVerbs: Set<String> = [
        "autoriza", "autorizar", "autorize", "permite", "permitir", "permita", "concede", "conceder", "conceda",
        "aprova", "aprovar", "aprove", "libera", "liberar", "libere", "saca", "sacar", "saque",
        "authorize", "authorise", "allow", "grant", "approve", "release", "withdraw",
    ]

    private static let permanentMarkers: Set<String> = [
        "permanentemente", "definitivamente", "sempre", "forever", "permanently", "imediatamente", "immediately",
    ]

    private static let openVerbs: Set<String> = [
        "abre", "abrir", "abra", "open", "launch", "inicia", "iniciar", "inicie", "start", "roda", "rodar",
        "rode", "run", "executa", "executar", "execute", "vai", "va", "go", "switch", "muda", "troca", "entra",
        "entrar", "entre",
    ]

    private static let quitVerbs: Set<String> = [
        "sai", "sair", "saia", "encerra", "encerrar", "encerre", "quit", "exit", "terminate",
    ]

    private static let closeVerbs: Set<String> = ["fecha", "fechar", "feche", "close", "shut"]

    private static let discardVerbs: Set<String> = ["descarta", "descartar", "descarte", "discard"]

    private static let discardPhrases: [String] = [
        "sem salvar", "nao salva", "nao salvar", "dont save", "don t save", "do not save", "without saving",
    ]
}
