import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

// (20/12/2026) "hide the value" and "treat as a password field" used to be one decision.
//
// Any editable field without a textual label had its value hidden (privacy, still wanted) AND was put in
// `secureElementIDs`, so rule N1 refused every key and every typed text while it had focus. The body of a
// new note in Notes (and of a TextEdit document) is exactly such a field: Versailles could not write
// anywhere. These tests pin the split:
// - an unlabeled body keeps its value hidden but is NOT a secure field: typing and Cmd+N pass the gate;
// - every real secure signal still blocks: secure role/subrole (native and web `type=password`), secret
//   label on a plain role, secret context (sibling/ancestor), mask-only hints, unknown editable roles.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
private let textEdit = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 502)
private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 503)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

private let fieldFrame = Rect(x: 300, y: 80, width: 600, height: 500)

private func element(
    _ id: String,
    role: ElementRole,
    rawRole: String,
    subrole: String? = nil,
    title: String? = nil,
    label: String? = nil,
    value: String? = nil,
    placeholder: String? = nil,
    focused: Bool = false,
    parent: String? = nil,
    app: AppRef
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole,
        title: title, label: label, value: value, placeholder: placeholder,
        frame: focused ? fieldFrame : Rect(x: 0, y: 80, width: 280, height: 500),
        isEnabled: true, isFocused: focused, actions: [],
        parent: parent.map { ElementID(rawValue: $0) }, app: app
    )
}

/// The note body as Notes exposes it for a new note: a focused text area with no title, label or placeholder.
private func noteBody(value: String = "") -> ScreenElement {
    element("e7", role: .textArea, rawRole: "AXTextArea", value: value, focused: true, app: notes)
}

private func noteList() -> ScreenElement {
    element("e3", role: .list, rawRole: "AXTable", label: "Notas", app: notes)
}

private struct Screen {
    let snapshot: AccessibilitySnapshot
    let metadata: ObservationMetadata
    let focusedID: ElementID
}

/// Builds the snapshot and the metadata exactly as `ScreenObserver` publishes them.
private func screen(app: AppRef, _ elements: [ScreenElement]) -> Screen {
    let focused = elements.first(where: \.isFocused)!.id
    let snapshot = AccessibilitySnapshot(
        app: app, windowTitle: app.name, elements: elements,
        capturedAt: Date(timeIntervalSince1970: 1_700_000_000), focusedElement: focused
    )
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: .external(app), image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return Screen(snapshot: snapshot, metadata: metadata, focusedID: focused)
}

private func gate() -> SafetyStepGate {
    SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
        pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
    ), preferencesStore: InMemoryConfirmationPreferencesStore())
}

private func typeStep(_ text: String = "Lista de compras\nLeite") -> ActionStep {
    ActionStep(
        id: UUID(), action: .typeText(text: text, into: .focused), origin: .planner,
        provenance: StepProvenance(textFromScreen: false, snapshotGeneration: 1)
    )
}

private func pressStep(_ key: String, _ modifiers: Set<Modifier> = []) throws -> ActionStep {
    ActionStep(
        id: UUID(), action: .press(try KeyCombo(key: key, modifiers: modifiers)), origin: .planner,
        provenance: StepProvenance(textFromScreen: false, snapshotGeneration: 1)
    )
}

/// Evaluates through the coordinator's port (`StepGateContext`), the way a real turn does.
private func decide(_ step: ActionStep, on screen: Screen, withMetadata: Bool = true) async -> StepGateDecision {
    let metadata = withMetadata ? screen.metadata : nil
    let context = StepGateContext(
        snapshot: screen.snapshot,
        focusedApp: metadata?.focusedApp ?? screen.snapshot.app,
        focusedElement: metadata?.focusedElement,
        elementOwners: metadata?.elementOwners ?? [:],
        secureElementIDs: metadata?.secureElementIDs ?? [],
        focusedElementIsSecure: metadata?.focusedElementIsSecure ?? false,
        ownVersaillesElementIDs: metadata?.ownVersaillesElementIDs ?? [],
        now: Date(timeIntervalSince1970: 1_700_000_000),
        stepProvenance: step.provenance
    )
    return await gate().evaluate(step: step, context: context)
}

private func isBlocked(_ decision: StepGateDecision) -> Bool {
    if case .block = decision { return true }
    return false
}

@Suite("An unlabeled editable is hidden, not secure")
struct UnlabeledEditableIsNotSecureTests {
    // MARK: - The bug: an unlabeled body is not a password field

