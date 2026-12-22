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
            #expect(HeardVoice.isForTheAssistant(request, fastPath: fast, locale: "pt-BR"), "\(request)")
        }
        for talk in ["o jogo de ontem foi bom demais", "ela chegou tarde de novo"] {
            #expect(!HeardVoice.isForTheAssistant(talk, fastPath: fast, locale: "pt-BR"), "\(talk)")
        }
    }
}
