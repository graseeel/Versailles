import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Outcome of one spoken attempt during step 6 of the setup.
enum SpokenTestCaptureResult: Equatable, Sendable {
    /// The person spoke and the local grammar matched Calculator (which was opened, or failed with `CalculatorDemoResult`).
    case calculator(CalculatorDemoResult)
    /// The person said something else (kept in memory only while the page is open, never logged or sent to a provider).
    case heardOther(String)
    /// Silence or an unreadable microphone.
    case heardNothing(microphone: String?)
    /// A setup or voice problem in plain words.
    case problem(String)
    /// Esc or another key cancelled the press.
    case cancelled
}

/// Phase of the spoken Calculator test on step 6, mirroring `SpokenTest.Phase` on the Mac.
enum WindowsSpokenTestPhase: Equatable, Sendable {
    case idle
    case preparing
    case waiting
    case listening(words: String)
    case understanding(words: String)
    case tapped
    case heardNothing(microphone: String?)
    case heardOther(String)
    case problem(String)
    case opened
}

/// What the seven-step setup remembers while the window is open.
struct WelcomePageState {
    var flow: OnboardingFlow?
    var state = OnboardingState()
    var descriptor: OnboardingStepDescriptor?
    var recommendation: SpeechRecommendation?
    /// True on step 6 (Calculator test + privacy switches); false on step 5 (shortcut recorder). Both share `.shortcutAndDemo`.
    var showingDemo = false
    /// Opened from General / tray after setup was already done: never overwrites `onboarding.json` until the person finishes.
    var revisiting = false
    /// Notice shown above the footer buttons.
    var notice: String?
    var noticeTone = SettingsLine.Tone.plain
    var demoTask: Task<Void, Never>?
    var demoRunning = false
    var autoCloseTask: Task<Void, Never>?
    var spokenPrepareTask: Task<Void, Never>?
    var spokenListenTask: Task<Void, Never>?
    var spokenPhase = WindowsSpokenTestPhase.idle
    /// When the shortcut went down during the spoken test.
    var spokenPressedAt: ContinuousClock.Instant?
}

/// Bridges `WindowsVoiceModels` to `OnboardingFlow`'s `ParakeetModelAvailabilityProvider`.
private struct WindowsParakeetAvailability: ParakeetModelAvailabilityProvider, Sendable {
    let state: @Sendable () async -> ParakeetModelState
    func parakeetModelState() async -> ParakeetModelState { await state() }
}

/// Bridges `WindowsSettings.Outside` to `OnboardingFlow`'s `PermissionsProvider`.
private struct WelcomePermissionsBridge: PermissionsProvider, Sendable {
    let microphone: @Sendable () async -> PermissionStatus
    let openMicrophone: @Sendable () async -> Void

    func status(_ permission: Permission) async -> PermissionStatus {
        permission == .microphone ? await microphone() : .granted
    }

    func request(_ permission: Permission) async -> PermissionStatus {
        await status(permission)
    }

    func openSystemSettings(for permission: Permission) async {
        if permission == .microphone { await openMicrophone() }
    }
}

/// Bridges `WindowsSettings.Outside` to `OnboardingFlow`'s `HardwareProfileProvider`.
private struct WelcomeHardwareBridge: HardwareProfileProvider, Sendable {
    let computer: @Sendable () async -> HardwareInfo?

    func current() async -> HardwareInfo {
        if let info = await computer() { return info }
        return HardwareInfo(
            chip: "PC", architecture: "x86_64",
            physicalMemoryBytes: 8 * 1_073_741_824,
            hasNeuralEngine: false, osName: "Windows",
            osVersion: OSVersion(major: 10, minor: 0, patch: 22_621)
        )
    }
}

/// The seven-step welcome guide on Windows (A81, A82, A83), backed by the shared `OnboardingFlow`, `OnboardingStrings` and `OnboardingStateStore`.
extension WindowsSettings {
    var welcomeLocale: OnboardingLocale { OnboardingLocale.system(preferredLanguages: languages) }

    /// True when `onboarding.json` exists and has not reached `.completed`.
    func hasIncompleteOnboarding() -> Bool {
        guard let saved = try? onboardingStore.loadIfPresent() else { return false }
        return saved.currentStep != .completed
    }

    /// 1-based visual step number (1..7). Steps 5 and 6 both map to `.shortcutAndDemo`.
    var welcomeStepNumber: Int {
        switch welcomeState.state.currentStep {
        case .welcome: 1
        case .permissions: 2
        case .voice: 3
        case .providers: 4
        case .shortcutAndDemo: welcomeState.showingDemo ? 6 : 5
        case .completed: 7
        }
    }

    /// True when the local Parakeet model is allowed on this PC's memory (≥ 5.5 GiB on Windows).
    var isLocalVoiceAllowedOnThisPC: Bool {
        welcomeState.recommendation?.options.first(where: { $0.option == .parakeetLocal })?.isAvailableNow ?? true
    }

    /// True when a local voice model is active and not damaged, and this PC has enough memory for it.
    var hasUsableLocalVoice: Bool {
        guard isLocalVoiceAllowedOnThisPC, let active = voice.inUse else { return false }
        return !hearing.damaged.contains(active.id)
    }