    @Test func anUnlabeledNoteBodyKeepsItsValueHiddenButIsNotMarkedSecure() {
        let notesScreen = screen(app: notes, [noteList(), noteBody(value: "Mercado")])
        let body = notesScreen.focusedID
        #expect(notesScreen.metadata.hiddenValueElementIDs.contains(body), "privacy: the value stays hidden")
        #expect(!notesScreen.metadata.secureElementIDs.contains(body))
        #expect(!notesScreen.metadata.focusedElementIsSecure)
        #expect(notesScreen.metadata.focusedElement?.isSecure == false)
    }

    @Test func typingInAnUnlabeledNoteBodyPassesTheGate() async throws {
        let notesScreen = screen(app: notes, [noteList(), noteBody()])
        let decision = await decide(typeStep(), on: notesScreen)
        #expect(!isBlocked(decision), "\(decision)")
    }

    @Test func cmdNWithTheFocusInAnUnlabeledNoteBodyPassesTheGate() async throws {
        let notesScreen = screen(app: notes, [noteList(), noteBody(value: "Mercado")])
        let decision = await decide(try pressStep("n", [.command]), on: notesScreen)
        #expect(!isBlocked(decision), "\(decision)")
    }

    @Test func typingInAnUnlabeledTextEditDocumentPassesTheGate() async throws {
        let document = screen(app: textEdit, [
            element("s1", role: .scrollArea, rawRole: "AXScrollArea", app: textEdit),
            element("d1", role: .textArea, rawRole: "AXTextArea", value: "", focused: true, parent: "s1", app: textEdit),
        ])
        #expect(!document.metadata.secureElementIDs.contains(document.focusedID))
        #expect(!isBlocked(await decide(typeStep(), on: document)))
    }

