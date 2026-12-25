import Testing
@testable import VersaillesCore

/// What is said to somebody and what tells something are no things to go in a list, with a verb or with none.
@Suite("What is no thing of a list")
struct NoThingOfAListTests {
    private let engine = FastPathEngine()
    private func items(_ said: String, after earlier: String? = "Bota macarrão no final.") -> [String]? { engine.addition(in: said, after: earlier)?.added?.items }

    @Test(arguments: [
        "coloca te amo no final", "bota me avisa no final", "põe se cuida no final", "coloca amo você no final", "bota me liga no fim", "põe te espero no final", "coloca saudades de você no final", "bota nos vemos no final",
        "coloca fica com Deus no final", "põe conto com você no final", "add love you at the end", "put call me at the end", "add take care at the end", "put miss you at the end", "add see you at the end", "put let me know at the end",
        "add all the best at the end", "put text me at the end", "bota conta comigo no final", "bota sinto sua falta no final", "bota tamo junto no final", "bota desculpa a demora no final", "add talk soon at the end", "add have a nice day at the end",
        "add sorry for the delay at the end", "add lots of love at the end",
    ])
    func whatIsSaidToSomebody(_ said: String) { #expect(items(said) == nil, "\(items(said) ?? [])") }

    @Test(arguments: [
        ("coloca ligar pra ela no final", "ligar pra ela"), ("bota me matricular na academia no final", "me matricular na academia"), ("bota chá de camomila no final", "chá de camomila"), ("põe mel no final", "mel"),
        ("bota buscar o terno no final", "buscar o terno"), ("add call the bank at the end", "call the bank"), ("put take out the trash at the end", "take out the trash"), ("bota cera de carro no final", "cera de carro"),
        ("bota mandar e-mail pra Ana na lista", "mandar e-mail pra Ana"),
    ])
    func whatIsAThing(_ said: String, _ thing: String) { #expect(items(said) == [thing], "\(items(said) ?? [])") }

    /// Of what they say it is the end, or nothing.
    @Test(arguments: [
        ("coloca pilha no final da nota", WritingRequest.Added.Whole.text), ("põe pilha embaixo de tudo", .text), ("acrescenta pilha no fim do e-mail", .text), ("bota pilha no fim da página", .text), ("bota pilha no topo do meu texto", .text),
        ("add batteries to the bottom of the document", .text), ("put batteries at the end of the page", .text), ("bota pilha no final da lista", .list), ("bota pilha na lista", .list), ("add batteries to the end of the list", .list),
        ("bota pilha embaixo da lista", .list), ("bota pilha no final", nil), ("bota pilha no final dela", nil), ("adiciona pilha", nil), ("bota pilha por último", nil), ("put batteries at the end", nil),
    ])
    func theEndOfWhat(_ said: String, _ whole: WritingRequest.Added.Whole?) {
        let added = engine.addition(in: said)?.added
        #expect(added?.items.count == 1 && added?.whole == whole, "\(String(describing: added))")
    }

    /// "É" is no "e", and a sentence has a verb.
    @Test(arguments: [
        "e a carne é cara", "e o arroz acabou", "e as crianças também vêm", "e o pessoal também vem", "e aí ele foi", "e depois a gente vê", "e a carne tá cara", "e o leite também acabou", "bota a carne é cara no final", "e leite também serve", "and tea also helps",
        "and the kids are coming too", "and the meat is expensive", "and the milk ran out",
    ])
    func aSentenceIsNone(_ said: String) { #expect(items(said) == nil, "\(items(said) ?? [])") }
}
