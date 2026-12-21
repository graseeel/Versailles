import AppKit
import Testing
@testable import VersaillesMac

/// Shows the real panel and makes it key.
@Suite(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)) @MainActor
struct InvocationPanelWindowTests {
    @Test func panelBecomesKeyAndClearsMonitorsOnHide() async throws {
        let window = InvocationPanelWindow(model: InvocationPanelModel())
        window.show(onKey: {}, onCancel: {})
        #expect(window.isKeyForTesting)
        window.hide()
        #expect(!window.hasMonitorsForTesting)
    }
}
