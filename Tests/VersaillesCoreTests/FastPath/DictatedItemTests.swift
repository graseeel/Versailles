import Foundation
import Testing
@testable import VersaillesCore

/// "Cria uma nota escrito comprar pão": the words of a new item come with the request, and go to it as they were said.
@Suite("A new item asked for with its words")
struct DictatedItemTests {
    private let engine = FastPathEngine(appResolver: MacWithItemApps())

    private func place(_ text: String) -> TextPlace? { engine.textPlace(in: text) }

    @Test("All that was said for it, word by word", arguments: [
        ("Versailles, cria uma nota escrito teste do pão a pagar.", "teste do pão a pagar"),
        ("cria uma nota escrita leite e ovos", "leite e ovos"),
        ("cria uma nota com comprar pão escrito", "comprar pão"),
        ("Cria uma nota com comprar pão escrito nela.", "comprar pão"),
        ("cria uma nota que diga a chave ficou na gaveta", "a chave ficou na gaveta"),
        ("cria uma nota que diz a chave ficou na gaveta", "a chave ficou na gaveta"),
        ("cria uma nota com o texto comprar pão e pagar a luz", "comprar pão e pagar a luz"),
        ("cria uma nota com a frase devagar se vai ao longe", "devagar se vai ao longe"),
        ("cria uma nota onde diz não mexer", "não mexer"),
        ("cria uma nota onde está escrito não mexer", "não mexer"),
        ("faz uma nota falando comprar pão", "comprar pão"),
        ("cria uma nota dizendo comprar pão", "comprar pão"),
        ("cria uma nota: comprar pão", "comprar pão"),
        ("Nova nota: comprar pão. Ligar para a loja.", "comprar pão. Ligar para a loja."),
        ("por favor, cria uma nota escrito assim: comprar pão", "comprar pão"),
        ("cria uma nota nova escrito o seguinte: comprar pão", "comprar pão"),
        ("você pode criar uma nota escrito comprar pão", "comprar pão"),
        ("quero que você crie uma nota escrito comprar pão", "comprar pão"),
        ("faz pra mim uma nota escrito comprar pão", "comprar pão"),
        ("me cria uma nota aí escrito comprar pão", "comprar pão"),
        ("create a note that says call the bank", "call the bank"),
        ("Versailles, create a note saying call the bank.", "call the bank"),
        ("make a note with the words call the bank", "call the bank"),
        ("create a new note with call the bank written on it", "call the bank"),
        ("can you create a note that reads call the bank", "call the bank"),
        ("new note: call the bank", "call the bank"),
        // Other ways of asking for the same.
        ("agora me cria uma nota pra mim escrito tomar o remédio das oito", "tomar o remédio das oito"),
        ("Por favor, crie uma nota com a mensagem volto já", "volto já"), ("abre aí uma nota nova dizendo que o gás acabou", "o gás acabou"),
        ("quero uma nota escrito comprar pão", "comprar pão"), ("eu queria uma nota que dissesse feliz aniversário", "feliz aniversário"),
        ("cria uma nota em que esteja escrito não mexer", "não mexer"), ("cria uma nota que tá escrito não mexer", "não mexer"), ("faz uma nota com escrito não mexer", "não mexer"),
        ("cria uma nota com a seguinte frase: quem chega cedo ajuda", "quem chega cedo ajuda"), ("cria uma nota com: pão, leite e ovos", "pão, leite e ovos"),
        ("cria uma nota onde se lê não mexer", "não mexer"), ("create a note with the following text: buy milk", "buy milk"), ("create a note that has written do not touch", "do not touch"), ("cria uma nota com as palavras pão, leite e ovos", "pão, leite e ovos"),
        ("cria uma nota escrito por favor não mexer", "por favor não mexer"), ("cria uma nota escrito liga pro Pedro e paga a luz", "liga pro Pedro e paga a luz"),
        ("cria uma nota escrito oi", "oi"), ("cria uma nota com o texto: o que falta comprar", "o que falta comprar"), ("abre uma nota nova que diga comprar pão", "comprar pão"),
        ("Pode criar uma nota escrito mercado?", "mercado"), ("cria uma nota \"comprar pão\"", "comprar pão"), ("I'd like a note that says call the bank", "call the bank"), ("cria uma nota escrito nela comprar pão, por favor", "comprar pão"),
        ("create a note with the text buy milk, eggs and bread", "buy milk, eggs and bread"), ("I need a new note that says back in five minutes", "back in five minutes"),
        ("make me a note saying that the key is in the drawer", "the key is in the drawer"), ("add a note where it says do not touch", "do not touch"), ("create a note that says no smoking", "no smoking"),
        ("cria uma nota escrito comprar pão, pagar a luz e ligar pra loja", "comprar pão, pagar a luz e ligar pra loja"),
        // Something is said of what is named, or it is given as it goes: nothing for a model to find out.
        ("cria uma nota que diga o gás acabou", "o gás acabou"), ("cria uma nota dizendo a loja abre às nove", "a loja abre às nove"), ("cria uma nota falando a reunião é às dez", "a reunião é às dez"),
        ("cria uma nota falando que os meninos voltam às seis", "os meninos voltam às seis"), ("cria uma nota dizendo feliz dia das mães", "feliz dia das mães"),
        ("cria uma nota com a mensagem feliz dia das mães", "feliz dia das mães"), ("cria uma nota dizendo aniversário da Ana dia 5", "aniversário da Ana dia 5"),
        ("cria uma nota escrito os documentos do carro", "os documentos do carro"), ("cria uma nota com o texto: a capital da França", "a capital da França"),
        ("cria uma nota que diga meu voo foi cancelado", "meu voo foi cancelado"), ("create a note saying the key is in the drawer", "the key is in the drawer"),
        ("cria uma nota falando mais pão pra festa", "mais pão pra festa"), ("cria uma nota escrito hoje não posso, amanhã sim", "hoje não posso, amanhã sim"), ("cria uma nota escrito não, obrigado", "não, obrigado"),
        ("cria uma nota que diga o bolo queimou", "o bolo queimou"), ("cria uma nota escrito digo e repito não mexer", "digo e repito não mexer"),
    ])
    func words(_ text: String, _ words: String) {
        let place = place(text)
        #expect(place?.content == .words(words), "\(text): \(String(describing: place))")
        #expect(place?.kind == .note && place?.application == nil, "\(text)")
    }

