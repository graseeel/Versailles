import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

/// "Escreve isso nas notas": "isso" is the last answer or the last text, and never what the app asked, could not do or only let
/// the person know.
@Suite("What \"that\" is, after a question of the app")
struct WhatThatIsTests {
    private typealias Room = WritingByVoiceTests.Room

    /// One session for all that is said, as while the app waits for an answer.
    private final class Session {
        let note: WritingByVoiceTests.Note, model: WritingByVoiceTests.Model, time = ManualTimeSource(), coordinator: SessionCoordinator
        private struct Eyes: Observer {
            let note: WritingByVoiceTests.Note
            func currentObservation() async throws -> ObservationUpdate { note.screen }
            func reobserve(after action: Action) async throws -> ObservationUpdate { note.screen }
        }
        init(plans: [String], note: WritingByVoiceTests.Note = .init()) {
            self.note = note
            model = WritingByVoiceTests.Model(plans: plans, texts: [])
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: WritingRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(), generator: model)),
                    gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [own.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]),
                                         preferencesStore: InMemoryConfirmationPreferencesStore()),
                    executor: FakeStepExecutor(customHandler: {
                        var result = ActionExecutionResult(step: $0, outcome: .success, duration: .zero)
                        result.foundItsText = note.apply($0)
                        return result
                    }), observer: Eyes(note: note), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .deny()), journal: ActionJournal(),
                    eventBus: EventBus()),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(1), speakReplies: false), timeSource: time.source)
        }
        /// What the model was told of the last request.
        var told: String { model.requests.last.map(WritingByVoiceTests.Model.says) ?? "" }

        func say(_ texts: String..., locale: String = "pt-BR") async {
            for text in texts {
                time.advance(by: .seconds(5))
                let now = Date(timeIntervalSince1970: 1_700_000_000)
                await coordinator.runTurn(transcript: Transcript(
                    id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .shortcut))
            }
        }
    }

    /// What was asked for, and what the app said instead of an answer.
    static let noAnswers = [
        ("Divide por 3.", "Divide por 3 o quê?"), ("Divide by 3.", "Divide what by 3?"),
        ("Qual é a altura dela?", "Não sei de quem você fala. De quem é a altura?"), ("How tall is she?", "I'm not sure who you mean. Who is she?"),
        ("Abre o relatório de vendas.", "Não achei o relatório de vendas."), ("Open the sales report.", "I couldn't find the sales report."),
        ("Abre a conversa.", "Desculpe, não consegui abrir a conversa."), ("Open the chat.", "Sorry, I wasn't able to open the chat."),
        ("Soma os valores.", "Claro! Me diga os valores."), ("Add them up.", "Sure! Tell me the numbers."),
        // About a text it was asked for, or somebody's words it was to read.
        ("Escreve um poema.", "Claro! Sobre o quê?"), ("Write a poem.", "Sure! What should it be about?"),
        ("Escreve uma mensagem pra Ana.", "Qual Ana?"), ("Write a message to Ana.", "Which Ana do you mean?"),
        ("Escreve um resumo do contrato.", "Não achei o contrato. Onde ele está?"), ("Write a summary of the contract.", "I couldn't find the contract. Where is it?"),
        ("Traduz pra inglês.", "O que você quer que eu traduza?"), ("Translate to Portuguese.", "What do you want me to translate?"),
        ("Resume o texto.", "Não consegui ler o texto."), ("Summarize the text.", "I can't read the text."),
        ("Lê a mensagem.", "Qual mensagem você quer ouvir?"), ("Read the message.", "Which message do you want to hear?"),
        ("Lê a mensagem.", "Quer que eu leia a última mensagem?"), ("O que a Ana perguntou?", "Não consegui ler a mensagem."), ("What did Ana ask?", "I can't read the message."),
    ]

    /// With no text there to change or to go on with.
    static let withNoText = [
        ("Escreve mais.", "Escrever mais sobre o quê?"), ("Write more.", "Write more about what?"), ("Mais curto.", "Qual texto?"), ("Make it shorter.", "What do you want me to shorten?"),
    ]

    @Test func itIsNoneOfWhatTheAppSaysOfItself() {
        for (said, told) in Self.noAnswers + Self.withNoText { #expect(UncertainAnswer.told(in: told, to: said) == "", "\(told)") }
        let already = ItemRequest.Action.allCases.flatMap { action in
            [false, true].map { SpokenMessages.itemAlreadySo(ItemRequest(action: action, undoes: $0), "Quarteto de Teste") }
        }
        for told in already + [SpokenMessages.alreadySo(), SpokenMessages.alreadyPlaying(), SpokenMessages.noCaptions(), SpokenMessages.notFoundOnTheScreen()] {
            #expect(UncertainAnswer.told(in: told, to: "resolve") == "", "\(told)")
        }
    }

    /// A question or a "não consegui" may be what the person asked for.
    @Test(arguments: [
        ("Qual é a capital da Austrália?", "A capital da Austrália é Camberra."), ("O tomate é um legume?", "Não. O tomate é uma fruta."),
        ("Como se diz cadê você em inglês?", "Where are you?"), ("How do you say where are you in Portuguese?", "Cadê você?"),
        ("Me conta uma charada.", "O que é, o que é: cai em pé e corre deitado?"), ("Tell me a riddle.", "What has hands but can't clap?"),
        ("O que diz a placa?", "Você está perdido?"), ("What does the sign say?", "Are you lost?"),
        ("O que a Ana perguntou?", "Você vem amanhã?"), ("What did Ana ask?", "Are you coming tomorrow?"),
        ("Escreve uma mensagem dizendo que não consegui ir.", "Não consegui ir hoje. Podemos remarcar?"),
        ("Write a message saying that I couldn't go.", "I couldn't go today. Can we do it tomorrow?"),
        ("Escreve uma mensagem perguntando que horas ele chega.", "Que horas você chega?"), ("Write a message asking where we meet.", "Where are we meeting?"),
        ("Escreve uma mensagem cancelando o jantar.", "Não posso ir ao jantar hoje."), ("Write a message to invite Ana for dinner.", "Do you want to have dinner tonight?"),
        ("Qual é a última mensagem da Ana?", "Não posso ir. Que horas é a próxima?"), ("What's the last message from Ana?", "I can't go. When is the next one?"),
        ("Escreve uma mensagem dizendo que não achei a chave.", "Não achei a chave."), ("Write a message saying that I couldn't find the key.", "I couldn't find the key."),
        ("Escreve mais uma estrofe.", "Quem acorda o mar?\nA lua, bem cedo."), ("Mais curto.", "Pode corrigir o texto?"), ("Mais curto.", "Quando você chega?"), ("Traduz pra inglês.", "I couldn't find the key."), ("Lê a mensagem da Ana.", "Quer que eu leve o bolo?"),
        ("Quantas pessoas moram em Camberra?", "Não tenho certeza, mas são cerca de 450 mil."),
    ])
    func whatWasAskedForIsWhole(_ said: String, _ told: String) { #expect(UncertainAnswer.told(in: told, to: said) == told) }

    @Test(arguments: [
        ("Qual é a capital da Austrália?", "A capital da Austrália é Camberra. Quer que eu pesquise mais?", "A capital da Austrália é Camberra."),
        ("What is the capital of Canada?", "It is Ottawa. Do you want to know more?", "It is Ottawa."),
        ("Me conta uma piada.", "O que o pato disse para a pata? Vem quá! Quer que eu conte outra?", "O que o pato disse para a pata? Vem quá!"),
    ])
    func whatComesAfterTheAnswerIsLeftOut(_ said: String, _ told: String, _ left: String) { #expect(UncertainAnswer.told(in: told, to: said) == left) }

    /// Alone, it leaves nothing to write: the model has the request as if nothing had been said, and types nothing by itself.
    @Test(arguments: ["ask", "answer"])
    func withNothingElseSaidNothingIsTyped(_ line: String) async {
        for (index, (said, told)) in Self.noAnswers.enumerated() where line == "answer" || index < 4 {
            let isPortuguese = index.isMultiple(of: 2), session = Session(plans: ["\(line) \"\(told)\"", "done"], note: .init(isInFocus: false))
            await session.say(said, locale: isPortuguese ? "pt-BR" : "en-US")
            session.note.focus()
            await session.say(isPortuguese ? "Escreve isso nas notas." : "Write that in the notes.", locale: isPortuguese ? "pt-BR" : "en-US")
            #expect(session.note.text.isEmpty, "\(session.note.text)")
            #expect(session.model.requests.count == 2 && !session.told.contains(told) && !session.told.contains("<earlier>"), "\(told)")
        }
    }

    @Test(arguments: [
        ["pt-BR", "Qual é a capital da Austrália?", "A capital da Austrália é Camberra.", "Divide por 3.", "Divide por 3 o quê?", "Não achei nenhum número.",
         "Escreve isso nas notas.", "Põe isso nas notas."],
        ["en-US", "What is the capital of Australia?", "The capital of Australia is Canberra.", "Divide by 3.", "Divide what by 3?", "I couldn't find any number.",
         "Write that in the notes.", "Put that in the notes."],
    ])
    func theAnswerBeforeItIsWhatIsTyped(_ said: [String]) async {
        for line in ["ask \"\(said[4])\"", "answer \"\(said[4])\"", "answer \"\(said[5])\""] {
            for put in said[6...] {
                let plans = ["answer \"\(said[2])\"", line], session = Session(plans: plans)
                await session.say(said[1], said[3], put, locale: said[0])
                #expect(session.note.text == said[2], "\(line) \(put)")
                // Each request with a session of its own, as in the open window, where "põe isso" is of an answer only right after it.
                let room = Room(plans: plans)
                for text in [said[1], said[3], put] { await room.say(text, locale: said[0], after: .seconds(5)) }
                #expect(room.note.text == said[2], "\(line) \(put)")
            }
        }
    }

    /// What was typed is the person's text, whatever it says.
    @Test func aTypedTextKeepsItsQuestion() {
        let conversation = RecentConversation(), text = "Divide por 3 o quê?"
        for app in [own, nil] {
            conversation.note(.init(said: "Divide por 3.", outcome: .answered(text), text: .init(whole: text, app: app)), at: .now)
            #expect(conversation.exchanges().last?.text?.whole == (app == nil ? nil : text))
        }
    }

    /// Asked where, or about a text it is to write, the same words are the answer.
    @Test(arguments: [
        ("Guarda o endereço da loja.", "Onde você quer que eu guarde?", "Escreve isso nas notas."), ("Escreve um poema.", "Em qual dos dois?", "Escreve nas notas."),
        ("Cria uma nota com o endereço da loja.", "O que eu escrevo nela?", "Escreve isso na nota."), ("Divide por 3.", "Divide por 3 o quê?", "O resultado da conta de antes."),
        ("Save the address of the store.", "Where should I save it?", "Write that in the notes."), ("Abre o contrato.", "Qual dos dois?", "Põe aqui."),
    ])
    func whatAnswersTheQuestionStillDoes(_ said: String, _ question: String, _ answer: String) async {
        let session = Session(plans: ["ask \"\(question)\"", "done"], note: .init(isInFocus: false))
        await session.say(said, answer, locale: question.contains("should") ? "en-US" : "pt-BR")
        #expect(session.told.contains(question) && session.told.contains(said))
    }
}
