import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Independent review of the target of a step (21/12/2026): which item it is, and how many answers a cut costs.
enum ItemScreens {
    static let app = LoopTestFixtures.sampleApp

    static func element(
        _ id: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil,
        x: Double = 0, y: Double, width: Double = 80, height: Double = 30, parent: String? = nil, depth: Int = 1
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value,
                      frame: Rect(x: x, y: y, width: width, height: height), actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: app)
    }

    static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: nil)
        snapshot.windowTitle = "Caixa de entrada"
        return snapshot
    }

    static func click(_ id: String, _ generation: UInt64 = 1) -> ActionStep {
        let target = ElementID(rawValue: id)
        return step(.click(target: .element(target), button: .left, count: 1), [target], generation)
    }

    static func step(_ action: Action, _ ids: [ElementID] = [], _ generation: UInt64 = 1) -> ActionStep {
        ActionStep(id: UUID(), action: action, origin: .planner,
                   provenance: StepProvenance(referencedElementIDs: ids, snapshotGeneration: generation))
    }

    static func kept(_ id: String, _ before: AccessibilitySnapshot, _ after: AccessibilitySnapshot) -> Bool {
        PlannerRoundPolicy.carriedOver(click(id), plannedOn: before, now: after, nowGeneration: 2) != nil
    }

    /// Five conversations, one "Selecionar" each, and a text in the row that changes at every reading.
    static func conversations(_ moving: (Int) -> String) -> AccessibilitySnapshot {
        screen((1...12).flatMap { index -> [ScreenElement] in
            let y = Double(index) * 50
            return [element("r\(index)", .row, "AXRow", y: y, width: 600, height: 45),
                    element("n\(index)", .staticText, "AXStaticText", value: "Pessoa \(index)", x: 10, y: y + 5, width: 200, parent: "r\(index)", depth: 2),
                    element("t\(index)", .staticText, "AXStaticText", value: moving(index), x: 300, y: y + 5, width: 100, parent: "r\(index)", depth: 2),
                    element("b\(index)", .button, "AXButton", label: "Selecionar", x: 500, y: y + 5, parent: "r\(index)", depth: 2)]
        })
    }
}

@Suite("Answers a changing row costs", .timeLimit(.minutes(5)))
struct ItemRoundsTests {
    typealias S = ItemScreens

    struct Result { var steps: [Action]; var calls: Int; var seconds: Double; var message: String? }

    static let movingTexts: [String] = ["há N min", "N%", "digitando", "N não lidas", "parado"]
}

@Suite("Which item a button belongs to", .timeLimit(.minutes(5)))
struct ItemShapeTests {
    typealias S = ItemScreens

    /// One "Apagar" per item; the first item leaves and the others move up one place. `b2` must not be kept.
    enum Shape: String, CaseIterable, Sendable {
        case webGroups, webGroupsWithLink, flatOneLine, flatTwoLines, cardsInAGrid, cardsFlat, tabs, tableWithHeader
        case sameNames, sameNamesInGroups, iconsOnly, namesHiddenAsEmail, onlyOneInView
    }

    private static func screen(_ names: [String], _ shape: Shape) -> AccessibilitySnapshot {
        var all: [ScreenElement] = [S.element("title", .staticText, "AXStaticText", value: "Mensagens", y: 0, width: 300)]
        if shape == .tableWithHeader {
            all += [S.element("h", .row, "AXRow", y: 40, width: 600, height: 30),
                    S.element("h1", .button, "AXButton", label: "Nome", y: 40, parent: "h", depth: 2)]
        }
        for (index, name) in names.enumerated() {
            let n = index + 1, y = 100 + Double(index) * 60, x = Double(index) * 200
            func e(_ part: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil, x: Double, y: Double,
                   width: Double = 80, height: Double = 30, parent: String? = nil, depth: Int = 2) -> ScreenElement {
                S.element("\(part)\(n)", role, raw, label: label, value: value, x: x, y: y, width: width, height: height,
                          parent: parent.map { "\($0)\(n)" }, depth: depth)
            }
            switch shape {
            case .webGroups, .sameNamesInGroups, .namesHiddenAsEmail, .onlyOneInView:
                all += [e("g", .group, "AXGroup", x: 0, y: y, width: 600, height: 50, depth: 1),
                        e("t", .staticText, "AXStaticText", value: name, x: 10, y: y + 10, width: 200, parent: "g"),
                        e("b", .button, "AXButton", label: "Apagar", x: 500, y: y + 10, parent: "g")]
            case .webGroupsWithLink:
                all += [e("g", .group, "AXGroup", x: 0, y: y, width: 600, height: 50, depth: 1),
                        e("t", .link, "AXLink", label: name, x: 10, y: y + 10, width: 200, parent: "g"),
                        e("b", .button, "AXButton", label: "Apagar", x: 500, y: y + 10, parent: "g")]
            case .flatOneLine:
                all += [e("t", .staticText, "AXStaticText", value: name, x: 10, y: y, width: 200), e("b", .button, "AXButton", label: "Apagar", x: 500, y: y)]
            case .flatTwoLines:
                // The name on the first line; the date, the same for all, beside the button on the second.
                all += [e("t", .staticText, "AXStaticText", value: name, x: 10, y: y, width: 200, height: 20),
                        e("d", .staticText, "AXStaticText", value: "Hoje", x: 10, y: y + 25, width: 100, height: 20),
                        e("b", .button, "AXButton", label: "Apagar", x: 500, y: y + 25, height: 20)]
            case .cardsInAGrid:
                all += [e("g", .group, "AXGroup", x: x, y: 100, width: 180, height: 200, depth: 1),
                        e("t", .staticText, "AXStaticText", value: name, x: x, y: 220, width: 150, parent: "g"),
                        e("b", .button, "AXButton", label: "Apagar", x: x, y: 260, parent: "g")]
            case .cardsFlat:
                all += [e("t", .staticText, "AXStaticText", value: name, x: x, y: 220, width: 150),
                        e("p", .staticText, "AXStaticText", value: "R$ 50", x: x + 90, y: 260, width: 60),
                        e("b", .button, "AXButton", label: "Apagar", x: x, y: 260)]
            case .tabs:
                all += [e("t", .tab, "AXRadioButton", label: name, x: x, y: 40, width: 180, depth: 1),
                        e("b", .button, "AXButton", label: "Fechar aba", x: x + 150, y: 45, width: 20, height: 20, parent: "t")]
            case .tableWithHeader, .sameNames:
                all += [e("r", .row, "AXRow", x: 0, y: y, width: 600, height: 50, depth: 1),
                        e("t", .staticText, "AXStaticText", value: name, x: 10, y: y + 10, width: 200, parent: "r"),
                        e("b", .button, "AXButton", label: "Apagar", x: 500, y: y + 10, parent: "r")]
            case .iconsOnly:
                all += [e("g", .group, "AXGroup", x: 0, y: y, width: 600, height: 50, depth: 1),
                        e("i", .image, "AXImage", x: 10, y: y + 10, parent: "g"),
                        e("k", .staticText, "AXStaticText", value: "PDF", x: 100, y: y + 10, parent: "g"),
                        e("b", .button, "AXButton", label: "Apagar", x: 500, y: y + 10, parent: "g")]
            }
        }
        return S.screen(all)
    }

    // The three wrong targets of the first review, on this tree: the screen changes after a step of the same answer.
}

final class ItemCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
