import Foundation
import VersaillesCore

/// Whether the yes to what the model offers is the person's to give. The loop answers for them only what they already asked for
/// (`EndCheck.Doubt.offered`).
///
/// To buy, to pay, to delete and to cancel is always theirs. What reaches somebody else, or takes something on, is theirs when the offer
/// says more than the request did: another act, a name, a number, a text. To open, to scroll, to look for something, to change tabs and to
/// write in a field is not.
enum OfferedAct {
    /// - Parameters:
    ///   - offers: what each offer of `text` says, from its first word (`EndCheck.offersMade`).
    ///   - isPromise: it asks nothing and says that it will do it. Then only what was not asked for waits for the person.
    ///   - applications: the ones the request went through. Their names are not somebody's.
    static func isForThePerson(_ offers: [String], isPromise: Bool, in text: String, of request: String, applications: [String]) -> Bool {
        let asked = RequestHints.words(request)
        let hasAPrice = text.range(of: #"\$ ?\d|[€£] ?\d|\d ?(?:€|reais\b|d[óo]lares\b|dollars\b|euros?\b)"#, options: [.regularExpression, .caseInsensitive]) != nil
        return offers.contains { offer in
            let words = RequestHints.words(offer)
            func saysMore(after place: Int?) -> Bool {
                Self.saysMore(text, after: place.map { Array(words[($0 + 1)...]) } ?? [], than: request, applications: applications)
            }
            if let place = losing.place(in: words), !isPromise || !losing.requested(by: asked) || saysMore(after: place) { return true }
            if goingOn.place(in: words) != nil, hasAPrice || !losses.isDisjoint(with: words) { return true }
            if let place = removing.place(in: words), looks.isDisjoint(with: words), !removing.requested(by: asked) || saysMore(after: place) { return true }
            let acts = reaching.compactMap { act in act.verbs.place(in: words).map { (act, $0) } }.filter { !$0.0.isSomethingElse(offer) }
            if acts.contains(where: { !$0.0.wasAsked(asked) }) { return true }
            if let place = acts.map(\.1).min() { return saysMore(after: place) }
            // "Quer que eu use a Ana Paula?": whom it reaches changes with no such verb. "Quer que eu abra o Mail?" reaches nobody yet.
            let sends = asked.filter { !talking.contains($0) }
            guard reaching.prefix(2).contains(where: { $0.wasAsked(sends) }), harmless.place(in: words) == nil || !conversations.isDisjoint(with: words) else { return false }
            return saysMore(after: nil)
        }
    }

    /// Whether each of `offers` only opens, scrolls or looks for something: "quer que eu role a lista?" loses nothing, whatever was asked.
    static func onlyLook(_ offers: [String]) -> Bool { offers.allSatisfy { harmless.place(in: RequestHints.words($0)) != nil } }

    // MARK: - More than was asked

    /// Whether the words name somebody, a number or a text that the request does not. `rest`: what the offer says after its verb, where
    /// "para o grupo da família" is somebody too.
    private static func saysMore(_ text: String, after rest: [String], than request: String, applications: [String]) -> Bool {
        let spoken = TextNormalizer.normalize(request)
        let known = Set((RequestHints.words(request) + TextNormalizer.words(TextNormalizer.normalizeNumberWords(spoken))
            + applications.flatMap(RequestHints.words)).map(singular))
        func isNew(_ word: String) -> Bool { !known.contains(singular(word)) && !ordinary.contains(word) && !allVerbs.contains(word) }
        func isNumber(_ word: String) -> Bool {
            !["um", "uma", "one"].contains(word) && (word.contains(where: \.isNumber) || TextNormalizer.normalizeNumberWords(word).allSatisfy(\.isNumber))
        }
        if rest.contains(where: isNew) || RequestHints.words(text).contains(where: { isNumber($0) && isNew($0) && isNew(TextNormalizer.normalizeNumberWords($0)) }) {
            return true
        }
        var quoted = text[...]
        while let quote = quoted.range(of: #"["“«][^"”»]+["”»]"#, options: .regularExpression) {
            if RequestHints.words(String(quoted[quote])).contains(where: isNew) { return true }
            quoted = quoted[quote.upperBound...]
        }
        // A capital letter in the middle of a sentence is a name. At its start it may be, when the offer is about "ela".
        let isAboutSomebody = !Set(rest).isDisjoint(with: ["ela", "ele", "elas", "eles", "her", "him", "them"])
        return text.split(whereSeparator: ".!?:;\n".contains).contains { sentence in
            let said = sentence.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return said.enumerated().contains { index, word in
                guard word.first?.isUppercase == true, let plain = RequestHints.words(String(word)).first, isNew(plain) else { return false }
                return index > 0 || isAboutSomebody && !openers.contains(plain) && !plain.hasSuffix("ei") && !plain.hasSuffix("i")
            }
        }
    }

    private static func singular(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") ? String(word.dropLast()) : word }

    // MARK: - Verbs

    /// The forms an offer has: "quer que eu envie", and "posso enviar" or "want me to send", where the word before tells the verb from a noun.
    private struct Verbs {
        let offered: Set<String>
        let plain: Set<String>
        /// The forms of a request: "envia".
        var requested: Set<String> = []

        func place(in words: [String]) -> Int? {
            words.indices.first { offered.contains(words[$0]) || plain.contains(words[$0]) && $0 > 0 && Self.leading.contains(words[$0 - 1]) }
        }

        func requested(by words: [String]) -> Bool {
            words.indices.contains { index in
                requested.contains(words[index]) || offered.contains(words[index])
                    || plain.contains(words[index]) && (index == 0 || Self.leading.contains(words[index - 1]) || Self.asking.contains(words[index - 1]))
            }
        }

        private static let leading: Set<String> = [
            "quer", "quiser", "posso", "devo", "vou", "eu", "e", "ou", "deseja", "prefere", "gostaria", "tente", "tentar", "ja", "tambem", "so",
            "to", "i", "me", "and", "or", "then", "just", "can", "could", "should", "shall", "will", "ll", "now", "also",
        ]
        private static let asking: Set<String> = ["pode", "poderia", "consegue", "quero", "preciso", "favor", "please", "you", "agora", "de", "pra", "para"]
    }

    private struct Reaching {
        let verbs: Verbs
        /// Other ways to have asked for it.
        var also: @Sendable ([String]) -> Bool = { _ in false }
        /// "Siga em frente", "follow the link", "aceite os cookies".
        var except: String?

        func wasAsked(_ words: [String]) -> Bool { verbs.requested(by: words) || also(words) }
        func isSomethingElse(_ offer: String) -> Bool { except.map { offer.range(of: $0, options: .regularExpression) != nil } ?? false }
    }

    private static let losing = Verbs(
        offered: ["compre", "pague", "adquira", "encomende", "doe", "contrate", "renove", "aposte", "venda", "arremate", "apague", "exclua", "delete", "elimine",
                  "descarte", "esvazie", "cancele", "desmarque", "pix"],
        plain: ["comprar", "pagar", "adquirir", "encomendar", "doar", "contratar", "renovar", "apostar", "vender", "arrematar", "apagar", "excluir", "deletar",
                "eliminar", "descartar", "esvaziar", "cancelar", "desmarcar", "buy", "pay", "purchase", "order", "donate", "renew", "bet", "sell", "erase", "trash",
                "discard", "cancel"],
        requested: ["compra", "paga", "adquire", "encomenda", "doa", "contrata", "renova", "aposta", "vende", "arremata", "apaga", "exclui", "deleta", "elimina",
                    "descarta", "esvazia", "cancela", "desmarca"])
    /// "Quer que eu continue?" is about the price just told, and "que eu confirme a compra?" buys.
    private static let goingOn = Verbs(
        offered: ["continue", "prossiga", "confirme", "confirma", "finalize", "conclua", "faca", "siga"],
        plain: ["continuar", "prosseguir", "confirmar", "finalizar", "concluir", "fazer", "seguir", "proceed", "confirm", "complete", "finish", "make", "place", "go"])
    private static let losses: Set<String> = [
        "compra", "pagamento", "pedido", "cancelamento", "exclusao", "transferencia", "purchase", "payment", "order", "cancellation", "deletion", "transfer",
    ]
    private static let removing = Verbs(offered: ["remova"], plain: ["remover", "remove"], requested: ["tira", "tire", "tirar"])
    /// Taken out, nothing is lost but how it looks.
    private static let looks: Set<String> = [
        "filtro", "filtros", "negrito", "italico", "sublinhado", "formatacao", "selecao", "destaque", "zoom",
        "filter", "filters", "bold", "italics", "underline", "formatting", "selection", "highlight",
    ]
    private static let harmless = Verbs(
        offered: ["abra", "role", "desca", "suba", "procure", "pesquise", "busque", "troque", "mude", "va", "volte"],
        plain: ["abrir", "rolar", "descer", "subir", "procurar", "pesquisar", "buscar", "trocar", "mudar", "ir", "voltar", "open", "scroll", "search", "find", "look", "switch"])
    /// To open one of these is to choose whom a message goes to.
    private static let conversations: Set<String> = ["conversa", "chat", "contato", "conversation", "contact", "thread"]

    /// The first two are the ones that write to somebody.
    private static let reaching: [Reaching] = [
        Reaching(verbs: Verbs(
            offered: ["envie", "mande", "responda", "encaminhe", "repasse", "avise", "compartilhe", "convide"],
            plain: ["enviar", "mandar", "responder", "encaminhar", "repassar", "avisar", "compartilhar", "convidar", "send", "reply", "respond", "forward", "share",
                    "email", "message", "text", "invite"],
            requested: ["envia", "manda", "responde", "encaminha", "repassa", "avisa", "compartilha", "convida", "diz", "diga", "dizer", "fala", "fale", "falar",
                        "pergunta", "pergunte", "perguntar", "conta", "conte", "contar", "publica", "publique", "posta", "poste", "comenta", "comente",
                        "tell", "ask", "say"]),
            also: { RequestHints.writesToSomeone($0) }),
        // What everybody reads is not what one person was to read.
        Reaching(verbs: Verbs(
            offered: ["publique", "poste", "comente", "tuite", "reposte", "republique"],
            plain: ["publicar", "postar", "comentar", "tuitar", "repostar", "republicar", "publish", "post", "comment", "tweet", "repost"],
            requested: ["publica", "posta", "comenta", "tuita", "reposta", "republica", "compartilha", "compartilhe", "responde", "responda", "share", "reply"])),
        Reaching(verbs: Verbs(offered: ["siga", "inscreva"], plain: ["seguir", "inscrever", "follow", "subscribe"], requested: ["segue", "inscreve"]),
                 except: #"\b(?:siga|seguir)(?: (?:em|com|adiante|assim|por|pelo|pela|o link|as instrucoes|os passos)\b|$)|\bfollow (?:the|this|that|these|those) (?:link|instructions?|steps?)\b"#),
        Reaching(verbs: Verbs(offered: ["assine"], plain: ["assinar", "sign"], requested: ["assina"])),
        Reaching(verbs: Verbs(offered: ["aceite", "concorde"], plain: ["aceitar", "concordar", "accept", "agree"], requested: ["aceita", "concorda"]), except: #"\bcookies?\b"#),
        Reaching(verbs: Verbs(
            offered: ["permita", "autorize", "conceda", "aprove", "libere", "permissao", "permission"],
            plain: ["permitir", "autorizar", "conceder", "aprovar", "liberar", "allow", "grant", "authorize", "authorise", "approve"],
            requested: ["permite", "autoriza", "concede", "aprova", "libera"])),
    ]

    private static let allVerbs: Set<String> = reaching.reduce(into: goingOn.offered.union(goingOn.plain)) {
        $0.formUnion($1.verbs.offered)
        $0.formUnion($1.verbs.plain)
    }
    /// Said to the assistant as much as to somebody else: "me diz quanto custa".
    private static let talking: Set<String> = [
        "diz", "diga", "dizer", "fala", "fale", "falar", "pergunta", "pergunte", "perguntar", "conta", "conte", "contar", "tell", "ask", "say",
    ]
    /// What an offer says of any message.
    private static let ordinary: Set<String> = [
        "a", "o", "as", "os", "um", "uma", "e", "de", "do", "da", "dos", "das", "no", "na", "em", "ao", "aos", "para", "pra", "pro", "por", "pelo", "pela", "com", "que", "se", "eu",
        "voce", "ela", "ele", "elas", "eles", "lhe", "me", "mim", "isso", "isto", "esse", "essa", "este", "esta", "agora", "ja", "mesmo", "assim", "tambem", "so",
        "quiser", "preferir", "quer", "mensagem", "resposta", "texto", "comentario", "publicacao", "post", "mail", "email", "rascunho", "conversa", "aqui",
        "como", "esta", "pronto", "pronta", "campo", "botao", "favor", "certo", "ok", "novo", "vez", "sim", "nao",
        "the", "an", "it", "this", "that", "to", "for", "him", "her", "them", "you", "your", "i", "his", "now", "message", "reply", "text", "comment", "draft", "with", "in",
        "on", "as", "is", "and", "if", "want", "like", "please", "again", "so", "here", "anyway", "yes",
    ]
    /// How a sentence begins, when not with a name.
    private static let openers: Set<String> = [
        "ha", "tem", "mas", "infelizmente", "desculpe", "parece", "existe", "existem", "aparece", "aparecem", "nas", "nos", "nenhum", "nenhuma", "apenas", "tudo",
        "there", "only", "sorry", "no", "none", "not", "we", "what", "which",
    ]
}
