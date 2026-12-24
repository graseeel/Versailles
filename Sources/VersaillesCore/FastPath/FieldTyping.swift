import Foundation

/// "Digita X no campo de busca", "write X in the Name field": words to type and the field they go to, as the person said
/// them. Which field of the screen that is, and whether there is one, is for whoever sees the screen.
///
/// Only one reading is given. Another order in the middle, a second field, or words that say what to write instead of
/// being it ("um poema", "meu e-mail") give nil, and the request goes on as before.
public struct FieldTypingRequest: Hashable, Sendable {
    public enum Field: Hashable, Sendable {
        /// The search field, by any of its names.
        case search
        /// "No campo Nome": the name, normalized (`TextNormalizer`).
        case named(String)
        /// "No Assunto", without the word "campo": a field only if the screen has one with this very name. Otherwise it is
        /// the end of what is typed ("reunião no sábado").
        case perhapsNamed(String)
    }

    /// What is asked right after the typing.
    public enum Ending: Hashable, Sendable {
        case search, enter, send
    }

    /// As it was said, with its capitals and accents.
    public var text: String
    public var field: Field
    public var ending: Ending?
    /// The words of `ending`, as said ("dá enter").
    public var endingText: String?
    /// The text was between quotes: nothing in it is an order or a place.
    public var isQuoted: Bool

    /// The request says it is about a field, whatever the screen has.
    public var isCertain: Bool {
        if case .perhapsNamed = field { return false }
        return true
    }
}

extension FieldTypingRequest {
    /// `request` starts at the verb: no wake word and no lead-in ("por favor").
    static func read(_ request: String) -> FieldTypingRequest? {
        let said = SaidWords(request)
        guard let verb = said.words.first, typingVerbs.contains(verb) || puttingVerbs.contains(verb),
              said.tokenOfWord.count > 1, said.tokenOfWord[1] > said.tokenOfWord[0] else { return nil }
        let quote = said.quote(after: said.tokenOfWord[0])
        var end = said.endBeforeCourtesy
        let ending = said.ending(before: end, notBefore: quote?.close)
        if let ending { end = ending.start }

        guard let found = quote.map({ said.quoted($0, end: end) }) ?? said.unquoted(verb: verb, end: end) else { return nil }
        return FieldTypingRequest(text: found.text, field: found.field, ending: ending?.kind, endingText: ending?.text, isQuoted: quote != nil)
    }

    /// The words of a long dictation, when they are what to type and nothing else: "digita" and "type" ask for the very
    /// words, "escreve" may ask for something to be written.
    static func dictation(_ request: String) -> String? {
        let said = SaidWords(request)
        guard let verb = said.words.first, ["digita", "digite", "type"].contains(verb), said.tokenOfWord.count > 1,
              said.tokenOfWord[1] > said.tokenOfWord[0], said.quote(after: said.tokenOfWord[0]) == nil,
              said.ending(before: said.words.count, notBefore: nil) == nil,
              said.isLiteral(1..<said.words.count, verb: verb),
              let text = said.text(tokens: (said.tokenOfWord[0] + 1)..<said.tokens.count, trimming: CharacterSet(charactersIn: " :")) else { return nil }
        // "Digita que eu…", "digita embaixo: …", "…, mas não manda": not only the words.
        return said.tokens[said.tokenOfWord[0]].hasSuffix(":") || DictatedWords.read(text, isWriting: false) == .words(text, at: nil) ? text : nil
    }

