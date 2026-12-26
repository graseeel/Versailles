import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
#if canImport(VersaillesMac)
import AppKit
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// Hold the shortcut to talk, tap it to type (20/12/2026).
@Suite("Hold to talk", .timeLimit(.minutes(5))) @MainActor
struct HoldToTalkTests {
    private let t0 = ContinuousClock.now

    // MARK: - Tap or hold

    @Test func aShortPressIsATapAndALongOneIsTalk() {
        var hold = ShortcutHold()
        #expect(hold.press(at: t0, canHold: true) == .open)
        #expect(hold.press(at: t0 + .milliseconds(50), canHold: true) == .none, "a repeat is the same hold")
        #expect(hold.opened() == .none)
        #expect(hold.release(at: t0 + .milliseconds(120)) == .end(.tap))

        #expect(hold.press(at: t0, canHold: true) == .open)
        #expect(hold.opened() == .none)
        #expect(hold.release(at: t0 + .milliseconds(300)) == .end(.tap), "the limit itself is still a tap")

        #expect(hold.press(at: t0, canHold: true) == .open)
        #expect(hold.opened() == .none)
        #expect(hold.release(at: t0 + .milliseconds(301)) == .end(.talk))
        #expect(!hold.isHolding)
    }

    @Test func aReleaseWhileThePillIsStillOpeningIsAppliedWhenItOpens() {
        var hold = ShortcutHold()
        _ = hold.press(at: t0, canHold: true)
        #expect(hold.release(at: t0 + .milliseconds(90)) == .none)
        #expect(hold.opened() == .end(.tap))

        _ = hold.press(at: t0, canHold: true)
        #expect(hold.release(at: t0 + .seconds(2)) == .none)
        #expect(hold.opened() == .end(.talk))
        #expect(!hold.isHolding)
    }

    @Test func escapeDuringTheHoldKeepsTheReleaseFromOpeningAnything() {
        var hold = ShortcutHold()
        _ = hold.press(at: t0, canHold: true)
        _ = hold.opened()
        // Escape closes the pill; the panel reports it, maybe more than once.
        hold.closed()
        hold.closed()
        #expect(hold.release(at: t0 + .seconds(3)) == .none, "not the plain action: that would open a new pill")
        #expect(hold.release(at: t0 + .seconds(4)) == .passThrough, "the next, unrelated release is plain again")
    }

    @Test func anotherKeyJoiningCancelsBeforeOrAfterThePillOpens() {
        var hold = ShortcutHold()
        _ = hold.press(at: t0, canHold: true)
        _ = hold.opened()
        #expect(hold.cancel() == .cancel)
        hold.closed()
        #expect(hold.release(at: t0 + .seconds(1)) == .none)

        _ = hold.press(at: t0, canHold: true)
        #expect(hold.cancel() == .none)
        #expect(hold.opened() == .cancel)
    }

    @Test func aPressThatCannotHoldKeepsThePlainShortcut() {
        var hold = ShortcutHold()
        #expect(hold.press(at: t0, canHold: false) == .none)
        #expect(hold.release(at: t0 + .seconds(1)) == .passThrough)
    }

    @Test func aPressSomebodyElseTookDoesNothingAndNeitherDoesItsRelease() {
        var hold = ShortcutHold()
        let now = ContinuousClock.now
        hold.pressedForNothing()
        #expect(hold.release(at: now + .seconds(1)) == .none)
        #expect(hold.press(at: now + .seconds(2), canHold: true) == .open)
    }

    @Test func aPillThatNeverOpenedAfterTheReleaseLeavesNothingBehind() {
        var hold = ShortcutHold()
        _ = hold.press(at: t0, canHold: true)
        _ = hold.release(at: t0 + .seconds(1))
        hold.closed()
        #expect(hold.release(at: t0 + .seconds(2)) == .passThrough)
    }

    #if canImport(VersaillesMac)
    // MARK: - Lost chord

