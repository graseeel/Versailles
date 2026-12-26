import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Opens programs, pages and folders, and brings windows to the front, through the shell: a program opened by another one
/// would stay behind on Wayland.
///
/// `open(application:)` takes the name of a program that is installed and shown to the person, never a command.
public final class LinuxApplicationController: ApplicationController, @unchecked Sendable {
    private let shell = GnomeShell()
    private let entries: DesktopEntries

    public convenience init() { self.init(entries: .shared) }
    init(entries: DesktopEntries) { self.entries = entries }

    /// The spoken names that are the same here; the Mac's own apps are known by the names in `otherNames`.
    static let aliases = AppNameMatcher.defaultAliases.filter { !$0.value.hasPrefix("com.apple.") }

    /// Names the grammar gives to every way of asking for something, and what people call the programs of GNOME.
    private static let otherNames: [String: [String]] = [
        "org.gnome.settings": ["System Settings", "Settings", "Ajustes", "Configurações", "Definições", "gnome-control-center"],
        "org.gnome.nautilus": ["Files", "Arquivos", "Ficheiros", "Gerenciador de arquivos", "File manager"],
        "org.gnome.texteditor": ["Text Editor", "Editor de texto", "gedit", "Bloco de notas", "Notepad"],
        "org.gnome.ptyxis": ["Terminal"], "org.gnome.console": ["Terminal"], "org.gnome.terminal": ["Terminal"],
        "google-chrome": ["Google Chrome", "Chrome"], "com.google.chrome": ["Google Chrome", "Chrome"],
        "firefox_firefox": ["Firefox"], "firefox": ["Firefox"], "org.mozilla.firefox": ["Firefox"],
        "microsoft-edge": ["Microsoft Edge", "Edge"], "code": ["Visual Studio Code", "VS Code"], "code_code": ["Visual Studio Code", "VS Code"],
        "snap-store_snap-store": ["App Center", "Loja", "Ubuntu Software"],
        "thunderbird_thunderbird": ["Mail", "Correio", "Thunderbird"], "org.mozilla.thunderbird": ["Mail", "Correio", "Thunderbird"],
        "org.gnome.evolution": ["Evolution"], "libreoffice-writer": ["Writer", "Microsoft Word", "Word"],
        "libreoffice-calc": ["Calc", "Microsoft Excel", "Excel"], "libreoffice-impress": ["Impress", "Microsoft PowerPoint", "PowerPoint"],
    ]

    public func installedApplications() -> [InstalledApp] { Self.applications(entries.all) }
    func readAgain() -> [InstalledApp] { Self.applications(entries.readAgain()) }

