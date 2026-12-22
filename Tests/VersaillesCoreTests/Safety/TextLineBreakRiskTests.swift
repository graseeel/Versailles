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
    #expect(once.summary.contains(localizedText("apertar Return", "press Return")))
    #expect(!once.summary.contains(localizedText("vezes", "times")))

    let thrice = evaluate(.typeText(text: "a\nb\r\nc\r", into: .element(field)), origin: .planner)
    #expect(thrice.summary.contains(localizedText("apertar Return 3 vezes", "press Return 3 times")))
    // The text is shown on one line, never with its line breaks.
    #expect(!thrice.summary.contains("a\nb"))
}

@Test func textWithoutLineBreakAndSetValueKeepTheirRisk() {
    let field = messagingField().id
    let plain = evaluate(.typeText(text: "oi", into: .element(field)), origin: .user)
    #expect(plain.risk == .low)
    #expect(plain.verdict == .allow)
    #expect(!plain.summary.contains("Return"))

    // setValue writes the break as text and presses no key.
    let value = evaluate(.setValue(field, value: "oi\n"), origin: .user)
    #expect(value.risk == .low)
    #expect(!value.summary.contains("Return"))
}

@Test func textRiskStillWinsWhenItIsHigherThanTheReturn() {
    let field = messagingField().id
    // No sensitive flow and no URL: the Return alone is low, the card number is an absolute block (it was high before).
    let card = evaluate(.typeText(text: "4111 1111 1111 1111\n", into: .element(field)), origin: .user, flows: [])
    #expect(card.risk == .blocked)
    #expect(card.reasons.contains(.paymentOrIdentityData))
}
