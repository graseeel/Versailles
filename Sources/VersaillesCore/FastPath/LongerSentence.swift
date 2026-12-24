import Foundation

/// A remark and what is asked after it, said in one breath: "it's getting late, so move the alarm to seven".
///
/// Each clause is read by itself, and the one that asks says whom the sentence is for, not who is named on the way there: "minha mãe
/// mandou o endereço, abre ele no mapa" asks the assistant, and "filho, fecha a porta que a janta está pronta" somebody there. Closed
/// classes of words, never sentences.
public enum LongerSentence {
    struct Clause: Hashable {
        /// As it was said, with the mark that ends it.
        var text: String
        /// In lowercase and without accents, past what only leads into it: "então", "mas", "por favor".
        var words: [String]
        /// It comes after a bare "e": "a loja abre às nove e fecha às seis" orders nothing.
        var isJoined = false
        /// The sentence it is in ends with a question mark.
        var isOfAQuestion = false
        /// That mark is on this clause.
        var hasTheMark = false
    }

    /// Whether `text` has an order or a question in one of its clauses, and none of those is for somebody in the room.
    public static func asks(_ text: String, after subject: OpenMicrophoneFilter.Subject) -> Bool {
        var clauses = clauses(of: text)
        // After a message, all that comes after "avisa ela que …" is what to write.
        if subject.isAMessage, let told = clauses.firstIndex(where: { OpenMicrophoneFilter.passesOn($0.text) }) { clauses.removeSubrange((told + 1)...) }
        // "Desliga isso e vem jantar": somebody there is sent, whatever else is asked.
        guard !callsSomebody(clauses), !callsByName(clauses), !clauses.contains(where: { OpenMicrophoneFilter.ofTheBody.contains($0.words[0]) }) else { return false }
        var found = false, askedBefore = false
        for clause in clauses {
            // "Tell her there's no hurry" is what to write, after a message.
            let isTold = subject.isAMessage && OpenMicrophoneFilter.passesOn(clause.text), orders = isTold || orders(clause.words)
            let isAsking = (orders || asksSomething(clause)) && (!clause.isJoined || askedBefore)
            askedBefore = isAsking
            guard isAsking else { continue }
            // "Procura direito, a chave caiu aí" says how somebody there is to do it. "Aumenta mais um pouco" is about what the rest names.
            let namesNothing = orders && !isTold && namesNothing(clause.words)
            if namesNothing, degrees.isDisjoint(with: clause.words) { continue }
            let judged = namesNothing ? text : clause.text
            if OpenMicrophoneFilter.isForTheRoom(judged, after: subject) || orders && !subject.isAMessage && sendsSomebody(clause.words) { return false }
            found = true
        }
        return found
    }

    /// "Desliga isso e vem jantar", "liga pro encanador e pergunta se ele vem": what comes next is for somebody there to do, or to say on the
    /// phone, and so is all of it. "Manda uma mensagem pro Caio e pergunta se ele vem" is written.
    static func goesOnWithSomebodyThere(_ text: String) -> Bool {
        let clauses = clauses(of: text)
        // "Open the sheet and feed the column with zeros" is done on a page.
        if clauses.contains(where: { $0.isJoined && OpenMicrophoneFilter.ofTheBody.contains($0.words[0]) && !$0.words.contains(where: OpenMicrophoneFilter.isOfAPage) }) { return true }
        guard let call = clauses.first?.words, ["liga", "ligue", "call", "phone"].contains(call[0]) else { return false }
        return zip(call, call.dropFirst()).contains { ["e", "and"].contains($0) && ["pergunta", "pergunte", "ask", "tell"].contains($1) }
            || clauses.dropFirst().contains { $0.isJoined && ["pede", "peca", "avisa", "fala", "ask", "tell"].contains($0.words[0]) }
    }

    /// The words of the order that opens a longer sentence, when more is said after it.
    static func orderBeforeARemark(_ text: String) -> [String]? {
        let clauses = clauses(of: text)
        guard clauses.count > 1, let first = clauses.first?.words, first.count > 1, text.split(whereSeparator: \.isWhitespace).count > 10,
              isAVerb(first[0]) || OpenMicrophoneFilter.bodily.contains(first[0]) else { return nil }
        return first
    }