    /// True when cloud speech-to-text is enabled and configured.
    var hasUsableOnlineVoice: Bool {
        hearing.online?.enabled == true && canHearOnline
    }

    /// True when step 3 ("Save Voice") can save a voice right now.
    var canSaveWelcomeVoice: Bool {
        hasUsableLocalVoice || hasUsableOnlineVoice
    }

    /// True when step 6 can run the spoken Calculator test (a voice was chosen, microphone is allowed, shortcut is registered).
    var canTestBySpeaking: Bool {
        guard welcomeState.state.selectedSpeechEngine != nil,
              !welcomeState.state.skippedSteps.contains(.voice),
              permissions.microphone == .granted,
              shortcut.inForce != nil else { return false }
        return true
    }

    /// Prepares or resumes the seven-step setup.
    /// `explicit`: opened by the person from General / tray, or by launch when setup is needed.
    func beginWelcome(explicit: Bool) async {
        cancelWelcomeTasks()
        await stopVoiceTests()
        let saved = try? onboardingStore.loadIfPresent()
        let alreadyUsing = saved?.currentStep == .completed
            || (saved == nil && (try? store.loadIfPresent())?.providers.contains(where: { $0.enabled && $0.functionGroup != .voice }) == true)
        // Decision 7: revisiting from General/tray must never erase or regress a finished setup until completion.
        let revisiting = explicit && alreadyUsing
        welcomeState.revisiting = revisiting
        welcomeState.showingDemo = false
        welcomeState.notice = nil
        welcomeState.noticeTone = .plain
        welcomeState.spokenPhase = .idle

        let flow = makeOnboardingFlow(persistToDisk: !revisiting)
        welcomeState.flow = flow

        if !revisiting {
            let restored = (try? await flow.restoreIfPresent()) ?? false
            await flow.setLocale(welcomeLocale)
            if !restored {
                try? await flow.persist()
            }
        } else {
            await flow.setLocale(welcomeLocale)
        }

        await refreshWelcomeState()
        if welcomeState.state.currentStep == .shortcutAndDemo, shortcut.inForce == nil {
            startShortcut()
        }
        syncSpokenTestActive()
    }

    private func makeOnboardingFlow(persistToDisk: Bool) -> OnboardingFlow {
        let modelDirectory = voice.inUse.flatMap { voice.folder(of: $0) } ?? SpeechRecommendation.defaultParakeetModelDirectory()
        return OnboardingFlow(
            permissions: WelcomePermissionsBridge(
                microphone: outside.microphone,
                openMicrophone: outside.openMicrophoneSettings
            ),
            hardware: WelcomeHardwareBridge(computer: outside.computer),
            secretStore: secrets,
            configurationStore: store,
            transport: URLSessionTransport(),
            platformFactories: .decisions,
            stateStore: persistToDisk ? onboardingStore : nil,
            parakeetModelProvider: WindowsParakeetAvailability { [weak self] in
                guard let self else { return .notDownloaded }
                return await self.parakeetAvailabilityState()
            },
            parakeetModelDirectory: modelDirectory
        )
    }

    private func parakeetAvailabilityState() -> ParakeetModelState {
        if case .downloading = hearing.phase { return .downloading }
        if let active = voice.inUse, !hearing.damaged.contains(active.id) { return .ready }
        return .notDownloaded
    }

    func refreshWelcomeState() async {
        guard let flow = welcomeState.flow else { return }
        await flow.setLocale(welcomeLocale)
        _ = await flow.refreshPermissions()
        welcomeState.recommendation = await flow.evaluateSpeechRecommendation()
        let flowStep = await flow.currentState().currentStep
        if welcomeState.state.currentStep.order >= OnboardingStep.providers.order
            || flowStep.order >= OnboardingStep.providers.order {
            _ = await flow.refreshDecisionKeyStatus()
        }
        welcomeState.state = await flow.currentState()
        welcomeState.descriptor = await flow.currentDescriptor()
        syncSpokenTestActive()
    }

    /// Called after a provider is saved in step 4 so "Continue" unlocks immediately if a decision key is present.
    func refreshWelcomeAfterProviderSave() async {
        guard welcome, let flow = welcomeState.flow else { return }
        _ = await flow.refreshDecisionKeyStatus()
        welcomeState.state = await flow.currentState()
        welcomeState.descriptor = await flow.currentDescriptor()
        await persistWelcomeIfAllowed()
    }

    /// Called after a voice model or online speech changes in step 3.
    func refreshWelcomeAfterVoiceChange() async {
        guard welcome, let flow = welcomeState.flow else { return }
        welcomeState.recommendation = await flow.evaluateSpeechRecommendation()
        welcomeState.state = await flow.currentState()
        welcomeState.descriptor = await flow.currentDescriptor()
    }

    func closeWelcome() async {
        cancelWelcomeTasks()
        await stopMicrophoneTest()
        await outside.cancelSpokenTestListening()
        if !welcomeState.revisiting {
            await persistWelcomeIfAllowed()
        }
        welcomeState.spokenPhase = .idle
        setSpokenTestActive(false)
    }

