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
/// must resolve through the installed-app catalog (registry `App Paths`,
/// then Start Menu shortcuts); only the resolved path is launched, with no
/// appended parameters. URLs are restricted to http/https/mailto: the
/// gate's scheme policy was written for macOS handlers, and Windows notably
/// offers `file:`, `ms-msdt:` and friends to ShellExecute.
public final class WindowsApplicationController: ApplicationController, @unchecked Sendable {
    /// A catalog-resolved application, ready to launch without arguments.
    public struct ResolvedApplication: Sendable {
        public var path: String
        public var displayName: String
        public var isShortcut: Bool
    }

    private let lock = NSLock()
    private var cachedCatalog: [String: ResolvedApplication]?

    public init() {}

    /// Resolves a bare application name to its installed path, or nil when
    /// the name is not a plain catalogued application name. A full path to an
    /// existing `.exe`/`.lnk` is accepted as-is: the FastPath hands us the
    /// installed app's `bundleID`, which on Windows is its path.
    public func resolveApplication(_ name: String) -> ResolvedApplication? {
        let trimmed = applicationPath(ofIdentity: name.trimmingCharacters(in: .whitespacesAndNewlines))
        let loweredPath = trimmed.lowercased()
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

    /// The person's folders the grammar opens by name, by the shell's own names for them.
    static let systemFolders: [String: String] = {
        let spoken: [String: [String]] = [
            "shell:Downloads": ["downloads", "download"],
            "shell:Personal": ["documentos", "documents"],
            "shell:Desktop": ["mesa", "area de trabalho", "desktop"],
            "shell:My Pictures": ["imagens", "fotos", "pictures"],
            "shell:AppsFolder": ["aplicativos", "aplicacoes", "apps", "applications"],
        ]
        return Dictionary(uniqueKeysWithValues: spoken.flatMap { folder, names in names.map { ($0, folder) } })
    }()

    public func open(application: String) async throws -> AppRef {
        if Self.systemFolders.values.contains(application) {
            try shellExecute(application)
            var pid: DWORD = 0
            if let shell = GetShellWindow() { _ = GetWindowThreadProcessId(shell, &pid) }
            return processAppRef(pid: Int32(bitPattern: pid), fallbackName: "explorer")
        }
        guard let resolved = resolveApplication(application) else {
            throw VersaillesError.invalidInput("Application is not a plain catalogued name: \(application)")
        }
        // Settings opens only by its address, not by its program.
        let isSettings = executableStem(ofPath: resolved.path).lowercased() == "systemsettings"
        if resolved.isShortcut || isSettings {
            try shellExecute(isSettings ? "ms-settings:" : resolved.path)
            let pid = try await Self.awaitNewPID()
            return AppRef(bundleID: applicationIdentity(ofPath: resolved.path), name: resolved.displayName, pid: pid)
        }
        let pid = try launchExecutable(resolved.path)
        return AppRef(bundleID: applicationIdentity(ofPath: resolved.path), name: resolved.displayName, pid: pid)
    }

    public func open(url: URL) async throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Windows: \(url.scheme ?? "none")")
        }
        try shellExecute(url.absoluteString)
    }

    /// Opens `url` inside `application` when it resolves to a known browser
    /// executable and the URL is safe to embed in a command line; otherwise
    /// falls back to the default handler.
    public func open(url: URL, with application: AppRef) async throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Windows: \(url.scheme ?? "none")")
        }
        if let browserPath = browserExecutablePath(for: application), Self.isSafeCommandLineURL(url) {
            try launchWithURL(browserPath, url: url.absoluteString)
            return
        }
        try shellExecute(url.absoluteString)
    }

    /// The system's default web browser: the app that opens an https address.
    @Sendable static func defaultBrowser() -> FastPathApplication? {
        guard let path = nativeString(versailles_win_default_browser()),
              KnownApplications.isBrowser(path) else { return nil }
        return FastPathApplication(displayName: knownApplications[executableStem(ofPath: path).lowercased()]?.0
            ?? executableStem(ofPath: path), bundleID: applicationIdentity(ofPath: path))
    }

    /// Identifiers of the applications with a window open.
    static func openIdentities() -> Set<String> {
        Set(Set(collectWindows().filter { $0.isVisible }.map(\.pid)).compactMap { processAppRef(pid: $0).bundleID })
    }

    /// By the program's file name: what the catalog opens may be a launcher or a shortcut of the program that runs.
    @Sendable static func isRunning(bundleID: String) -> Bool? {
        let asked = executableStem(ofPath: bundleID).lowercased()
        return openIdentities().contains { executableStem(ofPath: $0) == asked }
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
        guard let window = largestVisibleWindow(pid: app.pid) else {
            throw VersaillesError.system(operation: "activateApplication", code: 0)
        }
        _ = SetForegroundWindow(window.handle)
        // Windows denies foreground activation to background processes; when
        // denied the foreground stays elsewhere. Surface that as an error
        // instead of bypassing the lock (AttachThreadInput tricks would let
        // the agent steal the keyboard from the person typing).
        guard let nowForeground = foregroundWindow(), handleValue(nowForeground.handle) == handleValue(window.handle) else {
            throw VersaillesError.system(operation: "activateApplication.denied", code: lastWin32Error())
        }
    }

    public func runningApplications() async throws -> [AppRef] {
        var seen: Set<Int32> = []
        var apps: [AppRef] = []
        for window in collectWindows() where window.isVisible && window.pid > 0 {
            if seen.insert(window.pid).inserted {
                apps.append(window.appRef)
            }
        }
        return apps
    }

    /// exe-stem -> (displayName, alternateNames) for known Windows apps.
    private static let knownApplications: [String: (String, [String])] = [
        "notepad": ("Notepad", ["Bloco de Notas"]),
        "calc": ("Calculator", ["Calculadora"]),
        "calculator": ("Calculator", ["Calculadora"]),
        "mspaint": ("Paint", ["Microsoft Paint"]),
        "paint": ("Paint", []),
        "explorer": ("File Explorer", ["Explorer", "Explorador de Arquivos"]),
        "cmd": ("Command Prompt", ["Prompt de Comando"]),
        "powershell": ("Windows PowerShell", ["PowerShell"]),
        "pwsh": ("PowerShell", []),
        "regedit": ("Registry Editor", ["Editor do Registro"]),
        "taskmgr": ("Task Manager", ["Gerenciador de Tarefas"]),
        "systemsettings": ("Settings", ["Definições", "Configurações", "Definições do Windows", "Configurações do Windows"]),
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
        var byPath: [String: InstalledApp] = [:]
        for resolved in catalog().values {
            let path = resolved.path
            let lowered = path.lowercased()
            guard lowered.hasSuffix(".exe") || lowered.hasSuffix(".lnk") else { continue }
            let entry = Self.knownApplications[executableStem(ofPath: path).lowercased()]
            let displayName = entry?.0 ?? resolved.displayName
            // The exe file name itself ("calc.exe") is an alternate name so
            // spoken aliases that resolve to exe names still match.
            var alternates = Set(entry?.1 ?? [])
            alternates.insert((path as NSString).lastPathComponent)
            let identity = applicationIdentity(ofPath: path)
            if var existing = byPath[identity] {
                var merged = Set(existing.alternateNames)
                merged.formUnion(alternates)
                if existing.displayName != displayName { merged.insert(displayName) }
                if let preferred = entry?.0, preferred != existing.displayName {
                    merged.insert(existing.displayName)
                    existing.displayName = preferred
                }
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
        lock.withLock {
            if let cachedCatalog { return cachedCatalog }
            var catalog: [String: ResolvedApplication] = [:]
            // Built-in system apps first: their %WINDIR% paths are more
            // reliable than whatever a Start Menu shortcut resolves to.
            for (key, resolved) in Self.systemAppsCatalog() where catalog[key] == nil {
                catalog[key] = resolved
            }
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
            cachedCatalog = catalog
            return catalog
        }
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
            Entry(aliases: ["explorer", "explorer.exe"], displayName: "File Explorer", candidates: ["explorer.exe"]),
            Entry(aliases: ["cmd", "cmd.exe"], displayName: "Command Prompt", candidates: ["cmd.exe"]),
            Entry(aliases: ["powershell", "powershell.exe"], displayName: "Windows PowerShell",
                  candidates: ["WindowsPowerShell\\v1.0\\powershell.exe", "powershell.exe"]),
            Entry(aliases: ["regedit", "regedit.exe"], displayName: "Registry Editor", candidates: ["regedit.exe"]),
            Entry(aliases: ["taskmgr", "taskmgr.exe"], displayName: "Task Manager", candidates: ["taskmgr.exe"]),
            Entry(aliases: ["settings"], displayName: "Settings", candidates: ["ImmersiveControlPanel\\SystemSettings.exe"]),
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

    /// Best-effort pid for a shortcut launch: the pid of a window that
    /// appeared shortly after launch, 0 when none is found in time.
    private static func awaitNewPID() async throws -> Int32 {
        let before = Set(collectWindows().map { $0.pid })
        for _ in 0..<20 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let foreground = foregroundWindow()
            if let foreground, foreground.pid > 0, !before.contains(foreground.pid) {
                return foreground.pid
            }
        }
        return 0
    }
}
