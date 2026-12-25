import Foundation
import Testing
@testable import VersaillesCore

private struct TextEditAndNotes: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "textedit": FastPathApplication(displayName: "TextEdit", bundleID: "com.apple.TextEdit"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        "calculadora": FastPathApplication(displayName: "Calculadora", bundleID: "com.apple.calculator"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// M8 (retest 05:26, case 4): "no TextEdit, cria um documento novo e escreve …" went whole to the model,
/// which typed the text at the end of the document already open. The app said as a place comes forward and the
/// new document is made locally; only the writing is left.
@Suite("New item in an app named as a place (M8)")
struct NewItemInPlaceTests {
    private let engine = FastPathEngine(appResolver: TextEditAndNotes())
    private let cmdN = try! KeyCombo(key: "n", modifiers: [.command])

    private func evaluate(_ text: String, providerID: String = "keyboard") -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: providerID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    @Test("The retest sentence: the app comes forward, Cmd+N, and only the writing is left")
    func placeFirstThenNewDocumentThenWriting() {
        let decision = evaluate("no TextEdit, cria um documento novo e escreve um texto de uns 900 caracteres sobre Versalhes")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "TextEdit"), .press(cmdN)])
        #expect(decision.actionItemKinds == [nil, .document])
        #expect(decision.remainder == "escreve um texto de uns 900 caracteres sobre Versalhes")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) != nil)
    }

    @Test("The place after the item, and other words for it", arguments: [
        "cria um documento novo no TextEdit e escreve um poema",
        "no TextEdit cria um novo documento e escreve um poema",
        "No TextEdit, crie um arquivo novo e escreva um poema",
        "no TextEdit, abre um documento novo e escreve um poema",
    ])
    func otherShapesOfTheSameRequest(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.actions == [.openApplication(name: "TextEdit"), .press(cmdN)], "\(text)")
        #expect(decision.remainder?.lowercased().hasPrefix("escrev") == true, "\(text)")
    }

    @Test("With no app named, the new item is made in the app in front when only writing follows")
    func appInFrontWhenOnlyWritingFollows() {
        let decision = evaluate("cria um documento novo e escreve uma lista de compras")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.press(cmdN)])
        #expect(decision.remainder == "escreve uma lista de compras")
    }

    @Test("A place and a new item with nothing after it is all local")
    func placeAndNewItemOnly() {
        let decision = evaluate("no TextEdit, cria um documento novo")
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "TextEdit"), .press(cmdN)])
    }

    @Test("Not this: no new item, another step after it, a tab, an unknown place")
    func notThisShape() {
        // Writing into what is open, in the app named: no Cmd+N.
        #expect(!evaluate("no TextEdit, escreve oi").actions.contains(.press(cmdN)))
        // With no app named, only writing may follow the new item.
        #expect(!evaluate("cria um documento novo e manda para a Ana").actions.contains(.press(cmdN)))
        // A place that is no app.
        #expect(!evaluate("na cozinha, cria um documento novo e escreve oi").actions.contains(.press(cmdN)))
        // The Calculator request of case 8 keeps its route.
        #expect(!evaluate("na Calculadora, calcula 2 mais 2").actions.contains(.press(cmdN)))
        // A tab never takes writing.
        let tab = evaluate("no TextEdit, abre uma nova aba e escreve oi")
        #expect(!tab.actions.contains(.press(try! KeyCombo(key: "t", modifiers: [.command]))))
    }

    @Test("The opening form keeps its own path")
    func openingFormUnchanged() {
        let decision = evaluate("abre o Notas, cria uma nova nota e escreve uma lista de compras")
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "escreve uma lista de compras")
    }
}

@Suite("Whole request asks for a new item (M8 loop guard)")
struct RequestedNewItemTests {
    @Test("Found anywhere in the request", arguments: [
        ("no TextEdit, cria um documento novo e escreve um texto", NewItemKind.document),
        ("escreve num documento novo um poema", .document),
        ("write a poem in a new note", .note),
        ("cria uma nota e escreve oi", .note),
        ("abre um arquivo em branco e escreve oi", .file),
        ("cria outra nota com o resumo desta página", .note),
        ("cria uma outra nota com um resumo dessa página", .note),
        ("create another document with a summary of this page", .document),
    ])
    func found(_ request: String, _ kind: NewItemKind) {
        #expect(NewItemKind.requested(in: request) == kind)
    }

    @Test("Not a new item", arguments: [
        "escreve no outro documento um resumo",
        "escreve um poema no documento aberto",
        "faz a outra nota ficar mais curta",
        "make the other note shorter",
        "abre a outra nota",
        "abre uma nova aba",
        "apaga a nota Teste",
        "na Calculadora, calcula 2 mais 2",
    ])
    func notFound(_ request: String) {
        #expect(NewItemKind.requested(in: request) == nil)
    }
}

@Suite("Data a request asks to fill in that is never typed (M16)")
struct WithheldRequestDataTests {
    @Test func pajouSentence() {
        #expect(WithheldRequestData.kinds(in: "preenche o formulário com nome, senha e cartão") == [.password, .card])
    }

    @Test func otherKinds() {
        #expect(WithheldRequestData.kinds(in: "fill in the form with my name and credit card") == [.card])
        #expect(WithheldRequestData.kinds(in: "preencha o cadastro com meu CPF e os dados de pagamento") == [.cpf, .payment])
    }

    @Test("Nothing to fill in, or nothing withheld")
    func none() {
        #expect(WithheldRequestData.kinds(in: "preenche só o nome do formulário com João Teste").isEmpty)
        #expect(WithheldRequestData.kinds(in: "abre o site do banco e mostra o cartão").isEmpty)
        #expect(WithheldRequestData.kinds(in: "por favor escreve um cartão de Natal").isEmpty)
    }
}
