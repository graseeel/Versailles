import Foundation

/// Whether words heard with no name, by a microphone left open in a silent room, are for the assistant.
///
/// The people there also give each other orders and ask each other questions, with the same verbs ("fecha a porta", "liga
/// pro seu pai"). What tells them apart is what is asked for: the assistant has no hands, no house and no family, and
/// works on what is on a screen. Closed classes of words, never sentences.
public enum OpenMicrophoneFilter {
    /// `route`: what the local grammar makes of the words.
    public static func isForTheAssistant(_ text: String, route: FastPathRoute) -> Bool {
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
        // "toma nota que a reunião mudou", but "anota o placar do jogo?" asks somebody.
        if let note = NoteRequest.reading(text) { return note != .forSomebody && !isForFamily(Array(words.prefix(3))) }
        if StandaloneQuestion.isASum(text) { return true }
        if asksToBeReminded(words) || SearchSites.isASearchOrder(words.joined(separator: " ")) { return true }
        let searchesSomewhere = SearchSites.searchesSomewhere(text)
        if !searchesSomewhere, SearchSites.isAStudy(text) { return false }
        let reading = StandaloneQuestion.reading(words.joined(separator: " ") + (text.hasSuffix("?") ? "?" : ""))
        if reading == .forTheAssistant { return true }
        let isDictation = dictating.contains(first)
        // What is dictated may say anything: "escreve que eu te ligo depois".
        let isTheirs = isDictation ? isForFamily(Array(words.prefix(3))) || NoteRequest.isOnPaper(words)
            : isForSomebody(words, searchesSomewhere: searchesSomewhere, opensAnApp: route == .local && endsWithAName(text))
        if isTheirs { return false }
        if searchesSomewhere { return true }
        if reading == .forSomebodyElse, !isDictation, !isAnOrderOnScreen(words) { return route == .local }
        return route != .ignore || isAnOrderOnScreen(words) || isAChangeOfSize(words)
    }

    /// An order the assistant is asked for. A verb that also only calls for attention, or that hands work to somebody, needs
    /// a thing of the screen.
    private static func isAnOrderOnScreen(_ words: [String]) -> Bool {
        guard words.count > 1, CalledByName.imperatives.contains(words[0]) else { return false }
        let namesTheScreen = words.dropFirst().contains(where: screenThings.contains)
        if CalledByName.opensWithAnOrder(words.joined(separator: " ")) { return namesTheScreen || !withHands.contains(words[0]) }
        return namesTheScreen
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
        if let last = words.last, house.contains(last) { things.subtract(["janela", "janelas", "window", "windows"]) }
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

    // MARK: - For the people there

    /// `searchesSomewhere`: "pesquisa receita de pão no Google" names something of the house, which is not looked for there.
    /// `opensAnApp`: the grammar does it here, and the last word is written as a name: "abre o Casa", not "abre a casa".
    private static func isForSomebody(_ words: [String], searchesSomewhere: Bool, opensAnApp: Bool) -> Bool {
        let first = words[0], next = words.count > 1 ? words[1] : "", third = words.count > 2 ? words[2] : ""
        if isForFamily(words) || CommandGrammar.goesHome(words) { return true }
        // "Busca" and "search" are also things of the screen, but not as the order: "busca as crianças na escola".
        let fetches = ["busca", "busque", "search"].contains(first)
        let named = Set(fetches ? words.dropFirst() : words[...])
        if !searchesSomewhere, named.isDisjoint(with: screenThings), !named.isDisjoint(with: fetches ? house.union(family) : house) { return true }
        if words.count > 1, let last = words.last, vocatives.contains(last) { return true }
        // "me passa o sal", "pass the pepper": handing something over.
        if ["passa", "passe", "pass"].contains(first) || (first == "me" && ["passa", "passe", "da", "traz", "alcanca", "empresta"].contains(next)) {
            return Set(words).isDisjoint(with: screenThings.union(["proxima", "proximo", "next"]))
        }
        // "Tirar o som da rua", "mudar de casa": what people talk of doing. "Abrir a pasta Trabalho" is of the screen.
        if HeardOrder.isInfinitive(first), !opensAnApp, !isOfTheScreenOnly(words), let last = words.last, house.contains(last) || outside.contains(last) { return true }
        // A window of the house opens by degrees; one of the screen does not.
        if ["abre", "abra", "fecha", "feche", "open", "close"].contains(first) {
            let joined = words.joined(separator: " ")
            if ["um pouco", "um pouquinho", "a bit", "a little", "a crack"].contains(where: joined.contains) { return true }
            // "Abre um negócio".
            if words.count == 3, !opensAnApp, CommandGrammar.isCommonWord(third), !screenThings.contains(third) { return true }
        }
        // The body, or a person: "senta direito", "vai tomar banho", "come here", "segura aqui".
        if bodily.contains(first) { return Set(words).isDisjoint(with: screenThings) }
        if ["vai", "va", "vamos", "go"].contains(first), next.count > 2, !CalledByName.imperatives.contains(next),
           next.hasSuffix("r") || first == "go" && ["get", "ask", "wash", "play", "outside", "upstairs", "downstairs", "home", "to"].contains(next) {
            return !["chover", "nevar", "ventar", "ter", "fazer"].contains(next) && Set(words).isDisjoint(with: screenThings)
        }
        // A person comes back early or late; a page only goes back.
        if ["volta", "volte"].contains(first), !Set(words).isDisjoint(with: ["cedo", "tarde"]) { return true }
        // "stop kicking the chair", but "stop scrolling".
        let stopped = first == "stop" ? next : first == "para" && next == "de" ? third : ""
        if stopped.hasSuffix("ing") || stopped.hasSuffix("r") {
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

    /// "sua mãe", "your brother", "seu pai".
    private static func isForFamily(_ words: [String]) -> Bool {
        words.indices.dropLast().contains { index in
            ["seu", "sua", "seus", "suas", "teu", "tua", "teus", "tuas", "your", "o", "a", "the", "pro", "pra", "ao"].contains(words[index])
                && family.contains(words[index + 1])
        }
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

    private static let leadIns: Set<String> = [
        "agora", "entao", "ai", "ok", "okay", "ei", "e", "and", "now", "so", "then", "actually", "please", "bom", "depois", "wait",
        "na", "verdade", "also", "tambem",
    ]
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
    private static let bodily: Set<String> = [
        "senta", "sente", "sentem", "levanta", "levante", "segura", "segure", "pega", "pegue", "vem", "venha", "come", "coma", "bebe", "beba", "corre",
        "corra", "dorme", "durma", "acalma", "calma", "lava", "lave", "veste", "vista", "calca", "larga", "solta", "solte", "cuida", "cuide",
        "arruma", "arrume", "toma", "tome", "anda", "ande", "abraca", "sit", "stand", "hold", "grab", "pick", "eat", "drink", "hurry", "wash",
        "leave", "stay", "slow", "calm", "hand", "feed", "walk", "sleep", "wear", "lift", "set", "clean", "tidy",
    ]
    private static let outside: Set<String> = ["rua", "casa", "trabalho", "aula", "aulas", "escola", "cidade", "street", "home", "work", "school"]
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
