import Foundation
import Testing
@testable import VersaillesCore

/// Short orders a microphone wrote as near words: "rola para baixo" as "Cola para baixo", "fecha essa aba" as "Fecha saba". Each
/// is read as the order it sounds like, and the sentences people say near them stay talk.
@Suite("Orders heard as something near")
struct NearOrderTests {
    private struct Apps: FastPathApplicationResolving {
        static let names = ["safari": "Safari", "notas": "Notas", "mail": "Mail", "loja": "Loja"]
        var browser: Bool?
        var running = true
        private static func app(_ name: String?) -> FastPathApplication? { name.map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") } }
        func resolveApplication(named name: String) -> FastPathApplication? { Self.app(Self.names[name]) }
        func resolveExactApplication(named name: String) -> FastPathApplication? { Self.app(Self.names[name.lowercased()]) }
        func isApplicationRunning(bundleID: String) -> Bool? { running }
        func frontBundleID() -> String? { browser.map { $0 ? "com.google.Chrome" : "com.apple.TextEdit" } }
    }
    private let anywhere = FastPathEngine(appResolver: Apps(browser: false)), browsing = FastPathEngine(appResolver: Apps(browser: true))
    private static let origins = [RequestOrigin.shortcut, .wakePhrase, .openMicrophone]

    private func said(_ text: String, _ origin: RequestOrigin, sound: Bool? = false, measured: MeasuredVoice? = nil) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var said = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local",
                              origin: origin, soundWhileSaid: sound)
        said.measured = measured
        return said
    }
    private func evaluate(_ engine: FastPathEngine, _ transcript: Transcript, after line: String? = nil) -> FastPathDecision {
        engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: line)
    }
    private func passes(_ engine: FastPathEngine, _ text: String) -> Bool {
        OpenMicrophoneFilter.isForTheAssistant(text, route: evaluate(engine, said(text, .openMicrophone)).route)
    }
    private func expect(_ heard: String, isDoneAs command: String, by engine: FastPathEngine) {
        let wanted = evaluate(engine, said(command, .shortcut))
        #expect(wanted.route == .local && (!wanted.actions.isEmpty || wanted.intent != nil), "\(command)")
        for origin in Self.origins {
            let found = evaluate(engine, said(heard, origin))
            #expect(found.route == .local && found.actions == wanted.actions && found.intent == wanted.intent, "\(heard) \(origin)")
        }
        #expect(passes(engine, heard), "\(heard)")
    }

    // MARK: - Anywhere

    @Test(arguments: [("Cola para baixo.", "rola para baixo"), ("Fala pra baixo.", "rola para baixo"), ("Fala para cima.", "rola para cima"),
                      ("Coloca pra cima.", "rola para cima")])
    func aWayAfterAVerbThatTakesNoneScrolls(heard: String, command: String) { expect(heard, isDoneAs: command, by: anywhere) }

    @Test(arguments: [("Diminuiu o zoom.", "diminui o zoom"), ("Aumento o zoom", "aumenta o zoom"), ("Volto 10 segundos.", "volta 10 segundos"),
                      ("Avanço 30 segundos", "avança 30 segundos"), ("Reabri a aba fechada.", "reabre a aba fechada"),
                      ("Reabri a ava fechada.", "reabre a aba fechada"), ("Atualizo a página.", "atualiza a página"), ("Rolo para baixo", "rola para baixo")])
    func anotherFormOfTheVerbIsTheOrder(heard: String, command: String) { expect(heard, isDoneAs: command, by: anywhere) }

    @Test(arguments: ["Defaz.", "Sfaz."])
    func undoWithASoundLost(heard: String) { expect(heard, isDoneAs: "desfaz", by: anywhere) }

    @Test(arguments: ["Fecho Notas.", "Fecho o Safari."])
    func anOpenAppIsClosedInTheFirstPerson(heard: String) {
        expect(heard, isDoneAs: heard.replacingOccurrences(of: "Fecho", with: "Fecha"), by: anywhere)
        // Nothing of that name is open: somebody tells what they are going to close.
        #expect(!passes(FastPathEngine(appResolver: Apps(running: false)), heard))
    }

    @Test(arguments: ["Adio Safari.", "Adia Notas.", "A do Safari.", "Abil Safari.", "Abil Notas."])
    func openWithItsMiddleLost(heard: String) {
        expect(heard, isDoneAs: heard.hasSuffix("Notas.") ? "abre Notas" : "abre o Safari", by: anywhere)
    }

    // MARK: - The formal order

    @Test(arguments: [("Minimize a janela.", "minimiza a janela"), ("Atualize a página", "atualiza a página"), ("Aumente o zoom.", "aumenta o zoom"),
                      ("Diminua o zoom", "diminui o zoom"), ("Selecione tudo.", "seleciona tudo"), ("Desfaça.", "desfaz"), ("Role para baixo", "rola para baixo"),
                      ("Feche a aba.", "fecha a aba"), ("Pause o vídeo.", "pausa o vídeo"), ("Coloque em tela cheia", "coloca em tela cheia"),
                      ("Volte 10 segundos", "volta 10 segundos"), ("Agora minimize a janela", "minimiza a janela")])
    func theFormalOrderIsTheSame(heard: String, command: String) {
        expect(heard, isDoneAs: command, by: anywhere)
        #expect(evaluate(anywhere, said(heard, .typed)).actions == evaluate(anywhere, said(command, .typed)).actions)
    }

    @Test func theFormalOrderIsNotReadWhereItIsNoOrder() {
        for text in ["minimize os riscos", "não minimize a janela", "atualize a página dele depois"] {
            #expect(evaluate(anywhere, said(text, .openMicrophone)).actions.isEmpty, "\(text)")
        }
        // A video may have said it.
        #expect(evaluate(anywhere, said("Minimize a janela.", .openMicrophone, sound: true)).actions.isEmpty)
    }

    // MARK: - With a browser in front

    @Test(arguments: [("Fecha saba.", "fecha essa aba"), ("Fecha a saga.", "fecha essa aba"), ("Fecha a ava", "fecha essa aba"),
                      ("Abre uma nova", "abre uma nova aba"), ("Abre uma nova área.", "abre uma nova aba"), ("Abriu uma nova asa", "abre uma nova aba"),
                      ("Vai para a terceira ala.", "vai para a terceira aba"), ("Vai para a terceira arma", "vai para a terceira aba"),
                      ("A anterior.", "aba anterior"), ("Next tap.", "next tab"), ("New tap", "new tab")])
    func aTabIsReadOnlyInABrowser(heard: String, command: String) {
        expect(heard, isDoneAs: command, by: browsing)
        let wanted = evaluate(browsing, said(command, .shortcut))
        for engine in [anywhere, FastPathEngine()] {
            for origin in Self.origins {
                let found = evaluate(engine, said(heard, origin))
                #expect(found.actions != wanted.actions || found.intent != wanted.intent, "\(heard) \(origin)")
            }
        }
    }

    /// "Fecha essa" is said of a drawer too, also with somebody's name after it: only the name in the same sentence, or the shortcut
    /// held, makes it the tab's.
    @Test(arguments: ["Fecha essa", "Feche essa.", "Fecha essa Ana.", "Feche esta Ada", "Fecha essa ava."])
    func whatIsNotNamedIsClosedOnlyWhenCalled(text: String) {
        let wanted = evaluate(browsing, said("fecha essa aba", .shortcut))
        #expect(!wanted.actions.isEmpty)
        for called in [said(text, .shortcut), said(text, .wakePhrase), said("Versailles, " + text, .openMicrophone)] {
            #expect(evaluate(browsing, called).actions == wanted.actions, "\(called.text) \(called.origin)")
            #expect(evaluate(anywhere, called).actions != wanted.actions, "\(called.text) \(called.origin)")
        }
        // Judged to be a request, or in a conversation the person opened, it still has no name.
        var judged = said(text, .openMicrophone), conversing = judged
        judged.isJudgedRequest = true
        conversing.conversation = .silence
        for open in [said(text, .openMicrophone), judged, conversing] {
            #expect(browsing.restored(open).text == text && evaluate(browsing, open).actions.isEmpty)
        }
        #expect(evaluate(browsing, said("Fecha essa aba", .openMicrophone)).actions == wanted.actions)
    }

    @Test("said fast, two words are written as one: every sound is there", arguments: [
        ("Fechaba.", "fecha essa aba"), ("Fechabba", "fecha essa aba"), ("Novaba.", "nova aba"), ("Proximaba", "próxima aba"), ("Newtab.", "new tab"),
        ("Closetab", "close tab"), ("Reabreaba", "reabre a aba"),
    ])
    func wordsRunTogether(heard: String, command: String) {
        expect(heard, isDoneAs: command, by: browsing)
        for origin in Self.origins { #expect(anywhere.restored(said(heard, origin)).text == heard, "\(heard) \(origin)") }
    }

    @Test("a tab named by a word near it, or only pointed at, is one for whoever called", arguments: [
        ("Nova arba.", "nova aba"), ("Nova alba", "nova aba"), ("Novada.", "nova aba"), ("Novala.", "nova aba"), ("Novaga.", "nova aba"),
        ("Fechá-la.", "fecha essa aba"), ("Fecha-la", "fecha essa aba"),
    ])
    func aTabOnlyForWhoeverCalled(heard: String, command: String) {
        let wanted = evaluate(browsing, said(command, .shortcut))
        #expect(!wanted.actions.isEmpty)
        for called in [said(heard, .shortcut), said(heard, .wakePhrase), said("Versailles, " + heard, .openMicrophone)] {
            #expect(evaluate(browsing, called).actions == wanted.actions, "\(called.text) \(called.origin)")
            #expect(anywhere.restored(called).text == called.text, "\(called.text) \(called.origin)")
        }
        var judged = said(heard, .openMicrophone)
        judged.isJudgedRequest = true
        for open in [said(heard, .openMicrophone), judged] { #expect(browsing.restored(open).text == heard) }
        #expect(browsing.isAnOrderHeardWrong(heard) && !anywhere.isAnOrderHeardWrong(heard))
    }

    @Test func theOneBeforeIsTheMediasWhileItPlays() {
        #expect(evaluate(browsing, said("A anterior.", .wakePhrase, sound: true)).intent == .media(.previous))
    }

    // MARK: - Limits

    /// Said in a room with the window open, a browser in front and nothing playing. None is a request.
    @Test(arguments: [
        "fala para cima dele", "olha para baixo", "vira para cima", "escola para cima", "leva para baixo",
        "diminuiu o preço", "diminuiu o som", "aumentou o zoom", "volto em 10 segundos", "volto já", "volto 10 minutos depois", "rolo de papel", "reabri a loja",
        "reabri a conta fechada", "fecho a loja às seis", "fecho a loja", "fecho negócio", "fecha a sala", "fecha a água",
        "fecha a aula", "abriu uma nova loja", "vai para a terceira aula", "próximo ano a gente viaja", "adia a loja", "adoro Safari", "a do vizinho",
        "ele faz", "tanto faz", "satisfaz", "sit down",
        "abriu uma nova", "adia os Lembretes", "deixa ela cheia",
    ])
    func talkIsStillIgnored(text: String) { #expect(!passes(browsing, text), "\(text)") }

    /// These go on as they were said, to whoever answered them before.
    @Test(arguments: ["Cola para baixo?", "Diminuiu o zoom?", "Fecha saba?", "Feche essa, por favor, e abre outra", "Diminuiu o volume", "Envio a mensagem", "Apago a nota",
                      "Fechou a aba", "Fecha a arma", "Close the tap", "Cola para baixo da folha", "Fecha a saia", "Fecha a sopa", "Fecha a sala",
                      "Fecha a ata", "Fecha a asa", "Fecha a ala", "Fecha a saca", "Fecha a Sara", "Abre uma nova ata", "Adia o Safari",
                      "Next time", "Next up", "Next town over", "Speak up", "Reabre a sala fechada",
                      "Fechava", "Fechada.", "Fechara", "Fecha lá", "Fechá-lo", "Visitá-la", "Abri-la", "Novata.", "Novato", "Novela", "Nova.", "Inovava",
                      "Nova ala", "Nova área", "Nova arma", "Nova asa", "Nova ata", "Nova aula", "Nova casa", "Nova arba?", "Uma nova alba",
                      "Newton.", "New lab", "Abel Safari", "Abril Notas", "Ideal Notas",
                      "Cola abaixo", "Coloca abaixo.", "Coloca acima."])
    func isNeverProposed(text: String) {
        for origin in Self.origins { #expect(browsing.restored(said(text, origin)).text == text, "\(text)") }
    }

    @Test func overSoundOnlyAVoiceThatWasMeasuredIsRead() {
        for text in ["Cola para baixo.", "Diminuiu o zoom.", "Fecha saba.", "Defaz.", "Fecho Notas."] {
            #expect(browsing.restored(said(text, .openMicrophone, sound: true)).text == text)
            #expect(browsing.restored(said(text, .openMicrophone, sound: true, measured: .loudspeaker)).text == text)
        }
    }

    /// Something had its output open, and it was measured that nothing of it could be heard: the same as with nothing playing.
    @Test(arguments: [("Nova janela.", RequestOrigin.openMicrophone), ("New window.", .openMicrophone), ("Próxima.", .openMicrophone), ("Next.", .openMicrophone),
                      ("Próxima.", .wakePhrase), ("Next.", .wakePhrase), ("A anterior.", .wakePhrase), ("Fecha saba.", .openMicrophone),
                      ("Diminuiu o zoom.", .openMicrophone), ("Ele cria uma nova nota.", .openMicrophone), ("Um, close the tab.", .openMicrophone)])
    func measuredSilenceIsSilence(text: String, origin: RequestOrigin) {
        for engine in [anywhere, browsing] {
            let inSilence = evaluate(engine, said(text, origin)), measured = said(text, origin, sound: true, measured: .silence)
            #expect(evaluate(engine, measured) == inSilence)
            #expect(engine.restored(measured).text == engine.restored(said(text, origin)).text)
        }
        // Over sound it is another thing, whether nobody measured it or somebody near said it while the sound played.
        for voice in [nil, MeasuredVoice.room] {
            #expect([anywhere, browsing].contains { engine in
                let over = said(text, origin, sound: true, measured: voice)
                return evaluate(engine, over) != evaluate(engine, said(text, origin)) || engine.restored(over).text != engine.restored(said(text, origin)).text
            }, "\(voice.map(\.rawValue) ?? "not measured")")
        }
    }

    // MARK: - Where a player is

    @Test(arguments: [("Ela é cheia.", "tela cheia"), ("Coloca até a cheia.", "tela cheia"), ("Vai para o mail.", "vai pro meio do vídeo"),
                      ("Continuou no vídeo.", "continua o vídeo"), ("Sip 10 seconds.", "skip 10 seconds"), ("Bula 10 segundos", "pula 10 segundos")])
    func aPlayerMakesItARequest(heard: String, command: String) throws {
        let request = try #require(anywhere.playerRequest(said(heard, .openMicrophone)))
        #expect(request.isHeardWrong)
        #expect(evaluate(anywhere, request.whole).intent == evaluate(anywhere, said(command, .shortcut)).intent)
        #expect(anywhere.playerRequest(said(heard, .openMicrophone, sound: true)) == nil)
    }

    @Test(arguments: ["ela é cheia de graça", "a casa está cheia", "ela está cheia", "a sala é cheia", "vai para o mail dela", "ela é cheia?", "deixa ela cheia", "bota ela cheia", "ele continuou no vídeo", "continuou no trabalho", "tocou a música", "mas o vídeo", "faltam 10 segundos",
                      "wait 10 seconds", "ship 10 packages", "sip your tea", "corta 10 segundos", "quantas 10 segundos"])
    func otherWordsAreNotThePlayers(text: String) { #expect(anywhere.playerRequest(said(text, .openMicrophone)) == nil, "\(text)") }
}
