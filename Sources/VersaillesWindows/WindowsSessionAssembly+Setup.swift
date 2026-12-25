import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What Settings and the setup ask of the session, and what it tells them.
extension WindowsSessionAssembly {
    /// The request of the setup's test, the whole way: the router, the gate and Calculator open.
    func openCalculator() async -> CalculatorDemoResult {
        await ensureSession()
        // A request under way is the person's: this one does not stop it.
        guard let session = currentSession(), [.idle, .interrupted, .error].contains(await session.state) else { return .actionDidNotRun }
        return await CalculatorDemoResult.running(OnboardingStrings.demoCommand(locale: .system()), using: session, journal: journal)
    }

    /// Before the microphone: with nothing to understand it, or nothing to open, it would only end in "listening was interrupted".
    func whyItCannotHear() async -> VoiceTrouble? {
        let hasVoice = hearsSpeech
        // What only matters without a voice is not read at every press of the shortcut.
        let online = hasVoice ? nil : (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)
        var hasItsKey = false
        if let ref = online?.secretRef { hasItsKey = (try? await secrets.secret(for: ref)) != nil }
        // A recording in its place is always there, and needs no permission.
        var microphone = PermissionStatus.granted
        if let device = self.microphone as? WindowsAudioInput {
            microphone = await WindowsPermissionsProvider(hasMicrophone: { device.isThere }).status(.microphone)
        }
        return VoiceTrouble.known(hasVoice: hasVoice, online: online, hasItsKey: hasItsKey, microphone: microphone)
    }

    /// On the pill for as long as it takes to read, and kept for Settings.
    func say(_ trouble: VoiceTrouble) {
        let number = lastVoiceTrouble.keep(trouble)
        guard let uiHost else { return }
        uiHost.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error), detail: trouble.why)
        Task {
            try? await Task.sleep(for: .seconds(6))
            // What came since on the pill is not this.
            guard lastVoiceTrouble.isStill(number), await currentSession()?.state == .idle else { return }
            uiHost.overlayHide()
        }
    }
}
