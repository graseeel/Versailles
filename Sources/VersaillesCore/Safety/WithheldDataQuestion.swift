import Foundation

/// The model's question with every ask for withheld data taken out (N2).
///
/// Retest 7c, M16: the pill showed "Não preencho senha nem cartão. Qual nome, senha e número do cartão
/// devo preencher?". The first sentence is Versailles's own; the second, the model's, still asked for the password
/// and the card. Here the names of withheld data (`WithheldRequestData.names`), with the words that hang on them
/// ("a sua senha", "o número do cartão de crédito"), leave the question, and so does the comma or "e"/"ou" that
/// joined them: "Qual nome devo preencher?". A sentence left with nothing to ask goes whole, and so does one that
/// only says such data is not used. Words only, no list of questions; the person's text is never read here.
extension WithheldRequestData {
    /// Whether `text` names any withheld data (a password, a card, a CPF, a payment), whatever the verb.
    public static func namesWithheldData(_ text: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        return words.contains { word in names.contains { $0.words == [word] } }
    }

    /// `question` without its asks for withheld data; nil when nothing else is left to ask.
    public static func questionWithoutWithheldData(_ question: String) -> String? {
        let kept = sentences(of: question).compactMap(sentenceWithoutWithheldData)
        let joined = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    // MARK: - Words

    /// Words that hang on a withheld name from before it: "a sua senha", "o número do cartão", "credit card".
    static let leadingModifiers: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "sua", "seu", "suas", "seus", "the", "your", "numero", "numeros",
        "number", "do", "da", "de", "dos", "das", "codigo", "code", "dados", "data", "credit", "debit", "security",
        "of", "nova", "novo", "new",
    ]
    /// Words that hang on it from after it: "cartão de crédito", "card number", "senha (CVV)".
    static let trailingModifiers: Set<String> = [
        "number", "numbers", "details", "info", "code", "credito", "debito", "cvv", "pin",
    ]
    /// Words that join the asks of a list.
    static let joiners: Set<String> = ["e", "ou", "nem", "and", "or"]
    /// Question words that may open one ask of a list: "… e qual senha".
    static let interrogatives: Set<String> = ["qual", "quais", "que", "what", "which"]
    /// Words that ask nothing by themselves: what is left of "Qual é a sua senha?" once the password goes.
    static let emptyWords: Set<String> = [
        "qual", "quais", "que", "o", "a", "os", "as", "e", "de", "do", "da", "dos", "das", "devo", "deve", "devem",
        "preencher", "preencho", "preencha", "informar", "informe", "usar", "uso", "use", "digitar", "digito",
        "colocar", "coloco", "me", "diga", "passe", "passa", "por", "favor", "voce", "pode", "poderia", "sua", "seu",
        "suas", "seus", "para", "pra", "no", "na", "nos", "nas", "em", "campo", "campos", "um", "uma", "ou", "nem",
        "quer", "quero", "isso", "esse", "essa", "dados", "valor", "valores", "numero", "tambem", "ainda", "agora",
        "what", "which", "is", "are", "the", "your", "should", "i", "fill", "in", "enter", "type", "please",
        "tell", "can", "you", "for", "field", "fields", "of", "and", "or", "to", "want", "also", "value",
        "values", "data", "number", "it", "that", "this", "would", "like", "give",
    ]
    /// Words that make a sentence say the data is not used, which the notice already said.
    static let negations: Set<String> = ["nao", "not", "never", "nunca", "cannot", "cant", "dont", "t"]

    // MARK: - Pieces

