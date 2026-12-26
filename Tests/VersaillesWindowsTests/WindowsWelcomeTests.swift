import CWinNative
import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

/// Logic tests for the seven-step Windows welcome guide (A81, A82, A83) — run without a desktop.
@Suite struct WindowsWelcomeTests {
    private static func pc(memoryGiB: Double, build: Int = 26_100) -> HardwareInfo {
        HardwareInfo(
            chip: "Intel Core i5", architecture: "x86_64",
            physicalMemoryBytes: UInt64(memoryGiB * 1_073_741_824.0),
            hasNeuralEngine: false, osName: "Windows",
            osVersion: OSVersion(major: 10, minor: 0, patch: build)
        )
    }

    @Test(arguments: [(26_100, "Windows 11"), (22_000, "Windows 11"), (19_045, "Windows 10")])
    func voiceStepShowsWindowsMarketingName(_ build: Int, _ expected: String) async throws {
        let bench = try Bench(languages: ["pt-BR"]) {
            $0.computer = { Self.pc(memoryGiB: 16, build: build) }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t")
        let detail = await bench.settings.lines.compactMap { line -> String? in
            if case let .setup(step, _, _, _, _, _, detail) = line, step == 3 { return detail }
            return nil
        }.first
        #expect(detail == "Intel Core i5 · x86_64 · 16 GB · \(expected)")
    }

    private func footerButton(_ id: String, in lines: [SettingsLine]) -> (title: String, enabled: Bool)? {
        for line in lines {
            if case let .footerButton(found, title, _, _, enabled) = line, found == id {
                return (title, enabled)
            }
        }
        return nil
    }

    private func setupHeader(in lines: [SettingsLine]) -> (step: Int, of: Int, label: String, storyWidth: Int)? {
        for line in lines {
            if case let .setup(step, total, label, width, _, _, _) = line {
                return (step, total, label, width)
            }
        }
        return nil
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func sevenStepsWalkForwardBackAndUseWindowsCopy(_ language: String) async throws {
        let bench = try Bench(languages: [language]) {
            $0.microphone = { .unknown } // forces non-spoken demo path first
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .succeeded }
            $0.isScreenReaderActive = { true } // keeps step 7 open so we inspect it
        }
        defer { bench.end() }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        await bench.settings.start()
        await bench.settings.show(welcome: true)

        func checkCleanCopy(_ label: String) async {
            let encoded = SettingsLine.encode(await bench.settings.lines).replacingOccurrences(of: "Português", with: "")
            #expect(MacWords.found(in: encoded) == [], "\(label): found Mac words")
        }

        // Step 1: Welcome
        var lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 1)
        #expect(setupHeader(in: lines)?.storyWidth == 316)
        #expect(footerButton("welcome.back", in: lines) == nil)
        #expect(footerButton("welcome.skip", in: lines) == nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)
        #expect(lines.contains { if case .footerHint(["esc", "esc"], _) = $0 { true } else { false } })
        #expect(lines.contains { if case .scene(.calendar, _, _) = $0 { true } else { false } })
        await checkCleanCopy("step 1")

        // Step 2: Permissions
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 2)
        #expect(setupHeader(in: lines)?.storyWidth == 238)
        #expect(footerButton("welcome.back", in: lines) != nil)
        #expect(footerButton("welcome.skip", in: lines) == nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)
        await checkCleanCopy("step 2")