    /// 20/12/2026: two taps released Fn first; macOS sent a key event at the same instant and the tap was cancelled.
    @Test func theKeyEventSentWithAFnFirstReleaseDoesNotCancel() {
        var chord = ModifierChord(target: [.function, .control])
        #expect(chord.update(flags: [.control], keyCode: 59) == .none)
        #expect(chord.update(flags: [.function, .control], keyCode: 63) == .pressed)
        #expect(!chord.isReleaseEcho(sinceFlagsChange: .milliseconds(1)), "a key with both held is a real key")
        #expect(chord.update(flags: [.control], keyCode: 63) == .none)
        #expect(chord.isReleaseEcho(sinceFlagsChange: .zero))
        #expect(!chord.isReleaseEcho(sinceFlagsChange: .milliseconds(200)), "a key pressed later still cancels")
        #expect(chord.update(flags: [], keyCode: 59) == .fired)
        #expect(!chord.isReleaseEcho(sinceFlagsChange: .zero))
    }

    @Test func aLostReleaseWhileHeldEndsTheHoldOnce() {
        let fn: UInt16 = 0x3F, control: UInt16 = 0x3B
        var chord = ModifierChord(target: [.function, .control])
        _ = chord.update(flags: [.function], keyCode: fn)
        #expect(chord.update(flags: [.function, .control], keyCode: control) == .pressed)
        #expect(chord.releaseLost(current: [.function, .control]) == .none, "still held")
        #expect(chord.releaseLost(current: []) == .fired)
        #expect(chord.releaseLost(current: []) == .none, "only once")
        // The releases arrive late: they change nothing, and the next press works.
        #expect(chord.update(flags: [.function], keyCode: control) == .none)
        #expect(chord.update(flags: [], keyCode: fn) == .none)
        _ = chord.update(flags: [.function], keyCode: fn)
        #expect(chord.update(flags: [.function, .control], keyCode: control) == .pressed)
        #expect(chord.update(flags: [.function], keyCode: control) == .none)
        #expect(chord.update(flags: [], keyCode: fn) == .fired)
    }

    // MARK: - The pill

    /// The held pill shows without the keyboard; the tap hands the keyboard to the field; talking never takes it.
    @Test func onlyTheTapTakesTheKeyboard() async {
        let model = InvocationPanelModel()
        let shown = PresentLog()
        let voice = HoldVoiceFake()
        let tapped = makeController(model: model, voice: voice, shown: shown)
        tapped.open(hold: true)
        #expect(shown.entries == ["voice"])
        tapped.endHold(.tap)
        #expect(shown.entries == ["voice", "focus"])
        tapped.cancel()

        let talkShown = PresentLog()
        let talkVoice = HoldVoiceFake()
        let talked = makeController(model: InvocationPanelModel(), voice: talkVoice, shown: talkShown)
        talked.open(hold: true)
        await waitUntil { await talkVoice.isListening }
        talked.endHold(.talk)
        #expect(talkShown.entries == ["voice"])
        talked.cancel()

        let menuShown = PresentLog()
        makeController(model: InvocationPanelModel(), voice: HoldVoiceFake(), shown: menuShown).open()
        #expect(menuShown.entries == ["present"], "Ativar escuta keeps its pill as before")
    }