    /// The name of a field, in the form `Field` carries it.
    public static func normalizedName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).map { TextNormalizer.normalize(String($0)) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Where a place starts in `text` ("no Nome" in "João no Nome e Silva"): what follows each preposition, normalized.
    public static func placesNamed(in text: String) -> [String] {
        let words = normalizedName(text).split(separator: " ").map(String.init)
        return words.indices.dropLast().filter { barePlaces.contains(words[$0]) }.map { index in
            words[(index + 1)...].drop(while: articles.contains).joined(separator: " ")
        }
    }

    static let typingVerbs: Set<String> = ["digita", "digite", "escreve", "escreva", "type", "write"]
    static let puttingVerbs: Set<String> = ["coloca", "coloque", "poe", "ponha", "bota", "bote", "put"]

    fileprivate static let barePlaces: Set<String> = ["no", "na", "in", "into"]
    fileprivate static let prepositions: Set<String> = barePlaces.union([
        "em", "on", "nos", "nas", "nesse", "nessa", "neste", "nesta", "naquele", "naquela",
    ])
    fileprivate static let articles: Set<String> = ["the", "this", "that", "o", "a"]
    fileprivate static let searchNames: Set<String> = ["busca", "buscar", "pesquisa", "pesquisar", "procura", "procurar", "search"]
    fileprivate static let joiners: Set<String> = ["e", "and", "depois", "then", "entao"]
    fileprivate static let orders = CalledByName.imperatives.union(LiveSpeechSegmenter.actionVerbs).union(["da"])
    /// What a person has, not what is typed: "meu e-mail", "o nome", "the password".
    static let thingsToLookUp: Set<String> = [
        "nome", "sobrenome", "email", "e", "endereco", "telefone", "celular", "cep", "cpf", "cnpj", "rg", "senha", "data", "idade",
        "aniversario", "numero", "cartao", "codigo", "link", "url", "usuario", "login", "texto", "conteudo", "resultado", "mesmo",
        "mesma", "valor", "titulo", "name", "surname", "mail", "address", "phone", "password", "date", "age", "birthday", "number",
        "card", "code", "user", "username", "zip", "text", "content", "result", "same", "value", "title", "que",
    ]
    fileprivate static let owners: Set<String> = ["o", "a", "os", "as", "meu", "minha", "nosso", "nossa", "seu", "sua", "the", "my", "our", "your"]
    fileprivate static let pointers: Set<String> = [
        "isso", "isto", "aquilo", "esse", "essa", "este", "esta", "aquele", "aquela", "this", "that", "these", "those", "it", "what",
    ]
    fileprivate static let questions: Set<String> = ["e", "sao", "era", "foi", "significa", "fazer", "is", "are", "was", "does", "to"]
    fileprivate static let notText: Set<String> = ["cursor", "foco", "mouse", "ponteiro", "focus", "pointer", "caret"]
}

/// The words of a request, each with the token it was written in.
private struct SaidWords {
    typealias Request = FieldTypingRequest
    typealias Reading = (text: String, field: Request.Field)

    let tokens: [String]
    let words: [String]
    /// For each word, the index of its token ("e-mail" is two words of one token).
    let tokenOfWord: [Int]

    init(_ text: String) {
        tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var words: [String] = []
        var tokenOfWord: [Int] = []
        // Token by token: read together, "vinte e cinco" would become one word.
        for (index, token) in tokens.enumerated() {
            for word in TextNormalizer.words(TextNormalizer.normalize(token)) {
                words.append(word)
                tokenOfWord.append(index)
            }
        }
        self.words = words
        self.tokenOfWord = tokenOfWord
    }

    /// The first word at or after a token.
    private func word(atToken token: Int) -> Int { tokenOfWord.firstIndex { $0 >= token } ?? words.count }

    /// Whether a word starts a token, so that the text can be cut before it.
    private func startsToken(_ word: Int) -> Bool { word == words.count || word == 0 || tokenOfWord[word] != tokenOfWord[word - 1] }

    /// Whether a comma, a stop or the like comes right before the word.
    private func followsBreak(_ word: Int) -> Bool {
        word > 0 && startsToken(word) && tokens[tokenOfWord[word - 1]].last.map(",;.!?:".contains) == true
    }

    func text(tokens range: Range<Int>, trimming set: CharacterSet) -> String? {
        guard !range.isEmpty else { return nil }
        let text = tokens[range].joined(separator: " ").trimmingCharacters(in: set)
        return text.contains { $0.isLetter || $0.isNumber } ? text : nil
    }

    // MARK: The end of the request

    var endBeforeCourtesy: Int {
        for phrase in [["por", "favor"], ["please"], ["pra", "mim"], ["para", "mim"], ["for", "me"]]
        where words.count > phrase.count + 1 && Array(words.suffix(phrase.count)) == phrase {
            return words.count - phrase.count
        }
        return words.count
    }

    /// "… e pesquisa", "… and press enter", "…, envia".
    func ending(before end: Int, notBefore token: Int?) -> (start: Int, kind: Request.Ending, text: String)? {
        for (phrase, kind) in Self.endings where end > phrase.count + 1 && Array(words[(end - phrase.count)..<end]) == phrase {
            let verb = end - phrase.count
            var start = verb
            while start > 1, Request.joiners.contains(words[start - 1]) { start -= 1 }
            guard startsToken(verb), startsToken(start), start < verb || followsBreak(verb), token.map({ tokenOfWord[start] > $0 }) ?? true,
                  let text = text(tokens: tokenOfWord[verb]..<(tokenOfWord[end - 1] + 1), trimming: CharacterSet(charactersIn: " ,;.!?")) else { continue }
            return (start, kind, text)
        }
        return nil
    }

