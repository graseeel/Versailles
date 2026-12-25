import Foundation

/// What is said only to be polite: "por gentileza", "se não for incômodo", "obrigado", "if you don't mind". It asks for nothing, and at the
/// start or at the end of a request it changes nothing of what is asked. This is the one place that knows it, by how it is made and not by the
/// sentence. It is left out only to recognize an order that this Mac does by itself: the model and whoever writes get the sentence as it was
/// said, because in "pede pra Ana me ligar quando puder" nobody here can tell the courtesy from the message.
///
/// It is content in a request that carries a text ("escreve obrigado", "anota ligar quando puder"), where the words before lead to it ("manda
/// um valeu") and where it is written as a name ("toca Thank You"). Said alone it is no request, and in the answer to a question it stays.
public enum Courtesy {
    /// `text` without the courtesy it opens and closes with, as it was written. The same when there is none or it may be content.
    /// `name`: how many words in front are the assistant's name. `isWhole`: anything may be left, a word or what has no verb ("pausa, por
    /// gentileza", "próxima aba, se puder"), for the grammar, which knows an order when it reads one. `keepsTheEnd`: only what it opens with.
    public static func without(_ text: String, name: Int = 0, isWhole: Bool = false, keepsTheEnd: Bool = false) -> String {
        let said = LiveSpeechTokens(text), words = said.words
        guard words.count > name + 1 else { return text }
        var start = name, end = words.count
        while let length = opening(words[start..<end], isWhole: isWhole) { start += length }
        if !keepsTheEnd, !carriesAText(said, start..<end) {
            while let length = closing(said, start..<end, isWhole: isWhole) { end -= length }
            while let length = opening(words[start..<end], isWhole: isWhole) { start += length }
        }
        guard start > name || end < words.count, start < end, isWhole || end - start > 1 && opensARequest(words[start..<end]) && !words[start..<end].allSatisfy(answering.contains) else { return text }
        let isAsked = text.reversed().first { !$0.isWhitespace } == "?"
        return (name > 0 ? said.text(of: 0..<name) + ", " : "") + (end == words.count ? said.text(from: start) : said.text(of: start..<end) + (isAsked ? "?" : ""))
    }

    private enum Kind {
        /// "Por favor", "please".
        case plain
        /// "Se puder", "fazendo o favor", "if you don't mind".
        case clause
        case thanks
    }
    private static let longest = 10

    private static func kind(_ words: ArraySlice<String>) -> Kind? {
        guard let first = words.first, let last = words.last else { return nil }
        if words.count == 1 ? plain.contains(first) : words.count == 2 && (["por", "pelo", "pela"].contains(first) && favors.contains(last) || pairs.contains([first, last])) { return .plain }
        if ["se", "quando", "assim", "caso", "if", "when", "whenever"].contains(first) {
            let rest = words.dropFirst()
            guard rest.allSatisfy({ clause.contains($0) || able.contains($0) || trouble.contains($0) || spare.contains($0) }) else { return nil }
            // "Se não for incômodo", and not "se der problema"; "se puder", and not "se não puder". "Quando for hora" says when.
            let isDenied = rest.contains(where: denying.contains)
            if rest.contains(where: trouble.contains) { return isDenied ? .clause : nil }
            return !isDenied && (rest.contains(where: able.contains) || rest.contains(where: having.contains) && rest.contains(where: spare.contains)) ? .clause : nil
        }
        // "Faz favor", "fazendo a gentileza", "me faz esse favor".
        let made = first == "me" ? words.dropFirst() : words
        if let verb = made.first, made.count > 1, doing.contains(verb), favors.contains(last), made.dropFirst().dropLast().allSatisfy({ ["o", "a", "um", "uma", "1", "me", "esse", "essa"].contains($0) }) { return .clause }
        guard let at = words.firstIndex(where: thanks.contains) else { return nil }
        return words[..<at].allSatisfy(beforeThanks.contains) && words[at...].allSatisfy({ thanks.contains($0) || afterThanks.contains($0) }) ? .thanks : nil
    }

