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
    private(set) var testStarted: ContinuousClock.Instant?
    var testChanged: (_ isTesting: Bool) -> Void = { _ in }
    /// The presses of the shortcut the test was told of already: words said after one take its line away.
    private var pressesTold = 0
    /// The pill shown as soon as the name is heard.
    var earlyCall = WindowsEarlyCall()
    /// Words heard in the open window that only the model can tell whom they are for.
    private(set) lazy var inDoubt = WordsInDoubt(ended: { [weak self] in self?.onSettled() })
    /// Tells the pill once per reason after a request when calling by voice cannot run.
    var notListening = NotListeningNotice()
    var tellNotListening: @MainActor () -> Void = {}
    var keyWatchingChanged: (Bool) -> Void = { _ in }
    private var isWatchingKeys = false

    private(set) var controller: WakeController?
    /// What the person chose.
    private(set) var chosen = WakeSettings(isEnabled: false)
    /// On for one window, with the name off.
    private(set) var isLent = false
    /// Paused after "pare de ouvir" while the name stays on, so closing the call does not reopen its interrupted window.
    private var windowPaused = false
    private var keepsWindow = false
    private(set) var windowIsOpen = false
    var windowEnds: ContinuousClock.Instant?
    private var isSpoken = false
    /// To tell one that began while the listening for the window after the one before was on its way.
    private var requestsStarted = 0
    private var isWatching = false

    /// `windowChanged`: what is shown of it.
    func connect(_ controller: WakeController, windowChanged: @escaping @MainActor (_ until: ContinuousClock.Instant?) -> Void) {
        self.controller = controller
        controller.windowChanged = { [weak self] until in
            self?.windowIsOpen = until != nil
            windowChanged(until)
            if until == nil { self?.giveBackOnceItIsOver() }
        }
        controller.rested = { [weak self] in
            self?.giveBackOnceItIsOver()
            self?.onSettled()
        }
    }

    private func onSettled() {
        guard !inDoubt.areJudged, controller?.requestRunning != true else { return }
        tellNotListening()
    }

    func apply(_ settings: WakeSettings) {
        // "Keep listening after a request" was turned off: the window that is open closes now, with what was being said in it.
        if !settings.followUpEnabled { controller?.endWindow() }
        (chosen, isLent, windowPaused) = (settings, false, false)
        if !settings.isActive { setTesting(false) }
        updateKeyWatching(settings.isActive)
        status.settingsChanged(settings)
    }

    /// It is the listening for the name that is tested. With the name off there is none, not even while the window after a request has it:
    /// what is said there is a request, and a test would take it for its own.
    func setTesting(_ testing: Bool) {
        guard !testing || chosen.isActive else { return }
        if testing { voiceTest = WakeVoiceTest() }
        (testStarted, pressesTold) = (testing ? .now : nil, 0)
        status.isTesting = testing
        testChanged(testing)
    }

    /// What the test hears now, and whether the shortcut was pressed since the last time.
    func tellTheTest(_ settings: WakeSettings, isCommonWord: (String) -> Bool) {
        voiceTest.hear(status.hearing, minimum: status.minimumLevel, settings: settings, isCommonWord: isCommonWord)
        guard status.shortcutPresses != pressesTold else { return }
        pressesTold = status.shortcutPresses
        if pressesTold > 0 { voiceTest.shortcutPressed() }
    }

    func requestStarted(opensMicrophone: Bool) {
        earlyCall.taken()
        inDoubt.leave()
        guard let controller else { return }
        if windowPaused {
            windowPaused = false
            controller.apply(chosen)
        }
        requestsStarted += 1
        keepsWindow = false
        isSpoken = opensMicrophone
        controller.requestStarted(opensMicrophone: opensMicrophone)
    }

    /// `goesOn`: there was a request, and the person may want to say another one. `wasStopped`: they stopped it, and the listening comes
    /// back for the next one only if it was on before, as on the Mac.
    func requestEnded(goesOn: Bool, wasStopped: Bool = false) async {
        let goesOn = goesOn && (!wasStopped || chosen.isActive)
        guard let controller else { return }
        if goesOn { notListening.aRequestEnded() }
        let hears = hearsHere()
        if !goesOn {
            // With the name off, and no window to come, it does not listen even for a moment.
            if !keepsWindow || wasStopped { giveBack() }
        } else if isSpoken, hears, let lent = chosen.onlyForTheWindow {
            isLent = true
            updateKeyWatching(true)
            controller.apply(lent)
            watchForTrouble()
            // Told of the end before anybody listens, the controller opens no window.
            let request = requestsStarted
            await controller.settled()
            guard request == requestsStarted else { return }
        }
        controller.requestEnded(madeRequest: goesOn)
        if goesOn, isSpoken, chosen.followUpEnabled, !hears { await tellHow() }
    }

    /// "Para" with nothing running: the window it was said in goes on for the time it had left, as on the Mac.
    func nothingToStop() { keepsWindow = true }

    /// The person closed what listens after a request.
    func endWindow() { controller?.endWindow() }

    /// "Pare de ouvir" / "stop listening" ends the open window without reopening it. With the name off, the microphone closes.
    func endWindowAfterRequest() async {
        guard let controller else { return }
        if chosen.isActive {
            windowPaused = true
            var withoutWindow = chosen
            withoutWindow.followUpEnabled = false
            controller.apply(withoutWindow)
        }
        await requestEnded(goesOn: false)
        await controller.settled()
    }

    /// Words said in a window that was turned off while they were on their way are nobody's. The rest of a call by name needs no window.
    func isLate(_ call: WakeActivation) -> Bool { call.source == .followUp && call.goesOnWith == nil && !chosen.followUpEnabled }

    func shutdown() {
        (isLent, windowPaused) = (false, false)
        updateKeyWatching(false)
        inDoubt.leave()
        setTesting(false)
        controller?.shutdown()
    }

    private func giveBack() {
        guard isLent else { return }
        isLent = false
        updateKeyWatching(chosen.isActive)
        controller?.apply(chosen)
    }

    private func updateKeyWatching(_ needed: Bool) {
        guard isWatchingKeys != needed else { return }
        isWatchingKeys = needed
        keyWatchingChanged(needed)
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
