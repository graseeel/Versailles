import Foundation

/// A request to keep some words: "anota aí: comprar pão", "toma nota que a reunião mudou", "take a note: buy bread",
/// "write this down: call the bank".
///
/// Read from the verb, what may stand between it and the words to keep, and the words. With nothing to keep ("anota isso")
/// it is none.
enum NoteRequest {
    enum Reading: Equatable {
        /// The words go to a note of their own.
        case newNote
        /// The request says where they go: "anota na lista de compras: leite".
        case somewhere
        /// Said to somebody there: "anota o placar do jogo?", "anota no caderno", "anota aí, filho".
        case forSomebody
    }

    static func reading(_ text: String) -> Reading? {
        let said = Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: .default).words
        let asked = Array(said.drop(while: leadIns.contains))
        guard let first = asked.first else { return nil }
        let isPolite = politeOpenings.contains(first)
        var words = TextNormalizer.words(FastPathEngine.stripRequestLeadIns(asked.joined(separator: " ")))
        if words.first == "me" { words.removeFirst() }
        // "Anotar tudo é importante" says it; "quero anotar…" asks. "Note that he left" is said in any meeting.
        let wished = words.drop { wishes.contains($0) || ["eu", "de"].contains($0) }
        if let verb = wished.first, infinitives.contains(verb), openings.contains(where: { wished.starts(with: $0) }) {
            guard asked.prefix(while: { $0 != verb }).contains(where: wishes.contains) else { return .forSomebody }
            words = Array(wished)
        }
        if words.starts(with: ["note", "that"]), words.dropFirst(2).first != "down" { return .forSomebody }
        // Not the one of "3:30".
        let colon = text.range(of: #":(?!\d)"#, options: .regularExpression)
        let introduces = colon != nil
        guard let opening = openings.first(where: { NewItemRequest.words(words, at: 0, are: $0) })
            // "Take that down before it falls" is about a picture.
            ?? (introduces ? takingDown.first { NewItemRequest.words(words, at: 0, are: $0) } : nil) else { return nil }
        // "Nota aí que ele não respondeu" is to notice it.
        if opening == ["nota", "ai"], words.dropFirst(2).first == "que" { return nil }
        let between = words.dropFirst(opening.count).prefix(while: fillers.contains)
        let kept = Array(words.dropFirst(opening.count + between.count))
        guard let next = kept.first else { return nil }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"), !isPolite, !introduces { return .forSomebody }
        if kept.allSatisfy({ OpenMicrophoneFilter.vocatives.contains($0) || others.contains($0) }) { return .forSomebody }
        let after = colon.map { TextNormalizer.words(TextNormalizer.normalize(String(text[$0.upperBound...]))).count } ?? 0
        if isForAnother(Array(words.dropFirst(opening.count).dropLast(after)), in: text) { return .forSomebody }
        if !introduces {
            if isWhatSomebodySays(kept) { return .forSomebody }
            // "Preciso anotar seu telefone": whoever has it is there. Not "anota seu João ligou".
            let whose = kept.drop { ["o", "a", "os", "as"].contains($0) }
            if !between.contains(where: introducing.contains), let owner = whose.first, yours.contains(owner),
               !whose.dropFirst().prefix(1).contains(where: { isWrittenAsAName($0, in: text) }) { return .forSomebody }
            // "Anota aí, filho, o telefone".
            let parts = text.split(separator: ",").map { TextNormalizer.words(TextNormalizer.normalize(String($0))) }
            if OpenMicrophoneFilter.vocatives.contains(next), parts.dropFirst().dropLast().contains([next]) { return .forSomebody }
        }
        // What comes after a colon or "que" is to be kept, whatever it names: "anota: pendurar o quadro na parede".
        if between.contains(where: introducing.contains) { return .newNote }
        let head = Array(kept.dropLast(after))
        if let place = place(in: head) { return place }
        return head.first.map(prepositions.contains) == true ? .somewhere : .newNote
    }

    /// "Anota pra ela o telefone", "anota pro seu pai o endereço", "anota pra Ana que…": the one it is for stands before what is kept.
    private static func isForAnother(_ rest: [String], in text: String) -> Bool {
        guard let to = rest.firstIndex(where: { !fillers.contains($0) || introducing.contains($0) || isTo($0) }), isTo(rest[to]) else { return false }
        let person = rest[(to + 1)...].drop(while: possessives.contains)
        guard let first = person.first else { return false }
        if others.contains(first) || OpenMicrophoneFilter.family.contains(first) || OpenMicrophoneFilter.vocatives.contains(first) { return true }
        // A name is written as one, and so is a holiday.
        return rest[to] != "for" && !dates.contains(first) && !SearchSites.days.contains(first) && isWrittenAsAName(first, in: text)
    }

    private static func isWrittenAsAName(_ word: String, in text: String) -> Bool {
        LiveSpeechTokens(text).tokens.contains { $0.word == word && text[$0.range].first?.isUppercase == true }
    }

