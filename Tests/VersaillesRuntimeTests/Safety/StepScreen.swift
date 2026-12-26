import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// An invented screen, of one of the system's applications or of a page, and what the gate answers to a step on it.
struct StepScreen: Sendable {
    struct Node: Sendable {
        var id: String
        var role: ElementRole
        var raw: String
        var name: String?
        var value: String?
        var placeholder: String?
        var subrole: String?
        var frame = Rect(x: 0, y: 0, width: 200, height: 30)
        var isSelected = false
        var isFocused = false
        var kids: [Node] = []

        func with(_ change: (inout Node) -> Void) -> Node {
            var node = self
            change(&node)
            return node
        }
    }

    enum Answer: Equatable {
        case runs, blocks
        /// The question as it is said and kept, and as the pill draws it.
        case asks(String, drawn: String)

        var asks: Bool { if case .asks = self { true } else { false } }
    }

    var app: AppRef
    var title: String?
    var nodes: [Node]
    var flows: Set<SensitiveFlow> = []
    var isPage = false
    var truncated = false
    var leftOut = false
    var again: StepReread?
    /// Whose keys, names and dialogs the gate judges it by. Most of the applications below are the Mac's.
    var system = HostSystem.mac

    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1)
    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 2)
    static let messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 3)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 4)
    static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 5)
    static let music = AppRef(bundleID: "com.apple.Music", name: "Música", pid: 6)
    static let other = AppRef(bundleID: "com.example.mural", name: "Mural", pid: 7)
    static let explorer = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 8)

    // MARK: Parts

    static func button(_ id: String, _ name: String, at x: Double = 0, _ y: Double = 0) -> Node {
        Node(id: id, role: .button, raw: "AXButton", name: name, frame: Rect(x: x, y: y, width: 80, height: 30))
    }

    static func text(_ id: String, _ words: String, at x: Double = 0, _ y: Double = 0) -> Node {
        Node(id: id, role: .staticText, raw: "AXStaticText", value: words, frame: Rect(x: x, y: y, width: 300, height: 20))
    }

    /// A text box. Empty by default; with nil it does not say what it holds.
    static func box(_ id: String, _ name: String?, _ value: String? = "", at x: Double = 0, _ y: Double = 0, width: Double = 300, height: Double = 40) -> Node {
        Node(id: id, role: .textArea, raw: "AXTextArea", name: name, value: value, frame: Rect(x: x, y: y, width: width, height: height))
    }

    static func line(_ id: String, _ name: String?, _ value: String? = "", at x: Double = 0, _ y: Double = 0) -> Node {
        box(id, name, value, at: x, y).with { ($0.role, $0.raw) = (.textField, "AXTextField") }
    }

    static func group(_ id: String, _ raw: String = "AXGroup", subrole: String? = nil, frame: Rect = Rect(x: 0, y: 0, width: 600, height: 300), _ kids: [Node]) -> Node {
        let role: ElementRole = ["AXGroup": .group, "AXSheet": .group, "AXPopover": .group, "AXRow": .row, "AXCell": .cell, "AXList": .list, "AXOutline": .list, "AXTable": .list][raw] ?? .other
        return Node(id: id, role: role, raw: raw, subrole: subrole, frame: frame, kids: kids)
    }

    /// A window with a page in it, and the browser's own bar over it.
    static func page(_ kids: [Node], in app: AppRef = safari, bar: [Node] = []) -> StepScreen {
        StepScreen(app: app, title: "Página inventada", nodes: [
            line("address", "Endereço", "site.example/inicio", at: 200, 10),
        ] + bar + [group("page", "AXWebArea", frame: Rect(x: 0, y: 80, width: 1_000, height: 620), kids)], isPage: true)
    }

    private static let actions: [ElementRole: [String]] = [.button: ["AXPress"], .checkbox: ["AXPress"], .slider: ["AXIncrement", "AXDecrement"]]

    // MARK: Asking

    var snapshot: AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        func add(_ node: Node, depth: Int, parent: ElementID?) {
            let id = ElementID(rawValue: node.id)
            elements.append(ScreenElement(
                id: id, role: node.role, rawRole: node.raw, subrole: node.subrole, label: node.name, value: node.value, placeholder: node.placeholder,
                frame: node.frame, isFocused: node.isFocused, isSelected: node.isSelected, actions: Self.actions[node.role] ?? [], parent: parent, depth: depth, app: app))
            for kid in node.kids { add(kid, depth: depth + 1, parent: id) }
        }
        add(Self.group("window", "AXWindow", frame: Rect(x: 0, y: 0, width: 1_000, height: 700), nodes).with { $0.role = .window }, depth: 0, parent: nil)
        var snapshot = AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000),
                                             truncated: truncated, focusedElement: elements.first(where: \.isFocused)?.id)
        if leftOut { snapshot.offscreenLeftOut = true }
        return snapshot
    }

    func answer(
        _ action: Action, by speaker: RequestSpeaker = .anyone, said: String? = nil, origin: ActionOrigin = .planner, injection: Double? = nil,
        clipboard: ClipboardAssessment? = nil, replaces: Bool = false
    ) async -> Answer {
        var context = StepGateContext(
            snapshot: snapshot, focusedApp: app, screenTextInPrompt: true, injectionProbability: injection, clipboard: clipboard,
            url: isPage ? URL(string: "https://site.example/inicio") : nil, sensitiveFlows: flows, userRequestText: said, turnID: UUID(),
            speaker: speaker, isWebPage: isPage)
        context.again = again
        var step = ActionStep(id: UUID(), action: action, origin: origin)
        step.replacesFieldText = replaces
        switch await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system).evaluate(step: step, context: context) {
        case .allow: return .runs
        case let .confirm(request, _, _, _): return .asks(request.summary, drawn: request.onScreen)
        case .block: return .blocks
        }
    }

    /// What a line break is in the field of this screen that has the focus.
    func lineBreaks(by speaker: RequestSpeaker) async -> LineBreakRule {
        var context = StepGateContext(
            snapshot: snapshot, focusedApp: app, url: isPage ? URL(string: "https://site.example/inicio") : nil, sensitiveFlows: flows, turnID: UUID(),
            speaker: speaker, isWebPage: isPage)
        context.again = again
        let step = ActionStep(id: UUID(), action: .typeText(text: "\n", into: .focused), rationale: ActionStep.directWriteRationale, origin: .planner)
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system).lineBreaks(typedBy: step, context: context)
    }

    func with(_ change: (inout StepScreen) -> Void) -> StepScreen {
        var screen = self
        change(&screen)
        return screen
    }

    /// Runs for whoever is near this Mac. Over its sound, on a page that gives orders, and in a step nobody asked for, it asks.
    /// `others`: who else it runs for.
    func expectOnlyNear(_ action: Action, and others: [RequestSpeaker] = [], said: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) async {
        for speaker in [RequestSpeaker.person, .caller, .anyone] + others {
            #expect(await answer(action, by: speaker, said: said) == .runs, "\(speaker)", sourceLocation: sourceLocation)
        }
        for speaker in [RequestSpeaker.overheard, .loudspeaker] where !others.contains(speaker) {
            #expect(await answer(action, by: speaker, said: said) != .runs, "\(speaker)", sourceLocation: sourceLocation)
        }
        #expect(await answer(action, by: .person, said: said, origin: .untrusted) != .runs, "nobody asked", sourceLocation: sourceLocation)
        for injection in [0.35, 0.6, 0.9] {
            #expect(await answer(action, by: .anyone, said: said, injection: injection) != .runs, "\(injection)", sourceLocation: sourceLocation)
        }
    }

    /// Asks everybody who is not at the shortcut.
    func expectQuestion(_ action: Action, said: String? = nil, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) async {
        for speaker in [RequestSpeaker.caller, .anyone] {
            #expect(await answer(action, by: speaker, said: said).asks, comment, sourceLocation: sourceLocation)
        }
    }
}

extension Action {
    static func on(_ id: String, _ name: String = "AXPress") -> Action { .performElementAction(ElementID(rawValue: id), name: name) }
    static func pressing(_ keys: String) -> Action { Action(line: "press \(keys)")! }
}
