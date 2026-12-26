import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What the person reads on Windows names what Windows has. Checked on either machine, in both languages.
@Suite("Texts on Windows speak of Windows")
struct SystemWordsTests {
    static let languages = [["pt-BR"], ["en-US"]]

    private func expectNoMacWords(_ texts: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        for text in texts {
            #expect(!text.isEmpty, sourceLocation: sourceLocation)
            #expect(MacWords.found(in: text).isEmpty, "\(text)", sourceLocation: sourceLocation)
        }
    }

    @Test("A Mac word is caught, and a word that only looks like one is not")
    func theNet() {
        #expect(MacWords.found(in: "Abra Ajustes do Sistema no seu Mac e aperte ⌘S.") == ["Ajustes", "Mac", "⌘"])
        #expect(MacWords.found(in: "A máquina volta ao app: return to the app, commands, chaves.").isEmpty)
        #expect(MacWords.found(in: "Abra o Prompt de Comando (Command Prompt).").isEmpty, "a name of Windows's own")
    }

    @Test(arguments: languages) func whatIsSaid(languages: [String]) {
        var said = [
            SpokenMessages.needsTextModel(preferredLanguages: languages, on: .windows),
            SpokenMessages.talkNeedsTextModel(preferredLanguages: languages, on: .windows),
            SpokenMessages.openedButNeedsTextModel(preferredLanguages: languages, on: .windows),
            SpokenMessages.needsDecisionKey(preferredLanguages: languages, on: .windows),
            SpokenMessages.localModeOnly(preferredLanguages: languages, on: .windows),
            SpokenMessages.restNeedsTextModel(firstStep: .openApplication(name: "Edge"), remainder: "escreve um aviso", preferredLanguages: languages, on: .windows),
            SpokenMessages.plannerGaveNoAction(preferredLanguages: languages, on: .windows),
            SpokenMessages.requestNotUnderstood(heard: "abre o bloco", preferredLanguages: languages, on: .windows),
            SpokenMessages.returnNotSent(preferredLanguages: languages, on: .windows),
            SpokenMessages.stoppedHalfway(preferredLanguages: languages, on: .windows),
            SpokenMessages.stoppedHalfway(isSpoken: true, preferredLanguages: languages, on: .windows),
        ]
        let problems: [SpokenMessages.DecisionProblem] = [.notConfigured, .unreadableKey(.keychainUnavailable(code: 1312)), .localMode, .timedOut, .rateLimited, .refusedKey, .failed]
            + OpenCodeRefusal.allCases.map(SpokenMessages.DecisionProblem.openCode)
        said += problems.map { SpokenMessages.decisionUnavailable($0, preferredLanguages: languages, on: .windows) }
        said += OpenCodeRefusal.allCases.map { SpokenMessages.openCodeRefusal($0, preferredLanguages: languages, on: .windows) }
        said += [SpokenMessages.NotARequestReason.nothingHeard, .incomplete, .notACommand]
            .map { SpokenMessages.notARequest($0, preferredLanguages: languages, on: .windows) }
        said += WindowHalf.allCases.map { SpokenMessages.windowNotPlaced($0, preferredLanguages: languages, on: .windows) }
        let failures: [any Error] = [
            VersaillesError.timeout, VersaillesError.http(status: 401, bodyPreview: ""), VersaillesError.http(status: 404, bodyPreview: ""),
            VersaillesError.http(status: 503, bodyPreview: ""), VersaillesError.providerUnavailable("teste"),
            VersaillesError.decoding("teste"), VersaillesError.invalidInput("teste"), ClaudeCodeError.signInRequired,
        ]
        said += failures.compactMap { SpokenMessages.textModelFailure($0, preferredLanguages: languages, on: .windows) }
        for canUndo in [true, false] {
            for isSpoken in [true, false] {
                said.append(SpokenMessages.itemDeleted(.item, name: "Relatório", place: "Downloads", canUndo: canUndo, isSpoken: isSpoken,
                                                       preferredLanguages: languages, on: .windows))
                said.append(SpokenMessages.itemDeleted(nil, name: nil, place: nil, canUndo: canUndo, isForGood: true, isSpoken: isSpoken,
                                                       preferredLanguages: languages, on: .windows))
            }
        }
        for kind in SmallTalk.Kind.allCases {
            for turn in 0..<3 {
                said.append(SmallTalk(kind: kind, portuguese: languages == ["pt-BR"]).reply(turn, on: .windows))
            }
        }
        expectNoMacWords(said)
    }

