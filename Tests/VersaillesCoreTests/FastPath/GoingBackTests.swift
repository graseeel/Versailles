import Testing
@testable import VersaillesCore

/// "Volta como estava" is of the text that was just changed, and of nothing else.
@Suite("A text as it was before")
struct GoingBackTests {
    private static let engine = FastPathEngine()

    @Test(arguments: [
        "Volta como estava.", "volta como tava", "Volta como estava antes.", "volta do jeito que tava", "volta pro que era antes", "Volta ao que era.",
        "deixa como estava", "deixa como era antes", "deixa que nem tava", "deixa do jeito que tava", "bota do jeito que estava", "põe como tava antes",
        "Desfaz isso.", "desfaz isso aí", "desfaz essa mudança", "desfaz a última alteração", "Desfaça, por favor, essa alteração.", "desfaz o que você fez", "desfaz essa tradução",
        "volta o de antes", "Volta o anterior.", "volta pra versão anterior", "Retorne à versão anterior, por favor.", "quero o de antes", "prefiro o de antes", "Prefiro como estava.",
        "me devolve o texto de antes", "põe o antigo de volta", "traz de volta o que tava", "coloca de volta como era", "volta atrás", "volta mais uma",
        "Não gostei, volta como estava.", "não gostei volta como estava", "não, volta como tava", "Não gostei. Desfaz.", "Eu não gostei, desfaz", "não gostei, volta", "ficou pior, volta como estava", "ficou ruim, desfaz",
        "tava melhor antes", "Estava melhor antes.", "era melhor como estava", "gostei mais do anterior", "preferia como tava",
        "Você pode voltar como estava?", "pode voltar pro anterior?", "Versailles, volta como estava", "Ei Versailles, desfaz isso", "o de antes", "como estava antes", "a versão anterior", "volta a ser como era",
        "volta o recado como estava", "deixa a lista como era", "restaura o texto anterior", "queria que voltasse como estava", "faz voltar como tava antes",
    ])
    func portuguese(_ said: String) { #expect(Self.engine.goingBack(in: said) == .last) }

    @Test(arguments: [
        "Put it back.", "put it back how it was", "Put it back the way it was, please.", "put that back", "change it back", "Can you change it back?", "Undo that.", "undo this", "undo it",
        "undo the last change", "undo what you did", "Undo your changes.", "revert that", "Revert it, please.", "revert to the previous version", "go back to the previous version",
        "go back to how it was", "go back to the old one", "bring back the old one", "bring the old version back", "Restore the previous text.", "make it like it was", "make it how it was before",
        "leave it the way it was", "leave it as it was", "I want the old one back", "give me the previous version", "I liked it better before.", "it was better before", "I preferred the old one",
        "the previous one", "the way it was", "No, put it back.", "I don't like it, put it back", "no, undo that", "take it back to how it was", "can we go back to the way it was", "keep it how it was",
    ])
    func english(_ said: String) { #expect(Self.engine.goingBack(in: said) == .last) }

    @Test(arguments: [
        "Volta o primeiro.", "volta pro primeiro", "volta a primeira versão", "volta pra primeira", "quero a primeira versão", "volta pro original", "Volta ao texto original.", "deixa o original",
        "desfaz tudo", "desfaz todas as mudanças", "volta como era no começo", "volta como tava no início", "restaura o original", "prefiro o original", "o original",
        "Undo everything.", "undo all of that", "go back to the first one", "bring back the original", "I want the original", "restore the first version", "put the original back", "go back to the first version",
        "revert everything", "put it back the way it was at the start",
    ])
    func allTheWay(_ said: String) { #expect(Self.engine.goingBack(in: said) == .first) }

    /// The command of the application, what is not to be done, a question, what is to be written, and what is of another thing.
    @Test(arguments: [
        "desfaz", "Desfazer.", "desfaz, por favor", "undo", "Undo, please.", "volta", "volta aí", "go back", "Go back.", "back", "volta aqui", "não", "não gostei",
        "não desfaz isso", "não volta como estava", "nunca desfaz isso", "don't undo that", "do not put it back", "don't change it back",
        "deixa como está", "deixa assim", "leave it as it is", "keep it like this", "como estava antes?", "como era?", "what was it before?", "o que tinha antes?",
        "volta pra página anterior", "volta a música anterior", "volta 10 segundos", "volta pro começo", "volta pra aba anterior", "volta o volume como estava", "volta a janela como estava",
        "go back to the previous page", "previous song", "go back ten seconds", "put the window back", "restore the window", "bring back the tab I closed", "take me back to the start page", "go back to the top",
        "desfaz a mala", "desfaz o pedido", "desfaz a amizade com a Lia", "undo the purchase", "restaura o backup", "devolve o dinheiro", "quero o primeiro", "deixa o primeiro", "I want the first one",
        "escreve como era antes", "digita volta como estava", "escreve: volta como estava", "type put it back", "write that it was better before", "escreve \"volta como estava\"",
        "quero outro", "faz outro", "faz mais formal", "volta a escrever", "volta amanhã", "mostra como estava antes", "deixa o texto como era o do João", "me lembra como era antes",
        "volta pro texto", "deixa mais curto", "put it in the document", "put it at the end", "make it better", "make it shorter", "change it", "take it out", "melhor", "e antes disso?",
        "volta pra minha mensagem", "a primeira", "o primeiro", "the first one", "o anterior ficou com o Pedro", "traz o café de volta", "desliga isso", "apaga isso",
    ])
    func whatIsOfAnotherThing(_ said: String) { #expect(Self.engine.goingBack(in: said) == nil) }
}
