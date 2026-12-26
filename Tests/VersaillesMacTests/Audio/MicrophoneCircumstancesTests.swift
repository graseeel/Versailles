import Foundation
import Testing
#if canImport(VersaillesMac)
import os
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif
import VersaillesCore
import VersaillesRuntime

@Suite struct MicrophoneCircumstancesTests {
    @Test(arguments: [
        (true, true, true),
        (true, false, false), (false, true, false), (false, false, false),
        (nil, true, false), (true, nil, false), (nil, nil, false),
    ] as [(Bool?, Bool?, Bool)])
    func onlyAClosedLidWithTheBuiltInMicrophoneIsNamedAsTheCause(lid: Bool?, builtIn: Bool?, named: Bool) {
        let circumstances = MicrophoneCircumstances(lidClosed: lid, defaultInputIsBuiltIn: builtIn)
        #expect(circumstances.lidDisconnectsInput == named)
        for languages in [["pt-BR"], ["en-US"]] {
            #expect((circumstances.message(preferredLanguages: languages) != MicrophoneCircumstances.genericFailure(in: languages)) == named)
        }
        #expect(circumstances.logLine.hasPrefix(named ? "mic unavailable reason=lidClosed " : "mic unavailable reason=unknown "))
    }

    @Test func theLogSaysWhatWasReadInFixedWords() {
        #expect(MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: true).logLine
            == "mic unavailable reason=lidClosed lidClosed=true builtIn=true otherApp=unknown")
        #expect(MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: false).logLine
            == "mic unavailable reason=unknown lidClosed=true builtIn=false otherApp=unknown")
        #expect(MicrophoneCircumstances.unread.logLine
            == "mic unavailable reason=unknown lidClosed=unknown builtIn=unknown otherApp=unknown")
        #expect(MicrophoneCircumstances(lidClosed: false, defaultInputIsBuiltIn: true, otherAppUsesInput: true).logLine
            == "mic unavailable reason=otherApp lidClosed=false builtIn=true otherApp=true")
    }

    @Test func anotherAppHoldingTheInputIsNamedWhenTheLidIsNotTheCause() {
        let other = MicrophoneCircumstances(lidClosed: false, defaultInputIsBuiltIn: true, otherAppUsesInput: true)
        #expect(other.message(preferredLanguages: ["pt-BR"]) == "Outro app pode estar usando o microfone.")
        #expect(other.message(preferredLanguages: ["en-US"]) == "Another app may be using the microphone.")
        let nobody = MicrophoneCircumstances(lidClosed: false, defaultInputIsBuiltIn: true, otherAppUsesInput: false)
        #expect(nobody.message(preferredLanguages: ["pt-BR"]) == MicrophoneCircumstances.genericFailure(in: ["pt-BR"]))
        // The closed lid stays the cause named first.
        let lid = MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: true, otherAppUsesInput: true)
        #expect(lid.message(preferredLanguages: ["pt-BR"]).hasPrefix("Microfone desligado com a tampa fechada"))
    }

    @Test(arguments: [
        (["pt-BR"], "Microfone desligado com a tampa fechada. Toque no atalho para digitar."),
        (["pt-PT", "en-US"], "Microfone desligado com a tampa fechada. Toque no atalho para digitar."),
        (["en-US"], "Microphone is off while the lid is closed. Tap the shortcut to type."),
        (["en-GB", "pt-BR"], "Microphone is off while the lid is closed. Tap the shortcut to type."),
        (["fr-FR"], "Microphone is off while the lid is closed. Tap the shortcut to type."),
    ])
    func theCauseAndTheWayOutAreSaidInTheSystemLanguage(languages: [String], expected: String) {
        let circumstances = MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: true)
        #expect(circumstances.message(preferredLanguages: languages) == expected)
    }

    @Test func windowsCausesAreNamedInPlainWordsWithoutMacTerms() {
        let denied = MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil, accessDenied: true)
        let deniedPt = denied.message(preferredLanguages: ["pt-BR"], on: .windows)
        let deniedEn = denied.message(preferredLanguages: ["en-US"], on: .windows)
        #expect(deniedPt.contains("Configurações") && !deniedPt.contains("Mac") && !deniedPt.contains("Ajustes"))
        #expect(deniedEn.contains("Settings") && !deniedEn.contains("Mac"))
        #expect(denied.logLine.hasPrefix("mic unavailable reason=accessDenied "))

        let missing = MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil, noMicrophone: true)
        #expect(missing.message(preferredLanguages: ["pt-BR"], on: .windows).contains("Nenhum microfone encontrado"))
        #expect(missing.message(preferredLanguages: ["en-US"], on: .windows).contains("No microphone found"))
        #expect(missing.logLine.hasPrefix("mic unavailable reason=noMicrophone "))

        let inUse = MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil, deviceInUse: true)
        #expect(inUse.message(preferredLanguages: ["pt-BR"], on: .windows).contains("modo exclusivo"))
        #expect(inUse.message(preferredLanguages: ["en-US"], on: .windows).contains("exclusive mode"))
        #expect(inUse.logLine.hasPrefix("mic unavailable reason=deviceInUse "))

        let muted = MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil, muted: true)
        #expect(muted.message(preferredLanguages: ["pt-BR"], on: .windows).contains("mudo"))
        #expect(muted.message(preferredLanguages: ["en-US"], on: .windows).contains("muted"))
        #expect(muted.logLine.hasPrefix("mic unavailable reason=muted "))
    }
}

