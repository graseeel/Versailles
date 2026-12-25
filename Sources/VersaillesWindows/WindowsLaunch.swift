import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import WinSDK

protocol WindowsKeyRemoving: Sendable {
    func removeAll() throws
}

/// How this start of the app was asked for, and what comes on the screen by itself.
public struct WindowsLaunch: Sendable {
    /// Nobody is looking: Windows opened the app with the session, or an update brought it back.
    static let quiet = "--quiet"
    /// From the uninstaller, when the person chose to delete their data. Only the app knows which keys are its own.
    static let forgetKeys = "--forget-keys"
    /// The place that only one Versailles has in each session of Windows. The installer waits for it to be free.
    static let place = "Local\\VersaillesWinAppSingleInstance"
    /// The one that hears it (`win_tray.cpp`).
    static let window = "VersaillesTray"

    private let arguments: [String]
    var isQuiet: Bool { arguments.contains(Self.quiet) }

    public init(arguments: [String] = CommandLine.arguments) { self.arguments = Array(arguments.dropFirst()) }

    /// Does what is not opening the app, and gives the exit code. Nil for an ordinary start.
    public func errand() -> Int32? { errand(keys: WindowsCredentialStore()) }

    func errand(keys: any WindowsKeyRemoving) -> Int32? {
        guard arguments.contains(Self.forgetKeys) else { return nil }
        // Another Versailles still has the keys in use. The uninstaller already asked it to leave.
        if Self.anotherIsOpen() {
            WindowsTrace.log("keys not deleted: Versailles is still open")
            return 1
        }
        do { try keys.removeAll() } catch {
            WindowsTrace.log("keys not deleted: \(error)")
            return 1
        }
        return 0
    }

    static func anotherIsOpen() -> Bool {
        place.withCString(encodedAs: UTF16.self) { name in
            let handle = CreateMutexW(nil, false, name)
            let taken = GetLastError() == DWORD(ERROR_ALREADY_EXISTS)
            if let handle { CloseHandle(handle) }
            return taken
        }
    }

    // MARK: - Only one

    /// The place, to be held until the process ends. Nil when another Versailles is open: it came forward instead.
    public func takePlace() -> HANDLE? {
        takePlace(named: Self.place, isOpen: { Self.window.withCString(encodedAs: UTF16.self) { FindWindowW($0, nil) } != nil },
                  comeForward: { versailles_win_ui_open_running() }, pause: { Sleep(100) })
    }

    /// One that is on its way out holds the place but has no window any more. It is waited for: opening the app right after
    /// closing it would do nothing.
    func takePlace(named name: String, isOpen: () -> Bool, comeForward: () -> Void, pause: () -> Void) -> HANDLE? {
        for _ in 0..<50 {
            let (handle, isTaken) = name.withCString(encodedAs: UTF16.self) { name in
                let handle = CreateMutexW(nil, false, name)
                return (handle, GetLastError() == DWORD(ERROR_ALREADY_EXISTS))
            }
            if !isTaken { return handle }
            CloseHandle(handle)
            if isOpen() {
                if !isQuiet { comeForward() }
                return nil
            }
            pause()
        }
        return nil
    }

    // MARK: - What comes on the screen

    enum Opening: Equatable, Sendable {
        case nothing
        /// Ready to be typed in, with the shortcut written on it. The icon by the clock starts hidden: without this,
        /// opening the app looks like nothing happened.
        case bar
        /// Nobody was ever set up to understand a request.
        case welcome
        /// The page with what keeps the app from working.
        case page(SettingsSection)
    }

    /// As the Mac app does when it opens: what is missing comes first.
    /// An unfinished `onboarding.json` always resumes at its saved step; without that file, someone who already has an enabled provider
    /// never falls back into the welcome guide on update.
    func opening(_ store: ConfigurationStore, _ secrets: any SecretStore, shortcutWorks: Bool) async -> Opening {
        if isQuiet { return .nothing }
        let opening = await Self.typing(store, secrets)
        return opening == .bar && !shortcutWorks ? .page(.shortcut) : opening
    }

    /// The bar, unless onboarding is still open or nobody could answer what is typed in it.
    private static func typing(_ store: ConfigurationStore, _ secrets: any SecretStore) async -> Opening {
        let onboardingURL = store.fileURL.deletingLastPathComponent().appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent)
        let savedOnboarding = try? OnboardingStateStore(fileURL: onboardingURL).loadIfPresent()
        // Settings writes the local-only choice in the same file, also for who never opened the welcome: nothing was left halfway there.
        if let savedOnboarding, savedOnboarding.currentStep != .completed,
           savedOnboarding.welcomeAcknowledged || savedOnboarding.currentStep != .welcome {
            return .welcome
        }
        if let savedOnboarding, savedOnboarding.currentStep == .completed, savedOnboarding.fastPathOnlyUserChoice {
            return .bar
        }
        // The page says that they cannot be read, and which file it is.
        guard let configuration = try? store.loadIfPresent() ?? ProvidersConfiguration() else { return .page(.providers) }
        // Who chose local-only is not insisted with setup on opening: simple commands work there.
        if isLocalOnly(store) { return .bar }
        let answering = configuration.providers.filter { $0.enabled && $0.functionGroup != .voice }
        if answering.isEmpty { return savedOnboarding?.currentStep == .completed ? .page(.providers) : .welcome }
        return await answering.contains(anyWithKeyIn: secrets) ? .bar : .page(.providers)
    }

    public func show(_ host: WindowsUIHost, _ settings: WindowsSettings, _ assembly: WindowsSessionAssembly) async {
        Self.show(await opening(assembly.configurationStore, assembly.secrets, shortcutWorks: await settings.shortcutWorks), host, settings)
    }

    /// Asked for with the mouse: here the shortcut does not matter.
    public static func type(_ host: WindowsUIHost, _ settings: WindowsSettings, _ assembly: WindowsSessionAssembly) async {
        show(await typing(assembly.configurationStore, assembly.secrets), host, settings)
    }

    /// The choice beside the configuration, read the same way settings and the session read it.
    private static func isLocalOnly(_ store: ConfigurationStore) -> Bool {
        let folder = store.fileURL.deletingLastPathComponent()
        let welcome = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        return (try? LocalOnlyChoice.isOn(in: welcome)) == true
    }

    private static func show(_ opening: Opening, _ host: WindowsUIHost, _ settings: WindowsSettings) {
        switch opening {
        case .nothing: break
        case .bar: host.showInvocation(focusVoice: false)
        case .welcome: settings.open(welcome: true)
        case let .page(section): settings.open(section: section)
        }
    }
}

private extension [ConfiguredProvider] {
    /// One without a key of its own needs none: it is on this computer or is another program.
    func contains(anyWithKeyIn secrets: any SecretStore) async -> Bool {
        for entry in self {
            guard let ref = entry.secretRef else { return true }
            if (try? await secrets.secret(for: ref)) ?? nil != nil { return true }
        }
        return false
    }
}
