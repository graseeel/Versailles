import Foundation

/// The one list of terminals, script runners, password managers and browsers.
///
/// Before, `RiskClassifier`, `SurfaceClassifier`, `WebPageReader`, `SafetyTextAnalysis` and `AXTextInserter`
/// each had their own copy, and they disagreed (`dev.warp.warp-stable` versus `dev.warpterminal.warp-stable`,
/// `org.alacritty` versus `io.alacritty`). Everything here compares bundle identifiers case-insensitively.
public enum KnownApplications {
    // MARK: Terminals

    /// Terminal emulators: they run arbitrary commands typed into them.
    public static let terminalBundleIdentifiers: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable", "dev.warpterminal.warp-stable",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty",
        "org.alacritty", "io.alacritty",
        "co.zeit.hyper", "co.hypercare.hyper",
        // Linux: the names of their desktop files.
        "org.gnome.terminal", "org.gnome.console", "org.gnome.ptyxis", "org.gnome.ptyxis.devel", "app.devsuite.ptyxis",
        "org.kde.konsole", "org.kde.yakuake", "com.gexperts.tilix", "org.wezfurlong.wezterm", "com.raggesilver.blackbox",
        "org.codeberg.dnkl.foot", "foot", "footclient", "foot-server", "xterm", "uxterm", "debian-xterm", "debian-uxterm",
        "terminator", "guake", "xfce4-terminal", "xfce4-terminal-emulator", "lxterminal", "qterminal", "rxvt", "urxvt",
        "tabby", "rio", "cool-retro-term", "gnome-terminal", "gnome-terminal-server", "ptyxis", "kgx", "konsole", "tilix",
        "io.elementary.terminal", "deepin-terminal", "mate-terminal",
    ]

    /// The same on Windows, by the name of the executable ("powershell", "windowsterminal"), which is also how the application is called there.
    public static let terminalExecutableNames = terminalNamesEverywhere.union([
        "windowsterminal", "windowsterminalpreview", "powershell", "powershell_ise", "pwsh", "cmd", "conhost", "openconsole",
        "wt", "wsl", "bash", "mintty",
        // The Start menu and its search run what is typed in them.
        "searchhost", "searchapp", "startmenuexperiencehost",
    ])

    /// The names of the terminals of this system, for an app not resolved to an identifier.
    public static var terminalNames: Set<String> { terminals(on: .current) }

    static func terminals(on system: HostSystem) -> Set<String> {
        system == .windows ? terminalExecutableNames : terminalNamesEverywhere
    }

    /// Display or process names of the same terminals, for an app not resolved to a bundle identifier.
    private static let terminalNamesEverywhere: Set<String> = [
        "terminal", "iterm2", "iterm", "warp", "alacritty", "kitty", "wezterm", "hyper", "ghostty",
    ]

    /// Apps that run scripts or automations: opening one is treated like opening a terminal.
    public static let scriptRunnerBundleIdentifiers: Set<String> = [
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
    ]

    /// Executable base names (Windows) that run scripts or automations.
    public static let scriptRunnerExecutableNames: Set<String> = [
        "wscript", "cscript", "mshta", "rundll32",
        // Opening one of these ends the session.
        "shutdown", "logoff", "tsdiscon", "slidetoshutdown",
    ]

    public static func isTerminal(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return terminalBundleIdentifiers.contains(id) || isExecutable(id, in: terminalExecutableNames)
    }

    /// The same, also by the displayed name, for an app whose identifier could not be read.
    public static func isTerminal(app: AppRef?, on system: HostSystem = .current) -> Bool {
        guard let app else { return false }
        return isTerminal(app.bundleID) || terminals(on: system).contains(app.name.lowercased())
    }

    /// A terminal or an app that runs scripts or automations.
    public static func runsCommands(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return isTerminal(id)
            || scriptRunnerBundleIdentifiers.contains(id)
            || isExecutable(id, in: scriptRunnerExecutableNames)
    }

    /// Whether `identifier`, in lowercase, is of one of these executables. On Windows what reaches the gate is a resolved path
    /// (`C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`), and its stem ("powershell") is the name.
    static func isExecutable(_ identifier: String, in names: Set<String>, on system: HostSystem = .current) -> Bool {
        executableName(identifier, on: system).map(names.contains) ?? false
    }

    /// The name of the executable that `identifier`, in lowercase, is the path of. A path says by itself that it is one of Windows, on any
    /// machine; a name alone does only there: an app called "Control" on another system is not the control panel.
    static func executableName(_ identifier: String, on system: HostSystem = .current) -> String? {
        guard system == .windows || identifier.contains("\\") || identifier.hasSuffix(".exe") else { return nil }
        guard let last = identifier.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { return nil }
        return String(last.hasSuffix(".exe") ? last.dropLast(4) : last)
    }

    /// Whether `identifier` is a program of Windows, on any machine.
    package static func isOfWindows(_ identifier: String) -> Bool { executableName(identifier.lowercased(), on: .mac) != nil }

    /// The same for an application whose identifier could not be read: on Windows it is called by the name of its executable.
    package static func isExecutable(_ app: AppRef, in names: Set<String>, on system: HostSystem = .current) -> Bool {
        app.bundleID.map { isExecutable($0.lowercased(), in: names, on: system) } == true || system == .windows && names.contains(app.name.lowercased())
    }

    /// Whether opening a file with this extension runs it.
    package static func runs(extension pathExtension: String, on system: HostSystem = .current) -> Bool {
        SafetyTextAnalysis.isExecutable(extension: pathExtension, on: system)
    }

    /// Whether `identifier` is of a program in the folder of Windows itself.
    package static func comesWithWindows(_ identifier: String) -> Bool {
        let path = identifier.lowercased()
        return path.dropFirst().hasPrefix(#":\windows\"#) || path.hasPrefix(#"%systemroot%\"#) || path.hasPrefix(#"%windir%\"#)
    }

    /// The Store packages that are the system's own programs, by their folder segment with Microsoft's publisher
    /// suffix. Closed on purpose: WindowsApps holds every Store app (WhatsApp, Teams, Outlook), and those are
    /// conversations, not system programs. Only the declaration reader may treat these as the system's own.
    public static let systemStorePackagePrefixes: [String] = [
        "microsoft.windowscalculator_", "microsoft.windowsnotepad_",
    ]

    /// Whether `identifier` is a program of one of `systemStorePackagePrefixes` with the `__8wekyb3d8bbwe`
    /// publisher suffix, in the folder right after `<drive>:\Program Files\WindowsApps\` — the only place
    /// Windows protects. The same folder named deeper in a path (Downloads, or nested inside WindowsApps)
    /// is anyone's to create, and counts for nothing.
    public static func isSystemStoreProgram(_ identifier: String?) -> Bool {
        guard let id = identifier?.lowercased() else { return false }
        let folder = #"program files\windowsapps\"#
        let afterWindowsApps: Substring
        if let root = [#"%systemroot\"#, #"%windir\"#].first(where: { id.hasPrefix($0 + folder) }) {
            afterWindowsApps = id.dropFirst(root.count + folder.count)
        } else {
            // `<drive>:\Program Files\WindowsApps\`: a letter, a colon, then the folder.
            guard id.count > 3 + folder.count, id.first?.isLetter == true,
                  id[id.index(after: id.startIndex)] == ":",
                  id.dropFirst(3).hasPrefix(folder) else { return false }
            afterWindowsApps = id.dropFirst(3 + folder.count)
        }
        guard let segment = afterWindowsApps.split(separator: "\\").first else { return false }
        return segment.hasSuffix("__8wekyb3d8bbwe")
            && systemStorePackagePrefixes.contains(where: { segment.hasPrefix($0) })
    }

    /// Whether `identifier` is of one of the system's own applications: Apple's there, a program of the Windows
    /// folder here. By where the program lives, never by its name: a copy of `calc.exe` in Downloads is not one,
    /// and neither is a Store app in WindowsApps. (On Windows the gate also asks who signed it before trusting
    /// this; see `ApplicationDeclaration`.)
    public static func isSystemApp(_ identifier: String?) -> Bool {
        guard let id = identifier?.lowercased() else { return false }
        return id.hasPrefix("com.apple.") || comesWithWindows(id)
    }

    /// Executable base names (Windows) of the tools that change machine-wide settings, who may use it, or its disks.
    public static let systemToolExecutableNames: Set<String> = [
        "systemsettings", "regedit", "mmc", "control", "msconfig", "netplwiz", "useraccountcontrolsettings", "systempropertiesadvanced",
        "systempropertiesprotection", "systempropertiesremote", "optionalfeatures", "rstrui", "recoverydrive", "bitlockerwizard", "diskpart",
    ]

    /// Executable base names (Windows) of what asks for a password or a permission in the name of the system: User Account Control, the
    /// credentials, the screen that signs in or is locked, what stops a program nobody knows, and the application of its protections.
    package static let securityDialogExecutableNames: Set<String> = [
        "consent", "credentialuibroker", "credentialenrollmentmanager", "logonui", "lockapp", "smartscreen", "sechealthui", "securityhealthhost",
        "bdeunlock",
    ]

    /// The same on Linux, by the names of their desktop files.
    public static let systemToolDesktopNames: Set<String> = [
        "org.gnome.settings", "gnome-control-center", "org.gnome.diskutility", "gparted", "org.gnome.tweaks",
        "ca.desrt.dconf-editor", "software-properties-gtk", "software-properties-drivers", "software-properties-livepatch",
        "org.gnome.extensions", "com.mattjakeman.extensionmanager", "org.gnome.firmware", "nm-connection-editor",
        "nvidia-settings", "gufw", "timeshift-gtk", "org.kde.partitionmanager", "firmware-updater_firmware-updater",
        "gnome-language-selector", "system-config-printer",
    ]

    /// A tool that changes machine-wide settings, by an identifier in any of the systems.
    public static func isSystemTool(_ identifier: String?) -> Bool {
        guard let id = identifier?.lowercased() else { return false }
        return systemToolDesktopNames.contains(id) || isExecutable(id, in: systemToolExecutableNames)
    }

    /// Where Linux installs programs from, by the names of their desktop files.
    public static let installerDesktopNames: Set<String> = [
        "snap-store_snap-store", "snap-store_ubuntu-software", "org.gnome.software", "org.kde.discover", "gdebi", "gdebi-gtk",
        "synaptic", "com.github.donadigo.eddy", "update-manager", "io.elementary.appcenter",
    ]

    // MARK: Password managers

    public static let passwordManagerBundleIdentifiers: Set<String> = [
        "com.apple.passwords",
        // Linux: the keyring of GNOME, the one of KDE and what keeps the codes of two steps.
        "org.gnome.seahorse.application", "org.gnome.seahorse", "org.gnome.world.secrets", "org.gnome.passwordsafe",
        "org.kde.kwalletmanager", "org.kde.kwalletmanager5", "com.belmoussaoui.authenticator", "com.yubico.yubioath",
    ]

    /// Pieces of a bundle identifier that name a password manager, in any vendor's prefix.
    public static let passwordManagerBundleNeedles: [String] = [
        "1password", "onepassword", "bitwarden", "lastpass", "dashlane", "keepass", "keychain",
    ]
    /// The ones that also name one on Linux.
    private static let passwordManagerDesktopNeedles = ["enpass", "nordpass", "proton-pass", "protonpass"]

    public static let passwordManagerNames: Set<String> = [
        "1password", "bitwarden", "lastpass", "dashlane", "keychain access", "passwords", "senhas",
    ]

    public static func isPasswordManager(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return passwordManagerBundleIdentifiers.contains(id) || passwordManagerBundleNeedles.contains { id.contains($0) }
            || HostSystem.current == .linux && passwordManagerDesktopNeedles.contains { id.contains($0) }
    }

    /// The same, also by the displayed name, for an app whose identifier says nothing.
    public static func isPasswordManager(_ bundleIdentifier: String?, name: String?) -> Bool {
        isPasswordManager(bundleIdentifier) || (name.map { passwordManagerNames.contains($0.lowercased()) } ?? false)
    }

    // MARK: Browsers

    /// Browser families by bundle-identifier prefix. A prefix also covers its channels (`.beta`, `.dev`,
    /// `.canary`, `.nightly`, `Beta`...), so no channel is listed one by one.
    public static let browserBundlePrefixes: [String] = [
        "com.apple.safari", "com.google.chrome", "org.chromium.", "com.microsoft.edgemac",
        "com.brave.browser", "company.thebrowser.", "org.mozilla.", "com.operasoftware.opera",
        "com.vivaldi.vivaldi", "com.kagi.kagimacos", "app.zen-browser.", "com.duckduckgo.macos.browser",
    ]

    /// The same families on Windows, where the identifier is the path of the executable.
    public static let browserExecutableNames: Set<String> = [
        "chrome", "msedge", "firefox", "brave", "opera", "vivaldi", "arc", "chromium", "zen", "librewolf", "waterfox",
        "duckduckgo", "thorium", "floorp", "iexplore",
    ]

    /// The same families on Linux, by the names of their desktop files. A snap says its own name first: `firefox_firefox`.
    public static let browserDesktopNames: Set<String> = [
        "firefox", "firefox-esr", "firefox_firefox", "google-chrome", "google-chrome-beta", "google-chrome-unstable", "chromium",
        "chromium_chromium", "microsoft-edge", "microsoft-edge-beta", "microsoft-edge-dev", "com.microsoft.edge", "brave_brave",
        "vivaldi-stable", "vivaldi-snapshot", "opera", "opera_opera", "com.opera.opera", "org.gnome.epiphany", "librewolf",
        "io.gitlab.librewolf-community", "org.kde.falkon", "org.kde.konqueror", "net.waterfox.waterfox", "waterfox", "zen",
        "one.ablaze.floorp", "io.github.ungoogled_software.ungoogled_chromium", "midori", "thorium",
    ]

    /// The file managers of Linux, by the names of their desktop files.
    public static let fileManagerDesktopNames: Set<String> = [
        "org.gnome.nautilus", "org.kde.dolphin", "nemo", "thunar", "pcmanfm", "pcmanfm-qt", "io.elementary.files", "caja",
    ]

    /// The one of Windows, which its program calls "explorer" in any language.
    package static func isExplorer(_ bundleIdentifier: String?) -> Bool {
        bundleIdentifier.map { $0.lowercased().hasSuffix(".exe") && isFileManager($0) } == true
    }

    /// The system's file manager: the Finder, the Explorer of Windows, or the one of the Linux desktop. It never quits.
    public static func isFileManager(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return id == "com.apple.finder" || fileManagerDesktopNames.contains(id) || id.hasSuffix(".exe") && isExecutable(id, in: ["explorer"])
    }

    /// The applications of e-mail on Windows. In them Ctrl+D deletes what is open, and Alt+S sends it.
    private static let mailExecutableNames: Set<String> = [
        "outlook", "olk", "hxoutlook", "hxmail", "thunderbird", "mailclient", "emclient", "mailbird", "betterbird",
    ]

    static func isMailOfWindows(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return isExecutable(id, in: mailExecutableNames)
    }

    /// The spreadsheets of Windows, where Ctrl+D copies the cell above.
    static func isSpreadsheetOfWindows(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return isExecutable(id, in: ["excel", "scalc", "soffice", "et"])
    }

    // MARK: Players

    /// Applications whose whole purpose is to play what is asked: "toca X" stays in the player in front, and the
    /// search in the browser is not opened over it.
    public static let playerBundleIdentifiers: Set<String> = [
        "com.spotify.client", "com.apple.music", "com.apple.podcasts", "com.apple.tv",
        "org.videolan.vlc", "com.apple.quicktimeplayerx", "com.deezer.deezer-desktop",
    ]

    /// The same on Windows, by the name of the executable: the person's player, whichever they installed.
    public static let playerExecutableNames: Set<String> = [
        "spotify", "vlc", "microsoft.media.player", "wmplayer", "applemusic", "itunes", "deezer", "tidal",
    ]

    /// A player application, by its identifier here or its executable there. A path says it is Windows on any machine.
    public static func isPlayer(_ bundleIdentifier: String?, on system: HostSystem = .current) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        return playerBundleIdentifiers.contains(id) || isExecutable(id, in: playerExecutableNames, on: system)
    }

    /// A browser by bundle identifier: a known family, or the generic rule that a component of the identifier
    /// is or ends with "browser" (`com.ardia.browser`, `app.zen-browser.zen`, a new one tomorrow). An app
    /// wrongly taken as a browser only makes the gate stricter (its fields count as connected).
    public static func isBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) || browserDesktopNames.contains(id) { return true }
        if id.hasSuffix(".exe"), isExecutable(id, in: browserExecutableNames) { return true }
        return id.split(separator: ".").contains { $0.hasSuffix("browser") }
    }
}

extension AppRef {
    /// What a person calls it. Applications of Windows go by the name of their program.
    package func shownName(english: Bool) -> String {
        KnownApplications.isExplorer(bundleID) ? english ? "File Explorer" : "Explorador de Arquivos" : name
    }
}
