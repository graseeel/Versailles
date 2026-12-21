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
    public static let terminalNames: Set<String> = [
        "terminal", "iterm2", "iterm", "warp", "alacritty", "kitty", "wezterm", "hyper", "ghostty",
    ]

    /// Apps that run scripts or automations: opening one is treated like opening a terminal.
    public static let scriptRunnerBundleIdentifiers: Set<String> = [
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
    ]

    public static func isTerminal(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return terminalBundleIdentifiers.contains(id)
    }

    /// A terminal or an app that runs scripts or automations.
    public static func runsCommands(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return terminalBundleIdentifiers.contains(id) || scriptRunnerBundleIdentifiers.contains(id)
    }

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

    /// A browser by bundle identifier: a known family, or the generic rule that a component of the identifier
    /// is or ends with "browser" (`com.ardia.browser`, `app.zen-browser.zen`, a new one tomorrow). An app
    /// wrongly taken as a browser only makes the gate stricter (its fields count as connected).
    public static func isBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased(), !id.isEmpty else { return false }
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) { return true }
        return id.split(separator: ".").contains { $0.hasSuffix("browser") }
    }
}
