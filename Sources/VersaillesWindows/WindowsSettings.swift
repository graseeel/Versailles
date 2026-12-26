import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import WinSDK

/// Settings: what each page says and what each change does. The window only knows lines (`SettingsLine`).
/// Each page has a file, `WindowsSettings+<Page>.swift`, with what it says, what it does with a change and what it remembers.
public actor WindowsSettings {
    /// What the pages ask of the window, of the rest of the app and of Windows.
    struct Outside: Sendable {
        var open: @Sendable (_ description: String, SettingsSection?) -> Void = { _, _ in }
        var update: @Sendable (_ description: String) -> Void = { _ in }
        var close: @Sendable () -> Void = {}
        var isScreenReaderActive: @Sendable () -> Bool = { versailles_win_screen_reader_active() != 0 }
        var setFailureLog: @Sendable (Bool) async -> Void = { _ in }
        var prepareSpokenTest: @Sendable () async -> String? = { nil }
        var beginSpokenTestListening: @Sendable (@Sendable @escaping (String) -> Void, @Sendable @escaping () -> Void) async -> String? = { _, _ in nil }
        var finishSpokenTestListening: @Sendable () async -> SpokenTestCaptureResult = { .heardNothing(microphone: nil) }
        var cancelSpokenTestListening: @Sendable () async -> Void = {}
        var beginMicrophoneTest: @Sendable (@Sendable @escaping (Int) -> Void, @Sendable @escaping (Bool) -> Void) async -> MicrophoneTestStartResult = { _, _ in .failed }
        var stopMicrophoneTest: @Sendable () async -> Void = {}
        var autoCloseDelay: Duration = .seconds(8)
        var isSettingsHeldByPerson: @Sendable () -> Bool = { versailles_win_settings_held_by_person() != 0 }
        var setTheme: @Sendable (PillTheme) -> Void = { _ in }
        var microphone: @Sendable () async -> PermissionStatus = { .unknown }
        var openMicrophoneSettings: @Sendable () async -> Void = {}
        /// Where Windows has the microphones to choose from.
        var openSoundSettings: @Sendable () async -> Void = {}
        /// In the person's browser.
        var openPage: @Sendable (URL) async -> Void = { _ in }
        /// Why the voice did not work the last time it was tried.
        var voiceTrouble: @Sendable () -> VoiceTrouble? = { nil }
        /// The request that opens Calculator, as any other.
        var openCalculator: @Sendable () async -> CalculatorDemoResult = { .actionDidNotRun }
        var computer: @Sendable () async -> HardwareInfo? = { nil }
        /// Of an installed app; a build made by hand has none.
        var version: String?
        /// Provider, words, voice and language are parts the session is built with. The task ends when it is built again.
        var sessionPartsChanged: @Sendable () -> Task<Void, Never> = { Task {} }
        /// The person's yes to the notice about their Claude plan.
        var acceptsClaudeRisk: @Sendable () async -> Bool = { false }
        /// Where the Claude subscription stands: accepted, installed, signed in, ready.
        var claudeState: @Sendable () async -> ClaudeCodeSubscriptionModel.State = {
            await ClaudeCodeSubscriptionModel(consent: ClaudeCodeRiskConsent()).state()
        }
        /// Shows the risk notice again, without accepting or withdrawing anything.
        var showClaudeNotice: @Sendable () async -> Void = {}
        /// Withdraws the acceptance: the provider stops at once.
        var revokeClaudeRisk: @Sendable () async -> Void = {
            await ClaudeCodeSubscriptionModel(consent: ClaudeCodeRiskConsent()).revokeRisk()
        }
        /// One short real request through the person's Claude Code; counts toward the plan's usage limit.
        var testClaude: @Sendable (String) async -> ClaudeCodeSubscriptionModel.TestResult = { model in
            await ClaudeCodeSubscriptionModel(consent: ClaudeCodeRiskConsent()).testConnection(model: model, on: .windows)
        }
        var setSilent: @Sendable (Bool) async -> Void = { _ in }
        /// Called after "Keep voice always ready" changes so a loaded engine arms or cancels its idle unload.
        var voiceResidencyChanged: @Sendable () -> Void = {}
        /// The wake switch, phrases or tolerance changed; the new values are already saved.
        var wakeChanged: @Sendable (WakeSettings) -> Void = { _ in }
        /// Settings came to the front: permission or model may have changed outside the app.
        var refreshWake: @Sendable () -> Void = {}
        /// The voice test of the name, and what its button and accepted form do.
        var wakeTest: @Sendable () async -> WindowsWakeTestSnapshot = { .init() }
        var setWakeTesting: @Sendable (Bool) async -> Void = { _ in }
        /// Tries again what kept the listening for the name from running.
        var retryWake: @Sendable () async -> Void = {}
        var acceptWakeTestForm: @Sendable (String) async -> Void = { _ in }
        /// False when another program has it: the one before stays.
        var setShortcut: @Sendable (WindowsShortcut, _ name: String) -> Bool = { _, _ in true }
        /// How loud it is now, from 0 to 100, for the `.level` of the page. Any thread, many times a second.
        var showLevel: @Sendable (Int) -> Void = { versailles_win_settings_level(Int32($0)) }
        /// Opens a known `https://` page (such as where to create an API key) in the default browser.
        var openURL: @Sendable (URL) -> Void = { _ in }
        /// The ChatGPT sign-in page, in the person's browser. False when it did not open.
        var openSignIn: @MainActor @Sendable (URL) -> Bool = { _ in false }
        var failureLog: FailureLogStore?
        var removeTraceLogs: @Sendable () async -> Void = {}
        var reportEnvironment: @Sendable () async -> FailureReportEnvironment = {
            .current(appVersion: "dev", macModel: nil)
        }
        var reportVoice: @Sendable () async -> FailureReportVoice? = { nil }
        var reportSender: (any FailureReportSending)?
        var copyToClipboard: @Sendable (String) -> Bool = { WindowsSettings.copyText($0) }
        /// Returns `true` when saved, `false` on write failure, and `nil` when cancelled.
        var saveReportFile: @Sendable (Data) -> Bool? = { WindowsSettings.saveJSON($0) }
        /// The welcome is over: the person has passed the switch of the browsers' history.
        var setupFinished: @Sendable () -> Void = {}
        var test: @Sendable (ConfiguredProvider) async -> ProviderConnectionReport
        var testPaid: @Sendable (ConfiguredProvider) async -> ProviderConnectionReport = {
            ProviderConnectionReport(providerID: $0.id, isSuccess: false, failure: .invalidConfiguration,
                                     messagePtBR: "Teste pago não configurado.")
        }
    }

    /// What became of one thing done in the window: `elsewhere` is for another page to answer, after `shown` the window hears how things are
    /// now, and `quiet` changed nothing it shows.
    enum Taken { case elsewhere, shown, quiet }

    nonisolated(unsafe) let defaults: UserDefaults
    let languages: [String]
    let outside: Outside
    let voice: WindowsVoiceModels
    let store: ConfigurationStore
    let onboardingStore: OnboardingStateStore
    let secrets: any SecretStore
    let transport: any HTTPTransport
    /// What is done one after the other, in the order of the clicks: a button must not run ahead of the field changed before it.
    let turns: AsyncStream<@Sendable (WindowsSettings) async -> Void>.Continuation
    var welcome = false
    /// The control to take the keyboard to, once: what the person just did put it, or what it is about, somewhere else.
    var next = ""

    /// Synchronous flag read from the keyboard thread so `WindowsHoldToTalk` knows when step 6 owns the shortcut.
    private let spokenTestLock = NSLock()
    private nonisolated(unsafe) var spokenTestActive = false
    private nonisolated(unsafe) var spokenTestOwnedPress = false
    private nonisolated(unsafe) var spokenTestPressMoment: UInt64?

    // What each page remembers. What is in them is said in the file of the page.
    var provider = ProviderPageState(), hearing = VoicePageState(), shortcut = ShortcutPageState()
    var permissions = PermissionsPageState(), general = GeneralPageState(), welcomeState = WelcomePageState()
    var chatGPT = ChatGPTPageState()
    var chatGPTModel: ChatGPTSignInModel?
    var privacy = PrivacyPageState(), report = ReportPageState()

    /// True while step 6's spoken Calculator test owns the global shortcut. Safe to read on the keyboard thread.
    public nonisolated var takesTheShortcut: Bool { spokenTestLock.withLock { spokenTestActive } }

    func setSpokenTestActive(_ active: Bool) {
        spokenTestLock.withLock {
            spokenTestActive = active
            if !active {
                spokenTestOwnedPress = false
                spokenTestPressMoment = nil
            }
        }
    }

    /// Routes a shortcut press/release/cancel to step 6's spoken test when it owns the shortcut.
    /// Returns true when the spoken test handled the phase so normal invocation does not run.
    public nonisolated func takeShortcutIfSpokenTest(_ phase: ShortcutPhase, at moment: UInt64) -> Bool {
        let decision: (taken: Bool, held: Duration?) = spokenTestLock.withLock {
            switch phase {
            case .pressed:
                guard spokenTestActive else { return (false, nil) }
                spokenTestOwnedPress = true
                spokenTestPressMoment = moment
                return (true, nil)
            case .released:
                guard spokenTestOwnedPress else { return (false, nil) }
                spokenTestOwnedPress = false
                defer { spokenTestPressMoment = nil }
                guard let start = spokenTestPressMoment, moment >= start else { return (true, nil) }
                return (true, .nanoseconds(Int64(min(moment - start, UInt64(Int64.max)))))
            case .cancelled:
                guard spokenTestOwnedPress else { return (false, nil) }
                spokenTestOwnedPress = false
                spokenTestPressMoment = nil
                return (true, nil)
            }
        }
        guard decision.taken else { return false }
        turns.yield { await $0.handleSpokenShortcut(phase, held: decision.held) }
        return true
    }

    /// `settings`: a suite of its own instead of the app's, in tests.
    init(store: ConfigurationStore, secrets: any SecretStore, voice: WindowsVoiceModels, outside: Outside, settings: String? = nil,
         languages: [String] = Locale.preferredLanguages, transport: any HTTPTransport = URLSessionTransport()) {
        (self.store, self.secrets, self.voice, self.outside, self.languages, self.transport) = (store, secrets, voice, outside, languages, transport)
        let folder = store.fileURL.deletingLastPathComponent()
        self.onboardingStore = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        defaults = settings.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        let (waiting, turns) = AsyncStream<@Sendable (WindowsSettings) async -> Void>.makeStream()
        self.turns = turns
        Task { [weak self] in
            for await turn in waiting { if let self { await turn(self) } }
        }
    }

    public init(assembly: WindowsSessionAssembly, host: WindowsUIHost) {
        let permissions = WindowsPermissionsProvider()
        let transport = URLSessionTransport()
        let version = Self.installedVersion() ?? "dev"
        let endpoint = Self.configuredReportEndpoint()
        let sender: (any FailureReportSending)? = endpoint.flatMap { try? HTTPFailureReportSender(endpoint: $0) }
        let languages = Locale.preferredLanguages
        self.init(store: assembly.configurationStore, secrets: assembly.secrets, voice: assembly.voiceModels, outside: Outside(
            open: { host.openSettings($0, section: $1) },
            update: { host.updateSettings($0) },
            close: { host.closeSettings() },
            setFailureLog: { on in
                try? await assembly.failureLog.setEnabled(on)
                if !on { WindowsTrace.removeAllFiles() }
            },
            prepareSpokenTest: { await assembly.prepareSpokenTest() },
            beginSpokenTestListening: { onWords, onCancelled in
                await assembly.beginSpokenTestListening(onWords: onWords, onCancelled: onCancelled)
            },
            finishSpokenTestListening: { await assembly.finishSpokenTestListening() },
            cancelSpokenTestListening: { await assembly.cancelSpokenTestListening() },
            beginMicrophoneTest: { onLevel, onEnded in
                await assembly.beginMicrophoneTest(onLevel: onLevel, onEnded: onEnded)
            },
            stopMicrophoneTest: { await assembly.stopMicrophoneTest() },
            setTheme: { host.setTheme($0) },
            microphone: { await permissions.status(.microphone) },
            openMicrophoneSettings: { await permissions.openSystemSettings(for: .microphone) },
            openSoundSettings: { permissions.openSoundSettings() },
            openPage: { page in
                do { try await assembly.applications.open(url: page) } catch { WindowsTrace.log("settings: the page did not open: \(error)") }
            },
            voiceTrouble: { assembly.lastVoiceTrouble.trouble },
            openCalculator: { await assembly.openCalculator() },
            computer: { await WindowsHardwareProfileProvider().current() },
            version: Self.installedVersion(),
            sessionPartsChanged: { assembly.sessionPartsChanged() },
            acceptsClaudeRisk: { Self.askAboutClaudeRisk() },
            showClaudeNotice: { Self.showClaudeNotice() },
            setSilent: { await assembly.setSilentMode($0) },
            voiceResidencyChanged: { assembly.voiceResidencyChanged() },
            wakeChanged: { assembly.applyWake($0) },
            refreshWake: { Task { @MainActor in assembly.refreshWake() } },
            wakeTest: { await MainActor.run { assembly.wakeTestSnapshot() } },
            setWakeTesting: { testing in await MainActor.run { assembly.setWakeTesting(testing) } },
            retryWake: { await MainActor.run { assembly.retryWake() } },
            acceptWakeTestForm: { form in await MainActor.run { assembly.acceptWakeTestForm(form) } },
            setShortcut: {
                guard host.setShortcut($0, name: $1) else { return false }
                assembly.shortcutIs($1)
                return true
            },
            openURL: { Self.openInBrowser($0) },
            openSignIn: { SignInSystem.openBrowser($0) },
            failureLog: assembly.failureLog,
            removeTraceLogs: { WindowsTrace.removeAllFiles() },
            reportEnvironment: {
                let v = ProcessInfo.processInfo.operatingSystemVersion
                return FailureReportEnvironment(
                    appVersion: version,
                    systemName: "Windows",
                    systemVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)",
                    localeIdentifier: languages.first ?? Locale.current.identifier,
                    macModel: nil
                )
            },
            reportVoice: { await assembly.voiceForFailureReport() },
            reportSender: sender,
            setupFinished: { assembly.historySites.setupFinished() },
            test: { await ProviderConnectionTester(secretStore: assembly.secrets, transport: transport).test($0) },
            testPaid: { await ProviderConnectionTester(secretStore: assembly.secrets, transport: transport).testJevWithRealCall($0) }),
                  transport: transport)
    }

    private static func openInBrowser(_ url: URL) {
        guard url.scheme?.lowercased() == "https" else { return }
        let target = wideString(url.absoluteString)
        target.withUnsafeBufferPointer { buffer in
            _ = ShellExecuteW(nil, nil, buffer.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
        }
    }

    deinit { turns.finish() }

    /// The person's yes to using their Claude plan here, asked once, with the notice the Mac app shows. "No" is the default.
    private static func askAboutClaudeRisk() -> Bool {
        let consent = ClaudeCodeRiskConsent()
        if consent.isAccepted { return true }
        let text = ClaudeCodeRiskNotice.body() + "\n\n" + ClaudeCodeRiskNotice.question()
        let answer = MessageBoxW(nil, wideString(text), wideString(ClaudeCodeRiskNotice.title()),
                                 UINT(MB_YESNO) | UINT(MB_ICONWARNING) | UINT(MB_DEFBUTTON2) | UINT(MB_SETFOREGROUND) | UINT(MB_TOPMOST))
        guard answer == IDYES else { return false }
        consent.accept()
        return true
    }

    /// The notice again, read-only: looking at it accepts and withdraws nothing.
    private static func showClaudeNotice() {
        let text = ClaudeCodeRiskNotice.body()
        _ = MessageBoxW(nil, wideString(text), wideString(ClaudeCodeRiskNotice.title()),
                        UINT(MB_OK) | UINT(MB_ICONWARNING) | UINT(MB_SETFOREGROUND) | UINT(MB_TOPMOST))
    }

    /// What `scripts/package-windows.ps1` wrote beside the program.
    static func installedVersion(beside program: URL? = Bundle.main.executableURL) -> String? {
        guard let file = program?.deletingLastPathComponent().appendingPathComponent("version.txt"),
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads `report_url.txt` beside `version.txt`. Only clean `https://` URLs without credentials, query or fragment are accepted.
    static func configuredReportEndpoint(beside program: URL? = Bundle.main.executableURL) -> URL? {
        guard let file = program?.deletingLastPathComponent().appendingPathComponent("report_url.txt"),
              let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https" else { return nil }
        return (try? HTTPFailureReportSender(endpoint: url))?.endpoint
    }

    static func copyText(_ text: String) -> Bool {
        let units = Array(text.utf16) + [0]
        let byteCount = units.count * MemoryLayout<WCHAR>.stride
        guard OpenClipboard(nil) else { return false }
        defer { _ = CloseClipboard() }
        guard EmptyClipboard(),
              let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(byteCount)) else { return false }
        guard let dest = GlobalLock(memory) else {
            GlobalFree(memory)
            return false
        }
        units.withUnsafeBytes { dest.copyMemory(from: $0.baseAddress!, byteCount: byteCount) }
        _ = GlobalUnlock(memory)
        guard SetClipboardData(UINT(CF_UNICODETEXT), memory) != nil else {
            GlobalFree(memory)
            return false
        }
        return true
    }

    static func saveJSON(_ data: Data) -> Bool? {
        guard let raw = versailles_win_save_file("Versailles.json", "JSON", "*.json", "json") else { return nil }
        defer { versailles_win_free(raw) }
        let url = URL(fileURLWithPath: String(cString: raw))
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Records the same technical settings failures as the Mac (`FailureReportingModel.recordSettingsFailure`).
    func recordSettingsFailure(code: String) async {
        guard let log: FailureLogStore = outside.failureLog, privacy.logEnabled || defaults.bool(forKey: FailureLogStore.defaultsKey) else { return }
        try? await log.record(area: .configuration, code: code, message: "Settings operation failed")
        privacy.revision += 1
    }

    /// What is in force from the moment the app opens.
    public func start() async {
        outside.setTheme(PillThemeSettings.load(from: defaults).theme)
        startShortcut()
        await startVoice()
    }

    /// `welcome`: the first time, or asked for again.
    public nonisolated func open(welcome: Bool = false) { turns.yield { await $0.show(welcome: welcome) } }

    /// Opens the "Report a problem" view directly (for the tray menu item).
    public nonisolated func openReport() { turns.yield { await $0.showReport() } }

    /// For a notice that says what to change: at the page where it is, and with `control`, the id of a line of that page, right there.
    public nonisolated func open(section: SettingsSection, at control: String? = nil) {
        turns.yield { await $0.show(section: section, at: control) }
    }

    /// `WindowsUIAction.settingsChanged`.
    public nonisolated func heard(_ change: String) { turns.yield { await $0.take(change) } }

    func show(welcome: Bool = false, section: SettingsSection? = nil, at control: String? = nil) async {
        // While onboarding is open or has not finished, opening Settings or reopening the app stays on the setup step.
        let shouldWelcome = welcome || self.welcome || hasIncompleteOnboarding()
        report.task?.cancel()
        report.open = false
        await look()
        if shouldWelcome {
            let needsInit = !self.welcome || welcome
            self.welcome = true
            if needsInit { await beginWelcome(explicit: welcome) }
            else { await refreshWelcomeState() }
            next = control ?? ""
            outside.open(SettingsLine.encode(lines), nil)
            next = ""
            return
        }
        self.welcome = false
        next = control ?? ""
        outside.open(SettingsLine.encode(lines), section ?? pageOfTheTrouble())
        next = ""
    }

    func showReport() async {
        await stopVoiceTests()
        report.task?.cancel()
        report = ReportPageState(open: true, createdAt: Date())
        await lookAtPrivacy()
        await loadReport()
        next = ""
        outside.open(SettingsLine.encode(lines), .privacy)
    }

    /// One thing done in the window: `"id\tvalue"`.
    func take(_ change: String) async {
        // Foundation keeps what is set in memory here until it is told to write it.
        defer { defaults.synchronize() }
        let parts = change.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let (id, value) = (parts[0], parts.count > 1 ? parts[1] : "")
        switch id {
        case "window.activated":
            await look()
            if permissions.microphone != .granted, hearing.micTesting {
                await stopMicrophoneTest()
            }
            outside.refreshWake()
            if welcome { await refreshWelcomeState() }
        case "window.section":
            guard value != SettingsSection.voice.rawValue else { return }
            if await stopVoiceTests() { showChanges() }
            return
        case "window.closed": return await close()
        default:
            if report.open, id.hasPrefix("report.") {
                if id == "report.back" {
                    report.task?.cancel()
                    report.open = false
                    await show()
                    return
                }
                _ = await takeReport(id, value)
                return showChanges()
            }
            if welcome {
                switch await takeWelcome(id, value) {
                case .elsewhere: break
                case .shown: return showChanges()
                case .quiet: return
                }
            }
            for section in SettingsSection.allCases {
                switch await take(id, value, on: section) {
                case .elsewhere: continue
                case .shown: return showChanges()
                case .quiet: return
                }
            }
            return
        }
        showChanges()
    }

    /// The page of each section: what it does with a change, and what it says.
    private func take(_ id: String, _ value: String, on section: SettingsSection) async -> Taken {
        switch section {
        case .providers: await takeProviders(id, value)
        case .voice: await takeVoice(id, value)
        case .shortcut: takeShortcut(id, value)
        case .actions: takeActions(id, value)
        case .confirmations: takeConfirmations(id, value)
        case .appearance: takeAppearance(id, value)
        case .permissions: await takePermissions(id, value)
        case .privacy: await takePrivacy(id, value)
        case .general: await takeGeneral(id, value)
        }
    }

    private func page(_ section: SettingsSection) -> [SettingsLine] {
        switch section {
        case .providers: providersPage
        case .voice: voicePage
        case .shortcut: shortcutPage
        case .actions: actionsPage
        case .confirmations: confirmationsPage
        case .appearance: appearancePage
        case .permissions: permissionsPage
        case .privacy: privacyPage
        case .general: generalPage
        }
    }

    /// Every page, as the window draws them. When "Report a problem" is open, it takes the window alone, as on the Mac.
    var lines: [SettingsLine] {
        if report.open {
            return [.window(title: FailureReportStrings.reportAction(preferredLanguages: languages), at: next)] + reportPage
        }
        if welcome { return welcomeLines }
        return [.window(title: text("Configurações do Versailles", "Versailles Settings"), at: next)] + SettingsSection.allCases.flatMap(page)
    }

    /// Called by whoever changed something that the person did not just ask for in the window.
    func showChanges() {
        outside.update(SettingsLine.encode(lines))
        next = ""
    }

    /// What can change while nobody looks at the window.
    private func look() async {
        await lookAtPermissions()
        await lookAtComputer()
        await readVoice()
        await readProvider()
        await lookAtPrivacy()
        if report.open { await loadReport() }
    }

    /// What only made sense while the window was open.
    private func close() async {
        if welcome { await closeWelcome() }
        welcome = false
        report.task?.cancel()
        report.open = false
        await closeVoice()
        closeShortcut()
        await closeProviders()
    }

    func text(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: languages) }

    /// What the General page shows of the updates, as last told.
    public nonisolated func showUpdates(status: String, action: String, actionId: String, automatic: Bool, canReplace: Bool) {
        turns.yield { await $0.applyUpdates(status: status, action: action, actionId: actionId, automatic: automatic, canReplace: canReplace) }
    }

    func applyUpdates(status: String, action: String, actionId: String, automatic: Bool, canReplace: Bool) {
        general.hasUpdates = true
        general.updateStatus = status
        general.updateAction = action
        general.updateActionId = actionId
        general.automatic = automatic
        general.canReplace = canReplace
        showChanges()
    }

    /// The choice the app comes with has a mark.
    func option<Value: RawRepresentable<String>>(
        _ id: String, _ value: Value, now: Value, factory: Value, _ title: String, _ detail: String, sample: SettingsLine.Sample = .none
    ) -> SettingsLine {
        .option(id, value: value.rawValue, on: value.rawValue == now.rawValue, title: title, detail: detail,
                badge: value.rawValue == factory.rawValue ? text("Padrão", "Default") : "", sample: sample, word: sample == .none ? "" : text("Ouvindo", "Listening"))
    }
}
