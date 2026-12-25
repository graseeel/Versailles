import Foundation

/// Whether a question heard in a silent, open conversation is for the assistant or for somebody else in the room.
///
/// A question for the assistant stands by itself: it names what it is about, and anybody could answer it ("qual é a
/// capital da Austrália", "37 vezes 48", "resume essa página"). One for a person leans on what only the people there
/// know: it speaks to a "you" or a "we", points at something with no name, or asks about the house, the day or
/// somebody's doings ("que horas você chega?", "quem é?", "where did I put my glasses").
///
/// Both are read from closed classes of words and from how the question opens, never from whole sentences. When
/// neither shows, the answer is `unclear`, and whoever asks falls back to its own rule.
public enum StandaloneQuestion {
    public enum Reading: Hashable, Sendable {
        case forTheAssistant
        case forSomebodyElse
        case unclear
    }

    public static func reading(_ text: String) -> Reading {
        var words = Self.words(text)
        while let first = words.first, leadIns.contains(first), words.count > 1 { words.removeFirst() }
        guard !words.isEmpty else { return .unclear }
        if isArithmetic(words) || isConversion(words) { return .forTheAssistant }
        // "sabe me dizer quantos…", "can you tell me who…": the question is what comes after.
        let asked = Self.asked(words)
        let wasAskedPolitely = asked.count < words.count
        words = asked
        if asksForLanguage(words) || opensWithATask(words) { return .forTheAssistant }
        // An order is no question: whose it is, the grammar of orders says.
        if CalledByName.opensWithAnOrder(words.joined(separator: " ")) { return .unclear }
        if endsForAgreement(words) { return .forSomebodyElse }
        let isAboutTheScreen = !Set(words).isDisjoint(with: onTheScreen)
        let opening = questionOpening(words)
        if speaksToSomebody(words) || leansOnTheRoom(words) {
            // "o que diz a mensagem que ela mandou": what is on the screen is there for the assistant to read.
            return isAboutTheScreen && opening != nil && !speaksToSomebody(words) ? .forTheAssistant : .forSomebodyElse
        }
        guard let opening else {
            // "a água ferve a quantos graus": the question word stays where the answer would be.
            if let asks = words.firstIndex(where: { ["quantos", "quantas", "quanto", "quanta", "qual"].contains($0) }),
               Set(words[..<asks]).subtracting(emptyWords).count >= 1 { return .forTheAssistant }
            if let first = words.first, isAboutTheScreen, ["tem", "ha", "existe", "is", "are", "does"].contains(first) {
                return .forTheAssistant
            }
            if asksIfAFact(words, isMarked: text.contains("?")) || namesAFact(words) { return .forTheAssistant }
            if wasAskedPolitely { return .unclear }
            return opensLikeTalk(words) ? .forSomebodyElse : .unclear
        }
        if isAboutTheScreen { return .forTheAssistant }
        if isTheTimeOrTheDate(words) { return .forTheAssistant }
        let subject = words.dropFirst(opening).filter { !emptyWords.contains($0) }
        guard !subject.isEmpty, !asksWhoIsHere(words) else { return .forSomebodyElse }
        // Only the time of day somebody does something is left: "que horas começa…".
        if words.starts(with: ["que", "horas"]) || words.starts(with: ["what", "time"]) { return .forSomebodyElse }
        return .forTheAssistant
    }

    // MARK: - What goes on with an answer

    /// Whether `text`, heard with no name right after an answer, asks more about it: "e quantos habitantes tem?", "and what
    /// about New Zealand?". It opens as what goes on does, it is short, and nothing in it is of the people or of the place.
    ///
    /// `needsQuestionWord`: after a sum or the time, where "e a outra?" is about nothing that was said.
    public static func goesOnWithAnAnswer(_ text: String, needsQuestionWord: Bool) -> Bool {
        var words = Self.words(text)
        // "E a população": with no "?" from some recognizers, and too few words for anything else.
        if !needsQuestionWord, words.count == 3, ["e", "and"].contains(words[0]), ["o", "a", "os", "as", "the"].contains(words[1]) {
            return isAsked(of: words[2])
        }
        if !needsQuestionWord, asksOfWhoWasNamed(words) { return true }
        guard (3...9).contains(words.count), let joint = words.first, ["e", "mas", "and", "but", "what", "how"].contains(joint) else { return false }
        if !["what", "how"].contains(joint) { words.removeFirst() }
        // A sum and the time name nobody and tell of nothing that happened.
        if needsQuestionWord, !Set(words).isDisjoint(with: whoWasNamed.union(["aconteceu", "houve", "happened"])) { return false }
        let asksForAnother = words.starts(with: ["what", "about"]) || words.starts(with: ["how", "about"])
        if asksForAnother { words.removeFirst(2) } else if ["what", "how"].contains(joint) { return false }
        // "a moeda de lá": there is something said before for it to point at.
        if words.count > 2, let last = words.last, ["la", "ali", "disso", "dele", "dela", "there"].contains(last) {
            words.removeLast()
            if ["de", "por"].contains(words.last ?? "") { words.removeLast() }
        }
        guard let first = words.first, !speaksToSomebody(words), !leansOnTheRoom(words), !endsForAgreement(words),
              Set(words).isDisjoint(with: OpenMicrophoneFilter.house.union(OpenMicrophoneFilter.family).union(OpenMicrophoneFilter.vocatives)),
              !CalledByName.opensWithAnOrder(words.joined(separator: " ")) else { return false }
        if let opening = questionOpening(words) {
            return words.count > opening && !asksWhoIsHere(words)
                && !words.starts(with: ["que", "horas"]) && !words.starts(with: ["what", "time"])
        }
        guard !needsQuestionWord, text.contains("?") else { return false }
        if asksForAnother { return words.contains { !emptyWords.contains($0) } }
        // "e a da Nova Zelândia?"
        if ["o", "a", "os", "as"].contains(first), words.count > 2, ["de", "da", "do", "das", "dos"].contains(words[1]) { return true }
        return ["fica", "ficam", "tem", "e", "sao", "existe", "existem", "is", "are", "does", "do", "has"].contains(first)
            && words.dropFirst().contains { !emptyWords.contains($0) }
    }

    /// "E quantos habitantes ela tem", "quantos anos ela tem?", "and where was he born": right after an answer, "ela" is who or
    /// what it named. Only when it opens with a question word: "e ela já chegou?" is about somebody they know. With no "?" from
    /// some recognizers.
    private static func asksOfWhoWasNamed(_ said: [String]) -> Bool {
        var words = said
        if let joint = words.first, ["e", "mas", "and", "but"].contains(joint) { words.removeFirst() }
        guard (3...8).contains(words.count), !Set(words).isDisjoint(with: whoWasNamed) else { return false }
        let first = words[0].hasSuffix("'s") ? String(words[0].dropLast(2)) : words[0]
        let asks = ["quantos", "quantas", "qual", "quais", "quem", "onde", "quando", "como", "porque", "what", "how", "who", "where", "when", "why"].contains(first)
            || words.starts(with: ["por", "que"]) || words.starts(with: ["em", "que"])
        return asks && !speaksToSomebody(words) && !leansOnTheRoom(words, besides: whoWasNamed) && !endsForAgreement(words) && !asksWhoIsHere(words)
            && !words.starts(with: ["what", "time"]) && !words.starts(with: ["em", "que", "horas"])
            && Set(words).isDisjoint(with: OpenMicrophoneFilter.house.union(OpenMicrophoneFilter.family).union(OpenMicrophoneFilter.vocatives))
    }

    // MARK: - The same place, another day

