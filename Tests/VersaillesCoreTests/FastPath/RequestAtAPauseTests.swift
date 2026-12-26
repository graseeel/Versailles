import Foundation
import Testing
@testable import VersaillesCore

private struct Catalog: FastPathApplicationResolving {
    /// Name, and whether it is open.
    static let apps: [(name: String, isOpen: Bool)] = [
        ("Notas", true), ("Mail", true), ("Google Chrome", true), ("Code", true), ("Code Runner", false), ("Calculadora", false),
    ]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { TextNormalizer.normalize($0.name) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0.name, bundleID: "com.example.\($0.name)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? {
        Self.apps.contains { TextNormalizer.normalize($0.name).hasPrefix(TextNormalizer.normalize(name) + " ") }
    }
    func isApplicationRunning(bundleID: String) -> Bool? {
        Self.apps.contains { $0.isOpen && "com.example.\($0.name)" == bundleID }
    }
}

@Suite("A whole request at a short pause")
struct RequestAtAPauseTests {
    private let pause = RequestAtAPause(fastPath: FastPathEngine(appResolver: Catalog()),
                                        applicationNames: { Catalog.apps.map(\.name) }, locale: "pt-BR")

    @Test("what is whole and leaves nothing behind runs", arguments: [
        "abre o Notas", "Abre o Notas.", "abra o Mail", "open Mail", "pausa", "pausa o vídeo", "pause the video",
        "rola pra baixo", "scroll down", "vai pro topo", "tela cheia",
    ])
    func runs(request: String) { #expect(pause.mayRun(request)) }

    @Test("what may go on, or asks for more, waits", arguments: [
        "abre o", "abre", "escreve que", "abre o Code", "toca", "toca a música", "volta dez", "rola", "desce", "open", "scroll",
        "rola pra baixo e", "scroll down and", "rola pra baixo até o", "scroll down to the",
        "abre o Notas e", "abre o Notas e cria", "abre o Notas não", "não abre o Notas", "não", "", "que horas são",
    ])
    func waitsForMore(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what writes, sends, deletes, closes, buys, answers or creates waits for the end", arguments: [
        "fecha o Notas", "fecha a janela", "fecha a aba", "close the window", "apaga essa linha", "manda um oi pra Ana", "send it",
        "escreve bom dia", "compra esse livro", "sim", "pode", "confirma", "cancela", "para", "nova aba", "cria uma nova nota",
        "curte esse vídeo", "aperta enter",
    ])
    func waitsForTheEnd(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what would stay open if the person changed their mind waits", arguments: ["abre a Calculadora", "abre o youtube.com"])
    func leavesNothingOpen(request: String) { #expect(!pause.mayRun(request)) }

    @Test("what is left of the sentence, once its start ran", arguments: [
        ("Abre o Notas.", "Abre o Notas e fecha o Mail.", RequestAtAPause.Rest.request("e fecha o Mail.", continues: false)),
        ("open Notas", "Open Notas, and close Mail", .request("and close Mail", continues: false)),
        ("abre o Notas", "abra o Notas e fecha o Mail", .request("e fecha o Mail", continues: false)),
        ("rola pra baixo", "rola pra baixo um pouco", .nothing),
        ("pausa", "pausa o vídeo", .nothing),
        ("abre o Notas", "abre o Notas, por favor.", .nothing),
        ("abre o Notas.", "Abre o Notas", .nothing),
    ])
    func rest(done: String, sentence: String, expected: RequestAtAPause.Rest) {
        #expect(pause.rest(of: done, in: sentence) == expected)
    }

    /// Said without the pause it would have been read whole, and so it is.
    @Test("a change of mind is read with what it changes", arguments: ["não, o Mail", "do trabalho", "em tela cheia"])
    func readWhole(more: String) {
        guard case let .request(text, _) = pause.rest(of: "Abre o Notas.", in: "Abre o Notas \(more)") else {
            Issue.record("nothing left of it")
            return
        }
        #expect(text == "Abre o Notas \(more)")
    }

    @Test("read as something else the second time, no word is lost", arguments: [
        "abre as contas e fecha o Mail", "abre o Mail e fecha a janela", "não abre o Notas", "Versátil, abre o Notas e fecha o Mail",
        "escreve abre o Notas e fecha o Mail",
    ])
    func readOtherwise(sentence: String) {
        guard case let .request(text, _) = pause.rest(of: "abre o Notas", in: sentence) else {
            Issue.record("nothing left of it")
            return
        }
        #expect(text == sentence)
    }

    @Test("a denial is never taken for the word that ran", arguments: [
        ("pausa", "não fecha a janela"), ("pausa o vídeo", "não o vídeo e fecha a janela"), ("pause", "don't close the window"),
    ])
    func aDenial(done: String, sentence: String) {
        #expect(pause.rest(of: done, in: sentence) == .request(sentence, continues: false))
    }

    @Test("nor is another action", arguments: [("pausa o vídeo", "envia o vídeo e fecha o Mail"), ("pause the video", "send the video and close Mail")])
    func anotherAction(done: String, sentence: String) {
        #expect(pause.rest(of: done, in: sentence) == .request(sentence, continues: false))
    }

    @Test("a cough read as less than what ran asks for nothing", arguments: ["abre", "abre o"])
    func less(sentence: String) {
        #expect(pause.rest(of: "abre o Notas", in: sentence) == .nothing)
    }

    @Test func whatOnlyGoesOnWithAPauseIsNotDoneTwice() {
        #expect(pause.rest(of: "pausa o vídeo", in: "pausa o vídeo daqui a dez minutos") == .request("pausa o vídeo daqui a dez minutos", continues: true))
    }
}
