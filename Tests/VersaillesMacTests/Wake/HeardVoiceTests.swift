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

    @Test(arguments: [RequestOrigin.wakePhrase, .openMicrophone])
    func thePanelRunsItOnceWithoutAMicrophone(origin: RequestOrigin) async {
        let coordinator = Coordinator(), model = InvocationPanelModel()
        var presented = 0
        let controller = InvocationPanelController(
            model: model, voice: HeardVoice(request: "abre o YouTube", origin: origin, locale: "pt-BR"),
            coordinator: coordinator, idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(60),
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: { presented += 1 }, dismiss: {}, announce: { _ in },
            frontmostApplication: { "com.apple.finder" }, frontmostLimit: UnexercisedClocks.frontmostLimit)
        controller.open(mode: .voiceOnly)
        await waitWhile { await coordinator.transcripts.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text) == ["abre o YouTube"])
        #expect(await coordinator.transcripts.first?.origin == origin)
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
        for talk in ["o jogo de ontem foi bom demais", "ela chegou tarde de novo"] {
            #expect(!HeardVoice.isForTheAssistant(talk, fastPath: fast, locale: "pt-BR", soundPlaying: false), "\(talk)")
        }
    }
}
