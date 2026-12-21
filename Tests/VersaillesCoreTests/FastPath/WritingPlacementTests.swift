import Foundation
import Testing
@testable import VersaillesCore

/// From retest 7c (build 81199), 21/12/2026, case 2.2: with the owner's document in front,
/// "escreve num documento novo um poema" went out as one local `type` of "Num documento novo um poema" into that
/// document. A request for a new item is never dictation into the field in front, and neither is text to compose.
/// N2: the model's question never asks for withheld data. Each test prints one `WRITING-TRACE` line.
@Suite("Writing never lands in the wrong place (N1 and N2)")
struct WritingPlacementTests {
    private let engine = FastPathEngine()
    private let cmdN = try! KeyCombo(key: "n", modifiers: [.command])

    private func evaluate(_ text: String, providerID: String = "keyboard", sessionOpen: Bool = true) -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: providerID),
            sessionOpen: sessionOpen, snapshot: nil, lastActionLine: nil
        )
    }

    private static func typesLiterally(_ decision: FastPathDecision) -> Bool {
        decision.actions.contains { if case .typeText = $0 { true } else { false } }
    }

    // MARK: - N1 (a): a new item named as the place of the writing

    @Test("The retest sentence: Cmd+N at once, and only \"escreve um poema\" goes on; nothing typed")
    func buirettesSentence() {
        for provider in ["keyboard", "parakeet"] {
            let decision = evaluate("escreve num documento novo um poema", providerID: provider)
            #expect(decision.route == .planner, "\(provider)")
            #expect(decision.actions == [.press(cmdN)], "\(provider)")
            #expect(decision.actionItemKinds == [.document], "\(provider)")
            #expect(decision.remainder == "escreve um poema", "\(provider)")
            #expect(!Self.typesLiterally(decision), "\(provider)")
            // The rest only writes: the runtime writes it straight into the new document.
            #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == "escreve um poema")
        }
        print("WRITING-TRACE \(#function) ok")
    }

    @Test("Other shapes and kinds of new item", arguments: [
        ("escreve um poema numa nota nova", NewItemKind.note, "escreve um poema"),
        ("Escreve Teste Versailles num documento novo", .document, "Escreve Teste Versailles"),
        ("escreve numa nova nota a lista do mercado", .note, "escreve a lista do mercado"),
        ("escreva em um arquivo novo uma carta para a Ana", .file, "escreva uma carta para a Ana"),
        ("write a short poem in a new document", .document, "write a short poem"),
        ("digita olá mundo num documento em branco", .document, "digita olá mundo"),
        ("escreve no documento novo um bilhete", .document, "escreve um bilhete"),
    ])
    func otherShapes(_ text: String, _ kind: NewItemKind, _ remainder: String) {
        let decision = evaluate(text)
        #expect(decision.route == .planner, "\(text)")
        #expect(decision.actions == [.press(cmdN)], "\(text)")
        #expect(decision.actionItemKinds == [kind], "\(text)")
        #expect(decision.remainder == remainder, "\(text)")
        #expect(!Self.typesLiterally(decision), "\(text)")
    }

    @Test("Never a literal type when a new item is asked for, even when nothing is left to write")
    func newItemWithoutTextIsNeverTyped() {
        for text in ["escreve num documento novo", "digita numa nota nova", "escreve no outro documento novo"] {
            let decision = evaluate(text)
            #expect(!Self.typesLiterally(decision), "\(text)")
            #expect(decision.route != .local, "\(text)")
        }
    }

    // MARK: - N1 (b): text to compose is not dictation

    @Test("Text to compose goes to the planner, never typed as said", arguments: [
        "escreve um poema",
        "escreve um poema curto sobre o mar",
        "escreve uma carta para a Ana",
        "escreve um texto sobre Versalhes",
        "escreve um resumo da reunião",
        "escreve uma lista de compras",
        "me escreve uma historinha",
        "write a short poem",
        "write an essay about the sea",
    ])
    func compositionIsNotDictation(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .planner, "\(text)")
        #expect(!Self.typesLiterally(decision), "\(text)")
    }

    @Test("Controls: dictation stays local and literal", arguments: [
        ("escreve olá mundo", "olá mundo"),
        ("digita bom dia a todos", "bom dia a todos"),
        ("escreve um abraço", "um abraço"),
        ("type see you tomorrow", "see you tomorrow"),
        ("escreve \"num documento novo\"", "num documento novo"),
    ])
    func dictationStaysLocal(_ text: String, _ typed: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text)")
        #expect(decision.actions == [.typeText(text: typed, into: nil)], "\(text)")
    }

    @Test("WrittenComposition reads the article, a size word and a kind of text")
    func compositionWords() {
        #expect(WrittenComposition.isComposition("um poema"))
        #expect(WrittenComposition.isComposition("uma carta curta"))
        #expect(WrittenComposition.isComposition("um pequeno texto sobre o mar"))
        #expect(WrittenComposition.isComposition("um e-mail para o chefe"))
        #expect(WrittenComposition.isComposition("a short poem"))
        #expect(!WrittenComposition.isComposition("um abraço"))
        #expect(!WrittenComposition.isComposition("poema"))
        #expect(!WrittenComposition.isComposition("olá mundo"))
        #expect(!WrittenComposition.isComposition("uma ótima semana"))
    }

    // MARK: - N2: the model's question without withheld data

    @Test("The retest question: only the name is left")
    func buirettesQuestion() {
        let question = "Qual nome, senha e número do cartão devo preencher?"
        #expect(WithheldRequestData.namesWithheldData(question))
        #expect(WithheldRequestData.questionWithoutWithheldData(question) == "Qual nome devo preencher?")
        print("WRITING-TRACE \(#function) \(WithheldRequestData.questionWithoutWithheldData(question) ?? "nil")")
    }

    @Test("Asks for withheld data leave the question with their joiners", arguments: [
        ("Preciso do nome, da senha e do cartão.", "Preciso do nome."),
        ("Qual senha, nome e cartão?", "Qual nome?"),
        ("Qual nome e qual senha devo usar?", "Qual nome devo usar?"),
        ("What name, password and credit card number should I enter?", "What name should I enter?"),
        ("Não posso preencher a senha. Qual nome devo usar?", "Qual nome devo usar?"),
        ("Qual é o seu e-mail?", "Qual é o seu e-mail?"),
        ("Qual nome devo usar?", "Qual nome devo usar?"),
    ])
    func filtered(_ question: String, _ expected: String) {
        #expect(WithheldRequestData.questionWithoutWithheldData(question) == expected, "\(question)")
    }

    @Test("A question that asks only for withheld data leaves nothing", arguments: [
        "Qual é a sua senha?",
        "Qual o número do cartão de crédito?",
        "Qual senha e qual cartão devo preencher?",
        "What is your password?",
    ])
    func nothingLeft(_ question: String) {
        #expect(WithheldRequestData.questionWithoutWithheldData(question) == nil, "\(question)")
    }
}