    @Test(arguments: languages) func whatTheSettingsShow(languages: [String]) {
        var shown: [String] = []
        for problem in [SecretAccessProblem.savedByAnotherBuild(code: 5), .keychainUnavailable(code: 1312), .cancelled(code: 1223), .other(code: 87)] {
            shown.append(problem.message(preferredLanguages: languages, on: .windows))
            shown.append(problem.shortLabel(preferredLanguages: languages, on: .windows))
        }
        let voices: [VoiceProblem] = [
            .noVoiceChosen, .appleRequiresNewerMacOS, .appleLanguageUnsupported("pt-BR"), .appleModelNotDownloaded("pt-BR"),
            .appleModelDownloadFailed("pt-BR"), .parakeetNotReady, .providerKeyMissing("OpenAI"), .providerDisabled("OpenAI"), .preparationFailed,
        ] + Permission.allCases.map(VoiceProblem.permissionMissing)
        // Even when told that there is an Apple voice, a PC has none.
        shown += voices.flatMap { voice in [true, false].map { voice.message(preferredLanguages: languages, appleVoice: $0, on: .windows) } }
        for state in [ProviderConnectionStatus.State.keySaved, .verified, .failed] {
            for code in ["paid_call_ok", "local_only", "connection_ok", "rejected_key", "timeout", "missing_secret"] {
                shown += [ProviderConnectionStatus(providerID: ProviderID(rawValue: "p"), state: state, code: code)
                    .detail(preferredLanguages: languages, on: .windows)].compactMap(\.self)
            }
        }
        shown.append(ProviderConnectionTester.localOnlyMessage(preferredLanguages: languages, on: .windows))
        shown.append(ConfiguredProviderType.apple.defaultDisplayName(on: .windows))
        shown.append(ConfiguredProvider.appleSpeech(on: .windows).displayName ?? "")
        for locale in OnboardingLocale.allCases {
            shown.append(ConfirmationPreferencesStrings.withoutShortcutTitle(locale: locale, on: .windows))
            shown += [true, false].map { ConfirmationPreferencesStrings.withoutShortcutDetails(isCovered: $0, locale: locale, on: .windows) }
            for category in ConfirmationCategory.allCases {
                shown.append(ConfirmationPreferencesStrings.title(category, locale: locale, on: .windows))
                shown.append(ConfirmationPreferencesStrings.example(category, locale: locale, on: .windows))
            }
        }
        shown.append(FailureReportStrings.consentTitle(preferredLanguages: languages, on: .windows))
        shown.append(FailureReportStrings.consentBody(preferredLanguages: languages, on: .windows))
        let errors: [ClaudeCodeError] = [
            .riskNotAccepted, .notInstalled, .signInRequired, .usageLimitReached, .temporarilyUnavailable, .processEnded, .incompleteResponse, .requestRejected,
        ]
        shown += errors.map { $0.message(preferredLanguages: languages, on: .windows) }
        let plan: [ChatGPTSubscriptionError] = [
            .signInRequired, .planUseNotGranted, .planNotEligible, .usageLimitReached, .temporarilyUnavailable, .incompleteResponse,
            .cutResponse, .requestRejected(status: 400), .storageFailed,
        ]
        shown += plan.map { $0.message(preferredLanguages: languages, on: .windows) }
        expectNoMacWords(shown)
    }

    @Test(arguments: languages) func whatWakeByVoiceShows(languages: [String]) {
        var shown = [
            WakeSettingsText.explanation(preferredLanguages: languages, on: .windows),
            WakeSettingsText.downloading(0.5, preferredLanguages: languages, on: .windows),
            WakeSettingsText.voiceTooLow(preferredLanguages: languages, on: .windows),
        ]
        for reason in WakeUnavailability.allCases {
            for locale in ["pt-BR", "en-US"] {
                shown.append(WakeSettingsText.unavailable(reason, preferredLanguages: languages, locale: locale, on: .windows))
            }
            shown.append(WakeSettingsText.notListening(reason, preferredLanguages: languages, on: .windows))
            shown.append(WakeSettingsText.notListeningDetail(reason, preferredLanguages: languages, on: .windows))
        }
        shown += WakeDownloadProblem.allCases.map { WakeSettingsText.downloadProblem($0, preferredLanguages: languages, on: .windows) }
        expectNoMacWords(shown)
    }

