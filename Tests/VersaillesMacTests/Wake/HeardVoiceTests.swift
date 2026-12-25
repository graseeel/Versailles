import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Wake: the request already said", .timeLimit(.minutes(3)))
@MainActor
struct HeardVoiceTests {
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var transcripts: [Transcript] = []
        func runTurn(transcript: Transcript) async { transcripts.append(transcript) }
        func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async { transcripts.append(transcript) }
        func interrupt() async {}
    }

    @Test(arguments: [(RequestOrigin.wakePhrase, nil as GoingOn?), (.openMicrophone, nil), (.openMicrophone, .perhaps)])
    func thePanelRunsItOnceWithoutAMicrophone(origin: RequestOrigin, goesOn: GoingOn?) async {
        let coordinator = Coordinator(), model = InvocationPanelModel()
        var presented = 0
        let controller = InvocationPanelController(
            model: model, voice: HeardVoice(request: "abre o YouTube", origin: origin, locale: "pt-BR", goesOn: goesOn),
            coordinator: coordinator, idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(60),
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: { presented += 1 }, dismiss: {}, announce: { _ in },
            frontmostApplication: { "com.apple.finder" }, frontmostLimit: UnexercisedClocks.frontmostLimit)
        controller.open(mode: .voiceOnly)
        await waitWhile { await coordinator.transcripts.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text) == ["abre o YouTube"])
        #expect(await coordinator.transcripts.first?.origin == origin)
        #expect(await coordinator.transcripts.first?.goesOn == goesOn)
        #expect(presented == 1)
        await controller.shutdown()
    }

    @Test func theOpenWindowTakesRequestsAndLeavesTheRoomsTalkAlone() {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])).fastPath
        for request in ["abre as Notas", "cria uma nova nota", "rola a página para baixo"] {
            #expect(HeardVoice.isForTheAssistant(request, fastPath: fast, locale: "pt-BR", soundPlaying: false), "\(request)")
        }
        // The Mac plays sound, or cannot tell: only what moves the screen or the sound passes.
        for playing in [true, nil] as [Bool?] {
            for request in ["pausa", "aumenta o volume", "rola a página para baixo", "volta", "nova aba",
                            "abre uma nova janela", "minimiza a janela", "tela cheia", "para", "vai para o fim da página"] {
                #expect(HeardVoice.isForTheAssistant(request, fastPath: fast, locale: "pt-BR", soundPlaying: playing), "\(request)")
            }
            for request in ["fecha a aba", "fecha a janela", "fecha essa aba", "close the tab", "aperta command w", "abre as Notas",
                            "cria uma nova nota", "fecha as Notas", "aperta enter", "digita oi", "copia isso",
                            "pesquisa receitas de bolo", "abre as Notas e escreve oi", "qual a previsão do tempo"] {
                #expect(!HeardVoice.isForTheAssistant(request, fastPath: fast, locale: "pt-BR", soundPlaying: playing), "\(request)")
            }
        }
        // What only sounds like it passes in silence, never over sound.
        for playing in [true, false, nil] as [Bool?] {
            #expect(HeardVoice.isForTheAssistant("Ela é cheia.", fastPath: fast, locale: "pt-BR", soundPlaying: playing) == (playing == false))
        }
        // Of a player, if one is on the screen: the session drops them when none is.
        for playing in [true, false, nil] as [Bool?] {
            for request in ["Vai pro meio.", "pula 10", "volta 15", "go to the middle", "skip 10"] {
                #expect(HeardVoice.isForTheAssistant(request, fastPath: fast, locale: "pt-BR", soundPlaying: playing), "\(request)")
            }
        }
        for talk in ["vai pro meio da sala", "vai pro meio?", "pula 10 casas", "pula 2 reais"] {
            #expect(!HeardVoice.isForTheAssistant(talk, fastPath: fast, locale: "pt-BR", soundPlaying: true), "\(talk)")
        }
        for talk in ["o jogo de ontem foi bom demais", "ela chegou tarde de novo"] {
            #expect(!HeardVoice.isForTheAssistant(talk, fastPath: fast, locale: "pt-BR", soundPlaying: false), "\(talk)")
        }
    }

    /// A video may say the name, a remark and an order: over sound, only an order right after the name is a call.
    @Test(arguments: [true, false, nil] as [Bool?])
    func anOrderPastARemarkIsNoCallOverSound(playing: Bool?) {
        let fast = FastPathEngine(), names = WakePhraseDetector(phrases: ["Versailles"])
        func isForTheConversation(_ text: String) -> Bool {
            HeardVoice.isForTheConversation(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing, names: names)
        }
        for text in ["Versailles, acabou o café aqui em casa, abre o site do mercado.", "Versailles, my battery is almost dead, turn on low power mode."] {
            #expect(isForTheConversation(text) == (playing == false), "\(text)")
        }
        #expect(isForTheConversation("Versailles, abre o site do mercado."))
    }

    /// With nothing running, whoever is there is asked to cancel, however it is asked. What names a thing is a request, and the
    /// name calls.
    @Test(arguments: [true, false, nil] as [Bool?])
    func whatStopsNothingIsSaidToSomebodyThere(playing: Bool?) {
        let fast = FastPathEngine(), names = WakePhraseDetector(phrases: ["Versailles"])
        func isForTheConversation(_ text: String) -> Bool {
            HeardVoice.isForTheConversation(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing, names: names)
        }
        for text in ["Pode cancelar.", "Você pode cancelar isso pra mim?", "Pode cancelar o pedido.", "Can you cancel it?", "Could you cancel that, please?"] {
            #expect(!HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: playing), "\(text)")
            #expect(!isForTheConversation(text), "\(text)")
            #expect(isForTheConversation("Versailles, \(text)"), "\(text)")
        }
        for text in ["Chega, não quero mais.", "Chega um momento em que a gente cansa.", "Chega de conversa.", "Enough, I got it."] {
            #expect(!isForTheConversation(text), "\(text)")
        }
        for text in ["Chega.", "Já chega.", "Enough."] { #expect(isForTheConversation(text), "\(text)") }
        for text in ["Pode cancelar a reunião das três.", "Can you cancel my appointment", "Pode cancelar, Versailles."] {
            #expect(HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: false), "\(text)")
        }
    }

    @Test("the open window goes on with the request before, over sound and in silence, and only with that", arguments: [true, false, nil] as [Bool?])
    func theOpenWindowGoesOnWithTheLastRequest(playing: Bool?) {
        let fast = FastPathEngine()
        func passes(_ text: String, after line: String?, _ locale: String = "pt-BR") -> Bool {
            HeardVoice.isForTheAssistant(text, fastPath: fast, locale: locale, soundPlaying: playing, lastActionLine: line)
        }
        for text in ["mais 10 segundos", "10 segundos pra frente", "menos 10 segundos"] { #expect(passes(text, after: nil), "\(text)") }
        for text in ["another 10 seconds", "10 more seconds"] { #expect(passes(text, after: nil, "en-US"), "\(text)") }
        for text in ["mais 10", "mais um minuto", "mais", "só mais um pouquinho", "de novo", "outra vez", "volta 5", "volta um pouco", "again", "a bit more"] {
            #expect(passes(text, after: "skip 10"), "\(text)")
        }
        for line in ["volume 2", "press cmd+equal", "scroll focused 0,-400"] {
            for text in ["mais", "mais um pouco", "de novo"] { #expect(passes(text, after: line), "\(text) after \(line)") }
        }
        for line in ["track next media", "press cmd+z", "tab switched"] {
            for text in ["de novo", "mais uma", "mais uma vez"] { #expect(passes(text, after: line), "\(text) after \(line)") }
        }
        for text in ["mais", "mais um pouco", "de novo", "outra vez", "again", "mais 10", "mais uma"] { #expect(!passes(text, after: nil), "\(text)") }
        for text in ["mais 10 reais", "mais um pouco de café?", "de novo isso", "mais uma pessoa vem hoje", "mais um pouco?"] {
            for line in [nil, "skip 10", "volume 2", "press cmd+z", "scroll focused 0,-400"] as [String?] {
                #expect(!passes(text, after: line), "\(text) after \(line ?? "nothing")")
            }
        }
    }
}
