import Foundation

/// Whether words heard with no name, by a microphone left open in a silent room, are for the assistant.
///
/// The people there also give each other orders and ask each other questions, with the same verbs ("fecha a porta", "liga
/// pro seu pai"). What tells them apart is what is asked for: the assistant has no hands, no house and no family, and
/// works on what is on a screen. Closed classes of words, never sentences.
public enum OpenMicrophoneFilter {
    /// `route`: what the local grammar makes of the words.
    public static func isForTheAssistant(_ text: String, route: FastPathRoute) -> Bool {
        if dictatesAComment(text) { return true }
        // "Rola para baixo não" is judged as "não rola para baixo".
        if DeniedOrder.endsInNo(text), let denied = FastPathEngine().withTheNoFirst(text) { return isForTheAssistant(denied, route: route) }
        // "Ó, abre o YouTube", "Resumo que está escrito aqui na tela": judged as what was asked, as the grammar read it.
        let said = SaidRequest.reading(text, called: false)
        // "Abriu notas", "Vai para a terceira água": the command it was heard for, which the grammar found.
        let text = said.map { $0.isCertain || route == .local ? $0.text : text } ?? (route == .local ? HeardOrder.reading(text, inABrowser: { true })?.text : nil) ?? text
        var words = CalledByName.words(text)
        // "não, a outra janela" corrects; "não acha que…" asks.
        if words.count > 1, ["nao", "no"].contains(words[0]), text.dropFirst(words[0].count).first == "," { words.removeFirst() }
        while let first = words.first, words.count > 1, leadIns.contains(first) { words.removeFirst() }
        guard let first = words.first else { return false }
        // "Quanto mais cedo melhor" is a saying, not a question.
        if words.starts(with: ["quanto", "mais"]) { return false }
        // Something to repeat makes it local; without it, "de novo" is part of a talk.
        if FollowUpRequest.opensAsRepeat(words) { return route == .local || isAChangeOfSize(words) }
        // "Write it down, you forgot the last time": what comes after is not what to write.
        if words.dropFirst().starts(with: ["it", "down"]), addressesSomebody(words) { return false }
        // "toma nota que a reunião mudou", but "anota o placar do jogo?" asks somebody.
        if let note = NoteRequest.reading(text) { return note != .forSomebody && !isForFamily(Array(words.prefix(3))) }
        if StandaloneQuestion.isASum(text) { return true }
        if asksToBeReminded(words) || SearchSites.isASearchOrder(words.joined(separator: " ")) { return true }
        let searchesSomewhere = SearchSites.searchesSomewhere(text)
        if !searchesSomewhere, SearchSites.isAStudy(text) { return false }
        let reading = StandaloneQuestion.reading(words.joined(separator: " ") + (text.hasSuffix("?") ? "?" : ""))
        if reading == .forTheAssistant { return true }
        let isDictation = dictating.contains(first)
        // "Faça um poema maior", "encurta esse parágrafo": nobody there is asked for it, unless they are named.
        if !isDictation, WritingRequest.read(words, afterText: false, asks: text.hasSuffix("?"))?.namesText == true {
            return !isSaidToSomebody(words, in: text)
        }
        // What is written or sent may say anything, and the rest of any other order tells whom it is for.
        if !isDictation, !Subject(of: [text]).isAMessage {
            if LongerSentence.goesOnWithSomebodyThere(text) { return false }
            // "Pick up some batteries on the way home, the smoke alarm keeps chirping": what is asked for is in the clause that asks.
            if route != .local, let order = LongerSentence.orderBeforeARemark(text), isForSomebody(order, in: order.joined(separator: " "), searchesSomewhere: false, opensAnApp: false) { return false }
            // "Muda o canal, eu não aguento mais isso": nothing says it is of a screen, and right after a request the model tells (`mayGoOn`).
            if LongerSentence.leavesDoubt(text, isKnown: route != .ignore) { return false }
        }
        // What is dictated may say anything: "escreve que eu te ligo depois". "Escreve pra sua mãe" says who does it.
        let isTheirs = isDictation ? isForFamily(whomItIsFor(words)) || NoteRequest.isOnPaper(words)
            : isForSomebody(words, in: text, searchesSomewhere: searchesSomewhere, opensAnApp: route == .local && endsWithAName(text))
        if isTheirs { return false }
        if searchesSomewhere { return true }
        if reading == .forSomebodyElse, !isDictation, !isAnOrderOnScreen(words) { return route == .local }
        // "Chega de tela cheia", "olha, não fecha a aba": said to whoever is there.
        if DeniedOrder.isEnoughOf(words) || route == .ignore && DeniedOrder.deniesAnOrder(text) { return false }
        return route != .ignore || isAnOrderOnScreen(words) || isAChangeOfSize(words)
    }

    /// "Comenta nesse post: você arrasou": the words after the item are for whoever reads the comment, and say nothing of who hears
    /// the request. The item has to be clear: "comenta: …" may be said to anybody, and "comenta nesse post, gente" is.
    private static func dictatesAComment(_ text: String) -> Bool {
        guard let comment = ItemRequest.read(text), let dictated = comment.text, comment.thing != .item else { return false }
        if case let .of(owner) = comment.which, isForFamily(owner) { return false }
        return !CalledByName.words(dictated).allSatisfy(calling.contains)
    }
    private static let calling: Set<String> = vocatives.union([
        "voce", "voces", "vc", "tu", "you", "all", "everybody", "everyone", "meu", "minha", "meus", "minhas", "my", "tambem", "too",
    ])