    private func cancelWelcomeTasks() {
        welcomeState.demoTask?.cancel()
        welcomeState.demoTask = nil
        welcomeState.demoRunning = false
        welcomeState.autoCloseTask?.cancel()
        welcomeState.autoCloseTask = nil
        welcomeState.spokenPrepareTask?.cancel()
        welcomeState.spokenPrepareTask = nil
        welcomeState.spokenListenTask?.cancel()
        welcomeState.spokenListenTask = nil
        welcomeState.spokenPressedAt = nil
    }

    // MARK: - Actions

    func takeWelcome(_ id: String, _ value: String) async -> Taken {
        guard welcome else { return .elsewhere }
        switch id {
        case "welcome.next":
            await handleWelcomeNext()
            return .shown
        case "welcome.back":
            await handleWelcomeBack()
            return .shown
        case "welcome.skip":
            await handleWelcomeSkip()
            return .shown
        case "welcome.demo":
            await runWelcomeDemoWithoutSpeaking()
            return .shown
        case "welcome.history":
            PrivacySettings(useBrowserHistory: value == "1").save(to: defaults)
            return .shown
        case "welcome.failureLog":
            let on = value == "1"
            defaults.set(on, forKey: FailureLogStore.defaultsKey)
            privacy.logEnabled = on
            await outside.setFailureLog(on)
            if !on { await outside.removeTraceLogs() }
            return .shown
        case "welcome.close":
            await stopMicrophoneTest()
            await endSpokenTest()
            cancelWelcomeTasks()
            outside.close()
            return .quiet
        default:
            return .elsewhere
        }
    }

    private func persistWelcomeIfAllowed() async {
        guard let flow = welcomeState.flow else { return }
        var stateToSave = await flow.currentState()
        if stateToSave.currentStep == .completed { outside.setupFinished() }
        if let diskRecords = (try? onboardingStore.loadIfPresent())?.providerConnectionRecords, !diskRecords.isEmpty {
            stateToSave.providerConnectionRecords = diskRecords
        }
        if !welcomeState.revisiting {
            try? onboardingStore.save(stateToSave)
        } else if stateToSave.currentStep == .completed {
            // Revisiting: only write onboarding.json once the person reaches completion.
            try? onboardingStore.save(stateToSave)
        }
    }

    private func handleWelcomeNext() async {
        guard let flow = welcomeState.flow else { return }
        welcomeState.notice = nil
        let step = welcomeState.state.currentStep

        switch step {
        case .welcome:
            await flow.acknowledgeWelcome()
            _ = try? await flow.advance()
        case .permissions:
            _ = await flow.refreshPermissions()
            guard await flow.isStepSatisfied(.permissions) else {
                welcomeState.noticeTone = .bad
                welcomeState.notice = text("Libere as permissões obrigatórias antes de continuar.", "Allow the required permissions before continuing.")
                return
            }
            _ = try? await flow.advance()
        case .voice:
            // Decision 1: on low-memory PCs (< 5.5 GiB), Save Voice uses online voice if enabled; otherwise unavailable.
            let chosen: SpeechEngineOption? = hasUsableLocalVoice ? .parakeetLocal : hasUsableOnlineVoice ? .cloudBYOK : nil
            guard let chosen else {
                welcomeState.noticeTone = .bad
                welcomeState.notice = lowMemoryReason ?? text("Escolha uma voz ou clique em Pular por enquanto.", "Choose a voice or click Skip for Now.")
                return
            }
            do {
                try await flow.selectSpeechEngine(chosen)
                await stopMicrophoneTest()
                _ = try await flow.advance()
            } catch {
                welcomeState.noticeTone = .bad
                welcomeState.notice = text("Não foi possível salvar a voz. Escolha outra ou clique em Pular por enquanto.",
                                           "Could not save the voice. Choose another or click Skip for Now.")
                return
            }
        case .providers:
            _ = await flow.refreshDecisionKeyStatus()
            guard await flow.isStepSatisfied(.providers) else {
                welcomeState.noticeTone = .bad
                welcomeState.notice = text("Salve uma chave de decisão ou escolha Usar só modo local.",
                                           "Save a decision key or choose Use Local-Only Mode.")
                return
            }
            await closeProviders()
            _ = try? await flow.advance()
            if shortcut.inForce == nil { startShortcut() }
        case .shortcutAndDemo where !welcomeState.showingDemo:
            guard shortcut.inForce != nil else {
                welcomeState.noticeTone = .bad
                welcomeState.notice = DemoFailurePresentation.missingShortcut
                return
            }
            welcomeState.showingDemo = true
            await beginSpokenTestIfAvailable()
            return
        case .shortcutAndDemo:
            guard welcomeState.state.demoCompleted else { return }
            await endSpokenTest()
            _ = try? await flow.advance()
            await finishWelcomeStep(autoClose: true)
            return
        case .completed:
            outside.close()
            return
        }

        await persistWelcomeIfAllowed()
        await refreshWelcomeState()
    }

