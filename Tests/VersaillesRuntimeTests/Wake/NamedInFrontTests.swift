import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("Wake: words that are written on something to click in front")
struct NamedInFrontTests {
    private func screen(_ names: [(ElementRole, String)], isEnabled: Bool = true) -> AccessibilitySnapshot {
        let app = AppRef(bundleID: "com.example.app", name: "Exemplo", pid: 1)
        let elements = names.enumerated().map { index, item in
            ScreenElement(id: ElementID(rawValue: "e\(index)"), role: item.0, rawRole: "AXExample", label: item.1,
                          frame: Rect(x: 10, y: Double(index) * 40, width: 200, height: 30), isEnabled: isEnabled)
        }
        return AccessibilitySnapshot(app: app, windowTitle: "Exemplo", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    private var page: AccessibilitySnapshot {
        screen([
            (.button, "Assinar o plano pessoal"), (.link, "Faturas e pagamentos"), (.tab, "Configurações"), (.row, "Relatório de vendas"), (.checkbox, "Receber novidades"),
            (.button, "Billing and payments"), (.link, "Privacy settings"), (.button, "Sair"), (.link, "Portas de madeira"), (.button, "Apagar tudo"),
            (.staticText, "Vamos jantar mais tarde"), (.link, "Como escolher a melhor cadeira para trabalhar o dia todo em casa sem dor"),
        ])
    }

    @Test("named", arguments: [
        "Clique em assinar o plano pessoal.", "assinar o plano pessoal", "entra em configurações", "abre faturas e pagamentos", "marca receber novidades",
        "abre o relatório", "abre o relatório de vendas", "open billing and payments", "privacy settings", "go to privacy settings",
    ])
    func named(said: String) async {
        let isNamed = await NamedInFront.isNamed(said, by: FakeAccessibilityReader(snapshots: [page]))
        #expect(isNamed == (said != "abre o relatório"), "one word opens only what is called so")
    }

    @Test("a click heard wrong is one when what it is on is in front, and only then", arguments: [
        "Clique em assinar o plano pessoal.", "Clica e assinar o plano pessoal.", "Liga em assinar o plano pessoal.", "Clique em seguida", "Flique em seguir.",
    ])
    func heardWrong(said: String) async {
        let there = await NamedInFront.isNamed(said, by: FakeAccessibilityReader(snapshots: [screen([(.button, "Seguir"), (.button, "Assinar o plano pessoal")])]))
        let elsewhere = await NamedInFront.isNamed(said, by: FakeAccessibilityReader(snapshots: [screen([(.button, "Ajuda"), (.link, "Preços")])]))
        #expect(there && !elsewhere)
    }

    @Test("what only sounds a little like it, or is of the house", arguments: ["fica em casa", "liga na casa da tia", "briga em família", "liga pra seguir"])
    func noClick(said: String) async {
        let isNamed = await NamedInFront.isNamed(said, by: FakeAccessibilityReader(snapshots: [screen([(.button, "Seguir"), (.link, "Casa"), (.link, "Família")])]))
        #expect(!isNamed)
    }

    @Test("talk, with some of the same words on the screen", arguments: [
        "fecha a porta, pessoal", "abre a porta", "vamos jantar mais tarde", "a melhor cadeira", "sair", "sair mais cedo", "apagar tudo", "o plano dele é outro", "come direito, cara",
        "escolher a cadeira", "pagamentos", "settings", "the plan is personal", "open the door", "a gente vai ver as configurações do carro novo dela amanhã",
    ])
    func talk(said: String) async {
        let isNamed = await NamedInFront.isNamed(said, by: FakeAccessibilityReader(snapshots: [page]))
        #expect(!isNamed)
    }

    @Test("a single word is the button only when the click is asked for", arguments: [("pagamentos", "clica em pagamentos"), ("payments", "click payments")])
    func aSingleWord(alone: String, ordered: String) async {
        let front = screen([(.button, "Pagamentos"), (.button, "Payments")])
        let isNamed = await NamedInFront.isNamed(alone, by: FakeAccessibilityReader(snapshots: [front]))
        let isClicked = await NamedInFront.isNamed(ordered, by: FakeAccessibilityReader(snapshots: [front]))
        #expect(!isNamed)
        #expect(isClicked)
    }

    @Test func nothingToClickThere() async {
        let off = FakeAccessibilityReader(snapshots: [screen([(.button, "Faturas e pagamentos")], isEnabled: false)])
        let text = FakeAccessibilityReader(snapshots: [screen([(.staticText, "Faturas e pagamentos"), (.textField, "Faturas e pagamentos")])])
        for reader in [off, text, FakeAccessibilityReader()] {
            let isNamed = await NamedInFront.isNamed("abre faturas e pagamentos", by: reader)
            #expect(!isNamed)
        }
    }

    @Test func theScreenIsReadOnceAndOnlyForWhatMayBeAName() async {
        let reader = FakeAccessibilityReader(snapshots: [page])
        _ = await NamedInFront.isNamed("fecha a porta, pessoal", by: reader)
        #expect(reader.recordedQueries().isEmpty)
        _ = await NamedInFront.isNamed("abre faturas e pagamentos", by: reader)
        #expect(reader.recordedQueries().map(\.record) == [.nothing], "no step points at it")
    }
}