    /// 20/12/2026 (app-1727.log): the tap came while the microphone was still opening. The opening is abandoned
    /// and that is no failure: the typing field stays, with no error and no microphone left open.
    @Test func aTapWhileTheMicrophoneOpensLeavesTheFieldAndNoMicrophone() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(startDelay: .milliseconds(80), failsWhenCancelled: true)
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        await waitUntil { await voice.starts == 1 }
        controller.endHold(.tap)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(model.phase == .typing)
        #expect(!(model.announcement ?? "").contains(appText("microfone", "microphone")), "\(model.announcement ?? "")")
        #expect(!controller.isShowingFailure)
        #expect(await !voice.isListening)
    }

    /// 21/12/2026: once the tap made the pill the typing field, nothing there opens the microphone again: not the
    /// keys, not the words, not erasing them back to empty.
    @Test func typingNeverOpensTheMicrophoneAgain() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(startDelay: .milliseconds(80), failsWhenCancelled: true)
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        await waitUntil { await voice.starts == 1 }
        controller.endHold(.tap)
        controller.keyPressed()
        model.draft = "abre"
        model.draft = ""
        controller.keyPressed()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(model.phase == .typing)
        #expect(await voice.starts == 1)
        #expect(await !voice.isListening)
        controller.cancel()
    }

    @Test func tapOpensTheTypingFieldWithoutVoice() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake()
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        #expect(model.phase == .listening, "the microphone opens on the press")
        #expect(controller.isHolding)
        await waitUntil { await voice.starts == 1 }
        #expect(await voice.manualEndpointing == [true])

        controller.endHold(.tap)
        #expect(model.phase == .typing)
        #expect(model.mode == .textOnly)
        #expect(controller.hasIdleTimer)
        await waitUntil { await voice.stops >= 1 }
        #expect(await voice.finishes == 0, "a tap throws the audio away")
        model.draft = "abre a Calculadora"
        model.submit()
        await waitUntil { await self.coordinator.transcripts.count == 1 }
        #expect(await coordinator.transcripts.map(\.text) == ["abre a Calculadora"])
        #expect(await coordinator.transcripts.first?.providerID == "keyboard")
    }

    @Test func holdingSendsTheWholeSpeechOnRelease() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "abre a Calculadora e calcula dois mais dois")
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        await waitUntil { await voice.isListening }
        // A pause long enough for the detector: ignored while the keys are down.
        voice.emit(.userSpeechStarted)
        voice.emit(.endpointReached)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.phase == .listening)
        #expect(await coordinator.transcripts.isEmpty)

        controller.endHold(.talk)
        await waitUntil { await self.coordinator.transcripts.count == 1 }
        #expect(await voice.finishes == 1)
        #expect(await coordinator.transcripts.map(\.text) == ["abre a Calculadora e calcula dois mais dois"])
    }

    @Test func aReleaseWhileTheMicrophoneIsStillOpeningFinishesOnceItOpens() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "abre o Safari", startDelay: .milliseconds(120))
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        controller.endHold(.talk)
        #expect(await voice.finishes == 0)
        await waitUntil { await self.coordinator.transcripts.count == 1 }
        #expect(await voice.finishes == 1)
        #expect(await coordinator.transcripts.map(\.text) == ["abre o Safari"])
    }

    @Test func releasingWithoutSpeakingSaysSoInsteadOfSendingNothing() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "  ")
        // The error must still be there when the test looks: its hold does not run out here.
        let controller = makeController(model: model, voice: voice, failureHold: UnexercisedClocks.idleTimeout)
        controller.open(hold: true)
        await waitUntil { await voice.isListening }
        controller.endHold(.talk)
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == appText("Não entendi o pedido. Tente de novo.", "I didn't understand the request. Try again."))
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func wordsInALanguageThePersonDoesNotUseAreSaidNotUnderstoodAndReachNoModel() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "Ouais mais c'est bon.")
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        await waitUntil { await voice.isListening }
        controller.endHold(.talk)
        await waitUntil { model.phase == .failed }
        #expect(model.announcement == InvocationPanelController.notUnderstood)
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func escapeWhileHoldingClosesAndTheReleaseChangesNothing() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "não envie")
        var dismissed = 0
        let controller = makeController(model: model, voice: voice, dismiss: { dismissed += 1 })
        controller.open(hold: true)
        await waitUntil { await voice.isListening }
        controller.cancel()
        #expect(model.phase == .hidden)
        #expect(!controller.isActive)
        #expect(dismissed == 1)
        controller.endHold(.talk)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await voice.finishes == 0)
        #expect(await coordinator.transcripts.isEmpty)
        await waitUntil { await voice.stops >= 1 }
        #expect(await voice.stops >= 1, "the microphone is closed")
    }

    /// 20/12/2026: Sotto, a dictation app on the same Fn key, pasted 421 characters into the pill's field
    /// 0.3 s after the release; typing wins in the old pill, so the microphone closed as it opened.
    @Test func textPastedIntoTheFieldWhileHoldingDoesNotStopTheMicrophone() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake(finalText: "abre a Calculadora")
        let controller = makeController(model: model, voice: voice)
        controller.open(hold: true)
        await waitUntil { await voice.isListening }
        model.draft = String(repeating: "texto colado por outro app ", count: 15)
        controller.keyPressed()
        #expect(model.phase == .listening)
        #expect(await voice.stops == 0)
        controller.endHold(.talk)
        await waitUntil { await self.coordinator.transcripts.count == 1 }
        #expect(await coordinator.transcripts.map(\.text) == ["abre a Calculadora"])
    }

    @Test func theOldPillStillLetsTypingWin() async {
        let model = InvocationPanelModel()
        let voice = HoldVoiceFake()
        let controller = makeController(model: model, voice: voice)
        controller.open()
        #expect(!controller.isHolding)
        model.draft = "a"
        #expect(model.phase == .typing)
        controller.cancel()
    }

    // MARK: - Helpers

    private let coordinator = HoldCoordinatorFake()

    private func makeController(model: InvocationPanelModel, voice: HoldVoiceFake,
                                dismiss: @escaping () -> Void = {},
                                shown: PresentLog? = nil,
                                failureHold: Duration = .milliseconds(10)) -> InvocationPanelController {
        InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: failureHold,
            microphoneLimit: .seconds(5), audioLimit: .seconds(5), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: { shown?.entries.append("present") }, dismiss: dismiss, announce: { _ in },
            presentForVoice: { shown?.entries.append("voice") },
            focusForTyping: { shown?.entries.append("focus") })
    }

    /// Ends when the condition holds; only the suite's time limit ends a wait for what never comes.
    private func waitUntil(_ condition: () async -> Bool) async {
        await waitWhile(every: .milliseconds(2)) { await !condition() }
    }
    #endif
}