    /// How many words at the start are courtesy, with a request right after them.
    private static func opening(_ words: ArraySlice<String>, isWhole: Bool) -> Int? {
        let most = min(words.count - 1, longest)
        guard most > 0 else { return nil }
        return (1...most).last { length in
            let said = words.prefix(length), next = words[words.startIndex + length]
            guard isWhole || opensARequest(words.dropFirst(length)) else { return false }
            // "Se puder me manda o link": to whom it goes is of what is asked.
            if toWhom.contains(said.last ?? ""), !["for", "excuse"].contains(said.dropLast().last ?? "") { return false }
            // "Obrigado por tudo", "valeu, para mim está bom".
            if let kind = kind(said) { return kind != .thanks || (isWhole || asksForSomething(words.dropFirst(length))) && !["para", "ve", "le", "me", "eu", "que", "como"].contains(next) }
            // "Você poderia fazer o favor de abrir", "me faz um favor, abre", "do me a favor and open", "would you be so kind as to open".
            guard let favor = said.lastIndex(where: { favors.contains($0) || ["favour", "kind"].contains($0) }), said.contains(where: { doing.contains($0) || ["do", "be"].contains($0) }) else { return false }
            return said[..<favor].allSatisfy { doing.contains($0) || beforeAFavor.contains($0) } && said[(favor + 1)...].allSatisfy { ["de", "e", "pra", "mim", "and", "as", "to", "enough", "for", "me"].contains($0) }
        }
    }

    /// How many words at the end are courtesy, and no part of what is asked.
    private static func closing(_ said: LiveSpeechTokens, _ range: Range<Int>, isWhole: Bool) -> Int? {
        let words = said.words
        guard range.count > 1, let length = (1...min(range.count - 1, longest)).last(where: { kind(words[(range.upperBound - $0)..<range.upperBound]) != nil }) else { return nil }
        let start = range.upperBound - length, kind = kind(words[start..<range.upperBound])
        let before = said.text[said.tokens[start - 1].range.upperBound..<said.tokens[start].range.lowerBound]
        // "Pesquisa a frase: por favor", "põe na nota: beijo, obrigado": what a colon leads to is the thing itself.
        if before.contains(":") || kind != .plain && leadsToAText(said, range.lowerBound..<start) { return nil }
        if kind == .thanks, !isWhole, !asksForSomething(words[range.lowerBound..<start]) { return nil }
        if before.contains(where: ",;.!?–—…".contains) { return length }
        // "Um valeu", "o significado de por favor", "como se diz obrigado".
        let verb = words[range.lowerBound]
        let isAfterOne = said.text[said.tokens[start - 1].range].lowercased() == "one"
        guard start - 1 == range.lowerBound || isAfterOne || !leading.contains(words[start - 1]) else { return nil }
        if kind == .plain { return length }
        // "Toca Thank You", "pesquisa receita quando der", "coloca no fim muito obrigado": with no pause it may be of what is asked.
        let isWritten = said.text[said.tokens[start].range].first?.isUppercase == true && said.text[said.tokens[range.lowerBound].range].last?.isUppercase != true
        guard !isWritten, !searching.contains(verb), !asking.contains(verb) else { return nil }
        // "Toca a música obrigado", "apaga a frase quando puder": it is known by its words, and these may be the ones.
        if knownByWords.contains(words[start - 1]), kind == .thanks || ActionVerbs.delete.contains(verb) { return nil }
        return kind == .clause || start - 1 > range.lowerBound && !quoting.contains(verb) ? length : nil
    }

    /// "Põe na nota: beijo", and not "às 15:30".
    private static func leadsToAText(_ said: LiveSpeechTokens, _ range: Range<Int>) -> Bool {
        range.dropLast().contains { said.text[said.tokens[$0].range.upperBound..<said.tokens[$0 + 1].range.lowerBound].contains(":") && Int(said.words[$0 + 1]) == nil }
    }

    /// Whether `words` start as a request: with an order, a wish, a question or the thing itself. "Tudo bem, obrigado" and "não, obrigado" are none.
    private static func opensARequest(_ words: ArraySlice<String>) -> Bool {
        guard let word = words.first else { return false }
        // "Dá play no segundo", "dá um pause". "Da" alone is "of the".
        if ["da", "de"].contains(word) { return words.dropFirst().prefix(2).contains { ["play", "pause", "pausa", "stop"].contains($0) } }
        // "O segundo vídeo", "the last one": named with no verb.
        if naming.contains(word) { return (2...5).contains(words.count) }
        return CalledByName.isVerbOfAnOrder(word) && word != "por" || openers.contains(word) || asking.contains(word)
    }