    /// The sentences of `text`, each with its own closing mark.
    static func sentences(of text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var previousWasEnd = false
        for character in text {
            if previousWasEnd, character.isWhitespace {
                result.append(current)
                current = ""
                previousWasEnd = false
                continue
            }
            current.append(character)
            previousWasEnd = character == "?" || character == "." || character == "!"
        }
        if !current.isEmpty { result.append(current) }
        return result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func normalizedWords(_ token: String) -> [String] {
        TextNormalizer.words(TextNormalizer.normalize(token))
    }

    private static func namesWithheld(_ token: String) -> Bool {
        normalizedWords(token).contains { word in names.contains { $0.words == [word] } }
    }

    /// Whether `token` is a word that joins the asks of a list.
    /// Read as written, not normalized: "é" is no "e".
    private static func isJoiner(_ token: String) -> Bool {
        joiners.contains(token.lowercased().trimmingCharacters(in: .punctuationCharacters))
    }

    /// Whether `token` ends one ask of a list with its own mark: "nome," or "senha;".
    private static func endsWithComma(_ token: String) -> Bool {
        token.hasSuffix(",") || token.hasSuffix(";")
    }

    /// The closing mark of a sentence carried by its last token ("cartão?"), so it survives the token.
    private static func closingMark(of token: String) -> String {
        String(token.reversed().prefix { "?.!".contains($0) }.reversed())
    }

    /// One sentence without its asks for withheld data; nil when nothing is left to ask.
    static func sentenceWithoutWithheldData(_ sentence: String) -> String? {
        var tokens = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.contains(where: namesWithheld) else { return sentence }
        let words = tokens.flatMap(normalizedWords)
        // "Não posso preencher a senha.": the notice already says so.
        if words.contains(where: negations.contains) { return nil }

        var removed = Array(repeating: false, count: tokens.count)
        let closing = tokens.last.map(closingMark) ?? ""
        var index = 0
        while index < tokens.count {
            guard namesWithheld(tokens[index]) else {
                index += 1
                continue
            }
            // The ask: the name, the words before it that hang on it, the words after it that do too.
            var start = index
            while start > 0, !endsWithComma(tokens[start - 1]),
                  let words = Optional(normalizedWords(tokens[start - 1])), !words.isEmpty,
                  words.allSatisfy(leadingModifiers.contains) {
                start -= 1
            }
            // "Qual nome e qual senha …": a question word that opens this ask of the list goes with it.
            if start >= 2, normalizedWords(tokens[start - 1]).allSatisfy(interrogatives.contains),
               !normalizedWords(tokens[start - 1]).isEmpty,
               endsWithComma(tokens[start - 2]) || isJoiner(tokens[start - 2]) {
                start -= 1
            }
            var end = index + 1
            while end < tokens.count, !endsWithComma(tokens[end - 1]) {
                let words = normalizedWords(tokens[end])
                if !words.isEmpty, words.allSatisfy(trailingModifiers.contains) || namesWithheld(tokens[end]) {
                    end += 1
                } else if words == ["de"] || words == ["do"], end + 1 < tokens.count,
                          normalizedWords(tokens[end + 1]).allSatisfy(trailingModifiers.contains)
                            || namesWithheld(tokens[end + 1]) {
                    end += 2
                } else {
                    break
                }
            }
            let askEndedWithComma = endsWithComma(tokens[end - 1])
            for position in start..<end { removed[position] = true }
            // The joiner of the list goes with the ask: the one before it, else the one after it.
            let previous = (0..<start).last { !removed[$0] }
            if let previous, isJoiner(tokens[previous]) {
                removed[previous] = true
            } else if let previous, endsWithComma(tokens[previous]) {
                tokens[previous].removeLast()
            } else if !askEndedWithComma, end < tokens.count, isJoiner(tokens[end]) {
                removed[end] = true
            }
            index = end
        }

        var kept = zip(tokens, removed).filter { !$0.1 }.map(\.0)
        // What is left must still ask something.
        let left = kept.flatMap(normalizedWords)
        guard left.contains(where: { !emptyWords.contains($0) }) else { return nil }
        // The sentence keeps its closing mark when the last token went, and no comma right before it.
        if var last = kept.popLast() {
            while let mark = last.last, ",;:".contains(mark) { last.removeLast() }
            if !closing.isEmpty, !last.hasSuffix(closing) {
                while let mark = last.last, "?.!".contains(mark) { last.removeLast() }
                last += closing
            }
            kept.append(last)
        }
        return kept.joined(separator: " ")
    }
}