    /// Whether a longer sentence orders something with a remark beside it, and what it orders is nothing that is only on a screen, nor has a
    /// name: "troca de lugar comigo, eu não tô vendo nada". Also when somebody is called in it. `isKnown`: the local grammar knows the order.
    static func leavesDoubt(_ text: String, isKnown: Bool) -> Bool {
        let clauses = clauses(of: text)
        guard clauses.count > 1, text.split(whereSeparator: \.isWhitespace).count > 10 else { return false }
        if callsSomebody(clauses) { return true }
        let ordering = clauses.filter { orders($0.words) }
        return !isKnown && !ordering.isEmpty && !clauses.contains(where: asksSomething) && !ordering.contains { clause in
            changing.contains(clause.words[0]) || clause.words.contains { OpenMicrophoneFilter.isOfAPage($0) || CalledByName.macNouns.contains($0) }
                || clause.text.split(whereSeparator: \.isWhitespace).dropFirst().contains { $0.first?.isUppercase == true && $0.count > 1 }
        }
    }

    /// The same for a few words, whose remark names somebody of the room: "minha mãe mandou o endereço, abre ele no mapa".
    public static func asksPastARemark(_ text: String, after subject: OpenMicrophoneFilter.Subject) -> Bool {
        let clauses = clauses(of: text)
        guard clauses.count > 1, let first = clauses.first, !orders(first.words), !asksSomething(first) else { return false }
        return asks(text, after: subject)
    }

    /// Whether a clause of `text` asks something, with a question mark or without: "ficou caro, quanto custa o outro".
    public static func hasAQuestion(_ text: String) -> Bool { clauses(of: text).contains(where: asksSomething) }

    /// "Martelo, fita métrica, uma caixa de parafusos e duas lixas": things, one after the other, and nobody told or asked. What somebody
    /// says after asking for a list.
    public static func listsThings(_ text: String) -> Bool {
        guard !text.contains("?") else { return false }
        let things = text.split { ",;.\n".contains($0) }.flatMap { piece -> [String] in
            piece.split(whereSeparator: \.isWhitespace).split { ["e", "and"].contains($0.lowercased()) }.map { $0.joined(separator: " ") }
        }
        return things.count > 1 && things.allSatisfy(isAThing)
    }

    /// "Duas pilhas", "a box of nails": a few words with no verb and nobody in them.
    private static func isAThing(_ text: String) -> Bool {
        let words = CalledByName.words(text)
        // "É" loses its accent in `words`, and there it would be "e".
        guard (1...6).contains(words.count), !text.lowercased().split(separator: " ").contains("é"), talk.isDisjoint(with: words) else { return false }
        if words.count == 1 { return !OpenMicrophoneFilter.vocatives.contains(words[0]) && !OpenMicrophoneFilter.ofTheBody.contains(words[0]) && !CalledByName.isPast(words[0]) }
        return !orders(words) && !words.contains(where: CalledByName.isPast) && !["me", "te", "se"].contains(words[0])
    }

    // MARK: - Asking for words

    /// To say something, in every form of the order: what comes of it is words, and an answer is all of it.
    public static let telling: Set<String> = ActionVerbs.forms([
        "contar", "falar", "explicar", "resumir", "listar", "comparar", "descrever", "inventar", "sugerir", "recomendar", "indicar", "narrar", "citar", "soletrar",
    ]).union([
        "diz", "diga", "dizer", "le", "leia", "ler", "traduz", "traduza", "traduzir",
        "tell", "say", "read", "explain", "summarize", "summarise", "translate", "describe", "list", "compare", "suggest", "recommend", "invent", "spell", "sum",
    ])

    /// Whether a clause of `text` is an order that words fulfil: "ficou comprido, resume em duas linhas", "vê quanto tá o dólar", "give me a tip".
    public static func asksForWords(_ text: String) -> Bool { !verbsForWords(in: text).isEmpty }

