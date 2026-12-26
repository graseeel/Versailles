import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import CWinNative

/// Application launching/activation on Windows.
///
/// `open(application:)` accepts a display/executable *name only* — never a
/// command line. Names with shell metacharacters are refused, and the name
/// must resolve through the installed-app catalog (the apps of the Store,
/// registry `App Paths`, then Start Menu shortcuts); only what it resolves
/// to is launched, with no appended parameters. URLs are restricted to http/https/mailto: the
/// gate's scheme policy was written for macOS handlers, and Windows notably
/// offers `file:`, `ms-msdt:` and friends to ShellExecute.
public final class WindowsApplicationController: ApplicationController, @unchecked Sendable {
    /// A catalog-resolved application, ready to launch without arguments.
    public struct ResolvedApplication: Sendable {
        public var path: String
        public var displayName: String
        public var isShortcut: Bool
        /// Of an app that came in a package: the only way to open it. `path` still says which program runs.
        public var storeID: String?
    }

    private let lock = NSLock()
    private var cachedCatalog: [String: ResolvedApplication]?

    public init() {}

    /// The spoken names that are the same here. The Mac's own apps ("ajustes" is com.apple.systempreferences there) are
    /// known here by the names in `knownApplications`, and an alias of an app that is not installed would hide them.
    /// Over them, the customary names of Windows ("finder" is the Explorer, reminders are Microsoft To Do), which the
    /// common code also reads (`FastPathConfig.windowsAppAliases`): one table, by system.
    static let aliases: [String: String] = {
        var aliases = AppNameMatcher.defaultAliases.filter { !$0.value.hasPrefix("com.apple.") }
        for (name, canonical) in FastPathConfig.windowsAppAliases { aliases[name] = canonical }
        return aliases
    }()

    /// Resolves a bare application name to its installed path, or nil when
    /// the name is not a plain catalogued application name. A full path to an
    /// existing `.exe`/`.lnk` is accepted as-is: the FastPath hands us the
    /// installed app's `bundleID`, which on Windows is its path.
    public func resolveApplication(_ name: String) -> ResolvedApplication? {
        let trimmed = applicationPath(ofIdentity: name.trimmingCharacters(in: .whitespacesAndNewlines))
        let loweredPath = trimmed.lowercased()
        if let app = catalog().values.first(where: { $0.storeID != nil && $0.path.lowercased() == loweredPath }) { return app }
        if (loweredPath.hasSuffix(".exe") || loweredPath.hasSuffix(".lnk")),
           FileManager.default.fileExists(atPath: trimmed) {
            return ResolvedApplication(
                path: trimmed,
                displayName: executableStem(ofPath: trimmed),
                isShortcut: loweredPath.hasSuffix(".lnk")
            )
        }
        guard Self.isPlainApplicationName(trimmed) else { return nil }
        let catalog = self.catalog()
        let lowered = trimmed.lowercased()
        let candidates = [lowered, lowered.hasSuffix(".exe") ? lowered : lowered + ".exe"]
        for candidate in candidates {
            if let hit = catalog[candidate] { return hit }
        }
        return nil
    }

    /// The person's folders the grammar opens by name, by the shell's own names for them: the one table of the common
    /// code (`FastPathConfig.windowsSystemFolders`).
    static let systemFolders: [String: String] = FastPathConfig.windowsSystemFolders

    /// Brings forward the window `application` already has, the one used last; opens it only when it has none. Another window of the
    /// same program would hide the one with the person's work, and "fecha o Bloco de Notas" would close the new one.
    public func open(application: String) async throws -> AppRef {
        try Task.checkCancellation()
        if Self.systemFolders.values.contains(application) {
            let before = Set(Self.foldersOpen().map { handleValue($0.handle) })
            Self.letWhatOpensComeForward()
            try shellExecute(application)
            // The Explorer may show each folder from a process of its own.
            if let window = await Self.awaitFolder(besides: before) { return window.appRef }
            var pid: DWORD = 0
            if let shell = GetShellWindow() { _ = GetWindowThreadProcessId(shell, &pid) }
            return processAppRef(pid: Int32(bitPattern: pid), fallbackName: "explorer")
        }
        if FastPathConfig.windowsSettingsPages.values.contains(application) { return try await open(settingsPage: application) }
        guard let resolved = resolveApplication(application) else {
            throw VersaillesError.invalidInput(ApplicationOpenFailure.notFoundReason(application))
        }
        if let window = Self.openWindow(of: resolved) {
            guard await Self.bringForward(window.handle) else {
                throw VersaillesError.providerUnavailable(
                    ApplicationOpenFailure.launchFailedReason(resolved.displayName, detail: "Windows kept its window behind"))
            }
            return Self.reference(to: resolved, pid: window.pid)
        }
        let before = Set(applicationWindows().map { handleValue($0.handle) })
        let pid: Int32
        do {
            pid = try launch(resolved)
        } catch let VersaillesError.system(operation, code) {
            throw VersaillesError.providerUnavailable(
                ApplicationOpenFailure.launchFailedReason(resolved.displayName, detail: "\(operation) \(code)"))
        }
        return Self.reference(to: resolved, pid: await Self.awaitWindow(of: resolved, launched: pid, besides: before) ?? pid)
    }

