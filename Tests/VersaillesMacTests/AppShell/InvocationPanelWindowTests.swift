import AppKit
import Testing
@testable import VersaillesMac

@Suite @MainActor
struct InvocationPanelWindowTests {
    @Test func panelBecomesKeyAndClearsMonitorsOnHide() async throws {
        let window = InvocationPanelWindow(model: InvocationPanelModel())
        window.show(onKey: {}, onCancel: {})
        #expect(window.isKeyForTesting)
        window.hide()
        #expect(!window.hasMonitorsForTesting)
    }
}