    /// Whether `text`, heard with no name right after an answer or a search, only says of which place or day it asks now: "lá venta amanhã",
    /// "nessa cidade faz frio em julho?", "e no fim de semana", "is it cold there?". Portuguese says a question in the order of a
    /// statement, and some recognizers leave the "?" out. Then only two are surely one: the sky of a place that `asked` names, and another
    /// day of something that has one. "Vai ficar cheio lá no sábado" may be told to somebody there.
    ///
    /// "Lá" also ends half of what people say to each other ("sei lá", "vai lá", "tá lá em casa"). So it has to be at an end of the
    /// sentence, and what is left has to open as what is said of a place, with nothing of the people or of the house in it.
    public static func goesOnWithThePlaceOrTheDay(_ text: String, after asked: String) -> Bool {
        let said = text.lowercased().split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "?!.,;:…")) }.filter { !$0.isEmpty }
        // "É caro lá" is no "e".
        let isJoined = said.count > 1 && ["e", "and"].contains(said[0])
        var words = said.dropFirst(isJoined ? 1 : 0).flatMap(Self.words)
        guard !words.isEmpty, !speaksToSomebody(words), !endsForAgreement(words),
              Set(words).isDisjoint(with: OpenMicrophoneFilter.house.union(OpenMicrophoneFilter.family).union(OpenMicrophoneFilter.vocatives)) else { return false }
        let asksForAnother = words.count > 2 && ["what", "how"].contains(words[0]) && words[1] == "about"
        if asksForAnother { words.removeFirst(2) }
        guard words.count <= 9 else { return false }

        let when = whenWords(in: words), isOfTheSky = !weather.union(sky).isDisjoint(with: words), isAsked = text.contains("?")
        let isSure = isAsked || isOfTheSky && namesAPlace(asked)
        // "E o fim de semana?" asks how it was.
        if when.count == words.count { return (isAsked || hasADay(asked)) && (asksForAnother || isJoined && !["o", "a", "os", "as", "the"].contains(said[1])) }
        guard let place = placePointedAt(in: words) else {
            // "E vai chover no sábado": the sky of what was asked about.
            let rest = words.indices.filter { !when.contains($0) }.map { words[$0] }
            return isJoined && isOfTheSky && isSure && saysHowItIs(rest) && rest.allSatisfy { weather.contains($0) || sky.contains($0) || emptyWords.contains($0) || ofAPlace.contains($0) }
        }
        guard place.lowerBound == 0 || words.indices.suffix(from: place.upperBound).allSatisfy(when.contains) else { return false }
        let rest = words.indices.filter { !place.contains($0) && !when.contains($0) }.map { words[$0] }
        guard isSure, !rest.isEmpty, !leansOnTheRoom(rest), rest.count == 1 || !asksWhoIsHere(rest), !["quem", "who", "who's"].contains(rest[0]) else { return false }
        if let opening = questionOpening(rest) { return rest.dropFirst(opening).contains { !emptyWords.contains($0) } }
        return saysHowItIs(rest) && (rest.dropFirst().contains { !emptyWords.contains($0) } || weather.contains(rest[0]))
    }

    /// "No domingo", "in July": a day, and not a place.
    public static func saysOnlyADay(_ text: String) -> Bool {
        let words = words(text)
        return !words.isEmpty && whenWords(in: words).count == words.count
    }

    /// Whether `text` names a place, by its capital letter: "vai chover em Gramado?", "a capital da Austrália", "the weather in Sydney".
    static func namesAPlace(_ text: String) -> Bool {
        let isOfPlaces = !weather.union(sky).union(ofPlaces).isDisjoint(with: words(text))
        return names(in: text).contains { isOfPlaces || $0.isThere }
    }

    /// Whether what `text` asks has another day to be asked about: the weather, the hours of something, what there is in some place.
    static func hasADay(_ text: String) -> Bool {
        !weather.union(sky).union(days).union(hours).isDisjoint(with: words(text)) || names(in: text).contains(where: \.isThere)
    }

    /// The names in `text`, but for the first word of it, and whether each is said as where something is: "em Gramado", "in Sydney". Recognizers
    /// write months and days of English with a capital letter too.
    private static func names(in text: String) -> [(word: String, isThere: Bool)] {
        var names: [(word: String, isThere: Bool)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let said = line.split(whereSeparator: \.isWhitespace), plain = said.map { words(String($0)).first ?? "" }
            for index in said.indices.dropFirst() where said[index].first?.isUppercase == true && plain[index].count > 1 && !days.contains(plain[index]) {
                names.append((plain[index], ["em", "no", "na", "nos", "nas", "in", "at"].contains(plain[index - 1])))
            }
        }
        return names
    }
    private static let ofPlaces = places.union([
        "capital", "populacao", "habitantes", "praia", "praias", "hotel", "hoteis", "previsao", "population", "beach", "beaches", "hotels", "forecast",
    ])
    private static let hours: Set<String> = [
        "hora", "horas", "horario", "abre", "abrem", "fecha", "fecham", "aberto", "aberta", "funciona", "comeca", "termina", "time", "hours", "open", "opens", "close", "closes", "starts",
    ]

    /// Where `words` say a day or a time of the year, with the little words before it: "no fim de semana", "next Friday".
    private static func whenWords(in words: [String]) -> Set<Int> {
        var when: Set<Int> = []
        for index in words.indices where days.contains(words[index]) {
            when.insert(index)
            for before in words.indices[..<index].reversed() {
                guard besideADay.contains(words[before]) || days.contains(words[before]) else { break }
                when.insert(before)
            }
            // "Semana que vem".
            if words[index...].dropFirst().starts(with: ["que", "vem"]) { when.formUnion([index + 1, index + 2]) }
        }
        return when
    }

    /// "Lá", "por lá", "nessa cidade", "in that country", and the "there" of a place: "is there milk" has another.
    private static func placePointedAt(in words: [String]) -> Range<Int>? {
        for index in words.indices {
            let next = index + 1 < words.count ? words[index + 1] : ""
            if words[index] == "la" || words[index] == "there" && index > 0 {
                return (index > 0 && ["por", "de", "from"].contains(words[index - 1]) ? index - 1 : index)..<(index + 1)
            }
            if ["nesse", "nessa", "neste", "nesta", "naquele", "naquela"].contains(words[index]), places.contains(next) { return index..<(index + 2) }
            if ["in", "at"].contains(words[index]), next == "that", index + 2 < words.count, places.contains(words[index + 2]) { return index..<(index + 3) }
        }
        return nil
    }

    /// Whether it opens as what is said of a place, or of its sky, and not of somebody: "é", "tem", "faz", "não chove", "vai nevar".
    private static func saysHowItIs(_ words: [String]) -> Bool {
        let words = words.drop { ["nao", "sempre", "tambem", "so", "ainda", "ja"].contains($0) }
        guard let first = words.first else { return false }
        if ["vai", "costuma", "deve", "pode"].contains(first) { return words.dropFirst().first.map { weather.contains($0) || ["fazer", "ficar", "estar", "ter", "ser"].contains($0) } == true }
        return weather.contains(first) || ofAPlace.contains(first) || turnedAround.contains(first)
    }

    private static let ofAPlace: Set<String> = ["e", "sao", "tem", "ha", "existe", "existem", "faz", "fica", "ta", "esta", "custa", "vale", "anoitece", "amanhece"]
    /// Said before the "it", they ask.
    private static let turnedAround: Set<String> = ["is", "are", "does", "do", "will", "can"]
    private static let sky: Set<String> = [
        "frio", "fria", "calor", "quente", "sol", "chuva", "neve", "vento", "nublado", "abafado", "temperatura", "graus", "tempo", "clima", "temporal", "tempestade",
        "weather", "temperature", "degrees", "storm", "sun", "wind", "snows", "rains",
    ]
    private static let places: Set<String> = ["lugar", "cidade", "pais", "estado", "regiao", "ilha", "bairro", "place", "city", "country", "state", "region", "island", "town"]
    private static let days: Set<String> = [
        "hoje", "amanha", "ontem", "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "segunda-feira", "terca-feira", "quarta-feira", "quinta-feira",
        "sexta-feira", "semana", "mes", "ano", "manha", "tarde", "noite", "madrugada", "feriado", "natal", "verao", "inverno", "outono", "primavera", "janeiro", "fevereiro",
        "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro", "novembro", "dezembro", "today", "tomorrow", "yesterday", "tonight", "monday",
        "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "week", "weekend", "month", "year", "morning", "afternoon", "evening", "night", "christmas",
        "summer", "winter", "spring", "autumn", "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
    ]
    private static let besideADay: Set<String> = [
        "o", "a", "os", "as", "em", "no", "na", "nos", "nas", "de", "do", "da", "pra", "para", "pela", "pelo", "depois", "fim", "final", "proximo", "proxima", "esse", "essa",
        "este", "esta", "nesse", "nessa", "neste", "nesta", "on", "in", "at", "the", "this", "next", "for", "by", "after", "of",
    ]

    private static let whoWasNamed: Set<String> = [
        "ele", "ela", "eles", "elas", "dele", "dela", "deles", "delas", "he", "she", "they", "him", "her", "his", "their", "them",
    ]

    /// Whether a request may need what was said before to be understood: it opens as what goes on does, points at something
    /// it does not name, or asks with nothing it asks about. One that says all of it is the same with or without a past.
    public static func leansOnWhatWasSaid(_ text: String) -> Bool {
        let words = Self.words(text)
        guard let first = words.first else { return false }
        let openings: Set<String> = [
            "e", "mas", "entao", "and", "but", "then", "dividido", "dividida", "vezes", "mais", "menos", "divided", "times", "plus", "minus",
        ]
        let pointers: Set<String> = [
            "la", "ali", "isso", "isto", "disso", "nisso", "ele", "ela",
            "eles", "elas", "dele", "dela", "deles", "delas", "nele", "nela", "neles", "nelas", "mesmo", "mesma", "outro", "outra", "outros", "outras", "novo",
            "novamente", "anterior", "it", "its", "there", "them", "they", "he", "she", "him", "her", "his", "their", "same", "other", "another",
            "again", "previous",
        ]
        // "Esse e-mail" and "that photo" name what they point at, on the screen; "half of that" does not.
        if openings.contains(first) || words.last == "that" || words.starts(with: ["what", "about"]) || words.starts(with: ["how", "about"]) { return true }
        // "Cria um novo documento" is no "de novo".
        if words.indices.contains(where: { pointers.contains(words[$0]) && (words[$0] != "novo" || $0 > 0 && words[$0 - 1] == "de") }) { return true }
        // "Em que continente fica?", "quem escreveu?": it ends at the verb.
        return words.count <= 5 && questionOpening(words) != nil && words.last.map(endingVerbs.contains) == true
    }

    private static let endingVerbs: Set<String> = [
        "fica", "ficam", "tem", "e", "sao", "foi", "era", "custa", "nasceu", "morreu", "vale", "mede", "pesa", "escreveu", "fez", "significa",
    ]

    // MARK: - With no question word

    /// "Conhece um sinônimo disso", "tem como aumentar", "dá pra ver o preço", "know a shorter word for it", with a "?" or without: the verb
    /// that opens it asks. "Sabe que eu gostei", "dá pra ver que cansou" and "pode ser" tell or agree.
    static func asksWithItsVerb(_ said: [String]) -> Bool {
        var words = said[...]
        while words.count > 1, let first = words.first, leadIns.contains(first) || ["voce", "vc"].contains(first) { words = words.dropFirst() }
        guard let first = words.first, words.count > 1 else { return false }
        let rest = Array(words.dropFirst()), next = rest[0], third = rest.count > 1 ? rest[1] : "", fourth = rest.count > 2 ? rest[2] : ""
        func isToDo(_ word: String) -> Bool {
            ["ar", "er", "ir"].contains(where: word.hasSuffix) && !["acreditar", "imaginar", "deixar", "ser"].contains(word)
        }
        /// "Ver que", "perceber que": what is seen is told.
        func tells(_ word: String, _ after: String) -> Bool { after == "que" && ["ver", "notar", "perceber", "sentir", "ouvir", "dizer"].contains(word) }
        switch first {
        case "sabe": return next != "que" && !rest.starts(with: ["o", "que", "eu"])
            && (["me", "dizer", "se", "o", "a", "os", "as", "um", "uma"].contains(next) || oneOfAKind.contains(next) || questionOpening(rest) != nil)
        case "conhece": return ["um", "uma"].contains(next) || oneOfAKind.contains(next)
        case "tem": return next == "como" || next == "jeito" || oneOfAKind.contains(next) && !["coisa", "coisas"].contains(third)
        case "da": return ["pra", "para"].contains(next) && isToDo(third) && !tells(third, fourth)
        case "consegue": return isToDo(next == "me" ? third : next)
        case "pode", "poderia", "podia": return next == "me" && isToDo(third)
        case "existe", "existem", "ha": return next == "como" || oneOfAKind.contains(next)
        // Past its "é".
        case "possivel": return isToDo(next)
        case "sera": return next == "que"
        case "alguma", "algum": return ["ideia", "sugestao", "dica", "chance"].contains(next)
        case "do": return next == "you" && ["know", "have", "see", "remember", "recommend"].contains(third) && rest.count > 2 && rest.suffix(2) != ["i", "mean"]
        case "know": return ["a", "an", "of", "some"].contains(next) || oneOfAKind.contains(next)
        case "can", "could": return ["you", "i", "it", "this", "that"].contains(next) && rest.count > 1 && !["believe", "imagine"].contains(third)
        case "is", "are": return next == "there" || next == "it" && third == "possible"
        case "does", "will": return ["it", "this", "that"].contains(next) && rest.count > 1
        case "any": return ["way", "idea", "ideas", "chance", "other", "suggestion", "suggestions"].contains(next)
        case "got", "have": return oneOfAKind.contains(next)
        default: return false
        }
    }

    /// "Você conhece um sinônimo disso", "do you know another one", "do you know how to spell it": of what is there or was just said, and no
    /// more of a "you" than any question. "Do you know a good dentist" and "você conhece o Paulo" are for somebody there.
    static func asksForOneOfAKind(_ words: [String]) -> Bool {
        let openings = [["voce", "sabe"], ["voce", "conhece"], ["voce", "tem"], ["vc", "sabe"], ["vc", "conhece"], ["do", "you", "know"], ["do", "you", "have"]]
        guard let opening = openings.first(where: { words.starts(with: $0) }), words.count > opening.count + 1 || oneOfAKind.contains(words.last ?? "") else { return false }
        let rest = Array(words.dropFirst(opening.count))
        guard !speaksToSomebody(rest), !leansOnTheRoom(rest.last.map { ["isso", "isto"].contains($0) } == true ? rest.dropLast() : rest) else { return false }
        if ["tem", "have"].contains(opening.last) { return rest.contains { ["outro", "outra", "outros", "outras", "another", "other", "others"].contains($0) } }
        return ["um", "uma", "a", "an", "se", "if"].contains(rest[0]) && rest.contains { ofWhatIsThere.contains($0) || oneOfAKind.contains($0) || factNouns.contains($0) }
            || oneOfAKind.contains(rest[0]) || questionOpening(rest) != nil && rest.contains(where: ofWhatIsThere.contains)
    }
    private static let ofWhatIsThere: Set<String> = ["isso", "isto", "disso", "disto", "nisso", "it", "its", "this", "that"]

    static func opensWithAQuestionWord(_ words: [String]) -> Bool { questionOpening(asked(words)) != nil }

    private static let oneOfAKind: Set<String> = ["algum", "alguma", "alguns", "algumas", "outro", "outra", "outros", "outras", "any", "another", "other"]

    // MARK: - Searching for a question that goes on

    /// A question as words to search for: its own, with no "e" in front, and those that name something with what only points
    /// left out ("e qual é a moeda de lá?" is "moeda").
    public struct SearchWords: Hashable, Sendable {
        public enum Lean: Hashable, Sendable {
            /// It names all it asks about.
            case none
            /// It may go on with something: "how far is it from the Sun", but also "is it raining in Paris".
            case perhaps
            /// By itself it says nothing: "a moeda de lá", "quantos anos ela tem".
            case surely
        }
        public var lean: Lean
        public var own: String
        public var naming: String
        /// "Abre o YouTube" names nothing to go on asking about.
        public var isQuestion: Bool
    }

    public static func searchWords(_ text: String) -> SearchWords {
        let edges = CharacterSet(charactersIn: "?!.,;:").union(.whitespacesAndNewlines)
        var said = text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: edges) }.filter { !$0.isEmpty }
        func plain(_ word: String) -> String { Self.words(word).joined(separator: " ") }
        // "É verdade que…" is no "e".
        let goesOn = said.count > 1 && said[0].lowercased() != "é" && ["e", "mas", "entao", "and", "but", "then"].contains(plain(said[0]))
        if goesOn { said.removeFirst() }
        let words = said.map(plain), bes: Set<String> = ["is", "are", "was", "were", "isn't", "aren't"]
        let isPointer = words.indices.map { index in
            switch words[index] {
            // "La La Land", "LA".
            case "la": said[index].lowercased() == "lá" || (index == words.count - 1 && index > 0 && said[index] == "la")
            // "How many people are there in Peru?"
            case "there": index == words.count - 1 || !(index > 0 && bes.contains(words[index - 1]) || bes.contains(words[index + 1]))
            case let word: whoWasNamed.contains(word) || ["ali", "disso", "nisso", "nele", "nela", "neles", "nelas"].contains(word)
            }
        }
        let opening = questionOpening(words.isEmpty ? [""] : words)
        // "A moeda do Japão", and not "a moeda" or "a moeda de lá".
        let namesWhose = words.indices.contains { index in
            isAsked(of: words[index]) && index + 2 < words.count && ["de", "do", "da", "dos", "das", "of"].contains(words[index + 1])
                && !isPointer[index + 2]
        }
        let endsShort = words.last.map(isAsked) == true
        // "What time is it in Paris?", "is it raining?": this "it" is nothing that was said.
        let isOfNothing = words.contains("time") || words.indices.contains { words[$0] == "it" && $0 + 1 < words.count && words[$0 + 1].hasSuffix("ing") }
        let mayPoint = words.contains { word in
            ["it", "its"].contains(word) ? !isOfNothing
                : ["mesmo", "mesma", "outro", "outra", "outros", "outras", "anterior", "same", "other", "another", "previous"].contains(word)
        }
        let lean: SearchWords.Lean = if isPointer.contains(true) || (goesOn && !namesWhose && (opening == nil || endsShort))
            || leavesOutWhatItIsAbout(words, written: said) {
            .surely
        } else if endsShort || mayPoint || (words.count <= 5 && opening != nil && words.last.map(endingVerbs.contains) == true) {
            .perhaps
        } else {
            .none
        }

        var start = 0
        // "Qual é a", "what is the": in front of a name they only make the search longer.
        if let opening, ["qual", "quais", "what", "what's", "que"].contains(words[opening - 1]), opening < words.count {
            var next = opening
            if ["e", "sao", "foi", "era", "is", "are", "was", "were"].contains(words[next]) || words[0] == "what's" {
                if words[0] != "what's" { next += 1 }
                if next < words.count, ["o", "a", "os", "as", "the"].contains(words[next]) { next += 1 }
                if next < words.count, !isPointer[next] { start = next }
            }
        }
        let naming = words.indices.filter { index in
            guard index >= start, !isPointer[index], !["it", "its"].contains(words[index]) else { return false }
            // The "de" of "de lá".
            return !(["de", "por", "in", "of"].contains(words[index]) && index + 1 < words.count && isPointer[index + 1])
        }.map { said[$0] }.joined(separator: " ")
        return SearchWords(lean: lean, own: said.joined(separator: " "), naming: naming, isQuestion: opening != nil || namesWhose)
    }

    /// Whether a question has only what it asks and its verb, and never says what it is about: "when was it built", "quem
    /// inventou", "how tall is it", "qual é a moeda". "How far is it from Boston" and "quem foi Tiradentes" say something.
    private static func leavesOutWhatItIsAbout(_ said: [String], written: [String]) -> Bool {
        let words = asked(said), written = Array(written.suffix(words.count))
        guard !words.isEmpty, weather.isDisjoint(with: words) else { return false }
        let opening = questionOpening(words), hasIt = words.contains(where: isIt), asking = opening.map { words[$0 - 1] } ?? ""
        // "É caro?", but "o Louvre é caro" says it.
        guard opening != nil || hasIt || ["e", "foi", "era"].contains(words[0]) else { return false }
        let choosesOne = ["qual", "which"].contains(asking), nounIsAsked = choosesOne || ["que", "quais", "what"].contains(asking)
        var start = opening ?? (hasIt ? 0 : 1)
        // "Que horas são", "what year is it", "what time is it in Tokyo".
        if isTheTimeOrTheDate(words), words[2] != "foi" { return false }
        if start < words.count, calendar.contains(words[start]), words[(start + 1)...].allSatisfy({ ["is", "it", "e", "now", "agora"].contains($0) }) { return false }
        // "Onde é que fica", "quem foi que inventou".
        if start + 1 < words.count, ["e", "foi", "era"].contains(words[start]), words[start + 1] == "que" { start += 2 }

        // The first word after the question words, or after "it", is what is asked or done. A name comes after that one, or after
        // an "is", an "of" or a "the".
        var isPredicate = !(asking.hasSuffix("'s") || ["whats", "cade"].contains(asking)), isAfterIt = false, isFirst = true
        for index in words.indices.dropFirst(start) {
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
            if isIt(word) || pointing.contains(word) || ["one", "ones"].contains(word) {
                (isPredicate, isAfterIt) = (true, true)
            } else if ["i", "you", "we", "eu", "voce", "gente"].contains(word) || isFirstPersonPlural(word) {
                // "Why do we dream" says it all, and "how do I fix it" does not.
                guard hasIt else { return false }
                isPredicate = true
            } else if linking.contains(word) || word.hasSuffix("n't") {
                // "When it was built" is "when was it built". "Qual é a moeda" and "which is the best" ask for one thing of another.
                if !isAfterIt, !(isFirst && choosesOne) { isPredicate = false }
            } else if joining.contains(word) {
                if !(isFirst && choosesOne && determiners.contains(word)) { (isPredicate, isAfterIt) = (false, false) }
            } else if index > 0, written[index].first?.isUppercase == true {
                return false
            } else if ["today", "tomorrow", "yesterday", "tonight", "hoje", "amanha", "ontem"].contains(word) {
                // "Quem joga hoje": the news of a day.
                if !hasIt { return false }
            } else if isPredicate, calendar.contains(word) || isFirst && nounIsAsked && opening == 2 && !["o", "por"].contains(words[0]) {
                // "Que horas abre", "em que cidade nasceu": what is done is still to come.
                isFirst = false
            } else if word.isEmpty || passing.contains(word) || emptyWords.contains(word) && !["time", "hora", "horas"].contains(word)
                        || ["one", "ones"].contains(next) || hasIt && units.contains(word) || isPredicate && word.count > 4 && word.hasSuffix("ly")
                        || word.count > 8 && word.hasSuffix("mente") {
                continue
            } else if isPredicate || isDone(word, after: words[index - 1], asking: asking) || isAsked(of: word) && nounIsAsked {
                // "Como emagrecer", "onde comer".
                if isFirst, index == opening, word.count > 4, ["ar", "er", "ir"].contains(where: word.hasSuffix) { return false }
                (isPredicate, isFirst) = (false, false)
            } else {
                return false
            }
        }
        return true
    }

    private static func isIt(_ word: String) -> Bool { word == "it" || word == "its" || word.hasPrefix("it'") }

    /// "Foi construído", "é feito": what was done, and not a name. "O que é estado" and "quando é feriado" ask about a noun.
    private static func isDone(_ word: String, after before: String, asking: String) -> Bool {
        guard ["foi", "foram", "era", "eram", "ser", "fica", "ficou"].contains(before)
            || ["e", "sao"].contains(before) && !["que", "quando", "quem"].contains(asking) else { return false }
        return word.range(of: "(?:[ai]d|feit|escrit|abert|cobert|vist|dit|post|mort|eleit|pag|pres|aceit)[oa]s?$", options: .regularExpression) != nil
    }

    /// "Is it cold", "por que chove": of nothing that was said.
    private static let weather: Set<String> = [
        "rain", "raining", "snow", "snowing", "cold", "hot", "warm", "sunny", "windy", "cloudy", "humid", "dark", "late", "early",
        "chove", "chover", "chovendo", "choveu", "neva", "nevar", "nevando", "nevou", "venta", "ventar", "ventando",
    ]
    private static let calendar: Set<String> = ["time", "day", "month", "year", "hora", "horas", "dia", "mes", "ano", "tempo"]
    private static let linking: Set<String> = [
        "e", "sao", "foi", "foram", "era", "eram", "ser", "fica", "ficam", "ficou", "is", "are", "was", "were", "be", "been", "does", "did", "has", "have", "had",
        "can", "could", "will", "would", "should",
    ]
    private static let joining: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "num", "numa", "por", "pelo", "pela", "para",
        "pra", "com", "sem", "sobre", "entre", "ate", "desde", "que", "ou", "the", "an", "of", "in", "on", "at", "to", "for", "from", "with", "without", "about",
        "between", "by", "than", "if", "and", "or",
    ]
    private static let passing: Set<String> = [
        "first", "last", "already", "still", "yet", "very", "also", "other", "another", "same", "previous", "primeiro", "muito", "tambem", "anterior", "dizer",
    ]

    /// What places, people and works have, and nobody in a room does: "população", "moeda", "currency".
    private static func isAsked(of word: String) -> Bool {
        let attributes: Set<String> = [
            "populacao", "capital", "moeda", "area", "altura", "idioma", "lingua", "bandeira", "extensao", "profundidade", "largura", "autor", "autora",
            "presidente", "significado", "origem", "clima", "religiao", "fundacao", "altitude", "velocidade", "distancia", "tamanho", "traducao",
            "population", "currency", "height", "language", "flag", "depth", "width", "author", "president", "meaning", "origin", "climate", "religion",
            "speed", "distance", "size", "translation",
        ]
        return attributes.contains(word)
    }

    // MARK: - What is said to it

    /// "Me conta uma piada", "me explica como funciona um motor a jato", "tell me a joke": asked of a "you" that could be
    /// anybody, so nothing in it may be of the people or of the place, nor point at what only they see.
    public static func asksToBeTold(_ text: String) -> Bool {
        let words = spoken(text)
        let openings = [["me", "conta"], ["me", "conte"], ["me", "explica"], ["me", "explique"], ["me", "diz"], ["me", "diga"], ["me", "fala"], ["me", "fale"],
                        ["me", "ensina"], ["conta", "uma"], ["conta", "um"], ["tell", "me"], ["explain"], ["teach", "me"]]
        guard let opening = openings.first(where: { words.starts(with: $0) }) else { return false }
        let rest = Array(words.dropFirst(opening.count))
        return rest.contains { !emptyWords.contains($0) } && isOfNobodyThere(rest) && !tellsOfADay(rest)
    }

    /// "O que você acha de música clássica", "what do you think of jazz": its opinion of something with a name.
    public static func asksWhatItThinks(_ text: String) -> Bool {
        let words = spoken(text)
        let openings = [["o", "que", "voce", "acha"], ["o", "que", "voce", "pensa"], ["qual", "sua", "opiniao"], ["qual", "e", "a", "sua", "opiniao"],
                        ["qual", "a", "sua", "opiniao"], ["what", "do", "you", "think"], ["what", "s", "your", "opinion"], ["what", "is", "your", "opinion"]]
        guard let opening = openings.first(where: { words.starts(with: $0) }) else { return false }
        let rest = Array(words.dropFirst(opening.count))
        guard let joint = rest.first, ["de", "do", "da", "dos", "das", "sobre", "of", "about", "on"].contains(joint) else { return false }
        return rest.dropFirst().contains { !emptyWords.contains($0) } && isOfNobodyThere(Array(rest.dropFirst()))
    }

    private static func spoken(_ text: String) -> [String] {
        var words = Self.words(text.replacingOccurrences(of: "’", with: "'")).flatMap { $0.split(separator: "'").map(String.init) }
        while words.count > 1, let first = words.first, leadIns.contains(first) || ["entao", "agora", "hey", "ei"].contains(first) { words.removeFirst() }
        return words
    }

    private static func isOfNobodyThere(_ words: [String]) -> Bool {
        let theirs: Set<String> = [
            "voce", "voces", "vc", "ele", "ela", "eles", "elas", "seu", "sua", "seus", "suas", "dele", "dela", "nos", "nosso", "nossa", "you", "your", "he", "she",
            "they", "him", "her", "his", "their", "them", "we", "us", "our", "esse", "essa", "esses", "essas", "este", "esta", "aquele", "aquela", "desse", "dessa",
            "deste", "desta", "daquele", "daquela", "disso", "isso", "this", "that", "these", "those", "it",
        ]
        return !speaksToSomebody(words) && !leansOnTheRoom(words)
            && Set(words).isDisjoint(with: theirs.union(OpenMicrophoneFilter.house).union(OpenMicrophoneFilter.family).union(OpenMicrophoneFilter.vocatives)
                .union(aroundTheHouse).union(whereTheyGo))
    }

    /// "Como foi a prova", "o que aconteceu", "a verdade", "o que houve": what somebody lived, asked of somebody who did.
    private static func tellsOfADay(_ words: [String]) -> Bool {
        let lived: Set<String> = [
            "foi", "aconteceu", "houve", "tudo", "verdade", "novidade", "novidades", "segredo", "quando", "onde", "ontem", "hoje", "amanha", "depois", "logo", "happened",
            "went", "everything", "truth", "secret", "yesterday", "today", "tomorrow", "later", "when", "where", "again",
        ]
        // "Me explica quando usar crase" is of nobody.
        let asksHow = words.count > 3 && ["quando", "onde", "when", "where"].contains(words[0]) && ["usar", "to"].contains(words[1])
        return !asksHow && !Set(words).isDisjoint(with: lived)
    }

    /// Whether `place` ("trabalho", "sabado", "the kitchen"; no accents) is one of the people there, or a day of theirs.
    public static func isAroundHere(_ place: String) -> Bool {
        let words = Set(Self.words(place))
        return !words.isDisjoint(with: OpenMicrophoneFilter.house.union(OpenMicrophoneFilter.family).union(aroundTheHouse).union(whereTheyGo))
    }

    private static let whereTheyGo: Set<String> = [
        "casa", "trabalho", "escritorio", "rua", "aula", "academia", "igreja", "praia", "festa", "fim", "semana", "segunda", "terca", "quarta", "quinta",
        "sexta", "sabado", "domingo", "manha", "tarde", "noite", "home", "work", "office", "street", "class", "gym", "church", "beach", "week", "monday",
        "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "morning", "afternoon", "evening", "night",
    ]

    // MARK: - What stands by itself

    private static func isNumber(_ word: String) -> Bool { word.first?.isNumber == true || numerals.contains(word) }

    /// "37 vezes 48", "quinze por cento de 340", "the square root of 1444": numbers and what is done with them.
    private static func isArithmetic(_ words: [String]) -> Bool {
        guard words.contains(where: isNumber) else { return false }
        for index in words.indices where index > 0 && index + 1 < words.count && isNumber(words[index - 1]) {
            if operators.contains(words[index]) {
                let next = words[index + 1]
                if isNumber(next) || (["por", "by"].contains(next) && index + 2 < words.count && isNumber(words[index + 2])) { return true }
            }
            // "Dez por cento de chance" is no sum.
            if words[index] == "por", words[index + 1] == "cento", index + 2 < words.count, ["de", "do", "da"].contains(words[index + 2]) {
                return words.dropFirst(index + 3).prefix(2).contains(where: isNumber)
            }
            if words[index] == "percent", words[index + 1] == "of" { return words.dropFirst(index + 2).prefix(2).contains(where: isNumber) }
        }
        return words.contains { ["raiz", "square", "squared", "cubed", "fatorial", "factorial", "sqrt"].contains($0) }
            || (words.contains("elevado") && words.contains(where: isNumber))
    }

    /// A sum and nothing else, units included: "15% de 200 dólares", "metade de 37", "R$ 87 mais R$ 10". "Metade de 3 é minha"
    /// says something more.
    static func isASum(_ text: String) -> Bool {
        let folded = TextNormalizer.normalize(text.replacingOccurrences(of: "%", with: " percent ").replacingOccurrences(of: "$", with: " dollars "))
        var words = TextNormalizer.words(folded).filter { !["r", "us"].contains($0) }
        if ["a", "o"].contains(words.first ?? "") { words.removeFirst() }
        func isAmount(_ rest: ArraySlice<String>) -> Bool {
            rest.contains(where: isNumber) && rest.allSatisfy { isNumber($0) || units.contains($0) || ["e", "and", "de", "a", "um", "uma", "one"].contains($0) }
        }
        guard let of = words.firstIndex(where: { ["de", "of"].contains($0) }), of > 0 else { return isSumOfAmounts(words) }
        let part = words[..<of], whole = words[(of + 1)...]
        guard isAmount(whole), !isADate(words) else { return false }
        if part.last == "percent" || part.suffix(2) == ["por", "cento"] { return part.contains(where: isNumber) }
        if part.count == 1, ["metade", "half", "dobro", "triplo"].contains(part[0]) { return true }
        // "Três quartos de 12 metros" may be rooms.
        guard part.count == 2, isNumber(part[0]) || ["um", "a", "one"].contains(part[0]) else { return false }
        return fractions.contains(part[1]) && !(["quarto", "quartos"].contains(part[1]) && !Set(whole).isDisjoint(with: ["metro", "metros"]))
    }

    /// "1/2 de 2024": the first of February.
    public static func isADate(_ words: [String]) -> Bool {
        guard words.count == 3, let year = Int(words[2]), (1900...2100).contains(year) else { return false }
        let sides = words[0].split(separator: "/").compactMap { Int($0) }
        return sides.count == 2 && (1...31).contains(sides[0]) && (1...12).contains(sides[1])
    }

    /// "5 reais mais 3 reais": amounts with a sign between them.
    private static func isSumOfAmounts(_ words: [String]) -> Bool {
        guard let sign = words.firstIndex(where: operators.contains), sign > 0 else { return false }
        return words[..<sign].contains(where: isNumber) && words[(sign + 1)...].contains(where: isNumber)
            && !Set(words).isDisjoint(with: units)
            && words.allSatisfy { isNumber($0) || units.contains($0) || operators.contains($0) || ["e", "and", "por", "by", "um", "uma", "one"].contains($0) }
    }

    private static let fractions: Set<String> = [
        "terco", "tercos", "quarto", "quartos", "quinto", "quintos", "decimo", "decimos",
        "third", "thirds", "quarter", "quarters", "fourth", "fourths", "fifth", "fifths", "tenth", "tenths",
    ]

    /// Two units and a number, or a number, a unit and a question of how many: "26 milhas em quilômetros".
    private static func isConversion(_ words: [String]) -> Bool {
        let hasNumber = words.contains(where: isNumber)
        let counts = !Set(words).isDisjoint(with: ["quantos", "quantas", "quanto", "many", "much", "converte", "converter", "convert"])
        // "Atrasa cinco minutos por dia" says how often, and asks nothing. "Cinco minutos por dia em horas" does.
        let tells = !counts && Set(words).isDisjoint(with: ["em", "in", "to", "into"])
        func isARate(_ index: Int) -> Bool { tells && index > 0 && ["por", "per", "cada"].contains(words[index - 1]) }
        let units = Set(words.indices.filter { Self.units.contains(words[$0]) && !isARate($0) }.map { words[$0] })
        return units.count >= 2 && (hasNumber || counts)
    }

    /// Whether the answer to `text` is words in some language, to use as they are: "como se diz cadê você em inglês".
    public static func asksForWords(_ text: String) -> Bool {
        let words = asked(words(text))
        return !words.isEmpty && asksForLanguage(words)
    }

    /// A word or a sentence and what to do with it in some language: "como se diz saudade em inglês", "how do you spell…".
    /// The "you" of "how do you say" is nobody.
    private static func asksForLanguage(_ words: [String]) -> Bool {
        let set = Set(words)
        guard !set.isDisjoint(with: ["diz", "fala", "escreve", "soletra", "pronuncia", "chama", "traduz", "say", "spell", "spelled", "pronounce",
                                     "pronounced", "write", "translate", "translation", "traducao", "significa", "mean", "means"]) else { return false }
        if ["como", "how"].contains(words[0]) {
            if words.starts(with: ["como", "se"]) || words.starts(with: ["how", "is"]) { return words.count > 3 }
            if words.starts(with: ["how", "do", "you"]) || words.starts(with: ["how", "do", "i"]) || words.starts(with: ["how", "would", "you"]) {
                return words.count > 4 && ["say", "spell", "pronounce", "write"].contains(words[3])
            }
        }
        return !set.isDisjoint(with: languages) && !["did", "voce", "voces", "ela", "ele"].contains(words[0])
            && (questionOpening(words) != nil || ["traduz", "translate"].contains(words[0]))
    }

    /// An order that asks for knowledge or for text: "define inflação", "give me a synonym for…", "explica…".
    private static func opensWithATask(_ words: [String]) -> Bool {
        var rest = words[...]
        if ["me", "please"].contains(rest.first ?? "") { rest = rest.dropFirst() }
        guard let verb = rest.first else { return false }
        rest = rest.dropFirst()
        if ["me", "us"].contains(rest.first ?? "") { rest = rest.dropFirst() }
        guard !rest.isEmpty else { return false }
        if ["define", "defina", "traduz", "traduza", "translate", "summarize", "summarise", "resume", "resuma", "soletra", "spell", "converte",
            "converta", "convert", "calcula", "calcule", "calculate"].contains(verb) { return true }
        let told = Set(rest)
        if ["explica", "explique", "explain", "descreve", "descreva", "describe", "compara", "compare", "list", "lista", "liste"].contains(verb) {
            return !speaksToSomebody(Array(rest)) && !leansOnTheRoom(Array(rest)) && rest.contains { !emptyWords.contains($0) }
        }
        return ["give", "da", "de", "diz", "diga", "fala", "fale", "tell", "say", "name", "read", "le", "leia", "conta"].contains(verb)
            && (!told.isDisjoint(with: factNouns) || !told.isDisjoint(with: onTheScreen)) && !speaksToSomebody(Array(rest))
    }

    /// "que horas são em Tóquio", "what's the date".
    private static func isTheTimeOrTheDate(_ words: [String]) -> Bool {
        if words.starts(with: ["que", "horas"]) { return words.count > 2 && ["sao", "e", "eram"].contains(words[2]) }
        if words.starts(with: ["que", "dia"]) { return words.count > 2 && ["e", "sera", "foi", "cai"].contains(words[2]) }
        if words.starts(with: ["what", "time", "is", "it"]) || words.starts(with: ["what", "time", "is", "in"]) { return true }
        if words.starts(with: ["what", "day", "is"]) { return true }
        return false
    }

    /// A question with no question word that states something to check: "is 221 a prime number", "o Brasil é maior que a
    /// Austrália", "existe vida em Marte".
    private static func asksIfAFact(_ words: [String], isMarked: Bool) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : ""
        let rest = words.dropFirst()
        if ["is", "are", "was", "were"].contains(first) {
            guard !["the", "that", "this", "these", "those", "there", "it", "dinner", "lunch"].contains(next) || !Set(rest).isDisjoint(with: factNouns) else {
                return rest.contains(where: isComparative)
            }
            return rest.dropFirst().contains { ["a", "an", "considered", "part", "made", "located", "bigger", "larger"].contains($0) }
                || rest.contains(where: isComparative) || !Set(rest).isDisjoint(with: factNouns)
        }
        if ["do", "does", "can", "has", "have"].contains(first) {
            return !determiners.contains(next) && rest.filter { !emptyWords.contains($0) }.count >= 2
        }
        if ["existe", "existem", "existiu", "existia"].contains(first) { return words.count > 1 }
        if words.starts(with: ["e", "verdade", "que"]) || words.starts(with: ["is", "it", "true", "that"]) { return true }
        // Portuguese does not turn the order around: only the comparison or the mark tells it from a statement.
        guard let copula = words.firstIndex(where: { ["e", "sao", "era", "foi"].contains($0) }), copula > 0, copula + 1 < words.count else { return false }
        let after = words[(copula + 1)...]
        if ["maior", "menor", "mais", "menos"].contains(after.first ?? ""), after.contains("que") { return true }
        return isMarked && (["um", "uma"].contains(after.first ?? "") || !Set(after).isDisjoint(with: factNouns))
    }

    /// "capital da França", "sinônimo de triste": the noun of a fact, and of what.
    private static func namesAFact(_ words: [String]) -> Bool {
        var rest = words[...]
        // "That recipe calls for more butter": one they both know.
        if pointing.contains(words[0]) || mine.contains(words[0]) { return false }
        if determiners.contains(rest.first ?? "") { rest = rest.dropFirst() }
        guard let noun = rest.first, factNouns.contains(noun), rest.count > 2 else { return false }
        return rest.dropFirst().prefix(2).contains { ["de", "da", "do", "dos", "das", "of", "for", "entre", "between", "em", "in"].contains($0) }
    }

    // MARK: - What leans on the people there

    /// A "you" or a "we", said or carried by the verb.
    private static func speaksToSomebody(_ words: [String]) -> Bool {
        words.indices.contains { index in
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
            if addressed.contains(word) { return true }
            if word == "a" || word == "da" || word == "pra", next == "gente" { return true }
            return isFirstPersonPlural(word)
        }
    }

    /// "vamos", "paramos", "fizemos": but "últimos" and "gramas" are none.
    private static func isFirstPersonPlural(_ word: String) -> Bool {
        guard word.count >= 5, ["amos", "emos", "imos"].contains(where: word.hasSuffix) else { return false }
        return !["ramos", "termos", "extremos", "supremos", "primos"].contains(word) && !["ximos", "nimos", "timos", "cimos", "simos", "ogramos"].contains(where: word.hasSuffix)
    }

    /// Something only the people there could tell: whose, which one, where in the house, what somebody did.
    /// `besides`: words that point at what was just answered, not at somebody who is not there.
    private static func leansOnTheRoom(_ words: [String], besides answered: Set<String> = []) -> Bool {
        for index in words.indices {
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
            if absentPeople.contains(word), !answered.contains(word) { return true }
            // "how long should I cook rice": anybody.
            if ["i", "eu"].contains(word), index > 0, ["should", "do", "can", "could", "se", "devo"].contains(words[index - 1]), index + 1 < words.count {
                continue
            }
            if mine.contains(word), !onTheScreen.contains(next) { return true }
            // "o carro" is this one; "um carro", and "a luz do sol", are any.
            if aroundTheHouse.contains(word) {
                let before = index > 0 ? words[index - 1] : ""
                if ["um", "uma", "a", "an"].contains(before), before != "a" || isEnglish(words) { continue }
                if word == "luz", ["do", "da"].contains(next) { continue }
                return true
            }
            // "a mãe de Jesus" is somebody known; "a mãe" is not.
            if kin.contains(word) {
                let isSomebodys = ["de", "do", "da", "dos", "of"].contains(next) || (index > 0 && words[index - 1].hasSuffix("'s"))
                if !isSomebodys { return true }
            }
            if ["isso", "isto", "aquilo", "aqui", "ai", "la", "here"].contains(word), index == words.count - 1 { return true }
            // Pointing at something: only a thing on the screen, or one with a name, is not in the room.
            if pointing.contains(word) {
                if next.isEmpty { return true }
                // "the city that never sleeps" points at nothing.
                if word == "that", index > 1 { continue }
                if !onTheScreen.contains(next), !factNouns.contains(next), !named.contains(next) { return true }
            }
        }
        return false
    }

    /// Who wants, who took, who is coming: one of the people there.
    private static func asksWhoIsHere(_ words: [String]) -> Bool {
        guard words.count > 1 else { return true }
        // "who on earth", "what the hell": nobody expects the answer.
        if words.dropFirst().starts(with: ["on", "earth"]) || !Set(words).isDisjoint(with: ["hell", "heck", "diabos", "raios"]) { return true }
        // How something they lived through turned out.
        if words.starts(with: ["como", "foi"]) || words.starts(with: ["como", "foram"]) { return words.contains("la") || words.count <= 4 }
        if words.starts(with: ["how", "did"]), words.last == "go" { return true }
        if ["where's", "where"].contains(words[0]), words.last == "gone" { return true }
        if ["quem", "who"].contains(words[0]) {
            return ["quer", "vai", "vem", "pegou", "deixou", "comeu", "mexeu", "esqueceu", "ligou", "falou", "chamou", "quebrou", "apagou", "topa",
                    "tomou", "bebeu", "usou", "abriu", "fechou", "guardou", "jogou", "trouxe", "sujou", "tirou", "botou", "colocou", "drank", "used",
                    "opened", "closed", "leaves", "finished", "threw", "brought",
                    "wants", "left", "took", "ate", "called", "forgot", "turned", "moved", "broke", "needs", "knows", "cares", "else"].contains(words[1])
                || (words[1] == "is" && words.last?.hasSuffix("ing") == true)
        }
        if ["quanto", "how"].contains(words[0]) {
            if words.dropFirst().contains(where: { ["ficou", "deu", "veio", "saiu", "sobrou", "devo"].contains($0) }) || words[1] == "falta" { return true }
            return ["come", "about", "was", "are"].contains(words[1])
        }
        if ["onde", "cade", "where"].contains(words[0]) {
            return words[0] == "cade" || words.contains("parar") || words.contains("deixei") || words.contains("put") || words[1] == "ta"
        }
        return false
    }

    private static func endsForAgreement(_ words: [String]) -> Bool {
        guard let last = words.last else { return false }
        if ["ne", "entendeu", "certo", "combinado", "sabe", "viu", "right", "ok", "okay", "tá", "hein", "huh"].contains(last), words.count > 1 { return true }
        let pair = Array(words.suffix(2))
        if pair == ["ta", "bom"] || pair == ["ta", "certo"] || pair == ["you", "know"] { return true }
        // "doesn't it", "aren't they".
        return pair.count == 2 && pair[0].hasSuffix("n't") && ["it", "he", "she", "they", "you", "we", "i"].contains(pair[1])
    }

    /// With no question word, talk opens with a verb about whoever listens ("quer…", "já comeu", "did…") or with what was just
    /// said ("mas…", "sério…", "de novo…").
    private static func opensLikeTalk(_ words: [String]) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : ""
        if ["did", "does", "do", "is", "are", "was", "were", "has", "have", "should", "shall", "want", "wanna", "need", "any", "anyone",
            "anybody", "seriously", "really"].contains(first) { return true }
        if ["quer", "ta", "to", "acha", "precisa", "precisava", "lembra", "sobrou", "serio", "alguem", "sera", "isso", "nao", "ja", "leu", "viu",
            "posso", "cade", "combinado"].contains(first) {
            // "não pare", "não abre": an order.
            return first != "nao" || next == "acha" || !CalledByName.imperatives.contains(next)
        }
        // "vai querer café", but "vai chover amanhã".
        if first == "vai", next.hasSuffix("r") { return !["chover", "nevar", "ventar", "ter", "fazer"].contains(next) && !CalledByName.imperatives.contains(next) }
        if first == "de", next == "novo" { return words.count > 2 }
        // "pode pegar um copo": a favour the assistant has no hands for.
        if ["pode", "consegue", "da", "can", "could"].contains(first) {
            let verb = ["da", "can", "could"].contains(first) && words.count > 2 ? words[2] : next
            return !CalledByName.imperatives.contains(verb)
        }
        return false
    }

    // MARK: - How it opens

    /// How many words open the question: "quantos", "o que", "a que", "em que ano", "what", "in what year". Nil when none does.
    private static func questionOpening(_ words: [String]) -> Int? {
        var index = 0
        if words.count > 2, prepositions.contains(words[0]) { index = 1 }
        let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
        if ["qual", "quais", "quanto", "quanta", "quantos", "quantas", "quem", "quando", "onde", "como", "que", "cade", "what", "what's", "whats", "who",
            "who's", "when", "when's", "where", "where's", "why", "how", "how's", "which", "whose"].contains(word) { return index + 1 }
        if word == "o" || word == "por", next == "que" { return index + 2 }
        return word == "porque" ? index + 1 : nil
    }

    /// The question inside a polite one.
    private static func asked(_ words: [String]) -> [String] {
        for opening in politeOpenings where words.starts(with: opening) && words.count > opening.count + 1 {
            let rest = Array(words.dropFirst(opening.count))
            if questionOpening(rest) != nil || ["se", "if"].contains(rest[0]) { return rest[0] == "se" || rest[0] == "if" ? Array(rest.dropFirst()) : rest }
            // "can you explain the error": the order inside.
            if ["you", "pode", "consegue"].contains(opening.last), CalledByName.imperatives.contains(rest[0]) { return rest }
        }
        return words
    }

    private static let politeOpenings: [[String]] = [
        ["voce", "sabe", "me", "dizer"], ["voce", "sabe", "dizer"], ["voce", "sabe"], ["sabe", "me", "dizer"], ["sabe", "dizer"], ["sabe"],
        ["voce", "pode", "me", "dizer"], ["pode", "me", "dizer"], ["pode", "me", "explicar"], ["consegue", "me", "dizer"], ["me", "diz"],
        ["me", "diga"], ["me", "fala"], ["me", "explica"], ["queria", "saber"], ["quero", "saber"], ["gostaria", "de", "saber"],
        ["eu", "queria", "saber"], ["eu", "quero", "saber"], ["sera", "que"], ["voce", "pode"], ["voce", "consegue"], ["pode"],
        ["can", "you", "tell", "me"], ["could", "you", "tell", "me"], ["do", "you", "know"], ["tell", "me"], ["i", "want", "to", "know"],
        ["i", "wonder"], ["i'm", "wondering"], ["can", "you"], ["could", "you"], ["would", "you"],
    ]

    private static func isEnglish(_ words: [String]) -> Bool {
        !Set(words).isDisjoint(with: ["what", "what's", "how", "why", "who", "when", "where", "which", "is", "are", "does", "do", "can", "the", "of", "in"])
    }

    private static func isComparative(_ word: String) -> Bool { word == "than" }

    /// Words in lowercase, without accents, an apostrophe or a decimal mark kept inside.
    private static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\u{2019}", with: "'")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" && $0 != "+" && $0 != "*" && $0 != "×" && $0 != "÷" && $0 != "/" && $0 != "%" })
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: ["'"]) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Words

    private static let leadIns: Set<String> = [
        "agora", "entao", "mas", "e", "ai", "ah", "ok", "bom", "oi", "ei", "now", "so", "and", "but", "hey", "okay", "well", "wait", "then", "afinal",
        "olha", "escuta", "sim", "tipo", "uh", "hm",
    ]
    private static let prepositions: Set<String> = [
        "a", "em", "de", "por", "para", "pra", "com", "ate", "desde", "sobre", "in", "at", "on", "from", "for", "to", "with", "until", "since", "about", "no", "na",
    ]
    private static let determiners: Set<String> = [
        "o", "os", "as", "a", "um", "uma", "the", "this", "that", "these", "those", "my", "your", "our", "his", "her", "their", "it", "he", "she", "they",
        "i", "there", "anyone", "anybody", "someone", "somebody", "everyone", "everybody", "an",
    ]
    private static let addressed: Set<String> = [
        "voce", "voces", "vc", "vcs", "ce", "ces", "tu", "te", "ti", "teu", "tua", "teus", "tuas", "contigo", "nos", "nosso", "nossa", "nossos",
        "nossas", "conosco", "you", "your", "yours", "yourself", "you're", "you've", "you'd", "you'll", "we", "we're", "we've", "we'll", "our",
        "ours", "us", "let's", "ya", "y'all",
    ]
    private static let absentPeople: Set<String> = [
        "ele", "ela", "eles", "elas", "dele", "dela", "deles", "delas", "alguem", "ninguem", "he", "she", "they", "him", "her", "his", "them",
        "their", "he's", "she's", "they're", "someone", "somebody", "anyone", "anybody", "everyone", "everybody", "nobody", "pessoal", "galera", "guys",
    ]
    private static let mine: Set<String> = ["eu", "meu", "minha", "meus", "minhas", "my", "mine", "me", "mim", "i"]
    private static let pointing: Set<String> = [
        "this", "that", "these", "those", "esse", "essa", "esses", "essas", "este", "estes", "estas", "aquele", "aquela", "aqueles", "aquelas",
        "desse", "dessa", "deste", "nesse", "nessa", "neste", "nesta", "daquele", "daquela", "naquele", "naquela",
    ]
    /// Things known by a name, or stretches of time: pointing at one is not pointing at the room.
    private static let named: Set<String> = [
        "filme", "musica", "livro", "serie", "ator", "atriz", "cantor", "cantora", "banda", "jogo", "movie", "film", "song", "book", "show", "actor",
        "singer", "band", "game", "ano", "momento", "seculo", "year", "moment", "century",
    ]
    private static let kin: Set<String> = [
        "mae", "pai", "irmao", "irma", "filho", "filha", "filhos", "tio", "tia", "avo", "primo", "prima", "marido", "esposa", "namorado", "namorada",
        "criancas", "vizinho", "vizinha", "chefe", "mom", "mum", "dad", "brother", "sister", "son", "daughter", "kids", "grandma", "grandpa",
        "husband", "wife", "boyfriend", "girlfriend", "neighbor", "neighbors", "neighbour", "boss", "uncle", "aunt", "cousin",
    ]
    /// What a home, a day or a shared plan is made of: asked about, it is this one.
    private static let aroundTheHouse: Set<String> = [
        "porta", "chave", "chaves", "controle", "louca", "roupa", "geladeira", "lixo", "conta", "contas", "carro", "sofa", "cozinha", "banheiro",
        "quarto", "sala", "garagem", "toalha", "jantar", "almoco", "janta", "festa", "reuniao", "churrasco", "aula", "consulta", "encanador",
        "cachorro", "gato", "barulho", "cheiro", "aluguel", "mercado", "entrega", "encomenda", "luz", "televisao", "tv",
        "door", "keys", "key", "remote", "dishes", "dishwasher", "laundry", "fridge", "trash", "garbage", "car", "couch", "kitchen", "bathroom",
        "bedroom", "garage", "dinner", "lunch", "breakfast", "party", "meeting", "appointment", "plumber", "dog", "cat", "noise", "smell", "rent",
        "groceries", "delivery", "package", "lights", "leftovers", "milk", "weekend", "tonight", "shoes", "glasses", "jacket", "charger", "umbrella",
    ]
    /// What the screen shows: the assistant is who can read it.
    private static let onTheScreen: Set<String> = [
        "tela", "pagina", "grafico", "paragrafo", "texto", "tabela", "planilha", "artigo", "site", "documento", "e-mail", "email", "emails",
        "mensagem", "erro", "codigo", "imagem", "arquivo", "aba", "botao", "slide", "pdf", "link", "screen", "page", "chart", "graph",
        "paragraph", "text", "table", "spreadsheet", "article", "website", "document", "message", "error", "code", "image", "file", "tab",
        "button", "webpage", "diagram", "diagrama", "apresentacao", "presentation", "screenshot", "app", "aplicativo", "window",
    ]
    /// What a fact is about: a noun only used to ask for one.
    private static let factNouns: Set<String> = [
        "capital", "populacao", "sinonimo", "sinonimos", "antonimo", "antonimos", "significado", "definicao", "traducao", "diferenca", "plural",
        "formula", "raiz", "area", "altura", "distancia", "moeda", "presidente", "idioma", "planeta", "pais", "cidade", "oceano", "elemento",
        "metal", "fruta", "mamifero", "vogal", "population", "synonym", "synonyms", "antonym", "antonyms", "meaning", "definition", "translation",
        "difference", "root", "height", "distance", "currency", "president", "language", "planet", "country", "city", "ocean", "element",
        "mammal", "fruit", "vegetable", "number", "prime", "word", "word's", "palavra", "numero", "resumo", "summary", "earth", "sun", "moon",
        "terra", "sol", "lua", "continent", "continente", "example", "exemplo", "fact", "curiosidade", "receita", "recipe",
    ]
    private static let languages: Set<String> = [
        "ingles", "portugues", "espanhol", "frances", "alemao", "italiano", "japones", "chines", "coreano", "russo", "arabe", "latim", "grego",
        "hebraico", "holandes", "sueco", "turco", "polones", "libras", "english", "portuguese", "spanish", "french", "german", "italian", "japanese", "chinese",
        "mandarin", "korean", "russian", "arabic", "latin", "greek", "hebrew", "dutch", "swedish", "turkish", "polish", "hindi",
    ]
    /// Words that leave a question without a subject of its own when nothing else is in it.
    private static let emptyWords: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "e", "sao", "era", "eram", "foi", "foram", "ser", "esta", "estao", "ta", "tao", "tem", "de",
        "do", "da", "dos", "das", "em", "no", "na", "que", "isso", "isto", "aquilo", "assim", "mesmo", "agora", "hoje", "ontem", "amanha", "aqui",
        "ai", "la", "ali", "mais", "menos", "tudo", "nada", "coisa", "coisas", "jeito", "vez", "hora", "horas", "aconteceu", "acontecendo", "houve", "rolou",
        "rolando", "fazer", "faz", "fez", "feito", "deu", "dar", "vai", "vem", "foi", "ja", "ainda", "entao", "depois", "antes", "se", "por", "pra", "para",
        "com", "sem", "outro", "outra", "mas", "nao", "sim", "culpa", "problema", "graca", "importa", "adianta", "motivo",
        "the", "an", "is", "are", "was", "were", "be", "been", "it", "it's", "this", "that", "that's", "these", "those", "do", "does", "did", "done",
        "of", "in", "on", "at", "to", "for", "and", "or", "not", "so", "then", "now", "here", "there", "going", "happened", "happening", "happens", "up",
        "wrong", "next", "else", "mean", "matter", "thing", "things", "stuff", "with", "about", "has", "have", "had", "will", "would", "can", "could",
        "should", "come", "again", "all", "day", "today", "tomorrow", "yesterday", "way", "point", "problem", "deal", "look", "taking", "long", "much", "many",
        "one", "ones", "time", "worth", "supposed", "even", "just", "like", "ever", "get", "got", "gonna",
    ]
    private static let operators: Set<String> = [
        "vezes", "mais", "menos", "dividido", "dividida", "sobre", "times", "plus", "minus", "divided", "over", "x", "+", "-", "*", "/", "×", "÷", "multiplicado",
        "multiplied",
    ]
    private static let numerals: Set<String> = [
        "zero", "dois", "duas", "tres", "quatro", "cinco", "seis", "sete", "oito", "nove", "dez", "onze", "doze", "treze", "quatorze", "catorze",
        "quinze", "dezesseis", "dezessete", "dezoito", "dezenove", "vinte", "trinta", "quarenta", "cinquenta", "sessenta", "setenta", "oitenta",
        "noventa", "cem", "cento", "duzentos", "trezentos", "quatrocentos", "quinhentos", "mil", "milhao", "milhoes", "meia", "two", "three", "four", "five",
        "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
        "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million",
    ]
    private static let units: Set<String> = [
        "metro", "metros", "quilometro", "quilometros", "km", "centimetro", "centimetros", "cm", "milimetros", "mm", "milha", "milhas", "pe", "pes",
        "polegada", "polegadas", "jarda", "jardas", "litro", "litros", "mililitro", "mililitros", "ml", "xicara", "xicaras", "colher", "colheres",
        "grama", "gramas", "quilo", "quilos", "kg", "libra", "libras", "onca", "oncas", "tonelada", "toneladas", "celsius", "fahrenheit", "kelvin", "graus", "segundo", "segundos", "minuto", "minutos",
        "dia", "dias", "semanas", "ano", "anos", "seculo", "real", "reais", "dolar", "dolares", "euro", "euros", "bytes", "megabytes", "gigabyte",
        "meter", "meters", "kilometer", "kilometers", "centimeters", "mile", "miles", "foot", "feet", "inch", "inches", "yard", "yards", "liter",
        "liters", "milliliters", "cup", "cups", "tablespoon", "tablespoons", "teaspoon", "teaspoons", "ounce", "ounces", "gram", "grams", "kilo", "kilos", "pound",
        "pounds", "ton", "tons", "gallon", "gallons", "pint", "pints", "degrees", "seconds", "minutes", "hours", "days", "weeks", "year", "years", "century",
        "dollar", "dollars", "acre", "acres", "hectare", "hectares",
    ]
}