    private func handleWelcomeBack() async {
        guard let flow = welcomeState.flow else { return }
        welcomeState.notice = nil
        let step = welcomeState.state.currentStep

        // Going back from step 6 goes to step 5 without touching OnboardingFlow (same as Mac).
        if step == .shortcutAndDemo, welcomeState.showingDemo {
            await endSpokenTest()
            welcomeState.demoTask?.cancel()
            welcomeState.demoTask = nil
            welcomeState.demoRunning = false
            welcomeState.showingDemo = false
            syncSpokenTestActive()
            return
        }

        guard step.order > 0 else { return }
        if step == .voice { await stopMicrophoneTest() }
        if step == .providers { await closeProviders() }
        let previous = OnboardingStep.allOrdered[step.order - 1]
        try? await flow.goTo(step: previous)
        await persistWelcomeIfAllowed()
        await refreshWelcomeState()
    }

    private func handleWelcomeSkip() async {
        guard let flow = welcomeState.flow else { return }
        welcomeState.notice = nil
        let step = welcomeState.state.currentStep

        switch step {
        case .voice:
            await stopMicrophoneTest()
            _ = try? await flow.skipCurrentStep()
        case .providers:
            await closeProviders()
            _ = try? await flow.skipCurrentStep()
            _ = outside.sessionPartsChanged()
        case .shortcutAndDemo where welcomeState.showingDemo:
            await endSpokenTest()
            _ = try? await flow.skipDemo()
            welcomeState.noticeTone = .plain
            welcomeState.notice = text(
                "Teste pulado. Você pode refazê-lo em Configurações, na aba Atalho.",
                "Test skipped. You can run it again in Settings, on the Shortcut tab."
            )
            await finishWelcomeStep(autoClose: false)
            return
        default:
            return
        }

        await persistWelcomeIfAllowed()
        await refreshWelcomeState()
    }

    private func finishWelcomeStep(autoClose: Bool) async {
        await persistWelcomeIfAllowed()
        await refreshWelcomeState()
        _ = outside.sessionPartsChanged()
        // Longer than the Mac's 2.15 s so the person can read the tray-icon hint, and waits while the pointer or keyboard focus holds the window.
        guard autoClose, welcomeState.notice == nil, !outside.isScreenReaderActive() else { return }
        let delay = outside.autoCloseDelay
        let poll = min(delay, .milliseconds(500))
        welcomeState.autoCloseTask?.cancel()
        welcomeState.autoCloseTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            while !Task.isCancelled, let self, await self.isHoldingCompletedWelcomeOpen() {
                do { try await Task.sleep(for: poll) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            await self.autoCloseCompletedWelcome()
        }
    }

    private func isHoldingCompletedWelcomeOpen() -> Bool {
        welcome && welcomeState.state.currentStep == .completed && welcomeState.notice == nil && outside.isSettingsHeldByPerson()
    }

    private func autoCloseCompletedWelcome() {
        guard welcome, welcomeState.state.currentStep == .completed, welcomeState.notice == nil else { return }
        outside.close()
    }

    // MARK: - Step 6: Calculator test (without speaking and spoken)

    private func runWelcomeDemoWithoutSpeaking() async {
        guard !welcomeState.demoRunning else { return }
        guard shortcut.inForce != nil else {
            welcomeState.noticeTone = .bad
            welcomeState.notice = DemoFailurePresentation.missingShortcut
            return
        }
        await outside.cancelSpokenTestListening()
        welcomeState.spokenPressedAt = nil
        if case .listening = welcomeState.spokenPhase { welcomeState.spokenPhase = .waiting }
        welcomeState.notice = nil
        welcomeState.demoRunning = true
        welcomeState.demoTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.outside.openCalculator()
            guard !Task.isCancelled else { return }
            await self.completeDemoResult(result, spoken: false)
        }
    }

    private func completeDemoResult(_ result: CalculatorDemoResult, spoken: Bool) async {
        defer {
            welcomeState.demoRunning = false
            welcomeState.demoTask = nil
        }
        if let message = DemoFailurePresentation.message(for: result, inSetup: true, preferredLanguages: languages, on: .windows) {
            welcomeState.demoRunning = false
            if spoken {
                welcomeState.spokenPhase = .problem(message)
            } else {
                welcomeState.noticeTone = .bad
                welcomeState.notice = message
            }
            showChanges()
            return
        }
        if let flow = welcomeState.flow {
            try? await flow.markDemoCompleted()
            await persistWelcomeIfAllowed()
            await refreshWelcomeState()
        }
        welcomeState.demoRunning = false
        if spoken {
            welcomeState.spokenPhase = .opened
            setSpokenTestActive(false)
        } else {
            welcomeState.noticeTone = .ok
            welcomeState.notice = text("A Calculadora foi aberta pelo Versailles.", "Versailles opened Calculator.")
            await endSpokenTest()
        }
        showChanges()
    }

