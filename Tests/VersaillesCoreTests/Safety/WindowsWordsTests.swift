import Foundation
import Testing
import VersaillesTestSupport
@testable import VersaillesCore

/// The questions and refusals of the gate, as a person on Windows reads them. Checked on either machine.
@Suite("Gate sentences on Windows")
struct WindowsWordsTests {
    private static let explorer = AppRef(bundleID: "com.apple.finder", name: "Explorador de Arquivos", pid: 310)
    private static let editor = AppRef(bundleID: "com.example.ardia", name: "Ardia", pid: 900)

    private func context(_ app: AppRef, role: ElementRole, label: String, selected: Int? = nil) -> SafetyContext {
        var context = SafetyContext(
            target: TargetContext(app: app, windowTitle: nil, element: ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", label: label, app: app)),
            now: Date(timeIntervalSince1970: 1)
        )
        context.target.surroundings.selectedItems = selected.map { .init(count: $0, firstName: "convite.png") }
        return context
    }

    private func press(_ key: String, _ modifiers: Set<Modifier>) throws -> Action { .press(try KeyCombo(key: key, modifiers: modifiers)) }

    @Test("A question says the keys that will be typed, by the names on a PC's keyboard",
          arguments: [["pt-BR"], ["en-US"]])
    func theKeys(languages: [String]) throws {
        let field = context(Self.editor, role: .textArea, label: "Texto")
        let save = try press("s", [.command, .shift])
        let onWindows = ConfirmationQuestion.text(for: save, context: field, preferredLanguages: languages, on: .windows)
        #expect(onWindows.contains("Ctrl+Shift+S"), "\(onWindows)")
        #expect(MacWords.found(in: onWindows).isEmpty, "\(onWindows)")
        #expect(ConfirmationQuestion.text(for: save, context: field, preferredLanguages: languages, on: .mac).contains("⇧⌘S"))
    }

    @Test("Deleting a file speaks of the Recycle Bin", arguments: [["pt-BR"], ["en-US"]])
    func theRecycleBin(languages: [String]) throws {
        let list = context(Self.explorer, role: .row, label: "convite.png", selected: 1)
        for action in [try press("delete", [.command]), try press("delete", [.command, .shift])] {
            let question = ConfirmationQuestion.text(for: action, context: list, preferredLanguages: languages, on: .windows)
            #expect(question.contains("Lixeira") || question.contains("Recycle Bin"), "\(question)")
            #expect(MacWords.found(in: question).isEmpty, "\(question)")
        }
    }

    @Test("Text that goes with a line break says Enter", arguments: [["pt-BR"], ["en-US"]])
    func theEnterKey(languages: [String]) {
        let field = context(Self.editor, role: .textField, label: "Mensagem")
        let question = ConfirmationQuestion.text(for: .typeText(text: "bom dia\n", into: nil), context: field, preferredLanguages: languages, on: .windows)
        #expect(question.contains("Enter"), "\(question)")
        #expect(MacWords.found(in: question).isEmpty, "\(question)")
    }

    @Test("A refusal names Windows and its keys", arguments: [["pt-BR"], ["en-US"]])
    func refusals(languages: [String]) throws {
        let step = ActionStep(id: UUID(), action: try press("s", [.command]), origin: .planner)
        let refusals = [SafetyReason.permissionDialog, .permanentDelete].map {
            SafetyBlockMessage.message(
                for: SafetyEvaluation(verdict: .block, risk: .high, reasons: [$0], summary: "", requiresPhysicalConfirmation: false,
                                      voiceConfirmationAllowed: false, sessionRememberAllowed: false),
                step: step, preferredLanguages: languages, on: .windows)
        }
        #expect(refusals[0].contains("Windows"), "\(refusals[0])")
        #expect(refusals[1].contains("Ctrl+S"), "\(refusals[1])")
        for refusal in refusals { #expect(MacWords.found(in: refusal).isEmpty, "\(refusal)") }
    }

    @Test("A program that does not open is Windows's to open", arguments: [["pt-BR"], ["en-US"]])
    func openingAProgram(languages: [String]) throws {
        let reason = ApplicationOpenFailure.launchFailedReason("Ardia", detail: "teste")
        let message = try #require(ApplicationOpenFailure.userMessage(appName: "Ardia", reason: reason, preferredLanguages: languages, on: .windows))
        #expect(message.contains("Windows"), "\(message)")
        #expect(MacWords.found(in: message).isEmpty, "\(message)")
    }
}
