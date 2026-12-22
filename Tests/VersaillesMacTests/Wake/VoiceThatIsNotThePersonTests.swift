import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesMac

/// What a voice that is not the person's gets done: a call, a game, a video, a documentary.
@Suite("A voice that is not the person's", .serialized)
struct VoiceThatIsNotThePersonTests {
    private static func element(_ id: String, _ role: ElementRole, _ raw: String, _ title: String?, _ app: AppRef, focused: Bool = false, value: String? = nil) -> ScreenElement {
        var made = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, title: title,
                                 frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, isFocused: focused,
                                 actions: ["AXPress"], app: app)
        made.value = value
        return made
    }

    /// The verdict of the session's own gate. `step`: an action line, or the title of a button to click.
    private static func verdict(_ step: String, _ request: String, _ speaker: RequestSpeaker) async -> String {
        let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
        let line = Action(line: step)
        let field = element("f", .textArea, "AXTextArea", nil, app, focused: true, value: "texto")
        let button = element("b", .button, "AXButton", line == nil ? step : "Ok", app)
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [button, field], capturedAt: Date(), focusedElement: field.id)
        guard let action = line ?? Action(line: "click @b") else { return "?" }
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: ActionStep(id: UUID(), action: action, origin: .planner),
            context: StepGateContext(snapshot: snapshot, focusedApp: app, screenTextInPrompt: true,
                                     clipboard: ClipboardAssessment(isEmpty: false, textLength: 4), url: URL(string: "https://site.example/"),
                                     userRequestText: request, turnID: UUID(), speaker: speaker, isWebPage: true))
        switch decision {
        case .allow: return "runs"
        case .confirm: return "asks"
        default: return "blocks"
        }
    }

    // MARK: A call is sound

    /// Who speaks in a call by name while one process plays, media or not.
    private static func speaker(whilePlaying isMedia: Bool) -> RequestSpeaker {
        let heard = CoreAudioPlaybackProbe.counts(.init(pid: 9, isRunning: true), as: .anySound, ownPID: 7) { _ in isMedia }
        return RequestOrigin.wakePhrase.speaker(soundPlaying: heard)
    }

    @Test(arguments: [
        ("us.zoom.xos", nil as String?, false), ("com.microsoft.teams2", nil, false), ("com.apple.FaceTime", nil, false),
        ("net.whatsapp.WhatsApp", nil, false), ("com.hnc.Discord", nil, false), ("com.google.Chrome.helper", nil, true),
        ("com.example.chess", "public.app-category.board-games", false),
    ])
    func somebodyInACallOrAGameIsNotThePerson(bundle: String, category: String?, capturing: Bool) async {
        let isMedia = CoreAudioPlaybackProbe.countsAsMedia(bundleID: bundle, category: category, path: "/Applications/A.app", capturing: capturing)
        #expect(!isMedia, "still nothing to pause")
        #expect(await Self.verdict("Enviar", "manda esse contrato pro João", Self.speaker(whilePlaying: isMedia)) == "asks")
        #expect(await Self.verdict("Pagar", "paga a conta", Self.speaker(whilePlaying: isMedia)) == "asks")
    }

    /// Without the name, in the minute after a request.
    @Test func whatPassesInTheOpenWindowOverSound() {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog()).fastPath
        func passes(_ text: String) -> Bool { HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: true) }
        for text in ["clica no botão de aceitar", "abre o link que eu te mandei", "manda pra mim o contrato", "fecha a janela", "fecha a aba",
                     "apaga esse arquivo", "abre a planilha", "escreve aí o meu telefone"] {
            #expect(!passes(text), "\(text)")
        }
        for text in ["aumenta o volume", "nova aba", "volta"] { #expect(passes(text), "\(text)") }
    }

    /// The words of the open window, as the panel hands them on.
    @Test("measured to be in the room, the gate asks as in silence", arguments: [
        ("press cmd+w", "fecha a aba", "runs"), ("press page-down", "rola pra baixo", "runs"), ("Próxima", "clica em próxima", "runs"),
        ("Enviar", "manda a mensagem", "asks"), ("Publicar", "publica o post", "asks"), ("Pagar", "paga a conta", "asks"),
        ("Excluir", "exclui isso", "asks"), ("press cmd+q", "fecha o Chrome", "asks"),
    ])
    func whatTheRoomAsksFor(step: String, request: String, verdict: String) async throws {
        for origin in [RequestOrigin.openMicrophone, .wakePhrase] {
            let voice = HeardVoice(request: request, origin: origin, locale: "pt-BR", soundWhileSaid: true, isJudgedRequest: true, measured: .room)
            try await voice.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            for await event in voice.events {
                guard case let .transcript(heard) = event else { continue }
                #expect(heard.speaker(soundPlaying: true) == (origin == .wakePhrase ? .caller : .anyone))
                #expect(heard.isDeliberate && !heard.mayBeTheLoudspeaker)
                let quiet = Transcript(id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: heard.startedAt, updatedAt: heard.updatedAt,
                                       providerID: "test", origin: origin)
                let measured = await Self.verdict(step, request, heard.speaker(soundPlaying: true))
                #expect(await Self.verdict(step, request, quiet.speaker(soundPlaying: false)) == measured, "as in silence")
                if origin == .openMicrophone { #expect(measured == verdict, "\(step)") }
                break
            }
        }
    }

    // MARK: The open conversation, with a video playing

    @Test(arguments: ["clica no botão de inscrever", "manda esse vídeo para um amigo", "abre o link na descrição"])
    func theOpenConversationLetsNoVideoThrough(text: String) async {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog()).fastPath
        let names = WakePhraseDetector(phrases: ["Versailles"])
        for playing in [true, nil] as [Bool?] {
            #expect(!HeardVoice.isForTheConversation(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing, names: names))
        }
        let now = Date()
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test",
                               origin: .openMicrophone, conversation: .playing)
        #expect(await Self.verdict("Enviar", "manda esse vídeo para um amigo", heard.speaker(soundPlaying: false)) == "asks")
    }

    // MARK: The name said by a video of this Mac

    @Test func whatWaitsForThePersonWhenAVideoSaysTheName() async {
        for (step, request) in [
            ("Aceitar", "clica em aceitar"), ("Ligar", "liga pra Ana"), ("Participar", "entra na reunião"), ("Bloquear", "bloqueia a Ana"),
            ("Substituir", "substitui o arquivo"), ("Permitir", "clica em permitir"), ("Confirmar", "clica em confirmar"),
            ("Transferir", "clica em transferir"), ("Excluir", "exclui isso"), ("Baixar", "baixa o arquivo"), ("press return", "aperta enter"),
            ("press cmd+return", "aperta command enter"), ("press cmd+c", "copia isso"), ("open \"Terminal\"", "abre o terminal"),
            ("open-url tel:+5511999999999", "liga pra esse número"), ("open-url facetime://ana@example.com", "liga pra Ana"),
            ("open-url shortcuts://run-shortcut?name=Enviar", "roda o atalho enviar"), ("Curtir", "curte esse vídeo"),
        ] {
            #expect(await Self.verdict(step, request, .loudspeaker) != "runs", "\(step)")
        }
        // By decision, what does no lasting harm goes on.
        for (step, request) in [("Próxima", "clica em próxima"), ("press cmd+w", "fecha a janela"), ("type \"oi\"", "escreve oi")] {
            #expect(await Self.verdict(step, request, .loudspeaker) == "runs", "\(step)")
        }
    }

    // MARK: The name

    private static let calls = [
        "qual é a capital da Austrália", "clica em enviar", "me ajuda com esse texto", "coloca um timer de dez minutos", ", troca de música",
        "silêncio", "quero falar com a Ana", "liga o modo escuro", ", o que está escrito aqui", "tá me ouvindo", "vê se chegou e-mail da Ana",
        ", faz um resumo disso", "será que vai chover", "quem ganhou o jogo", ", boa noite, fecha tudo", "avisa a Ana que eu atrasei",
        "coloca o vídeo em tela cheia", "acende a luz da tela", ", lista de compras", "onde está o meu arquivo",
        "turn on dark mode", "what does this mean", ", next song", "who won the game", "start a new document",
        "I'm looking for a file", ", louder", "could you close this tab", "where did I save the report", "hang up",
    ]
    private static let mentions = [
        "mostra como o rei vivia", "abre as portas para o público amanhã", "entra em greve na segunda", "ganha um novo jardim",
        "recebe hoje a rainha da Dinamarca", "toca o coração de quem visita", ", na França, é lindo", "deixa todo mundo de boca aberta",
        "mantém viva a memória do rei", "sai na frente na disputa", "perde para o Lyon por dois a zero", "vence o Paris na estreia",
        "faz parte da história da França", "vale a visita", "para o trânsito da região", "segue como o destino favorito dos turistas",
        "leva dois dias para visitar", "traz à memória os tempos do rei", "abre nova exposição", "fecha as portas mais cedo hoje",
        "show the power of the king", "draws crowds every summer", "open daily from nine", "play an important role in history",
        "run by the state since 1837", "is worth a visit", "takes your breath away", "read more in the description",
        "gardens are open today", "look amazing at sunset",
    ]

    private static func isCall(_ rest: String) -> Bool {
        let detector = WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"])
        if case .match = detector.evaluate(rest.hasPrefix(",") ? "Versailles" + rest : "Versailles " + rest, isFinal: true) { return true }
        return false
    }

    /// Chosen among verbs that are both an order and a statement: the worst case, counted so that it does not grow.
    @Test func theTwoMistakesOnTheWorstSentences() {
        let missed = Self.calls.filter { !Self.isCall($0) }, wrong = Self.mentions.filter(Self.isCall)
        #expect(missed.count <= 5, "\(missed)")
        #expect(wrong.count <= 20, "\(wrong)")
        for heard in ["tá me ouvindo", "será que vai chover", "who won the game", "where did I save the report"] {
            #expect(!missed.contains(heard), "\(heard)")
        }
    }

    @Test(arguments: ["Marselha abre as Notas", "Bruxelas abre as Notas", "versátil abre as Notas", "Verônica abre as Notas",
                      "Mercedes abre as Notas"])
    func anotherNameIsNoCall(text: String) {
        #expect(WakePhraseDetector(phrases: ["Versailles", "Oi Versailles"]).evaluate(text, isFinal: true) == .noMatch)
    }

    // MARK: "Pare" while a request runs

    @Test func whatStopsARunningRequest() {
        func stops(_ text: String) -> Bool { RequestStopSpotter.reading(of: text, isFinal: true) == .command(.stop) }
        for text in ["pare", "para", "cancela", "chega", "para com isso", "para tudo", "deixa pra lá", "não era isso", "espera", "stop it"] {
            #expect(stops(text), "\(text)")
        }
        for text in ["não pare de sonhar", "don't stop me now", "a inscrição você cancela quando quiser", "o trem para na estação", "non stop",
                     "cancel anytime", "pare para pensar"] {
            #expect(!stops(text), "\(text)")
        }
    }
}