    private static let endings: [([String], Request.Ending)] = {
        var endings: [([String], Request.Ending)] = ["pesquisa", "pesquise", "busca", "busque", "procura", "procure", "search"].map { ([$0], .search) }
        for verb in ["da", "aperta", "aperte", "pressiona", "pressione", "tecla", "press", "hit"] {
            for article in [[], ["o"], ["um"]] {
                for key in ["enter", "return"] { endings.append(([verb] + article + [key], .enter)) }
            }
        }
        return endings + [["envia"], ["envie"], ["manda"], ["mande"], ["send"], ["send", "it"]].map { ($0, .send) }
    }()

    // MARK: The field

    /// The field said by all the words of `range`, which starts at a preposition. Nil when they say none.
    private func place(_ range: Range<Int>) -> Request.Field? {
        guard let first = range.first, startsToken(first), startsToken(range.upperBound), Request.prepositions.contains(words[first]) else { return nil }
        let said = Array(words[range].dropFirst().drop(while: Request.articles.contains))
        guard let head = said.first, let tail = said.last else { return nil }
        func field(_ name: ArraySlice<String>, onlySearch: Bool = false) -> Request.Field? {
            if name.count == 1, let word = name.first, Request.searchNames.contains(word) { return .search }
            return onlySearch || !isName(name) ? nil : .named(name.joined(separator: " "))
        }
        if ["campo", "field"].contains(head) {
            return field(said.dropFirst().drop { ["de", "do", "da", "chamado", "called", "named", "labeled", "of", "for"].contains($0) })
        }
        if ["caixa", "barra"].contains(head) {
            return field(said.dropFirst().drop { ["de", "da"].contains($0) }, onlySearch: true)
        }
        if ["field", "box"].contains(tail) { return field(said.dropLast()[...]) }
        if tail == "bar" { return field(said.dropLast()[...], onlySearch: true) }
        return ["busca", "pesquisa", "search"].contains(head) && said.count == 1 ? .search : nil
    }

    private func perhapsPlace(_ range: Range<Int>) -> Request.Field? {
        guard let first = range.first, startsToken(first), Request.barePlaces.contains(words[first]) else { return nil }
        let name = words[range].dropFirst().drop(while: Request.articles.contains)
        return name.count <= 4 && isName(name) ? .perhapsNamed(name.joined(separator: " ")) : nil
    }

    private func isName(_ name: ArraySlice<String>) -> Bool {
        guard (1...6).contains(name.count), !name.contains(where: { Request.prepositions.contains($0) || ["campo", "field"].contains($0) }) else { return false }
        return !zip(name, name.dropFirst()).contains { Request.joiners.contains($0) && Request.orders.contains($1) }
    }

    // MARK: The text

    /// The tokens of the first text between quotes after the verb.
    func quote(after verb: Int) -> (open: Int, close: Int)? {
        let pairs: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’", "«": "»"]
        guard let open = tokens.indices.first(where: { $0 > verb && tokens[$0].first.map { pairs[$0] != nil } == true }),
              let closing = tokens[open].first.flatMap({ pairs[$0] }) else { return nil }
        let close = tokens.indices.last { index in
            let bare = tokens[index].reversed().drop { ",;.!?:".contains($0) }
            return index >= open && bare.first == closing && (index > open || bare.count > 1)
        }
        return close.map { (open, $0) }
    }

    func quoted(_ quote: (open: Int, close: Int), end: Int) -> Reading? {
        let after = word(atToken: quote.close + 1)
        guard let whole = text(tokens: quote.open..<(quote.close + 1), trimming: CharacterSet(charactersIn: " ,;.!?:")),
              after <= end else { return nil }
        let inside = String(whole.dropFirst().dropLast())
        guard inside.contains(where: { !$0.isWhitespace }) else { return nil }
        let before = 1..<word(atToken: quote.open)
        // The field comes after the text, or before it; nothing else is said.
        guard before.isEmpty != (after == end),
              let field = before.isEmpty ? place(after..<end) ?? perhapsPlace(after..<end) : place(before) else { return nil }
        return (inside, field)
    }

    func unquoted(verb: String, end: Int) -> Reading? {
        guard let found = fieldFirst(end: end) ?? fieldLast(end: end), isLiteral(found.words, verb: verb),
              let text = text(tokens: tokenOfWord[found.words.lowerBound]..<(found.words.upperBound < words.count
                                  ? tokenOfWord[found.words.upperBound] : tokens.count),
                              trimming: found.trimming) else { return nil }
        return (text, found.field)
    }

    private typealias Cut = (words: Range<Int>, field: Request.Field, trimming: CharacterSet)

