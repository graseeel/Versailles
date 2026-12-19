import Foundation
import Testing
import VersaillesCore

private func makeJournalStep(_ action: Action) -> ActionStep {
    ActionStep(id: UUID(), action: action, origin: .planner)
}

@Suite("ActionJournal")
struct ActionJournalTests {
    @Test func setValueWithPreviousValueIsUndoableWithoutExposingValue() async throws {
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e10")
        let step = makeJournalStep(.setValue(element, value: "new-secret-value"))

        let entry = await journal.record(
            step: step,
            outcome: .success,
            duration: .milliseconds(12),
            previousValue: "old-secret-value"
        )

        #expect(entry.isUndoable)
        #expect(entry.undoStrategy == .restoreValue(element))
        #expect(entry.duration == .milliseconds(12))
        #expect(await journal.undoAction(for: entry.id) == .setValue(element, value: "old-secret-value"))

        let json = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        var dumped = ""
        dump(entry, to: &dumped)
        for surface in [entry.redactedSummary, entry.description, entry.debugDescription, dumped, json] {
            #expect(!surface.contains("new-secret-value"))
            #expect(!surface.contains("old-secret-value"))
        }

        let popped = await journal.popUndo()
        #expect(popped?.entry.id == entry.id)
        #expect(popped?.action == .setValue(element, value: "old-secret-value"))
        #expect(await journal.popUndo() == nil)
    }

    @Test func setValueWithoutPreviousValueIsNotUndoable() async {
        let journal = ActionJournal()
        let entry = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e10"), value: "new")),
            outcome: .success,
            duration: .milliseconds(5),
            previousValue: nil
        )

