import Foundation
import Testing
@testable import VersaillesCore

// N1: every line break in a typed text goes out as the Return key, so the gate has to see
// the Return the same way it sees `press(return)`.

private func messagingField() -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: "composer"),
        role: .textArea,
        rawRole: "AXTextArea",
        label: "Mensagem",
        frame: Rect(x: 0, y: 0, width: 300, height: 40),
        isEnabled: true,
        isFocused: true
    )
}

private func lineBreakContext(flows: Set<SensitiveFlow> = [.messaging]) -> SafetyContext {
    SafetyContext(
        target: TargetContext(
            app: AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", pid: 7),
            windowTitle: "geral",
            element: messagingField(),
            sensitiveFlows: flows
        ),
        now: Date(timeIntervalSince1970: 1)
    )
}

private func evaluate(_ action: Action, origin: ActionOrigin, flows: Set<SensitiveFlow> = [.messaging]) -> SafetyEvaluation {
    SafetyGate().evaluate(
        step: ActionStep(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000a1a1")!,
            action: action,
            origin: origin
        ),
        context: lineBreakContext(flows: flows),
        taint: .clean
    )
}

@Test func typedLineBreakInAChatIsJudgedLikePressingReturn() {
    let field = messagingField().id
    for origin in [ActionOrigin.user, .fastPath, .planner] {
        let pressed = evaluate(.press(try! KeyCombo(key: "return")), origin: origin)
        let typed = evaluate(.typeText(text: "oi\n", into: .element(field)), origin: origin)

        #expect(typed.verdict == pressed.verdict, "origin \(origin)")
        #expect(typed.risk == .high, "origin \(origin)")
        #expect(typed.reasons.contains(.send), "origin \(origin)")
    }
    let untrusted = evaluate(.typeText(text: "oi\n", into: .element(field)), origin: .untrusted)
    #expect(untrusted.verdict == .block)
}

@Test func confirmationSaysReturnWillBePressedAndHowManyTimes() {
    let field = messagingField().id
    let once = evaluate(.typeText(text: "oi\n", into: .element(field)), origin: .planner)
    // The gate names the key as the keyboard of this system does.
    let key = SystemNames.on(.current).returnKey
    #expect(once.summary.contains(localizedText("apertar \(key)", "press \(key)")))
    #expect(!once.summary.contains(localizedText("vezes", "times")))

    let thrice = evaluate(.typeText(text: "a\nb\r\nc\r", into: .element(field)), origin: .planner)
    #expect(thrice.summary.contains(localizedText("apertar \(key) 3 vezes", "press \(key) 3 times")))
    // The text is shown on one line, never with its line breaks.
    #expect(!thrice.summary.contains("a\nb"))
}

@Test func textWithoutLineBreakAndSetValueKeepTheirRisk() {
    let field = messagingField().id
    let plain = evaluate(.typeText(text: "oi", into: .element(field)), origin: .user)
    #expect(plain.risk == .low)
    #expect(plain.verdict == .allow)
    let key = SystemNames.on(.current).returnKey
    #expect(!plain.summary.contains(key))

    // setValue writes the break as text and presses no key.
    let value = evaluate(.setValue(field, value: "oi\n"), origin: .user)
    #expect(value.risk == .low)
    #expect(!value.summary.contains(key))
}