    @Test(arguments: OnboardingLocale.allCases) func whatTheSetupShows(locale: OnboardingLocale) {
        var shown = OnboardingStep.allCases.map { OnboardingStrings.stepBody($0, locale: locale, on: .windows) }
        shown += Permission.allCases.map { OnboardingStrings.permissionReason($0, locale: locale, on: .windows) }
        shown += [
            OnboardingStrings.openSettingsLabel(locale: locale, on: .windows), OnboardingStrings.recommendedBadge(locale: locale, on: .windows),
            OnboardingStrings.speechNoDefaultNotice(locale: locale, on: .windows), OnboardingStrings.appleSpeechUnavailableNote(locale: locale, on: .windows),
        ]
        for option in SpeechEngineOption.allCases {
            for appleVoice in [true, false] {
                shown.append(OnboardingStrings.speechOptionTitle(option, appleVoice: appleVoice, locale: locale, on: .windows))
                shown.append(OnboardingStrings.speechOptionSummary(option, appleVoice: appleVoice, locale: locale, on: .windows))
            }
        }
        for installed in ["640 MB", nil] as [String?] {
            shown += SpeechEngineOption.allCases.map { recommended in
                OnboardingStrings.speechRecommendationReason(
                    recommended: recommended, chip: "Processador de teste", osVersion: OSVersion(major: 10, minor: 0, patch: 22631),
                    supportsAppleSpeech: false, isAppleSiliconWithANE: false, supportsParakeet: true, roundedGB: 16,
                    formattedInstalledSize: installed, locale: locale, on: .windows)
            }
            for (enough, comfortable) in [(false, false), (true, false), (true, true)] {
                shown.append(OnboardingStrings.parakeetHardwareNote(
                    isAppleSiliconWithANE: false, hasSufficientMemory: enough, hasComfortableMemory: comfortable,
                    chip: "Processador de teste", roundedGB: 8, formattedInstalledSize: installed, locale: locale, on: .windows))
            }
        }
        expectNoMacWords(shown)
    }


