import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

// Tests 1.5, 4.1 and 7.1 (21/12/2026): every planner click with Calculator in front was blocked with
// `reason=secureField`, and so was a `set-value` into the Nome field of a local form.
//
// Cause: `ObservationValuePolicy.classify` put in `secureElementIDs` (1) every element of an unknown role, such as
// the `AXUnknown` "Editar campo" that holds Calculator's focus, so rule N1 ("a secure field has focus") refused
// every click; and (2) every editable that had password text anywhere among its siblings, so "Nome" in a form
// that also has "Senha" counted as a password field. Both stay hidden for privacy; neither is secure any more.
// A real password field (`AXSecureTextField`, a secure subrole, web `type=password`, a password label, an
// unlabeled box beside "Senha", an unknown role that takes text) still blocks.

private let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 611)
private let ardia = AppRef(bundleID: "com.ardia.browser", name: "Ardia", pid: 612)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

private func node(
    _ id: String, _ role: ElementRole, _ rawRole: String, subrole: String? = nil,
    title: String? = nil, label: String? = nil, value: String? = nil,
    frame: Rect? = nil, focused: Bool = false, actions: [String] = [], parent: String? = nil, app: AppRef
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole,
        title: title, label: label, value: value, frame: frame, isEnabled: true, isFocused: focused,
        actions: actions, parent: parent.map { ElementID(rawValue: $0) }, app: app
    )
}

/// Calculator as the tester's read-only probe saw it: 20 plain buttons, the focus on an `AXUnknown` "Editar campo".
private func calculatorTree() -> [ScreenElement] {
    var elements = [
        node("w", .window, "AXWindow", title: "Calculadora", app: calculator),
        node("g", .group, "AXGroup", parent: "w", app: calculator),
        node("display", .other, "AXUnknown", label: "Editar campo", value: "-1.901",
             frame: Rect(x: 10, y: 40, width: 220, height: 60), focused: true, parent: "g", app: calculator),
    ]
    let labels = ["Apagar", "Mudar o sinal", "Porcentagem", "Dividir", "7", "8", "9", "Multiplicar", "4", "5",
                  "6", "Subtrair", "1", "2", "3", "Somar", "0", "Vírgula", "Igual a", "Abrir parênteses"]
    for (index, label) in labels.enumerated() {
        elements.append(node(
            "b\(index)", .button, "AXButton", label: label,
            frame: Rect(x: Double(10 + (index % 4) * 56), y: Double(110 + (index / 4) * 50), width: 50, height: 44),
            actions: ["AXPress"], parent: "g", app: calculator
        ))
    }
    return elements
}

/// The local test page as a browser exposes it: one form group, each input labeled by its `<label for>`.
private func formTree(focus: String) -> [ScreenElement] {
    [
        node("web", .other, "AXWebArea", title: "Página de teste", app: ardia),
        node("form", .group, "AXGroup", parent: "web", app: ardia),
        node("l1", .staticText, "AXStaticText", value: "Nome", parent: "form", app: ardia),
        node("nome", .textField, "AXTextField", title: "Nome", value: "",
             frame: Rect(x: 100, y: 100, width: 300, height: 24), focused: focus == "nome", parent: "form", app: ardia),
        node("l2", .staticText, "AXStaticText", value: "Senha", parent: "form", app: ardia),
        node("senha", .textField, "AXTextField", subrole: "AXSecureTextField", title: "Senha", value: "",
             frame: Rect(x: 100, y: 140, width: 300, height: 24), focused: focus == "senha", parent: "form", app: ardia),
        node("l3", .staticText, "AXStaticText", value: "Número do cartão", parent: "form", app: ardia),
        node("cartao", .textField, "AXTextField", title: "Número do cartão", value: "",
             frame: Rect(x: 100, y: 180, width: 300, height: 24), parent: "form", app: ardia),
        node("enviar", .button, "AXButton", title: "Enviar", frame: Rect(x: 100, y: 220, width: 80, height: 30),
             actions: ["AXPress"], parent: "form", app: ardia),
    ]
}

private struct Screen {
    let snapshot: AccessibilitySnapshot
    let metadata: ObservationMetadata
}

private func screen(_ app: AppRef, _ elements: [ScreenElement]) -> Screen {
    let snapshot = AccessibilitySnapshot(
        app: app, windowTitle: app.name, elements: elements,
        capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
        focusedElement: elements.first(where: \.isFocused)?.id
    )
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: .external(app), image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return Screen(snapshot: snapshot, metadata: metadata)
}