#if canImport(VersaillesMac)
@MainActor
@Suite(.timeLimit(.minutes(5))) struct MicrophoneFailureCauseTests {
    private let lidClosed = MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: true)

    @Test func aHeldShortcutWithTheLidClosedSaysWhyAndHowToType() async {
        let model = InvocationPanelModel()
        let reads = ReadCounter()
        let circumstances = lidClosed
        let controller = InvocationPanelController(
            model: model, voice: NeverStartingVoice(), coordinator: CauseCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in },
            microphoneCircumstances: { reads.increment(); return circumstances })
        controller.open(hold: true)
        await waitUntil { model.phase == .failed }
        #expect(model.phase == .failed)
        #expect(model.announcement == lidClosed.message())
        #expect(model.announcement != MicrophoneCircumstances.genericFailure)
        #expect(reads.count == 1)
        controller.cancel()
    }

    @Test func anExternalMicrophoneWithTheLidClosedKeepsTheGenericSentence() async {
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: NeverStartingVoice(), coordinator: CauseCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in },
            microphoneCircumstances: { MicrophoneCircumstances(lidClosed: true, defaultInputIsBuiltIn: false) })
        controller.open(hold: true)
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == MicrophoneCircumstances.genericFailure)
        controller.cancel()
    }

    @Test func aMicrophoneThatOpensReadsNothing() async {
        let model = InvocationPanelModel()
        let reads = ReadCounter()
        let circumstances = lidClosed
        let controller = InvocationPanelController(
            model: model, voice: StartingVoice(), coordinator: CauseCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in },
            microphoneCircumstances: { reads.increment(); return circumstances })
        controller.open(hold: true)
        await waitUntil { controller.microphoneListeningForTesting }
        #expect(controller.microphoneListeningForTesting)
        #expect(reads.count == 0)
        controller.cancel()
    }

    @Test func aTapWhileTheMicrophoneOpensStillGivesTheTypingFieldAndReadsNothing() async {
        let model = InvocationPanelModel()
        let reads = ReadCounter()
        let voice = OpeningVoice()
        let circumstances = lidClosed
        // The clocks never run out: on real time, a stalled machine let the 6 s microphone watchdog fail the pill
        // before the tap, and the idle timer could close the typing field before the last checks.
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: CauseCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in },
            microphoneCircumstances: { reads.increment(); return circumstances })
        controller.open(hold: true)
        await waitUntilAsync { await voice.opening }
        controller.endHold(.tap)
        #expect(model.phase == .typing)
        await waitUntilAsync { await voice.stoppedOpening }
        for _ in 0..<20 { await Task.yield() }
        #expect(await voice.stoppedOpening)
        #expect(model.phase == .typing)
        #expect(!controller.isShowingFailure)
        #expect(reads.count == 0)
        controller.cancel()
    }

    private func waitUntil(_ condition: () -> Bool) async {
        await waitWhile { !condition() }
    }

    private func waitUntilAsync(_ condition: () async -> Bool) async {
        await waitWhile { !(await condition()) }
    }
}

private final class ReadCounter: Sendable {
    private let reads = OSAllocatedUnfairLock(initialState: 0)
    func increment() { reads.withLock { $0 += 1 } }
    var count: Int { reads.withLock { $0 } }
}

/// The engine does not start, as with the lid closed.
private actor NeverStartingVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("audio engine did not start (OSStatus -10875)")
    }
    func stopListening() async {}
}

private actor StartingVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
}

/// Still opening (voice processing takes about a second) until the tap stops it.
private actor OpeningVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    private(set) var opening = false
    private(set) var stoppedOpening = false
    func startListening(locale: String, format: AudioFormat) async throws {
        opening = true
        defer { stoppedOpening = true }
        try await Task.sleep(for: .seconds(86_400))
    }
    func stopListening() async {}
}

private actor CauseCoordinatorFake: InvocationTurnCoordinating {
    func runTurn(transcript: Transcript) async {}
    func interrupt() async {}
}
#endif
