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
/// nothing else), not from a list of phrases; a title said with a Command-N item is handed on separately.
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

    // MARK: In what is open

    @Test("To add something here is to put it in what is open, and is no new item", arguments: [
        "adiciona uma planilha aqui", "adicione aqui um arquivo", "aqui, adiciona um documento", "adiciona uma nota nova aqui, por favor", "adiciona uma planilha nesta janela",
        "add a file here", "add a new spreadsheet right here", "please add a document here",
    ])
    func addedToWhatIsOpen(_ text: String) {
        #expect(evaluate(text).actions.isEmpty, "\(text): \(evaluate(text).actions)")
        #expect(NewItemKind.requested(in: text) == nil, "\(text)")
    }

    @Test("To make one here, to add one with no place, and a tab or a window are as they were", arguments: [
        ("cria uma planilha aqui", "n"), ("faz um arquivo aqui", "n"), ("nova nota aqui", "n"), ("adiciona uma planilha", "n"), ("adiciona uma aba aqui", "t"),
        ("adiciona uma janela aqui", "n"), ("create a file here", "n"), ("make a note here", "n"), ("add a document", "n"), ("add a tab here", "t"),
    ])
    func madeWhereItIsSaid(_ text: String, key: String) throws {
        #expect(evaluate(text).actions == [.press(try KeyCombo(key: key, modifiers: [.command]))], "\(text): \(evaluate(text).actions)")
    }

    // MARK: One more

    /// The words, what was asked before them, and the request they stand for.
    @Test(arguments: [
        ("Cria outra.", "Cria uma nota com um poema", "cria outra nota"), ("Versailles, cria outra", "nota nova", "cria outra nota"), ("Abre mais uma, por favor", "Cria uma nota", "abre outra nota"),
        ("Agora cria uma nova", "Cria outra nota", "cria outra nota"), ("Cria outra", "Anota aí: comprar pão", "cria outra nota"), ("Cria outra", "Anota nas notas: comprar pão", "cria outra nota"),
        ("Cria outra", "Escreve um poema nas notas", "cria outra nota"), ("Cria outro", "Cria um documento e escreve um poema", "cria outro documento"),
        ("Cria outro", "Escreve uma carta num documento", "cria outro documento de texto"), ("Abre outra", "Abre uma janela nova", "abre outra janela"), ("Abre outra", "Abre uma aba nova", "abre outra aba"),
        ("Create another one.", "Create a note with a poem", "create another note"), ("Create one more", "New note", "create another note"), ("Open a new one, please", "Create a new document", "open another document"),
        ("New one.", "Create a note called Test", "another note"), ("Create another", "Write a poem in Notes", "create another nota"),
    ])
    func oneMoreOfTheItemBefore(said: String, earlier: String, whole: String) {
        #expect(engine.oneMoreItem(said, after: earlier) == whole)
        #expect(evaluate(whole).actions.count == 1, "\(whole): \(evaluate(whole).actions)")
    }

    /// Of a text, of another gender, with more said, or after no new item.
    @Test(arguments: [
        ("Faz outra", "Cria uma nota com um poema"), ("Escreve outra", "Cria uma nota com um poema"), ("Outra", "Cria uma nota"), ("Mais uma", "Cria uma nota"), ("Cria outro", "Cria uma nota com um poema"),
        ("Cria outra", "Cria um documento com uma carta"), ("Cria outra estrofe", "Cria uma nota com um poema"), ("Cria outra mais curta", "Cria uma nota com um poema"), ("Cria outra", "Escreve um poema"),
        ("Cria outra", "Resume a nota"), ("Abre outra", "Abre a nota do mercado"), ("Cria", "Cria uma nota"), ("Make another one", "Create a note with a poem"), ("Another one", "Create a note"),
        ("Create another one", "Write a poem"), ("Create another verse", "Create a note with a poem"),
    ])
    func whatIsNoMoreOfThatItem(said: String, earlier: String) {
        #expect(engine.oneMoreItem(said, after: earlier) == nil)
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

    @Test("Saying where keeps the request whole and local", arguments: [
        "cria uma nota aqui", "Cria uma nota aqui mesmo.", "cria aqui uma nota", "aqui, cria uma nota", "cria uma nota nova aqui, por favor",
        "cria uma nota por favor aqui", "cria uma nota nesse app", "faz uma nota neste aplicativo", "create a note here",
        "new note in this app", "make a new note right here please",
    ])
    func sayingWhereIsStillCommandN(_ text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(decision.actions == [.press(cmdN)] && decision.actionItemKinds == [.note], "\(text): \(decision.actions)")
    }

    @Test(arguments: [
        "nova aba", "aba nova", "abre uma nova aba", "abre outra aba", "nova guia", "outra guia",
        "abre uma nova guia", "cria uma guia", "cria uma aba", "new tab", "open a new tab", "open another tab",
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
        // Masculine "guia" means a manual/guide, never a browser tab.
        "cria um guia", "novo guia", "abre um novo guia", "outro guia", "cria guia",
        // Negations must never press Cmd+N or Cmd+T.
        "não cria uma nota", "não abre uma nova aba", "cria uma nota não",
        // Repeated qualifiers are rejected.
        "nova nova nota", "nota vazia em branco", "cria uma nova nota nova",
        // Tabs never take a title.
        "nova aba com o título Google", "abre uma nova aba chamada Busca",
    ])
    func anythingMoreOrOtherIsNotAnInstantNewItem(_ text: String) {
        let decision = evaluate(text)
        #expect(!(decision.route == .local && [[.press(cmdN)], [.press(cmdT)]].contains(decision.actions)),
                "\(text): \(decision.route) \(decision.actions)")
    }

    @Test func typedAndWakeWordBareNewItemsStillWorkWhileOpenSessionNeedsACreatingVerb() {
        // Typed or wake-word addressed phrases remain local commands.
        let typed = evaluate("nota nova", providerID: "keyboard")
        #expect(typed.route == .local && typed.actions == [.press(cmdN)])
        let woken = evaluate("Versailles, nota nova", providerID: "apple")
        #expect(woken.route == .local && woken.actions == [.press(cmdN)])

        // Without a wake word or a creating verb in an open voice session, bare phrases may be side conversation.
        for phrase in ["nova mensagem", "outro e-mail", "novo arquivo", "nota nova", "new message", "another window"] {
            let decision = evaluate(phrase, providerID: "apple")
            #expect(!decision.addressed, "\(phrase) should not be addressed without a creating verb")
            #expect(decision.route == .ignore, "\(phrase): \(decision.route)")
        }

        // With an explicit creating verb, open-session voice commands still execute.
        for phrase in ["cria uma nota", "cria uma nova mensagem", "create a document"] {
            let decision = evaluate(phrase, providerID: "apple")
            #expect(decision.addressed, "\(phrase) should be addressed")
            #expect(decision.route == .local && decision.actions == [.press(cmdN)], "\(phrase): \(decision.actions)")
        }
    }

    @Test func menuItemSynonymMatchingHandlesGenericGroupsAndEmptyNouns() {
        #expect(NewItemKind.menuItemTitleMatches("Nova Nota", requested: .note))
        #expect(NewItemKind.menuItemTitleMatches("New Note", requested: .note))
        #expect(!NewItemKind.menuItemTitleMatches("Nova Nota", requested: .spreadsheet))
        #expect(!NewItemKind.menuItemTitleMatches("Nova Nota", requested: .document))
        #expect(NewItemKind.menuItemTitleMatches("Novo", requested: .spreadsheet))
        #expect(NewItemKind.menuItemTitleMatches("New…", requested: .document))
        #expect(NewItemKind.menuItemTitleMatches("Novo E-mail", requested: .message))
        #expect(NewItemKind.menuItemTitleMatches("New Message", requested: .message))
        #expect(NewItemKind.menuItemTitleMatches("Nova Mensagem", requested: .message))
        #expect(NewItemKind.menuItemTitleMatches("New Mail", requested: .message))
        #expect(!NewItemKind.menuItemTitleMatches("Novo Guia", requested: .tab))
        #expect(NewItemKind.menuItemTitleMatches("Nova Guia", requested: .tab))
    }

    // MARK: After opening an app

    @Test func afterAnOpeningAnyNewItemRunsLocallyAndOnlyTheWritingIsLeft() {
        let cases: [(String, Action, String, NewItemKind)] = [
            ("abre o Notas, cria uma nota e escreve uma lista de 5 itens", .openApplication(name: "Notas"),
             "escreve uma lista de 5 itens", .note),
            ("abre o Pages, cria um documento em branco e escreve uma carta curta", .openApplication(name: "Pages"),
             "escreve uma carta curta", .document),
            ("abre o Mail, cria um novo e-mail e escreve um convite para o almoço", .openApplication(name: "Mail"),
             "escreve um convite para o almoço", .message),
            ("open Notes, create a new note and write a haiku", .openApplication(name: "Notes"),
             "write a haiku", .note),
        ]
        for (text, opening, rest, kind) in cases {
            let decision = evaluate(text)
            #expect(decision.route == .planner, "\(text)")
            #expect(decision.actions == [opening, .press(cmdN)], "\(text): \(decision.actions)")
            #expect(decision.actionItemKinds == [nil, kind], "\(text): \(decision.actionItemKinds)")
            #expect(decision.remainder == rest, "\(text): \(decision.remainder ?? "nil")")
        }
    }

    @Test func tabWithTitleOrWritingAndMasculineGuideGoToPlanner() {
        let tabAlone = evaluate("abre o Ardia e abre uma nova aba")
        #expect(tabAlone.route == .local)
        #expect(tabAlone.actions == [.openApplication(name: "Ardia"), .press(cmdT)])

        let tabWithTitle = evaluate("abre o Ardia e abre uma nova aba com o título Google")
        #expect(tabWithTitle.actions == [.openApplication(name: "Ardia")])

        let tabWithWriting = evaluate("abre o Ardia, abre uma nova aba e escreve algo")
        #expect(tabWithWriting.actions == [.openApplication(name: "Ardia")])

        let guideWithTitle = evaluate("abre o Notas e cria um guia com o título Onboarding")
        #expect(guideWithTitle.actions == [.openApplication(name: "Notas")])

        let negated = evaluate("abre o Notas e não cria uma nota")
        #expect(negated.actions == [.openApplication(name: "Notas")])
    }

    // MARK: Title

    @Test func aTitleSaidWithTheNewItemGoesOnWithTheWriting() {
        let decision = evaluate("abre o Notas, cria uma nota com o título Compras do mês e escreve uma lista de 5 itens")
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "escreve uma lista de 5 itens com o título Compras do mês")
        #expect(decision.directWriteTitle == "Compras do mês")
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == decision.remainder)
    }

    @Test func aTitleAloneIsAllThatIsLeftToWrite() {
        let decision = evaluate("abre o Notas e cria uma nota chamada Ideias")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)])
        #expect(decision.remainder == "com o título Ideias")
        #expect(decision.directWriteTitle == "Ideias")
        #expect(DirectWriteRequest.isTitleOnly(decision.remainder ?? ""))
        #expect(DirectWriteRequest.instruction(fromRemainder: decision.remainder) == "com o título Ideias")
    }

    @Test func politeWordsAtTheEndOfATitleAreKept() {
        let pt1 = evaluate("abre o Notas e cria uma nota chamada Tarefas para mim")
        #expect(pt1.directWriteTitle == "Tarefas para mim")
        let pt2 = evaluate("abre o Notas e cria uma nota com o título Lembretes pra mim")
        #expect(pt2.directWriteTitle == "Lembretes pra mim")
        let en = evaluate("open Notes and create a note titled Things for me")
        #expect(en.directWriteTitle == "Things for me")
        let please = evaluate("cria uma nota, por favor")
        #expect(please.route == .local && please.actions == [.press(cmdN)])
    }

    // MARK: A title with the app in front

    /// Field test, 21/12/2026: with Notes in front, "cria uma nota chamada Tarefas para mim" went to the model
    /// (five calls) and the title lost "para mim". It is the same clause as after an opening: Command-N at once,
    /// then the whole title written straight into the new note, without a model.
    @Test func aTitledNewItemInTheAppInFrontIsCommandNAndTheWholeTitle() {
        let decision = evaluate("cria uma nota chamada Tarefas para mim")
        #expect(decision.route == .planner)
        #expect(decision.actions == [.press(cmdN)])
        #expect(decision.actionItemKinds == [.note])
        #expect(decision.directWriteTitle == "Tarefas para mim")
        #expect(decision.remainder == "com o título Tarefas para mim")
        #expect(DirectWriteRequest.isTitleOnly(decision.remainder ?? ""))

        let cases: [(String, String, String, NewItemKind)] = [
            ("Crie uma nota com o título Compras do mês.", "Compras do mês", "com o título Compras do mês", .note),
            ("cria um documento novo intitulado Proposta", "Proposta", "com o título Proposta", .document),
            ("create a note titled Things for me", "Things for me", "with the title Things for me", .note),
            ("nova nota chamada Ideias", "Ideias", "com o título Ideias", .note),
        ]
        for (text, title, remainder, kind) in cases {
            let decision = evaluate(text)
            #expect(decision.route == .planner, "\(text): \(decision.route)")
            #expect(decision.actions == [.press(cmdN)], "\(text): \(decision.actions)")
            #expect(decision.actionItemKinds == [kind], "\(text): \(decision.actionItemKinds)")
            #expect(decision.directWriteTitle == title, "\(text): \(decision.directWriteTitle ?? "nil")")
            #expect(decision.remainder == remainder, "\(text): \(decision.remainder ?? "nil")")
        }

        let woken = evaluate("Versailles, cria uma nota chamada Tarefas para mim", providerID: "apple")
        #expect(woken.actions == [.press(cmdN)])
        #expect(woken.directWriteTitle == "Tarefas para mim")
    }

    /// The title ends with its clause, as after an opening: writing may follow and goes on with the title, and
    /// anything else leaves the whole request to the planner, with nothing pressed.
    @Test func aTitledNewItemInTheAppInFrontEndsWithItsClause() {
        let writing = evaluate("cria uma nota chamada Tarefas e escreve uma lista de 3 itens")
        #expect(writing.route == .planner)
        #expect(writing.actions == [.press(cmdN)])
        #expect(writing.directWriteTitle == "Tarefas")
        #expect(writing.remainder == "escreve uma lista de 3 itens com o título Tarefas")

        for text in [
            "cria uma nota chamada Viagem e compartilha com a Ana",
            "cria uma nota chamada Tarefas, Compras e Ideias",
            "cria uma nota chamada Proposta e envia para a Ana",
            "nova aba com o título Google",
            "cria um guia chamado Onboarding",
        ] {
            let decision = evaluate(text)
            #expect(decision.actions.isEmpty, "\(text): \(decision.actions)")
            #expect(decision.directWriteTitle == nil, "\(text): \(decision.directWriteTitle ?? "nil")")
        }
    }

    @Test func inEnglishTheTitleIsHandedOnInEnglish() {
        let decision = evaluate("open Notes, create a note titled Groceries and write five items")
        #expect(decision.actions == [.openApplication(name: "Notes"), .press(cmdN)])
        #expect(decision.remainder == "write five items with the title Groceries")
        #expect(decision.directWriteTitle == "Groceries")
    }

    @Test func aTitleIntroducerInsideWritingSetsNoDirectWriteTitle() {
        let cases = [
            "abre o Notas, cria uma nota e escreve uma lista de livros com o título e autor de cada um",
            "abre o Notas, cria uma nota e escreve uma história sobre um livro intitulado O Pequeno Príncipe com final feliz",
            "abre o Notas, cria uma nota e escreve uma carta com o título em negrito",
        ]
        for text in cases {
            let decision = evaluate(text)
            #expect(decision.actions == [.openApplication(name: "Notas"), .press(cmdN)], "\(text)")
            #expect(decision.directWriteTitle == nil, "\(text): should not extract title from writing instruction")
        }
    }

    @Test func aTitledItemBeforeAnythingButWritingStaysWithTheModelWhole() {
        let decision = evaluate("abre o Notas, cria uma nota com o título Viagem e compartilha com a Ana")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "cria uma nota com o título Viagem e compartilha com a Ana")
        #expect(decision.directWriteTitle == nil)
    }

    @Test func aStepSaidAfterTheTitleIsNeverSkipped() {
        // The title runs to the end of the request: a step after it would be typed as part of the title.
        #expect(DirectWriteRequest.instruction(fromRemainder: "escreve um email com o título Proposta e envia para a Ana") == nil)
        #expect(DirectWriteRequest.instruction(fromRemainder: "com o título Viagem e fecha") == nil)
        let decision = evaluate("abre o Notas, cria uma nota chamada Viagem e depois fecha")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "cria uma nota chamada Viagem e depois fecha")
    }

    @Test func connectorAtEitherEndOfAHyphenatedTokenDoesNotSplitTheClause() {
        let words = ["abre", "o", "notas", "foo", "e", "bar"]
        let alignment = OriginalAlignment(words: words, original: "abre o Notas foo-e bar")
        #expect(alignment.sharesToken(atWord: 4, withWord: 3))
        let split = CompoundRequest.leadingLocalSteps(
            words: TextNormalizer.words(TextNormalizer.normalize("abre o Notas foo-e bar")),
            original: "abre o Notas foo-e bar",
            parse: { _, _ in .noMatch(.compositeCommand) }
        )
        #expect(split == nil)

        // With a boundary comma, the trailing hyphenated "e" stays intact in the remainder.
        let decision = evaluate("abre o Notas, foo-e bar")
        #expect(decision.actions == [.openApplication(name: "Notas")])
        #expect(decision.remainder == "foo-e bar")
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
            == localizedText("Criei um item novo", "Created a new item"))
    }

    @Test func whileSpeakingAHyphenatedEmailAndLeadInAreClassifiedAsNewItem() {
        final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = TestClock()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func spoken(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now,
                       providerID: "apple")
        }

        // Hyphenated "e-mail"
        var emailCoordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        _ = emailCoordinator.ingest(spoken("abre o Mail e cria"))
        clock.instant += .milliseconds(300)
        _ = emailCoordinator.poll()
        _ = emailCoordinator.ingest(spoken("abre o Mail e cria um e-mail e escreve"))
        clock.instant += .milliseconds(300)
        let emailCreation = emailCoordinator.poll()
        #expect(emailCreation.first?.clause.rawValue == "newItem")
        #expect(emailCreation.first.flatMap { LiveSpeechRequest.doneSummary(clause: $0.clause, application: $0.application) }
            == localizedText("Criei um item novo", "Created a new item"))

        // Polite lead-in before creating verb
        var leadInCoordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        _ = leadInCoordinator.ingest(spoken("abre o Pages. Por favor cria um documento e preenche"))
        clock.instant += .milliseconds(300)
        let leadInPoll = leadInCoordinator.poll()
        let leadInCreation = leadInPoll.filter { $0.clause == .newItem }
        #expect(leadInCreation.first?.clause.rawValue == "newItem")
    }
}
