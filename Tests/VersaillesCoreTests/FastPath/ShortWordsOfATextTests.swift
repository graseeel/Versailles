import Testing
@testable import VersaillesCore

/// What is said of a text in a few words, and with no text named.
@Suite("A text laid out another way, in a few words")
struct ShortWordsOfATextTests {
    private let engine = FastPathEngine()

    @Test(arguments: [
        "Põe um embaixo do outro.", "coloca um por linha", "Um por linha.", "um em cada linha", "deixa cada um numa linha", "bota os itens um embaixo do outro", "coloca em ordem alfabética", "Em ordem alfabética, por favor.",
        "agora em ordem alfabética", "ordena alfabeticamente", "ordena essa lista", "coloca a lista em ordem alfabética", "em lista", "transforma isso em lista", "põe em tópicos", "com números", "numera", "numera os itens",
        "separa por vírgula", "separado por vírgulas", "tudo em maiúscula", "deixa tudo em letra maiúscula", "coloca em caixa alta", "junta tudo numa linha só", "você pode pôr um embaixo do outro",
        "um debaixo do outro", "põe uma coisa embaixo da outra", "bota cada coisa numa linha", "tudo maiúsculo", "deixa a lista toda em ordem alfabética", "organiza em ordem alfabética", "põe uma embaixo da outra", "enumera", "bota tudo na mesma linha",
        "all caps", "everything on one line", "organize them in alphabetical order",
        "one per line", "put one under the other", "Put each one on its own line.", "in alphabetical order", "sort it alphabetically", "sort the list", "number them", "as a list", "make it all caps in one line", "separated by commas", "in uppercase",
    ])
    func isOfTheText(_ said: String) {
        let asked = engine.writing(in: said, afterText: true)
        #expect(asked?.kind == .remake && asked?.layout != nil && asked?.isOfAText == true && asked?.isWhole == true && asked?.mayBeOf == .things, "\(String(describing: asked))")
        #expect(TextIntent(said) == .revise && engine.writing(in: said, afterText: false)?.layout == nil)
    }