    /// "No campo de busca receita de bolo": the search field has a name that ends by itself. Any other needs a colon.
    private func fieldFirst(end: Int) -> Cut? {
        guard end > 3 else { return nil }
        let trimming = CharacterSet(charactersIn: " ,;:.")
        for cut in (3..<min(end, 9)).reversed() where startsToken(cut) {
            let hasColon = tokens[tokenOfWord[cut - 1]].hasSuffix(":")
            guard let field = place(1..<cut), hasColon || field == .search && cut > 3 else { continue }
            // "No campo de busca do site": more of the field, not the text.
            if !hasColon, ["de", "do", "da", "dos", "das", "por", "of", "for"].contains(words[cut]) { return nil }
            return (cut..<end, field, trimming)
        }
        return nil
    }

    private func fieldLast(end: Int) -> Cut? {
        let starts = words.indices.filter { $0 > 1 && $0 < end }.reversed()
        let trimming = CharacterSet(charactersIn: " ,;:")
        for start in starts { if let field = place(start..<end) { return (1..<start, field, trimming) } }
        for start in starts { if let field = perhapsPlace(start..<end) { return (1..<start, field, trimming) } }
        return nil
    }

    /// Whether the words are the text itself: no second field or order among them, and nothing to compose or to look up.
    func isLiteral(_ range: Range<Int>, verb: String) -> Bool {
        guard let first = range.first, startsToken(first), startsToken(range.upperBound) else { return false }
        let said = Array(words[range])
        for index in range {
            if ["campo", "field"].contains(words[index]), index > range.lowerBound,
               Request.prepositions.union(Request.articles).contains(words[index - 1]) { return false }
            let opens = index > range.lowerBound && (Request.joiners.contains(words[index - 1]) || followsBreak(index))
            if opens, Request.orders.contains(words[index]) { return false }
        }
        // "O que é fotossíntese" is a question to type; "o que eu copiei" says where the text is.
        let asks = [["o", "que"], ["what"]].contains { opening in
            said.starts(with: opening) && said.count > opening.count + 1 && Request.questions.contains(said[opening.count])
        }
        if !asks, Request.pointers.contains(said[0]) { return false }
        if !asks, said.count > 1, Request.owners.contains(said[0]), Request.thingsToLookUp.contains(said[1]) { return false }
        if Request.puttingVerbs.contains(verb), said.prefix(2).contains(where: Request.notText.contains) { return false }
        // "Lá no campo", "aqui": not part of the text, or maybe.
        if ["la", "ali", "aqui", "ai", "there", "here"].contains(said[said.count - 1]) { return false }
        if ["escreve", "escreva", "write"].contains(verb),
           ["para", "pra", "pro", "to", "sobre", "about", "que", "algo", "something"].contains(said[0]) { return false }
        if said.contains(where: ["pedindo", "dizendo", "asking", "saying"].contains) { return false }
        let text = tokens[tokenOfWord[first]..<(range.upperBound < words.count ? tokenOfWord[range.upperBound] : tokens.count)].joined(separator: " ")
        return NewItemRequest.requestedKind(in: text) == nil && !WrittenComposition.isComposition(text)
    }
}

extension FastPathEngine {
    /// Text to type into a field the person names; nil for any other request, and when it can be read in two ways.
    /// `… no X` where X is an installed app or a site the browser knows is that place, not a field.
    public func fieldTyping(in transcript: Transcript) -> FieldTypingRequest? {
        guard transcript.mentionedApplications.isEmpty, let request = body(of: transcript).original.flatMap(FieldTypingRequest.read) else { return nil }
        if case let .perhapsNamed(name) = request.field, isApplicationOrSite(name) { return nil }
        return request
    }

    /// The words that "escreve pra ela que eu chego tarde" tells of: "Eu chego tarde". For when there is no text model, which writes them better.
    public func wordsTold(in transcript: Transcript) -> String? {
        guard transcript.mentionedApplications.isEmpty, let said = body(of: transcript).original?.split(separator: " ", maxSplits: 1), said.count == 2,
              FieldTypingRequest.typingVerbs.contains(TextNormalizer.normalize(String(said[0]))) else { return nil }
        return DictatedWords.clause(of: String(said[1]))
    }

    /// More words to type than the grammar takes as dictation, with no field said; nil for anything else.
    public func longDictation(in transcript: Transcript) -> String? {
        guard transcript.mentionedApplications.isEmpty, let said = body(of: transcript).original else { return nil }
        guard fieldTyping(in: transcript)?.isCertain != true, let text = FieldTypingRequest.dictation(said) else { return nil }
        return TextNormalizer.words(TextNormalizer.normalize(text)).count > CommandGrammar.longestDictation ? text : nil
    }
}