private func decide(_ action: Action, on screen: Screen) async -> StepGateDecision {
    let step = ActionStep(id: UUID(), action: action, origin: .planner,
                          provenance: StepProvenance(textFromScreen: false, snapshotGeneration: 1))
    let resolved: ScreenElement? = {
        switch action {
        case let .click(.element(id), _, _), let .setValue(id, _), let .performElementAction(id, _):
            return screen.snapshot.elements.first { $0.id == id }
        default:
            return nil
        }
    }()
    let metadata = screen.metadata
    let context = StepGateContext(
        snapshot: screen.snapshot,
        focusedApp: metadata.focusedApp,
        focusedElement: metadata.focusedElement,
        elementOwners: metadata.elementOwners,
        secureElementIDs: metadata.secureElementIDs,
        focusedElementIsSecure: metadata.focusedElementIsSecure,
        ownVersaillesElementIDs: metadata.ownVersaillesElementIDs,
        now: Date(timeIntervalSince1970: 1_700_000_000),
        resolvedElement: resolved,
        stepProvenance: step.provenance,
        isWebPage: screen.snapshot.app == ardia
    )
    let gate = SafetyStepGate(
        ownProcessIdentity: AgentProcessIdentity(pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"],
                                                 processNames: ["Versailles"]),
        preferencesStore: InMemoryConfirmationPreferencesStore()
    )
    return await gate.evaluate(step: step, context: context)
}

private func blockReason(_ decision: StepGateDecision) -> String? {
    if case let .block(reason) = decision { return reason }
    return nil
}

@Suite("No false secure field: Calculator and a plain Nome field")
struct FalseSecureFieldTests {
    // MARK: - Calculator (1.5, 4.1)

    @Test func calculatorsUnknownFocusedDisplayIsHiddenButNotSecure() {
        let calc = screen(calculator, calculatorTree())
        let display = ElementID(rawValue: "display")
        #expect(calc.metadata.hiddenValueElementIDs.contains(display), "privacy: an unknown role keeps its value hidden")
        #expect(!calc.metadata.secureElementIDs.contains(display))
        #expect(!calc.metadata.focusedElementIsSecure)
        #expect(calc.metadata.secureElementIDs.isEmpty, "\(calc.metadata.secureElementIDs)")
    }

    @Test func clickingCalculatorButtonsPassesTheGate() async {
        let calc = screen(calculator, calculatorTree())
        for id in ["b4", "b7", "b18"] {
            let click = Action.click(target: .element(ElementID(rawValue: id)), button: .left, count: 1)
            let decision = await decide(click, on: calc)
            #expect(blockReason(decision) == nil, "\(id): \(decision)")
            let press = Action.performElementAction(ElementID(rawValue: id), name: "AXPress")
            #expect(blockReason(await decide(press, on: calc)) == nil, "\(id) AXPress")
        }
    }

    @Test func typingDigitsIntoCalculatorPassesTheGate() async throws {
        let calc = screen(calculator, calculatorTree())
        #expect(blockReason(await decide(.press(try KeyCombo(key: "7")), on: calc)) == nil)
        #expect(blockReason(await decide(.typeText(text: "12*7+45/5-3=", into: .focused), on: calc)) == nil)
    }

    // MARK: - Form (7.1)

    @Test func nomeIsNotSecureWhileSenhaIs() {
        let form = screen(ardia, formTree(focus: "nome"))
        #expect(!form.metadata.secureElementIDs.contains(ElementID(rawValue: "nome")))
        #expect(form.metadata.secureElementIDs.contains(ElementID(rawValue: "senha")))
        #expect(!form.metadata.focusedElementIsSecure)
    }

    @Test func settingNomePassesButSenhaIsAlwaysBlocked() async {
        let form = screen(ardia, formTree(focus: "nome"))
        let nome = await decide(.setValue(ElementID(rawValue: "nome"), value: "João Teste"), on: form)
        #expect(blockReason(nome) == nil, "\(nome)")
        let senha = await decide(.setValue(ElementID(rawValue: "senha"), value: "12345"), on: form)
        #expect(blockReason(senha) != nil, "\(senha)")
    }

    @Test func withTheFocusInSenhaClicksAndKeysStayBlocked() async throws {
        let form = screen(ardia, formTree(focus: "senha"))
        #expect(form.metadata.focusedElementIsSecure)
        #expect(blockReason(await decide(.typeText(text: "12345", into: .focused), on: form)) != nil)
        #expect(blockReason(await decide(.press(try KeyCombo(key: "v", modifiers: [.command])), on: form)) != nil)
        let send = Action.click(target: .element(ElementID(rawValue: "enviar")), button: .left, count: 1)
        #expect(blockReason(await decide(send, on: form)) != nil, "N1: a click elsewhere while the password has focus")
    }

    @Test func theCardNumberFieldIsStillRefused() async {
        let form = screen(ardia, formTree(focus: "nome"))
        let card = await decide(.setValue(ElementID(rawValue: "cartao"), value: "4111 1111 1111 1111"), on: form)
        #expect(blockReason(card) != nil, "\(card)")
    }

    // MARK: - What still counts as secure

    @Test func anUnknownRoleThatTakesTextOrNamesASecretStaysSecure() {
        let cases: [ScreenElement] = [
            node("x", .other, "AXUnknown", label: "Editar campo", focused: true, actions: ["AXSetValue"], app: calculator),
            node("x", .other, "AXCustomInput", label: "Custom", focused: true, app: calculator),
            node("x", .other, "AXUnknown", label: "Senha", focused: true, app: calculator),
            node("x", .other, "AXUnknown", value: "●●●●", focused: true, app: calculator),
        ]
        for element in cases {
            let one = screen(calculator, [element])
            #expect(one.metadata.focusedElementIsSecure, "\(element)")
        }
    }
}
