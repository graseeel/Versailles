import Foundation
import Testing
import VersaillesTestSupport
@testable import VersaillesCore

/// The questions and refusals of the gate, as a person on Windows reads them. Checked on either machine.
@Suite("Gate sentences on Windows")
struct WindowsWordsTests {
    /// As the application in front comes there: by the path of its program.
    private static let explorer = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 310)
    private static let editor = AppRef(bundleID: #"%localappdata%\ardia\ardia.exe"#, name: "Ardia", pid: 900)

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
        // Del, whichever of its names it comes by, and Ctrl+D.
        for action in [try press("forward-delete", []), try press("delete", [.command]), try press("d", [.command]), try press("d", [.control])] {
            let question = ConfirmationQuestion.text(for: action, context: list, preferredLanguages: languages, on: .windows)
            #expect(question == (languages == ["pt-BR"] ? "Mover “convite.png” para a Lixeira?" : "Move “convite.png” to the Recycle Bin?"))
        }
        // No key of Windows empties it: the question is about the key.
        let empty = ConfirmationQuestion.text(for: try press("delete", [.command, .shift]), context: list, preferredLanguages: languages, on: .windows)
        #expect(empty.contains("Ctrl+Shift+Backspace"), "\(empty)")
    }

    @Test("An item of a menu that deletes, sends or pays is asked about first, as on the Mac",
          arguments: ["Excluir", "Enviar", "Pagar", "Delete", "Send", "Pay"], HostSystem.allCases)
    func theMenuItemThatCommits(_ title: String, _ system: HostSystem) {
        func verdict(_ title: String, _ action: Action) -> SafetyVerdictKind {
            var context = context(Self.editor, role: .menuItem, label: title)
            context.target.system = system
            return SafetyGate().evaluate(step: ActionStep(id: UUID(), action: action, origin: .planner), context: context, taint: .clean,
                                         asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: "abre o menu Arquivo").verdict
        }
        let id = ElementID(rawValue: "e1")
        for action in [Action.click(target: .element(id), button: .left, count: 1), .performElementAction(id, name: "AXPress")] {
            #expect(verdict(title, action) == .confirm, "\(title) \(action)")
            #expect(verdict("Reproduzir", action) == .allow, "\(action)")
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

    @Test("No question the gate can put to somebody on Windows names a thing of the Mac", arguments: [["pt-BR"], ["en-US"]])
    func everyQuestion(languages: [String]) throws {
        var chosen = context(Self.editor, role: .textArea, label: "Texto")
        chosen.target.surroundings.selectedText = .something("trecho inventado")
        let contexts = [
            context(Self.explorer, role: .row, label: "convite.png", selected: 3), context(Self.editor, role: .textArea, label: "Texto"),
            context(Self.editor, role: .button, label: "Enviar"), chosen,
        ]
        var actions: [Action] = [
            .typeText(text: "bom dia\n", into: nil), .typeText(text: "a\nb\n", into: nil), .openApplication(name: "Bloco de Notas"),
            .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1), .setValue(ElementID(rawValue: "e1"), value: "x"),
        ]
        for key in ["delete", "forward-delete", "return", "a", "c", "v", "x", "z", "s", "q", "w", "comma", "up"] {
            for modifiers in [[], [.command], [.command, .shift], [.command, .option]] as [Set<Modifier>] {
                actions.append(try press(key, modifiers))
            }
        }
        for action in actions {
            for context in contexts {
                let questions = [
                    ConfirmationQuestion.text(for: action, context: context, preferredLanguages: languages, on: .windows),
                    ConfirmationQuestion.text(for: action, replacing: ("antigo", "novo"), context: context, preferredLanguages: languages, on: .windows),
                ] + [ConfirmationQuestion.shown(for: action, context: context, preferredLanguages: languages, on: .windows)].compactMap(\.self)
                for question in questions { #expect(MacWords.found(in: question).isEmpty, "\(question)") }
            }
        }
    }

    @Test("No refusal on Windows names a thing of the Mac", arguments: [["pt-BR"], ["en-US"]])
    func everyRefusal(languages: [String]) throws {
        let reasons: [SafetyReason] = [
            .secureField, .paymentOrIdentityData, .suspiciousScreenText, .grantOrApprove, .secretPayload, .secretExfiltration, .permissionDialog,
            .selfApproval, .payment, .purchase, .send, .submit, .sharing, .permanentDelete, .massDelete, .install, .shellReadOnly, .shellWrite,
            .shellNetwork, .remoteCodeExecution, .securityTampering, .catastrophicDestruction, .dangerousURLScheme, .customURLScheme,
            .passwordManager, .systemSettings, .upload, .download, .possibleDataLoss, .sensitiveFlow, .credentialAutofill,
            .authenticationApproval, .clipboardSecret, .clipboardSensitiveData, .clipboardBulkTransfer, .sensitiveDataInput,
            .personalDataInput, .urlDataExfiltration, .unresolvedEffectiveInput, .unknownTarget, .untrustedOrigin, .contaminatedSession,
            .injectionObserved, .injectionSuspected, .controlCharacter,
        ]
        let actions: [Action] = [
            try press("s", [.command]), try press("delete", [.command, .shift]), .typeText(text: "a\n", into: nil), .openApplication(name: "Bloco de Notas"),
        ]
        for reason in reasons {
            for action in actions {
                let refusal = SafetyBlockMessage.message(
                    for: SafetyEvaluation(verdict: .block, risk: .high, reasons: [reason], summary: "", requiresPhysicalConfirmation: false,
                                          voiceConfirmationAllowed: false, sessionRememberAllowed: false),
                    step: ActionStep(id: UUID(), action: action, origin: .planner), preferredLanguages: languages, on: .windows)
                #expect(MacWords.found(in: refusal).isEmpty, "\(reason): \(refusal)")
            }
        }
    }

    @Test("A program that does not open is Windows's to open", arguments: [["pt-BR"], ["en-US"]])
    func openingAProgram(languages: [String]) throws {
        let reason = ApplicationOpenFailure.launchFailedReason("Ardia", detail: "teste")
        let message = try #require(ApplicationOpenFailure.userMessage(appName: "Ardia", reason: reason, preferredLanguages: languages, on: .windows))
        #expect(message.contains("Windows"), "\(message)")
        #expect(MacWords.found(in: message).isEmpty, "\(message)")
    }
}
