import Observation
import VersaillesRuntime

/// The only one who waits for the next sentence after a request: the listening for the name (`WakeController`) and its open window.
///
/// With the name off, "Continuar ouvindo depois do pedido" still has that window after a spoken request. The listening is then on for the
/// window, and off again with it: at rest there is no microphone, no observer and no timer.
@MainActor
final class WindowsWakeState {
    let status = WakeStatusModel()
    /// Whether a recognizer on this computer may hear what nobody asked to be heard. Without one the listening is never turned on by itself:
    /// it would go and download a voice model.
    var hearsHere: @MainActor () -> Bool = { false }
    /// Nothing waits for the next sentence: says that the shortcut is how to speak again.
    var tellHow: @MainActor () async -> Void = {}
    /// "Testar se ele me ouve", in the Voice page.
    var voiceTest = WakeVoiceTest()
    var testStarted: ContinuousClock.Instant?

    private(set) var controller: WakeController?
    /// What the person chose.
    private(set) var chosen = WakeSettings(isEnabled: false)
    /// On for one window, with the name off.
    private(set) var isLent = false
    private(set) var windowIsOpen = false
    private var isSpoken = false
    private var isWatching = false

    /// `windowChanged`: what is shown of it.
    func connect(_ controller: WakeController, windowChanged: @escaping @MainActor (_ until: ContinuousClock.Instant?) -> Void) {
        self.controller = controller
        controller.windowChanged = { [weak self] until in
            self?.windowIsOpen = until != nil
            windowChanged(until)
            if until == nil { self?.giveBackOnceItIsOver() }
        }
        controller.rested = { [weak self] in self?.giveBackOnceItIsOver() }
    }

    func apply(_ settings: WakeSettings) {
        // "Keep listening after a request" was turned off: the window that is open closes now, with what was being said in it.
        if !settings.followUpEnabled { controller?.endWindow() }
        (chosen, isLent) = (settings, false)
        status.settingsChanged(settings)
    }

    func requestStarted(opensMicrophone: Bool) {
        guard let controller else { return }
        isSpoken = opensMicrophone
        controller.requestStarted(opensMicrophone: opensMicrophone)
    }

    /// `goesOn`: there was a request, and the person may want to say another one.
    func requestEnded(goesOn: Bool) async {
        guard let controller else { return }
        let hears = hearsHere()
        if !goesOn {
            // With the name off, and no window to come, it does not listen even for a moment.
            giveBack()
        } else if isSpoken, hears, let lent = chosen.onlyForTheWindow {
            isLent = true
            controller.apply(lent)
            watchForTrouble()
        }
        controller.requestEnded(madeRequest: goesOn)
        if goesOn, isSpoken, chosen.followUpEnabled, !hears { await tellHow() }
    }

    /// The person closed what listens after a request.
    func endWindow() { controller?.endWindow() }

    /// Words said in a window that was turned off while they were on their way are nobody's.
    func isLate(_ call: WakeActivation) -> Bool { call.source == .followUp && !chosen.followUpEnabled }

    func shutdown() {
        isLent = false
        controller?.shutdown()
    }

    private func giveBack() {
        guard isLent else { return }
        isLent = false
        controller?.apply(chosen)
    }

    private func giveBackOnceItIsOver() {
        guard isLent, isOver else { return }
        Task {
            // What closed the window may be the next request, on its way to the app.
            guard let controller, await !controller.isBusy, isLent, isOver, !controller.requestRunning else { return }
            let failed = status.unavailability != nil
            giveBack()
            if failed { await tellHow() }
        }
    }

    /// The microphone may fail once the window is there, which nothing else tells.
    private func watchForTrouble() {
        guard !isWatching else { return }
        isWatching = true
        withObservationTracking { _ = status.unavailability } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isWatching = false
                guard self.isLent else { return }
                self.giveBackOnceItIsOver()
                self.watchForTrouble()
            }
        }
    }

    /// One that cannot hear is no window: it is not tried again, as it would be for the name.
    private var isOver: Bool { !windowIsOpen || status.unavailability != nil }
}

private extension WakeSettings {
    /// With the name off, what the window after a spoken request needs: the same listening, which knows the name too meanwhile.
    var onlyForTheWindow: WakeSettings? {
        guard followUpEnabled, !isActive else { return nil }
        var lent = self
        lent.isEnabled = true
        if lent.phrases.isEmpty { lent.setPhrases(Self.suggestedPhrases()) }
        return lent.isActive ? lent : nil
    }
}
