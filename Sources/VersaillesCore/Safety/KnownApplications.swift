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

    // MARK: Password managers

    public static let passwordManagerBundleIdentifiers: Set<String> = ["com.apple.passwords"]

    /// Pieces of a bundle identifier that name a password manager, in any vendor's prefix.
    public static let passwordManagerBundleNeedles: [String] = [
        "1password", "onepassword", "bitwarden", "lastpass", "dashlane", "keepass", "keychain",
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

    /// The system's file manager: the Finder, or the Explorer of Windows. It never quits.
    public static func isFileManager(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return id == "com.apple.finder" || (id.hasSuffix(".exe") && executableStem(ofPathLike: id) == "explorer")
    }

    /// A browser by bundle identifier: a known family, or the generic rule that a component of the identifier
    /// is or ends with "browser" (`com.ardia.browser`, `app.zen-browser.zen`, a new one tomorrow). An app
    /// wrongly taken as a browser only makes the gate stricter (its fields count as connected).
    public static func isBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) { return true }
        if id.hasSuffix(".exe"), browserExecutableNames.contains(executableStem(ofPathLike: id)) { return true }
        return id.split(separator: ".").contains { $0.hasSuffix("browser") }
    }
}
