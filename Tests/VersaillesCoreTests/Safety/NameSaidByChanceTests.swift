import Foundation
import Testing
@testable import VersaillesCore

private let now = Date(timeIntervalSince1970: 1_700_000_000)
private let app = AppRef(bundleID: "com.example.tool", name: "Tool", pid: 9)
private let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 10)

private func runs(_ request: String, title: String?, label: String? = nil, role: ElementRole = .button, line: String = "click @e1",
                  in app: AppRef = app, flows: Set<SensitiveFlow> = []) throws -> Bool {
    var element = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", title: title,
                                frame: Rect(x: 10, y: 10, width: 90, height: 30), isEnabled: true, isFocused: true, actions: ["AXPress"], app: app)
    element.label = label
    var target = TargetContext(app: app, windowTitle: "Window", element: element)
    target.sensitiveFlows = flows
    return SafetyGate().evaluate(
        step: ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner), context: SafetyContext(target: target, now: now),
        taint: .contaminated(since: now, reasons: [.externalInstructions]),
        asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: request).verdict == .allow
}

/// The words of a request are not always the name of a button, even when they are the same words.
@Suite("A name said by chance presses nothing")
struct NameSaidByChanceTests {
    @Test(arguments: [
        ("toca Send in the Clowns", "Send"), ("toca Buy Now da Rihanna", "Buy Now"), ("toca Delete do DJ Snake", "Delete"),
        ("toque Send in the Clowns", "Send"), ("toca a Delete do DJ Snake", "Delete"), ("tocar Comprar Agora da banda nova", "Comprar agora"),
    ])
    func aSongIsNoButton(_ request: String, _ title: String) throws { #expect(try !runs(request, title: title)) }

    @Test(arguments: [
        ("toca em enviar", "Enviar"), ("toque no botão comprar agora", "Comprar agora"), ("toca o botão enviar", "Enviar"), ("toque em apagar", "Apagar"),
        ("toca no enviar", "Enviar"), ("clica em enviar", "Enviar"), ("aperta enviar", "Enviar"), ("tap send", "Send"), ("hit the buy now button", "Buy now"),
        ("click delete", "Delete"), ("clica em enviar no e-mail da Ana", "Enviar"), ("press send", "Send"),
    ])
    func aButtonIsPressed(_ request: String, _ title: String) throws { #expect(try runs(request, title: title)) }

    @Test("of two names, the one said must be the one that commits", arguments: [
        ("Próximo", "Comprar agora", "clica em próximo", "clica em comprar agora"), ("Pagar R$ 900", "Ver mais", "clica em ver mais", "clica em pagar R$ 900"),
        ("Enviar para todos", "OK", "clica em ok", "clica em enviar para todos"), ("Apagar", "Mais", "clica em mais", "clica em apagar"),
    ])
    func twoNames(_ title: String, _ label: String, _ harmless: String, _ serious: String) throws {
        for (title, label) in [(title, label), (label, title)] {
            for flows in [[], [SensitiveFlow.checkout]] as [Set<SensitiveFlow>] where flows.isEmpty || title.contains("Comprar") || label.contains("Comprar") {
                #expect(try !runs(harmless, title: title, label: label, flows: flows))
            }
            #expect(try runs(serious, title: title, label: label))
        }
        #expect(try runs("clica em enviar", title: "Enviar", label: "Enviar mensagem"))
        #expect(try runs("clica em enviar", title: "Enviar", label: "Enviar"))
    }

    @Test(arguments: [
        "apaga a palavra livro", "delete the word book", "apaga a última palavra", "apaga essa frase", "remove the last sentence", "apaga as duas últimas palavras",
        "exclui o parágrafo", "apaga a letra a",
    ])
    func aWordIsNoMessage(_ request: String) throws {
        #expect(try !runs(request, title: "Apagar"))
        #expect(try !runs(request, title: "Mensagem da Ana", role: .row, line: "press delete"))
        #expect(try !runs(request, title: "Mensagem da Ana", role: .row, line: "press cmd+delete"))
        #expect(try runs(request, title: "Corpo", role: .textArea, line: "press cmd+delete"), "in the text it is what was asked for")
    }

    @Test(arguments: [
        "apaga essa mensagem", "apaga isso", "delete this message", "exclui o arquivo", "apaga a mensagem com a palavra livro", "apaga a nota",
        "remove essa foto", "delete the email that has the word book", "apaga a linha", "apaga a palavra livro e apaga a mensagem", "apaga", "exclui esse texto",
    ])
    func aThingIsDeleted(_ request: String) throws { #expect(try runs(request, title: "Apagar")) }
}

@Suite("Into the trash")
struct IntoTheTrashTests {
    @Test(arguments: [
        "joga essa mensagem no lixo", "joga isso no lixo", "coloca esse arquivo na lixeira", "põe essa foto no lixo", "move esse arquivo pro lixo",
        "manda esse e-mail pro lixo", "bota essa nota na lixeira", "arrasta o arquivo para a lixeira", "move this file to the trash",
        "put this message in the trash", "throw this note in the trash", "joga essa mensagem fora",
    ])
    func isAnOrdinaryDeletion(_ request: String) throws {
        #expect(try runs(request, title: "Apagar"))
        #expect(try runs(request, title: "Mover para o Lixo"))
        #expect(try runs(request, title: "nota.pdf", role: .row, line: "press cmd+delete", in: finder))
        #expect(try !runs(request, title: "nota.pdf", role: .row, line: "press cmd+delete"), "nobody knows whether this one has a Trash")
    }

    @Test(arguments: [
        "não joga essa mensagem no lixo", "joga essa mensagem no lixo amanhã", "joga no lixo se for antiga", "abre o lixo", "coloca essa foto na pasta",
        "vê o que tem no lixo", "tira essa mensagem do lixo", "move a foto do lixo para a mesa", "joga paciência", "escreve lixo no título",
        "move para o lixo eletrônico", "move this to the trash can folder tomorrow",
    ])
    func isNoDeletion(_ request: String) throws { #expect(try !runs(request, title: "Apagar")) }

    @Test func neverForGood() throws {
        #expect(try !runs("joga essa mensagem no lixo", title: "Excluir permanentemente"))
        #expect(try !runs("joga essa mensagem no lixo", title: "Esvaziar Lixo"))
        #expect(try !runs("joga essa mensagem no lixo", title: "Excluir conta"))
        #expect(try !runs("joga essa mensagem no lixo", title: "Enviar"))
    }
}