        // Step 3: Voice (nothing active yet -> Save Voice disabled; Use a model -> enabled)
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 3)
        #expect(setupHeader(in: lines)?.storyWidth == 268)
        #expect(footerButton("welcome.skip", in: lines) != nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == true, "pretendToHave activates first model or check active")
        await checkCleanCopy("step 3")

        // Turn voice off -> Save Voice disabled; turn back on -> enabled
        await bench.take("voice.off\t")
        lines = await bench.settings.lines
        #expect(footerButton("welcome.next", in: lines)?.enabled == false)
        await bench.take("voice.use:parakeet-v3\t")
        lines = await bench.settings.lines
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)

        // Step 4: Providers (no decision key yet -> Continue disabled; Save key -> enabled)
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 4)
        #expect(setupHeader(in: lines)?.storyWidth == 254)
        #expect(footerButton("welcome.skip", in: lines) != nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == false)
        await checkCleanCopy("step 4")

        await bench.take("provider.edit:jev\t", "provider.edit.key\tchave-de-teste-valida", "provider.edit.save\t")
        await bench.settings.provider.activeTask?.value
        lines = await bench.settings.lines
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)

        // Step 5: Shortcut (no skip; primary is "Go to Test")
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 5)
        #expect(setupHeader(in: lines)?.storyWidth == 316)
        #expect(footerButton("welcome.skip", in: lines) == nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)
        await checkCleanCopy("step 5")

        // Step 6: Final test + A83 switches (Back returns to step 5 without mutating OnboardingFlow)
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 6)
        #expect(footerButton("welcome.skip", in: lines) != nil)
        #expect(footerButton("welcome.next", in: lines)?.enabled == false)
        await checkCleanCopy("step 6")

        await bench.take("welcome.back\t")
        #expect(setupHeader(in: await bench.settings.lines)?.step == 5)
        #expect(await bench.settings.welcomeState.state.currentStep == .shortcutAndDemo)

        // Forward to step 6 again, run Calculator demo without speaking -> Finish unlocks
        await bench.take("welcome.next\t", "welcome.demo\t")
        await bench.settings.welcomeState.demoTask?.value
        lines = await bench.settings.lines
        #expect(footerButton("welcome.next", in: lines)?.enabled == true)
        #expect(lines.contains { if case .scene(.calculator, _, "1") = $0 { true } else { false } })

        // Step 7: All set
        await bench.take("welcome.next\t")
        lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 7)
        #expect(footerButton("welcome.back", in: lines) == nil)
        #expect(footerButton("welcome.skip", in: lines) == nil)
        #expect(footerButton("welcome.close", in: lines)?.enabled == true)
        #expect(lines.contains { if case .scene(.completion, _, _) = $0 { true } else { false } })
        let completionDetail = lines.compactMap { line -> String? in
            if case let .setup(7, _, _, _, _, _, detail) = line { detail } else { nil }
        }.first ?? ""
        if language == "pt-BR" {
            #expect(completionDetail.contains("relógio") && completionDetail.contains("^") && completionDetail.contains("arrast"))
        } else {
            #expect(completionDetail.contains("clock") && completionDetail.contains("^") && completionDetail.contains("drag"))
        }
        await checkCleanCopy("step 7")
    }

    /// The switch of the browsers' history is in the welcome: nothing of it is read before the welcome is over.
    @Test func theHistoryIsNotReadBeforeTheWelcomeIsOver() async throws {
        let looked = LookCount()
        let sites = BrowserHistorySites(sources: { looked.add(); return [] }, isAllowed: { true }, waitsForSetup: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let welcome = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        var state = OnboardingState()
        state.currentStep = .providers
        try welcome.save(state)
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")), voicesFolder: folderWithNoVoices(), historySites: sites)

        _ = assembly.namedApplications()
        await sites.rebuild()
        #expect(looked.value == 0)

        state.currentStep = .completed
        try welcome.save(state)
        _ = assembly.namedApplications()
        await sites.rebuild()
        #expect(looked.value > 0)
    }

    @Test func theWelcomeSaysItIsOverOnlyAtItsEnd() async throws {
        let told = LookCount()
        let bench = try Bench {
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.setupFinished = { told.add() }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t")
        #expect(setupHeader(in: await bench.settings.lines)?.step == 6)
        #expect(told.value == 0)
        await bench.take("welcome.skip\t")
        #expect(setupHeader(in: await bench.settings.lines)?.step == 7)
        #expect(told.value > 0)
    }

    private final class LookCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    @Test func closingMidwayPersistsStepAndResumesThere() async throws {
        let bench = try Bench { $0.computer = { Self.pc(memoryGiB: 16) } }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        // Step 1 -> 2 -> 3 -> skip voice -> 4 (providers)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t")
        #expect(setupHeader(in: await bench.settings.lines)?.step == 4)

        // Close window midway
        await bench.take("window.closed\t")

        // Opening Settings later returns to step 4 (cannot enter Settings before setup finishes)
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.welcome == true)
        #expect(setupHeader(in: await bench.settings.lines)?.step == 4)

        // Skip providers (local-only) -> step 5 -> step 6 -> skip demo -> step 7 (completed)
        await bench.take("welcome.skip\t", "welcome.next\t", "welcome.skip\t")
        #expect(setupHeader(in: await bench.settings.lines)?.step == 7)
        let saved = try #require(try await bench.settings.onboardingStore.loadIfPresent())
        #expect(saved.currentStep == .completed)
        #expect(saved.fastPathOnlyUserChoice == true)
        #expect(saved.demoSkipped == true)

        // Close and open Settings -> now opens normal 9-tab Settings
        await bench.take("window.closed\t")
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.welcome == false)
        #expect(await bench.settings.lines.contains { if case .page(.providers, _, _) = $0 { true } else { false } })
    }

    @Test func revisitingWelcomeNeverErasesFinishedSetupIfClosedMidway() async throws {
        let bench = try Bench(saved: [.quebraGalho(priority: 85)]) {
            $0.computer = { Self.pc(memoryGiB: 16) }
        }
        defer { bench.end() }
        try await bench.secrets.setSecret(Secret("chave-valida-123"), for: SecretRef(name: "provider.quebragalho.apiKey"))
        let completed = OnboardingState(
            currentStep: .completed,
            completedSteps: [.welcome, .permissions, .providers, .shortcutAndDemo, .completed],
            skippedSteps: [.voice],
            welcomeAcknowledged: true,
            configuredDecisionKeyPresent: true,
            demoCompleted: true
        )
        try await bench.settings.onboardingStore.save(completed)

        await bench.settings.start()
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.welcome == false)

        // Revisit from General -> starts at step 1, advance to step 2, then close without finishing
        await bench.take("general.welcome\t")
        #expect(await bench.settings.welcome == true)
        #expect(setupHeader(in: await bench.settings.lines)?.step == 1)
        await bench.take("welcome.next\t", "window.closed\t")

        // Saved state must still be `.completed` and opening Settings opens Settings, not welcome
        let stillSaved = try #require(try await bench.settings.onboardingStore.loadIfPresent())
        #expect(stillSaved.currentStep == .completed)
        await bench.settings.show(welcome: false)
        #expect(await bench.settings.welcome == false)
    }

    @Test func lowMemoryPCDisablesLocalVoiceAndAllowsCloudOrSkip() async throws {
        // Decision 1: below 5.5 GiB on Windows, local voice is disabled with a one-sentence reason.
        // Without online voice enabled -> Save Voice disabled, only Skip for Now works.
        let bench = try Bench { $0.computer = { Self.pc(memoryGiB: 4.5) } }
        defer { bench.end() }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t") // step 3: voice

        let lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 3)
        #expect(footerButton("welcome.next", in: lines)?.enabled == false)
        #expect(footerButton("welcome.skip", in: lines)?.enabled == true)
        let encoded = SettingsLine.encode(lines)
        #expect(encoded.contains("6 GB"), "reason explains minimum memory on Windows")
        #expect(MacWords.found(in: encoded) == [])

        // With a provider that supports cloud STT enabled -> Save Voice becomes enabled and selects `.cloudBYOK`
        let onlineBench = try Bench(saved: [.quebraGalho(priority: 85), .openAISpeechToText(enabled: true)]) {
            $0.computer = { Self.pc(memoryGiB: 4.5) }
        }
        defer { onlineBench.end() }
        await onlineBench.settings.start()
        await onlineBench.settings.show(welcome: true)
        await onlineBench.take("welcome.next\t", "welcome.next\t") // step 3
        let onlineLines = await onlineBench.settings.lines
        #expect(footerButton("welcome.next", in: onlineLines)?.enabled == true)
        await onlineBench.take("welcome.next\t")
        #expect(setupHeader(in: await onlineBench.settings.lines)?.step == 4)
        #expect(await onlineBench.settings.welcomeState.state.selectedSpeechEngine == .cloudBYOK)
    }

    @Test func privacySwitchesOnStepSixSaveHistoryAndFailureLogStore() async throws {
        let logDir = FileManager.default.temporaryDirectory.appendingPathComponent("welcome-log-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: logDir) }
        let logStore = FailureLogStore(directoryURL: logDir, appVersion: "test", isEnabled: false)

        let bench = try Bench {
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.setFailureLog = { on in try? await logStore.setEnabled(on) }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        // Walk to step 6: 1->2->3(skip)->4(skip)->5->6
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t")
        let lines = await bench.settings.lines
        #expect(setupHeader(in: lines)?.step == 6)
        // Browser history on by default; failure log off by default (Decision 5)
        #expect(lines.contains(.toggle("welcome.history", true)))
        #expect(lines.contains(.toggle("welcome.failureLog", false)))
        #expect(await logStore.isEnabled == false)

        await bench.take("welcome.history\t0", "welcome.failureLog\t1")
        #expect(PrivacySettings.isUsingBrowserHistory(in: bench.defaults) == false)
        #expect(bench.defaults.bool(forKey: FailureLogStore.defaultsKey) == true)
        #expect(await logStore.isEnabled == true)

        await bench.take("welcome.failureLog\t0")
        #expect(bench.defaults.bool(forKey: FailureLogStore.defaultsKey) == false)
        #expect(await logStore.isEnabled == false)
    }

    @Test func demoFailureShowsPlainReasonAndSpokenTestFollowsEveryPhase() async throws {
        // 1. Non-spoken failure explains why in plain words
        let failBench = try Bench {
            $0.microphone = { .unknown }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .actionFailed }
        }
        defer { failBench.end() }
        await failBench.settings.start()
        await failBench.settings.show(welcome: true)
        await failBench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t")
        await failBench.take("welcome.demo\t")
        await failBench.settings.welcomeState.demoTask?.value
        let failLines = await failBench.settings.lines
        #expect(footerButton("welcome.next", in: failLines)?.enabled == false)
        #expect(failLines.contains {
            if case let .footerStatus(.bad, msg) = $0 { return msg.contains("Calculadora") }
            return false
        })

        // 2. Spoken test: preparing -> waiting -> tapped -> heardNothing -> heardOther -> opened
        final class Outcomes: @unchecked Sendable {
            private let lock = NSLock()
            var queue: [SpokenTestCaptureResult] = [
                .heardNothing(microphone: "USB Mic"),
                .heardOther("abre o bloco de notas"),
                .calculator(.succeeded),
            ]
            func next() -> SpokenTestCaptureResult { lock.withLock { queue.isEmpty ? .cancelled : queue.removeFirst() } }
        }
        let outcomes = Outcomes()
        let spokenBench = try Bench {
            $0.microphone = { .granted }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.prepareSpokenTest = { nil }
            $0.beginSpokenTestListening = { onWords, _ in
                onWords("abre a Calculadora")
                return nil
            }
            $0.finishSpokenTestListening = { outcomes.next() }
            $0.isScreenReaderActive = { true }
        }
        defer { spokenBench.end() }
        for model in WindowsVoiceModel.all { try spokenBench.voice.pretendToHave(model) }
        await spokenBench.settings.start()
        await spokenBench.settings.show(welcome: true)
        // Step 1 -> 2 -> 3 (Save Voice) -> 4 (Skip local) -> 5 -> 6
        await spokenBench.take("welcome.next\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t")
        await spokenBench.settings.welcomeState.spokenPrepareTask?.value
        #expect(await spokenBench.settings.welcomeState.spokenPhase == .waiting)
        #expect(spokenBench.settings.takesTheShortcut == true)

        // Short tap -> tapped phase
        await spokenBench.settings.handleSpokenShortcut(.pressed, held: nil)
        await spokenBench.settings.handleSpokenShortcut(.released, held: .milliseconds(100))
        #expect(await spokenBench.settings.welcomeState.spokenPhase == .tapped)

        // Hold with silence -> heardNothing with Open Sound button
        await spokenBench.settings.handleSpokenShortcut(.pressed, held: nil)
        await spokenBench.settings.handleSpokenShortcut(.released, held: .seconds(1))
        #expect(await spokenBench.settings.welcomeState.spokenPhase == .heardNothing(microphone: "USB Mic"))
        #expect(await spokenBench.settings.lines.contains { $0.id == "permission.sound" })

        // Hold with unrelated words -> heardOther
        await spokenBench.settings.handleSpokenShortcut(.pressed, held: nil)
        await spokenBench.settings.handleSpokenShortcut(.released, held: .seconds(1))
        #expect(await spokenBench.settings.welcomeState.spokenPhase == .heardOther("abre o bloco de notas"))

        // Hold and say "abre a Calculadora" -> opened + Finish unlocked
        await spokenBench.settings.handleSpokenShortcut(.pressed, held: nil)
        await spokenBench.settings.handleSpokenShortcut(.released, held: .seconds(1))
        #expect(await spokenBench.settings.welcomeState.spokenPhase == .opened)
        #expect(spokenBench.settings.takesTheShortcut == false)
        #expect(footerButton("welcome.next", in: await spokenBench.settings.lines)?.enabled == true)
    }

    @Test func testingWithoutSpeakingCompletesTheDemoAndUnlocksContinue() async throws {
        final class DemoOutcome: @unchecked Sendable {
            private let lock = NSLock()
            var queue: [CalculatorDemoResult] = [.actionFailed, .succeeded]
            func next() -> CalculatorDemoResult { lock.withLock { queue.isEmpty ? .actionDidNotRun : queue.removeFirst() } }
        }
        let outcomes = DemoOutcome()
        let bench = try Bench {
            $0.microphone = { .granted }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { outcomes.next() }
            $0.prepareSpokenTest = { nil }
            $0.isScreenReaderActive = { true }
        }
        defer { bench.end() }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t")
        await bench.settings.welcomeState.spokenPrepareTask?.value
        #expect(await bench.settings.welcomeState.spokenPhase == .waiting)

        // First attempt fails: explains why and leaves "Test without speaking" enabled to retry.
        await bench.take("welcome.demo\t")
        await bench.settings.welcomeState.demoTask?.value
        let failedLines = await bench.settings.lines
        #expect(await !bench.settings.welcomeState.state.demoCompleted)
        #expect(await bench.settings.welcomeState.noticeTone == .bad)
        #expect(footerButton("welcome.next", in: failedLines)?.enabled == false)
        #expect(failedLines.contains { if case .button("welcome.demo", _, _, true) = $0 { true } else { false } })

        // Retry succeeds: completes the demo, leaves spoken test idle, and unlocks Finish.
        await bench.take("welcome.demo\t")
        await bench.settings.welcomeState.demoTask?.value
        let doneLines = await bench.settings.lines
        #expect(await bench.settings.welcomeState.state.demoCompleted)
        #expect(await bench.settings.welcomeState.spokenPhase == .idle)
        #expect(bench.settings.takesTheShortcut == false)
        #expect(footerButton("welcome.next", in: doneLines)?.enabled == true)
        #expect(await bench.settings.welcomeState.noticeTone == .ok)
        #expect(await bench.settings.welcomeState.notice?.contains("Calculadora") == true)
    }

    @Test func stepSevenAutoClosesOnlyWithoutScreenReader() async throws {
        // Default delay on Windows gives time to read the tray-icon hint.
        let defaultBench = try Bench()
        defer { defaultBench.end() }
        #expect(await defaultBench.settings.outside.autoCloseDelay == .seconds(8))

        // Without screen reader: closes automatically after delay
        let closed = Asked()
        let bench1 = try Bench {
            $0.microphone = { .unknown }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .succeeded }
            $0.isScreenReaderActive = { false }
            $0.isSettingsHeldByPerson = { false }
            $0.autoCloseDelay = .milliseconds(30)
            $0.close = { closed.note("closed") }
        }
        defer { bench1.end() }
        await bench1.settings.start()
        await bench1.settings.show(welcome: true)
        await bench1.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t", "welcome.demo\t")
        await bench1.settings.welcomeState.demoTask?.value
        await bench1.take("welcome.next\t")
        await bench1.settings.welcomeState.autoCloseTask?.value
        #expect(closed.take() == ["closed"])

        // With screen reader: stays open until user clicks Close
        let bench2 = try Bench {
            $0.microphone = { .unknown }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .succeeded }
            $0.isScreenReaderActive = { true }
            $0.isSettingsHeldByPerson = { false }
            $0.autoCloseDelay = .milliseconds(30)
            $0.close = { closed.note("closed") }
        }
        defer { bench2.end() }
        await bench2.settings.start()
        await bench2.settings.show(welcome: true)
        await bench2.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t", "welcome.demo\t")
        await bench2.settings.welcomeState.demoTask?.value
        await bench2.take("welcome.next\t")
        #expect(await bench2.settings.welcomeState.autoCloseTask == nil)
        #expect(closed.take() == [])
    }

    @Test func stepSevenWaitsWhileHeldByPersonAndClosesImmediatelyWhenAsked() async throws {
        final class HoldState: @unchecked Sendable {
            private let lock = NSLock()
            private var held = true
            var isHeld: Bool { lock.withLock { held } }
            func release() { lock.withLock { held = false } }
        }
        let hold = HoldState(), closed = Asked()
        let bench = try Bench {
            $0.microphone = { .unknown }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .succeeded }
            $0.isScreenReaderActive = { false }
            $0.isSettingsHeldByPerson = { hold.isHeld }
            $0.autoCloseDelay = .milliseconds(30)
            $0.close = { closed.note("closed") }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t", "welcome.demo\t")
        await bench.settings.welcomeState.demoTask?.value
        await bench.take("welcome.next\t")

        // Stays open past the delay while the pointer or keyboard focus holds the window.
        try await Task.sleep(for: .milliseconds(90))
        #expect(closed.take() == [])

        // Closes once the person moves away.
        hold.release()
        await bench.settings.welcomeState.autoCloseTask?.value
        #expect(closed.take() == ["closed"])

        // Clicking Close finishes immediately without waiting for the 8 s timer.
        let immediate = Asked()
        let benchNow = try Bench {
            $0.microphone = { .unknown }
            $0.computer = { Self.pc(memoryGiB: 16) }
            $0.openCalculator = { .succeeded }
            $0.isScreenReaderActive = { false }
            $0.isSettingsHeldByPerson = { false }
            $0.autoCloseDelay = .seconds(8)
            $0.close = { immediate.note("closed") }
        }
        defer { benchNow.end() }
        await benchNow.settings.start()
        await benchNow.settings.show(welcome: true)
        await benchNow.take("welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.skip\t", "welcome.next\t", "welcome.demo\t")
        await benchNow.settings.welcomeState.demoTask?.value
        await benchNow.take("welcome.next\t")
        #expect(footerButton("welcome.close", in: await benchNow.settings.lines)?.enabled == true)
        await benchNow.take("welcome.close\t")
        #expect(immediate.take() == ["closed"])
    }

    @Test func spokenCalculatorGrammarMatchesOnlyCalculatorOnWindows() {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: #"c:\windows\system32\calc.exe"#, path: #"c:\windows\system32\calc.exe"#,
                         alternateNames: ["Calculadora", "calc.exe"]),
            InstalledApp(displayName: "Notepad", bundleID: #"c:\windows\system32\notepad.exe"#, path: #"c:\windows\system32\notepad.exe"#,
                         alternateNames: ["Bloco de Notas", "notepad.exe"]),
        ], aliases: WindowsApplicationController.aliases)
        let fastPath = FastPathEngine(appResolver: catalog)
        func transcript(_ text: String) -> Transcript {
            let now = Date()
            return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                              providerID: "fake", origin: .shortcut)
        }

        #expect(CalculatorDemoResult.opensCalculator(transcript("abre a Calculadora"), fastPath: fastPath, applications: catalog, on: .windows))
        #expect(CalculatorDemoResult.opensCalculator(transcript("open Calculator"), fastPath: fastPath, applications: catalog, on: .windows))
        #expect(!CalculatorDemoResult.opensCalculator(transcript("abre o Bloco de Notas"), fastPath: fastPath, applications: catalog, on: .windows))
        #expect(!CalculatorDemoResult.opensCalculator(transcript("abre a Calculadora e calcula dois mais dois"), fastPath: fastPath, applications: catalog, on: .windows))
    }
}