    private func beginSpokenTestIfAvailable() async {
        guard canTestBySpeaking, !welcomeState.state.demoCompleted else {
            await endSpokenTest()
            return
        }
        welcomeState.spokenPrepareTask?.cancel()
        welcomeState.spokenPhase = .preparing
        setSpokenTestActive(false)
        welcomeState.spokenPrepareTask = Task { [weak self] in
            guard let self else { return }
            let problem = await self.outside.prepareSpokenTest()
            guard !Task.isCancelled else { return }
            await self.spokenTestPrepared(problem: problem)
        }
    }

    private func spokenTestPrepared(problem: String?) {
        guard welcome, welcomeState.state.currentStep == .shortcutAndDemo, welcomeState.showingDemo,
              !welcomeState.state.demoCompleted else { return }
        if let problem {
            welcomeState.spokenPhase = .problem(problem)
            setSpokenTestActive(false)
        } else {
            welcomeState.spokenPhase = .waiting
            setSpokenTestActive(true)
        }
        showChanges()
    }

    private func endSpokenTest() async {
        welcomeState.spokenPrepareTask?.cancel()
        welcomeState.spokenPrepareTask = nil
        welcomeState.spokenListenTask?.cancel()
        welcomeState.spokenListenTask = nil
        welcomeState.spokenPressedAt = nil
        welcomeState.spokenPhase = .idle
        setSpokenTestActive(false)
        await outside.cancelSpokenTestListening()
    }

    private func syncSpokenTestActive() {
        let onDemo = welcome && welcomeState.state.currentStep == .shortcutAndDemo && welcomeState.showingDemo
        let readyForVoice = onDemo && canTestBySpeaking && !welcomeState.state.demoCompleted
            && welcomeState.spokenPhase != .idle && welcomeState.spokenPhase != .preparing && welcomeState.spokenPhase != .opened
        setSpokenTestActive(readyForVoice)
    }

    /// Delivered by the global shortcut hook while step 6's spoken test owns the shortcut.
    func handleSpokenShortcut(_ phase: ShortcutPhase, held: Duration?) async {
        guard welcome, welcomeState.state.currentStep == .shortcutAndDemo, welcomeState.showingDemo,
              canTestBySpeaking, !welcomeState.state.demoCompleted else { return }
        switch phase {
        case .pressed:
            guard welcomeState.spokenPhase != .preparing, welcomeState.spokenPhase != .opened else { return }
            welcomeState.spokenListenTask?.cancel()
            welcomeState.spokenPressedAt = .now
            welcomeState.spokenPhase = .listening(words: "")
            showChanges()
            let problem = await outside.beginSpokenTestListening(
                { [turns] words in turns.yield { await $0.heardSpokenWords(words) } },
                { [turns] in turns.yield { await $0.spokenTestPreempted() } }
            )
            guard welcome, welcomeState.state.currentStep == .shortcutAndDemo, welcomeState.showingDemo,
                  !welcomeState.state.demoCompleted else {
                await outside.cancelSpokenTestListening()
                return
            }
            if let problem {
                welcomeState.spokenPhase = .problem(problem)
                showChanges()
            }
        case .released:
            guard case let .listening(words) = welcomeState.spokenPhase else { return }
            let elapsed = held ?? welcomeState.spokenPressedAt.map { ContinuousClock.now - $0 } ?? .seconds(1)
            welcomeState.spokenPressedAt = nil
            if elapsed <= ShortcutHold.tapLimit {
                welcomeState.spokenPhase = .tapped
                showChanges()
                await outside.cancelSpokenTestListening()
                return
            }
            welcomeState.spokenPhase = .understanding(words: words)
            showChanges()
            let outcome = await outside.finishSpokenTestListening()
            await applySpokenOutcome(outcome)
        case .cancelled:
            welcomeState.spokenPressedAt = nil
            await outside.cancelSpokenTestListening()
            if case .listening = welcomeState.spokenPhase {
                welcomeState.spokenPhase = .waiting
                showChanges()
            } else if case .understanding = welcomeState.spokenPhase {
                welcomeState.spokenPhase = .waiting
                showChanges()
            }
        }
    }

    private func heardSpokenWords(_ words: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, case .listening = welcomeState.spokenPhase else { return }
        welcomeState.spokenPhase = .listening(words: trimmed)
        showChanges()
    }

    private func spokenTestPreempted() {
        welcomeState.spokenPressedAt = nil
        if case .listening = welcomeState.spokenPhase {
            welcomeState.spokenPhase = .waiting
            showChanges()
        } else if case .understanding = welcomeState.spokenPhase {
            welcomeState.spokenPhase = .waiting
            showChanges()
        }
    }

    private func applySpokenOutcome(_ outcome: SpokenTestCaptureResult) async {
        guard welcome, welcomeState.state.currentStep == .shortcutAndDemo, welcomeState.showingDemo else { return }
        switch outcome {
        case let .calculator(result):
            await completeDemoResult(result, spoken: true)
        case let .heardOther(words):
            welcomeState.spokenPhase = .heardOther(words)
            showChanges()
        case let .heardNothing(microphone):
            welcomeState.spokenPhase = .heardNothing(microphone: microphone)
            showChanges()
        case let .problem(message):
            welcomeState.spokenPhase = .problem(message)
            showChanges()
        case .cancelled:
            welcomeState.spokenPhase = .waiting
            showChanges()
        }
    }

