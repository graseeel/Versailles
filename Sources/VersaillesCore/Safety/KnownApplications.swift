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

    /// Display or process names of the same terminals, for an app not resolved to a bundle identifier.
    /// Windows entries are executable base names (the Windows platform layer
    /// reports those as app names, e.g. "powershell", "WindowsTerminal").
    public static let terminalNames: Set<String> = [
        "terminal", "iterm2", "iterm", "warp", "alacritty", "kitty", "wezterm", "hyper", "ghostty",
        "windowsterminal", "windowsterminalpreview", "powershell", "pwsh", "cmd", "conhost", "openconsole",
        "wt", "wsl", "bash", "mintty",
        // The Start menu and its search run what is typed in them.
        "searchhost", "searchapp", "startmenuexperiencehost",
    ]

    /// Apps that run scripts or automations: opening one is treated like opening a terminal.
    public static let scriptRunnerBundleIdentifiers: Set<String> = [
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
    ]

    /// Executable base names (Windows) that run scripts or automations.
    public static let scriptRunnerExecutableNames: Set<String> = [
        "wscript", "cscript", "mshta", "rundll32",
    ]

    public static func isTerminal(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        if terminalBundleIdentifiers.contains(id) { return true }
        // Windows: the identifier reaching the gate is a resolved exe path
        // (e.g. C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe);
        // compare its executable stem against the terminal names.
        return terminalNames.contains(executableStem(ofPathLike: id))
    }

    /// A terminal or an app that runs scripts or automations.
    public static func runsCommands(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return isTerminal(id)
            || scriptRunnerBundleIdentifiers.contains(id)
            || scriptRunnerExecutableNames.contains(executableStem(ofPathLike: id))
    }

    /// Lowercased executable stem of a path-like identifier ("powershell.exe" -> "powershell").
    static func executableStem(ofPathLike identifier: String) -> String {
        let last = identifier.split(separator: "/").last.flatMap { $0.split(separator: "\\").last } ?? ""
        let stem = last.hasSuffix(".exe") ? last.dropLast(4) : Substring(last)
        return String(stem)
    }

    /// Executable base names (Windows) of the tools that change machine-wide settings.
    public static let systemToolExecutableNames: Set<String> = ["systemsettings", "regedit", "mmc", "control"]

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
        return systemToolDesktopNames.contains(id) || systemToolExecutableNames.contains(executableStem(ofPathLike: id))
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
        "1password", "onepassword", "bitwarden", "lastpass", "dashlane", "keepass", "keychain", "enpass", "nordpass",
        "proton-pass", "protonpass",
    ]

    public static let passwordManagerNames: Set<String> = [
        "1password", "bitwarden", "lastpass", "dashlane", "keychain access", "passwords", "senhas",
    ]

    public static func isPasswordManager(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return passwordManagerBundleIdentifiers.contains(id) || passwordManagerBundleNeedles.contains { id.contains($0) }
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

    /// The system's file manager: the Finder, the Explorer of Windows, or the one of the Linux desktop. It never quits.
    public static func isFileManager(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return id == "com.apple.finder" || fileManagerDesktopNames.contains(id) || (id.hasSuffix(".exe") && executableStem(ofPathLike: id) == "explorer")
    }

    /// A browser by bundle identifier: a known family, or the generic rule that a component of the identifier
    /// is or ends with "browser" (`com.ardia.browser`, `app.zen-browser.zen`, a new one tomorrow). An app
    /// wrongly taken as a browser only makes the gate stricter (its fields count as connected).
    public static func isBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) || browserDesktopNames.contains(id) { return true }
        if id.hasSuffix(".exe"), browserExecutableNames.contains(executableStem(ofPathLike: id)) { return true }
        return id.split(separator: ".").contains { $0.hasSuffix("browser") }
    }
}
