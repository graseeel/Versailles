import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// One request releases one action of its kind in the turn.
@Suite("One action per request")
struct OneActionPerRequestTests {
    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 41)
    private let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())

    /// Runs `titles` as clicks (or a line such as "press cmd+w") in one turn; true for each that ran unasked.
    private func run(_ steps: [String], _ request: String, turn: UUID? = UUID(), typing: String? = nil, flows: Set<SensitiveFlow> = []) async throws -> [Bool] {
        var result: [Bool] = []
        for step in steps {
            let isKey = step.hasPrefix("press ")
            let button = ScreenElement(id: ElementID(rawValue: "b"), role: isKey ? .group : .button,
                                       rawRole: isKey ? "AXGroup" : "AXButton", title: isKey ? nil : step,
                                       frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, isFocused: isKey,
                                       actions: ["AXPress"], app: mail)
            let snapshot = AccessibilitySnapshot(app: mail, windowTitle: "Entrada", elements: [button], capturedAt: Date(),
                                                 focusedElement: isKey ? button.id : nil)
            let action = try #require(Action(line: isKey ? step : typing.map { "type \"\($0)\" @b" } ?? "click @b"))
            let decision = await gate.evaluate(
                step: ActionStep(id: UUID(), action: action, origin: .planner),
                context: StepGateContext(snapshot: snapshot, focusedApp: mail, screenTextInPrompt: true,
                                         clipboard: ClipboardAssessment(isEmpty: false, textLength: 4),
                                         sensitiveFlows: flows, userRequestText: request, turnID: turn))
            result.append(decision == .allow)
        }
        return result
    }

    @Test("the second of a kind asks", arguments: [
        (["Enviar", "Enviar"], "manda oi pra Ana"), (["press cmd+w", "press cmd+w"], "fecha a aba"),
        (["Comprar", "Comprar"], "compra esse livro"), (["press cmd+v", "press cmd+v"], "cola aqui"),
    ])
    func secondAsks(_ steps: [String], _ request: String) async throws {
        #expect(try await run(steps, request) == [true, false])
    }

    @Test("the words may ask for more than one", arguments: [
        "manda oi pra Ana e também pro Beto", "manda oi pra Ana e manda tchau pro Beto", "manda oi para todos",
        "manda uma mensagem pra cada um", "manda duas mensagens pra Ana",
    ])
    func moreThanOne(_ request: String) async throws {
        #expect(try await run(["Enviar", "Enviar"], request) == [true, true])
    }

    @Test("two recipients are two, not three; many tabs are many")
    func limits() async throws {
        #expect(try await run(["Enviar", "Enviar", "Enviar"], "manda oi pra Ana e pro Beto") == [true, true, false])
        #expect(try await run(Array(repeating: "press cmd+w", count: 4), "fecha as abas") == [true, true, true, true])
        #expect(try await run(Array(repeating: "press cmd+w", count: 3), "fecha duas abas") == [true, true, false])
    }

    @Test("opening the reply and sending it are one request; so are copying and pasting")
    func stepsOfOneRequest() async throws {
        #expect(try await run(["Responder", "Enviar"], "responde a Ana que eu topo") == [true, true])
        #expect(try await run(["Responder", "Enviar", "Enviar"], "responde a Ana que eu topo") == [true, true, false])
        #expect(try await run(["press cmd+c", "press cmd+v"], "copia isso e cola no Notas") == [true, true])
    }

    @Test("a text sent to a button counts as the click on it", arguments: ["oi", "oi, tudo bem"])
    func typedOnAButton(_ text: String) async throws {
        #expect(try await run(["Enviar", "Enviar"], "manda oi pra Ana", typing: text) == [true, false])
        #expect(try await run(["Comprar", "Comprar"], "compra esse livro", typing: text) == [true, false])
        #expect(try await run(["Enviar", "Enviar", "Enviar"], "manda oi pra Ana e pro Beto", typing: text) == [true, true, false])
        #expect(try await run(["Próximo", "Próximo"], "manda oi pra Ana", typing: text) == [true, true])
        // With a Return of its own, nobody asked for all that it may do.
        #expect(try await run(["Enviar", "Próximo"], "manda oi pra Ana", typing: text + "\\n") == [false, false])
        // In a conversation it sends, even from the button that only opens the reply.
        #expect(try await run(["Responder", "Responder"], "manda oi pra Ana", typing: text + "\\n", flows: [.messaging]) == [true, false])
    }

    @Test("a new turn starts over; ordinary clicks are never counted; without a turn nothing is")
    func turns() async throws {
        #expect(try await run(["Enviar"], "manda oi pra Ana") == [true])
        #expect(try await run(["Enviar"], "manda oi pra Ana") == [true])
        #expect(try await run(["Próximo", "Próximo", "Enviar"], "manda oi pra Ana") == [true, true, true])
        #expect(try await run(["Enviar", "Enviar"], "manda oi pra Ana", turn: nil) == [true, true])
    }
}