    // MARK: - Description lines for each of the 7 steps

    var lowMemoryReason: String? {
        guard !isLocalVoiceAllowedOnThisPC else { return nil }
        return welcomeState.recommendation?.reason
    }

    var welcomeLines: [SettingsLine] {
        let step = welcomeState.state.currentStep
        let locale = welcomeLocale
        let stepNum = welcomeStepNumber
        let progressLabel = step == .completed
            ? text("Tudo pronto", "All set")
            : text("Etapa \(stepNum) de 7", "Step \(stepNum) of 7")

        let storyWidth: Int = switch step {
        case .permissions: 238
        case .providers: 254
        case .voice: 268
        default: 316
        }

        let story = welcomeStory(for: step, locale: locale)
        var lines: [SettingsLine] = [
            .window(title: text("Bem-vindo ao Versailles", "Welcome to Versailles"), at: next),
            .setup(step: stepNum, of: 7, label: progressLabel, storyWidth: storyWidth,
                   title: story.title, body: story.body, detail: story.detail),
        ]
        lines += welcomeStepContent(for: step, locale: locale)
        lines += welcomeFooter(for: step, locale: locale)
        return lines
    }

    private func welcomeStory(for step: OnboardingStep, locale: OnboardingLocale) -> (title: String, body: String, detail: String) {
        let descriptor = welcomeState.descriptor
        switch step {
        case .welcome:
            return (
                text("Bem-vindo ao Versailles.", "Welcome to Versailles."),
                text("Fale ou digite um pedido. O Versailles vê sua tela e age por você.",
                     "Say or type a request. Versailles sees your screen and acts for you."),
                text("O que você pede com clareza, ele faz. Antes de apagar algo para sempre, ele pergunta. Senha, cartão e CPF ele nunca preenche.",
                     "It does what you clearly ask. It asks before deleting anything permanently, and never fills in passwords, cards or tax IDs.")
            )
        case .permissions:
            return (
                descriptor?.title ?? OnboardingStrings.stepTitle(.permissions, locale: locale),
                OnboardingStrings.stepBody(.permissions, locale: locale, on: .windows),
                ""
            )
        case .voice:
            return (
                text("Sua voz.", "Your voice."),
                OnboardingStrings.stepBody(.voice, locale: locale, on: .windows),
                welcomeState.recommendation?.hardwareSummary ?? ""
            )
        case .providers:
            return (
                descriptor?.title ?? OnboardingStrings.stepTitle(.providers, locale: locale),
                OnboardingStrings.stepBody(.providers, locale: locale, on: .windows),
                text("Provedores de decisão e geração podem receber seu comando, textos e imagens da tela.",
                     "Decision and text providers may receive your command, text, and screen images.")
            )
        case .shortcutAndDemo where !welcomeState.showingDemo:
            return (
                text("Atalho", "Shortcut"),
                text("Segure o atalho e fale: soltar envia o pedido. Um toque rápido abre o campo para digitar, e Esc cancela. Para trocá-lo, clique no gravador e pressione a nova combinação.",
                     "Hold the shortcut and speak: releasing sends the request. A quick tap opens the field to type, and Esc cancels. To change it, click the recorder and press the new combination."),
                ""
            )
        case .shortcutAndDemo:
            let demoCommand = OnboardingStrings.demoCommand(locale: locale)
            if welcomeState.spokenPhase == .opened {
                return (
                    text("Teste final", "Final test"),
                    text("Foi você quem pediu.", "That was you asking."),
                    text("A Calculadora abriu com a sua voz. É assim com qualquer pedido: segure, fale e solte.",
                         "Calculator opened with your voice. Every request works like this: hold, speak and let go.")
                )
            }
            if welcomeState.state.demoCompleted {
                return (
                    text("Teste final", "Final test"),
                    text("Tudo funcionando.", "Everything is working."),
                    text("A Calculadora foi aberta pelo Versailles. Você já pode concluir a configuração.",
                         "Versailles opened Calculator. You are ready to finish setup.")
                )
            }
            if canTestBySpeaking {
                let shortcutName = shortcut.inForce?.names(languages).joined(separator: " + ") ?? "Ctrl + Alt + " + text("Espaço", "Space")
                return (
                    text("Teste final", "Final test"),
                    text("Segure \(shortcutName) e diga: “\(demoCommand)”", "Hold \(shortcutName) and say: “\(demoCommand)”"),
                    text("Solte quando terminar de falar.", "Release it when you finish speaking.")
                )
            }
            return (
                text("Teste final", "Final test"),
                text("Abra a Calculadora pelo Versailles. O teste é local e dispensa microfone e rede.",
                     "Open Calculator with Versailles. The test runs on this PC and needs no microphone or network."),
                ""
            )
        case .completed:
            return (
                text("Tudo pronto.", "All set."),
                OnboardingStrings.stepBody(.completed, locale: locale, on: .windows),
                text("O ícone do Versailles fica perto do relógio, atrás da setinha\u{00A0}^; você pode arrastá-lo para fora para deixá-lo à vista.",
                     "The Versailles icon sits near the clock behind the ^\u{00A0}arrow; you can drag it out to keep it visible.")
            )
        }
    }

