import Foundation
import Testing
@testable import VersaillesCore

private struct EditorApps: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        "notes": FastPathApplication(displayName: "Notes", bundleID: "com.apple.Notes"),
        "pages": FastPathApplication(displayName: "Pages", bundleID: "com.apple.iWork.Pages"),
        "mail": FastPathApplication(displayName: "Mail", bundleID: "com.apple.mail"),
        "ardia": FastPathApplication(displayName: "Ardia", bundleID: "com.ardia.browser"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// A new item is read from the words of the request (a verb that creates or the word for "new", one kind of item,
/// nothing else), not from a list of phrases; a title said with it is written first.
@Suite("New item requests")
struct NewItemRequestTests {
    private let engine = FastPathEngine(appResolver: EditorApps())
    private let cmdN = try! KeyCombo(key: "n", modifiers: [.command])
    private let cmdT = try! KeyCombo(key: "t", modifiers: [.command])

    private func evaluate(_ text: String, providerID: String = "keyboard") -> FastPathDecision {
        let now = Date()
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: providerID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    // MARK: Alone

    @Test(arguments: [
        "cria uma nota", "Crie uma nota.", "criar nota", "nota nova", "nova nota", "uma nota nova",
        "cria um documento", "faz um documento novo", "Faça uma nota em branco", "adiciona uma nota",
        "novo documento", "documento novo", "novo arquivo", "nova janela", "abre uma nova janela", "outra janela",
        "nova mensagem", "novo e-mail", "cria uma planilha", "nova apresentação", "cria uma nota, por favor",
        "create a note", "new note", "make a new document", "new window", "open a new window", "new message",
        "create a blank document", "new email please",
    ])
    func everyCommonWayToAskForANewItemIsCommandN(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(decision.actions == [.press(cmdN)], "\(text): \(decision.actions)")
    }

    @Test(arguments: [
        "nova aba", "aba nova", "abre uma nova aba", "abre outra aba", "nova guia", "cria uma aba",
        "new tab", "open a new tab", "open another tab",
    ])
    func everyWayToAskForANewTabIsCommandT(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(decision.actions == [.press(cmdT)], "\(text): \(decision.actions)")
    }

    @Test(arguments: [
        // Opening without "new" may be of an item that exists; more words ask for more than an empty item.
        "abre uma nota", "abre a janela", "uma nota", "nova janela anônima", "cria uma nota sobre a reunião",
        "nova pasta", "abre o documento de ontem", "create a note about the meeting",
    ])
    func anythingMoreOrOtherIsNotAnInstantNewItem(_ text: String) {
        let decision = evaluate(text)
        #expect(!(decision.route == .local && [[.press(cmdN)], [.press(cmdT)]].contains(decision.actions)),
                "\(text): \(decision.route) \(decision.actions)")
    }

    @Test func spokenInAnOpenSessionAShortNewItemIsARequestToo() {
        let decision = evaluate("nota nova", providerID: "apple")
        #expect(decision.addressed)
        #expect(decision.route == .local)
        #expect(decision.actions == [.press(cmdN)])
    }

    // MARK: After opening an app

    @Test func afterAnOpeningAnyNewItemRunsLocallyAndOnlyTheWritingIsLeft() {
        let cases: [(String, Action, String)] = [
            ("abre o Notas, cria uma nota e escreve uma lista de 5 itens", .openApplication(name: "Notas"),
             "escreve uma lista de 5 itens"),
            ("abre o Pages, cria um documento em branco e escreve uma carta curta", .openApplication(name: "Pages"),
             "escreve uma carta curta"),
            ("abre o Mail, cria um novo e-mail e escreve um convite para o almoço", .openApplication(name: "Mail"),
             "escreve um convite para o almoço"),
            ("open Notes, create a new note and write a haiku", .openApplication(name: "Notes"), "write a haiku"),
        ]
        for (text, opening, rest) in cases {
            let decision = evaluate(text)
            #expect(decision.route == .planner, "\(text)")
            #expect(decision.actions == [opening, .press(cmdN)], "\(text): \(decision.actions)")
            #expect(decision.remainder == rest, "\(text): \(decision.remainder ?? "nil")")
        }
    }

    // MARK: Title

    @Test func aTitleSaidWithTheNewItemGoesOnWithTheWriting() {
        let decision = evaluate("abre o Notas, cria uma nota com o título Compras do mês e escreve uma lista de 5 itens")
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "escreve uma lista de 5 itens com o título Compras do mês")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == decision.remainder)
    }

    @Test func aTitleAloneIsAllThatIsLeftToWrite() {
        let decision = evaluate("abre o Notas e cria uma nota chamada Ideias")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "com o título Ideias")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == "com o título Ideias")
    }

    @Test func inEnglishTheTitleIsHandedOnInEnglish() {
        let decision = evaluate("open Notes, create a note titled Groceries and write five items")
        #expect(decision.actions == [.openApplication(name: "Notes"), .press(cmdN)])
        #expect(decision.remainder == "write five items with the title Groceries")
    }

    @Test func aTitledItemBeforeAnythingButWritingStaysWithTheModelWhole() {
        let decision = evaluate("abre o Notas, cria uma nota com o título Viagem e compartilha com a Ana")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "cria uma nota com o título Viagem e compartilha com a Ana")
    }

    @Test func aStepSaidAfterTheTitleIsNeverSkipped() {
        // The title runs to the end of the request: a step after it would be typed as part of the title.
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve um email com o título Proposta e envia para a Ana") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "com o título Viagem e fecha") == nil)
        let decision = evaluate("abre o Notas, cria uma nota chamada Viagem e depois fecha")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "cria uma nota chamada Viagem e depois fecha")
    }

    @Test func theTitleIsCutFromTheWritingAsSaid() {
        let split = DirectWriteRequest.titled("escreve uma lista de 5 itens com o título “compras”.")
        #expect(split.title == "Compras")
        #expect(split.request == "escreve uma lista de 5 itens")
        let alone = DirectWriteRequest.titled("com o título Ideias")
        #expect(alone.title == "Ideias" && alone.request == nil)
        let verbOnly = DirectWriteRequest.titled("escreve com o título Ideias")
        #expect(verbOnly.title == "Ideias" && verbOnly.request == nil)
        let english = DirectWriteRequest.titled("write a haiku titled Rain")
        #expect(english.title == "Rain" && english.request == "write a haiku")
        // Only unmistakable words give a title: a name in the text is not one.
        let named = DirectWriteRequest.titled("escreve um email para a pessoa chamada Ana")
        #expect(named.title == nil && named.request == "escreve um email para a pessoa chamada Ana")
    }

    // MARK: Live speech

    @Test func whileSpeakingANewDocumentRunsEarlyAndIsNotCalledANote() {
        final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func spoken(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now,
                       providerID: "apple")
        }
        _ = coordinator.ingest(spoken("abre o Pages e cria"))
        clock.instant += .milliseconds(300)
        #expect(coordinator.poll().count == 1)
        _ = coordinator.ingest(spoken("abre o Pages e cria um documento e preenche"))
        clock.instant += .milliseconds(300)
        let creation = coordinator.poll()
        #expect(creation.count == 1)
        #expect(creation.first?.clause.rawValue == "newItem")
        #expect(creation.first?.application?.bundleID == "com.apple.iWork.Pages")
        #expect(creation.first?.requiresFrontmostApplication == true)
        #expect(creation.first.flatMap { LiveSpeechRequest.doneSummary(clause: $0.clause, application: $0.application) }
            == "Criei um item novo")
    }
}
