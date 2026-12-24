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
    let input = FakeInputDriver()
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
            input: input,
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
    /// The whole text was selected and deleted, as a person does, so that Undo brings it back.
    var wasErased: Bool { if case let .press(combo)? = input.recordedPrimitives().last { combo.key == "delete" && combo.modifiers.isEmpty } else { false } }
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

    // MARK: - Emptying it

    private static func isMarked(_ request: String?, to value: String = "", inDoubt: Bool = false, mayBeNobody: Bool = false) -> Bool {
        ExistingTextProtection.marked(
            ActionStep(id: UUID(), action: .setValue(ElementID(rawValue: "d1"), value: value), origin: .planner),
            request: request, mayBeNobody: mayBeNobody, mayBeForAnother: inDoubt).userAskedToReplaceText
    }

    @Test("emptying the field they said, in any words", arguments: ["esvazia essa caixa", "esvazia esse campo", "tira tudo que eu escrevi", "clear this box", "empty the field"])
    func emptying(_ request: String) async {
        #expect(Self.isMarked(request))
        #expect(Self.isMarked(request, inDoubt: true), "the field is said")
        #expect(!Self.isMarked(request, mayBeNobody: true), "over the sound of this Mac")
        #expect(!Self.isMarked(request, to: "Outro texto"), "to empty is not to write something else over it")
        let harness = Harness(element: document(value: existing))
        #expect(await harness.setValue("", request: request).outcome == .success)
        #expect(harness.wasErased)
    }

    @Test("words that only point at it are enough from whoever is near, and not in doubt", arguments: ["esvazia isso", "empty it"])
    func pointingAtIt(_ request: String) {
        #expect(Self.isMarked(request))
        #expect(!Self.isMarked(request, inDoubt: true))
    }

    @Test("a blank value nobody asked for", arguments: ["esvazia a lixeira", "esvazia a caixa de entrada", "não esvazia essa caixa", "escreve um rascunho", "empty the trash", nil] as [String?])
    func notEmptying(_ request: String?) async {
        #expect(!Self.isMarked(request))
        let harness = Harness(element: document(value: existing))
        #expect(await harness.setValue("", request: request ?? "").outcome != .success)
        #expect(!harness.wasErased && harness.writtenValues.isEmpty)
    }

    // MARK: - What a model writes over it

    private typealias Protection = ExistingTextProtection
    private static let there = "Oi, time!\nA versão \u{201C}nova\u{201D} sai amanhã.\nAté lá."
    private static let field = ElementID(rawValue: "d1")

    private func place(_ action: Action, _ said: String, selected words: String? = nil, cursor: Protection.Cursor = .asTheyLeftIt, isATitle: Bool = false, mayBeNobody: Bool = false) -> Protection.Place {
        let range = words.flatMap { Self.there.range(of: $0) }.map { $0.lowerBound.utf16Offset(in: Self.there)..<$0.upperBound.utf16Offset(in: Self.there) }
        var asked = Protection.Asked(said, mayBeNobody: mayBeNobody, cursor: cursor)
        asked.isForATitle = isATitle
        return Protection.place(for: action, over: FieldText(whole: Self.there, selected: range ?? 0..<0), asked: asked)
    }

    @Test func aWholeNewVersionTakesThePlaceOfTheTextOnlyAsAskedFor() {
        let new = Self.there.replacingOccurrences(of: "amanhã", with: "sexta")
        #expect(place(.setValue(Self.field, value: new), "Troca amanhã por sexta.") == .at(.instead(of: Self.there)))
        #expect(place(.setValue(Self.field, value: "Oi, time!"), "Troca amanhã por sexta.") == .refused)
        #expect(place(.setValue(Self.field, value: "A Bia ligou."), "Coloca que a Bia ligou.") == .below)
        #expect(place(.setValue(Self.field, value: "Entrega"), "Põe o título Entrega.", isATitle: true) == .at(.atTop))
        #expect(place(.setValue(Self.field, value: "A Bia ligou."), "Substitui o texto por a Bia ligou.") == .at(.instead(of: Self.there)))
        #expect(place(.setValue(Self.field, value: new), "Troca amanhã por sexta.", mayBeNobody: true) == .asItIs)
        #expect(place(.setValue(Self.field, value: " "), "Troca amanhã por sexta.") == .asItIs)
    }

    /// "Substitui amanhã por sexta" asks for one word to be another, and "substitui o texto" for all of it.
    @Test(arguments: [("Substitui amanhã por sexta e deixa em negrito.", "sexta", false), ("Replace amanhã with sexta and make it bold.", "sexta", false), ("Substitui o texto por sexta.", "sexta", true)])
    func aPartTheyNameIsNotTheWholeText(_ said: String, _ new: String, _ isAll: Bool) {
        let asked = Protection.Asked(said, writing: FastPathEngine().writing(in: said, afterText: true))
        #expect(Protection.place(for: .setValue(Self.field, value: new), over: FieldText(whole: Self.there, selected: 0..<0), asked: asked) == (isAll ? .at(.instead(of: Self.there)) : .refused))
    }

    @Test func whatIsSelectedGivesWayOnlyAsAskedFor() {
        let line = "A versão \u{201C}nova\u{201D} sai amanhã."
        func typed(_ text: String) -> Action { .typeText(text: text, into: .focused) }
        #expect(place(typed("A versão \"nova\" sai sexta."), "Coloca sexta aí.", selected: line) == .at(.instead(of: line)))
        #expect(place(typed("Reunião"), "Substitui por reunião.", selected: line) == .at(.instead(of: line)))
        #expect(place(typed("A Bia ligou."), "Coloca que a Bia ligou.", selected: line) == .at(.ownLine))
        #expect(place(typed("A versão"), "Corrige isso.", selected: line) == .refused)
        // With only the cursor there, it goes where that is, apart from the words beside it. What the model begins with a blank or a sign is as it wants it.
        #expect(place(typed("A Bia ligou."), "Coloca que a Bia ligou.") == .at(.apart))
        for text in [" A Bia ligou.", "\nA Bia ligou.", ", e a Bia ligou.", "\u{201D}", "s", "ão"] { #expect(place(typed(text), "Coloca que a Bia ligou.") == .asItIs, "\(text)") }
        #expect(place(typed("A Bia ligou."), "Coloca que a Bia ligou.", cursor: .wrote) == .asItIs, "it goes on with its own text")
        // A sentence does not go on from words that end none; a name may.
        for (text, whole, wanted) in [("A Bia ligou.", "Comprar pão", TextPlacement.ownLine), ("A Bia ligou.", "Comprei o pão.", .apart), ("Bia Souza Lima", "Falei com a", .apart), ("hoje de manhã.", "Falei com a Bia", .apart)] {
            let end = whole.utf16.count, asked = Protection.Asked("Coloca isso aí.")
            #expect(Protection.place(for: typed(text), over: FieldText(whole: whole, selected: end..<end), asked: asked) == .at(wanted), "\(whole) \(text)")
        }
        #expect(place(typed("🌊"), "Coloca uma onda.") == .at(.apart) && place(typed("10"), "Coloca 10.") == .at(.apart))
        // The model went and selected a word to change it, and never a whole line of theirs.
        #expect(place(typed("sexta"), "Bota sexta aí.", selected: "amanhã", cursor: .selecting) == .at(.instead(of: "amanhã")))
        #expect(place(typed("sexta"), "Bota sexta aí.", selected: Self.there, cursor: .selecting) == .at(.ownLine))
        // What may be a sound of this Mac takes the place of nothing.
        #expect(place(typed("Reunião"), "Substitui por reunião.", selected: line, mayBeNobody: true) == .at(.afterSelected))
    }

    @Test func aTitleGoesAboveUnlessTheModelPutTheCursorThere() {
        let title = Action.typeText(text: "Entrega\n", into: .element(Self.field)), said = "Põe o título Entrega."
        for cursor in [Protection.Cursor.asTheyLeftIt, .clicked] {
            #expect(place(title, said, cursor: cursor, isATitle: true) == .at(.atTop) && place(title, said, selected: "Oi, time!", cursor: cursor, isATitle: true) == .at(.atTop))
        }
        #expect(place(title, said, cursor: .atTheTop, isATitle: true) == .at(.apart) && place(title, said, cursor: .wrote, isATitle: true) == .asItIs)
        #expect(place(.typeText(text: "Entrega\nOi", into: .focused), said, isATitle: true) == .at(.apart), "a title is one line")
    }

    @Test func theStepsOfARequestTellWhereTheCursorIs() throws {
        func after(_ key: String, _ modifiers: Set<Modifier> = []) throws -> Protection.Cursor? { Protection.Cursor(after: .press(try KeyCombo(key: key, modifiers: modifiers))) }
        #expect(try after("a", [.command]) == .selecting && after("up", [.shift]) == .selecting && after("right", [.shift, .option]) == .selecting)
        #expect(try after("up", [.command]) == .atTheTop && after("home", [.control]) == .atTheTop && after("up") == .clicked && after("down", [.command]) == .clicked)
        #expect(try after("return") == nil && after("b", [.command]) == nil)
        #expect(Protection.Cursor(after: .typeText(text: "oi", into: nil)) == .wrote && Protection.Cursor(after: .wait(milliseconds: 1)) == nil)
    }
}