    private func welcomeStepContent(for step: OnboardingStep, locale: OnboardingLocale) -> [SettingsLine] {
        switch step {
        case .welcome:
            let friday = text("SEX", "FRI")
            let prompt = text("Mude para sexta, às 10h", "Move it to Friday at 10")
            let label = text("O cursor muda a data de quinta para sexta, às dez horas.",
                             "The pointer moves the date from Thursday to Friday at ten o'clock.")
            return [.scene(.calendar, label: label, extra: "\(friday)\n\(prompt)")]

        case .permissions:
            return permissionsContentLines

        case .voice:
            var lines: [SettingsLine] = [.group(text("Microfone", "Microphone"))] + microphoneTestLines
            if isLocalVoiceAllowedOnThisPC {
                if let reason = welcomeState.recommendation?.reason {
                    lines.append(.note(reason))
                }
                lines += [.group(text("Voz neste computador", "Voice on this computer"))] + modelLines(hearing.phase, damaged: hearing.damaged)
                lines.append(.note(text("A voz em uso ocupa de 0,8 a 1,2 GB de memória.", "The voice in use takes 0.8 to 1.2 GB of memory.")))
            } else {
                // Decision 1: below 5.5 GiB on Windows, explain why in one sentence; allow cloud voice if enabled, else skip.
                let reason = lowMemoryReason ?? text(
                    "O Parakeet local pede pelo menos 6 GB de memória. Por enquanto, use a voz pela internet ou pule.",
                    "Local Parakeet needs at least 6 GB of memory. For now, use voice over the internet or skip."
                )
                lines += [
                    .group(text("Voz neste computador", "Voice on this computer")),
                    .row(text("Pouca memória para voz local", "Not enough memory for local voice"), reason),
                    .status(.plain, text("Indisponível", "Unavailable")),
                ]
            }
            if canHearOnline {
                lines += [.group(text("Voz pela internet", "Voice over the internet"))] + speechLines
            }
            lines += [
                .group(text("Respostas", "Replies")),
                .row(text("Modo silencioso", "Silent mode"), text("Desativa as respostas faladas.", "Turns off spoken replies.")),
                .toggle("replies.silent", SilentReplies.isOn(in: defaults)),
            ]
            return lines

        case .providers:
            return providerContentLines

        case .shortcutAndDemo where !welcomeState.showingDemo:
            return shortcutEditorLines

        case .shortcutAndDemo:
            return welcomeDemoLines(locale: locale)

        case .completed:
            return [.scene(.completion, label: "")]
        }
    }

    private func welcomeDemoLines(locale: OnboardingLocale) -> [SettingsLine] {
        let demoCommand = OnboardingStrings.demoCommand(locale: locale)
        var lines: [SettingsLine] = []

        if canTestBySpeaking, !welcomeState.state.demoCompleted, welcomeState.spokenPhase != .opened {
            if let keys = shortcut.inForce?.names(languages) {
                lines.append(.keys(keys))
            }
            let (headline, detail, tone, showSound) = spokenTestStatusText(demoCommand: demoCommand)
            lines.append(.row(headline, detail ?? ""))
            lines.append(.status(tone, welcomeTestBadgeText(tone: tone)))
            if showSound {
                lines.append(.button("permission.sound", text("Abrir Som no Windows", "Open Sound in Windows")))
            }
            lines.append(.row(text("Sem microfone agora?", "No microphone right now?"),
                              text("Você também pode testar sem falar.", "You can also test without speaking.")))
            lines.append(.button("welcome.demo", text("Testar sem falar", "Test without speaking"), .link, enabled: !welcomeState.demoRunning))
        } else {
            let openLabel = welcomeState.state.demoCompleted
                ? text("Calculadora aberta. Seis vezes sete é quarenta e dois.", "Calculator open. Six times seven is forty-two.")
                : text("Calculadora", "Calculator")
            lines.append(.scene(.calculator, label: openLabel, extra: welcomeState.state.demoCompleted ? "1" : "0"))
            if !welcomeState.state.demoCompleted {
                lines.append(.row(text("Primeiro pedido", "First request"),
                                  welcomeState.demoRunning ? text("Abrindo a Calculadora…", "Opening Calculator…") : ""))
                lines.append(.button("welcome.demo", text("Testar", "Test") + " “\(demoCommand)”", .plain, enabled: !welcomeState.demoRunning))
            }
        }

        // A83: browser history + error log opt-in (off by default).
        lines += [
            .group(text("Privacidade", "Privacy")),
            .row(text("Usar o histórico do navegador", "Use browser history"),
                 text("Para abrir sites pelo nome. A leitura é só neste computador e nada sai dele.",
                      "To open sites by name. It is read only on this computer, and nothing leaves it.")),
            .toggle("welcome.history", PrivacySettings.isUsingBrowserHistory(in: defaults)),
            .row(FailureReportStrings.consentTitle(preferredLanguages: languages, on: .windows),
                 FailureReportStrings.consentBody(preferredLanguages: languages, on: .windows)),
            .toggle("welcome.failureLog", defaults.bool(forKey: FailureLogStore.defaultsKey)),
        ]
        return lines
    }

