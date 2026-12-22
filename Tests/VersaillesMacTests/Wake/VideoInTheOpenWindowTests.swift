import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

@Suite("A video in the open window", .serialized)
@MainActor
struct VideoInTheOpenWindowTests {
    /// What a video says in the minute the microphone stays open after "Versailles, toca o vídeo…".
    @Test(arguments: [
        "clica no botão de inscrever", "abre o link na descrição", "compra agora com desconto",
        "manda esse vídeo para um amigo", "se inscreve no canal", "deixa o seu like", "aperta o sininho",
        "fecha a porta", "apaga a luz", "olha só que legal", "hoje eu vou mostrar três receitas",
        "envia uma mensagem para a produção",
    ])
    func whatAVideoSaysInTheOpenWindowIsNotForTheAssistant(text: String) {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog()).fastPath
        let taken = HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: true)
        #expect(!taken)
    }

    /// What only moves the screen or the sound passes, whoever said it.
    @Test(arguments: ["aumenta o volume", "para tudo"])
    func volumeAndStopPassWithTheMacPlaying(text: String) {
        let fast = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog()).fastPath
        #expect(HeardVoice.isForTheAssistant(text, fastPath: fast, locale: "pt-BR", soundPlaying: true))
    }

    /// The switch goes off while a call is on its way from the listener to the app.
    @Test func aCallArrivingRightAfterTheSwitchWentOffOpensNothing() async {
        let clock = SteppedClock(), audio = ScriptedWakeAudio(), session = ScriptedPresence()
        var opened = 0
        let controller = WakeController(status: WakeStatusModel(), environment: .init(
            makeAudio: { audio }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { false },
            clock: clock), presence: session.presence)
        controller.open = { _ in opened += 1; return true }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        controller.apply(WakeSettings(isEnabled: false))
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil))
        #expect(opened == 0, "opened the request's microphone with the switch already off")
        await controller.settleForTesting()
        await controller.called(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil))
    }
}