    /// An order the assistant is asked for. A verb that also only calls for attention, or that hands work to somebody, needs
    /// a thing of the screen.
    private static func isAnOrderOnScreen(_ words: [String]) -> Bool {
        if CalledByName.isAPageOrder(words) || CalledByName.gives(words) { return true }
        // "Sign here for me", "log the hours".
        if ["sign", "log"].contains(words[0]) { return words.dropFirst().contains(where: ["in", "out", "into", "up", "off"].contains) }
        guard words.count > 1, CalledByName.imperatives.contains(words[0]), !onlyTells(words) else { return false }
        // A form is filled; a glass is too.
        let namesTheScreen = words.dropFirst().contains(where: isOfAPage) || words[0] == "fill" && namesAPage(Array(words.dropFirst()))
        if CalledByName.opensWithAnOrder(words.joined(separator: " ")) { return namesTheScreen || !withHands.contains(words[0]) }
        return namesTheScreen
    }

    /// "Faz dias que…", "faz uns dois anos", "faz sentido": nobody is asked for anything.
    private static func onlyTells(_ words: [String]) -> Bool {
        guard words[0] == "faz", !words.contains(where: isOfAPage) else { return false }
        let told = TextNormalizer.words(TextNormalizer.normalizeNumberWords(words.dropFirst().joined(separator: " ")))
            .first { $0.first?.isNumber != true && !["um", "uma", "uns", "umas", "mais", "de", "quase", "muito", "muitos"].contains($0) }
        return ["tempo", "minutos", "hora", "horas", "dia", "dias", "semana", "semanas", "mes", "meses", "ano", "anos", "sentido", "parte", "falta", "diferenca"].contains(told)
    }

    /// "Me lembra de ligar para o banco amanhã": what is to be done, and "me" first. "Me lembra a escola" and "ela me lembra de
    /// ligar" tell. "De te ligar" is for somebody there.
    private static func asksToBeReminded(_ words: [String]) -> Bool {
        let rest = words.dropFirst(3)
        guard words.count > 3, words[0] == "me", ["lembra", "lembre"].contains(words[1]), words[2] == "de", let verb = rest.first else { return false }
        return isToBeDone(verb) && !addressesSomebody(Array(rest))
    }

    private static func isToBeDone(_ word: String) -> Bool {
        if word.count <= 3 { return ["ir", "ver", "ler", "dar", "por", "ser", "ter", "rir"].contains(word) }
        return ["ar", "er", "ir", "por"].contains(where: word.hasSuffix) && !endsLikeAVerb.contains(word) && !SaidRequest.notInfinitive.contains(word)
    }
    /// "Me lembra de um lugar": what people are reminded of, and only ends like something to do.
    private static let endsLikeAVerb: Set<String> = [
        "lugar", "mulher", "colher", "celular", "acucar", "altar", "colar", "pilar", "dolar", "popular", "familiar", "particular", "regular", "escolar",
        "vapor", "calcanhar", "luar", "solar", "polar", "jaguar", "hangar", "avatar", "radar", "bazar", "polegar", "exemplar", "titular", "poder", "prazer",
        "jantar", "lazer",
    ]

    /// Whether something in it is found on a screen and nowhere else. A sound may be of the street, a photo of the wall, and a
    /// window of the bedroom.
    private static func isOfTheScreenOnly(_ words: [String]) -> Bool {
        var things = screenThings.subtracting(["som", "sound", "volume", "foto", "fotos", "photo", "photos"])
        if let last = words.last, house.contains(last) { things.subtract(windows) }
        return !things.isDisjoint(with: words)
    }

    /// Whether the last word is written as a name is. One all in capitals says nothing: "a TV".
    private static func endsWithAName(_ text: String) -> Bool {
        let words = text.split { !$0.isLetter && !$0.isNumber }
        guard words.count > 1, let last = words.last, last.first?.isUppercase == true else { return false }
        return last.contains(where: \.isLowercase)
    }

    /// "um pouco menor a fonte", "mais claro", "bigger".
    private static func isAChangeOfSize(_ words: [String]) -> Bool {
        let rest = words.drop { ["um", "uma", "pouco", "bem", "so", "a", "little", "bit", "much", "mais", "menos", "more", "less"].contains($0) }
        guard let first = rest.first, words.count <= 6 else { return false }
        return ["maior", "menor", "claro", "escuro", "curto", "curta", "longo", "longa", "formal", "simples", "alto", "baixo", "bigger", "smaller",
                "larger", "shorter", "longer", "brighter", "darker", "louder", "quieter", "formal", "simpler"].contains(first)
            && rest.dropFirst().allSatisfy { ["a", "o", "as", "os", "the", "than", "que", "isso", "that"].contains($0) || screenThings.contains($0) }
    }

    /// Whether `word` is found on a screen and hardly anywhere else.
    static func isOfAPage(_ word: String) -> Bool { screenThings.contains(word) || pageThings.contains(word) }