    private func welcomeTestBadgeText(tone: SettingsLine.Tone) -> String {
        switch welcomeState.spokenPhase {
        case .preparing: text("Preparando", "Preparing")
        case .waiting, .idle: text("Aguardando", "Waiting")
        case .listening: text("Ouvindo", "Listening")
        case .understanding: text("Entendendo", "Working it out")
        case .opened: text("Concluído", "Done")
        case .tapped, .heardNothing, .heardOther, .problem:
            tone == .bad ? text("Tente de novo", "Try again") : text("Aguardando", "Waiting")
        }
    }

    private func spokenTestStatusText(demoCommand: String) -> (String, String?, SettingsLine.Tone, Bool) {
        switch welcomeState.spokenPhase {
        case .preparing:
            return (text("Preparando sua voz…", "Getting your voice ready…"),
                    text("Na primeira vez leva alguns segundos.", "The first time takes a few seconds."), .plain, false)
        case .waiting, .idle:
            return (text("Segure o atalho para começar.", "Hold the shortcut to start."),
                    text("Solte quando terminar de falar.", "Release it when you finish speaking."), .plain, false)
        case let .listening(words):
            return (words.isEmpty ? text("Ouvindo…", "Listening…") : "“\(words)”",
                    text("Continue segurando até terminar.", "Keep holding until you finish."), .plain, false)
        case let .understanding(words):
            return (words.isEmpty ? text("Entendendo…", "Working it out…") : "“\(words)”",
                    words.isEmpty ? nil : text("Entendendo…", "Working it out…"), .plain, false)
        case .tapped:
            return (text("Você tocou e soltou. Segure enquanto fala.", "You tapped and let go. Hold while you speak."),
                    nil, .bad, false)
        case let .heardNothing(microphone):
            return (text("Não ouvi nada.", "I didn't hear anything."),
                    microphone.map { text("Microfone em uso: \($0)", "Microphone in use: \($0)") }, .bad, true)
        case let .heardOther(heard):
            return (text("Entendi “\(heard)”.", "I heard “\(heard)”."),
                    text("Segure de novo e diga: \(demoCommand).", "Hold again and say: \(demoCommand)."), .bad, false)
        case let .problem(message):
            return (message, nil, .bad, false)
        case .opened:
            return (text("Foi você quem pediu.", "That was you asking."),
                    text("A Calculadora abriu com a sua voz.", "Calculator opened with your voice."), .ok, false)
        }
    }

    private func welcomeFooter(for step: OnboardingStep, locale: OnboardingLocale) -> [SettingsLine] {
        var lines: [SettingsLine] = []
        if let notice = welcomeState.notice, !notice.isEmpty {
            lines.append(.footerStatus(welcomeState.noticeTone, notice))
        }
        if step == .welcome {
            lines.append(.footerHint(["esc", "esc"], text("para interromper", "to interrupt")))
        } else if step != .completed {
            lines.append(.footerButton("welcome.back", text("Voltar", "Back"), .plain, side: .left))
        }

        if step == .completed {
            lines.append(.footerButton("welcome.close", text("Fechar", "Close"), .main, side: .right))
            return lines
        }

        // Skip button (steps 3, 4 and 6).
        if let skip = OnboardingStrings.skipActionLabel(step, locale: locale),
           step != .shortcutAndDemo || welcomeState.showingDemo {
            lines.append(.footerButton("welcome.skip", skip, .plain, side: .right))
        }

        let primaryLabel: String
        let primaryEnabled: Bool
        switch step {
        case .welcome:
            primaryLabel = OnboardingStrings.primaryActionLabel(.welcome, locale: locale)
            primaryEnabled = true
        case .permissions:
            primaryLabel = OnboardingStrings.primaryActionLabel(.permissions, locale: locale)
            primaryEnabled = welcomeState.descriptor?.isComplete ?? true
        case .voice:
            primaryLabel = OnboardingStrings.primaryActionLabel(.voice, locale: locale)
            primaryEnabled = canSaveWelcomeVoice
        case .providers:
            primaryLabel = OnboardingStrings.primaryActionLabel(.providers, locale: locale)
            primaryEnabled = welcomeState.state.configuredDecisionKeyPresent || welcomeState.state.fastPathOnlyMode
        case .shortcutAndDemo where !welcomeState.showingDemo:
            primaryLabel = text("Ir ao teste", "Go to Test")
            primaryEnabled = shortcut.inForce != nil
        case .shortcutAndDemo:
            primaryLabel = OnboardingStrings.primaryActionLabel(.shortcutAndDemo, locale: locale)
            primaryEnabled = welcomeState.state.demoCompleted && shortcut.inForce != nil
        case .completed:
            primaryLabel = text("Fechar", "Close")
            primaryEnabled = true
        }
        lines.append(.footerButton("welcome.next", primaryLabel, .main, side: .right, enabled: primaryEnabled))
        return lines
    }
}
