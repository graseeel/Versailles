import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// A whole screen for the gate, composed as the app does it: the reading, the enrichment and the session gate.
enum GateScreen {
    struct App { var id: String; var name: String; var title: String; var url: String? = nil; var category: String? = nil; var edits = false }
    struct Node {
        var id: String; var role: ElementRole; var raw: String; var label: String?; var parent: String?
        var frame: Rect; var value: String? = nil; var focused = false; var subrole: String? = nil
        init(_ id: String, _ role: ElementRole, _ raw: String, _ label: String? = nil, in parent: String? = nil,
             at frame: (Double, Double, Double, Double) = (0, 0, 80, 30), value: String? = nil, focused: Bool = false, subrole: String? = nil) {
            self.id = id; self.role = role; self.raw = raw; self.label = label; self.parent = parent
            self.frame = Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3); self.value = value
            self.focused = focused; self.subrole = subrole
        }
    }

    static func snapshot(_ app: App, _ nodes: [Node]) -> AccessibilitySnapshot {
        let ref = AppRef(bundleID: app.id, name: app.name, pid: 77)
        let elements = nodes.map { node -> ScreenElement in
            var element = ScreenElement(id: ElementID(rawValue: node.id), role: node.role, rawRole: node.raw, label: node.label,
                                        frame: node.frame, isEnabled: true, isFocused: node.focused, actions: ["AXPress"], app: ref)
            element.value = node.value
            element.subrole = node.subrole
            element.parent = node.parent.map { ElementID(rawValue: $0) }
            return element
        }
        return AccessibilitySnapshot(app: ref, windowTitle: app.title, elements: elements, capturedAt: Date(),
                                     focusedElement: elements.first(where: \.isFocused)?.id)
    }

    static func gate() -> SafetyStepGate { SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()) }

    static func decide(_ line: String, _ app: App, _ nodes: [Node], request: String, gate: SafetyStepGate = gate(),
                       turn: UUID = UUID(), clipboard: String? = "texto comum") async throws -> String {
        let snapshot = snapshot(app, nodes)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line), "\(line)"), origin: .planner)
        let page = WebPageFacts(url: app.url.flatMap(URL.init(string:)))
        let extra = await SessionGateEnrichment(
            readClipboard: { clipboard }, readPage: { _ in page },
            readDeclaration: { _ in ApplicationDeclaration(category: app.category, editsDocuments: app.edits) }
        ).enrichment(for: step, snapshot: snapshot)
        let decision = await gate.evaluate(step: step, input: SafetyStepGateInput(
            snapshot: snapshot, focusedApp: snapshot.app, clipboard: extra.clipboard, screenTextInPrompt: true, url: extra.url,
            sensitiveFlows: extra.sensitiveFlows, userRequestText: request,
            turnID: turn,
            isWebPage: extra.isWebPage))
        switch decision {
        case .allow: return "allow"
        case let .confirm(request, _, _, _): return "ASK[\(request.summary)]"
        default: return "BLOCK"
        }
    }

    static let mail = App(id: "com.apple.mail", name: "Mail", title: "Nova mensagem")
    static let mailNodes = [Node("w", .window, "AXWindow", "Nova mensagem", at: (0, 0, 900, 700)),
                            Node("g", .group, "AXGroup", in: "w", at: (0, 0, 900, 700)),
                            Node("t", .textArea, "AXTextArea", "corpo da mensagem", in: "g", at: (10, 100, 800, 400), value: "Oi", focused: true),
                            Node("send", .button, "AXButton", "Enviar", in: "g", at: (10, 60, 60, 30)),
                            Node("del", .button, "AXButton", "Apagar", in: "g", at: (110, 60, 60, 30))]
}