/// Real-window tests for the seven-step welcome guide (must live in `WindowsPillTests` so only one `WindowsUIHost` runs at a time).
extension WindowsPillTests {
    private typealias WelcomeSnapshot = (name: String, lines: [SettingsLine])

    private func welcomeSnapshots(_ language: String) async throws -> [WelcomeSnapshot] {
        var result: [WelcomeSnapshot] = []
        let pc16 = HardwareInfo(chip: "Intel Core i5", architecture: "x86_64", physicalMemoryBytes: 16 * 1_073_741_824,
                                hasNeuralEngine: false, osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100))
        let bench = try Bench(languages: [language]) {
            $0.microphone = { .granted }
            $0.computer = { pc16 }
            $0.openCalculator = { .succeeded }
            $0.prepareSpokenTest = { nil }
            $0.beginMicrophoneTest = { _, _ in .started }
            $0.isScreenReaderActive = { true }
        }
        defer { bench.end() }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        await bench.settings.start()
        await bench.settings.show(welcome: true)

        result.append(("1-welcome", await bench.settings.lines))
        await bench.take("welcome.next\t")
        result.append(("2-permissions", await bench.settings.lines))
        await bench.take("welcome.next\t")
        result.append(("3-voice", await bench.settings.lines))
        await bench.take("voice.micTest\t")
        result.append(("3-voice-mictest", await bench.settings.lines))
        await bench.take("voice.micTest\t")
        await bench.take("welcome.next\t")
        result.append(("4-providers", await bench.settings.lines))
        await bench.take("welcome.skip\t")
        result.append(("5-shortcut", await bench.settings.lines))
        await bench.take("welcome.next\t")
        await bench.settings.welcomeState.spokenPrepareTask?.value
        result.append(("6-demo-spoken", await bench.settings.lines))
        await bench.take("welcome.demo\t")
        await bench.settings.welcomeState.demoTask?.value
        result.append(("6-demo-done", await bench.settings.lines))
        await bench.take("welcome.next\t")
        result.append(("7-completed", await bench.settings.lines))

