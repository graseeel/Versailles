import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import WinSDK

/// What Settings asks of Windows itself, and how it is joined to the app. The pages and `WindowsSettings.swift` call no Windows function.
extension WindowsSettings {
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

    static func isScreenReaderActive() -> Bool { versailles_win_screen_reader_active() != 0 }

    static func isHeldByPerson() -> Bool { versailles_win_settings_held_by_person() != 0 }

    static func showLevel(_ level: Int) { versailles_win_settings_level(Int32(level)) }
}