    /// The same for a whole sentence whose verb already is one of a page: there a "canal" or a "filtro" is one too. The last
    /// word may say it is of the house: "reabre a janela do quarto".
    static func namesAPage(_ words: [String]) -> Bool {
        let isAtHome = words.last.map { house.contains($0) || outside.contains($0) } == true
        // "Recolhe tudo do chão".
        return words.contains { $0 != "tudo" && (isOfAPage($0) || maybeOfAPage.contains($0)) && !(isAtHome && windows.contains($0)) }
    }
    private static let windows: Set<String> = ["janela", "janelas", "window", "windows"]
    /// "Fecha a janela do quarto", "open the bedroom window", wherever it is in the sentence, and not "procura o preço da janela do quarto".
    private static func hasAWindowOfTheHouse(_ words: [String]) -> Bool {
        !windowVerbs.isDisjoint(with: words) && words.indices.contains { index in
            guard windows.contains(words[index]) else { return false }
            return index > 0 && rooms.contains(words[index - 1]) || index + 2 < words.count && ["do", "da"].contains(words[index + 1]) && rooms.contains(words[index + 2])
        }
    }
    private static let windowVerbs = ActionVerbs.forms(["abrir", "fechar", "reabrir", "trancar", "encostar", "limpar"]).union(["open", "close", "shut", "reopen", "lock", "clean"])
    private static let rooms: Set<String> = ["quarto", "cozinha", "banheiro", "sala", "garagem", "carro", "bedroom", "kitchen", "bathroom", "garage", "car"]

    // MARK: - What the screen has to say

    /// The words that may be the name of something in the window in front, of a sentence the rule refused; nil when it is not
    /// worth reading the screen for them. `isPointed`: an order to click or open comes before them, so part of a name is
    /// enough; with none, they have to be the whole of it.
    ///
    /// Closing, taking and the like are left out: a door is closed too. What is of the house does not count as a name after an
    /// order that is also given in it ("abre a porta", with a shop of doors on the screen).
    public static func mayBeNamed(_ text: String) -> (words: String, isPointed: Bool)? {
        var words = CalledByName.words(text)
        while let first = words.first, words.count > 1, leadIns.contains(first) { words.removeFirst() }
        guard let first = words.first, words.count <= longestNaming, !text.contains("?"), !hasACommaBeforeTheLastWord(text) || !vocatives.contains(words[words.count - 1])
        else { return nil }
        let isClick = clicking.contains(first)
        let isPointed = isClick || words.count > 1 && opening.contains(first) || words.count > 2 && into.contains(words[1]) && soundsLikeAClick(first)
        let named = isPointed ? Array(words.dropFirst()) : words
        guard !named.isEmpty else { return nil }
        if !isClick {
            let isOfTheRoom = named.allSatisfy { house.contains($0) || family.contains($0) || outside.contains($0) || vocatives.contains($0) || naming.contains($0) || passing.contains($0) }
            if isOfTheRoom || bodily.contains(first) || isForFamily(words) || addressesSomebody(words) { return nil }
        }
        // Deleting, sending or leaving is only done when it is ordered: the words of a button are also words of a talk.
        if !isPointed, let verb = named.first, consequences.contains(verb) { return nil }
        return (named.joined(separator: " "), isPointed)
    }

    /// "Flique em seguir", "liga em assinar o plano": "clica" heard wrong. Only what is written in front makes it one, by its
    /// whole name when that is a single word.
    /// "Fica em casa" is a little further.
    private static func soundsLikeAClick(_ word: String) -> Bool {
        let key = Sound.key(word)
        return clicks.contains { Sound.distance(key, $0) <= 0.25 }
    }
    private static let clicks = ["clica", "clique", "click"].map(Sound.key)
    /// "Clica e assinar": the "em" written as it sounds.
    private static let into: Set<String> = ["em", "e", "no", "na", "nesse", "nessa", "on"]

    private static let longestNaming = 9
    private static let clicking: Set<String> = ActionVerbs.forms(["clicar", "selecionar", "marcar", "desmarcar", "pressionar", "apertar"]).union(["click", "press", "select", "tap", "hit"])
    private static let opening: Set<String> = ActionVerbs.forms(["abrir", "entrar", "acessar", "mostrar", "escolher"])
        .union(["vai", "va", "open", "enter", "show", "choose", "pick", "go"])
    /// "Entra logo", "abre agora": when and how, and no name.
    private static let passing: Set<String> = [
        "logo", "agora", "ja", "cedo", "tarde", "hoje", "amanha", "depois", "direito", "devagar", "rapido", "la", "ai", "ali", "aqui", "mais", "isso", "tudo", "embora", "in", "out",
        "up", "down", "on", "now", "here", "there", "it", "home", "away", "ahead",
    ]
    private static let consequences = SaidRequest.withConsequence.subtracting(ActionVerbs.pay)

    /// Whether an order sends, publishes or deletes ("envia a mensagem"): the button that does it goes by the same verb.
    public static func hasAConsequence(_ order: String) -> Bool { verb(of: order).map(consequences.contains) == true }

    /// Whether `button` is what the one that does the order would be called: "Enviar", for "envie a mensagem".
    public static func isAsked(by order: String, button: String) -> Bool {
        guard let verb = verb(of: order), let first = CalledByName.words(button).first else { return false }
        return first == verb || ActionVerbs.forms([first]).contains(verb)
    }

    private static func verb(of order: String) -> String? {
        let words = CalledByName.words(order)
        return words.first { !leadIns.contains($0) } ?? words.first
    }

    // MARK: - Clearly for somebody in the room

    /// What the last exchanges were about, for the words that go on with them.
    public struct Subject: Hashable, Sendable {
        /// A message or an e-mail: "avisa ela que…" may be for who reads it.
        public var isAMessage: Bool
        /// Things of a house: a shopping list, what has to be fixed.
        public var isTheHouse: Bool

        public init(isAMessage: Bool = false, isTheHouse: Bool = false) { (self.isAMessage, self.isTheHouse) = (isAMessage, isTheHouse) }

        /// `texts`: what was said, answered and done.
        public init(of texts: [String]) {
            let said = texts.map(CalledByName.words)
            isAMessage = said.contains { $0.first { !leadIns.contains($0) } == "text" || !messaging.isDisjoint(with: $0) }
            isTheHouse = said.contains { !house.isDisjoint(with: $0) }
        }
    }

