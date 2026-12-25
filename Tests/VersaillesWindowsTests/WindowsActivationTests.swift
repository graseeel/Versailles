import CWinNative
import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

/// With the others that use the windows of the app, one at a time: there is only one of each.
extension WindowsPillTests {
    @Test func reopeningBringsSettingsInFrontOfAnotherApp() async throws {
        let host = WindowsUIHost()
        defer { host.stop() }
        let page = SettingsLine.encode([
            .window(title: "Janela de teste"),
            .page(.general, title: "Geral"),
            .row("Uma escolha"), .toggle("switch", true),
        ])
        host.onAction = { [weak host] action in
            if case .showRequested = action {
                host?.hideInvocation()
                host?.openSettings(page, section: .general)
            }
        }
        host.openSettings(page, section: .general)
        host.showInvocation(focusVoice: false)
        let settings = try #require(await opens("VersaillesSettingsWindow"))
        let bar = try #require(await opens("VersaillesInvocationBar"))
        defer {
            host.closeSettings()
            host.hideInvocation()
        }

        let notepad = try await WindowsApplicationController().open(application: "Notepad")
        defer {
            for window in applicationWindows().filter({ $0.pid == notepad.pid }) {
                PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            }
        }
        let other = try #require(largestVisibleWindow(pid: notepad.pid))
        try #require(await WindowsApplicationController.bringForward(other.handle))
        #expect(GetForegroundWindow() == other.handle)

        // A second click on the app icon asks the running process for Settings.
        versailles_win_ui_open_running()
        try #require(await comesForward(settings))

        // Opening after an installer uses the same visible Settings path.
        try #require(await WindowsApplicationController.bringForward(other.handle))
        host.openSettings(page, section: .general)
        try #require(await comesForward(settings))
        #expect(!IsWindowVisible(bar) || GetForegroundWindow() != bar)
    }

    private func opens(_ className: String) async -> HWND? {
        for _ in 0..<100 {
            if let window = ownWindow(className) { return window }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private func comesForward(_ window: HWND) async -> Bool {
        for _ in 0..<100 {
            if GetForegroundWindow() == window { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
