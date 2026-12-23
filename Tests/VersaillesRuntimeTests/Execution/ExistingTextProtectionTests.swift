import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// Test 3.4 (21/12/2026): "escreve um rascunho de e-mail para a Maria … no TextEdit" with a document already open.
// The planner used `set-value` twice and the long text of that document was gone, without a question. A
// `set-value` on a multi-line field that already has text now keeps that text unless the request asks to
// replace it; a single-line field or an empty one is replaced as before.

private let textEdit = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 42)
private let existing = "Vida na Corte de Luís XIV\n\nO rei acordava às oito horas, cercado de cortesãos."
private let draft = "Olá, Maria,\nA reunião foi para quinta. Abraços,"

private func document(value: String?, role: ElementRole = .textArea, rawRole: String = "AXTextArea") -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: "d1"), role: role, rawRole: rawRole, value: value,
        frame: Rect(x: 50, y: 60, width: 600, height: 400), isEnabled: true, isFocused: true,
        actions: [], app: textEdit
    )
}

private struct Harness {
    let accessibility: FakeAccessibilityReader
    let executor: ActionExecutor
    let logSink = FakeLogSink()
    let element: ScreenElement

    init(element: ScreenElement) {
        self.element = element
        let snapshot = AccessibilitySnapshot(
            app: textEdit, windowTitle: "Sem título", elements: [element],
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000), focusedElement: element.id
        )
        accessibility = FakeAccessibilityReader(snapshots: [snapshot], frontmost: textEdit)
        executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: FakeApplicationController(runningApplications: [textEdit]),
            accessibility: accessibility,
            eventBus: EventBus(),
            configuration: ActionExecutorConfiguration(),
            clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) },
            logSink: logSink
        )
    }

    /// Runs a `set-value` the way the loop hands it over: marked from the person's request.
    func setValue(_ value: String, request: String) async -> ActionExecutionResult {
        let step = ExistingTextProtection.marked(
            ActionStep(id: UUID(), action: .setValue(element.id, value: value), origin: .planner),
            request: request
        )
        return await executor.executeStep(step, approvedTarget: element, approvedDropTarget: nil,
                                          approvedApplication: textEdit)
    }

    var writtenValues: [String?] { accessibility.recordedActions().map(\.value) }
}

@Suite("A set-value keeps the text a document already has")
struct ExistingTextProtectionTests {
    @Test func aDraftIntoAnOpenDocumentIsWrittenAfterItsTextNotOverIt() async {
        let harness = Harness(element: document(value: existing))
        let result = await harness.setValue(
            draft, request: "escreve um rascunho de e-mail para a Maria avisando que a reunião foi para quinta, no TextEdit"
        )
        #expect(result.outcome == .success)
        #expect(harness.writtenValues == [existing + "\n\n" + draft])
        #expect(harness.logSink.records().contains { $0.message.contains("set-value converted to append") })
    }

    @Test func theSecondSetValueOfTheSameTurnAlsoKeepsTheText() async {
        // 3.4 ran `set-value` twice; each one must keep what is there.
        let harness = Harness(element: document(value: existing))
        _ = await harness.setValue(draft, request: "escreve um rascunho no TextEdit")
        let second = await harness.setValue("Até lá!", request: "escreve um rascunho no TextEdit")
        #expect(second.outcome == .success)
        let last = harness.writtenValues.last ?? nil
        #expect(last?.hasPrefix(existing) == true, "\(String(describing: last))")
        #expect(last?.hasSuffix("Até lá!") == true)
    }

    @Test func askingToReplaceTheTextReplacesIt() async {
        for request in [
            "substitui o texto do documento por um rascunho para a Maria",
            "apaga o texto e escreve um rascunho para a Maria",
            "troca o texto por um aviso da reunião",
            "replace the text with a note to Maria",
            "clear the document and write a note to Maria",
        ] {
            let harness = Harness(element: document(value: existing))
            let result = await harness.setValue(draft, request: request)
            #expect(result.outcome == .success, "\(request)")
            #expect(harness.writtenValues == [draft], "\(request)")
        }
    }

    @Test func anEmptyDocumentAndASingleLineFieldAreSetAsBefore() async {
        for value in ["", "  \n", nil] as [String?] where value != nil {
            let harness = Harness(element: document(value: value))
            #expect(await harness.setValue(draft, request: "escreve um rascunho").outcome == .success)
            #expect(harness.writtenValues == [draft])
        }
        let field = Harness(element: document(value: "Maria Silva", role: .textField, rawRole: "AXTextField"))
        #expect(await field.setValue("João Teste", request: "preenche o nome com João Teste").outcome == .success)
        #expect(field.writtenValues == ["João Teste"])
    }

    @Test func aValueThatAlreadyKeepsTheTextIsNotDoubled() async {
        let harness = Harness(element: document(value: existing))
        _ = await harness.setValue(existing + "\n\n" + draft, request: "acrescenta um rascunho no fim")
        #expect(harness.writtenValues == [existing + "\n\n" + draft])
    }

    @Test func aMultiLineFieldWhoseTextCannotBeReadIsRefusedWithAClearReason() async {
        let harness = Harness(element: document(value: nil))
        let result = await harness.setValue(draft, request: "escreve um rascunho no TextEdit")
        guard case let .failed(reason) = result.outcome else {
            Issue.record("expected a refusal, got \(result.outcome)")
            return
        }
        #expect(reason == ExistingTextProtection.refusalReason)
        #expect(harness.writtenValues.isEmpty)
        #expect(!result.effectApplied)
    }

    @Test func thePlannerCannotGrantReplacementThroughTheStepJSON() throws {
        var step = ActionStep(id: UUID(), action: .setValue(ElementID(rawValue: "d1"), value: "x"), origin: .planner)
        step.userAskedToReplaceText = true
        let decoded = try JSONDecoder().decode(ActionStep.self, from: JSONEncoder().encode(step))
        #expect(decoded.userAskedToReplaceText == false)
        let forged = #"{"id":"\#(UUID().uuidString)","action":{"setValue":{"_0":"d1","value":"x"}},"origin":"planner","userAskedToReplaceText":true}"#
        if let forgedStep = try? JSONDecoder().decode(ActionStep.self, from: Data(forged.utf8)) {
            #expect(forgedStep.userAskedToReplaceText == false)
        }
    }

    @Test(arguments: ["elimina o texto", "elimine todo o conteúdo", "apaga o texto", "clear the text"])
    func requestsThatEraseTheTextAreRecognized(request: String) {
        #expect(ExistingTextProtection.requestAllowsReplacing(request))
    }

    @Test func requestsThatDoNotAskToReplaceAreRecognized() {
        for request in [
            "escreve um rascunho de e-mail para a Maria avisando que a reunião foi para quinta, no TextEdit",
            "no TextEdit, escreve um texto sobre Versalhes",
            "write a note to Maria in TextEdit",
            nil,
        ] as [String?] {
            #expect(!ExistingTextProtection.requestAllowsReplacing(request), "\(String(describing: request))")
        }
    }
}