    /// The verb of each of those orders. "Fala sério", "conta comigo", "tell her I'm late" and "fecha a porta" are none.
    public static func verbsForWords(in text: String) -> [String] { clauses(of: text).compactMap { verbForWords($0.words) } }

    private static func verbForWords(_ clause: [String]) -> String? {
        var words = clause[...]
        if let asking = (politely + wishing).first(where: { words.starts(with: $0) }), words.count > asking.count { words = words.dropFirst(asking.count) }
        if let wish = toKnow.first(where: { words.starts(with: $0) }) { return words.count > wish.count ? wish.last : nil }
        var isToWhoSpeaks = words.first == "me" && words.count > 1
        if isToWhoSpeaks { words = words.dropFirst() }
        guard let verb = words.first, !opensNoOrder.contains(clause[0]) else { return nil }
        var rest = words.dropFirst()
        if let who = whoSpeaks.first(where: { rest.starts(with: $0) }) { (rest, isToWhoSpeaks) = (rest.dropFirst(who.count), true) }
        let next = rest.first ?? "", after = rest.dropFirst().first ?? ""
        // "Vê se chegou", "mostra quanto custa". "Olha que lindo" shows it to somebody.
        if looking.contains(verb) {
            return ["se", "if", "whether", "qual", "quais", "quanto", "quanta", "quantos", "quantas", "quem", "quando", "what", "which", "who", "when"].contains(next)
                || next == "o" && after == "que" || next == "how" && ["much", "many", "long"].contains(after) ? verb : nil
        }
        // "Dá uma dica", "faz um resumo", "think of a name". "Manda uma piada pro Caio" is written to him.
        if giving.contains(verb) {
            let given = rest.drop { ["em", "of", "up", "with"].contains($0) }
            guard given.first.map({ articles.contains($0) || $0.first?.isNumber == true }) == true, given.contains(where: madeOfWords.contains) else { return nil }
            return ["manda", "mande"].contains(verb) && !Set(given).isDisjoint(with: ["pro", "pra", "para"]) ? nil : verb
        }
        guard telling.contains(verb) else { return nil }
        // "Diz pra ela", "explica pro Caio": somebody else is told. "Lista de compras" and "conta de luz" are things.
        if ["pra", "pro", "pras", "pros", "para", "ao", "to", "com", "with"].contains(next) || ["de", "of"].contains(next) && ["lista", "conta", "list"].contains(verb) { return nil }
        // "Conta dez minutos", and in English "resume" is to go on playing.
        if !Set(rest).isDisjoint(with: ["minuto", "minutos", "segundos", "minute", "minutes", "seconds"]), ["conta", "conte"].contains(verb) { return nil }
        if verb == "resume", ["the", "my", "it", "this", "that", "playing", "playback", "from", "where"].contains(next) { return nil }
        // Said to each other all day, these need who is told, or what: "fala sério", "diz aí", "say hi".
        guard CalledByName.attention.contains(verb) || verb == "say" else { return verb }
        let says = rest.contains { !howAndWhere.contains($0) && !articles.contains($0) && !["oi", "ola", "tchau", "hi", "hello", "bye"].contains($0) }
        return says && (isToWhoSpeaks || articles.contains(next) || ["sobre", "about", "it", "that", "se"].contains(next)
            || StandaloneQuestion.opensWithAQuestionWord(Array(rest))) ? verb : nil
    }