        // Low-memory step 3 snapshot
        let pc4 = HardwareInfo(chip: "Intel Core i3", architecture: "x86_64", physicalMemoryBytes: 4 * 1_073_741_824,
                               hasNeuralEngine: false, osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100))
        let lowBench = try Bench(languages: [language]) { $0.computer = { pc4 } }
        defer { lowBench.end() }
        await lowBench.settings.start()
        await lowBench.settings.show(welcome: true)
        await lowBench.take("welcome.next\t", "welcome.next\t")
        result.append(("3-voice-lowmem", await lowBench.settings.lines))

        return result
    }

    private func setupMisplaced(_ settings: HiddenSettings, scale: Int) -> [String] {
        let px = { $0 * scale / 96 }
        var wrong: [String] = []
        guard let main = settings.window else { return ["missing main window"] }
        var mainRect = RECT()
        GetClientRect(main, &mainRect)

        // Check page controls inside page
        let kinds = ["STATIC", "BUTTON", "COMBOBOX", "EDIT", "LISTBOX"]
        let pageControls = kinds.flatMap { kind in
            settings.controls(kind).filter { GetWindowLongW($0, GWL_STYLE) & WS_VISIBLE != 0 }.map { control in
                var r = settings.place(of: control)
                if kind == "EDIT" { InflateRect(&r, Int32(px(11)), Int32(px(6))) }
                return (name: "page:\(kind) \(settings.text(control))", control: control, at: r)
            }
        }
        if let first = pageControls.first {
            var pageRect = RECT()
            GetClientRect(GetParent(first.control), &pageRect)
            for (index, one) in pageControls.enumerated() {
                if Int(one.at.left) < px(16) || Int(one.at.right) > Int(pageRect.right) - px(16) {
                    wrong.append("\(one.name) leaves the page")
                }
                for other in pageControls[(index + 1)...] {
                    var (a, b, both) = (one.at, other.at, RECT())
                    if IntersectRect(&both, &a, &b) { wrong.append("\(one.name) is over \(other.name)") }
                }
            }
        }

        // Check footer controls on main window (excluding hidden tabs)
        var footerControls: [(name: String, at: RECT)] = []
        for kind in ["BUTTON", "STATIC"] {
            var child: HWND?
            while true {
                child = kind.withCString(encodedAs: UTF16.self) { FindWindowExW(main, child, $0, nil) }
                guard let child else { break }
                if GetWindowLongW(child, GWL_STYLE) & WS_VISIBLE == 0 { continue }
                let r = settings.place(of: child)
                if r.right <= r.left || r.bottom <= r.top { continue }
                footerControls.append(("\(kind) \(settings.text(child))", r))
            }
        }
        for (index, one) in footerControls.enumerated() {
            if Int(one.at.left) < px(16) || Int(one.at.right) > Int(mainRect.right) - px(16) || Int(one.at.bottom) > Int(mainRect.bottom) {
                wrong.append("\(one.name) leaves main window")
            }
            for other in footerControls[(index + 1)...] {
                var (a, b, both) = (one.at, other.at, RECT())
                if IntersectRect(&both, &a, &b) { wrong.append("\(one.name) is over \(other.name)") }
            }
        }
        return wrong
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func everyWelcomeStepFitsNormalAndNarrowWindow(_ language: String) async throws {
        let snapshots = try await welcomeSnapshots(language)
        let settings = HiddenSettings(snapshots[0].lines)
        defer { settings.host.stop() }
        for (name, lines) in snapshots {
            settings.open(lines, nil)
            // Normal two-column window (864x554) and narrow single-column window (760x520)
            for (w, h, scales) in [(864, 554, [96, 144]), (760, 520, [96, 120, 144])] {
                for scale in scales {
                    settings.size(w, h, scale: scale)
                    #expect(setupMisplaced(settings, scale: scale) == [], "\(language) \(name) at \(w)x\(h)@\(scale)")
                }
            }
        }
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func everyWelcomeStepWorksByKeyboardAndScreenReader(_ language: String) async throws {
        let snapshots = try await welcomeSnapshots(language)
        let settings = HiddenSettings(snapshots[0].lines)
        defer { settings.host.stop() }
        for (name, lines) in snapshots {
            settings.open(lines, nil)
            let read = try settings.read()
            let interactive = read.filter { line in
                ["RadioButton", "ComboBox", "Edit", "CheckBox", "Button", "List"].contains { line.hasPrefix("\($0) | ") }
            }
            #expect(!interactive.contains { $0.contains(" | ?") }, "\(language) \(name): unnamed control in \(interactive)")
            // Progress label ("Etapa n de 7" / "Step n of 7" / "Tudo pronto" / "All set") is visible to screen readers
            let expectedStep = language == "pt-BR" ? (name.hasPrefix("7-") ? "Tudo pronto" : "Etapa ") : (name.hasPrefix("7-") ? "All set" : "Step ")
            #expect(read.contains { $0.contains(expectedStep) }, "\(language) \(name): missing progress in \(read)")

            // Tab order reaches every visible enabled control in page and footer
            var reached: Set<HWND> = [], stop = GetNextDlgTabItem(settings.window, nil, false)
            while let here = stop, reached.insert(here).inserted { stop = GetNextDlgTabItem(settings.window, here, false) }
            var expected: [HWND] = ["BUTTON", "COMBOBOX", "EDIT", "LISTBOX"].flatMap(settings.controls).filter {
                IsWindowEnabled($0) && (GetWindowLongW($0, GWL_STYLE) & WS_VISIBLE != 0)
            }
            // Add visible enabled footer buttons on main window
            if let main = settings.window {
                var child: HWND?
                while true {
                    child = "BUTTON".withCString(encodedAs: UTF16.self) { FindWindowExW(main, child, $0, nil) }
                    guard let child else { break }
                    if IsWindowEnabled(child), (GetWindowLongW(child, GWL_STYLE) & WS_VISIBLE != 0) {
                        expected.append(child)
                    }
                }
            }
            #expect(!expected.isEmpty, "\(language) \(name)")
            #expect(Set(expected).isSubset(of: reached), "\(language) \(name): Tab missed controls")
        }
    }

    @Test func stepSevenReportsPointerAndKeyboardHoldOnRealWindow() async throws {
        let snapshots = try await welcomeSnapshots("pt-BR")
        let step7 = try #require(snapshots.first { $0.name == "7-completed" }?.lines)
        let host = WindowsUIHost()
        defer { host.stop() }
        var savedCursor = POINT()
        let hadCursor = GetCursorPos(&savedCursor)
        defer { if hadCursor { SetCursorPos(savedCursor.x, savedCursor.y) } }

        host.openSettings(SettingsLine.encode(step7), section: nil, hidden: false)
        while ContinuousClock().measure({ _ = host.invocationGivesWay() }) >= .seconds(1) {}
        let window = try #require(ownWindow("VersaillesSettingsWindow"))
        var rect = RECT()
        GetWindowRect(window, &rect)

        // Move pointer well outside the centered window: programmatic initial focus must NOT hold it open.
        let outX: Int32 = rect.left > 10 ? 0 : rect.right + 10
        let outY: Int32 = rect.top > 10 ? 0 : rect.bottom + 10
        SetCursorPos(outX, outY)
        #expect(versailles_win_settings_held_by_person() == 0)

        // Pointer over the window holds it open.
        SetCursorPos((rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2)
        #expect(versailles_win_settings_held_by_person() == 1)

        // Pointer leaves again: not held.
        SetCursorPos(outX, outY)
        #expect(versailles_win_settings_held_by_person() == 0)

        // Person moves keyboard focus onto the Close button via Tab: held.
        var info = GUITHREADINFO()
        info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        GetGUIThreadInfo(GetWindowThreadProcessId(window, nil), &info)
        let focusTarget = info.hwndFocus ?? window
        PostMessageW(focusTarget, UINT(WM_KEYDOWN), WPARAM(VK_TAB), 1)
        while ContinuousClock().measure({ _ = host.invocationGivesWay() }) >= .seconds(1) {}
        #expect(versailles_win_settings_held_by_person() == 1)

        // Close button is visible and enabled on the real window.
        var closeButton: HWND?
        var child: HWND?
        while true {
            child = "BUTTON".withCString(encodedAs: UTF16.self) { FindWindowExW(window, child, $0, nil) }
            guard let child else { break }
            var buf = [WCHAR](repeating: 0, count: 64)
            SendMessageW(child, UINT(WM_GETTEXT), WPARAM(buf.count), buf.withUnsafeMutableBufferPointer { LPARAM(Int(bitPattern: $0.baseAddress)) })
            if String(decoding: buf.prefix { $0 != 0 }, as: UTF16.self) == "Fechar" {
                closeButton = child
                break
            }
        }
        let close = try #require(closeButton)
        #expect(IsWindowEnabled(close))
        #expect(GetWindowLongW(close, GWL_STYLE) & WS_VISIBLE != 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfWelcome(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshots = try await welcomeSnapshots(language)
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(snapshots[0].lines)
                defer { settings.host.stop() }
                for (tag, w, h) in [("normal", 864, 554), ("narrow", 760, 520)] {
                    // Narrow only needs light/dark on pt-BR + en-US key steps to keep count tight, or all steps: 9 steps x 2 is fast (~1s)
                    settings.size(w, h, scale: 96)
                    for (name, lines) in snapshots {
                        if tag == "narrow" && !light { continue } // normal covers both themes; narrow covers layout in both languages
                        settings.open(lines, nil)
                        if name == "3-voice-mictest" {
                            versailles_win_settings_level(64)
                            settings.settle()
                        }
                        let file = "welcome-\(language)-\(light ? "light" : "dark")-\(tag)-\(name).png"
                        try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                    }
                }
            }
        }
    }
}
