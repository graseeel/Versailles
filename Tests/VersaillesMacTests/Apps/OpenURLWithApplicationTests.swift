import AppKit
import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

/// Which app opens "abre o <navegador>, entra no YouTube…". Read from LaunchServices only; nothing
/// is opened. The Ardia exists only on the test Mac, so here it stands for "a browser that is not installed".
@Suite("open(url:with:) handler choice")
struct OpenURLWithApplicationTests {
    private let controller = WorkspaceApplicationController()
    private let search = URL(string: "https://www.youtube.com/results?search_query=jazz")!

    @Test(.enabled(if: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") != nil))
    func safariByBundleIdentifierOpensTheURL() throws {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: -1)
        let chosen = try #require(controller.handlerURL(for: search, application: safari))
        #expect(chosen.lastPathComponent == "Safari.app")
    }

    @Test func aBrowserThatIsNotInstalledFallsBackToTheDefault() {
        let ardia = AppRef(bundleID: "com.ardia.browser.not-installed-here", name: "Ardia", pid: -1)
        #expect(controller.handlerURL(for: search, application: ardia) == nil)
    }

    @Test(.enabled(if: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") != nil))
    func anAppThatIsNotABrowserFallsBackToTheDefault() {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: -1)
        #expect(controller.handlerURL(for: search, application: notes) == nil)
    }
}
