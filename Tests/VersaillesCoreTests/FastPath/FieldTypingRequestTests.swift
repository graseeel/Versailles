import Foundation
import Testing
@testable import VersaillesCore

/// "digita X no campo de busca": the text, the field and what comes after, told apart by the words alone.
@Suite("Typing into a field by its name: the words")
struct FieldTypingRequestTests {
    private let engine = FastPathEngine()

    private func said(_ text: String) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "keyboard")
    }

    private func read(_ text: String) -> FieldTypingRequest? { engine.fieldTyping(in: said(text)) }

    @Test("the search field, however it is called", arguments: [
        "digita receita de bolo no campo de busca", "escreve receita de bolo na busca", "coloca receita de bolo na barra de pesquisa",
        "põe receita de bolo na caixa de pesquisa", "digite receita de bolo no campo busca", "type receita de bolo in the search field",
        "write receita de bolo in the search box", "type receita de bolo into the search bar", "digita no campo de busca receita de bolo",
        "Versailles, digita receita de bolo no campo de busca.", "por favor digita receita de bolo na busca", "digita receita de bolo, no campo de busca",
        "digita receita de bolo no campo de busca por favor", "digita no campo de pesquisa: receita de bolo",
    ])
    func search(_ text: String) throws {
        let request = try #require(read(text), "\(text)")
        #expect(request.text == "receita de bolo", "\(text)")
        #expect(request.field == .search, "\(text)")
        #expect(request.ending == nil, "\(text)")
    }

    @Test("a field by its name", arguments: [
        ("escreve João Teste no campo Nome", "João Teste", "nome"), ("digita São Paulo no campo de cidade", "São Paulo", "cidade"),
        ("write John Smith in the Name field", "John Smith", "name"), ("type hello in the field Subject", "hello", "subject"),
        ("coloca 25 no campo Idade", "25", "idade"), ("digita Ana no campo nome completo", "Ana", "nome completo"),
        ("digita gabi@exemplo.test no campo E-mail", "gabi@exemplo.test", "e mail"),
        ("escreve Olá, tudo bem? no campo Mensagem", "Olá, tudo bem?", "mensagem"), ("digita vinte e cinco no campo Idade", "vinte e cinco", "idade"),
        ("digita C++ & Rust no campo Linguagens", "C++ & Rust", "linguagens"), ("digita o que é fotossíntese no campo Tema", "o que é fotossíntese", "tema"),
        ("type what is love in the Topic field", "what is love", "topic"), ("digita 25 de março no campo data de nascimento", "25 de março", "data de nascimento"),
    ])
    func named(_ text: String, typed: String, name: String) throws {
        let request = try #require(read(text), "\(text)")
        #expect(request.text == typed)
        #expect(request.field == .named(name))
    }

    @Test("without the word field, the name counts only when the screen has it", arguments: [
        ("escreve Reunião de Quinta no Assunto", "Reunião de Quinta", "assunto"), ("digita reunião no sábado", "reunião", "sabado"),
        ("type Weekly report in the subject", "Weekly report", "subject"), ("digita casa na praia no Assunto", "casa na praia", "assunto"),
    ])
    func perhaps(_ text: String, typed: String, name: String) throws {
        let request = try #require(read(text), "\(text)")
        #expect(request.text == typed)
        #expect(request.field == .perhapsNamed(name))
        #expect(!request.isCertain)
    }

    @Test("what comes after", arguments: [
        ("digita bolo na busca e pesquisa", FieldTypingRequest.Ending.search), ("digita bolo no campo de busca e dá enter", .enter),
        ("digita bolo no campo de busca, e aperta enter", .enter), ("type bolo in the search field and press enter", .enter),
        ("type bolo in the search field and search", .search), ("digita bolo no campo Mensagem e envia", .send),
        ("write bolo in the Message field and send it", .send), ("digita bolo no campo de busca e depois pesquisa", .search),
    ])
    func endings(_ text: String, ending: FieldTypingRequest.Ending) throws {
        let request = try #require(read(text), "\(text)")
        #expect(request.text == "bolo")
        #expect(request.ending == ending)
    }

    @Test("quotes say where the text ends, whatever is in it")
    func quoted() throws {
        let request = try #require(read("escreve “um poema no campo e clica nele” no campo Notas"))
        #expect(request.text == "um poema no campo e clica nele")
        #expect(request.field == .named("notas"))
        #expect(request.isQuoted)
    }

    @Test("two readings: nothing is decided here", arguments: [
        // Two fields, two orders, or an order in the middle.
        "digita João no campo Nome e Silva no campo Sobrenome", "digita João no campo Nome no campo de busca",
        "digita João e clica no campo Nome", "digita João, clica no campo Nome", "digita bolo no campo de busca e clica no primeiro",
        "digita bolo no campo de busca e abre o primeiro", "digita bolo no campo de busca e pesquisa e envia",
        // Not the words to type: something to write, to copy or to look up.
        "escreve um poema no campo Notas", "digita isso no campo Nome", "digita meu e-mail no campo E-mail",
        "escreve o nome no campo Nome", "digita a senha no campo Senha", "type my name in the Name field", "digita o que eu copiei no campo Nome", "type what I copied in the Name field",
        "escreve para o João que eu chego tarde no campo Mensagem", "digita bolo lá no campo de busca",
        // Not typing.
        "coloca o cursor no campo de busca", "põe o foco no campo Nome", "clica no campo de busca", "não digita bolo no campo de busca",
        "put the cursor in the search field",
        // Nothing to type, or no field said.
        "digita no campo de busca", "digita bolo no campo", "digita receita de bolo", "abre o Safari e digita bolo no campo de busca",
    ])
    func undecided(_ text: String) {
        #expect(read(text) == nil, "\(text)")
    }

    @Test("a field that was said is never typed as part of the text", arguments: [
        "digita bolo na busca", "digita bolo na barra de pesquisa", "type cake in the search field", "write John in the Name field",
    ])
    func neverLiteral(_ text: String) {
        let decision = engine.evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.route == .decision, "\(text)")
        #expect(decision.actions.isEmpty, "\(text)")
    }

    @Test("without a field, as before", arguments: [("digita reunião no sábado", "reunião no sábado"), ("digita olá mundo", "olá mundo")])
    func literalAsBefore(_ text: String, typed: String) {
        let decision = engine.evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == [.typeText(text: typed, into: nil)])
    }

    @Test("a long dictation is the words to type; a writing to compose, or a second order, is not")
    func dictation() {
        func read(_ text: String) -> String? { engine.longDictation(in: said(text)) }
        let long = "Bom dia, amanhã a reunião começa às nove e a Ana vai mostrar os números do mês"
        #expect(read("digita \(long)") == long)
        #expect(read("type \(long)") == long)
        #expect(read("escreve \(long)") == nil, "may be something to compose")
        #expect(read("digita bom dia") == nil, "short: typed as before")
        #expect(read("digita um texto sobre \(long)") == nil)
        #expect(read("digita \(long) e envia") == nil)
        #expect(read("digita \(long) e clica no botão salvar") == nil)
        #expect(read("digita \(long) no campo Notas") == nil)
    }
}
