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

    // MARK: What is written in front

    private final class Front: @unchecked Sendable {
        let asked = Locked<[String]>([]), answer = Locked(true), holds = Locked(false)
    }

    /// Says `words` in the open window, through the controller; whether the app opened, and what was asked of the screen.
    private func said(_ words: String, playing: Bool?, measured: MeasuredVoice? = nil, front: Front, clock: SteppedClock = SteppedClock(),
                      advancing: Duration? = nil) async -> (opened: [WakeActivation], hearing: WakeHearing) {
        let audio = ScriptedWakeAudio(), session = ScriptedPresence(), status = WakeStatusModel()
        var opened: [WakeActivation] = []
        let controller = WakeController(status: status, environment: .init(
            makeAudio: { audio }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { playing }, clock: clock), presence: session.presence)
        controller.open = { opened.append($0); return true }
        controller.isForTheAssistant = { words, _ in words.hasPrefix("abre o") }
        controller.measure = { _ in measured }
        controller.isNamedInFront = { [front] words in
            front.asked.update { $0.append(words) }
            if front.holds.value { try? await clock.sleep(for: .seconds(5)) }
            return front.answer.value
        }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        var call = WakeActivation(source: .followUp, phrase: nil, request: words, soundWhileSaid: playing)
        call.written = words
        if let advancing {
            let running = Task { await controller.called(call) }
            await waitWhile { front.asked.value.isEmpty }
            await waitWhile { clock.pending(atLeast: .milliseconds(200)) < 2 }
            clock.advance(by: advancing)
            await running.value
        } else {
            await controller.called(call)
        }
        let hearing = status.hearing
        controller.shutdown()
        await controller.settleForTesting()
        return (opened, hearing)
    }

    @Test func whatIsWrittenInFrontLetsTheWordsIn() async {
        let front = Front()
        let named = await said("assinar o plano pessoal", playing: false, front: front)
        #expect(named.opened.map(\.request) == ["assinar o plano pessoal"] && named.opened.first?.isJudgedRequest == true)
        #expect(front.asked.value == ["assinar o plano pessoal"])
        front.answer.value = false
        #expect(await said("fecha a porta, pessoal", playing: false, front: front).opened.isEmpty)
    }

    @Test func theScreenIsNotReadForWhatTheWordsAlreadySay() async {
        let front = Front()
        #expect(await said("abre o Safari", playing: false, front: front).opened.count == 1 && front.asked.value.isEmpty)
    }

    @Test("what the loudspeaker says stays out, whatever is written in front", arguments: [
        (MeasuredVoice.loudspeaker, false), (nil, false), (.room, true),
    ] as [(MeasuredVoice?, Bool)])
    func overSound(measured: MeasuredVoice?, opens: Bool) async {
        let front = Front()
        // Over sound who speaks is measured only for what the words may ask, or with a second recognizer.
        let clock = SteppedClock()
        let audio = ScriptedWakeAudio(), session = ScriptedPresence()
        var opened = 0
        let controller = WakeController(status: WakeStatusModel(), environment: .init(
            makeAudio: { audio }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { true }, clock: clock), presence: session.presence)
        controller.open = { _ in opened += 1; return true }
        controller.isForTheAssistant = { _, _ in false }
        controller.measure = { _ in measured }
        controller.isNamedInFront = { words in front.asked.update { $0.append(words) }; return true }
        controller.hearsCallsAgain = { true }
        controller.secondReader = SecondReader(prepare: {}, read: { _ in nil }, actsAtOnce: { _, _ in false })
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        var call = WakeActivation(source: .followUp, phrase: nil, request: "assinar o plano pessoal", soundWhileSaid: true)
        call.written = "assinar o plano pessoal"
        call.sound = [AudioChunk(format: WakeEngineAudioSource.format, data: Data(count: 640), hostTimeNanos: 1)]
        await controller.called(call)
        #expect(opened == (opens ? 1 : 0) && front.asked.value.count == (opens ? 1 : 0))
        controller.shutdown()
        await controller.settleForTesting()
    }

    @Test func aScreenThatTakesLongIsNotWaitedFor() async {
        let front = Front()
        front.holds.value = true
        let late = await said("assinar o plano pessoal", playing: false, front: front, advancing: WakeController.limitForTheScreen)
        #expect(late.opened.isEmpty && late.hearing == .setAside("assinar o plano pessoal", .notARequest))
    }
}
