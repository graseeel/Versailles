import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

/// What comes on the screen when the app opens, and what the installer asks of it.
@Suite struct WindowsLaunchTests {
    private static let answering = ConfiguredProvider.quebraGalho(priority: 85)
    private static let voice = ConfiguredProvider.openAISpeechToText(enabled: true)

    private func launch(_ arguments: String...) -> WindowsLaunch { WindowsLaunch(arguments: ["Versailles.exe"] + arguments) }

    private func opening(_ launch: WindowsLaunch, _ saved: [ConfiguredProvider]?, key: Bool = true, shortcutWorks: Bool = true) async throws -> WindowsLaunch.Opening {
        let bench = try Bench(saved: saved)
        defer { bench.end() }
        if key, let ref = saved?.first?.secretRef { try await bench.secrets.setSecret(Secret("inventada"), for: ref) }
        return await launch.opening(bench.store, bench.secrets, shortcutWorks: shortcutWorks)
    }

    /// Set up, it opened with nothing on the screen: only an icon by the clock, which Windows keeps hidden.
    @Test func openedByThePersonItShowsTheBar() async throws {
        #expect(try await opening(launch(), [Self.answering]) == .bar)
        // One that runs in another program has no key here.
        #expect(try await opening(launch(), [.claudeCodeSubscription(model: "sonnet", priority: 85)]) == .bar)
    }

    @Test func openedByWindowsOrByAnUpdateItShowsNothing() async throws {
        #expect(try await opening(launch("--quiet"), [Self.answering]) == .nothing)
        #expect(try await opening(launch("--quiet"), nil) == .nothing)
    }