    @Test func aPointHitOnAnUnlabeledBodyIsNotSecureButOnASecureFieldItIs() {
        // Separate groups: a field right next to a password field is secured by the neighbor rule on purpose.
        var body = noteBody()
        body.parent = ElementID(rawValue: "s1")
        let elements = [
            element("s1", role: .scrollArea, rawRole: "AXScrollArea", app: notes),
            body,
            element("g2", role: .group, rawRole: "AXGroup", app: notes),
            element("pw", role: .textField, rawRole: "AXSecureTextField",
                    focused: false, parent: "g2", app: notes),
        ]
        var withFrames = elements
        withFrames[0].frame = nil
        withFrames[2].frame = nil
        withFrames[3].frame = Rect(x: 0, y: 0, width: 100, height: 20)
        let snapshot = AccessibilitySnapshot(
            app: notes, windowTitle: "Notas", elements: withFrames,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000), focusedElement: withFrames[1].id
        )
        let index = RawHitTestIndex(
            snapshot: snapshot, generation: 1,
            valueClassification: ObservationValuePolicy.classify(snapshot),
            ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
        )
        #expect(index.hitTest(Point(x: 500, y: 300))?.isSecure == false)
        #expect(index.hitTest(Point(x: 50, y: 10))?.isSecure == true)
    }

    // MARK: - Every real password field still blocks

    @Test func aRealSecureTextFieldBlocksTypingAndKeys() async throws {
        for (rawRole, subrole) in [("AXSecureTextField", nil), ("AXTextField", "AXSecureTextField")] as [(String, String?)] {
            let login = screen(app: notes, [
                element("pw", role: .textField, rawRole: rawRole, subrole: subrole, focused: true, app: notes),
            ])
            #expect(login.metadata.secureElementIDs.contains(login.focusedID))
            #expect(login.metadata.hiddenValueElementIDs.contains(login.focusedID))
            for withMetadata in [true, false] {
                #expect(isBlocked(await decide(typeStep("hunter2"), on: login, withMetadata: withMetadata)),
                        "\(rawRole)/\(subrole ?? "-") metadata=\(withMetadata)")
                #expect(isBlocked(await decide(try pressStep("n", [.command]), on: login, withMetadata: withMetadata)))
                #expect(isBlocked(await decide(try pressStep("v", [.command]), on: login, withMetadata: withMetadata)))
                #expect(isBlocked(await decide(try pressStep("return"), on: login, withMetadata: withMetadata)))
            }
        }
    }

    @Test func aPlainRoleFieldLabeledAsAPasswordBlocks() async throws {
        for label in ["Senha", "Password", "Nova senha", "Contraseña", "Mot de passe", "Passwort", "PIN", "CVV", "Código de verificação"] {
            let form = screen(app: safari, [
                element("pw", role: .textField, rawRole: "AXTextField", label: label, focused: true, app: safari),
            ])
            #expect(form.metadata.secureElementIDs.contains(form.focusedID), "\(label)")
            #expect(isBlocked(await decide(typeStep("hunter2"), on: form)), "\(label)")
            #expect(isBlocked(await decide(try pressStep("a", [.command]), on: form)), "\(label)")
        }
        // The gate's own classifier blocks the common terms even with no observer metadata at all.
        for label in ["Senha", "Password", "PIN", "CVV", "Contraseña", "Mot de passe", "Passwort"] {
            let form = screen(app: safari, [
                element("pw", role: .textField, rawRole: "AXTextField", label: label, focused: true, app: safari),
            ])
            #expect(isBlocked(await decide(typeStep("hunter2"), on: form, withMetadata: false)), "no metadata: \(label)")
        }
    }

    @Test func aWebPasswordInputExposedAsSecureBlocksEvenWithoutALabel() async throws {
        // `<input type=password>`: WebKit and Chromium expose AXTextField + subrole AXSecureTextField.
        let page = screen(app: safari, [
            element("web", role: .other, rawRole: "AXWebArea", title: "Entrar", app: safari),
            element("in", role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField",
                    focused: true, parent: "web", app: safari),
        ])
        #expect(page.metadata.secureElementIDs.contains(page.focusedID))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: page)))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: page, withMetadata: false)))
        #expect(isBlocked(await decide(try pressStep("v", [.command]), on: page)))
    }

    @Test func anUnlabeledFieldNextToAPasswordLabelOrInsideALoginGroupStillBlocks() async throws {
        let sibling = screen(app: safari, [
            element("g", role: .group, rawRole: "AXGroup", app: safari),
            element("t", role: .staticText, rawRole: "AXStaticText", value: "Senha", parent: "g", app: safari),
            element("in", role: .textField, rawRole: "AXTextField", focused: true, parent: "g", app: safari),
        ])
        #expect(sibling.metadata.secureElementIDs.contains(sibling.focusedID))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: sibling)))

        let ancestor = screen(app: safari, [
            element("g", role: .group, rawRole: "AXGroup", title: "Digite sua senha", app: safari),
            element("in", role: .textField, rawRole: "AXTextField", focused: true, parent: "g", app: safari),
        ])
        #expect(ancestor.metadata.secureElementIDs.contains(ancestor.focusedID))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: ancestor)))
    }

    @Test func maskOnlyHintsAndMaskedValuesStillBlockAnUnlabeledField() async throws {
        let masked: [ScreenElement] = [
            element("in", role: .textField, rawRole: "AXTextField", placeholder: "••••••", focused: true, app: safari),
            element("in", role: .textField, rawRole: "AXTextField", label: "***", focused: true, app: safari),
            element("in", role: .textField, rawRole: "AXTextField", value: "●●●●●●", focused: true, app: safari),
            element("in", role: .textField, rawRole: "AXTextField", label: "🔒", focused: true, app: safari),
        ]
        for field in masked {
            let form = screen(app: safari, [field])
            #expect(form.metadata.secureElementIDs.contains(form.focusedID), "\(field)")
            #expect(isBlocked(await decide(typeStep("hunter2"), on: form)), "\(field)")
        }
    }

    @Test func anUnlabeledFieldRightNextToAPasswordFieldStaysSecure() async throws {
        // "Confirm password" boxes are often unlabeled: the neighbor of a secure field is still secure.
        let form = screen(app: safari, [
            element("pw", role: .textField, rawRole: "AXSecureTextField", app: safari),
            element("confirm", role: .textField, rawRole: "AXTextField", focused: true, app: safari),
        ])
        #expect(form.metadata.secureElementIDs.contains(form.focusedID))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: form)))
    }

    @Test func anUnknownEditableRoleStaysSecure() async throws {
        // Not touched by this change: a custom editable role cannot be told apart from a custom password box.
        let custom = screen(app: safari, [
            element("in", role: .other, rawRole: "AXCustomInput", label: "Custom", focused: true, app: safari),
        ])
        #expect(custom.metadata.secureElementIDs.contains(custom.focusedID))
        #expect(isBlocked(await decide(typeStep("hunter2"), on: custom)))
    }

    @Test func secretsTypedIntoAnUnlabeledBodyAreStillBlocked() async throws {
        // The body is writable, but the secret-payload rule still guards what goes into it.
        let notesScreen = screen(app: notes, [noteList(), noteBody()])
        let decision = await decide(typeStep("sk-test00000000000000000000000000000000"), on: notesScreen)
        #expect(isBlocked(decision), "\(decision)")
    }
}
