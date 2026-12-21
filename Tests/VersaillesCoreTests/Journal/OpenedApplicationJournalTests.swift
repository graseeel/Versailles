import Foundation
import Testing
import VersaillesCore

@Suite("OpenedApplicationJournal")
struct OpenedApplicationJournalTests {
    @Test func identityStaysOutOfCodedAndPrintedSurfaces() async throws {
        let journal = ActionJournal()
        let app = AppRef(bundleID: "com.apple.calculator", name: "Calculator", pid: 42)
        let step = ActionStep(
            id: UUID(),
            action: .openApplication(name: "Calculator"),
            origin: .fastPath
        )

        let entry = await journal.record(
            step: step,
            outcome: .success,
            duration: .milliseconds(2),
            openedApplication: app
        )

        #expect(entry.openedApplication == app)
        let data = try JSONEncoder().encode(entry)
        let json = String(decoding: data, as: UTF8.self)
        var dumped = ""
        dump(entry, to: &dumped)
        for surface in [entry.redactedSummary, entry.description, entry.debugDescription, dumped, json] {
            #expect(!surface.contains("com.apple.calculator"))
            #expect(!surface.contains("openedApplication"))
        }
        let decoded = try JSONDecoder().decode(JournalEntry.self, from: data)
        #expect(decoded.openedApplication == nil)
        #expect(decoded.redactedLine == entry.redactedLine)
    }
}