    @Test func whatIsMissingComesFirst() async throws {
        var off = Self.answering
        off.enabled = false
        for saved in [nil, [], [off], [Self.voice]] { #expect(try await opening(launch(), saved) == .welcome) }
        // It counted as set up without a key, and nothing said that one was missing.
        #expect(try await opening(launch(), [Self.answering], key: false) == .page(.providers))
        #expect(try await opening(launch(), [Self.answering], shortcutWorks: false) == .page(.shortcut))
    }

    @Test func whoChoseLocalOnlyIsNotInsistedWithSetup() async throws {
        let bench = try Bench()
        defer { bench.end() }
        try LocalOnlyChoice.set(true, in: await bench.settings.onboardingStore)
        #expect(await launch().opening(bench.store, bench.secrets, shortcutWorks: true) == .bar)
        try LocalOnlyChoice.set(false, in: await bench.settings.onboardingStore)
        #expect(await launch().opening(bench.store, bench.secrets, shortcutWorks: true) == .welcome)
    }

    /// Saving a key in Settings writes the choice too, and the welcome came back to who was already set up.
    @Test func whoSetItUpInSettingsIsNotSentToTheWelcome() async throws {
        let bench = try Bench(saved: [Self.answering])
        defer { bench.end() }
        try await bench.secrets.setSecret(Secret("inventada"), for: try #require(Self.answering.secretRef))
        try LocalOnlyChoice.set(false, in: await bench.settings.onboardingStore)
        #expect(await launch().opening(bench.store, bench.secrets, shortcutWorks: true) == .bar)
    }

    @Test func settingsThatCannotBeReadAreShown() async throws {
        let bench = try Bench(saved: [Self.answering])
        defer { bench.end() }
        try Data("{".utf8).write(to: bench.store.fileURL)
        #expect(await launch().opening(bench.store, bench.secrets, shortcutWorks: true) == .page(.providers))
    }

    @Test func unfinishedOnboardingResumesAndLocalModeOpensTheBar() async throws {
        // 1. Unfinished onboarding.json resumes at welcome even when a provider was already saved.
        let bench1 = try Bench(saved: [Self.answering])
        defer { bench1.end() }
        try await bench1.secrets.setSecret(Secret("inventada"), for: try #require(Self.answering.secretRef))
        let store1 = OnboardingStateStore(fileURL: bench1.store.fileURL.deletingLastPathComponent().appendingPathComponent("onboarding.json"))
        try store1.save(OnboardingState(currentStep: .providers, welcomeAcknowledged: true))
        #expect(await launch().opening(bench1.store, bench1.secrets, shortcutWorks: true) == .welcome)

        // 2. Completed onboarding in local-only mode opens the bar (never welcome or providers).
        let bench2 = try Bench(saved: [])
        defer { bench2.end() }
        let store2 = OnboardingStateStore(fileURL: bench2.store.fileURL.deletingLastPathComponent().appendingPathComponent("onboarding.json"))
        try store2.save(OnboardingState(
            currentStep: .completed,
            completedSteps: [.welcome, .permissions, .shortcutAndDemo, .completed],
            skippedSteps: [.voice, .providers],
            welcomeAcknowledged: true,
            fastPathOnlyMode: true,
            fastPathOnlyUserChoice: true,
            demoCompleted: true
        ))
        #expect(await launch().opening(bench2.store, bench2.secrets, shortcutWorks: true) == .bar)
        #expect(await launch().opening(bench2.store, bench2.secrets, shortcutWorks: false) == .page(.shortcut))
    }

    /// Another program took the shortcut of the person: the one of the factory in its place is not one they know.
    @Test func aShortcutThatWasTakenCountsAsMissing() async throws {
        let mine = WindowsShortcut.factory[0].text, taken = "3,89"
        for (saved, works) in [(nil, true), (mine, true), (taken, false)] as [(String?, Bool)] {
            let bench = try Bench { $0.setShortcut = { shortcut, _ in shortcut.text != taken } }
            defer { bench.end() }
            if let saved { bench.defaults.set(saved, forKey: WindowsShortcut.defaultsKey) }
            await bench.settings.start()
            #expect(await bench.settings.shortcutWorks == works, "\(saved ?? "-")")
        }
    }

    // MARK: Only one

    private let name = "Local\\VersaillesTest-\(UUID().uuidString)"

    /// Opened right after it was closed, the app did not come: the one on its way out still had the place.
    @Test func theOneThatIsLeavingIsWaitedFor() throws {
        let old = try #require(launch().takePlace(named: name, isOpen: { false }, comeForward: {}, pause: {}))
        var pauses = 0
        let new = launch().takePlace(named: name, isOpen: { false }, comeForward: { Issue.record("nobody is open") }, pause: {
            pauses += 1
            if pauses == 3 { CloseHandle(old) }
        })
        #expect(new != nil && pauses == 3)
        CloseHandle(new)
    }

    @Test func aSecondOneMakesTheFirstComeForwardUnlessNobodyAsked() throws {
        let first = try #require(launch().takePlace(named: name, isOpen: { false }, comeForward: {}, pause: {}))
        defer { CloseHandle(first) }
        var came = 0
        for launch in [launch("--quiet"), launch()] {
            #expect(launch.takePlace(named: name, isOpen: { true }, comeForward: { came += 1 }, pause: { Issue.record("it is open") }) == nil)
        }
        #expect(came == 1)
    }

    // MARK: What the installer asks

    /// They stayed in Windows after the app was gone, and nothing said so.
    @Test func itsKeysGoAndTheOnesOfOthersStay() async throws {
        let mine = WindowsCredentialStore(service: "dev.versailles.test.\(UUID().uuidString)"), others = WindowsCredentialStore(service: mine.service + "x")
        let names = ["provider.a.apiKey", "provider.chatgpt.session"].map(SecretRef.init(name:))
        for ref in names { try await mine.setSecret(Secret("inventada"), for: ref) }
        try await others.setSecret(Secret("inventada"), for: names[0])
        #expect(launch().errand(keys: mine) == nil)
        #expect(try await mine.secret(for: names[0]) != nil)
        // The second time there is none.
        for _ in 0..<2 { #expect(launch("--forget-keys").errand(keys: mine) == 0) }
        for ref in names { #expect(try await mine.secret(for: ref) == nil) }
        #expect(try await others.secret(for: names[0]) != nil)
        try others.removeAll()
    }

    /// While the app is open the keys stay: another program must not empty them from outside.
    @Test func keysStayWhileVersaillesIsOpen() throws {
        final class Keys: WindowsKeyRemoving, @unchecked Sendable {
            var removals = 0
            func removeAll() throws { removals += 1 }
        }
        let mine = Keys()
        let held = try #require(launch().takePlace())
        #expect(launch("--forget-keys").errand(keys: mine) == 1)
        #expect(mine.removals == 0)
        CloseHandle(held)
        #expect(launch("--forget-keys").errand(keys: mine) == 0)
        #expect(mine.removals == 1)
    }

    /// It knows the app only by these.
    @Test func theInstallerUsesTheSameNames() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: project.appendingPathComponent("scripts/installer.iss"), encoding: .utf8)
        #expect(script.contains("RunningMutex = '\(WindowsLaunch.place)';"))
        #expect(script.contains("RunningWindow = '\(WindowsLaunch.window)';"))
        #expect(script.contains("RegisterWindowMessage('Versailles.Close')"))
        #expect(script.contains("\"\"{app}\\{#MyAppExeName}\"\" \(WindowsLaunch.quiet)\""))
        #expect(script.contains("'\(WindowsLaunch.forgetKeys)'"))
        // What it deletes when the person says so.
        let data = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOCALAPPDATA"])).appendingPathComponent("Versailles")
        for folder in [WindowsVoiceModels().root, ConfigurationStore.defaultURL.deletingLastPathComponent()] {
            #expect(folder?.standardizedFileURL.path == data.standardizedFileURL.path)
        }
        #expect(script.contains("{localappdata}\\{#MyAppName}'") && script.contains("#define MyAppName \"Versailles\""))
    }

    /// Older than this, the program does not open: what it imports is not there. Windows 11 on ARM runs it emulated.
    @Test func theInstallerRefusesAComputerThatCannotRunTheApp() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: project.appendingPathComponent("scripts/installer.iss"), encoding: .utf8)
        #expect(script.contains("#define MyMinVersion \"10.0.16299\""))
        #expect(script.contains("MinVersion={#MyMinVersion}"))
        #expect(script.contains("#define MyArchitectures \"x64compatible\""))
        for language in ["brazilianportuguese", "english"] {
            // The one Inno Setup shows, whether the version or the processor is what is wrong.
            let said = script.split(separator: "\n").first { $0.hasPrefix("\(language).WindowsVersionNotSupported=") }
            #expect(said?.contains("1709") == true && said?.contains("ARM") == true)
        }
    }

    @Test func theInstallerGoesStraightToInstallAndKeepsTheLicenseInTheApp() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: project.appendingPathComponent("scripts/installer.iss"), encoding: .utf8)
        #expect(!script.contains("LicenseFile="))
        #expect(script.contains("PageID = wpWelcome"))
        #expect(script.contains("PageID = wpLicense"))
        #expect(script.contains("PageID = wpSelectDir"))
        #expect(script.contains("PageID = wpSelectProgramGroup"))
        #expect(script.contains("PageID = wpSelectTasks"))
        #expect(script.contains("DefaultDirName={localappdata}\\Programs\\{#MyAppName}"))
        #expect(script.contains("Name: \"{autoprograms}\\{#MyAppName}\""))
        let package = try String(contentsOf: project.appendingPathComponent("scripts/package-windows.ps1"), encoding: .utf8)
        #expect(package.contains("Copy-Item (Join-Path $RepoRoot \"LICENSE\") (Join-Path $StageDir \"LICENSE\") -Force"))
    }
}