    @Test func arrumaIsHowTheWordsGoToo() { #expect(engine.writing(in: "arruma em ordem alfabética", afterText: true)?.layout == .init(isSorted: true) && engine.writing(in: "arruma a casa", afterText: true)?.layout == nil) }

    /// Of the table, of the windows and of the files, or one more thing in the text.
    @Test(arguments: [
        "põe um copo embaixo do outro", "bota um do lado do outro", "coloca uma do lado da outra", "põe as janelas uma embaixo da outra", "põe o leite embaixo do arroz", "põe os pratos um embaixo do outro", "coloca embaixo do outro",
        "coloca os arquivos em ordem alfabética", "põe em ordem", "põe na lista", "put it on the list", "põe uma linha embaixo", "coloca mais uma linha", "faz uma lista", "bota a música em lista", "junta tudo", "ordena", "separa",
        "um copo embaixo do outro", "put the windows side by side", "put one next to the other", "sort by date", "ordena por data", "divide a conta", "escreve em maiúscula", "põe uma coisa em baixo", "organiza a mesa", "organiza os arquivos por data", "a primeira letra maiúscula",
    ])
    func isOfNoText(_ said: String) { #expect(engine.writing(in: said, afterText: true)?.layout == nil) }

    @Test(arguments: ["Sem emoji.", "sem emojis", "agora sem emoji", "sem aspas", "sem o título", "sem a última frase", "without emojis", "without the last line"])
    func withoutAPart(_ said: String) {
        let asked = engine.writing(in: said, afterText: true)
        #expect(asked?.isOfAPart == true && asked?.isOfAText == true && asked?.kind == .remake && TextIntent(said) == .erase)
    }

    @Test(arguments: ["sem palavras", "sem açúcar", "sem linha", "sem problema", "sem comentários", "without you", "without a doubt", "sem título de eleitor"])
    func withoutAnythingElse(_ said: String) { #expect(engine.writing(in: said, afterText: true) == nil) }

    // MARK: - One more thing in the list

    @Test(arguments: [
        ("Bota macarrão no final.", ["macarrão"], false), ("bota o macarrão no final", ["macarrão"], false), ("Versailles, põe café e açúcar no fim", ["café", "açúcar"], false), ("coloca pão de queijo na lista", ["pão de queijo"], false),
        ("adiciona sal, café e pão na lista", ["sal", "café", "pão"], false), ("acrescenta guarda-chuva no final da lista", ["guarda-chuva"], false), ("bota ligar pra Ana no começo", ["ligar pra Ana"], true),
        ("por favor inclui a Bia no final", ["Bia"], false), ("Add pasta to the list.", ["pasta"], false), ("put salt and pepper at the end", ["salt", "pepper"], false), ("add olive oil at the top", ["olive oil"], true),
        ("coloca 2 kg de arroz na lista", ["2 kg de arroz"], false), ("bota Coca-Cola embaixo", ["Coca-Cola"], false), ("put pasta at the end", ["pasta"], false),
        ("acrescenta macarrão", ["macarrão"], false), ("adiciona café também", ["café"], false), ("inclui o João", ["João"], false), ("bota macarrão aí no final", ["macarrão"], false), ("põe também o arroz e o feijão no final", ["arroz", "feijão"], false), ("adiciona macarrão nela", ["macarrão"], false),
        ("anota macarrão na lista", ["macarrão"], false), ("joga macarrão lá no final", ["macarrão"], false), ("põe macarrão por último", ["macarrão"], false), ("Also add some pasta to the list.", ["pasta"], false), ("add rice to it", ["rice"], false), ("add milk and eggs", ["milk", "eggs"], false),
    ])
    func goesIn(_ said: String, _ items: [String], _ first: Bool) {
        let asked = engine.addition(in: said), added = asked?.added
        #expect(added?.items == items && added?.isAtTheTop == first && asked?.isOfAPart == true)
    }

    @Test(arguments: [
        "põe um coração no final", "bota a data no final", "coloca um ponto no final", "põe ponto de exclamação no final", "põe o cursor no final", "bota isso no final", "põe a janela embaixo", "coloca meu nome no final", "bota o telefone da Ana no final",
        "bota macarrão", "bota macarrão no fogo", "coloca mais uma linha no final", "põe o volume no topo", "vai pro final", "put a heart at the end", "put it at the end", "add the date at the end", "bota macarrão no final?",
        "põe um título no começo", "coloca a música no começo", "tira o macarrão da lista", "escreve macarrão no final",
        "adiciona 5 minutos", "adiciona um contato", "adiciona aos favoritos", "adiciona ele", "adiciona legenda", "acrescenta que eu vou chegar tarde", "add him to the group", "adiciona leite na lista de compras", "põe também a data no final", "bota pão e a data no final", "bota aí no final", "anota macarrão", "joga a bola",
    ])
    func goesInNoList(_ said: String) { #expect(engine.addition(in: said) == nil) }

    // MARK: - After the name

    @Test(arguments: [
        "agora em inglês", "em espanhol", "Sem emoji.", "now in English", "in French", "um por linha", "em ordem alfabética", "agora em português, por favor", "tudo em maiúscula", "one per line", "without emojis", "shorter", "pro italiano",
    ])
    func onlySaysHow(_ said: String) {
        #expect(CalledByName.saysOnlyHow(said, paused: true) && CalledByName.reading(of: said, paused: true) == .unclear)
    }

    /// Talk about the name, and what already was an order or a question.
    @Test(arguments: [
        "em inglês se escreve igual", "agora em reforma, reabre em março", "agora em inglês eu não sei falar", "em obras", "em francês é uma palavra só", "a residência dos reis", "maior", "em inglês?", "sem palavras", "em ordem",
        "now in English translation at last", "in French history", "sem visitantes", "linda", "abre o Notas", "mais curto",
    ])
    func saysSomethingElse(_ said: String) { #expect(!CalledByName.saysOnlyHow(said, paused: true)) }

    @Test func withNoPauseItIsABook() {
        #expect(!CalledByName.saysOnlyHow("em inglês", paused: false) && CalledByName.saysOnlyHow("agora em inglês", paused: false) && CalledByName.saysOnlyHow("now in English", paused: false))
    }
}