    /// Whether words refused above are clearly for somebody in the room: they call a person, say "you", or are about the family,
    /// the house or the body. Only that: "Alinha à direita." and "Qual é o mais novo?" do not say whom they are for, and may go on
    /// with what was just done.
    public static func isForTheRoom(_ text: String, after subject: Subject) -> Bool {
        // "Avisa ela que eu já cheguei e vem jantar" is what to write, after a message.
        if callsBetweenCommas(text) || !(subject.isAMessage && passesOn(text)) && LongerSentence.goesOnWithSomebodyThere(text) { return true }
        var words = CalledByName.words(text)
        while let first = words.first, words.count > 1, leadIns.contains(first) || ["nao", "no", "sim", "yes", "isso"].contains(first) { words.removeFirst() }
        guard let first = words.first else { return false }
        if words.count == 1, vocatives.contains(first) || family.contains(first) { return true }
        if telling.contains(first) {
            let told = words.dropFirst().first { !["pra", "para", "pro", "com", "ao", "a", "o", "to"].contains($0) } ?? ""
            // After a message it is what to write, and that may be about anything: "avisa ela que o almoço esfriou".
            if subject.isAMessage { return yours.contains(told) }
            if ["ele", "ela", "eles", "elas", "him", "her", "them", "everyone", "everybody"].contains(told) || family.contains(told) { return true }
        }
        // "Manda pro pai também": who a message is for.
        let isWrittenTo = subject.isAMessage && words.count > 1 && ["pra", "pro", "para", "da", "do", "to", "from"].contains(words[words.count - 2])
        let relatives = subject.isAMessage ? yours : yours.union(["o", "a", "os", "as", "the", "pro", "pra", "ao", "meu", "minha", "meus", "minhas", "my", "nosso", "nossa", "our"])
        if zip(words, words.dropFirst()).contains(where: { relatives.contains($0) && family.contains($1) }) { return true }
        // "Do you know a shorter word for it?", "você conhece outro?": anybody may be asked for one of a kind.
        let isAsked = addressesSomebody(words) && !StandaloneQuestion.asksForOneOfAKind(words)
        if !isWrittenTo && endsCallingSomebody(words, in: text) || isAsked || speaksOfUs(words) || asksToBeFollowed(words) { return true }
        if opensByDegrees(words) || onlyTells(words) { return true }
        // "Querem suco?": what is offered to who is there.
        if words.count > 1, ["quer", "querem", "want", "wanna"].contains(first), words[1] != "dizer", text.hasSuffix("?") { return true }
        // "Reabre a janela do quarto" has a window of the house.
        let isAtHome = words.last.map(house.contains) == true || hasAWindowOfTheHouse(words)
        if words.contains(where: { $0 != "tudo" && isOfAPage($0) && !(isAtHome && windows.contains($0)) }) { return false }
        // "Vai buscar", "go get": somebody is sent. "Vai nevar?" and "go further" send nobody.
        if let next = words.dropFirst().first {
            if first == "go", ["get", "ask", "wash", "play", "outside", "upstairs", "downstairs", "home"].contains(next) { return true }
            if ["vai", "va"].contains(first), next == "buscar" || next.count > 2 && next.hasSuffix("r") && !CalledByName.imperatives.contains(next),
               !["chover", "nevar", "ventar", "ter", "fazer"].contains(next) { return true }
        }
        return ofTheBody.contains(first) || !bodyParts.isDisjoint(with: words) || zip(words, words.dropFirst()).contains { $0 == "com" && felt.contains($1) }
            || CommandGrammar.goesHome(words) || !subject.isTheHouse && namesTheHouse(words)
    }

    /// "Avisa que eu já saí", "tell her it's ready": something to say to somebody else.
    public static func passesOn(_ text: String) -> Bool { CalledByName.words(text).first { !leadIns.contains($0) }.map(telling.contains) == true }

    /// "Tchau, gente, boa noite", "valeu, mano, até amanhã". "Bem, …" only starts to talk, and the last one is `endsCallingSomebody`.
    private static func callsBetweenCommas(_ text: String) -> Bool {
        text.split(separator: ",").dropLast().contains { piece in
            let words = CalledByName.words(String(piece))
            return words.count == 1 && words[0] != "bem" && (vocatives.contains(words[0]) || family.contains(words[0]))
        }
    }

    /// Not when it says how to get somewhere, what goes in the calendar, or where a file is thrown.
    private static func namesTheHouse(_ words: [String]) -> Bool {
        words.indices.contains { index in
            let word = words[index], before = index > 0 ? words[index - 1] : ""
            // The one of the television is just "o controle"; "o controle de volume" and "remote access" are others.
            if ["controle", "remote"].contains(word), index + 1 == words.count, ["o", "the"].contains(before) { return true }
            guard house.contains(word) else { return ["casa", "home"].contains(word) && ["em", "pra", "para", "at"].contains(before) }
            // "Sete e meia", "meia hora".
            if word == "meia", before == "e" || index + 1 < words.count && words[index + 1] == "hora" { return false }
            if ["carro", "onibus", "car", "bus"].contains(word), ["de", "by"].contains(before) { return false }
            if meals.contains(word), !scheduling.isDisjoint(with: words[..<index]) { return false }
            // "Move pro lixo", "drag it to the trash", but "leva o lixo".
            if ["lixo", "trash"].contains(word) { return !(["no", "pro", "ao", "to"].contains(before) || before == "the" && index > 1 && ["in", "to"].contains(words[index - 2])) }
            return true
        }
    }

