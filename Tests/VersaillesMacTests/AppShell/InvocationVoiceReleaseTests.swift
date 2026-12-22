import Foundation
import os
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

// Round 7b (21/12/2026): the recognizer starts loading when the shortcut is pressed. When the press becomes a tap
// that types, or the microphone is not there, the panel says so once, and the app gives back what was loaded.

private final class Releases: Sendable {
    private let reasons = OSAllocatedUnfairLock(initialState: [String]())
    func record(_ reason: String) { reasons.withLock { $0.append(reason) } }
    var all: [String] { reasons.withLock { $0 } }
}

private actor OpenMicrophone: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
}

/// The engine does not start, as with the lid closed.
private actor MissingMicrophone: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("audio engine did not start (OSStatus -10875)")
    }
    func stopListening() async {}
}

private actor QuietCoordinator: InvocationTurnCoordinating {
    func runTurn(transcript: Transcript) async {}
    func interrupt() async {}
}

@Suite(.timeLimit(.minutes(2))) @MainActor
struct InvocationVoiceReleaseTests {
    private func controller(voice: any InvocationVoiceControlling, model: InvocationPanelModel,
                            releases: Releases) -> InvocationPanelController {
        InvocationPanelController(
            model: model, voice: voice, coordinator: QuietCoordinator(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .seconds(30),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in }, voiceNotNeeded: { releases.record($0) })
    }

    @Test func aTapThatTypesGivesTheVoiceBack() async {
        let model = InvocationPanelModel()
        let releases = Releases()
        let panel = controller(voice: OpenMicrophone(), model: model, releases: releases)
        panel.open(hold: true)
        panel.endHold(.tap)
        #expect(model.phase == .typing)
        #expect(releases.all == ["tap"])
        panel.cancel()
    }

    @Test func aMicrophoneThatDoesNotOpenGivesTheVoiceBackOnce() async {
        let model = InvocationPanelModel()
        let releases = Releases()
        let panel = controller(voice: MissingMicrophone(), model: model, releases: releases)
        panel.open(hold: true)
        await waitUntil { model.phase == .failed }
        #expect(releases.all == ["microphone"])
        // The shortcut on the error opens the typing field: nothing more to give back.
        panel.shortcutPressed()
        #expect(model.phase == .typing)
        #expect(releases.all == ["microphone"])
        panel.cancel()
    }

    @Test func aHoldThatBecomesSpeechKeepsTheVoice() async {
        let model = InvocationPanelModel()
        let releases = Releases()
        let panel = controller(voice: OpenMicrophone(), model: model, releases: releases)
        panel.open(hold: true)
        await waitUntil { panel.microphoneListeningForTesting }
        panel.endHold(.talk)
        for _ in 0..<20 { await Task.yield() }
        #expect(releases.all.isEmpty)
        panel.cancel()
    }

    @Test func everyOpeningSaysItAgain() async {
        let model = InvocationPanelModel()
        let releases = Releases()
        let panel = controller(voice: OpenMicrophone(), model: model, releases: releases)
        panel.open(hold: true)
        panel.endHold(.tap)
        panel.cancel()
        panel.open(hold: true)
        panel.endHold(.tap)
        #expect(releases.all == ["tap", "tap"])
        panel.cancel()
    }

    private func waitUntil(_ condition: () -> Bool) async {
        await waitWhile { !condition() }
    }
}
