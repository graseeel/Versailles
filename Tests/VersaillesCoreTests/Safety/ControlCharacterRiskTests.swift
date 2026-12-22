import Foundation
import Testing
@testable import VersaillesCore

// R1: a control character typed as text can act as a key. U+0003, the keypad Enter, fired
// the action of a text field like Return. Only the line break and Tab stay allowed in typed text.

private func chatField() -> ScreenElement {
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

private func chatContext() -> SafetyContext {
    SafetyContext(
        target: TargetContext(
            app: AppRef(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", pid: 7),
            windowTitle: "geral",
            element: chatField(),
            sensitiveFlows: [.messaging]
        ),
        now: Date(timeIntervalSince1970: 1)
    )
}

private func step(_ action: Action, origin: ActionOrigin) -> ActionStep {
    ActionStep(id: UUID(uuidString: "00000000-0000-0000-0000-00000000c0c0")!, action: action, origin: origin)
}

private func evaluate(_ action: Action, origin: ActionOrigin) -> SafetyEvaluation {
    SafetyGate().evaluate(step: step(action, origin: origin), context: chatContext(), taint: .clean)
}

private let forbidden: [String] = ["oi\u{3}", "\u{0}", "a\u{1B}b", "x\u{7F}", "a\u{0B}b", "a\u{0C}b", "\u{1F}"]

@Test func typedControlCharacterIsBlockedForEveryOrigin() {
    let field = chatField().id
    for text in forbidden {
        for origin in [ActionOrigin.user, .fastPath, .planner, .untrusted] {
            let evaluation = evaluate(.typeText(text: text, into: .element(field)), origin: origin)
            #expect(evaluation.verdict == .block, "\(text.unicodeScalars.map(\.value)) from \(origin)")
            #expect(evaluation.risk == .blocked)
            #expect(evaluation.reasons.contains(.controlCharacter))
        }
    }
}

@Test func classifierAloneAlsoBlocksATypedControlCharacter() {
    let classification = RiskClassifier.classify(
        step: step(.typeText(text: "oi\u{3}", into: .focused), origin: .user),
        context: chatContext(),
        policy: .default
    )
    #expect(classification.risk == .blocked)
    #expect(classification.reasons.contains(.controlCharacter))
}

@Test func blockedControlCharacterIsExplainedInPortuguese() {
    let evaluation = evaluate(.typeText(text: "oi\u{3}", into: .element(chatField().id)), origin: .planner)
    #expect(evaluation.summary == ControlCharacterPolicy.refusal)
    #expect(evaluation.summary.contains(localizedText("caractere de controle", "control character")))
    #expect(!evaluation.summary.contains("\u{3}"))
}

@Test func lineBreaksAndTabAreNotControlCharactersHere() {
    for text in ["a\tb", "a\nb", "a\r\nb", "a\rb", "olá, tudo bem? 👍🏽"] {
        #expect(!ControlCharacterPolicy.containsForbidden(text), "\(text)")
        let evaluation = evaluate(.typeText(text: text, into: .element(chatField().id)), origin: .user)
        #expect(!evaluation.reasons.contains(.controlCharacter), "\(text)")
    }
    for text in forbidden {
        #expect(ControlCharacterPolicy.containsForbidden(text))
    }
}

@Test func functionKeyCodesAreBlockedLikeControlCharacters() {
    // U+F700 to U+F8FF: the codes AppKit uses for arrows, F1 and forward Delete.
    for text in ["\u{F700}", "oi\u{F728}", "a\u{F704}b", "\u{F8FF}", "\u{F7FF}"] {
        #expect(ControlCharacterPolicy.containsForbidden(text), "\(text.unicodeScalars.map(\.value))")
        for origin in [ActionOrigin.user, .fastPath, .planner, .untrusted] {
            let evaluation = evaluate(.typeText(text: text, into: .element(chatField().id)), origin: origin)
            #expect(evaluation.verdict == .block)
            #expect(evaluation.reasons.contains(.controlCharacter))
        }
    }
    for text in ["\u{F6FF}", "\u{F900}", "\u{E000}", "ação 👍🏽"] {
        #expect(!ControlCharacterPolicy.containsForbidden(text), "\(text.unicodeScalars.map(\.value))")
    }
}