    /// "Vamos", "a gente", "we": who speaks and who listens. "Vamos pro próximo" may be said to the assistant.
    private static func speaksOfUs(_ words: [String]) -> Bool {
        words.indices.contains { index in
            switch words[index] {
            case "vamos", "bora": index + 1 == words.count || !["pro", "pra", "para", "ao"].contains(words[index + 1])
            case "gente": index > 0 && words[index - 1] == "a"
            default: ["we", "we're", "we'll", "we've"].contains(words[index])
            }
        }
    }

    private static let yours: Set<String> = ["seu", "sua", "seus", "suas", "teu", "tua", "teus", "tuas", "your"]
    private static let telling: Set<String> = [
        "pergunta", "pergunte", "fala", "fale", "diz", "diga", "pede", "peca", "avisa", "avise", "chama", "chame", "conta", "conte", "tell", "ask", "remind", "call",
    ]
    private static let messaging: Set<String> = [
        "mensagem", "mensagens", "conversa", "conversas", "recado", "e-mail", "e-mails", "email", "emails", "mail", "gmail", "outlook", "whatsapp", "telegram", "messenger",
        "message", "messages", "chat", "responde", "responda", "reply", "encaminha", "encaminhe", "forward", "manda", "mande", "envia", "envie", "send",
    ]
    /// What only a body does: things on a page are also held, picked, set and cleaned.
    static let ofTheBody: Set<String> = [
        "senta", "sente", "sentem", "levanta", "levante", "vem", "venha", "come", "coma", "bebe", "beba", "corre", "corra", "dorme", "durma", "acalma", "lava", "lave",
        "veste", "abraca", "sit", "stand", "eat", "drink", "hurry", "wash", "calm", "feed", "sleep", "wear",
    ]
    private static let bodyParts: Set<String> = [
        "mao", "maos", "braco", "bracos", "perna", "pernas", "cabeca", "ombro", "ombros", "dente", "dentes", "cabelo", "nariz", "barriga", "joelho",
        "arm", "arms", "leg", "legs", "shoulder", "shoulders", "teeth", "hair", "nose", "belly", "knee",
        "fome", "sono", "febre", "hungry", "thirsty", "sleepy", "tired", "fever", "headache",
    ]
    /// "Tô com sede": alone, a "sede" is also where a company is, and "frio" is the weather.
    private static let felt: Set<String> = ["sede", "frio", "calor", "medo", "dor", "pressa", "preguica"]
    private static let meals: Set<String> = ["cafe", "almoco", "janta", "jantar", "coffee", "lunch", "dinner", "breakfast"]
    private static let scheduling: Set<String> = [
        "cria", "crie", "criar", "marca", "marque", "marcar", "agenda", "agende", "agendar", "adiciona", "adicione", "acrescenta", "acrescente", "add", "create", "schedule", "book",
    ]

    // MARK: - For the people there

    /// Whether the last word calls somebody who is there: "fecha a porta, pessoal". Not when it says which or how: "plano
    /// pessoal", "a mais cara", "tá tudo bem". What is only done on a screen is for the assistant, whoever is called.
    private static func endsCallingSomebody(_ words: [String], in text: String) -> Bool {
        guard words.count > 1, let last = words.last, vocatives.contains(last), !isOnlyDoneOnScreen(words) else { return false }
        if hasACommaBeforeTheLastWord(text) { return true }
        let before = words[words.count - 2], opening = words.count > 2 ? words[words.count - 3] : ""
        // "A gente", "the kids": people, named. "Fotos da galera" are of the screen.
        if naming.contains(before) { return !words.contains(where: isOfAPage) }
        let isAThing = naming.contains(opening) || isOfAPage(before) || maybeOfAPage.contains(before)
        let isOfTheRoom = house.contains(before) || family.contains(before) || outside.contains(before)
        switch last {
        case "pessoal": return !isAThing || isOfTheRoom
        case "cara": return !(["mais", "menos", "muito", "tao", "bem"].contains(before) || isAThing && !isOfTheRoom)
        // "Fecha a porta bem"; "fica bem", "tá tudo bem".
        case "bem": return isAThing && !isOfAPage(before)
        default: return true
        }
    }

    /// "Vai lá no meu perfil e me segue", "follow me": who says it asks whoever listens, and is not on the screen to be clicked.
    private static func asksToBeFollowed(_ words: [String]) -> Bool {
        zip(words, words.dropFirst()).contains { $0 == "me" && ["segue", "siga", "sigam", "seguir"].contains($1) || ["follow", "segue", "siga"].contains($0) && $1 == "me" }
    }