    /// A page of the Settings. Windows says nothing when it has no such page (Wi-Fi, on a computer without it): the window stays as it was.
    /// So a page has opened when the heading changes. When it does not, that page may be the one already there: seen from another, it changes.
    func open(settingsPage page: String) async throws -> AppRef {
        guard let settings = resolveApplication("Settings") else {
            throw VersaillesError.invalidInput(ApplicationOpenFailure.notFoundReason("Settings"))
        }
        func failure(_ detail: String) -> VersaillesError {
            .providerUnavailable(ApplicationOpenFailure.launchFailedReason(settings.displayName, detail: detail))
        }
        do {
            // shortcut: with no heading to read, the page is only asked for.
            if !Self.settingsHaveHeading {
                Self.letWhatOpensComeForward()
                try shellExecute(page)
            } else {
                var hasOpened = false
                if Self.heading(of: settings) != nil { hasOpened = try await changesHeading(of: settings, to: page) }
                if !hasOpened {
                    let network = "ms-settings:network-status"
                    _ = try await changesHeading(of: settings, to: page == network ? "ms-settings:display" : network)
                    hasOpened = try await changesHeading(of: settings, to: page)
                }
                guard hasOpened else { throw failure("Windows did not show \(page)") }
            }
        } catch let VersaillesError.system(operation, code) {
            throw failure("\(operation) \(code)")
        }
        guard let pid = await Self.awaitWindow(of: settings, launched: 0, besides: []) else { throw failure("no window") }
        return Self.reference(to: settings, pid: pid)
    }

    /// Since Windows 11 (build 22000). Windows 10 and Server 2022 have the Settings of before.
    static let settingsHaveHeading = ProcessInfo.processInfo.operatingSystemVersion.patchVersion >= 22000

    private static func heading(of settings: ResolvedApplication) -> String? {
        openWindow(of: settings).flatMap { WindowsAccessibilityReader.settingsHeading(in: $0.handle) }
    }

    /// Whether another heading comes, and stays, after `page` is asked for.
    private func changesHeading(of settings: ResolvedApplication, to page: String) async throws -> Bool {
        let before = Self.heading(of: settings)
        Self.letWhatOpensComeForward()
        try shellExecute(page)
        let started = ContinuousClock.now
        var last: String?
        while ContinuousClock.now - started < .seconds(3) {
            try await Task.sleep(for: .milliseconds(100))
            let now = Self.heading(of: settings)
            if let now, now != before, now == last { return true }
            last = now
        }
        return false
    }

    private static func foldersOpen() -> [WindowInfo] { applicationWindows().filter { windowClass($0.handle) == "CabinetWClass" } }

    /// The window of the folder that was just opened, in front. One that was open already comes forward by itself, with no new window: the one in
    /// front is it, after the time a new one takes.
    private static func awaitFolder(besides before: Set<Int>) async -> WindowInfo? {
        let started = ContinuousClock.now
        while !Task.isCancelled, ContinuousClock.now - started < .seconds(2) {
            try? await Task.sleep(for: .milliseconds(30))
            let open = foldersOpen()
            if let window = open.first(where: { !before.contains(handleValue($0.handle)) }) {
                _ = await bringForward(window.handle)
                return window
            }
            if ContinuousClock.now - started > .milliseconds(800), let window = open.first(where: \.isForeground) { return window }
        }
        return nil
    }

    /// The process that shows the window says who it is: what opened may only be a launcher of it.
    private static func reference(to app: ResolvedApplication, pid: Int32) -> AppRef {
        AppRef(bundleID: processExecutablePath(pid: pid).map(applicationIdentity(ofPath:)) ?? applicationIdentity(ofPath: app.path),
               name: app.displayName, pid: pid)
    }

