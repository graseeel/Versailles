import Foundation
import Testing
@testable import VersaillesPlatform
import VersaillesCore
import VersaillesTestSupport

@Test func fakeAccessibilityReaderLoadsMailFixtureAndFiltersSnapshots() async throws {
    let reader = FakeAccessibilityReader()
    try reader.loadSnapshot(from: Data(contentsOf: fixtureURL("ax-mail.json")))

    let full = try await reader.snapshot(AccessibilityQuery(
        maxElements: 100,
        maxDepth: 10,
        interactiveOnly: false,
        includeOffscreen: true
    ))

    #expect(full.elements.count == 45)
    #expect(full.app.name == "Mail")
    #expect(full.windowTitle?.contains("Caixa de Entrada") == true)
    #expect(full.focusedElement == ElementID(rawValue: "e11"))
    #expect(!full.truncated)

    let interactive = try await reader.snapshot(AccessibilityQuery(
        maxElements: 7,
        maxDepth: 10,
        interactiveOnly: true,
        includeOffscreen: true,
        roles: [.button, .textField]
    ))

    #expect(interactive.elements.count == 7)
    #expect(interactive.truncated)
    #expect(interactive.elements.allSatisfy { $0.role == .button || $0.role == .textField })
}


private func fixtureURL(_ name: String) -> URL {
    var url = URL(fileURLWithPath: String(describing: #filePath))
    while url.lastPathComponent != "Tests" && url.pathComponents.count > 1 {
        url.deleteLastPathComponent()
    }
    return url.appendingPathComponent("Fixtures").appendingPathComponent(name)
}
