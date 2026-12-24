import Testing
import VersaillesCore

@Suite("What the words ask to delete")
struct AskedDeletionTests {
    private let listed = ["Compras do mês", "Reunião de equipe", "Pão e leite", "Ana"]

    @Test("some of the text the person is in", arguments: [
        "Apaga a última estrofe.", "Não, espera, apaga isso.", "apaga", "apaga tudo", "apaga o que eu escrevi na nota", "limpa o campo", "tira a última frase da nota",
        "apaga o último item da lista", "apaga o rascunho", "abre a nota e apaga o segundo verso", "Delete the last stanza.", "No, wait, delete that.", "erase everything",
        "clear the text", "take out the last line of the note", "delete the draft", "remove the title",
    ])
    func text(_ said: String) {
        #expect(AskedDeletion.isOfText(said, besides: listed))
        #expect(!AskedDeletion.isOfAnItem(said, among: listed))
    }

    @Test("a thing that is kept on its own is no text", arguments: [
        "apaga a nota Receita", "apaga esse e-mail", "apaga este email", "deleta a conversa", "remove o arquivo", "apaga todas as notas", "exclui a última mensagem",
        "apaga o contato", "apaga a primeira tarefa", "apaga o evento de amanhã cedo", "delete the note", "delete this email", "remove the budget file",
        "erase my last message", "apaga esse parágrafo e apaga a nota",
        // By a name that is in a list on the screen.
        "apaga a Compras do mês", "apaga Reunião de equipe", "apaga a Ana", "delete Compras do mês",
    ])
    func item(_ said: String) {
        #expect(!AskedDeletion.isOfText(said, besides: listed))
        let isOneBeingWritten = ["exclui a última mensagem", "erase my last message"].contains(said)
        #expect(AskedDeletion.isOfAnItem(said, among: listed) != isOneBeingWritten)
    }

    @Test("nothing to delete, or not now", arguments: [
        nil, "Não, melhor amanhã cedo.", "seleciona tudo", "não apaga isso", "apaga isso amanhã", "como apagar um texto?", "apaga isso. Deixa pra lá.",
        "No, tomorrow morning is better.", "don't delete it", "tira um print",
    ] as [String?])
    func nothing(_ said: String?) {
        #expect(!AskedDeletion.isOfText(said, besides: []))
        #expect(!AskedDeletion.isOfAnItem(said, among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: []))
    }

    @Test("the item that is selected, pointed at", arguments: [
        "apaga isso", "Joga isso no lixo.", "joga fora esse arquivo", "manda esse e-mail pro lixo", "apaga esse aqui", "exclui esta nota", "apaga ele", "apaga o arquivo selecionado",
        "Put it in the trash.", "delete this one", "delete this file", "trash that", "throw this away", "delete the selected note", "apaga esse arquivo da pasta Fotos",
    ])
    func pointed(_ said: String) {
        #expect(AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
        #expect(AskedDeletion.isOfSelectedItem(said, named: nil, among: []))
    }

    @Test("the item that is selected, by its name", arguments: [
        ("apaga o Contrato", "Contrato.pdf"), ("apaga o arquivo contrato por favor", "Contrato.pdf"), ("joga o relatório final no lixo", "Relatório final.pdf"),
        ("apaga a nota pão e leite", "Pão e leite"), ("apaga a nota chamada Compras do mês", "Compras do mês"), ("exclui a conversa da Ana", "Ana"),
        ("delete the budget file", "Budget.xlsx"), ("put the budget in the trash", "Budget.xlsx"), ("delete the note called Trip to Rome", "Trip to Rome"),
    ])
    func named(_ said: String, _ name: String) {
        #expect(AskedDeletion.isOfSelectedItem(said, named: name, among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Outra coisa", among: []))
        #expect(!AskedDeletion.isOfSelectedItem(said, named: nil, among: []))
    }

    @Test("something else than the item that is selected", arguments: [
        "apaga o arquivo", "apaga a nota", "apaga", "apaga esses arquivos", "apaga tudo isso", "apaga o próximo", "apaga esse outro", "apaga este parágrafo", "apaga a última linha",
        "apaga o contrato antigo", "apaga o contrato e o recibo", "esvazia o lixo", "delete the file", "delete these", "delete them all", "delete the other one", "delete this word",
        "delete the old contrato", "put them in the trash",
    ])
    func somethingElse(_ said: String) {
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
    }

    @Test("pointed at, but by the name of another one in the list", arguments: ["apaga essa Compras do mês", "apaga essa Ana", "delete this Reunião de equipe"])
    func another(_ said: String) {
        #expect(!AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: listed))
        #expect(AskedDeletion.isOfSelectedItem(said, named: "Contrato.pdf", among: []))
    }
}