#if canImport(VersaillesMac)
private actor HoldVoiceFake: InvocationVoiceControlling {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level: AsyncStream<Float>
    private let levelContinuation: AsyncStream<Float>.Continuation
    private let finalText: String
    private let startDelay: Duration
    /// Like the real audio input once the opening is abandoned: a cancelled start throws its own error.
    private let failsWhenCancelled: Bool
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var finishes = 0
    private(set) var manualEndpointing: [Bool] = []
    private(set) var isListening = false

    init(finalText: String = "", startDelay: Duration = .zero, failsWhenCancelled: Bool = false) {
        self.finalText = finalText
        self.startDelay = startDelay
        self.failsWhenCancelled = failsWhenCancelled
        (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self)
        (level, levelContinuation) = AsyncStream.makeStream(of: Float.self)
    }

    func setManualEndpointing(_ manual: Bool) async { manualEndpointing.append(manual) }

    func startListening(locale: String, format: AudioFormat) async throws {
        starts += 1
        if startDelay > .zero { try? await Task.sleep(for: startDelay) }
        if failsWhenCancelled, Task.isCancelled { throw VersaillesError.cancelled }
        isListening = true
        levelContinuation.yield(0.2)
    }

    func stopListening() async {
        stops += 1
        isListening = false
    }

    var isListeningNow: Bool { isListening }

    func finishUtterance() async {
        guard isListening else { return }
        finishes += 1
        isListening = false
        let now = Date()
        continuation.yield(.transcript(Transcript(id: UUID(), text: finalText, isFinal: true, locale: "pt-BR",
                                                  startedAt: now, updatedAt: now, providerID: "fake")))
        continuation.yield(.endpointReached)
    }

    nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
}

private actor HoldCoordinatorFake: InvocationTurnCoordinating {
    private(set) var transcripts: [Transcript] = []
    func runTurn(transcript: Transcript) async { transcripts.append(transcript) }
    func interrupt() async {}
}

@MainActor private final class PresentLog {
    var entries: [String] = []
}
#endif