    private static let naming: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "do", "da", "dos", "das", "de", "em", "no", "na", "pro", "pra", "ao", "com", "essa", "esse", "nossa", "muita", "tanta", "the", "a", "an", "this",
        "that", "of", "for", "with", "some", "la",
    ]

    /// "Clica", "digita": nobody asks that of who is in the room. "Aperta" and "press" only of what a screen has, and
    /// "rola" with where to.
    private static func isOnlyDoneOnScreen(_ words: [String]) -> Bool {
        if onlyOnScreen.contains(words[0]) { return true }
        if pressing.contains(words[0]) { return words.contains(where: controls.contains) }
        return CommandGrammar.scrollEitherWayVerbs.contains(words[0]) && words.contains { ["baixo", "cima", "down", "up"].contains($0) || CommandGrammar.scrollPlaces.contains($0) }
    }
    private static let onlyOnScreen: Set<String> = ActionVerbs.forms(["clicar", "digitar", "minimizar", "maximizar", "recarregar", "deletar"])
        .union(["click", "type", "minimize", "maximize", "reload"])
    private static let pressing: Set<String> = ActionVerbs.forms(["apertar", "tocar", "pressionar"]).union(["press", "tap", "hit"])
    private static let controls: Set<String> = ["botao", "botoes", "link", "icone", "tecla", "menu", "aba", "button", "buttons", "icon", "key", "tab"]

    private static func hasACommaBeforeTheLastWord(_ text: String) -> Bool {
        let isOfAWord: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "-" }
        guard let end = text.lastIndex(where: isOfAWord), let gap = text[..<end].lastIndex(where: { !isOfAWord($0) }) else { return false }
        return text[...gap].reversed().prefix { !isOfAWord($0) }.contains(",")
    }

    /// `searchesSomewhere`: "pesquisa receita de pão no Google" names something of the house, which is not looked for there.
    /// `opensAnApp`: the grammar does it here, and the last word is written as a name: "abre o Casa", not "abre a casa".
    private static func isForSomebody(_ words: [String], in text: String, searchesSomewhere: Bool, opensAnApp: Bool) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : "", third = words.count > 2 ? words[2] : ""
        if isForFamily(words) || CommandGrammar.goesHome(words) { return true }
        // "Busca" and "search" are also things of the screen, but not as the order: "busca as crianças na escola".
        let fetches = ["busca", "busque", "search"].contains(first)
        var named = Set(fetches ? words.dropFirst() : words[...])
        // "Segue a Ana Luz": a name is no thing of the house.
        if let follow = ItemRequest.read(text), follow.action == .follow, case let .of(name) = follow.which { named.subtract(name) }
        if hasAWindowOfTheHouse(words) { named.subtract(windows) }
        if !searchesSomewhere, !named.contains(where: isOfAPage), !named.isDisjoint(with: fetches ? house.union(family) : house) { return true }
        if endsCallingSomebody(words, in: text) || asksToBeFollowed(words) { return true }
        // "Faz um bolo maior": only a text, or a thing of the screen, is made again another way.
        if WritingRequest.making.contains(first), naming.contains(next), words.contains(where: WritingRequest.isComparative),
           !words.contains(where: { isOfAPage($0) || WritingRequest.isText($0) }) { return true }
        // "me passa o sal", "pass the pepper": handing something over.
        if ["passa", "passe", "pass"].contains(first) || (first == "me" && ["passa", "passe", "da", "traz", "alcanca", "empresta"].contains(next)) {
            return Set(words).isDisjoint(with: screenThings.union(["proxima", "proximo", "next"]))
        }
        // "Tirar o som da rua", "mudar de casa": what people talk of doing. "Abrir a pasta Trabalho" is of the screen.
        if HeardOrder.isInfinitive(first), !opensAnApp, !isOfTheScreenOnly(words), let last = words.last, house.contains(last) || outside.contains(last) { return true }
        if ["abre", "abra", "fecha", "feche", "open", "close"].contains(first) {
            if opensByDegrees(words) { return true }
            // "Abre um negócio".
            if words.count == 3, !opensAnApp, CommandGrammar.isCommonWord(third), !isOfAPage(third), !maybeOfAPage.contains(third) { return true }
        }
        // The body, or a person: "senta direito", "vai tomar banho", "come here", "segura aqui".
        if bodily.contains(first) { return !words.contains(where: isOfAPage) && !(first == "pick" && next != "up" && namesAPage(words)) }
        if ["vai", "va", "vamos", "go"].contains(first), next.count > 2, !CalledByName.imperatives.contains(next),
           next.hasSuffix("r") || first == "go" && ["get", "ask", "wash", "play", "outside", "upstairs", "downstairs", "home", "to"].contains(next) {
            return !["chover", "nevar", "ventar", "ter", "fazer"].contains(next) && !words.contains(where: isOfAPage)
        }
        // A person comes back early or late; a page only goes back.
        if ["volta", "volte"].contains(first), !Set(words).isDisjoint(with: ["cedo", "tarde"]) { return true }
        // "stop kicking the chair", but "stop scrolling".
        let stopped = first == "stop" ? next : first == "para" && next == "de" ? third : ""
        if stopped.hasSuffix("ing") || stopped.hasSuffix("r") {
            // "Para de seguir a Ana Luz": her profile, when that is all of it. "Stop following her" is said to whoever does it.
            if let undone = ItemRequest.stopsFollowing(text), undone == ItemRequest.read(text) {
                return text.contains("?") || !Set(words).isDisjoint(with: ["ele", "ela", "him", "her", "them"])
            }
            return !["scrolling", "playing", "reading", "recording", "talking", "typing", "rolar", "descer", "subir", "tocar", "ler", "falar",
                     "gravar", "digitar", "rodar"].contains(stopped)
        }
        // Passing a question on: "pergunta pro…", "fala pra ela", "tell him".
        if ["pergunta", "pergunte", "fala", "fale", "diz", "diga", "pede", "peca", "avisa", "chama", "chame", "tell", "ask"].contains(first) {
            if ["ele", "ela", "eles", "elas", "him", "her", "them", "everyone", "everybody"].contains(["pra", "para", "pro", "com"].contains(next) ? third : next) {
                return true
            }
            return ["pergunta", "pergunte", "pede", "peca", "ask"].contains(first) && Set(words).isDisjoint(with: screenThings)
        }
        return addressesSomebody(words)
    }

    /// "Refaz isso, filho", "melhora o texto da sua irmã", "escreve isso no caderno": about a text, and for somebody there.
    public static func isSaidToSomebody(_ text: String) -> Bool { isSaidToSomebody(CalledByName.words(text), in: text) }

    private static func isSaidToSomebody(_ words: [String], in text: String) -> Bool {
        let asked = Array(words.drop(while: politeOpenings.contains))
        return isForFamily(asked) || addressesSomebody(asked) || NoteRequest.isOnPaper(asked)
            || hasACommaBeforeTheLastWord(text) && vocatives.contains(asked.last ?? "")
    }

    /// A window of the house opens by degrees; one of the screen does not.
    private static func opensByDegrees(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        return ["abre", "abra", "fecha", "feche", "open", "close"].contains(words[0])
            && ["um pouco", "um pouquinho", "a bit", "a little", "a crack"].contains(where: joined.contains)
    }

    /// "sua mãe", "your brother", "seu pai".
    private static func isForFamily(_ words: [String]) -> Bool {
        words.indices.dropLast().contains { index in
            ["seu", "sua", "seus", "suas", "teu", "tua", "teus", "tuas", "your", "o", "a", "the", "pro", "pra", "ao"].contains(words[index])
                && family.contains(words[index + 1])
        }
    }

    /// The first words of what is dictated, up to whom it is for: "escreve pra sua mãe", "escreva para o seu pai". With only an
    /// article, "escreve o seu pai chegou" is what to write.
    private static func whomItIsFor(_ words: [String]) -> [String] {
        let way = words.dropFirst().prefix(while: towards.contains)
        let isWay = way.contains { !["o", "a", "the"].contains($0) } || words.count == way.count + 3
        return Array(words.prefix(3 + (isWay ? way.count : 0)))
    }

    /// A "you" the order or the statement is said to. "você" also opens a polite request to the assistant ("você pode…"),
    /// and "que você acabou de fazer" is what the assistant did.
    private static func addressesSomebody(_ words: [String]) -> Bool {
        words.indices.contains { index in
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
            if ["te", "contigo", "yourself", "you're", "you've", "you'll"].contains(word) { return true }
            if ["seu", "sua", "seus", "suas", "teu", "tua", "teus", "tuas", "your", "yours"].contains(word) { return !screenThings.contains(next) }
            guard ["voce", "vc", "ce", "tu", "voces", "you"].contains(word) else { return false }
            if index <= 1, ["pode", "consegue", "poderia", "sabe", "podia"].contains(next) || (index == 1 && ["can", "could", "would", "will"].contains(words[0])) {
                return !words.dropFirst(index + 1).contains(where: CalledByName.imperatives.contains)
            }
            return !["acabou", "fez", "escreveu", "abriu", "fechou", "mudou", "apagou", "did", "just", "wrote", "made", "changed"].contains(next)
        }
    }

    // MARK: - Words

    static let leadIns: Set<String> = [
        "agora", "entao", "ai", "ok", "okay", "ei", "e", "and", "now", "so", "then", "actually", "please", "bom", "depois", "wait",
        "na", "verdade", "also", "tambem",
    ]
    private static let politeOpenings: Set<String> = [
        "voce", "vc", "pode", "poderia", "podia", "consegue", "can", "could", "would", "you", "please", "por", "favor",
    ]
    private static let towards: Set<String> = ["pra", "para", "pro", "ao", "o", "a", "to", "the"]
    private static let dictating: Set<String> = [
        "escreve", "escreva", "digita", "digite", "responde", "responda", "anota", "anote", "write", "type", "reply", "note", "traduz", "traduza",
        "translate", "corrige", "corrija",
    ]
    /// Orders that people give people about things they hold, unless the thing is on a screen.
    private static let withHands: Set<String> = [
        "leva", "leve", "traz", "traga", "guarda", "guarde", "limpa", "limpe", "bota", "bote", "poe", "ponha", "puxa", "puxe", "junta", "junte",
        "tira", "tire", "deixa", "deixe", "liga", "ligue", "desliga", "desligue", "compra", "compre", "termina", "termine", "ajuda", "ajude",
        "espera", "espere", "vira", "vire", "da", "desce", "desca", "sobe", "suba", "bring", "take", "get", "put", "keep", "give", "help", "turn",
        "try", "wait", "watch", "let", "buy", "pay", "drop", "fill", "drag", "hide", "check", "call", "clear", "wake", "empty", "book",
    ]
    static let bodily: Set<String> = [
        "senta", "sente", "sentem", "levanta", "levante", "segura", "segure", "pega", "pegue", "vem", "venha", "come", "coma", "bebe", "beba", "corre",
        "corra", "dorme", "durma", "acalma", "calma", "lava", "lave", "veste", "vista", "calca", "larga", "solta", "solte", "cuida", "cuide",
        "arruma", "arrume", "toma", "tome", "anda", "ande", "abraca", "sit", "stand", "hold", "grab", "pick", "eat", "drink", "hurry", "wash",
        "leave", "stay", "slow", "calm", "hand", "feed", "walk", "sleep", "wear", "lift", "set", "clean", "tidy",
    ]
    private static let outside: Set<String> = ["rua", "casa", "trabalho", "aula", "aulas", "escola", "cidade", "street", "home", "work", "school"]
    /// What a page has. Apart from `screenThings`, which other readings share.
    private static let pageThings: Set<String> = [
        "post", "posts", "postagem", "postagens", "publicacao", "publicacoes", "tweet", "tweets", "tuite", "tuites", "comentario", "comentarios", "stories", "reel",
        "reels", "feed", "icone", "icones", "perfil", "perfis", "configuracoes", "hashtag", "comment", "comments", "icon", "icons", "profile", "profiles", "settings",
        "sidebar", "newsletter",
    ]
    /// What a page has and people also talk about: "o canal do dentista", "me dá uma opção", "o carrinho do bebê". Only a verb
    /// said of pages makes it one.
    private static let maybeOfAPage: Set<String> = [
        "story", "canal", "canais", "live", "lives", "opcao", "opcoes", "formulario", "formularios", "carrinho", "ajustes", "filtro", "filtros", "resultado", "resultados",
        "barra", "painel", "termos", "convite", "cookies", "valor", "valores", "channel", "channels", "option", "options", "form", "cart", "filter", "filters", "result",
        "results", "account", "accounts", "terms", "invitation", "invite", "value", "values", "panel",
    ]
    static let vocatives: Set<String> = [
        "menino", "menina", "filho", "filha", "amor", "gente", "cara", "mano", "mae", "pai", "querido", "querida", "bem", "galera", "pessoal",
        "honey", "babe", "sweetie", "buddy", "guys", "kids", "dude", "man", "mom", "dad", "darling", "dear",
    ]
    static let family: Set<String> = [
        "pai", "mae", "irmao", "irma", "tio", "tia", "avo", "vo", "vovo", "filho", "filha", "marido", "esposa", "mulher", "namorado", "namorada",
        "primo", "prima", "sogra", "sogro", "criancas", "bebe", "cachorro", "gato", "vizinho", "vizinha", "sindico", "dad", "mom", "mum", "mother",
        "father", "brother", "sister", "grandma", "grandpa", "wife", "husband", "kids", "baby", "dog", "cat", "son", "daughter", "uncle", "aunt",
        "neighbor", "neighbors",
    ]
    /// The house, what is eaten, worn and carried in it.
    static let house: Set<String> = [
        "luz", "luzes", "lampada", "televisao", "tv", "geladeira", "fogao", "forno", "microondas", "panela", "prato", "pratos", "louca", "copo",
        "copos", "talher", "garfo", "faca", "colher", "mesa", "cadeira", "sofa", "cama", "quarto", "cozinha", "banheiro", "sala", "garagem", "quintal",
        "porta", "portao", "chave", "chaves", "toalha", "roupa", "roupas", "sapato", "sapatos", "casaco", "meia", "mochila", "lixo", "varal", "ventilador",
        "torneira", "chuveiro", "banho", "cafe", "almoco", "janta", "jantar", "arroz", "feijao", "pao", "leite", "agua", "sal", "acucar", "comida",
        "remedio", "carro", "onibus", "mercado", "escola", "dever", "licao", "brinquedo", "brinquedos", "bola", "cobertor", "elevador", "campainha",
        "light", "lights", "lamp", "fridge", "oven", "stove", "microwave", "dishes", "plate", "cup", "glass", "fork", "spoon", "chair", "couch",
        "sofa", "bed", "bedroom", "kitchen", "bathroom", "garage", "yard", "porch", "door", "gate", "keys", "towel", "clothes", "laundry", "shoes",
        "jacket", "coat", "socks", "backpack", "trash", "garbage", "faucet", "shower", "coffee", "lunch", "dinner", "breakfast", "rice", "bread",
        "milk", "water", "salt", "pepper", "sugar", "groceries", "medicine", "car", "bus", "school", "homework", "toys", "ball", "blanket", "fan",
        "tv", "television", "oven", "heater", "thermostat", "umbrella", "guarda-chuva", "sheets", "pillow", "travesseiro",
    ]
    /// What is on a screen, or is made and kept there.
    static let screenThings: Set<String> = [
        "tela", "screen", "janela", "janelas", "window", "windows", "aba", "abas", "tab", "tabs", "arquivo", "arquivos", "file", "files", "pasta",
        "pastas", "folder", "folders", "documento", "documentos", "document", "documents", "doc", "planilha", "spreadsheet", "slide", "slides",
        "apresentacao", "presentation", "nota", "notas", "note", "notes", "lista", "list", "tabela", "table", "linha", "linhas", "line", "lines", "row",
        "coluna", "column", "celula", "cell", "paragrafo", "paragraph", "frase", "sentence", "palavra", "palavras", "word", "words", "texto", "text",
        "titulo", "title", "heading", "fonte", "font", "letra", "letras", "negrito", "bold", "italico", "italic", "topicos", "bullets", "bullet",
        "site", "sites", "website", "pagina", "paginas", "page", "pages", "link", "links", "navegador", "browser", "app", "apps", "aplicativo",
        "aplicativos", "email", "emails", "e-mail", "e-mails", "mail", "mensagem", "mensagens", "message", "messages", "chat", "conversa", "resposta",
        "reply", "rascunho", "draft", "anexo", "attachment", "foto", "fotos", "photo", "photos", "imagem", "imagens", "image", "images", "picture",
        "video", "videos", "musica", "musicas", "song", "songs", "music", "playlist", "podcast", "album", "audio", "volume", "brilho", "brightness",
        "calendario", "calendar", "agenda", "evento", "event", "reuniao", "meeting", "lembrete", "lembretes", "reminder", "reminders", "alarme",
        "alarm", "timer", "print", "screenshot", "captura", "pdf", "download", "downloads", "lixeira", "botao", "button", "menu", "cursor", "senha",
        "password", "wifi", "wi-fi", "bluetooth", "notificacoes", "notifications", "desktop", "finder", "clipboard", "tudo", "assinatura", "signature",
        "portugues", "ingles", "espanhol", "frances", "portuguese", "english", "spanish", "french", "tab", "zoom", "microfone", "microphone", "som",
        "sound", "legenda", "legendas", "captions", "subtitles", "resumo", "summary", "codigo", "code", "campo", "field", "busca", "search",
    ]
}
