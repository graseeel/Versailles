import Foundation
import Testing
@testable import VersaillesCore

@Suite("Requests to write, to go on and to write again")
struct WritingRequestTests {
    private func heard(_ text: String, origin: RequestOrigin = .shortcut, sound: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                          origin: origin, soundWhileSaid: sound)
    }

    private func decision(_ text: String) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: heard(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    /// With nothing written before, in a silent room: an order to make or change a piece of writing.
    @Test(arguments: [
        "Faça um poema maior.", "faz um poema sobre o mar", "Fazer um texto curto", "Crie uma lista de tarefas para a viagem", "Continue a história",
        "aumenta o texto", "Encurte esse parágrafo", "encurtar a frase", "Resuma o texto", "Reescreva o e-mail", "Reescreve essa mensagem", "Refaça o título",
        "Melhore a legenda", "corrige o texto", "Traduza o poema para o inglês", "Acrescente um parágrafo", "Deixa o texto mais curto", "faz outra versão",
        "Você pode melhorar esse parágrafo?", "Escreva um post sobre o lançamento",
        "Make a longer poem", "make the text shorter", "Create a list of ideas", "Rewrite the paragraph", "Shorten this sentence", "continue the story",
        "improve the caption", "add a paragraph", "can you summarize the text", "translate the message into Spanish", "make another version",
    ])
    func whatIsAskedOfATextIsForTheAssistant(_ said: String) { #expect(OpenMicrophoneFilterTests.passes(said)) }

    @Test(arguments: [
        "Faz um bolo maior", "escreve pra sua mãe", "Faça o dever", "faz o jantar", "Faça uma cama maior", "melhora essa cara", "corrige o seu irmão",
        "faz um poema pra sua mãe", "Faz a lista de compras, filho", "aumenta a temperatura do forno", "Acrescenta sal", "faz mais café",
        "Make a bigger cake", "do your homework", "write to your mother", "make dinner", "add some salt", "make your bed", "improve your grades",
        "mais uma", "escreve isso no caderno", "Escreva para a sua mãe", "responda para o seu irmão que hoje não dá", "Escreva à sua mãe", "write to the neighbors",
    ])
    func whatIsAskedOfSomebodyThereIsNot(_ said: String) { #expect(!OpenMicrophoneFilterTests.passes(said)) }

    /// What is dictated may tell of the family; only whom it is for says that somebody there does it.
    @Test(arguments: [
        "escreve o seu pai chegou", "Escreva a sua mãe é linda", "escreve que a sua mãe ligou", "escreva para a minha mãe que eu chego às oito",
        "write to my mother that I am late",
    ])
    func whatIsDictatedMayTellOfTheFamily(_ said: String) { #expect(OpenMicrophoneFilterTests.passes(said)) }

    /// The words of a title, and the ones to swap, are given whatever they name; another order after them is one, and so is a thing to look up.
    @Test(arguments: [
        ("Põe o título Reunião de quarta.", true), ("Troca o título pra Agenda de maio", true), ("Troca reunião por encontro", true), ("Não é reunião, é encontro", true), ("Add a title: Monday meeting.", true),
        ("Põe o título Antes e depois", true), ("Põe o título Compras e salva", false), ("Troca o título pra Maré e depois envia", false), ("Troca o título pelo nome do arquivo", false),
        ("Change the title to the name of the file", false), ("Põe o título Compras e apaga a última linha", false),
    ])
    func theWordsTheyGiveAreGiven(_ said: String, _ isWhole: Bool) { #expect(FastPathEngine().writing(in: said, afterText: true)?.isWhole == isWhole) }

    /// Only the place: never the text itself.
    @Test(arguments: [
        "Escreva nas notas.", "escreve na nota", "Escreva aqui", "escreve aí", "Digita no documento", "escreva no e-mail", "Escreve isso no post", "digite isso aqui",
        "Escreva esse texto nas notas", "escreve o poema na nota", "Write in the notes", "write it here", "type that in the document", "Write this in the email",
    ])
    func aPlaceIsNotDictated(_ said: String) {
        let read = decision(said)
        #expect(read.route == .planner && read.actions.isEmpty, "\(read.actionLines)")
    }

    /// One more word in the same order does not make a text of it.
    @Test(arguments: ["Escreva nas minhas notas", "Escreva isso nas minhas notas", "escreve lá nas notas", "Write this down in the notes"])
    func aPlaceSaidWithOneMoreWordIsNotDictatedEither(_ said: String) {
        let read = decision(said)
        #expect(read.route == .planner && read.actions.isEmpty, "\(read.actionLines)")
    }

    @Test(arguments: [
        ("escreve nas notas de rodapé", "nas notas de rodapé"), ("Escreva aqui jaz o rei", "aqui jaz o rei"), ("digita no documento está errado", "no documento está errado"),
        ("escreve na praia", "na praia"), ("Write in the end we won", "in the end we won"), ("type here we go", "here we go"),
    ])
    func whatOnlyOpensLikeAPlaceIsDictated(_ said: String, _ typed: String) { #expect(decision(said).actions == [.typeText(text: typed, into: nil)]) }

    @Test(arguments: [
        ("Escreva enviado do Versalhes", "enviado do Versailles"), ("digita estou usando Versalhes", "estou usando Versailles"),
        ("Digite testei o versais hoje", "testei o Versailles hoje"), ("Write sent using Versalhes", "sent using Versailles"),
        ("Escreva moro em Versalhes", "moro em Versalhes"), ("escreve Palácio de Versalhes", "Palácio de Versalhes"), ("escreva a versão final", "a versão final"),
        ("Escreva o jardim do Palácio de Versalhes", "o jardim do Palácio de Versalhes"),
    ])
    func theNameOfTheAppIsWrittenAsItIsAndThePlaceStays(_ said: String, _ typed: String) {
        #expect(decision(said).actions == [.typeText(text: typed, into: nil)])
    }

    /// A person's name may sound like it, and is typed as it was said.
    @Test(arguments: [("Escreva falei com o Veraci ontem", "falei com o Veraci ontem"), ("digita hoje eu vi o Varsi", "hoje eu vi o Varsi")])
    func aNameLikeItIsNotTheApp(_ said: String, _ typed: String) { #expect(decision(said).actions == [.typeText(text: typed, into: nil)]) }

    /// In what is typed and in what a model reads, after any of the words that are said of an application too.
    @Test(arguments: ["Veraci", "Veracy", "Varsi", "Verzi", "Varzi", "Viraci"])
    func nobodyIsCalledByTheNameOfTheApp(_ name: String) {
        for text in ["falei com o \(name) ontem", "passei no \(name) e deixei recado", "I met the \(name) today"] {
            #expect(decision((text.hasPrefix("I ") ? "Write " : "Escreva ") + text).actions == [.typeText(text: text, into: nil)], "\(text)")
        }
        for asked in ["Avisa o \(name) que eu chego tarde", "manda pra Ana que vi o carro do \(name)", "tell Ana this \(name) is late"] {
            #expect(FastPathEngine().restored(heard(asked, origin: .openMicrophone)).text == asked)
        }
    }

    /// What the model reads: it writes the name as it was given.
    @Test(arguments: [
        ("Escreva um post sobre o lançamento do Versalhes", "Escreva um post sobre o lançamento do Versailles"),
        ("manda pra Ana que estou usando Versalhes", "manda pra Ana que estou usando Versailles"),
        ("write a post about using Versalhes", "write a post about using Versailles"),
        ("Escreva um texto sobre o Palácio de Versalhes", "Escreva um texto sobre o Palácio de Versalhes"),
        ("write a poem about a trip to Versalhes", "write a poem about a trip to Versalhes"),
    ])
    func theNameOfTheAppIsRightInTheRequestToo(_ said: String, _ asked: String) {
        let engine = FastPathEngine()
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] { #expect(engine.restored(heard(said, origin: origin)).text == asked) }
        #expect(engine.restored(heard(said, origin: .openMicrophone, sound: true)).text == said, "what a video may have said is left as it was heard")
    }

    // MARK: - What it asks of the text

    private func read(_ said: String, afterText: Bool = true) -> WritingRequest? {
        FastPathEngine().writing(in: said, afterText: afterText)
    }

    @Test(arguments: [
        "Maior.", "mais curto", "um pouco mais curto", "Bem menor", "mais formal", "menos triste", "refaz isso", "Refaz", "reescreve", "faz de novo", "Faça um poema maior.",
        "faz maior", "deixa mais curto", "deixa ele mais alegre", "Deixa o texto mais curto", "resume", "Resuma isso", "encurta", "aumenta o texto", "melhora o poema",
        "traduz pra inglês", "em inglês", "faz outra versão", "troca por um mais curto", "troca o título", "refaz sem rimas", "acrescenta um título",
        "longer", "a bit shorter", "make it longer", "make it more formal", "rewrite it", "redo that", "make a longer one", "translate it into Spanish",
        "make another version", "summarize it", "swap the title", "make the poem longer", "less formal, please",
        "Passa isso pro espanhol", "passa o texto pro inglês", "vira pro inglês", "põe em francês", "coloca isso em inglês", "put this in Spanish", "turn it into English",
        "faz um título pro poema", "Coloca um título", "põe um título no texto", "Crie um título", "write a title for it", "put a title on the poem",
    ])
    func afterATextItIsWrittenAgain(_ said: String) { #expect(read(said)?.kind == .remake) }

    /// The same verbs, of anything else.
    @Test(arguments: [
        "passa o café pro João", "vira a página", "passa pro próximo", "põe a música em inglês", "põe legenda em inglês", "coloca em tela cheia", "turn it off", "put it in the bag",
        "turn the subtitles into Spanish",
    ])
    func whatHasNoTextToTurnIsNotWrittenAgain(_ said: String) { #expect(read(said)?.kind != .remake) }

    @Test(arguments: [
        "escreve mais", "Continua", "continue", "continua o texto", "mais uma estrofe", "Mais duas estrofes", "acrescenta mais uma estrofe", "acrescenta um parágrafo",
        "escreve mais um parágrafo", "faz outro poema", "mais uma", "coloca mais uma estrofe", "put one more stanza", "write more", "keep going", "one more stanza", "escreve mais sobre o mar", "write more about the sea", "add another paragraph", "add a paragraph", "continue the story",
    ])
    func afterATextItGoesOn(_ said: String) { #expect(read(said)?.kind == .goOn) }

    /// Lines are more of a text as stanzas are, and not what is typed.
    @Test(arguments: ["escreva mais uma linha", "escreve mais duas linhas", "write one more line"])
    func moreLinesAreMoreOfTheText(_ said: String) { #expect(read(said)?.kind == .goOn) }

    /// With no text named, these are said as much of what is on the screen.
    @Test func whatIsSaidOfOtherThingsTooSaysSo() {
        for said in ["Continua.", "continue", "continua isso", "keep going", "Resume.", "resume it", "põe em francês"] { #expect(read(said)?.mayBeOf == .video, "\(said)") }
        for said in ["traduz isso", "resume isso", "Corrige.", "translate it into Spanish", "escreva um resumo disso", "adiciona mais um", "mais uma", "faz outro", "one more", "passa isso pro espanhol"] {
            #expect(read(said)?.mayBeOf == .page, "\(said)")
        }
        for said in ["continua o texto", "keep writing", "escreve mais", "mais uma estrofe", "refaz isso", "maior", "mais curto", "escreva um poema", "põe aqui", "traduz o poema"] {
            #expect(read(said).map { $0.mayBeOf == nil } == true, "\(said)")
        }
    }

    /// "Põe no YouTube" is of the song they talk of; "escreve no YouTube" is of a text.
    @Test func thePlaceMayBeAnApplicationOrASite() {
        func read(_ said: String) -> WritingRequest? { WritingRequest.read(said.split(separator: " ").map(String.init), afterText: true) { $0 == "youtube" } }
        for said in ["poe no youtube", "put it on youtube"] { #expect(read(said)?.kind == .put && read(said)?.mayBeOf == .video, "\(said)") }
        for said in ["escreve no youtube", "write it on youtube", "poe nas notas"] { #expect(read(said)?.kind == .put && read(said)?.mayBeOf == nil, "\(said)") }
        #expect(read("poe no liquidificador") == nil)
    }

    /// Which one it is, and what tells it from any other.
    @Test(arguments: [
        ("resume esse artigo", "artigo", []), ("traduz o poema pra inglês", "poema", []), ("deixa o texto mais curto e mais alegre", "texto", []), ("faz um título pro poema", "poema", []),
        ("corrige o poema que você escreveu", "poema", []), ("resume o texto inteiro em três pontos", "texto", []), ("refaz o poema sem rimas", "poema", []),
        ("troca o título por Manhã", "titulo", []), ("escreve esse texto nas notas", "texto", []), ("continue the story", "story", []), ("faz um resumo do texto", "texto", []),
        ("traduz o texto da página", "texto", ["pagina"]), ("melhora a lista de compras", "lista", ["compras"]), ("corrige meu texto", "texto", ["meu"]),
        ("troca o texto por um aviso", "texto", ["aviso"]), ("summarize the email from Ana", "email", ["ana"]), ("traduz a frase: manda um abraço", "frase", ["manda", "abraco"]),
        ("translate the text into English", "text", []), ("translate the email from Ana into English", "email", ["ana"]),
        ("traduz o texto pro inglês e deixa em maiúsculas", "texto", []), ("translate the poem into Spanish and put it in capitals", "poem", []),
        ("corrige o texto da Ana e da Bia", "texto", ["ana", "bia"]),
    ] as [(String, String, [String])])
    func theTextItNamesIsTold(_ said: String, _ name: String, _ told: [String]) {
        #expect(read(said)?.pointed == name && read(said)?.told == told, "\(read(said)?.told ?? [])")
    }

    @Test func aTextNobodyPointsAtIsNotNamed() {
        for said in ["mais curto", "Faça um poema maior.", "escreve mais um parágrafo", "faz outra versão", "escreva um poema", "refaz isso", "escreve a resposta aqui"] {
            #expect(read(said).map { $0.pointed == nil && $0.told.isEmpty } == true, "\(said)")
        }
    }

    @Test func itIsAboutTheTextOnlyWithWhatIsToldOfIt() {
        let list = "Pão\nLeite", asked = "Faz uma lista de compras"
        #expect(read("melhora a lista de compras")?.fits(list, askedAs: asked) == true && read("melhora a lista do trabalho")?.fits(list, askedAs: asked) == false)
        #expect(read("traduz o texto do leite")?.fits(list, askedAs: asked) == true && read("troca pão por bolo")?.fits(list, askedAs: asked) == true)
        #expect(read("troca chá por bolo")?.fits(list, askedAs: asked) == false)
    }

    // MARK: - Only a part of it

    /// The rest of the text stays, word for word.
    @Test(arguments: [
        "Troca o título pra Maré.", "Põe o título conta do jantar.", "coloca o título Compras de sexta", "Add a title: Quarterly review.", "change the title to Tides", "dá um título pra isso",
        "give it a title", "rename the title to Tides", "põe conta do jantar como título", "Traduz o título pro inglês.", "deixa o título mais curto", "make the title shorter",
        "Apaga o título", "coloca o título em inglês", "põe um título no começo", "troca o título do poema",
        "Apaga a última estrofe.", "tira a segunda linha", "apaga as duas últimas linhas", "remove the last two lines", "corta a última frase do texto", "tira os emojis", "Lose the emoji.",
        "take out the second paragraph", "get rid of the hashtags", "tira a palavra talvez", "apaga a parte que fala do bolo", "leave out the part about the cake",
        "Põe um solzinho no começo.", "coloca um coração no final da mensagem", "add a smiley at the end", "bota três corações embaixo", "put a sun at the top",
    ])
    func aPartOfTheTextIsNamed(_ said: String) {
        let asked = read(said)
        #expect(asked?.kind == .remake && asked?.isOfAPart == true && asked?.isOfAText == true && asked?.isWhole == true, "\(String(describing: asked))")
        #expect(read(said, afterText: false).map { !$0.isOfAPart } != false)
    }

    /// The words to be taken out say whether it is about the text.
    @Test(arguments: [
        ("Troca amanhã por sexta.", "amanha"), ("muda sábado pra domingo", "sabado"), ("change Monday to Friday", "monday"), ("replace team with suppliers", "team"),
        ("Ih, não é equipe, é fornecedores.", "equipe"), ("It's not the team, it's the suppliers", "team"), ("not Monday but Friday", "monday"), ("tira o leite", "leite"), ("tira o leite da lista", "leite"),
        ("remove the milk from the list", "milk"),
    ])
    func aWordOfTheTextIsNamed(_ said: String, _ out: String) {
        let asked = read(said)
        #expect(asked?.swapped == out && asked?.isOfAPart == true && asked?.isOfAText == false, "\(String(describing: asked))")
    }

    /// "O último item" is one of a list that was just written, or of a cart on the screen.
    @Test(arguments: ["apaga o último item", "remove the last item", "tira o segundo", "remove the last one", "tira os dois últimos itens da lista"])
    func anItemIsOfTheListJustWritten(_ said: String) {
        let asked = read(said)
        #expect(asked?.isOfAPart == true && asked?.isLoose == true && asked?.isOfAText == false && asked?.mayBeOf == .page && asked?.swapped == nil, "\(String(describing: asked))")
    }

    /// The last words were to be others: only right after a text.
    @Test(arguments: ["Não, melhor amanhã cedo.", "Quer dizer, sexta.", "Na verdade, às dez", "I mean Friday", "Actually, Friday.", "make that Friday"])
    func theLastWordsArePutRight(_ said: String) {
        let asked = read(said)
        #expect(asked?.isOfAPart == true && asked?.isLoose == true && asked?.isOfAText == false && asked?.swapped == nil, "\(String(describing: asked))")
    }

    /// Of the letters, of the screen, of the house, of a talk, of the place the cursor is in, or of all of it.
    @Test(arguments: [
        "Põe o título em negrito.", "aumenta o título", "deixa o título maior", "coloca o título no centro", "muda o título pra vermelho", "make the title bold", "change the title font to Arial",
        "make the title bigger", "Apaga a última mensagem.", "apaga essa nota", "apaga tudo", "apaga isso", "apaga o texto", "apaga essa frase", "apaga a linha do tempo",
        "apaga a luz", "apaga o fogão", "remove the last item from the cart", "tira esse item do carrinho", "tira o som", "tira a foto", "delete the last email", "Põe uma música no começo.", "põe um timer no fim do dia", "coloca o vídeo no começo", "põe a mesa no final",
        "Melhor assim.", "melhor não", "melhor esperar", "melhor a gente ir", "na verdade eu gosto", "na verdade, abre o Safari", "better now", "actually, open Safari", "I mean it",
        "muda a janela pra direita", "troca a música por outra", "change the volume to 50",
    ])
    func whatIsNoPartOfATextIsNot(_ said: String) { #expect(read(said)?.isOfAPart != true, "\(String(describing: read(said)))") }

    /// "Não, mais curto" is another try; the rest forbids, or is of something else.
    @Test func whatIsForbiddenIsNotAsked() {
        #expect(read("Não, mais curto")?.kind == .remake && read("No, make it longer")?.kind == .remake && read("Não, escreva nas notas")?.kind == .put)
        for said in ["não escreve isso", "Não escreva nas notas.", "não continua", "não faz mais curto", "Não, a outra", "no more"] { #expect(read(said) == nil, "\(said)") }
    }

    /// Another text, and nothing is taken away for it.
    @Test(arguments: [
        "escreva um poema", "faça um poema maior sobre o sol", "faz uma lista de compras", "Crie um texto sobre a lua", "cria um título para o vídeo", "write a poem", "make a list of ideas", "create a short story",
        "acrescenta uma lista de compras", "add a list of books",
    ])
    func anotherTextIsANewOne(_ said: String) { #expect(read(said)?.kind == .compose) }

    @Test(arguments: [
        "mais 10", "mais 2 minutos", "mais alto", "mais tarde", "mais café", "continua rolando", "continua a leitura", "aumenta", "aumenta o volume", "aumenta a luz", "diminui",
        "troca de canal", "troca a lâmpada", "deixa a luz mais clara", "refaz a cama", "melhora o som", "faz um bolo maior", "outra aba", "mais uma aba", "maior tela", "põe a mesa",
        "põe mais sal", "coloca mais um prato", "put more salt", "escreve 2 mais 2", "um mais um", "Coloca a legenda", "Adiciona esse post aos itens salvos", "Expandir tudo",
        "put this message in the trash", "coloca o texto no meio", "Resume o livro numa frase", "cola aqui", "paste it here", "a outra",
        "turn it up", "make the bed", "more coffee", "one more minute", "another tab", "louder", "continue reading", "change the channel",
    ])
    func whatIsOfSomethingElseIsNoTextEither(_ said: String) { #expect(read(said) == nil) }

    @Test(arguments: ["maior", "mais curto", "continua", "escreve mais", "refaz isso", "põe aqui", "longer", "keep going", "put it here", "escreve mais sobre o mar"])
    func withNoTextBeforeItTheyAreNot(_ said: String) { #expect(read(said, afterText: false) == nil) }

    @Test func thePlaceIsReadApart() {
        #expect(read("Escreva um poema nas notas.")?.place == .named("notas"))
        #expect(read("escreve aqui uma lista de compras") == WritingRequest(kind: .compose, place: .here, namesText: true, noun: "lista"))
        #expect(read("põe isso no documento") == WritingRequest(kind: .put, place: .named("documento"), namesText: false, isLoose: true))
        #expect(read("Escreva aqui")?.place == .here)
        // With one there already, it is that one, where the person is.
        #expect(read("escreve o poema") == WritingRequest(kind: .put, place: .here, namesText: false, pointed: "poema", noun: "poema"))
        #expect(read("Write a poem in the notes")?.place == .named("notes"))
    }

    @Test(arguments: [
        ("escreva um poema sobre o mar", true), ("faz uma lista com três ideias", true), ("escreva um resumo desta página", false), ("escreve um texto e envia", false),
        ("escreva um e-mail para o João", false), ("faz um poema e abre o Safari", false), ("write a summary of this page", false), ("write a poem about the sea", true),
        ("escreva um título no começo da nota", false), ("Escreva uma lista no final", false), ("write a list at the top of the note", false),
        ("escreva um poema sobre o fim do dia", true), ("write a poem about the end of the day", true),
        ("faz um poema maior e envia", false), ("faz um resumo do texto", false), ("escreva um resumo da história do Brasil", true), ("write a summary of the story", false),
        ("faz uma lista dos e-mails importantes", false), ("escreva um resumo das mensagens de hoje", false), ("write a summary of the emails I got", false),
        ("faz uma lista das abas abertas", false), ("escreva um texto sobre a história do mar", true), ("escreva um e-mail sobre o atraso da obra", true),
        ("refaz isso com os dados da página", false), ("refaz isso com mais rimas", true),
    ])
    func whatNeedsMoreThanTheWordsSaysSo(_ said: String, _ isWhole: Bool) { #expect(read(said)?.isWhole == isWhole) }

    /// A summary, a title or a caption is of something, and with no text before it the words alone do not say of what.
    @Test(arguments: [
        ("escreva uma conclusão", false), ("escreve um título", false), ("faz um resumo", false), ("escreva uma legenda divertida", false), ("faz uma introdução", false),
        ("faz uma versão mais curta", false), ("escreva um resumo em três linhas", false), ("write a conclusion", false), ("write a title", false),
        ("write a short summary", false), ("make a shorter version", false), ("write a caption", false),
        ("escreva um resumo do livro Dom Casmurro", true), ("escreva um título para um conto sobre o mar", true), ("write a caption about the beach", true),
    ])
    func whatIsMadeFromAnotherSaysFromWhat(_ said: String, _ isWhole: Bool) {
        #expect(read(said, afterText: false)?.isWhole == isWhole)
    }

    @Test func whatIsMadeFromTheTextSaysSo() {
        #expect(read("faz um resumo do texto")?.isAboutText == true && read("escreva um resumo disso")?.isAboutText == true && read("write a summary of it")?.isAboutText == true)
        #expect(read("escreva um poema")?.isAboutText == false && read("escreva um resumo da história do Brasil")?.isAboutText == false)
        #expect(read("faz um resumo do texto", afterText: false)?.isAboutText == false)
        // More of a text that only the screen has: the words alone would write about nothing.
        #expect(read("escreve mais um parágrafo", afterText: false)?.isWhole == false && read("write another poem", afterText: false)?.isWhole == false)
    }

    @Test(arguments: [
        ("faz um poema maior", "poema"), ("mais uma estrofe", "estrofe"), ("maior", nil), ("make the poem longer", "poem"), ("faz um título pro poema", "poema"),
        ("escreve o poema na nota", "poema"), ("escreva isso na lista", nil), ("Escreva nas notas.", nil),
    ] as [(String, String?)])
    func theTextIsNamedAsItWasSaid(_ said: String, _ noun: String?) { #expect(read(said)?.noun == noun) }

    @Test func aPoemIsNoListAndATextIsAnyOfThem() {
        let sort = { WritingRequest.sort(of: $0) }
        #expect(sort("poema") == sort("poesia") && sort("poema") == sort("poem") && sort("e-mail".replacingOccurrences(of: "-", with: "")) == sort("mensagem"))
        #expect(sort("poema") != sort("lista") && sort("resumo") != sort("artigo") && sort("poema") != nil)
        #expect(sort("estrofe") == sort("poema") && sort("stanza") == sort("poem"), "a part of a poem, and of nothing else")
        for any in ["texto", "versao", "titulo", "frase", "text", "paragraph", nil] { #expect(sort(any) == nil) }
    }

    @Test(arguments: [
        ("Resume esse e-mail.", "resumo"), ("Summarize the message", "resumo"), ("Me conta um poema", "poema"), ("tell me a funny story", "story"),
        ("me dá uma lista dos e-mails", "lista"), ("write a summary of this email", "summary"), ("O que diz a mensagem?", nil), ("what does this long email say?", nil),
        ("qual é o título dessa história?", nil), ("Qual é a capital da Austrália?", nil),
    ] as [(String, String?)])
    func whatIsToldOfATextOnTheScreenIsAnother(_ said: String, _ noun: String?) {
        #expect(WritingRequest.noun(leftBy: said, isOfTheScreen: true) == noun)
    }

    @Test func whatNobodyReadIsNamedAnyway() {
        #expect(WritingRequest.noun(leftBy: "Me conta a história da Branca de Neve", isOfTheScreen: false) == "historia")
        #expect(WritingRequest.noun(leftBy: "me dá o e-mail de desculpas", isOfTheScreen: false) == "email")
    }

    @Test func whetherItIsTheSameTextMayNotBeKnown() {
        let same = { WritingRequest.isSame($0, as: $1) }
        #expect(same("poema", "poem") == true && same("estrofe", "poema") == true && same("lista", "poema") == false && same("estrofe", "lista") == false)
        for any in ["texto", "titulo", nil] { #expect(same(any, "poema") == nil && same(any, nil) == nil) }
        // Nobody said what the last one was: a stanza may be of it, and an e-mail is one of its own.
        for other in ["texto", nil] { #expect(same("estrofe", other) == true && same("email", other) == false) }
    }

    /// "Troca mar por lua" is about the text when "mar" is in it.
    @Test func whatIsSwappedHasToBeThere() {
        let asked = read("troca a palavra mar por lua")
        #expect(asked?.kind == .remake && asked?.fits("O mar acorda cedo", askedAs: "") == true && asked?.fits("A marca é boa", askedAs: "") == false)
        #expect(read("replace sea with moon")?.fits("The sea wakes", askedAs: "") == true)
    }

    // MARK: - What is wrong in a text

    /// It stands for the text, or for the one named after it.
    @Test(arguments: [
        ("Corrige os erros.", "Corrige o texto."), ("corrige os erros de português", "corrige o texto"), ("Corrige a ortografia.", "Corrige o texto."), ("corrija a gramática e a pontuação", "corrija o texto"),
        ("Corrige a ortografia do texto", "Corrige o texto"), ("corrige os erros desse resumo", "corrige esse resumo"), ("corrige os erros disso", "corrige isso"), ("corrige o meu português", "corrige o texto"),
        ("corrige os erros e deixa mais formal", "corrige o texto e deixa mais formal"), ("Você pode corrigir os erros?", "Você pode corrigir o texto?"),
        ("Fix the typos.", "Fix the text."), ("fix the spelling", "fix the text"), ("Fix the grammar and the punctuation.", "Fix the text."), ("correct all the mistakes", "correct the text"),
        ("fix any spelling mistakes", "fix the text"), ("fix the typos in the summary", "fix the summary"), ("fix the grammar in it", "fix it"), ("Fix my English", "Fix the text"),
    ])
    func whatIsWrongInATextIsTheText(_ said: String, _ same: String) {
        for afterText in [true, false] { #expect(FastPathEngine().writing(in: said, afterText: afterText) == FastPathEngine().writing(in: same, afterText: afterText), "\(afterText)") }
        #expect(FastPathEngine().writing(in: said, afterText: true)?.kind == .remake)
    }

    /// "The English summary" is a text with its own name, and "my English" is of the text there is.
    @Test func aTextMayBeToldByItsLanguage() {
        for (said, noun) in [("Fix the English summary", "summary"), ("Fix my French poem", "poem"), ("Fix my English", "text")] {
            #expect(FastPathEngine().writing(in: said, afterText: true)?.noun == noun, "\(said)")
        }
    }

    @Test(arguments: ["Revisa o texto.", "revise o texto", "Arruma o texto.", "ajeita o resumo", "conserta esse parágrafo", "Proofread the text.", "revisa os erros de digitação", "arruma a pontuação"])
    func otherVerbsThatPutATextRight(_ said: String) {
        let asked = FastPathEngine().writing(in: said, afterText: true)
        #expect(asked?.kind == .remake && asked?.isOfAText == true && asked?.isWhole == true && asked?.told.isEmpty == true, "\(String(describing: asked))")
    }

    /// Of a machine, of a room, of a day: no text is changed.
    @Test(arguments: [
        "Corrige o erro da impressora", "corrige o erro", "arruma a mesa", "arruma isso", "Arruma o quarto da Ana", "conserta o carro", "revisa a agenda de amanhã", "corrige os erros do carro",
        "Fix the printer", "fix the error on my car", "fix the errors in the engine", "fix the sink",
    ])
    func whatIsNoTextIsNotChanged(_ said: String) {
        for afterText in [true, false] { #expect(FastPathEngine().writing(in: said, afterText: afterText) == nil, "\(afterText)") }
    }
}
