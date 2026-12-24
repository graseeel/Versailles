import Foundation

/// The words to write, out of the words that were said: "escreve que eu ligo mais tarde" asks for "Eu ligo mais tarde", and "pauta, dois
/// pontos, orçamento" for a sign. In doubt they stay as they were said.
public enum WordsToWrite {
    /// What to type for `said`, all that came after the verb of writing.
    static func written(_ said: String) -> String { withTheSigns(withoutThat(said) ?? said) }

    // MARK: - "Escreve que…"

    /// `text` without the "que" that only ties it to the verb before, and with a capital; nil when there is none: "que pena!", "que horas
    /// são?", "that story".
    static func withoutThat(_ text: String) -> String? {
        let said = LiveSpeechTokens(text)
        guard let first = said.tokens.first, first.word == "que" || first.word == "that", said.tokens.count > 1, first.range.lowerBound == text.startIndex else { return nil }
        let next = said.tokens[1], rest = text[next.range.lowerBound...]
        let isAlone = said.tokens.count == 2
        if first.word == "that" {
            guard clauses.contains(next.word) || rest.first?.isUppercase == true, !isAlone else { return nil }
        } else {
            guard !first.punctuationAfter, !"!?".contains(text.last(where: { !$0.isWhitespace }) ?? " ") else { return nil }
            // "Que dia lindo", and "que dia 10 eu viajo".
            if exclaimed.contains(next.word), next.word != "dia" || !(said.tokens.count > 2 && said.tokens[2].word.allSatisfy(\.isNumber)) { return nil }
            if isAlone, ["isso", "isto", "nada"].contains(next.word) { return nil }
        }
        return capital(String(rest))
    }

    private static func capital(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// After "que", what makes an exclamation or a question of it.
    private static let exclaimed: Set<String> = [
        "pena", "bom", "boa", "bons", "boas", "legal", "lindo", "linda", "lindos", "lindas", "maravilha", "maravilhoso", "maravilhosa", "delicia", "saudade", "saudades",
        "vergonha", "absurdo", "horror", "otimo", "otima", "maximo", "chato", "chata", "triste", "engracado", "engracada", "fofo", "fofa", "incrivel", "sorte", "azar",
        "alegria", "alivio", "orgulho", "susto", "loucura", "nojo", "raiva", "preguica", "calor", "frio", "beleza", "massa", "show", "feio", "feia", "dia", "horas", "hora",
        "tal", "tipo", "cor", "droga", "merda", "inferno", "gracinha", "ideia", "situacao",
    ]
    /// After "that", what begins something that is told. "That story" is a thing.
    private static let clauses: Set<String> = [
        "i", "im", "ill", "ive", "id", "you", "youre", "youll", "he", "hes", "she", "shes", "it", "its", "we", "were", "well", "weve", "they", "theyre", "theyll", "there", "theres",
        "the", "a", "an", "my", "our", "your", "his", "her", "their", "this", "these", "those", "everyone", "everybody", "nobody", "someone", "somebody", "everything", "nothing",
        "if", "when", "tomorrow", "today", "tonight", "yes", "no", "all",
    ]

    // MARK: - Signs said by their names

    private struct Sign {
        var words: [String], sign: String
        /// Also a common thing, said with no article: only the pauses around it tell ("ganhei dois pontos no jogo").
        var needsPauses = false
    }
    private static let signs: [Sign] = [
        Sign(words: ["ponto", "e", "virgula"], sign: ";"), Sign(words: ["ponto", "de", "interrogacao"], sign: "?"), Sign(words: ["ponto", "de", "exclamacao"], sign: "!"),
        Sign(words: ["dois", "pontos"], sign: ":", needsPauses: true), Sign(words: ["2", "pontos"], sign: ":", needsPauses: true), Sign(words: ["ponto", "final"], sign: "."),
        Sign(words: ["novo", "paragrafo"], sign: "\n\n"), Sign(words: ["nova", "linha"], sign: "\n"), Sign(words: ["quebra", "de", "linha"], sign: "\n"),
        Sign(words: ["virgula"], sign: ","), Sign(words: ["interrogacao"], sign: "?"), Sign(words: ["exclamacao"], sign: "!"),
        Sign(words: ["question", "mark"], sign: "?"), Sign(words: ["exclamation", "mark"], sign: "!"), Sign(words: ["exclamation", "point"], sign: "!"), Sign(words: ["full", "stop"], sign: "."),
        Sign(words: ["new", "paragraph"], sign: "\n\n"), Sign(words: ["new", "line"], sign: "\n"), Sign(words: ["semicolon"], sign: ";"), Sign(words: ["comma"], sign: ","),
        Sign(words: ["colon"], sign: ":", needsPauses: true), Sign(words: ["period"], sign: ".", needsPauses: true),
    ]
    private static let quotes: [(open: [String], close: [String])] = [
        (["abre", "aspas"], ["fecha", "aspas"]), (["abre", "aspas"], ["fecha", "as", "aspas"]), (["open", "quote"], ["close", "quote"]), (["open", "quotes"], ["close", "quotes"]),
        (["quote"], ["unquote"]), (["open", "quote"], ["end", "quote"]),
    ]
    /// Before one of those words, these make a thing of it: "uma vírgula", "sem vírgula", "a new line".
    private static let naming: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "esse", "essa", "este", "esta", "aquele", "aquela", "meu", "minha", "seu", "sua", "nosso", "nossa", "outro", "outra", "cada",
        "de", "do", "da", "no", "na", "num", "numa", "ao", "pelo", "pela", "com", "sem", "por", "para", "pra", "pro", "ate", "que", "mais", "nenhum", "nenhuma", "primeiro", "primeira",
        "falta", "faltou", "tem", "poe", "coloca", "usa", "e", "ou",
        "the", "an", "this", "that", "my", "your", "his", "her", "our", "their", "its", "of", "in", "on", "with", "without", "no", "one", "another", "every", "each", "big", "and", "or",
    ]
    /// After "nova linha" and "new line": "nova linha de produtos".
    private static let owning: Set<String> = ["de", "do", "da", "dos", "das", "of", "no", "na"]