    /// Whether an order or a question is in `words`, after how it is asked for. "Agora deu certo, valeu", "that's all, thanks" and "a página abriu,
    /// obrigado" ask for nothing: the thanks are what was said.
    private static func asksForSomething(_ words: ArraySlice<String>) -> Bool {
        let order = words.drop(while: wishing.contains)
        guard let verb = order.first else { return false }
        return !naming.contains(verb) && !wishing.contains(verb) && opensARequest(order) || seeing.contains(verb)
    }

    /// Whether something in the request is to be written, sent or told, as it was said: "abre o Notas e escreve obrigado". "Me diz as horas" is a question.
    private static func carriesAText(_ said: LiveSpeechTokens, _ range: Range<Int>) -> Bool {
        let words = said.words
        return range.contains { at in
            guard at == range.lowerBound || beforeAVerb.contains(words[at - 1]) || said.tokens[at - 1].punctuationAfter else { return false }
            if telling.contains(words[at]) { return !(at > range.lowerBound && words[at - 1] == "me" || at + 1 < range.upperBound && words[at + 1] == "me") }
            return carriers.contains(words[at]) || ["faz", "faca", "fazer", "make"].contains(words[at]) && !written.isDisjoint(with: words[range])
        }
    }

    private static let plain: Set<String> = ["please", "pls", "plz", "pfv", "pfvr", "pf", "kindly"]
    private static let pairs: Set<[String]> = [["pretty", "please"], ["com", "licenca"], ["excuse", "me"]]
    private static let favors: Set<String> = ["favor", "favorzinho", "gentileza", "obsequio", "bondade", "caridade", "delicadeza"]
    private static let toWhom: Set<String> = ["me", "te", "lhe", "lhes", "nos"]
    private static let knownByWords: Set<String> = [
        "frase", "expressao", "texto", "trecho", "titulo", "nome", "musica", "cancao", "faixa", "botao", "opcao",
        "phrase", "sentence", "expression", "text", "title", "name", "song", "track", "button", "option",
    ]
    private static let doing: Set<String> = ["faz", "faca", "fazer", "fazendo", "faria", "fazia", "fizer", "fizesse"]
    private static let beforeAFavor: Set<String> = [
        "voce", "vc", "ce", "tu", "o", "a", "um", "uma", "1", "senhor", "senhora", "pode", "poderia", "podia", "consegue", "me", "se", "can", "could", "would", "will", "you", "do", "be", "so", "please",
    ]
    /// "Se puder", "quando der", "if you could".
    private static let able: Set<String> = ["puder", "puderem", "pudesse", "possa", "possam", "der", "desse", "possivel", "conseguir", "conseguirem", "can", "could", "possible", "kind"]
    /// "Se não for incômodo", "se não se importar", "if you don't mind".
    private static let trouble: Set<String> = ["incomodo", "incomodar", "incomoda", "atrapalhar", "importar", "importa", "pedir", "problema", "trabalho", "mind", "trouble", "bother", "problem"]
    private static let denying: Set<String> = ["nao", "not", "no", "don", "dont", "t", "wouldn", "isn"]
    /// "Se tiver um tempinho", "when you have a minute".
    private static let having: Set<String> = ["tiver", "tiverem", "houver", "sobrar", "have", "get", "got"]
    private static let spare: Set<String> = ["tempo", "tempinho", "jeito", "como", "chance", "time", "moment", "minute", "second"]
    private static let clause: Set<String> = having.union(denying).union([
        "voce", "vc", "ce", "tu", "o", "a", "senhor", "senhora", "eu", "me", "te", "lhe", "se", "que", "for", "fosse", "muito", "demais", "um", "uma", "1", "ai", "pra", "para", "mim", "ja", "claro",
        "you", "it", "is", "its", "s", "do", "so", "too", "much", "to", "be", "a", "the", "any", "of", "that", "would",
    ])
    private static let thanks: Set<String> = [
        "obrigado", "obrigada", "obrigadao", "obrigadinho", "obrigadinha", "brigado", "brigada", "brigadao", "valeu", "vlw", "agradeco", "agradecido", "agradecida", "grato", "grata", "thanks", "thank", "thx", "cheers",
    ]
    private static let beforeThanks: Set<String> = ["muito", "muitissimo", "mto", "desde", "ja", "e", "and", "many"]
    private static let afterThanks: Set<String> = ["mesmo", "ta", "viu", "hein", "de", "novo", "you", "so", "very", "much", "a", "lot", "again", "in", "advance"]
    /// What leaves the next word to be what is asked for: an article, a preposition, a verb of saying.
    private static let leading: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "1", "de", "do", "da", "dos", "das", "com", "sem", "em", "no", "na", "por", "pra", "para", "pro", "que", "ou", "como", "diz", "dizer", "dizendo", "significa", "escrito", "palavra", "palavras",
        "chamado", "chamada", "chama", "the", "an", "of", "with", "without", "to", "for", "that", "or", "as", "called", "named", "say", "says", "saying", "word", "words", "mean", "means", "escreve", "escrever", "fala", "pronuncia", "spell", "pronounce", "write", "my", "your", "meu", "minha",
    ]
    /// They take a text, whose end is of it.
    private static let carriers: Set<String> = ActionVerbs.forms([
        "digitar", "anotar", "mandar", "enviar", "encaminhar", "responder", "comentar", "postar", "publicar", "avisar", "lembrar", "ditar", "perguntar", "adicionar", "acrescentar", "criar", "agendar", "soletrar", "escrever", "inserir", "incluir",
    ]).union(["inclui", "inclua", "write", "type", "send", "reply", "respond", "answer", "comment", "post", "publish", "text", "email", "message", "dm", "note", "jot", "remind", "dictate", "draft", "add", "append", "insert", "caption", "spell", "ask", "create"])
    private static let telling: Set<String> = ["diz", "diga", "dizer", "fala", "fale", "falar", "say", "tell"]
    private static let written: Set<String> = ["nota", "lembrete", "mensagem", "recado", "bilhete", "lista", "texto", "note", "reminder", "message", "list"]
    private static let beforeAVerb: Set<String> = ["e", "and", "depois", "then", "entao", "ai", "pode", "poderia", "podia", "consegue", "voce", "vc", "ce", "me", "pra", "para", "quero", "queria", "preciso", "to", "you", "please", "agora", "now", "vai"]
    private static let searching: Set<String> = ActionVerbs.forms(["pesquisar", "procurar", "buscar", "achar", "encontrar"]).union(["search", "find", "google", "look"])
    /// What comes after them may be words to put somewhere or to say in another language.
    private static let quoting: Set<String> = ["coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha", "put", "traduz", "traduza", "traduzir", "translate", "repete", "repita", "repeat"]
    private static let asking: Set<String> = [
        "que", "qual", "quais", "quanto", "quanta", "quantos", "quantas", "onde", "quem", "como", "what", "whats", "which", "how", "where", "who",
    ]
    private static let wishing: Set<String> = [
        "quero", "queria", "gostaria", "de", "preciso", "pode", "podia", "poderia", "consegue", "voce", "vc", "ce", "tu", "deixa", "deixe", "me", "eu", "vamos", "bora", "agora", "entao", "tem", "como", "pra",
        "i", "want", "wanna", "d", "like", "to", "can", "could", "would", "will", "you", "let", "lets", "s", "now",
    ]
    private static let seeing: Set<String> = ["ver", "ouvir", "assistir", "see", "hear", "watch"]
    private static let naming: Set<String> = ["o", "a", "os", "as", "esse", "essa", "este", "esta", "aquele", "aquela", "the", "this", "that"]
    /// "Pode sim, por favor", "quero, obrigado", "agora não, obrigado": an answer, and no request.
    private static let answering: Set<String> = [
        "sim", "nao", "pode", "podia", "ser", "quero", "queria", "eu", "voce", "vc", "ce", "consegue", "claro", "isso", "deixa", "agora", "ja", "entao", "tem", "ta", "bom", "bem", "ok", "mesmo", "preciso", "gostaria", "vamos", "bora",
        "yes", "no", "not", "now", "i", "you", "we", "can", "could", "would", "will", "do", "am", "im", "good", "fine", "sure", "lets", "let", "s",
    ]
    private static let openers: Set<String> = [
        "roda", "rode", "rodar", "solta", "solte", "assiste", "assista", "quero", "queria", "gostaria", "preciso", "pode", "podia", "poderia", "consegue", "voce", "vc", "ce", "deixa", "deixe", "me", "eu", "vamos", "bora", "tem", "agora", "entao",
        "i", "can", "could", "would", "will", "let", "lets", "watch", "put", "start", "run", "hit", "now",
    ]
}