        #expect(!entry.isUndoable)
        if case .none = entry.undoStrategy {
            #expect(true)
        } else {
            Issue.record("Expected non-undoable strategy, got \(entry.undoStrategy)")
        }
    }

    @Test func previousValueAbove4KBIsNotUndoable() async {
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e10")
        let oversized = String(repeating: "a", count: 4_097)
        let exactLimit = String(repeating: "b", count: 4_096)

        let tooLarge = await journal.record(
            step: makeJournalStep(.setValue(element, value: "new")),
            outcome: .success,
            duration: .milliseconds(5),
            previousValue: oversized
        )
        #expect(!tooLarge.isUndoable)
        #expect(await journal.undoAction(for: tooLarge.id) == nil)

        let fits = await journal.record(
            step: makeJournalStep(.setValue(element, value: "new")),
            outcome: .success,
            duration: .milliseconds(5),
            previousValue: exactLimit
        )
        #expect(fits.isUndoable)
        #expect(await journal.undoAction(for: fits.id) == .setValue(element, value: exactLimit))
    }

    @Test func typeTextUsesCommandZUndoShortcut() async throws {
        let journal = ActionJournal()
        let expectedUndo = try KeyCombo(key: "z", modifiers: [.command])
        let text = "Olá, mundo"
        let entry = await journal.record(
            step: makeJournalStep(.typeText(text: text, into: .element(ElementID(rawValue: "e7")))),
            outcome: .success,
            duration: .milliseconds(20)
        )

        #expect(entry.isUndoable)
        #expect(entry.undoStrategy == .pressUndoShortcut(expectedUndo))
        #expect(await journal.undoAction(for: entry.id) == .press(expectedUndo))
        #expect(entry.redactedLine == "type (\(text.count) chars) @e7")
        #expect(!entry.redactedSummary.contains(text))
    }

    @Test func emptyTypeTextIsMarkedNotUndoable() async {
        let journal = ActionJournal()
        let entry = await journal.record(
            step: makeJournalStep(.typeText(text: "", into: nil)),
            outcome: .success,
            duration: .milliseconds(1)
        )

        #expect(!entry.isUndoable)
    }

    @Test func nonUndoableActionsAreMarkedNotUndoable() async throws {
        let journal = ActionJournal()
        let url = try #require(URL(string: "https://example.com"))
        let actions: [Action] = [
            .click(target: .point(Point(x: 10, y: 20)), button: .left, count: 1),
            .moveMouse(to: Point(x: 5, y: 5)),
            .drag(from: Point(x: 0, y: 0), to: Point(x: 50, y: 50)),
            .scroll(target: .focused, dx: 0, dy: -100),
            .press(try KeyCombo(key: "return")),
            .openApplication(name: "Safari"),
            .openURL(url),
            .activate(AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 99)),
            .performElementAction(ElementID(rawValue: "e1"), name: "AXPress"),
            .wait(milliseconds: 50),
        ]

        for action in actions {
            let entry = await journal.record(
                step: makeJournalStep(action),
                outcome: .success,
                duration: .milliseconds(2)
            )
            #expect(!entry.isUndoable)
            #expect(await journal.undoAction(for: entry.id) == nil)
        }
        #expect(await journal.count() == actions.count)
        #expect(await journal.lastUndoable() == nil)
    }

    @Test func failedAndCancelledActionsWithoutEffectAreNotUndoable() async {
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e3")
        let failed = await journal.record(
            step: makeJournalStep(.setValue(element, value: "x")),
            outcome: .failed(reason: "boom"),
            duration: .milliseconds(3),
            previousValue: "orig",
            effectApplied: false
        )
        let cancelled = await journal.record(
            step: makeJournalStep(.typeText(text: "hello", into: nil)),
            outcome: .cancelled,
            duration: .milliseconds(4),
            interruptSource: .userMouse,
            effectApplied: false
        )

        #expect(!failed.isUndoable)
        #expect(!cancelled.isUndoable)
        #expect(cancelled.interruptSource == .userMouse)
        #expect(await journal.popUndo() == nil)
    }

    @Test func appliedActionInterruptedByCancellationRemainsUndoable() async {
        let journal = ActionJournal()
        let element = ElementID(rawValue: "e3")
        let entry = await journal.record(
            step: makeJournalStep(.setValue(element, value: "new")),
            outcome: .cancelled,
            duration: .milliseconds(15),
            interruptSource: .escapeKey,
            previousValue: "orig",
            effectApplied: true
        )

        #expect(entry.isUndoable)
        #expect(entry.interruptedAfterApply)
        #expect(entry.redactedSummary.contains("interrupted after apply(escapeKey)"))
        #expect(await journal.undoAction(for: entry.id) == .setValue(element, value: "orig"))
    }

    @Test func popUndoSkipsNonUndoableEntriesAndReturnsMostRecentUndoable() async throws {
        let journal = ActionJournal()
        let e1 = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e1"), value: "b")),
            outcome: .success,
            duration: .milliseconds(2),
            previousValue: "a"
        )
        let e2 = await journal.record(
            step: makeJournalStep(.typeText(text: "hi", into: nil)),
            outcome: .success,
            duration: .milliseconds(2)
        )
        _ = await journal.record(
            step: makeJournalStep(.click(target: .point(Point(x: 1, y: 1)), button: .left, count: 1)),
            outcome: .success,
            duration: .milliseconds(2)
        )

        let first = await journal.popUndo()
        #expect(first?.entry.id == e2.id)
        #expect(first?.action == .press(try KeyCombo(key: "z", modifiers: [.command])))

        let second = await journal.popUndo()
        #expect(second?.entry.id == e1.id)
        #expect(second?.action == .setValue(ElementID(rawValue: "e1"), value: "a"))

        #expect(await journal.popUndo() == nil)
    }

    @Test func maxEntriesDropsOldestRecords() async {
        let journal = ActionJournal(maxEntries: 2)
        let first = await journal.record(
            step: makeJournalStep(.wait(milliseconds: 1)),
            outcome: .success,
            duration: .milliseconds(1)
        )
        let second = await journal.record(
            step: makeJournalStep(.wait(milliseconds: 2)),
            outcome: .success,
            duration: .milliseconds(2)
        )
        let third = await journal.record(
            step: makeJournalStep(.wait(milliseconds: 3)),
            outcome: .success,
            duration: .milliseconds(3)
        )

        let retained = await journal.entries()
        #expect(retained.map(\.id) == [second.id, third.id])
        #expect(!retained.contains(where: { $0.id == first.id }))
    }

    @Test func maxBytesDropsOldestEntriesAndReleasesUndoPayloads() async {
        let journal = ActionJournal(maxEntries: 100, maxBytes: 2_500)
        let payload = String(repeating: "x", count: 1_000)

        let e1 = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e1"), value: "a")),
            outcome: .success,
            duration: .milliseconds(1),
            previousValue: payload
        )
        let e2 = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e2"), value: "b")),
            outcome: .success,
            duration: .milliseconds(1),
            previousValue: payload
        )
        let e3 = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e3"), value: "c")),
            outcome: .success,
            duration: .milliseconds(1),
            previousValue: payload
        )

        let retained = await journal.entries()
        #expect(await journal.retainedBytes() <= 2_500)
        #expect(!retained.contains(where: { $0.id == e1.id }))
        #expect(await journal.undoAction(for: e1.id) == nil)
        #expect(retained.contains(where: { $0.id == e3.id }))
        _ = e2
    }

    @Test func sensitivePortugueseTextAndCardNeverAppearInSummaryDescriptionDumpOrJSON() async throws {
        let journal = ActionJournal()
        let password = "minha senha e hunter2-super-secreta"
        let card = "4111 1111 1111 1111"
        let cpf = "123.456.789-00"
        let bearer = "sk-secret-1234567890"
        let previousCard = "4222 2222 2222 2222"

        let e1 = await journal.record(
            step: makeJournalStep(.typeText(text: password, into: .element(ElementID(rawValue: "e7")))),
            outcome: .success,
            duration: .milliseconds(1)
        )
        let e2 = await journal.record(
            step: makeJournalStep(.setValue(ElementID(rawValue: "e9"), value: card)),
            outcome: .success,
            duration: .milliseconds(1),
            previousValue: previousCard
        )
        let e3 = await journal.record(
            step: makeJournalStep(.typeText(text: cpf, into: nil)),
            outcome: .success,
            duration: .milliseconds(1)
        )
        let e4 = await journal.record(
            step: makeJournalStep(.typeText(text: "Authorization: Bearer \(bearer)", into: nil)),
            outcome: .success,
            duration: .milliseconds(1)
        )

        #expect(e1.redactedSummary == "type (\(password.count) chars) @e7 -> success [undoable]")
        #expect(e2.redactedSummary == "set-value @e9 (\(card.count) chars) -> success [undoable]")

        let allEntries = await journal.entries()
        let json = String(decoding: try JSONEncoder().encode(allEntries), as: UTF8.self)
        var dumped = ""
        dump(allEntries, to: &dumped)

        let forbidden = [password, "hunter2", card, previousCard, cpf, bearer]
        // Short digit fragments ("4111", "4222") would have matched the card prefixes,
        // but they also occur by chance inside random UUIDs and the recordedAt
        // timestamp that JSONEncoder/dump emit (a fixed-UUID/date probe containing
        // "4111" fails both surfaces together, which was the intermittent CI
        // failure). Scrub those non-secret fields from the text before scanning
        // for the fragments, so the check stays deterministic without weakening
        // the privacy proof: if redaction ever let the card number through, the
        // fragments still appear outside UUID/date fields and fail the test.
        let shortFragments = ["4111", "4222"]
        let uuidPattern = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
        let datePattern = "\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2} [+-]\\d{4}|\\d+\\.\\d+"
        func scrubbed(_ text: String) -> String {
            var result = text
            if let uuidRegex = try? NSRegularExpression(pattern: uuidPattern),
               let dateRegex = try? NSRegularExpression(pattern: datePattern) {
                result = uuidRegex.stringByReplacingMatches(
                    in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "<id>"
                )
                result = dateRegex.stringByReplacingMatches(
                    in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "<date>"
                )
            }
            return result
        }
        for entry in [e1, e2, e3, e4] {
            for secret in forbidden {
                #expect(!entry.redactedSummary.contains(secret))
                #expect(!entry.description.contains(secret))
            }
            for fragment in shortFragments {
                #expect(!scrubbed(entry.redactedSummary).contains(fragment))
                #expect(!scrubbed(entry.description).contains(fragment))
            }
        }
        let scrubbedJSON = scrubbed(json)
        let scrubbedDumped = scrubbed(dumped)
        for secret in forbidden {
            #expect(!json.contains(secret))
            #expect(!dumped.contains(secret))
        }
        for fragment in shortFragments {
            #expect(!scrubbedJSON.contains(fragment))
            #expect(!scrubbedDumped.contains(fragment))
        }
    }
}