    private static func isTo(_ word: String) -> Bool { ["pra", "pro", "para", "for"].contains(word) }

    /// Where the words to keep start in `words` (normalized, without the call), or the place they go when that comes first:
    /// after the verb and what may stand between them.
    static func start(in words: [String]) -> Int? {
        var rest = words[...].drop(while: leadIns.contains)
        // It takes words only from the front.
        rest = rest.suffix(TextNormalizer.words(FastPathEngine.stripRequestLeadIns(rest.joined(separator: " "))).count)
        if rest.first == "me" { rest = rest.dropFirst() }
        rest = rest.drop { wishes.contains($0) || ["eu", "de"].contains($0) }
        guard let opening = openings.first(where: { rest.starts(with: $0) }) else { return nil }
        rest = rest.dropFirst(opening.count)
        return rest.drop(while: fillers.contains).startIndex
    }

    /// "Que", "dizendo": they open what is to be kept, and are not of it.
    static func opensWhatIsKept(_ word: String) -> Bool { introducing.contains(word) }

    /// "E", "então", "por favor", before a verb.
    static func isLeadIn(_ word: String) -> Bool { leadIns.contains(word) || politeOpenings.contains(word) || ["favor", "me", "you"].contains(word) }

    /// "Tudo que ele falar", "o que ela disser", "what he says": an order to whoever is listening to that person.
    private static func isWhatSomebodySays(_ kept: [String]) -> Bool {
        let rest = kept.drop { ["tudo", "do", "de", "o", "que", "of", "everything", "all", "what", "whatever", "that"].contains($0) }
        guard kept.count > rest.count, kept.first != "o" || kept.dropFirst().first == "que", !rest.isEmpty,
              !["eu", "i", "falta"].contains(rest.first ?? "") else { return false }
        return rest.prefix(4).contains(where: saying.contains)
    }

    /// Where the words go, when a thing that holds text is named after a preposition.
    private static func place(in words: [String]) -> Reading? {
        for index in words.indices where prepositions.contains(words[index]) {
            guard let thing = words[(index + 1)...].first(where: { !determiners.contains($0) }) else { continue }
            if paper.contains(thing) { return .forSomebody }
            if OpenMicrophoneFilter.screenThings.contains(thing) { return .somewhere }
        }
        return nil
    }

    /// "escreve no quadro", "write it on the whiteboard": nothing of this Mac.
    static func isOnPaper(_ words: [String]) -> Bool { place(in: words) == .forSomebody }

    // MARK: Words

    private static let leadIns: Set<String> = [
        "entao", "agora", "ai", "ok", "okay", "e", "bom", "depois", "tambem", "and", "so", "then", "now", "also",
    ]
    private static let politeOpenings: Set<String> = [
        "por", "pode", "poderia", "podia", "consegue", "voce", "vc", "please", "can", "could", "would", "will",
    ]
    /// The longest first: "anota" also opens what the others leave.
    private static let openings: [[String]] = [
        ["faz", "uma", "anotacao"], ["faca", "uma", "anotacao"], ["fazer", "uma", "anotacao"],
        ["toma", "nota"], ["tome", "nota"], ["tomar", "nota"],
        ["anota"], ["anote"], ["anotar"], ["anotai"], ["nota", "ai"],
        ["take", "a", "note"], ["make", "a", "note"], ["take", "note"],
        ["write", "this", "down"], ["write", "that", "down"], ["write", "it", "down"], ["write", "down"],
        ["jot", "this", "down"], ["jot", "that", "down"], ["jot", "it", "down"], ["jot", "down"],
        ["note", "this", "down"], ["note", "that", "down"], ["note", "down"], ["note", "to", "self"],
    ]
    private static let takingDown: [[String]] = [["take", "this", "down"], ["take", "that", "down"]]
    /// What may stand between the verb and the words to keep.
    private static let fillers: Set<String> = [
        "ai", "aqui", "isso", "isto", "disso", "que", "dizendo", "pra", "para", "mim", "por", "favor", "rapidinho",
        "this", "that", "it", "of", "to", "for", "me", "please", "saying", "here", "quick",
    ]
    private static let introducing: Set<String> = ["que", "that", "dizendo", "saying"]
    private static let infinitives: Set<String> = ["anotar", "tomar", "fazer"]
    private static let wishes: Set<String> = [
        "pode", "poderia", "podia", "consegue", "quero", "queria", "gostaria", "preciso", "precisava", "precisamos", "queremos",
    ]
    private static let possessives: Set<String> = [
        "o", "a", "os", "as", "seu", "sua", "seus", "suas", "teu", "tua", "meu", "minha", "meus", "minhas", "the", "your", "my",
    ]
    private static let yours: Set<String> = ["seu", "sua", "seus", "suas", "teu", "tua", "teus", "tuas", "your"]
    private static let dates: Set<String> = [
        "reveillon", "black", "semana", "ano", "finados", "thanksgiving", "halloween",
        "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "natal", "pascoa", "carnaval", "christmas", "easter",
        "janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro",
    ]
    private static let saying: Set<String> = [
        "falar", "falarem", "disser", "disserem", "fala", "falou", "falaram", "diz", "disse", "disseram", "explicar", "explicou",
        "pediu", "pediram", "contou", "says", "say", "said", "tells", "explains", "explained", "asks", "asked",
    ]
    private static let others: Set<String> = ["ele", "ela", "eles", "elas", "him", "her", "them", "us", "gente"]
    private static let prepositions: Set<String> = [
        "no", "na", "nos", "nas", "num", "numa", "nesse", "nessa", "neste", "nesta", "naquele", "naquela", "in", "on", "into",
    ]
    private static let determiners: Set<String> = [
        "o", "a", "meu", "minha", "seu", "sua", "um", "uma", "the", "my", "your", "this", "that", "a", "an",
    ]
    private static let paper: Set<String> = [
        "papel", "papelzinho", "caderno", "caderninho", "quadro", "lousa", "parede", "mao", "paper", "notebook", "notepad",
        "whiteboard", "blackboard", "wall", "hand",
    ]
}