/// A change in the person's own text types only what is another, and none of its line breaks is a Return where that may send it.
@Test func aChangeInThePersonsOwnTextPressesNoReturn() {
    let draft = "Oi, Ana\nte vejo amanha\nabraço", better = "Oi, Ana\n\nte vejo amanhã\nabraço"
    func judged(_ placement: TextPlacement?, _ text: String, _ flows: Set<SensitiveFlow> = [.messaging], after taint: TaintState = .clean) -> SafetyEvaluation {
        var step = ActionStep(id: UUID(), action: .typeText(text: text, into: .element(messagingField().id)), origin: .planner)
        step.textPlacement = placement
        return SafetyGate().evaluate(step: step, context: lineBreakContext(flows: flows), taint: taint)
    }
    let theirs = judged(.instead(of: draft), better), key = SystemNames.on(.current).returnKey
    #expect(theirs.verdict == .allow && theirs.risk == .low && !theirs.reasons.contains(.send) && !theirs.summary.contains(key))
    // The same words as a text of its own, or in the place of the assistant's, do press it.
    for placement in [nil, TextPlacement.replacing(draft), .after(draft)] {
        let new = judged(placement, better)
        #expect(new.verdict == .confirm && new.reasons.contains(.send) && new.summary.contains(key))
    }
    // All of the new text is still looked at, whatever part of it is typed.
    let card = judged(.instead(of: "o cartao 4111 1111 1111 1111\nobrigado"), "o cartão 4111 1111 1111 1111\nobrigado")
    #expect(card.risk == .blocked && card.reasons.contains(.paymentOrIdentityData))
    // The draft was read from the screen for this, which asks nothing in a conversation. Where it does ask, only what changes is shown.
    let read = TaintState.contaminated(since: Date(timeIntervalSince1970: 1), reasons: [.externalInstructions])
    #expect(judged(.instead(of: draft), better, after: read).verdict == .allow)
    #expect(judged(.replacing(draft), better, after: read).verdict == .confirm)
    let form = judged(.instead(of: draft), better, [.sensitiveForm], after: read)
    #expect(form.verdict == .confirm && !form.summary.contains("Return"))
    #expect(form.shown?.contains("amanhã") == true && form.shown?.contains("abraço") == false)
}

@Test func textRiskStillWinsWhenItIsHigherThanTheReturn() {
    let field = messagingField().id
    // No sensitive flow and no URL: the Return alone is low, the card number is an absolute block (it was high before).
    let card = evaluate(.typeText(text: "4111 1111 1111 1111\n", into: .element(field)), origin: .user, flows: [])
    #expect(card.risk == .blocked)
    #expect(card.reasons.contains(.paymentOrIdentityData))
}

/// A line break nobody was shown is put before a new text only where the key, pressed there, asks nothing.
@Suite("Where Return only breaks the line")
struct PlainLineBreakTests {
    private static let conversation = AppRef(bundleID: "com.example.chat", name: "Conversas", pid: 8), notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 9)

    private static func isPlain(
        _ flows: Set<SensitiveFlow>, app: AppRef = conversation, role: ElementRole = .textArea, label: String = "Texto", height: Double = 400, isWebPage: Bool = false,
        isShell: Bool = false
    ) -> Bool {
        let field = ScreenElement(id: ElementID(rawValue: "f"), role: role, rawRole: role == .textArea ? "AXTextArea" : "AXTextField", label: label,
                                  frame: Rect(x: 0, y: 0, width: 600, height: height), isEnabled: true, isFocused: true, app: app)
        let target = TargetContext(app: app, windowTitle: "Ana", element: field, sensitiveFlows: flows, isShellSurface: isShell, isWebPage: isWebPage)
        return RiskClassifier.returnOnlyBreaksTheLine(in: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1)))
    }

    @Test func whereItSendsOrNobodyKnows() {
        #expect(!isPlainAnywhere([.messaging]), "a chat, however tall")
        #expect(!Self.isPlain([], isWebPage: true) && !Self.isPlain([.messaging], isWebPage: true) && !Self.isPlain([.messaging], app: Self.notes, isWebPage: true))
        #expect(!Self.isPlain([]), "it may be a chat")
        #expect(!Self.isPlain([.checkout]) && !Self.isPlain([.sensitiveForm]) && !Self.isPlain([.checkout, .plainReturn]))
        // No question is asked there, and the line is gone from the field all the same.
        #expect(!Self.isPlain([], app: Self.notes, role: .textField, label: "Buscar") && !Self.isPlain([.plainReturn], role: .textField, label: "Search"))
        #expect(!Self.isPlain([.plainReturn], app: AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 10), isShell: true))
    }

    private func isPlainAnywhere(_ flows: Set<SensitiveFlow>) -> Bool {
        [40.0, 119, 120, 480].contains { height in [Self.conversation, Self.notes].contains { Self.isPlain(flows, app: $0, height: height) } }
    }

    @Test func inAnEditorAndInAnEMail() {
        #expect(Self.isPlain([.documentEditing]) && Self.isPlain([.documentEditing, .plainReturn]) && Self.isPlain([], app: Self.notes))
        #expect(Self.isPlain([.messaging, .plainReturn]), "the text of an e-mail")
        // Asked about as before: what is said of the key says nothing of what goes to people.
        #expect(evaluate(.typeText(text: "oi\n", into: .element(messagingField().id)), origin: .planner, flows: [.messaging, .plainReturn]).verdict == .confirm)
    }
}
