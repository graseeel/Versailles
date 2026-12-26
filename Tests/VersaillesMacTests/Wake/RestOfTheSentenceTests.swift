import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

private struct OpenApps: FastPathApplicationResolving {
    static let names = ["Notas", "Mail"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? { false }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

/// The start of a sentence ran at a short pause, and the person went on.
@Suite("Wake: the rest of a sentence whose start ran", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct RestOfTheSentenceTests {
    private func opened(by rest: String, after done: String = "abre o Notas", source: WakeActivationSource = .wakePhrase,
                        soundWhileSaid: Bool? = false, hasOpened: Bool = true) async -> (calls: [WakeActivation], isFree: Bool) {
        let session = ScriptedPresence()
        let controller = WakeController(status: WakeStatusModel(), environment: .init(
            makeAudio: { ScriptedWakeAudio() }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { soundWhileSaid },
            requestAtAPause: {
                RequestAtAPause(fastPath: FastPathEngine(appResolver: OpenApps()), applicationNames: { OpenApps.names }, locale: "pt-BR")
            }, clock: SteppedClock()), presence: session.presence)
        var calls: [WakeActivation] = []
        controller.open = { calls.append($0); return true }
        controller.isForTheAssistant = { words, _ in words.contains("Mail") }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        var call = WakeActivation(source: source, phrase: source == .wakePhrase ? "Versailles" : nil, request: "\(done) \(rest)", soundWhileSaid: soundWhileSaid)
        call.goesOnWith = done
        controller.lastRequestOpened = hasOpened
        await controller.called(call)
        let isFree = !controller.requestRunning
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
        return (calls, isFree)
    }

    @Test("what is left is a request of the same call", arguments: [
        ("abre o Notas", "e fecha o Mail", "e fecha o Mail"), ("open Notas", "and close Mail", "and close Mail"),
    ])
    func whatIsLeft(done: String, rest: String, request: String) async {
        let (calls, _) = await opened(by: rest, after: done)
        #expect(calls.map(\.request) == [request])
        #expect(calls.first?.origin == .wakePhrase && calls.first?.continuesLastAction == false)
    }

    @Test("what asks for nothing more opens nothing, and the listening comes back", arguments: [
        ("abre o Notas", "por favor"), ("open Notas", "please"), ("rola pra baixo", "um pouco"),
    ])
    func nothingLeft(done: String, rest: String) async {
        let (calls, isFree) = await opened(by: rest, after: done)
        #expect(calls.isEmpty && isFree)
    }

    @Test func aChangeOfMindIsReadWhole() async {
        let (calls, _) = await opened(by: "não, o Mail")
        #expect(calls.map(\.request) == ["abre o Notas não, o Mail"])
    }

    @Test("an app that did not open is asked for again, with what is to be done in it", arguments: [
        ("abre o Notas", "e escreve comprar leite", ["abre o Notas e escreve comprar leite"]), ("abre o Notas", "por favor", []),
        ("rola pra baixo", "e abre o Mail", ["e abre o Mail"]),
    ])
    func whatDidNotOpen(done: String, rest: String, requests: [String]) async {
        let (calls, _) = await opened(by: rest, after: done, hasOpened: false)
        #expect(calls.map(\.request) == requests)
    }

    @Test func whatChangesTheActionSaysSo() async {
        let (calls, _) = await opened(by: "daqui a dez minutos", after: "pausa o vídeo")
        #expect(calls.first?.continuesLastAction == true)
    }

    /// The name was said in silence. A video that began with the action could say the rest.
    @Test("over a sound of this Mac the rest is judged as in the open window", arguments: [true, nil] as [Bool?])
    func overSound(soundWhileSaid: Bool?) async {
        let (calls, _) = await opened(by: "e apaga essa linha", soundWhileSaid: soundWhileSaid)
        #expect(calls.isEmpty)
    }
}
