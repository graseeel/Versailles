import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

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
    /// the name is not a plain catalogued application name.
    public func resolveApplication(_ name: String) -> ResolvedApplication? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isPlainApplicationName(trimmed) else { return nil }
        let catalog = self.catalog()
        let lowered = trimmed.lowercased()
        let candidates = [lowered, lowered.hasSuffix(".exe") ? lowered : lowered + ".exe"]
        for candidate in candidates {
            if let hit = catalog[candidate] { return hit }
        }
        return nil
    }

    public func open(application: String) async throws -> AppRef {
        guard let resolved = resolveApplication(application) else {
            throw VersaillesError.invalidInput("Application is not a plain catalogued name: \(application)")
        }
        if resolved.isShortcut {
            try shellExecute(resolved.path)
            let pid = try await Self.awaitNewPID()
            return AppRef(bundleID: resolved.path, name: resolved.displayName, pid: pid)
        }
        let pid = try launchExecutable(resolved.path)
        return AppRef(bundleID: resolved.path, name: resolved.displayName, pid: pid)
    }

    public func open(url: URL) async throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Windows: \(url.scheme ?? "none")")
        }
        try shellExecute(url.absoluteString)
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
            for (key, path) in Self.appPathsCatalog() where catalog[key] == nil {
                catalog[key] = ResolvedApplication(path: path, displayName: Self.displayName(ofPath: path), isShortcut: false)
            }
            for (key, path) in Self.startMenuCatalog() where catalog[key] == nil {
                catalog[key] = ResolvedApplication(path: path, displayName: Self.displayName(ofPath: path), isShortcut: true)
            }
            cachedCatalog = catalog
            return catalog
        }
    }

    private static func displayName(ofPath path: String) -> String {
        var last = path.split(separator: "\\").last.map(String.init) ?? path
        if last.lowercased().hasSuffix(".lnk") {
            last = String(last.dropLast(4))
        } else if last.lowercased().hasSuffix(".exe") {
            last = String(last.dropLast(4))
        }
        return last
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