    static func applications(_ entries: [String: DesktopEntry], languages: [String] = Locale.preferredLanguages) -> [InstalledApp] {
        let shown = entries.filter(\.value.isShown)
        // An installed Word is Word: only without it do the words lead to its likeness.
        let taken = Set(shown.values.flatMap { $0.names.values }.map { $0.lowercased() })
        return shown.map { key, entry in
            let name = entry.name(in: languages)
            let given = (otherNames[key] ?? []).filter { !taken.contains($0.lowercased()) || entry.names.values.contains($0) }
            // Its names in the two languages the assistant hears, and what it calls the kind of program it is.
            let own = [entry.names, entry.otherNames].flatMap { names in ["", "pt_BR", "pt", "en"].compactMap { names[$0] } }
            let others = Set(own + given + [entry.program].compactMap { $0 }).subtracting([name])
            return InstalledApp(displayName: name, bundleID: entry.identifier, path: entry.path, alternateNames: others.sorted())
        }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// An installed program by its identifier or one of its names, exactly.
    func resolve(_ name: String) -> DesktopEntry? {
        let asked = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !asked.isEmpty else { return nil }
        if let entry = entries.entry(asked), entry.isShown { return entry }
        let apps = installedApplications()
        let found = apps.first { $0.displayName.lowercased() == asked } ?? apps.first { $0.alternateNames.contains { $0.lowercased() == asked } }
        return found.flatMap { entries.entry($0.bundleID) }
    }

    /// The person's folders the grammar opens by name. A step carries the name they are shown by, for the pill reads it.
    static let folders: [(directory: String, name: String, spoken: [String])] = [
        ("DOWNLOAD", appText("pasta Downloads", "Downloads folder"), ["downloads", "download"]),
        ("DOCUMENTS", appText("pasta Documentos", "Documents folder"), ["documentos", "documents"]),
        ("DESKTOP", appText("Área de Trabalho", "Desktop folder"), ["mesa", "area de trabalho", "desktop"]),
        ("PICTURES", appText("pasta Imagens", "Pictures folder"), ["imagens", "fotos", "pictures"]),
        ("MUSIC", appText("pasta Músicas", "Music folder"), ["musicas", "musica", "music"]),
        ("VIDEOS", appText("pasta Vídeos", "Videos folder"), ["videos"]),
    ]
    static let systemFolders = Dictionary(uniqueKeysWithValues: folders.flatMap { folder in folder.spoken.map { ($0, folder.name) } })

    /// Where a folder of the person is: they may be in any language and anywhere (`user-dirs.dirs`).
    static func folder(_ name: String, dirs: String?, home: String) -> String {
        for line in (dirs ?? "").split(whereSeparator: \.isNewline) where line.hasPrefix("XDG_\(name)_DIR=") {
            let path = line.drop { $0 != "\"" }.dropFirst().prefix { $0 != "\"" }.replacingOccurrences(of: "$HOME", with: home)
            if path.hasPrefix("/") { return path }
        }
        return home + "/" + (name == "DOWNLOAD" ? "Downloads" : name.capitalized)
    }

    private struct Program: Encodable, Sendable { var app: String }
    private struct Address: Encodable, Sendable { var address: String; var app: String? }
    private struct Folder: Encodable, Sendable { var folder: String }
    private struct Number: Encodable, Sendable { var id: UInt64 }

    public func open(application: String) async throws -> AppRef {
        if let folder = Self.folders.first(where: { $0.name == application }) {
            let home = NSHomeDirectory()
            let dirs = try? String(contentsOfFile: (ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? home + "/.config") + "/user-dirs.dirs", encoding: .utf8)
            let before = try await shell.state()
            try await shell.call("OpenFolder", Folder(folder: Self.folder(folder.directory, dirs: dirs, home: home)))
            return try await window(besides: before) { KnownApplications.isFileManager($0.appRef.bundleID) }?.appRef
                ?? AppRef(bundleID: nil, name: appText("Arquivos", "Files"), pid: 0)
        }
        guard let entry = resolve(application) else {
            throw VersaillesError.invalidInput("Application is not a plain catalogued name: \(application)")
        }
        let before = try await shell.state()
        try await shell.call("Open", Program(app: entry.id))
        let window = try await window(besides: before) { DesktopEntry.identifier(of: $0.app ?? "").lowercased() == entry.identifier.lowercased() }
        return window?.appRef ?? AppRef(bundleID: entry.identifier, name: entry.name(in: Locale.preferredLanguages), pid: 0)
    }

    /// The window of what was just opened: a program takes from tenths to several seconds. A new window comes to the front a
    /// moment after it exists, and is waited for a little; one that stays behind is told as it is.
    private func window(besides before: ShellState, _ isWanted: (ShellWindow) -> Bool) async throws -> ShellWindow? {
        let known = Set(before.windows.map(\.id))
        var behind = 0
        for _ in 0..<50 {
            let windows = try await shell.state().windows.filter { $0.isMain && isWanted($0) }
            if let window = windows.first(where: \.focused) { return window }
            if let window = windows.first(where: { !known.contains($0.id) }) {
                behind += 1
                if behind > 10 { return window }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private static func check(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            throw VersaillesError.invalidInput("URL scheme is not allowed on Linux: \(url.scheme ?? "none")")
        }
    }

    public func open(url: URL) async throws {
        try Self.check(url)
        try await shell.call("OpenAddress", Address(address: url.absoluteString))
    }

    public func open(url: URL, with application: AppRef) async throws {
        try Self.check(url)
        let browser = entries.entry(application.bundleID) ?? resolve(application.name)
        guard let browser, KnownApplications.isBrowser(browser.identifier) else { return try await open(url: url) }
        try await shell.call("OpenAddress", Address(address: url.absoluteString, app: browser.id))
    }

    public func activate(_ app: AppRef) async throws {
        guard let window = try await shell.state().window(of: app.pid) else {
            throw VersaillesError.system(operation: "activateApplication", code: 0)
        }
        try await shell.call("Activate", Number(id: window.id))
        for _ in 0..<20 {
            if try await shell.state().front?.pid == app.pid { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw VersaillesError.system(operation: "activateApplication.denied", code: 0)
    }

    public func runningApplications() async throws -> [AppRef] {
        var seen: Set<Int32> = []
        return try await shell.state().windows.filter { $0.isMain && seen.insert($0.pid).inserted }.map(\.appRef)
    }

    // MARK: What the planner is told

    /// What the shell last said, for the grammar: it asks several times in a row, without waiting.
    private static let last = LastState()
    private final class LastState: @unchecked Sendable {
        let lock = NSLock()
        var value: (state: ShellState?, at: ContinuousClock.Instant)?
    }

    private static func stateNow() -> ShellState? {
        last.lock.withLock {
            if let value = last.value, value.at.duration(to: .now) < .milliseconds(250) { return value.state }
            let state = GnomeShell().callNow("Windows", as: ShellState.self)
            last.value = (state, .now)
            return state
        }
    }

    /// The identifiers of the programs with a window open; nil when the shell does not answer.
    private static func openNow() -> Set<String>? {
        stateNow().map { Set($0.windows.filter(\.isMain).compactMap { $0.appRef.bundleID }) }
    }

    static func openIdentities() -> Set<String> { openNow() ?? [] }

    @Sendable static func isRunning(bundleID: String) -> Bool? {
        openNow().map { $0.contains { $0.lowercased() == bundleID.lowercased() } }
    }

    @Sendable static func frontBundleID() -> String? { stateNow()?.front?.appRef.bundleID }

    /// The program that opens an https address.
    @Sendable static func defaultBrowser() -> FastPathApplication? { program(for: "x-scheme-handler/https") }
    /// The one that writes an e-mail.
    @Sendable static func defaultMail() -> FastPathApplication? { program(for: "x-scheme-handler/mailto") }

    private static func program(for kind: String) -> FastPathApplication? {
        guard let entry = DesktopEntries.shared.entry(defaultHandler(of: kind)) else { return nil }
        return FastPathApplication(displayName: entry.name(in: Locale.preferredLanguages), bundleID: entry.identifier)
    }
}

/// For a new item that the program in front does not make. The shell keeps the windows from front to back.
struct LinuxOpenApplications: OpenApplicationsListing {
    func openApplications() async -> [AppRef] { (try? await LinuxApplicationController().runningApplications()) ?? [] }
}

/// The programs of GNOME have no menus to read, so what each one is for, in its own file, tells what its Control-N makes: one
/// that is neither for documents nor for messages has at most another window to give, and a note typed there would be lost.
struct LinuxNewItemProbe: NewItemMenuProbing {
    var entries = DesktopEntries.shared

    func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
        guard let entry = entries.entry(app.bundleID), ApplicationDeclaration.declaration(for: entry.categories) == nil,
              entry.categories.isDisjoint(with: ["Calendar", "ContactManagement", "ProjectManagement", "TextTools"]) else { return nil }
        return "New Window"
    }
}

extension DesktopEntry {
    /// The program its command runs, a name people also say: `gedit`, `code`.
    var program: String? {
        // Launchers of every program say nothing of this one.
        command?.split(separator: " ").first?.split(separator: "/").last.map(String.init)
            .flatMap { ["env", "sh", "bash", "flatpak", "snap", "python3", "gapplication"].contains($0) ? nil : $0 }
    }
}