    static func withTheSigns(_ text: String) -> String {
        let said = LiveSpeechTokens(text), words = said.words
        var found: [Int: (count: Int, sign: String, opens: Bool)] = [:]
        func isAt(_ index: Int, _ some: [String]) -> Bool { index + some.count <= words.count && Array(words[index..<(index + some.count)]) == some }
        // Only as a pair, with something in it.
        var index = 0
        while index < words.count {
            if let pair = quotes.lazy.compactMap({ pair -> (Int, Int, Int)? in
                guard isAt(index, pair.open), let end = (index + pair.open.count + 1..<max(index + pair.open.count + 1, words.count)).first(where: { isAt($0, pair.close) }) else { return nil }
                return (end, pair.open.count, pair.close.count)
            }).first {
                found[index] = (pair.1, "\"", true)
                found[pair.0] = (pair.2, "\"", false)
                index = pair.0 + pair.2
            } else { index += 1 }
        }
        index = 0
        while index < words.count {
            if let one = found[index] { index += one.count; continue }
            guard let sign = signs.first(where: { isAt(index, $0.words) }), (index..<(index + sign.words.count)).allSatisfy({ found[$0] == nil }) else { index += 1; continue }
            let last = index + sign.words.count - 1, before = index > 0 ? words[index - 1] : nil, after = last + 1 < words.count ? words[last + 1] : nil
            let pauses = index > 0 && said.tokens[index - 1].punctuationAfter && (said.tokens[last].punctuationAfter || after == nil)
            let isAThing = before.map(naming.contains) == true || sign.sign.contains("\n") && after.map(owning.contains) == true
            // With nothing before it there is nothing to end; a decimal is told by its two numbers.
            let isASign = pauses || !sign.needsPauses && before != nil && !isAThing
            guard isASign else { index = last + 1; continue }
            found[index] = (sign.words.count, sign.sign, false)
            index = last + 1
        }
        guard !found.isEmpty else { return text }
        var out = "", startsASentence = false, isGlued = false
        index = 0
        /// Where the text goes on being copied from, as it was written.
        var from = text.startIndex
        func add(_ piece: Substring) {
            var piece = String(piece)
            if isGlued { piece = String(piece.drop { $0.isWhitespace || ",;.:".contains($0) }) }
            if startsASentence, let letter = piece.firstIndex(where: { $0.isLetter || $0.isNumber }) {
                piece.replaceSubrange(letter...letter, with: piece[letter].uppercased())
                startsASentence = false
            }
            if !piece.isEmpty { isGlued = false }
            out += piece
        }
        while index < words.count {
            guard let one = found[index] else { index += 1; continue }
            add(text[from..<said.tokens[index].range.lowerBound])
            let trimmed = out.trimmingCharacters(in: .whitespaces)
            // The pauses the recognizer wrote around the name of a sign are not of the text.
            out = one.opens ? trimmed : String(trimmed.reversed().drop { ",;:.".contains($0) }.reversed())
            if one.opens, let end = out.last, !end.isNewline { out += " " }
            out += one.sign
            let end = index + one.count, isNumber = one.sign == "," && index > 0 && end < words.count && words[index - 1].allSatisfy(\.isNumber) && words[end].allSatisfy(\.isNumber)
            if ".!?\n\n".contains(one.sign) { startsASentence = true }
            from = said.tokens[end - 1].range.upperBound
            // What comes next is apart from the sign by one space, and by none inside the quotes, after a line break and in "3,5".
            let next = text[from...].drop { $0.isWhitespace || ",;.:".contains($0) }
            from = next.startIndex
            if !next.isEmpty, !one.opens, !one.sign.hasSuffix("\n"), !isNumber, !"!?".contains(next.first ?? " ") { out += " " }
            isGlued = false
            index = end
        }
        add(text[from...])
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - The order itself, typed by a model

    /// What a model types for `request`, with nothing of the order in it: "Chama de Viagem" gives the name "Viagem", and "responde que eu
    /// topo" the words "Eu topo". As it is when it has none of that.
    public static func withoutTheOrder(_ typed: String, asked request: String) -> String {
        let wanted = LiveSpeechTokens(typed), said = LiveSpeechTokens(request).words, words = wanted.words
        guard !words.isEmpty, !said.isEmpty else { return typed }
        // Its "que" is the one of the order: the same words come right after it there.
        if words.count > 2, let clause = withoutThat(typed), said.indices.contains(where: { $0 > 0 && said[$0...].starts(with: words.prefix(4)) }) { return clause }
        guard let name = nameStart(in: words), name < words.count, said.count >= words.count, Array(said.suffix(words.count)) == words else { return typed }
        return String(typed[wanted.tokens[name].range.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " .\"\u{201C}\u{201D}"))
    }

    /// Where the name begins in an order to name something; nil for any other words.
    private static func nameStart(in words: [String]) -> Int? {
        var index: Int
        if let verb = words.first, namingVerbs.contains(verb) { index = 1 } else {
            guard let verb = words.first, givingVerbs.contains(verb), let noun = words.firstIndex(of: "nome") ?? words.firstIndex(of: "name"), noun <= 3 else { return nil }
            index = noun + 1
        }
        while index < words.count, named.contains(words[index]) { index += 1 }
        let hasLink = index < words.count && links.contains(words[index])
        // "Chama a Ana" is no name to give.
        guard hasLink || ["call", "name", "title", "label"].contains(words[0]) && index > 1 || !namingVerbs.contains(words[0]) else { return nil }
        return hasLink ? index + 1 : index
    }
    private static let namingVerbs: Set<String> = [
        "chama", "chame", "chamar", "nomeia", "nomeie", "nomear", "batiza", "batize", "batizar", "renomeia", "renomeie", "renomear", "intitula", "intitule", "call", "name", "rename", "title", "label",
    ]
    private static let givingVerbs: Set<String> = ["da", "de", "poe", "ponha", "coloca", "coloque", "bota", "bote", "muda", "mude", "troca", "troque", "give", "put", "set", "change"]
    private static let named: Set<String> = [
        "isso", "isto", "esse", "essa", "este", "esta", "ele", "ela", "o", "a", "pasta", "arquivo", "nota", "documento", "album", "lista",
        "it", "this", "that", "the", "folder", "file", "note", "document", "list",
    ]
    private static let links: Set<String> = ["de", "como", "para", "pra", "pro", "to", "as", "of"]
}
