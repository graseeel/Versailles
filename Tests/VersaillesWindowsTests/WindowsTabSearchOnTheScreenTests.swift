import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

extension WindowsPillTests {
    @Test(.enabled(if: WindowsTestDesktop.hasScreen, "there is no desktop to touch"), .timeLimit(.minutes(2)))
    func theBrowserTabSearchSurfaceReadsTheRealWindow() async throws {
        let apps = WindowsApplicationController()
        let before = Set(applicationWindows().map { handleValue($0.handle) })
        let edge = try await apps.open(application: "Microsoft Edge")
        defer {
            for window in applicationWindows() where !before.contains(handleValue(window.handle)) && window.pid == edge.pid {
                PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            }
        }
        try await apps.open(url: URL(string: "https://example.com/")!, with: edge)
        let surface = WindowsTabSearchSurface()
        #expect(await surface.isInFront(edge))
        let title = await surface.windowTitle(of: edge)
        #expect(title?.isEmpty == false)
        let focus = await surface.focus(in: edge)
        if let focus {
            #expect(focus.id.isEmpty == false)
            #expect(focus.rawRole.isEmpty == false)
        }
    }
}

private enum WindowsTestDesktop {
    static let hasScreen: Bool = {
        var session: DWORD = 0
        guard ProcessIdToSessionId(GetCurrentProcessId(), &session), session != 0,
              let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else { return false }
        return CloseDesktop(desktop)
    }()
}
