import CLinux
import Foundation
import Glibc
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// The files shared with the Windows layer (see `Package.swift`) call the parts of the system by the names they have there.
// These are the ones of Linux behind them.

public typealias WindowsScreenSource = LinuxScreenSource
public typealias WindowsAccessibilityReader = LinuxAccessibilityReader
public typealias WindowsInputDriver = LinuxInputDriver
public typealias WindowsApplicationController = LinuxApplicationController
public typealias WindowsCredentialStore = LinuxSecretStore
public typealias WindowsPermissionsProvider = LinuxPermissionsProvider
public typealias WindowsHardwareProfileProvider = LinuxHardwareProfileProvider
public typealias WindowsFrontApplicationWaiter = LinuxFrontApplicationWaiter
public typealias WindowsUIHost = LinuxUIHost
typealias WindowsShortcut = LinuxShortcut

func nativePath(_ url: URL) -> String { url.path }

/// File name without the folder. The programs here have no ending.
func executableStem(ofPath path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

/// Takes a malloc'd UTF-8 string from `CWinNative`.
func nativeString(_ text: UnsafeMutablePointer<CChar>?) -> String? {
    guard let text else { return nil }
    defer { free(text) }
    return String(cString: text)
}

/// Asks the browser for its page before the person ends the phrase: it builds the tree only when somebody wants it.
@discardableResult
func hiddenRects() -> Task<Void, Never> {
    Task { try? await LinuxAccessibilityReader(includeConsoleHostsAsOwn: false).wakePages() }
}

/// Waits for an application the turn opened to come to the front.
public struct LinuxFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let shell = GnomeShell(), deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            // A program that took long to open was told without its process.
            if let front = (try? await shell.state())?.front,
               front.pid == app.pid || app.pid == 0 && app.bundleID != nil && front.appRef.bundleID == app.bundleID { return true }
            if ContinuousClock.now >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

// MARK: - Safety gate

extension SessionGateEnrichment {
    public static func generalPasteboardText() -> String? { GnomeShell().copiedText() }
}

extension ApplicationDeclaration {
    /// The desktop file of each program says what it is for.
    @Sendable
    public static func installed(_ app: AppRef) async -> ApplicationDeclaration? {
        DesktopEntries.shared.entry(app.bundleID).flatMap { declaration(for: $0.categories) }
    }

    static func declaration(for categories: Set<String>) -> ApplicationDeclaration? {
        if !categories.isDisjoint(with: ["InstantMessaging", "Chat", "Email", "IRCClient", "VideoConference"]) {
            return .init(category: "public.app-category.social-networking")
        }
        if !categories.isDisjoint(with: ["TextEditor", "Office", "WordProcessor", "Spreadsheet", "Presentation", "IDE", "Graphics", "FileManager"]) {
            return .init(category: "public.app-category.productivity", editsDocuments: true)
        }
        return nil
    }
}

extension WebPageReader {
    @Sendable
    public static func read(_ app: AppRef) async -> WebPageFacts? {
        await LinuxAccessibilityReader(includeConsoleHostsAsOwn: false).page(of: app).map { WebPageFacts(url: $0.url, title: $0.title) }
    }
}

// MARK: - Browser history

/// Finds history databases by their shape in the person's folders.
enum BrowserHistorySources {
    static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let manager = FileManager.default
        func folders(in folder: URL) -> [URL] {
            ((try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter(\.hasDirectoryPath)
        }
        // Each snap and each Flatpak has a home of its own.
        let snaps = folders(in: home.appendingPathComponent("snap")).flatMap { [$0.appendingPathComponent("common"), $0.appendingPathComponent("current")] }
        let flatpaks = folders(in: home.appendingPathComponent(".var/app"))
        var found: [URL] = []
        // Chromium family: <product>/<profile>/History, with the vendor's folder around some.
        for root in [home.appendingPathComponent(".config")] + snaps + snaps.map({ $0.appendingPathComponent(".config") }) + flatpaks.map({ $0.appendingPathComponent("config") }) {
            for holder in folders(in: root).flatMap({ [$0] + folders(in: $0) }) {
                let name = holder.lastPathComponent
                if name == "Default" || name.hasPrefix("Profile ") || name == "opera" { found.append(holder.appendingPathComponent("History")) }
                for profile in folders(in: holder) where profile.lastPathComponent == "Default" || profile.lastPathComponent.hasPrefix("Profile ") {
                    found.append(profile.appendingPathComponent("History"))
                }
            }
        }
        // Firefox family: firefox/<profile>/places.sqlite.
        for root in [home] + snaps + flatpaks {
            for place in [".mozilla/firefox", ".config/mozilla/firefox", "config/mozilla/firefox", ".librewolf", ".zen"] {
                found += folders(in: root.appendingPathComponent(place)).map { $0.appendingPathComponent("places.sqlite") }
            }
        }
        var seen: Set<String> = []
        return found.map { $0.resolvingSymlinksInPath() }.filter { seen.insert($0.path).inserted && manager.fileExists(atPath: $0.path) }
    }
}
