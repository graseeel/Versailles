import Foundation
import Testing
@testable import VersaillesCore

/// "Não" before the verb asks for the opposite: nothing is to be done.
@Suite("An order that starts with no")
struct NegatedCommandTests {
    private func heard(_ text: String, _ origin: RequestOrigin = .shortcut, isFinal: Bool = true) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast, providerID: "", origin: origin,
                   soundWhileSaid: false)
    }

    private func decision(_ text: String) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: heard(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        "não rola pra baixo", "não rola pra cima", "não role a página para baixo", "não desce a página", "não sobe", "não rola a página",
        "não fica rolando pra baixo", "não quero que role pra baixo", "não precisa rolar pra baixo", "não, não rola pra baixo", "por favor não rola pra baixo",
        "Versailles, não rola pra baixo", "nunca rola pra baixo", "don't scroll down", "do not scroll down", "please don't scroll up",
        "não pausa", "não pausa a música", "não toca a próxima", "não pula 10 segundos", "não avança o vídeo", "não coloca em tela cheia", "não sai da tela cheia",
        "não aumenta o volume", "não abaixa o volume", "não tira o som", "não fecha a aba", "não fecha essa aba", "não abre uma aba", "não vai pra próxima aba",
        "não vai pra aba 2", "não fecha a janela", "não minimiza a janela", "não abre o site exemplo.com", "não abre o youtube", "não pesquisa gatos no youtube",
        "não cria uma nota", "não aperta enter", "não volta", "não salva o arquivo", "não seleciona tudo", "don't pause the music", "don't close the tab",
    ])
    func isNotDone(_ text: String) {
        let decision = decision(text)
        #expect(decision.actions.isEmpty && decision.intent == nil && !decision.stop)
    }

    @Test("a pause after the no makes it an answer, and what follows is an order", arguments: ["não, rola pra cima", "Não. Rola pra cima.", "no, scroll up"])
    func aCorrectionIsDone(_ text: String) {
        #expect(decision(text).actions == [.scroll(target: .focused, dx: 0, dy: 400)])
    }

    // MARK: Further on

    /// The grammar does the last words of some sentences whatever comes before them.
    static let deniedFurtherOn = [
        "acho que não rola para baixo", "a gente não desce a página", "eu falei não rola para baixo", "acho que nunca rola para cima",
        "não sei se rola para baixo", "olha só, não desce a página", "não gostei, não rola para baixo", "é melhor nem rola para baixo",
        "I don't think scroll down", "he didn't scroll down", "I said don't scroll down", "we never scroll up", "it won\u{2019}t scroll down",
        // A stop does the same, with "de" between them in Portuguese.
        "já falei para parar de rola para baixo", "olha, para de desce a página", "chega disso de rola para cima", "eu disse stop scroll down",
        "I told you to stop scroll down", "he said cancel scroll up",
        // The grammar reads the whole as something else, and the verb is denied all the same.
        "the sails don't close this tab", "the people here never close this tab",
        // Scrolling that goes on until it is told to stop.
        "acho que não continue rolando", "I never said keep scrolling", "acho que não continua rolando pra baixo, rola pra cima",
    ]
    @Test("a no or a stop right before the last words, which are an order by themselves", arguments: deniedFurtherOn)
    func furtherOnItIsDeniedToo(_ text: String) {
        // Called for, the model reads the whole of it.
        for origin in [RequestOrigin.shortcut, .wakePhrase] {
            let found = FastPathEngine().evaluate(transcript: heard(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(found.actions.isEmpty && found.intent == nil && !found.stop && found.route == .planner, "\(text) \(origin)")
        }
        // In the room it is talk. With the name before it, it is not done either.
        let overheard = FastPathEngine().evaluate(transcript: heard(text, .openMicrophone), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(overheard.actions.isEmpty && overheard.route == .ignore && !OpenMicrophoneFilter.isForTheAssistant(text, route: .ignore))
        let named = FastPathEngine().evaluate(transcript: heard("Versailles, " + text, .openMicrophone), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(named.actions.isEmpty && named.intent == nil && named.route != .local)
    }

    @Test("the pause after the no or the stop, and the no after the order", arguments: [
        ("acho que não, rola para baixo", "rola para baixo"), ("não, não, desce a página", "desce a página"), ("I don't think so, scroll down", "scroll down"),
        ("eu não gostei, desce a página", "desce a página"), ("never mind, scroll down", "scroll down"), ("isso não. Rola para cima", "rola para cima"),
        ("rola para baixo, não para cima", "rola para baixo"), ("scroll down and don't stop", "scroll down"), ("rápido rola para baixo", "rola para baixo"),
    ])
    func whatIsNotDeniedIsDone(text: String, order: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase] {
            let found = FastPathEngine().evaluate(transcript: heard(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(found.actions == decision(order).actions && !found.actions.isEmpty, "\(text) \(origin)")
        }
    }

    @Test("a stop at the start, and the words of a request that only sound like one, are what they were", arguments: [
        "para de rolar para baixo", "stop scrolling down", "rola sem parar", "digita não aumenta o volume", "type don't mute", "quit full screen",
        "tela cheia", "vai para a próxima aba", "para a música", "go to the don't panic tab", "open the never again tab",
        "pesquisa não abre a porta no youtube", "escreve não fecha a janela",
    ])
    func theRestIsAsBefore(_ text: String) {
        let found = decision(text)
        #expect(found.stop || !found.actions.isEmpty || found.intent != nil, "\(text)")
    }

    @Test("a no after a stop that has nothing to stop does nothing", arguments: [
        "Chega, não rola pra baixo", "Já chega, não desce a página", "Pode cancelar, não rola pra baixo", "Chega, não fica rolando", "Ah, chega, jamais rola pra baixo",
        "Enough, don't scroll down", "You can cancel, don't scroll up",
    ])
    func aNoAfterAStop(_ text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let found = FastPathEngine().evaluate(transcript: heard(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(found.actions.isEmpty && found.intent == nil && (found.stop || found.route != .local), "\(text) \(origin)")
        }
        #expect(!OpenMicrophoneFilter.isForTheAssistant(text, route: .ignore))
    }

    /// What is said after it is what the person does not want.
    @Test("'chega de' and 'enough of' ask the grammar for nothing", arguments: [
        "Chega de rolar sem parar", "Chega de tela cheia", "Já chega de tela cheia", "Chega de pausa", "Ah, chega de rolar pra baixo", "Chega de barulho, rola pra baixo",
        "Enough of full screen", "Okay, enough of this, scroll down", "Enough with the keep scrolling",
    ])
    func enoughOf(_ text: String) {
        for said in [heard(text), heard(text, .wakePhrase), heard("Versailles, " + text, .openMicrophone)] {
            let found = FastPathEngine().evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            #expect(found.actions.isEmpty && found.intent == nil && !found.stop && found.route == .planner, "\(said.text) \(said.origin)")
        }
        let overheard = FastPathEngine().evaluate(transcript: heard(text, .openMicrophone), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(overheard.actions.isEmpty && overheard.intent == nil)
        #expect(!OpenMicrophoneFilter.isForTheAssistant(text, route: overheard.route))
    }

    @Test("'chega de' in what is written or looked for is only words", arguments: ["escreve chega de guerra", "pesquisa chega de saudade no youtube"])
    func enoughOfInTheContent(_ text: String) { #expect(!decision(text).actions.isEmpty) }

    @Test("the no inside what is written or looked for is only a word")
    func aNoInTheContent() {
        #expect(decision("escreve não vou hoje").actions == [.typeText(text: "não vou hoje", into: nil)])
        #expect(!decision("pesquisa não me deixe no youtube").actions.isEmpty)
    }

    /// "De novo" alone repeats what was just done, so it does the same as the whole sentence. The "de" comes after an order here,
    /// not after a word that stops one.
    @Test("asked for once more right after it is done, an order is no denial", arguments: [
        "rola para baixo de novo", "Rola para cima de novo.", "rola pra baixo de novo", "desce a página de novo", "rola para baixo outra vez", "scroll down again",
    ])
    func onceMore(_ text: String) throws {
        let order = [" de novo", " outra vez", " again", "."].reduce(text) { $0.replacingOccurrences(of: $1, with: "") }, done = decision(order)
        let line = try #require(done.actionLines.last)
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let found = FastPathEngine().evaluate(transcript: heard(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: line)
            #expect(found.route == .local && found.actions == done.actions && found.intent == done.intent, "\(text) \(origin)")
            #expect(OpenMicrophoneFilter.isForTheAssistant(text, route: found.route), "\(text)")
        }
    }

    @Test("a stop before the same order is still a denial right after it", arguments: ["chega disso de rola para baixo", "já falei para parar de rola para baixo"])
    func aStopRightAfterTheSameOrder(_ text: String) {
        let found = FastPathEngine().evaluate(transcript: heard(text), sessionOpen: true, snapshot: nil, lastActionLine: "scroll focused 0,-400")
        #expect(found.actions.isEmpty && found.intent == nil && !found.stop)
    }

    // MARK: Said last

    /// In Portuguese the "não" may come after the order, with no pause before it.
    static let saidLast = [
        ("rola para baixo não", "não rola para baixo"), ("Rola pra cima não.", "não rola pra cima"), ("desce a página não", "não desce a página"),
        ("continua rolando não!", "não continua rolando"), ("sobe a página nao", "não sobe a página"), ("fecha a aba não", "não fecha a aba"),
        ("Fecha essa aba não.", "não fecha essa aba"), ("abre uma nova aba não", "não abre uma nova aba"), ("vai para a próxima aba não", "não vai para a próxima aba"),
        ("aumenta o volume não", "não aumenta o volume"), ("coloca em tela cheia não", "não coloca em tela cheia"), ("abre o youtube não", "não abre o youtube"),
        ("por favor rola para baixo não", "por favor não rola para baixo"), ("Versailles, rola para baixo não", "Versailles, não rola para baixo"),
        // Only pointed at, it has no name that the "não" could be part of.
        ("faz isso não", "não faz isso"), ("Apaga isso aí não.", "não apaga isso aí"), ("abre esse não", "não abre esse"),
        // A verb that opens or closes, and nothing else: no app resembles a "não".
        ("abre não", "não abre"), ("fecha não", "não fecha"),
    ]
    @Test("a no said right after the order does what the same no does before it", arguments: saidLast)
    func theNoMayComeLast(text: String, first: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone, .typed] {
            func read(_ text: String) -> FastPathDecision {
                FastPathEngine().evaluate(transcript: heard(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
            }
            let found = read(text)
            #expect(found.actions.isEmpty && found.intent == nil && found == read(first), "\(text) \(origin)")
            let passes = OpenMicrophoneFilter.isForTheAssistant(text, route: found.route)
            #expect(passes == OpenMicrophoneFilter.isForTheAssistant(first, route: read(first).route), "\(text)")
        }
    }

    @Test("after an interjection too", arguments: ["Ó, abre o youtube não", "Hum, rola para baixo não"])
    func theNoAfterAnInterjection(text: String) {
        #expect(decision(text).actions.isEmpty)
        #expect(!decision(text.replacingOccurrences(of: " não", with: "")).actions.isEmpty)
    }

    @Test("a pause before it, or a question mark, asks for the order all the same", arguments: [
        "rola para baixo, não?", "rola para baixo não?", "rola para baixo, né?", "Rola para baixo. Não?", "rola para baixo, não", "rola para baixo… não",
    ])
    func aQuestionAtTheEndIsStillAnOrder(_ text: String) {
        #expect(decision(text).actions == [.scroll(target: .focused, dx: 0, dy: -400)])
    }

    @Test("English says no only before the order, and nothing of it changes", arguments: ["scroll down no", "scroll down not", "scroll down, no?"])
    func inEnglishTheNoComesFirst(_ text: String) {
        #expect(decision(text).actions == [.scroll(target: .focused, dx: 0, dy: -400)])
    }

    @Test("what is written, looked for or named keeps its last word")
    func aNoInTheLastWordOfTheContent() {
        #expect(decision("escreve acho que hoje não").actions == [.typeText(text: "acho que hoje não", into: nil)])
        #expect(decision("digita talvez não").actions == [.typeText(text: "talvez não", into: nil)])
        #expect(decision("escreve não").actions == [.typeText(text: "não", into: nil)])
        #expect(decision("escreve isso não").actions == [.typeText(text: "isso não", into: nil)])
        #expect(FastPathEngine().webSearchQuery(in: heard("pesquisa por que não")) == FastPathEngine().webSearchQuery(in: heard("pesquisa por que não.")))
        #expect(FastPathEngine().webSearchQuery(in: heard("pesquisa por que não"))?.hasSuffix("não") == true)
        #expect(decision("vai para a aba agora não") == decision("vai para a aba agora não."))
        for text in ["anota: amanhã não", "anota que amanhã não", "escreve que hoje não", "responde que não", "manda mensagem para a Ana dizendo que não", "clica em não", "aperta o botão não",
                     "cria uma pasta chamada hoje não", "me diz por que não", "me lembra que amanhã não", "abre o talvez não", "comenta nesse post não",
                     "comenta isso não", "responde isso não", "pesquisa isso não"] {
            #expect(FastPathEngine().withTheNoFirst(heard(text)) == nil, "\(text)")
        }
    }

    @Test("an app whose name ends in no opens, and no app opens for the no after another's name")
    func anAppCalledSo() {
        let engine = FastPathEngine(config: .default, appResolver: AppsForNegation())
        func read(_ text: String) -> [Action] {
            engine.evaluate(transcript: heard(text), sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
        }
        #expect(read("abre o Talvez Não") == [.openApplication(name: "Talvez Não")])
        #expect(read("abre o Caderno") == [.openApplication(name: "Caderno")])
        #expect(read("abre o Caderno não").isEmpty && read("abre não").isEmpty)
        // Heard by resemblance, it is still that app.
        #expect(read("abre o Kaderno") == [.openApplication(name: "Caderno")] && read("abre o Kaderno não").isEmpty)
        #expect(read("abre o Talves Não") == [.openApplication(name: "Talvez Não")])
    }

    private struct AppsForNegation: FastPathApplicationResolving {
        private let apps = ["Talvez Não", "Caderno", "Mão"].map { FastPathApplication(displayName: $0, bundleID: "test." + $0) }
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            apps.first { TextNormalizer.normalize($0.displayName) == TextNormalizer.normalize(name) }
        }
        func similarApplications(to name: String) -> [FastPathApplication] {
            apps.filter { TextNormalizer.normalize($0.displayName).hasSuffix(TextNormalizer.normalize(name).suffix(2)) }
        }
    }

    @Test("a stop is a stop, whatever comes after it", arguments: ["para não", "pausa não", "cancela não"])
    func aStopWithANoAfterIt(_ text: String) { #expect(decision(text).stop) }

    @Test("while it is still being said, none of it runs either", arguments: [
        "não rola pra baixo", "não desce a página", "abre o Safari e não rola pra baixo", "acho que não rola para baixo", "a gente não desce a página",
    ])
    func notWhileSpeaking(_ text: String) {
        let time = Time()
        var speech = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { time.now })
        var ran: [String] = []
        let words = text.split(separator: " ")
        for count in 1...words.count {
            var requests = speech.ingest(heard(words.prefix(count).joined(separator: " "), isFinal: false))
            time.pass(count == words.count ? .seconds(2) : .milliseconds(400))
            requests += speech.poll()
            for case let .immediate(transcript) in requests.map(\.kind) { ran.append(transcript.text) }
        }
        #expect(!ran.contains { $0.contains("baixo") || $0.contains("desce") })
    }

    @Test("a no that came with the words before it stops them too", arguments: ["rola pra baixo não", "desce a página não"])
    func theNoAtTheEndOfWhatWasWritten(_ text: String) {
        for (said, runs) in [(text, false), (text.replacingOccurrences(of: " não", with: ""), true)] {
            let time = Time()
            var speech = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { time.now })
            var requests = speech.ingest(heard(said, isFinal: false))
            time.pass(.seconds(2))
            requests += speech.poll()
            #expect(requests.contains { if case .immediate = $0.kind { true } else { false } } == runs, "\(said)")
        }
    }

    private final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { instant } }
        func pass(_ duration: Duration) { lock.withLock { instant += duration } }
    }
}
