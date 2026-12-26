import Foundation
import Testing
import VersaillesCore
import WinSDK
@testable import VersaillesWindows

/// With the others that use the desktop, one at a time.
extension WindowsPillTests {
    private static func settings(_ apps: WindowsApplicationController) -> WindowInfo? {
        apps.resolveApplication("Settings").flatMap(WindowsApplicationController.openWindow(of:))
    }

    private static func closeSettings(_ apps: WindowsApplicationController) async {
        if let window = settings(apps) { _ = PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0) }
        for _ in 0..<50 where settings(apps) != nil { try? await Task.sleep(for: .milliseconds(100)) }
    }

    @Test(.enabled(if: WindowsApplicationController.settingsHaveHeading, "the Settings before Windows 11 have no heading that says which page is open"))
    func aPageOfTheSettingsOpensInFrontWhateverPageWasThere() async throws {
        let apps = WindowsApplicationController()
        _ = apps.readAgain()
        await Self.closeSettings(apps)
        var headings: [String] = []
        // The page of the Wi-Fi is not there on a computer without it.
        let pages = Set(FastPathConfig.windowsSettingsPages.values).subtracting(["ms-settings:network-wifi"]).sorted()
        for page in pages + [pages[pages.count - 1]] {
            _ = try await apps.open(application: page)
            let window = try #require(Self.settings(apps))
            #expect(foregroundWindow()?.handle == window.handle)
            headings.append(try #require(WindowsAccessibilityReader.settingsHeading(in: window.handle)))
        }
        #expect(headings.last == headings.dropLast().last)
        #expect(Set(headings).count == pages.count, "\(zip(pages, headings).map { "\($0) \($1)" })")
        await Self.closeSettings(apps)
    }

    /// Windows says nothing when it has no such page: the window stays where it was, or opens on its first page.
    @Test(.enabled(if: WindowsApplicationController.settingsHaveHeading, "the Settings before Windows 11 have no heading that says which page is open"),
          arguments: [false, true])
    func aPageThatDoesNotOpenIsAFailure(settingsAreOpen: Bool) async throws {
        let apps = WindowsApplicationController()
        _ = apps.readAgain()
        await Self.closeSettings(apps)
        if settingsAreOpen { _ = try await apps.open(application: "ms-settings:sound") }
        await #expect(throws: VersaillesError.self) { _ = try await apps.open(settingsPage: "ms-settings:inventada") }
        await Self.closeSettings(apps)
    }
}