    public func open(url: URL) async throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Windows: \(url.scheme ?? "none")")
        }
        Self.letWhatOpensComeForward()
        try shellExecute(url.absoluteString)
    }

    /// Opens `url` inside `application` when it resolves to a known browser
    /// executable and the URL is safe to embed in a command line; otherwise
    /// falls back to the default handler.
    public func open(url: URL, with application: AppRef) async throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Windows: \(url.scheme ?? "none")")
        }
        Self.letWhatOpensComeForward()
        if let browserPath = browserExecutablePath(for: application), Self.isSafeCommandLineURL(url) {
            try launchWithURL(browserPath, url: url.absoluteString)
            return
        }
        try shellExecute(url.absoluteString)
    }

    /// The system's default web browser: the app that opens an https address.
    @Sendable func defaultBrowser() -> FastPathApplication? {
        program(opening: "https").flatMap { KnownApplications.isBrowser($0.bundleID) ? $0 : nil }
    }

    /// The one the person chose for e-mail: it opens a mailto address. None of their messages or accounts is read.
    @Sendable func defaultMail() -> FastPathApplication? {
        // With none chosen, Windows answers with the window that asks which one.
        program(opening: "mailto").flatMap { ["openwith", "launchwinapp"].contains(executableStem(ofPath: $0.bundleID).lowercased()) ? nil : $0 }
    }

    private func program(opening scheme: String) -> FastPathApplication? {
        guard let found = nativeString(versailles_win_default_program(scheme)) else { return nil }
        let app = found.contains("!") ? catalog().values.first { $0.storeID == found }
            : ResolvedApplication(path: found, displayName: Self.knownApplications[executableStem(ofPath: found).lowercased()]?.0
                ?? executableStem(ofPath: found), isShortcut: false)
        return app.map { FastPathApplication(displayName: $0.displayName, bundleID: applicationIdentity(ofPath: $0.path)) }
    }

    /// Identifiers of the applications with a window open.
    static func openIdentities() -> Set<String> {
        Set(Set(applicationWindows().map(\.pid)).compactMap { processAppRef(pid: $0).bundleID })
    }

    @Sendable static func isRunning(bundleID: String) -> Bool? {
        let path = applicationPath(ofIdentity: bundleID), store = "shell:appsfolder\\"
        return openWindow(of: ResolvedApplication(
            path: path, displayName: executableStem(ofPath: path), isShortcut: path.lowercased().hasSuffix(".lnk"),
            storeID: path.lowercased().hasPrefix(store) ? String(path.dropFirst(store.count)) : nil)) != nil
    }

    /// The window `app` has open. Of several, the one used last, and a minimized one only when there is no other.
    static func openWindow(of app: ResolvedApplication) -> WindowInfo? {
        let id = app.storeID ?? (app.isShortcut ? nativeString(versailles_win_shortcut_app_id(app.path)) : nil)
        var programs: [Int32: String] = [:]
        let windows = applicationWindows().map { window -> (window: WindowInfo, likeness: Int) in
            let program = programs[window.pid] ?? processExecutablePath(pid: window.pid) ?? ""
            programs[window.pid] = program
            return (window, likeness(of: program, windowID: window.appID, to: app, id: id))
        }
        guard let best = windows.map({ $0.likeness }).max(), best > 0 else { return nil }
        let own = windows.filter { $0.likeness == best }.map { $0.window }
        return own.first { !IsIconic($0.handle) } ?? own.first
    }

    /// How sure it is that a window of `program` is of `app`: 0 when it is of another. `windowID` and `id` are the names the taskbar
    /// groups them by. What the catalog opens may be a launcher, a shortcut or an older copy of the program that runs.
    static func likeness(of program: String, windowID: String?, to app: ResolvedApplication, id: String?) -> Int {
        if let windowID, let id, windowID.caseInsensitiveCompare(id) == .orderedSame { return 4 }
        // A page installed as an app is a window of its browser with a name of its own.
        if let windowID, windowID.contains("_crx_") { return 0 }
        if program.caseInsensitiveCompare(app.path) == .orderedSame { return 3 }
        let (running, asked) = (executableStem(ofPath: program).lowercased(), executableStem(ofPath: app.path).lowercased())
        if !running.isEmpty, running == asked { return 2 }
        guard let known = knownApplications[running] else { return app.isShortcut && !running.isEmpty && running == app.displayName.lowercased() ? 1 : 0 }
        // calc.exe only opens the calculator that took its place. And a shortcut may have only its name to go by: the one of Edge
        // opens more than the program, and the one of the Explorer names none.
        return known.0 == knownApplications[asked]?.0
            || app.isShortcut && (known.1 + [known.0]).contains { $0.caseInsensitiveCompare(app.displayName) == .orderedSame } ? 1 : 0
    }

    /// Resolves the AppRef to a browser .exe path. `bundleID` identifies its
    /// executable; other AppRefs resolve through the catalog by name.
    private func browserExecutablePath(for app: AppRef) -> String? {
        func isBrowserPath(_ path: String) -> Bool {
            path.lowercased().hasSuffix(".exe") && KnownApplications.isBrowser(path)
        }
        if let path = app.bundleID.map(applicationPath(ofIdentity:)), isBrowserPath(path) {
            return path
        }
        for candidate in [app.name, app.bundleID].compactMap({ $0 }) {
            if let resolved = resolveApplication(candidate), isBrowserPath(resolved.path) {
                return resolved.path
            }
        }
        return nil
    }

    /// A URL safe to place inside a quoted command-line argument: no double
    /// quotes and no control characters.
    private static func isSafeCommandLineURL(_ url: URL) -> Bool {
        let text = url.absoluteString
        return !text.contains("\"")
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Launches `exePath` with the URL as its single argument via
    /// CreateProcessW; browsers accept `"<url>"` on the command line.
    private func launchWithURL(_ exePath: String, url: String) throws {
        var commandLine = wideString("\"\(exePath)\" \"\(url)\"")
        var startupInfo = STARTUPINFOW()
        startupInfo.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var processInfo = PROCESS_INFORMATION()
        let created = commandLine.withUnsafeMutableBufferPointer { buffer in
            CreateProcessW(nil, buffer.baseAddress, nil, nil, false, 0, nil, nil, &startupInfo, &processInfo)
        }
        guard created else {
            throw VersaillesError.system(operation: "openURL.withApplication", code: lastWin32Error())
        }
        if let thread = processInfo.hThread { _ = CloseHandle(thread) }
        if let process = processInfo.hProcess { _ = CloseHandle(process) }
    }

    public func activate(_ app: AppRef) async throws {
        try Task.checkCancellation()
        let windows = applicationWindows()
        let own = windows.contains { $0.pid == app.pid } ? windows.filter { $0.pid == app.pid }
            : windows.filter { app.bundleID != nil && $0.appRef.bundleID == app.bundleID }
        guard let window = own.first(where: { !IsIconic($0.handle) }) ?? own.first ?? largestVisibleWindow(pid: app.pid) else {
            throw VersaillesError.invalidInput("Application is not running: \(app.name)")
        }
        guard await Self.bringForward(window.handle) else {
            throw VersaillesError.providerUnavailable("Failed to activate application: \(app.name)")
        }
    }

    /// As a click on it in the taskbar. False when Windows keeps it behind.
    static func bringForward(_ window: HWND) async -> Bool {
        if IsIconic(window) { _ = ShowWindowAsync(window, SW_RESTORE) }
        for isSecondTry in [false, true] {
            if isSecondTry { takeTheTurn() }
            // A question the window opened is what gets the keys.
            guard SetForegroundWindow(GetLastActivePopup(window) ?? window) || isSecondTry else { continue }
            // A minimized one has the keys at once, and shows itself only when its program gets to it.
            for _ in 0..<25 {
                if !IsIconic(window), let front = GetForegroundWindow(),
                   GetAncestor(front, UINT(GA_ROOTOWNER)) == GetAncestor(window, UINT(GA_ROOTOWNER)) { return true }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        return false
    }

    /// Windows lets a program change the window in front only while the last event of the mouse or of the keyboard was for it, and
    /// since the person asked they may have clicked elsewhere. This is such an event, of a mouse that does not move.
    private static func takeTheTurn() {
        var nothing = INPUT()
        nothing.type = DWORD(INPUT_MOUSE)
        nothing.mi.dwExtraInfo = ULONG_PTR(truncatingIfNeeded: WindowsInputDriver.defaultAgentTag)
        _ = SendInput(1, &nothing, Int32(MemoryLayout<INPUT>.size))
    }

    /// The right to be in front, passed on to the program about to open. Without it, it opens behind and only blinks in the taskbar.
    private static func letWhatOpensComeForward() {
        let anyone = DWORD.max
        if !AllowSetForegroundWindow(anyone) {
            takeTheTurn()
            _ = AllowSetForegroundWindow(anyone)
        }
    }

    public func runningApplications() async throws -> [AppRef] {
        var seen: Set<Int32> = []
        return applicationWindows().filter { $0.pid > 0 && seen.insert($0.pid).inserted }.map(\.appRef)
    }

    /// exe-stem -> (displayName, alternateNames) for known Windows apps.
    private static let knownApplications: [String: (String, [String])] = [
        "notepad": ("Notepad", ["Bloco de Notas"]),
        "calc": ("Calculator", ["Calculadora"]),
        "win32calc": ("Calculator", ["Calculadora"]),
        "calculator": ("Calculator", ["Calculadora"]),
        "calculatorapp": ("Calculator", ["Calculadora", "calc", "calc.exe"]),
        "mspaint": ("Paint", ["Microsoft Paint"]),
        "paint": ("Paint", []),
        "explorer": ("File Explorer", ["Explorer", "Explorador de Arquivos", "Explorador", "Finder"]),
        "cmd": ("Command Prompt", ["Prompt de Comando"]),
        "powershell": ("Windows PowerShell", ["PowerShell"]),
        "pwsh": ("PowerShell", []),
        "regedit": ("Registry Editor", ["Editor do Registro"]),
        "taskmgr": ("Task Manager", ["Gerenciador de Tarefas"]),
        // "System Settings" and "Mail" are the names the grammar gives to every way of asking for them.
        "systemsettings": ("Settings", ["System Settings", "Ajustes", "Definições", "Configurações", "Definições do Windows", "Configurações do Windows"]),
        "olk": ("Outlook", ["Mail", "Outlook Novo", "New Outlook", "Calendário", "Calendar"]),
        "outlook": ("Outlook", ["Mail", "Outlook Clássico", "Outlook Classic", "Calendário", "Calendar"]),
        "todo": ("Microsoft To Do", ["To Do", "Lembretes", "Tarefas", "Tasks"]),
        "microsoft.notes": ("Sticky Notes", ["Notas Autoadesivas", "Sticky Notes"]),
        "stickynotes": ("Sticky Notes", ["Notas Autoadesivas", "Sticky Notes"]),
        "ms-teams": ("Microsoft Teams", ["Teams", "Microsoft Teams"]),
        "microsoft.teams": ("Microsoft Teams", ["Teams", "Microsoft Teams"]),
        "phoneexperiencehost": ("Phone Link", ["Vincular ao Celular", "Phone Link", "Seu Telefone", "Your Phone"]),
        "soundrecorder": ("Sound Recorder", ["Gravador de Som", "Gravador de Voz", "Sound Recorder", "Voice Recorder"]),
        "sechealthui": ("Windows Security", ["Segurança do Windows", "Windows Security"]),
        "photos": ("Photos", ["Fotos", "Photos"]),
        "microsoft.photos": ("Photos", ["Fotos", "Photos"]),
        "microsoft.media.player": ("Media Player", ["Media Player", "Música", "Music", "Microsoft Media Player", "Windows Media Player"]),
        "spotify": ("Spotify", []),
        "vlc": ("VLC media player", ["VLC"]),
        "wmplayer": ("Windows Media Player", ["Media Player Legado", "Legacy Media Player"]),
        "applemusic": ("Apple Music", ["Apple Music"]),
        "itunes": ("iTunes", []),
        "deezer": ("Deezer", []),
        "tidal": ("TIDAL", ["Tidal"]),
        "evernote": ("Evernote", []),
        "notion": ("Notion", []),
        "obsidian": ("Obsidian", []),
        "soffice": ("LibreOffice", ["LibreOffice"]),
        // Of the Office. The grammar's aliases ("word") lead to the names on the Mac, which here are only the other name.
        "winword": ("Word", ["Microsoft Word"]),
        "excel": ("Excel", ["Microsoft Excel"]),
        "powerpnt": ("PowerPoint", ["Microsoft PowerPoint"]),
        "onenote": ("OneNote", ["Microsoft OneNote"]),
        "windowsterminal": ("Terminal", ["Windows Terminal", "Terminal do Windows"]),
        "windowscamera": ("Camera", ["Câmera"]),
        "time": ("Clock", ["Relógio"]),
        "snippingtool": ("Snipping Tool", ["Ferramenta de Captura"]),
        "winstore.app": ("Microsoft Store", ["Loja da Microsoft", "Loja"]),
        "msedge": ("Microsoft Edge", ["Edge"]),
        "chrome": ("Google Chrome", ["Chrome"]),
        "firefox": ("Mozilla Firefox", ["Firefox"]),
        "brave": ("Brave", ["Brave Browser"]),
        "opera": ("Opera", []),
        "vivaldi": ("Vivaldi", []),
        "arc": ("Arc", []),
    ]

    /// Deduplicated installed apps for `InstalledAppsCatalog` and
    /// `FastPathEngine`: every catalog entry becomes an `InstalledApp`,
    /// with well-known Windows apps getting canonical display names and
    /// localized alternate names.
    public func installedApplications() -> [InstalledApp] {
        Self.installedApplications(in: catalog())
    }

    static func installedApplications(in catalog: [String: ResolvedApplication]) -> [InstalledApp] {
        // More than one name may lead to the same program. The one to show is what Windows calls an app of the Store, then the
        // name in the Start menu, and only then the name of the file: not the first a dictionary tells, another each time.
        let named = catalog.values.map { app in
            (app.storeID != nil ? 0 : app.displayName == executableStem(ofPath: app.path) ? 2 : 1, app)
        }.sorted { ($0.0, $0.1.displayName) < ($1.0, $1.1.displayName) }
        var byPath: [String: InstalledApp] = [:]
        for (_, resolved) in named {
            let path = resolved.path
            let lowered = path.lowercased()
            guard lowered.hasSuffix(".exe") || lowered.hasSuffix(".lnk") || resolved.storeID != nil else { continue }
            let entry = Self.knownApplications[executableStem(ofPath: path).lowercased()]
            // What Windows calls an app of the Store is in the person's language: it is the name to show.
            let displayName = resolved.storeID != nil ? resolved.displayName : entry?.0 ?? resolved.displayName
            // The exe file name itself ("calc.exe") is an alternate name so
            // spoken aliases that resolve to exe names still match.
            var alternates = Set(entry?.1 ?? [])
            alternates.insert((path as NSString).lastPathComponent)
            if let name = entry?.0, name != displayName { alternates.insert(name) }
            let identity = applicationIdentity(ofPath: path)
            if var existing = byPath[identity] {
                var merged = Set(existing.alternateNames)
                merged.formUnion(alternates)
                if existing.displayName != displayName { merged.insert(displayName) }
                existing.alternateNames = merged.sorted()
                byPath[identity] = existing
            } else {
                byPath[identity] = InstalledApp(
                    displayName: displayName, bundleID: identity, path: path, alternateNames: alternates.sorted()
                )
            }
        }
        return byPath.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    // MARK: - Name validation

    /// A plain application name: no quotes, path separators, shell
    /// metacharacters or control characters. Interior spaces are allowed
    /// only when the whole string later matches a catalogue entry exactly
    /// (display names like "Visual Studio Code" do contain spaces).
    static func isPlainApplicationName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return false }
        let forbidden: Set<Character> = ["\"", "/", "\\", "&", "|", "^", "%", "<", ">", ";", "`", "\n", "\r", "\0"]
        return !trimmed.contains(where: { forbidden.contains($0) })
            && !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    // MARK: - Catalog

    private func catalog() -> [String: ResolvedApplication] {
        if let cached = lock.withLock({ cachedCatalog }) { return cached }
        return read(withStore: false)
    }

    /// Reads everything again, with the apps of the Store, which take half a second. What is open by then goes on being
    /// answered from the reading before.
    func readAgain() -> [InstalledApp] {
        Self.installedApplications(in: read(withStore: true))
    }

    private func read(withStore: Bool) -> [String: ResolvedApplication] {
        // Built-in system apps first: their %WINDIR% paths are more
        // reliable than whatever a Start Menu shortcut resolves to.
        var catalog = Self.together(store: withStore ? Self.storeCatalog() : [:], system: Self.systemAppsCatalog())
        for (key, path) in Self.appPathsCatalog() where catalog[key] == nil {
            catalog[key] = ResolvedApplication(path: path, displayName: executableStem(ofPath: path), isShortcut: false)
        }
        for (key, path) in Self.startMenuCatalog() where catalog[key] == nil {
            // The program itself when the shortcut only points at it, so that what is opened and what is running have
            // the same identity. An installer's "advertised" shortcut points at an icon.
            let target = nativeString(versailles_win_shortcut_target(path)).flatMap { target -> String? in
                let lowered = target.lowercased()
                return lowered.hasSuffix(".exe") && !lowered.contains("\\windows\\installer\\")
                    && FileManager.default.fileExists(atPath: target) ? target : nil
            }
            catalog[key] = ResolvedApplication(
                path: target ?? path, displayName: executableStem(ofPath: path), isShortcut: target == nil)
        }
        lock.withLock { cachedCatalog = catalog }
        return catalog
    }

    /// Since Windows 11 some programs of old (calc.exe, notepad.exe) only open the app of the Store that took their place, and
    /// end: every name of theirs is of that app.
    static func together(store: [String: ResolvedApplication], system: [String: ResolvedApplication]) -> [String: ResolvedApplication] {
        let heirs = Dictionary(store.values.compactMap { app in
            knownApplications[executableStem(ofPath: app.path).lowercased()].map { ($0.0, app) }
        }, uniquingKeysWith: { one, _ in one })
        return store.merging(system.mapValues { heirs[$0.displayName] ?? $0 }, uniquingKeysWith: { app, _ in app })
    }

    /// The apps that came in a package, by the name Windows gives them, in lowercase.
    private static func storeCatalog() -> [String: ResolvedApplication] {
        var catalog: [String: ResolvedApplication] = [:]
        for line in (nativeString(versailles_win_store_apps()) ?? "").split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[1].isEmpty else { continue }
            let (id, name, folder) = (parts[0], parts[1], parts[2])
            let manifest = try? String(contentsOf: URL(fileURLWithPath: folder + "\\AppxManifest.xml"), encoding: .utf8)
            let program = manifest.flatMap { Self.program(of: id, manifest: $0) }
            catalog[name.lowercased()] = ResolvedApplication(
                path: program.map { folder + "\\" + $0 } ?? "shell:AppsFolder\\" + id, displayName: name, isShortcut: false, storeID: id)
        }
        return catalog
    }

    /// The program of the app `id` ("package!app"), as the package's manifest says it. Nil for a web page that was installed.
    /// The system's own reader checks the whole file first, 25 ms for each app.
    static func program(of id: String, manifest: String) -> String? {
        guard let app = id.split(separator: "!").last else { return nil }
        for tag in manifest.components(separatedBy: "<Application").dropFirst() {
            let attributes = tag.prefix { $0 != ">" }
            func value(_ name: String) -> Substring? {
                attributes.range(of: #"\s\#(name)\s*=\s*"[^"]*""#, options: .regularExpression)
                    .map { attributes[$0].split(separator: "\"", omittingEmptySubsequences: false)[1] }
            }
            if value("Id") == app { return value("Executable").map(String.init) }
        }
        return nil
    }

    /// Registry `App Paths`: subkey named `<exe>.exe`, default value is the
    /// full path. Keys are the lowercased exe file names.
    private static func appPathsCatalog() -> [String: String] {
        var catalog: [String: String] = [:]
        let roots: [HKEY] = [HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER]
        var subkeyPath = wideString("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths")
        for root in roots {
            var key: HKEY!
            guard RegOpenKeyExW(root, &subkeyPath, 0, DWORD(0x20019), &key) == 0, let key else { continue }
            defer { _ = RegCloseKey(key) }
            var index: DWORD = 0
            while true {
                var nameBuffer = [WCHAR](repeating: 0, count: 256)
                var nameSize = DWORD(nameBuffer.count)
                let rc = RegEnumKeyExW(key, index, &nameBuffer, &nameSize, nil, nil, nil, nil)
                if rc != 0 { break }
                let exeName = String(decoding: nameBuffer[..<Int(nameSize)], as: UTF16.self)
                if let path = appPathValue(key: key, exeName: exeName) {
                    let lowered = exeName.lowercased()
                    // Some App Paths defaults are quoted (e.g. VS products);
                    // strip one surrounding quote pair so launches do not
                    // double-quote the path.
                    let unquoted = path.hasPrefix("\"") && path.hasSuffix("\"") && path.count >= 2
                        ? String(path.dropFirst().dropLast())
                        : path
                    if catalog[lowered] == nil {
                        catalog[lowered] = unquoted
                    }
                }
                index += 1
            }
        }
        return catalog
    }

    private static func appPathValue(key: HKEY, exeName: String) -> String? {
        var subkeyName = wideString(exeName)
        var subkey: HKEY!
        guard RegOpenKeyExW(key, &subkeyName, 0, DWORD(0x20019), &subkey) == 0, let subkey else { return nil }
        defer { _ = RegCloseKey(subkey) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var byteCount = DWORD(buffer.count)
        var valueType: DWORD = 0
        let rc = buffer.withUnsafeMutableBufferPointer { bytes in
            RegQueryValueExW(subkey, nil, nil, &valueType, bytes.baseAddress, &byteCount)
        }
        guard rc == 0, valueType == 1 || valueType == 2, byteCount >= 2 else { return nil }
        let units = buffer[..<Int(byteCount)].withUnsafeBytes { raw -> [WCHAR] in
            let pointer = raw.bindMemory(to: WCHAR.self)
            return Array(pointer.prefix(Int(byteCount) / MemoryLayout<WCHAR>.size))
        }
        var wide = units
        if wide.last == 0 { wide.removeLast() }
        if valueType == 2 {
            // REG_EXPAND_SZ: expand %VAR% references.
            var expanded = [WCHAR](repeating: 0, count: 4096)
            let expandedCount = expanded.count
            let copied = wide.withUnsafeBufferPointer { source in
                expanded.withUnsafeMutableBufferPointer { target in
                    ExpandEnvironmentStringsW(source.baseAddress, target.baseAddress, DWORD(expandedCount))
                }
            }
            if copied > 0 {
                wide = Array(expanded[..<Int(copied)])
                if wide.last == 0 { wide.removeLast() }
            }
        }
        let path = String(decoding: wide, as: UTF16.self)
        return path.isEmpty ? nil : path
    }

    /// Start Menu shortcuts: file stem (lowercased) -> .lnk path, recursive.
    private static func startMenuCatalog() -> [String: String] {
        var catalog: [String: String] = [:]
        let roots = [
            (ProcessInfo.processInfo.environment["ProgramData"] ?? "C:\\ProgramData") + "\\Microsoft\\Windows\\Start Menu\\Programs",
            (ProcessInfo.processInfo.environment["APPDATA"] ?? "") + "\\Microsoft\\Windows\\Start Menu\\Programs",
        ]
        for root in roots where !root.hasPrefix("\\") {
            guard let enumerator = FileManager.default.enumerator(atPath: root) else { continue }
            for case let file as String in enumerator {
                guard (file as NSString).pathExtension.lowercased() == "lnk" else { continue }
                let stem = (file as NSString).deletingPathExtension
                let name = (stem as NSString).lastPathComponent.lowercased()
                let fullPath = (root as NSString).appendingPathComponent(file)
                if catalog[name] == nil {
                    catalog[name] = fullPath
                }
            }
        }
        return catalog
    }

    /// Built-in Windows system applications resolved from
    /// `%WINDIR%\System32` when the executable exists. Catalog keys cover
    /// the localized alias names so `open(application: "bloco de notas")`
    /// resolves like "notepad".
    private static func systemAppsCatalog() -> [String: ResolvedApplication] {
        let windir = ProcessInfo.processInfo.environment["WINDIR"] ?? "C:\\Windows"
        let system32 = windir + "\\System32"
        struct Entry {
            var aliases: [String]
            var displayName: String
            /// Candidate paths relative to System32 or the Windows folder, first existing wins.
            var candidates: [String]
        }
        let entries: [Entry] = [
            Entry(aliases: ["notepad", "notepad.exe", "bloco de notas"], displayName: "Notepad", candidates: ["notepad.exe"]),
            Entry(aliases: ["calc", "calc.exe", "calculator", "calculadora"], displayName: "Calculator", candidates: ["calc.exe"]),
            Entry(aliases: ["mspaint", "mspaint.exe", "paint"], displayName: "Paint", candidates: ["mspaint.exe"]),
            Entry(aliases: ["explorer", "explorer.exe", "explorador", "explorador de arquivos", "finder"],
                  displayName: "File Explorer", candidates: ["explorer.exe"]),
            Entry(aliases: ["cmd", "cmd.exe"], displayName: "Command Prompt", candidates: ["cmd.exe"]),
            Entry(aliases: ["powershell", "powershell.exe"], displayName: "Windows PowerShell",
                  candidates: ["WindowsPowerShell\\v1.0\\powershell.exe", "powershell.exe"]),
            Entry(aliases: ["regedit", "regedit.exe"], displayName: "Registry Editor", candidates: ["regedit.exe"]),
            Entry(aliases: ["taskmgr", "taskmgr.exe", "gerenciador de tarefas", "task manager"],
                  displayName: "Task Manager", candidates: ["taskmgr.exe"]),
            Entry(aliases: ["settings", "configurações", "configuracoes"], displayName: "Settings",
                  candidates: ["ImmersiveControlPanel\\SystemSettings.exe"]),
            Entry(aliases: ["sechealthui", "seguranca do windows", "windows security"],
                  displayName: "Windows Security", candidates: ["SecHealthUI.exe"]),
        ]
        var catalog: [String: ResolvedApplication] = [:]
        for entry in entries {
            guard let path = entry.candidates
                .flatMap({ [system32 + "\\" + $0, windir + "\\" + $0] })
                .first(where: { FileManager.default.fileExists(atPath: $0) }) else { continue }
            let resolved = ResolvedApplication(path: path, displayName: entry.displayName, isShortcut: false)
            for alias in entry.aliases {
                let key = alias.lowercased()
                if catalog[key] == nil { catalog[key] = resolved }
            }
        }
        return catalog
    }

    // MARK: - Launching

    /// The process it started, or 0 when Windows does not say which.
    private func launch(_ app: ResolvedApplication) throws -> Int32 {
        Self.letWhatOpensComeForward()
        if let id = app.storeID {
            let pid = versailles_win_open_store_app(id)
            guard pid != 0 else { throw VersaillesError.system(operation: "openStoreApplication", code: lastWin32Error()) }
            return Int32(bitPattern: pid)
        }
        // Settings opens only by its address, not by its program.
        let isSettings = executableStem(ofPath: app.path).lowercased() == "systemsettings"
        guard app.isShortcut || isSettings else { return try launchExecutable(app.path) }
        try shellExecute(isSettings ? "ms-settings:" : app.path)
        return 0
    }

    private func launchExecutable(_ path: String) throws -> Int32 {
        var commandLine = wideString("\"\(path)\"")
        var startupInfo = STARTUPINFOW()
        startupInfo.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var processInfo = PROCESS_INFORMATION()
        // CREATE_NEW_CONSOLE (0x10): console apps like PowerShell must not
        // inherit (and compete for input with) the agent's own console.
        let created = commandLine.withUnsafeMutableBufferPointer { buffer in
            CreateProcessW(nil, buffer.baseAddress, nil, nil, false, 0x10, nil, nil, &startupInfo, &processInfo)
        }
        guard created else {
            throw VersaillesError.system(operation: "openApplication", code: lastWin32Error())
        }
        let pid = Int32(processInfo.dwProcessId)
        if let thread = processInfo.hThread { _ = CloseHandle(thread) }
        if let process = processInfo.hProcess { _ = CloseHandle(process) }
        return pid
    }

    private func shellExecute(_ file: String) throws {
        var fileWide = wideString(file)
        let result = fileWide.withUnsafeMutableBufferPointer { buffer in
            ShellExecuteW(nil, nil, buffer.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
        }
        guard let result, Int(bitPattern: UnsafeRawPointer(result)) > 32 else {
            throw VersaillesError.system(operation: "shellExecute", code: lastWin32Error())
        }
    }

    /// The process that shows the window of what was just launched, once it has one, and in front if Windows lets it. Nil after two
    /// seconds without any. `before`: the windows there were.
    ///
    /// Many programs end right away, after asking another process to open the window, and those of a terminal never have one of
    /// their own: the process with the window is the application.
    private static func awaitWindow(of app: ResolvedApplication, launched: Int32, besides before: Set<Int>) async -> Int32? {
        let started = ContinuousClock.now
        var found: (window: WindowInfo, at: ContinuousClock.Instant)?
        while !Task.isCancelled, ContinuousClock.now - started < .seconds(2) {
            try? await Task.sleep(for: .milliseconds(30))
            if found == nil {
                let new = applicationWindows().filter { !before.contains(handleValue($0.handle)) }
                let hasEnded = processExecutablePath(pid: launched) == nil
                let window = new.first { $0.pid == launched } ?? openWindow(of: app)
                    ?? new.first { $0.isForeground && (hasEnded || KnownApplications.isTerminal($0.appRef.bundleID)) }
                found = window.map { ($0, .now) }
            }
            guard let found else { continue }
            if let front = foregroundWindow(), front.pid == found.window.pid { break }
            // It usually comes forward by itself.
            if ContinuousClock.now - found.at > .milliseconds(200) {
                _ = await bringForward(found.window.handle)
                break
            }
        }
        return found?.window.pid
    }
}