extension WritingRequest {
    /// Whether what is to be kept is the answer to a question, and not the words of it: "anota quanto custa a obra e quem escreveu", "jot down when it
    /// starts", "põe na nota quem escreveu". After a colon or a "que" the words themselves are: "anota: quando chover, fechar a janela".
    public static func keepsAnAnswer(_ request: String) -> Bool {
        guard !request.contains(where: ":?".contains) else { return false }
        return asksForAnAnswer(CalledByName.words(FastPathEngine().withoutTheCall(request)))
    }

    /// Whether `request` says the words to write, or tells them: "escreve oi", "escreve pra ela que eu chego tarde", "type the total". "Escreve um
    /// poema" has them made.
    public static func saysWhatToWrite(_ request: String) -> Bool {
        let words = Array(CalledByName.words(FastPathEngine().withoutTheCall(request)).drop(while: NoteRequest.isLeadIn))
        guard words.count > 1, FieldTypingRequest.typingVerbs.contains(words[0]), NoteRequest.start(in: words) == nil else { return false }
        return !isNoDictation(words) { _ in false } && !WrittenComposition.isComposition(words.dropFirst().joined(separator: " "))
    }

    /// The same of its words, with no name before them.
    static func asksForAnAnswer(_ words: [String]) -> Bool {
        var rest = words.drop(while: NoteRequest.isLeadIn), afterPut: Int?
        if let start = NoteRequest.start(in: words) {
            // It takes the "que" of "que horas" for the one that ties.
            rest = words[(start > 0 && words[start - 1] == "que" ? start - 1 : start)...]
        } else if let verb = rest.first, puttingAnAnswer.contains(verb) {
            // "Coloca o que eu copiei na nota" is pasted.
            guard Set(words).isDisjoint(with: ["copiei", "copied", "copiado"]) else { return false }
            rest = rest.dropFirst()
            afterPut = rest.startIndex
        } else { return false }
        // Where it goes: "na nota", "in my notes", "embaixo do título".
        rest = rest.drop { !questions.contains($0) && !["que", "o", "a"].contains($0) && (placing.contains($0) || OpenMicrophoneFilter.screenThings.contains($0) || atAnEnd([$0]) == 0) }
        guard let first = rest.first, let next = rest.dropFirst().first else { return false }
        if ["o", "a"].contains(first), next == "que" { return true }
        if first == "que" { return ["horas", "hora", "dia", "dias", "data", "tamanho", "cor", "ano"].contains(next) }
        // "Salva como PDF" and "save when done" say how and when to do it, and so do "quando der" and "when you can".
        if let afterPut, first == "como" || rest.startIndex == afterPut && ["quando", "when"].contains(first) { return false }
        return questions.contains(first) && !(["quando", "when"].contains(first) && ["der", "puder", "quiser", "eu", "you", "possible"].contains(next))
    }

    private static let puttingAnAnswer = ActionVerbs.forms(["colocar", "botar", "registrar", "salvar", "guardar", "adicionar", "acrescentar"]).union([
        "poe", "ponha", "inclui", "inclua", "put", "add", "save", "record", "note",
    ])
    private static let questions: Set<String> = [
        "quanto", "quanta", "quantos", "quantas", "quem", "quando", "onde", "qual", "quais", "como", "how", "who", "whose", "when", "where", "which", "what",
    ]
    private static let placing: Set<String> = [
        "ai", "aqui", "la", "ali", "em", "no", "na", "nos", "nas", "num", "numa", "nessa", "nesta", "nesse", "neste", "minha", "meu", "minhas", "meus", "uma", "um", "nova", "novo",
        "in", "on", "to", "my", "the", "an", "new", "this", "down", "here", "there", "of", "at",
    ]
}