    private static let whoSpeaks: [[String]] = [["me"], ["us"], ["pra", "mim"], ["para", "mim"], ["pra", "gente"], ["to", "me"], ["ai", "pra", "mim"], ["for", "me"]]
    private static let wishing: [[String]] = [
        ["eu", "quero", "que", "voce"], ["quero", "que", "voce"], ["queria", "que", "voce"], ["i", "want", "you", "to"], ["i'd", "like", "you", "to"], ["you", "can"],
    ]
    private static let toKnow: [[String]] = [
        ["quero", "saber"], ["queria", "saber"], ["eu", "quero", "saber"], ["eu", "queria", "saber"], ["preciso", "saber"], ["gostaria", "de", "saber"], ["quero", "entender"],
        ["let", "me", "know"], ["i", "want", "to", "know"], ["i'd", "like", "to", "know"], ["i", "need", "to", "know"],
    ]
    private static let looking: Set<String> = [
        "mostra", "mostre", "mostrar", "ve", "veja", "ver", "olha", "olhe", "olhar", "confere", "confira", "conferir", "checa", "cheque", "checar", "verifica", "verifique",
        "verificar", "descobre", "descubra", "descobrir", "show", "see", "check", "look",
    ]
    private static let giving: Set<String> = [
        "da", "de", "dar", "faz", "faca", "fazer", "cria", "crie", "criar", "bola", "bole", "bolar", "pensa", "pense", "pensar", "manda", "mande", "quero", "queria", "preciso",
        "give", "make", "think", "come", "need",
    ]
    private static let articles: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "num", "numa", "mais", "outro", "outra", "outros", "outras", "algum", "alguma", "alguns", "algumas", "esse", "essa",
        "este", "esta", "dois", "duas", "tres", "quatro", "cinco", "dez", "an", "the", "some", "another", "more", "two", "three", "four", "five", "ten",
    ]
    private static let madeOfWords: Set<String> = [
        "ideia", "ideias", "dica", "dicas", "exemplo", "exemplos", "sugestao", "sugestoes", "resumo", "explicacao", "piada", "piadas", "historia", "historias", "nome", "nomes",
        "sinonimo", "sinonimos", "comparacao", "opiniao", "palpite", "conselho", "conselhos", "definicao", "curiosidade", "curiosidades", "charada", "charadas", "receita",
        "idea", "ideas", "tip", "tips", "example", "examples", "suggestion", "suggestions", "summary", "explanation", "joke", "jokes", "story", "stories", "name", "names",
        "synonym", "synonyms", "comparison", "opinion", "guess", "advice", "definition", "riddle", "riddles", "recipe", "recap", "overview",
    ]

    // MARK: - After the name

    /// "Versailles, acabou o café aqui em casa, abre o site do mercado": what comes right after the name asks nothing, but it is no talk
    /// about the name either, and the order after it is for the assistant. `rest`: the words after a name written right and a comma.
    ///
    /// The remark has a subject of its own or is of who speaks. "Aquele app, abre a pílula sozinho" and "que eu instalei, abre o site errado"
    /// say what the name is, and what it does.
    public static func asksAfterARemark(_ rest: String) -> Bool {
        let clauses = clauses(of: rest)
        guard clauses.count > 1, isARemarkOfItsOwn(clauses[0]) else { return false }
        return clauses.dropFirst().contains { clause in
            // "Abre às nove", "abre amanhã", "abre a pílula sozinho": what it opens has to be said, and nothing of how it does it.
            !clause.isJoined && clause.words.count > 2 && (CalledByName.opensWithAnOrder(clause.text) || orders(clause.words)) && !CalledByName.isWhatThePlaceDoes(clause.words)
                && (givesWhat.contains(clause.words[1]) || ["turn", "switch"].contains(clause.words[0])) && byItself.isDisjoint(with: clause.words)
                // "Às" loses its accent in `words`.
                && (clause.words[1] != "as" || clause.text.lowercased().contains(" as "))
                && !OpenMicrophoneFilter.isForTheRoom(clause.text, after: .init())
        } && !callsSomebody(clauses)
    }

    private static func isARemarkOfItsOwn(_ clause: Clause) -> Bool {
        let words = clause.words, next = words.count > 1 ? words[1] : ""
        // "Eu acho", "you know": said in the middle of anything.
        guard words.count > 2, !["que", "se", "quando", "como", "onde", "that", "which", "who", "where", "when", "if", "segundo"].contains(words[0]) else { return false }
        let determiners: Set<String> = ["o", "a", "os", "as", "um", "uma", "meu", "minha", "meus", "minhas", "esse", "essa", "este", "esta", "the", "my", "this", "that"]
        // "Acabou o café", "chegou a conta": who or what did it comes after.
        if CalledByName.arrivals.contains(words[0]) { return determiners.contains(next) }
        if ["eu", "to", "tou", "estou", "tava", "i", "i'm", "i've", "i'll", "i'd", "there's", "we're"].contains(words[0]) { return true }
        // "It's getting late", but "it's a palace".
        if words[0] == "it's" { return next.hasSuffix("ing") }
        // "Esqueci o casaco", "gostei dessa": who speaks did it.
        if words[0].count > 4, words[0].hasSuffix("ei") || words[0].hasSuffix("ci") || words[0].hasSuffix("di") || words[0].hasSuffix("ti") { return true }
        // "O leite acabou", "my battery is low", and not "o palácio dos reis" nor "o app que eu instalei".
        guard determiners.contains(words[0]), !words.contains("que"), !words.contains("that") || words[0] == "that", !words.contains("which") else { return false }
        return words.dropFirst(2).contains { CalledByName.isPast($0) || ["ta", "tao", "esta", "estao", "tava", "is", "are", "keeps", "isn't"].contains($0) }
    }

    private static let givesWhat: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "esse", "essa", "este", "esta", "isso", "meu", "minha", "meus", "minhas", "mais", "outro", "outra", "no", "na", "pra", "para",
        "the", "a", "an", "my", "me", "some", "this", "that", "it", "another", "for", "up", "down",
    ]
    private static let byItself: Set<String> = [
        "sozinho", "sozinha", "sempre", "nunca", "toda", "todo", "todos", "todas", "vezes", "errado", "errada", "errados", "erradas",
        "always", "never", "itself", "own", "every", "whenever", "sometimes", "wrong",
    ]

    // MARK: - Clauses

    static func clauses(of text: String) -> [Clause] {
        let said = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let plain = said.map { word in word.contains { $0.isLetter || $0.isNumber } ? CalledByName.words(word).joined(separator: " ") : "" }
        var clauses: [Clause] = [], start = 0, isJoined = false, sentence = 0
        func close(at end: Int, mark: Character?) {
            if start < end {
                let words = withoutTheLead(CalledByName.words(said[start..<end].joined(separator: " ")))
                if !words.isEmpty { clauses.append(Clause(text: said[start..<end].joined(separator: " "), words: words, isJoined: isJoined)) }
            }
            (start, isJoined) = (end, false)
            guard let mark, ".!?…".contains(mark) else { return }
            if mark == "?", clauses.count > sentence {
                for index in sentence..<clauses.count { clauses[index].isOfAQuestion = true }
                clauses[clauses.count - 1].hasTheMark = true
            }
            sentence = clauses.count
        }
        for index in said.indices {
            // A dash by itself.
            if plain[index].isEmpty {
                close(at: index, mark: ",")
                start = index + 1
                continue
            }
            if index > start {
                let next = index + 1 < said.count ? plain[index + 1] : "", after = index + 2 < said.count ? plain[index + 2] : ""
                // As it is written: "só" is no "so".
                let word = said[index].lowercased(), isJoint = ["e", "and"].contains(word)
                // "Now, tell him" is ended by its own mark, and "raining so hard" goes on.
                let leads = said[index].last?.isLetter == true && (leadsOn.contains(plain[index]) || word == "so") && isAVerb(next)
                if joints.contains(word) || isJoint && (isAVerb(next == "me" ? after : next) || leadsOn.contains(next)) || leads {
                    close(at: index, mark: nil)
                    isJoined = isJoint && !leadsOn.contains(next)
                }
            }
            if let mark = said[index].last(where: { !"\"'”’)".contains($0) }), ",;:.!?…".contains(mark) { close(at: index + 1, mark: mark) }
        }
        close(at: said.count, mark: nil)
        return clauses
    }

    private static func isAVerb(_ word: String) -> Bool { CalledByName.isVerbOfAnOrder(word) || OpenMicrophoneFilter.ofTheBody.contains(word) }

    private static func withoutTheLead(_ said: [String]) -> [String] {
        var words = said[...]
        while let first = words.first, words.count > 1 {
            if first == "por", words.dropFirst().first == "favor" { words = words.dropFirst(2) } else if leads.contains(first) { words = words.dropFirst() } else { break }
        }
        return Array(words)
    }

    /// Where a clause begins with no mark before it.
    private static let joints: Set<String> = [
        "então", "mas", "porque", "pois", "senão", "enquanto", "quando", "antes", "then", "but", "because", "while", "when", "before", "until",
    ]
    /// The same, as `CalledByName.words` writes them: "porque a letra" has the look of an order.
    private static let opensNoOrder = Set(joints.flatMap(CalledByName.words))
    private static let leadsOn: Set<String> = ["agora", "ai", "entao", "depois", "now", "then"]
    private static let leads: Set<String> = OpenMicrophoneFilter.leadIns.union(["mas", "but", "ah", "oh", "just", "ja"])

    // MARK: - Who asks, and what

    /// "Filho", "meu amor" and "honey" call who is there.
    private static func callsSomebody(_ clauses: [Clause]) -> Bool {
        clauses.contains { clause in
            let words = ["meu", "minha", "my"].contains(clause.words[0]) ? Array(clause.words.dropFirst()) : clause.words
            return words.count == 1 && words[0] != "bem" && (OpenMicrophoneFilter.vocatives.contains(words[0]) || OpenMicrophoneFilter.family.contains(words[0]))
        }
    }

    /// "Para com isso, Marina, ele tá estudando": a name between two commas. With nothing before it, it is any word that begins a sentence.
    private static func callsByName(_ clauses: [Clause]) -> Bool {
        clauses.indices.dropFirst().dropLast().contains { index in
            let clause = clauses[index]
            return clause.words.count == 1 && clause.text.hasSuffix(",") && clauses[index - 1].text.hasSuffix(",") && clause.text.first?.isUppercase == true
                && SpokenName.likeness(of: clause.words[0]) == nil && clause.words[0] != SpokenName.written
        }
    }

    /// "Manda a Júlia descer", "liga pro encanador": somebody there does it, unless a message is being written.
    private static func sendsSomebody(_ words: [String]) -> Bool {
        let next = words.dropFirst().first ?? ""
        if ["liga", "ligue"].contains(words[0]) { return ["pro", "pra", "para", "ao"].contains(next) }
        guard ["manda", "mande", "deixa", "deixe"].contains(words[0]), words.count > 3 else { return false }
        return ["o", "a"].contains(next) && isInfinitive(words[3])
    }

    /// Whether a clause opens with an order. In Portuguese a verb of the third person is written the same: "abre às nove" and "vai
    /// receber" tell, and "abre o segundo" does not.
    static func orders(_ clause: [String]) -> Bool {
        var words = clause[...], isPolite = false
        if let asking = politely.first(where: { words.starts(with: $0) }), words.count > asking.count { (words, isPolite) = (words.dropFirst(asking.count), true) }
        if words.first == "me", words.count > 1 { words = words.dropFirst() }
        guard let verb = words.first, !opensNoOrder.contains(clause[0]) else { return false }
        let rest = Array(words.dropFirst()), all = Array(words), next = rest.first ?? ""
        if rest.isEmpty { return CalledByName.isCommandInOneWord(verb) || changing.contains(verb) }
        if CalledByName.isAPageOrder(all) || CalledByName.gives(all) { return true }
        // "Some com essa barra": in English it is another word.
        if ["some", "suma"].contains(verb) { return next == "com" }
        let isOfTheScreen = rest.contains { OpenMicrophoneFilter.isOfAPage($0) || CalledByName.macNouns.contains($0) || pointing.contains($0) } || CalledByName.isOnlyPointedAt(rest)
        guard CalledByName.isVerbOfAnOrder(verb) else { return isOfTheScreen && CalledByName.isUnknownImperative(verb, before: next) }
        // "Colocar o lixo pra fora": what is to be done, by anybody.
        if !isPolite, isInfinitive(verb) { return false }
        // "Dá pra ver que ele cansou".
        if next == "que", !rest.starts(with: ["que", "horas"]), ["ver", "notar", "perceber", "sentir", "ouvir"].contains(verb) || CalledByName.attention.contains(verb) { return false }
        if CalledByName.attention.contains(verb) {
            return isOfTheScreen || ["ve", "veja", "olha", "olhe", "see"].contains(verb) && (["se", "if"].contains(next) || StandaloneQuestion.opensWithAQuestionWord(rest))
                || verb == "go" && next == "back"
        }
        return !CalledByName.tells(all) || determiners.contains(next)
    }

    private static func isInfinitive(_ word: String) -> Bool {
        word == "ir" || word.count > 2 && ["ar", "er", "ir"].contains(where: word.hasSuffix)
            && !["order", "enter", "clear", "filter", "answer", "lower", "hear", "remember", "consider"].contains(word)
    }

    private static func asksSomething(_ clause: Clause) -> Bool {
        // "Lembra?", "não é?": only for the other to agree.
        if clause.hasTheMark, clause.words.count > 2 || clause.words == ["tem", "como"] { return true }
        if clause.isOfAQuestion, StandaloneQuestion.opensWithAQuestionWord(clause.words) || clause.words.count > 3 && clause.words[0] == "tem" { return true }
        if StandaloneQuestion.asksWithItsVerb(clause.words) { return true }
        // With no mark, which some recognizers leave out, "quando" and "como" may only begin a remark.
        let first = clause.words[0], next = clause.words.dropFirst().first ?? ""
        return ["qual", "quais", "quanto", "quanta", "quantos", "quantas", "why", "what's", "whats"].contains(first) && !["mais", "menos", "que"].contains(next)
            || first == "que" && next == "horas" || first == "how" && ["much", "many"].contains(next) || first == "what" && ["is", "are", "time"].contains(next)
    }

    private static func namesNothing(_ words: [String]) -> Bool {
        !changing.contains(words[0]) && words.dropFirst().allSatisfy(howAndWhere.contains) && !CalledByName.isCommandInOneWord(words[0])
    }

    /// What is only done to something on a screen, and may be said alone: "desfaz".
    private static let changing: Set<String> = ActionVerbs.forms(["resumir", "corrigir", "copiar", "salvar", "minimizar", "recarregar", "centralizar", "comparar", "pesquisar"])
        .union(["desfaz", "desfaca", "refaz", "refaca", "traduz", "traduza", "undo", "redo", "translate", "summarize", "copy", "reload", "minimize", "compare", "search", "play"])
    private static let howAndWhere: Set<String> = degrees.union([
        "direito", "logo", "agora", "ai", "aqui", "la", "ali", "bem", "devagar", "rapido", "um", "now", "here", "there", "please", "a", "carefully", "properly",
    ])
    private static let degrees: Set<String> = ["mais", "pouco", "tudo", "novo", "again", "up", "down", "bit", "more", "back"]
    /// Said of what is there, or was just done.
    private static let pointing: Set<String> = [
        "isso", "isto", "ele", "ela", "eles", "elas", "proximo", "proxima", "anterior", "primeiro", "primeira", "segundo", "terceiro", "terceira", "ultimo", "ultima",
        "it", "them", "one", "ones", "next", "previous", "first", "second", "last",
    ]
    /// After a verb, what is done and not when: "muda o despertador pra tocar às sete".
    private static let determiners: Set<String> = ["o", "a", "os", "as", "um", "uma", "esse", "essa", "esses", "essas", "este", "esta", "isso", "outro", "outra", "meu", "minha"]
    private static let politely: [[String]] = [
        ["voce", "pode"], ["vc", "pode"], ["voce", "consegue"], ["pode"], ["poderia"], ["consegue"], ["da", "pra"], ["da", "para"], ["tem", "como"],
        ["can", "you"], ["could", "you"], ["would", "you"], ["can", "i"], ["let's"],
    ]
    /// Who talks, who is talked about and how things are: none of it is in a list of things.
    private static let talk: Set<String> = [
        "eu", "voce", "voces", "ele", "ela", "eles", "elas", "gente", "nos", "que", "ta", "to", "tao", "esta", "estou", "foi", "era", "vai", "vou", "tem", "tinha", "nao", "sim",
        "onde", "cade", "quem", "isso", "tudo", "bem", "i", "you", "he", "she", "we", "they", "is", "are", "was", "were", "has", "have", "i'm", "it's", "that's", "not", "don't",
        "what", "where", "who", "it", "this", "that", "yes",
    ]
}