    @Test("A document too, and where it goes may be said", arguments: [
        ("cria um documento escrito ata da reunião", NewItemKind.document, nil), ("create a document that says minutes", .document, nil),
        ("cria uma nota nas notas escrito ata da reunião", .note, "com.apple.Notes"),
    ] as [(String, NewItemKind, String?)])
    func kinds(_ text: String, _ kind: NewItemKind, _ bundleID: String?) {
        let place = place(text)
        #expect(place?.kind == kind && place?.application?.bundleID == bundleID, "\(text): \(String(describing: place))")
        guard case .words? = place?.content else { return #expect(Bool(false), "\(text): \(String(describing: place))") }
    }

    @Test("What creates nothing, or asks for a text to be made, or for what only the screen has", arguments: [
        "cria uma nota", "Cria uma nota.", "cria uma nota escrito", "tem uma nota escrito mercado", "tinha uma nota dizendo que ele saiu", "resume a nota onde diz comprar pão",
        "abre a nota que diz mercado", "apaga a nota escrito mercado", "ele criou uma nota escrito mercado", "cria uma nota com um poema", "cria uma nota com um poema escrito",
        "cria uma nota falando sobre o mar", "cria uma nota falando do projeto", "cria uma nota que fale sobre o mar", "cria uma nota escrito um poema sobre o mar",
        "cria uma nota com o texto dessa página", "cria uma nota com o texto selecionado", "cria uma nota com o texto que está na tela", "cria uma nota com a mensagem da Ana",
        "cria uma nota com o resumo dessa página", "cria uma nota que diga quanto custa a obra", "cria uma nota dizendo isso", "cria uma nota com isso escrito",
        "cria uma nota com a data escrita", "cria uma nota escrita em inglês sobre o mar", "o que acontece se eu criar uma nota escrito mercado?",
        "there is a note that says market", "open the note that says market", "create a note about the sea", "create a note with a poem", "create a note with the text of this page",
        "create a note with the text on the screen", "create a note that says how much it costs", "create a note saying this",
        // One more order comes after the words, which the model does.
        "cria uma nota escrito comprar pão e abre o Safari", "cria uma nota dizendo comprar pão e depois fecha as notas", "create a note that says milk and eggs and then open Safari",
        "cria uma nota escrito comprar pão e pagar a luz e depois abre o Safari",
        "cria uma nota escrito minha senha é girassol42", "cria uma nota: o cartão termina em 42", "create a note that says my password is sunflower42",
        "cria uma nota com o texto em negrito", "cria uma nota escrito em inglês", "cria uma nota que diga que horas são", "vi uma nota que dizia mercado",
        // A subject is for a model to write of.
        "faz um documento falando mal do prefeito", "cria uma nota falando os ingredientes do bolo de cenoura", "cria uma nota que diga a capital da França",
        "cria uma nota com a frase mais famosa do Einstein", "cria uma nota falando bem da empresa", "cria uma nota dizendo as capitais do Brasil", "cria uma nota que diga o preço do dólar hoje",
        "cria uma nota falando tudo sobre o mar", "cria uma nota com a frase célebre do Einstein", "cria uma nota falando a diferença entre gato e cachorro", "cria uma nota dizendo minhas metas do ano",
        "cria uma nota que diga as contas para pagar", "cria uma nota falando rapidamente do projeto", "quero uma nota que diz a verdade", "cria uma nota falando um pouco da obra",
        "cria uma nota que fale a idade da Ana", "cria uma nota dizendo o preço da compra do mês", "create a note that says the capital of France", "create a note saying the ingredients of a carrot cake",
        "create a note saying everything about whales", "cria uma nota falando as coisas que preciso comprar", "cria uma nota dizendo os livros que a Ana indicou",
        // Nor are words the person takes back on the way: the model tells what they kept.
        "cria uma nota escrito reunião com a Ana, não, com a Bia", "cria uma nota dizendo consulta na terça, aliás, na quarta", "cria uma nota: comprar pão, quer dizer, leite",
        "create a note that says lunch with Ana, I mean, with Bia",
        "quero a nota que diz mercado", "eu criei uma nota dizendo que ele saiu", "não cria uma nota dizendo comprar pão", "quero ver uma nota dizendo mercado",
    ])
    func none(_ text: String) {
        if case let .words(words)? = place(text)?.content { Issue.record("\(text): \(words)") }
    }

    @Test("The assistant's name in it is written as it is", arguments: [
        ("cria uma nota escrito teste Versalles a pagar", "teste Versailles a pagar"), ("cria uma nota escrito testar o Versalhes", "testar o Versailles"),
        ("cria uma nota escrito viagem a Versalhes", "viagem a Versalhes"), ("cria uma nota escrito Palácio de Versalhes", "Palácio de Versalhes"),
        ("cria uma nota escrito ligar pro Veraci", "ligar pro Veraci"), ("cria uma nota escrito visitar Versalhes em maio", "visitar Versalhes em maio"),
        ("cria uma nota escrito viagem a Versalles", "viagem a Versalles"),
    ])
    func name(_ text: String, _ words: String) {
        #expect(place(text)?.content == .words(words), "\(text): \(String(describing: place(text)))")
    }
}

/// What a model types for a new item is held against the words that were said for it.
@Suite("The words said for an item, typed by a model")
struct DictatedItemTypedTests {
    @Test("What it left out is put back", arguments: [
        ("cria uma nota escrito teste Versalles a pagar", "Versalles a pagar", "teste Versailles a pagar"), ("cria uma nota escrito teste Versalles a pagar", "teste a pagar", "teste Versailles a pagar"),
        ("cria um lembrete dizendo ligar pra loja amanhã cedo", "loja amanhã cedo", "ligar pra loja amanhã cedo"), ("anota aí: comprar pão e leite", "pão e leite", "comprar pão e leite"),
        ("anota que a reunião mudou pra sexta", "Mudou pra sexta", "a reunião mudou pra sexta"), ("cria uma nota pra Ana escrito volto às 8", "às oito", "volto às 8"),
        ("create a reminder that says call the bank today", "The bank today", "call the bank today"),
        ("cria uma nota escrito comprar pão e abre o Safari", "pão", "comprar pão"),
        // A "não" that opens the words denies them, and an "e" between two of the same kind keeps both.
        ("cria um lembrete dizendo não esquecer o guarda-chuva", "Esquecer o guarda-chuva", "não esquecer o guarda-chuva"), ("cria um lembrete dizendo ligar pra Ana e pra Bia", "Ligar pra Bia", "ligar pra Ana e pra Bia"),
        ("cria um lembrete dizendo ligar no banco amanhã cedo", "banco amanhã cedo", "ligar no banco amanhã cedo"),
    ])
    func putBack(_ asked: String, _ typed: String, _ whole: String) { #expect(DictatedItem.whole(typed, asked: asked) == whole, "\(DictatedItem.whole(typed, asked: asked))") }

    @Test("What it wrote whole, its own way or for something else stays", arguments: [
        ("cria uma nota escrito comprar pão e leite", "Comprar pão e leite."), ("cria uma nota escrito pão, leite e ovos", "- pão\n- leite\n- ovos"),
        ("cria um lembrete dizendo ligar pra loja amanhã às 10", "10"), ("cria uma nota escrito comprar pão rapidinho", "Comprar pão"), ("cria uma nota com um poema curto sobre o mar", "o mar"), ("cria uma nota com o resumo desta página", "página"),
        ("anota quanto custa a obra", "a obra"), ("anota aí: minha senha é girassol42", "senha é girassol42"), ("escreve comprar pão e leite", "leite"), ("tem uma nota escrito comprar pão", "pão"), ("cria uma nota escrito comprar pão", "Preciso comprar pão"),
    ])
    func stays(_ asked: String, _ typed: String) { #expect(DictatedItem.whole(typed, asked: asked) == typed, "\(DictatedItem.whole(typed, asked: asked))") }

    @Test("What the person took back, stumbled on or said twice is not", arguments: [
        ("cria um lembrete dizendo reunião com a Ana, não, com a Bia", "Reunião com a Bia"), ("cria um lembrete dizendo consulta na terça, aliás, na quarta", "Consulta na quarta"),
        ("cria um lembrete dizendo reunião amanhã na sala 3, digo, sala 4", "Reunião amanhã na sala 4"), ("anota aí: levar os documentos do carro para a Ana, na verdade para a Bia", "Levar os documentos do carro para a Bia"),
        ("anota aí: pagar a conta de luz hoje, quer dizer, amanhã", "Pagar a conta de luz amanhã"), ("anota aí: comprar pão e leite no mercado, ou melhor, na padaria", "Comprar pão e leite na padaria"),
        ("cria um lembrete dizendo então, comprar pão", "Comprar pão"), ("anota aí: tipo, comprar pão e leite", "Comprar pão e leite"), ("cria um lembrete dizendo olha, ligar pra loja", "Ligar pra loja"),
        ("anota aí: reunião na terça não quarta", "Reunião na quarta"), ("cria um lembrete dizendo consulta na terça, na quarta", "Consulta na quarta"), ("anota aí: comprar comprar pão", "Comprar pão"), ("anota aí: ligar pra ligar pra loja", "Ligar pra loja"),
        ("create a reminder that says lunch with Ana, I mean, with Bia today", "Lunch with Bia today"), ("create a reminder saying lunch with Ana, no, Bia", "Lunch with Bia"),
        ("create a reminder saying dentist on Monday, sorry, Tuesday", "Dentist on Tuesday"),
        // Nor is anything held against a subject, which the model writes of.
        ("cria uma nota falando os ingredientes do bolo", "Ingredientes do bolo"),
    ])
    func tookBack(_ asked: String, _ typed: String) { #expect(DictatedItem.whole(typed, asked: asked) == typed, "\(DictatedItem.whole(typed, asked: asked))") }

    @Test("In two steps, nothing is typed twice")
    func inTwoSteps() {
        let asked = "cria uma nota escrito Feira comprar pão e leite"
        #expect(DictatedItem.whole("Feira", asked: asked) == "Feira")
        #expect(DictatedItem.whole("comprar pão e leite", asked: asked, after: "Feira\n") == "comprar pão e leite")
        #expect(DictatedItem.whole("pão e leite", asked: asked, after: "Feira\n") == "comprar pão e leite")
        #expect(DictatedItem.whole("leite", asked: asked, after: "Feira\ncomprar pão\n") == "leite")
    }
}

/// "Pesquisa sobre o Arthur Morgan": the article is of the sentence, and the name goes without it.
@Suite("The subject of a search and its article")
struct SearchSubjectTests {
    private func query(_ text: String) -> String? {
        SearchSites.webSearchPage(forUtterance: text).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first?.value }
    }

    @Test("An article written as part of the sentence stays out", arguments: [
        ("pesquisa sobre o Arthur Morgan", "Arthur Morgan"), ("Pesquisa sobre a Marie Curie.", "Marie Curie"), ("pesquisa sobre os Beatles", "Beatles"),
        ("search about the Beatles", "Beatles"), ("search for the Eiffel Tower", "Eiffel Tower"), ("pesquisa a Revolução Francesa", "Revolução Francesa"),
        ("pesquisa sobre as Olimpíadas de 2032", "Olimpíadas de 2032"), ("pesquisa sobre o Machado de Assis", "Machado de Assis"),
        ("pesquisar por o iPhone 17", "iPhone 17"), ("pesquisa sobre a ONU", "ONU"), ("googla o Neymar", "Neymar"), ("pesquisa sobre a Tarsila do Amaral por favor", "Tarsila do Amaral"),
        ("pesquisa na internet sobre o Rio de Janeiro", "Rio de Janeiro"), ("look up the French Revolution", "French Revolution"),
    ])
    func leaves(_ text: String, _ subject: String) { #expect(query(text) == subject, "\(text): \(query(text) ?? "nil")") }

    @Test("One of the name stays, and so does what only makes sense with it", arguments: [
        ("pesquisa O Senhor dos Anéis", "O Senhor dos Anéis"), ("pesquisa sobre A Viagem de Chihiro", "A Viagem de Chihiro"), ("pesquisa Os Lusíadas", "Os Lusíadas"),
        ("search for The Last of Us", "The Last of Us"), ("pesquisa sobre O Globo", "O Globo"), ("pesquisa sobre A Fazenda", "A Fazenda"),
        ("pesquisa o preço do dólar", "o preço do dólar"), ("pesquisa a previsão do tempo", "a previsão do tempo"), ("pesquisa o que é fotossíntese", "o que é fotossíntese"),
        ("pesquisa a que horas abre o mercado", "a que horas abre o mercado"), ("pesquisa Arthur Morgan", "Arthur Morgan"), ("pesquisa sobre um Galaxy", "um Galaxy"),
        ("pesquisa sobre a viagem de Chihiro", "a viagem de Chihiro"), ("pesquisa sobre A Hora da Estrela", "A Hora da Estrela"), ("search for The Weeknd", "The Weeknd"), ("pesquisa sobre o X", "o X"),
        // The "the" of a name said in Portuguese is of the name.
        ("pesquisa the Office", "the Office"), ("pesquisa sobre the Crown", "the Crown"),
        ("pesquisa o melhor celular de 2026", "o melhor celular de 2026"), ("search for the best pizza in Porto", "the best pizza in Porto"),
    ])
    func stays(_ text: String, _ subject: String) { #expect(query(text) == subject, "\(text): \(query(text) ?? "nil")") }

    @Test("In a site said by name as well", arguments: [
        ("pesquisa sobre o Arthur Morgan na Wikipédia", "search=Arthur%20Morgan"), ("entra na Wikipédia e pesquisa sobre a Marie Curie", "search=Marie%20Curie"),
        ("pesquisa O Globo na Wikipédia", "search=O%20Globo"), ("pesquisa sobre o cortiço na Wikipédia", "search=o%20corti%C3%A7o"), ("coloca O Rappa no YouTube", "search_query=O%20Rappa"),
    ])
    func named(_ text: String, _ item: String) {
        let request = SearchSites.request(words: TextNormalizer.words(TextNormalizer.normalize(text)), original: text)
        guard case let .openURL(page)? = request?.action else { Issue.record("\(text)"); return }
        #expect(page.absoluteString.hasSuffix(item), "\(text): \(page)")
    }
}