    @Test func windowsWelcomePermissionsStepAsksOnlyForTheMicrophone() {
        let pt = OnboardingStrings.stepBody(.permissions, locale: .ptBR, on: .windows)
        let en = OnboardingStrings.stepBody(.permissions, locale: .en, on: .windows)
        #expect(pt == "O Versailles já pode ler a tela, clicar e digitar. Só o microfone depende de você, e só para usar a voz.")
        #expect(en == "Versailles can already read the screen, click and type. Only the microphone depends on you, and only to use your voice.")
        #expect(OnboardingStrings.stepBody(.permissions, locale: .ptBR, on: .mac)
            == "Ative as permissões nos Ajustes do Sistema. O Versailles nunca aprova nada sozinho e revalida quando você volta ao app.")
        #expect(OnboardingStrings.stepBody(.permissions, locale: .en, on: .mac)
            == "Enable permissions in System Settings. Versailles never approves anything on its own and rechecks when you return to the app.")
    }

    @Test func windowsRiskNotAcceptedPointsToTurningClaudeOnAndAcceptingTheNotice() {
        let pt = ClaudeCodeError.riskNotAccepted.message(preferredLanguages: ["pt-BR"], on: .windows)
        let en = ClaudeCodeError.riskNotAccepted.message(preferredLanguages: ["en-US"], on: .windows)
        #expect(pt == "Para usar a sua assinatura do Claude, ligue o Claude em Configurações › Provedores e aceite o aviso.")
        #expect(en == "To use your Claude subscription, turn on Claude in Settings › Providers and accept the notice.")
        #expect(ClaudeCodeError.riskNotAccepted.message(preferredLanguages: ["pt-BR"], on: .mac)
            == "Para usar a sua assinatura do Claude, aceite antes o aviso em Ajustes › Provedores.")
    }

    @Test func windowsLocalModeOnlyDoesNotSendToTheDecisionGroup() {
        let pt = SpokenMessages.localModeOnly(preferredLanguages: ["pt-BR"], on: .windows)
        let en = SpokenMessages.localModeOnly(preferredLanguages: ["en-US"], on: .windows)
        #expect(pt == "O modo local só faz comandos simples. Desligue-o em Configurações › Provedores.")
        #expect(en == "Local mode only runs simple commands. Turn it off in Settings › Providers.")
        #expect(SpokenMessages.localModeOnly(preferredLanguages: ["pt-BR"], on: .linux) == pt)
        #expect(SpokenMessages.localModeOnly(preferredLanguages: ["en-US"], on: .linux) == en)
        #expect(SpokenMessages.localModeOnly(preferredLanguages: ["pt-BR"], on: .mac)
            == "O modo local só faz comandos simples. Desligue-o em Ajustes › Provedores › Decisão.")
        #expect(SpokenMessages.localModeOnly(preferredLanguages: ["en-US"], on: .mac)
            == "Local mode only runs simple commands. Turn it off in Settings › Providers › Decision.")
    }

    @Test func microphonePermissionNamesTheMicrophonePageAndLowercaseWordInBothSystems() {
        #expect(VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: ["pt-BR"], on: .windows)
            == "Falta a permissão de microfone. Ative em Configurações do Windows › Privacidade e segurança › Microfone.")
        #expect(VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: ["en-US"], on: .windows)
            == "Microphone permission is off. Turn it on in Windows Settings › Privacy & security › Microphone.")
        #expect(VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: ["pt-BR"], on: .mac)
            == "Falta a permissão de microfone. Ative em Ajustes do Sistema › Privacidade e Segurança › Microfone.")
        #expect(VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: ["en-US"], on: .mac)
            == "Microphone permission is off. Turn it on in System Settings › Privacy & Security › Microphone.")
        #expect(VoiceProblem.permissionMissing(.inputMonitoring).message(preferredLanguages: ["pt-BR"], on: .mac)
            == "Falta a permissão de Monitoração de Entrada. Ative em Ajustes do Sistema › Privacidade e Segurança.")
    }

    @Test func windowsClaudeSignInRequiredOffersTerminalOrPowerShell() {
        let pt = ClaudeCodeError.signInRequired.message(preferredLanguages: ["pt-BR"], on: .windows)
        let en = ClaudeCodeError.signInRequired.message(preferredLanguages: ["en-US"], on: .windows)
        #expect(pt.contains("Terminal") && pt.contains("PowerShell"))
        #expect(en.contains("Terminal") && en.contains("PowerShell"))
        #expect(ClaudeCodeError.signInRequired.message(preferredLanguages: ["pt-BR"], on: .mac).contains("PowerShell") == false)
        #expect(ClaudeCodeError.signInRequired.message(preferredLanguages: ["en-US"], on: .mac)
            == "Claude Code is not signed in. Open Terminal, run claude once and sign in to your account.")
    }

    @Test func windowsClaudeRiskDialogAsksAQuestionForYesAndNo() {
        #expect(ClaudeCodeRiskNotice.question(preferredLanguages: ["pt-BR"]) == "Quer usar assim mesmo?")
        #expect(ClaudeCodeRiskNotice.question(preferredLanguages: ["en-US"]) == "Do you want to use it anyway?")
    }

    @Test func windowsClaudeStateLineUsesTheWindowsRiskInstruction() {
        #expect(ClaudeCodeSubscriptionModel.message(for: .riskNotAccepted, preferredLanguages: ["pt-BR"], on: .windows)
            == "Para usar a sua assinatura do Claude, ligue o Claude em Configurações › Provedores e aceite o aviso.")
        #expect(ClaudeCodeSubscriptionModel.message(for: .riskNotAccepted, preferredLanguages: ["en-US"], on: .windows)
            == "To use your Claude subscription, turn on Claude in Settings › Providers and accept the notice.")
        #expect(ClaudeCodeSubscriptionModel.message(for: .riskNotAccepted, preferredLanguages: ["pt-BR"], on: .mac)
            == "Para usar a sua assinatura do Claude, aceite antes o aviso em Ajustes › Provedores.")
    }

    private static func pc(memoryGB: UInt64) -> HardwareInfo {
        HardwareInfo(chip: "Processador de teste", architecture: "x86_64", physicalMemoryBytes: memoryGB << 30, hasNeuralEngine: false,
                     osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 22631))
    }

    @Test("A PC gets the local voice when it has the memory, and is never offered the Apple one", arguments: OnboardingLocale.allCases)
    func theVoiceForAPC(locale: OnboardingLocale) {
        for (memory, best) in [(16, SpeechEngineOption.parakeetLocal), (8, .parakeetLocal), (4, .cloudBYOK)] {
            for installed in [Int64(670_000_000), nil] {
                let recommendation = SpeechRecommendation.recommend(for: Self.pc(memoryGB: UInt64(memory)), locale: locale, installedParakeetBytes: installed)
                #expect(recommendation.recommended == best)
                #expect(recommendation.options.map(\.option) == [.parakeetLocal, .cloudBYOK])
                #expect(recommendation.options.first?.isAvailableNow == (memory >= 8))
                expectNoMacWords([recommendation.reason, recommendation.hardwareSummary]
                    + recommendation.options.flatMap { [$0.title, $0.summary] + [$0.badge, $0.note].compactMap(\.self) })
            }
        }
    }

    @Test func minimumMemoryIsFormattedForEachSystemAndLanguage() {
        #expect(SpeechRecommendation.formatMinimumMemoryGB(SpeechRecommendation.parakeetMinimumMemoryGiB(on: .windows)) == "6 GB")
        #expect(SpeechRecommendation.formatMinimumMemoryGB(SpeechRecommendation.parakeetMinimumMemoryGiB(on: .mac)) == "8 GB")
    }

    @Test("The Windows Credential Manager has the same reasons as the Mac keychain, by its own numbers")
    func theSavedKey() {
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "credential.read", code: 1312)) == .keychainUnavailable(code: 1312))
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "credential.write", code: 1223)) == .cancelled(code: 1223))
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "credential.read", code: 87)) == .other(code: 87))
        #expect(SecretAccessProblem(error: VersaillesError.system(operation: "registry.read", code: 1312)) == nil)
    }
}
