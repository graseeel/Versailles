import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A step planned before the screen changed acts on the item it was planned for, or not at all (21/12/2026): role,
/// name and place are the same for every "Arquivar" of a list, and the list moves up when a row leaves it.
@Suite("A step's target is told apart by its item", .timeLimit(.minutes(1)))
struct TargetIdentityTests {
    private static let app = LoopTestFixtures.sampleApp

    private static func element(
        _ id: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil,
        x: Double = 0, y: Double, width: Double = 80, height: Double = 30, parent: String? = nil, depth: Int = 1
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value,
                      frame: Rect(x: x, y: y, width: width, height: height), actions: role == .button ? ["AXPress"] : [],
                      parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: app)
    }

    private static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: nil)
        snapshot.windowTitle = "Caixa de entrada"
        return snapshot
    }

    /// How a list reaches the loop: rows with their name, rows whose name is only in a text inside a cell, the plain
    /// groups of a web page, and a flat reading without parents.
    enum Shape: String, CaseIterable, Sendable { case namedRows, cells, webGroups, flat }

    private static func inbox(_ names: [String], _ shape: Shape) -> AccessibilitySnapshot {
        var elements = [element("list", .list, "AXList", label: "Mensagens", y: 0, width: 700, height: 900, depth: 0)]
        for (index, name) in names.enumerated() {
            let y = 100 + Double(index) * 60
            func id(_ part: String) -> String { "\(part)\(index + 1)" }
            let text = element(id("t"), .staticText, "AXStaticText", value: name, x: 10, y: y + 10, width: 300, depth: 3)
            let button = element(id("b"), .button, "AXButton", label: "Arquivar", x: 500, y: y + 10, depth: 3)
            func inside(_ element: ScreenElement, _ parent: String) -> ScreenElement {
                var element = element
                element.parent = ElementID(rawValue: parent)
                return element
            }
            switch shape {
            case .namedRows:
                elements += [element(id("r"), .row, "AXRow", label: name, y: y, width: 600, height: 50, parent: "list"),
                             inside(button, id("r"))]
            case .cells:
                elements += [element(id("r"), .row, "AXRow", y: y, width: 600, height: 50, parent: "list"),
                             element(id("c"), .cell, "AXCell", y: y, width: 400, height: 50, parent: id("r"), depth: 2),
                             inside(text, id("c")),
                             element(id("d"), .cell, "AXCell", x: 400, y: y, width: 200, height: 50, parent: id("r"), depth: 2),
                             inside(button, id("d"))]
            case .webGroups:
                elements += [element(id("g"), .group, "AXGroup", y: y, width: 600, height: 50, parent: "list"),
                             inside(text, id("g")),
                             element(id("a"), .group, "AXGroup", x: 480, y: y, width: 120, height: 50, parent: id("g"), depth: 2),
                             inside(button, id("a"))]
            case .flat:
                elements += [text, button]
            }
        }
        return screen(elements)
    }

    private static func click(_ id: String, generation: UInt64 = 1) -> ActionStep {
        let target = ElementID(rawValue: id)
        return ActionStep(id: UUID(), action: .click(target: .element(target), button: .left, count: 1), origin: .planner,
                          provenance: StepProvenance(referencedElementIDs: [target], snapshotGeneration: generation))
    }

    private static func carried(_ id: String, from earlier: AccessibilitySnapshot, to now: AccessibilitySnapshot) -> Action? {
        PlannerRoundPolicy.carriedOver(click(id), plannedOn: earlier, now: now, nowGeneration: 2)?.action
    }

    @Test(arguments: Shape.allCases)
    func theSecondRowsButtonIsNotTheOneThatMovedIntoItsPlace(shape: Shape) {
        let before = Self.inbox(["Fatura", "Contrato", "Convite"], shape)
        #expect(Self.carried("b2", from: before, to: Self.inbox(["Contrato", "Convite", "Aviso"], shape)) == nil)
        #expect(Self.carried("b2", from: before, to: before) != nil, "nothing changed")
        let below = Self.inbox(["Fatura", "Contrato", "Aviso"], shape)
        #expect(Self.carried("b2", from: before, to: below) != nil, "another row changed, this one did not")
    }

    /// The whole turn: the first click archives a row, the list moves up, and the second one is planned again.
    @Test(arguments: Shape.allCases)
    func archivingTheFirstTwoNeverArchivesTheThird(shape: Shape) async {
        let before = Self.inbox(["Fatura", "Contrato", "Convite"], shape)
        let after = Self.inbox(["Contrato", "Convite"], shape)
        let rounds = RoundCounter()
        let router = FakeTurnRouter(routeHandler: { _, _ in
            .planner(stream: Self.plan([.action(Self.click("b1")), .action(Self.click("b2")), .control(.done)]))
        }, continueHandler: { _, _ in
            rounds.add()
            return Self.plan([.control(.done)])
        })
        let harness = LoopTestHarness(
            observer: FakeObserver(
                snapshot: before,
                reobserveHandler: { _, _ in ObservationUpdate(snapshot: after, elementsInvalidated: true, generation: 2) }),
            router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("arquiva as duas primeiras"))
        #expect(await harness.executor.executedSteps.map(\.action) == [Self.click("b1").action])
        #expect(rounds.count == 1, "planned again from the list as it is")
    }

    private static func plan(_ steps: [PlannedStep]) -> AsyncThrowingStream<PlannedStep, Error> {
        AsyncThrowingStream { continuation in
            steps.forEach { continuation.yield($0) }
            continuation.finish()
        }
    }

    // MARK: Not cut for nothing

    @Test func theOnlyButtonOfItsNameStaysWhateverChangesElsewhere() {
        func page(_ words: String) -> AccessibilitySnapshot {
            Self.screen([Self.element("t", .staticText, "AXStaticText", value: words, y: 0, width: 300),
                         Self.element("b", .button, "AXButton", label: "Salvar", y: 300)])
        }
        #expect(Self.carried("b", from: page("Rascunho"), to: page("Salvo às 18:40")) != nil)
    }

    /// Two "+" in a form: the second is told by its line, and the first one's number says nothing about it.
    @Test func aRepeatedButtonKeepsItsLineWhenAnotherLineChanges() {
        func form(_ adults: String, _ children: String) -> AccessibilitySnapshot {
            Self.screen([("Adultos", adults, 100.0), ("Crianças", children, 200.0)].enumerated().flatMap { index, line in
                [Self.element("l\(index)", .staticText, "AXStaticText", value: line.0, y: line.2),
                 Self.element("n\(index)", .staticText, "AXStaticText", value: line.1, x: 200, y: line.2),
                 Self.element("b\(index)", .button, "AXButton", label: "+", x: 300, y: line.2)]
            })
        }
        #expect(Self.carried("b1", from: form("1", "0"), to: form("2", "0")) != nil)
        #expect(Self.carried("b0", from: form("1", "0"), to: form("2", "0")) == nil, "in doubt, planned again")
    }

    @Test func aTextALinkAndACellWithoutANameAreTheirValue() {
        for (role, raw) in [(ElementRole.staticText, "AXStaticText"), (.link, "AXLink"), (.cell, "AXCell")] {
            func people(_ first: String, _ second: String) -> AccessibilitySnapshot {
                Self.screen([Self.element("e1", role, raw, value: first, y: 100, width: 300),
                             Self.element("e2", role, raw, value: second, y: 140, width: 300)])
            }
            #expect(Self.carried("e1", from: people("Ana", "Bruno"), to: people("Bruno", "Ana")) == nil, "\(raw)")
            #expect(Self.carried("e1", from: people("Ana", "Bruno"), to: people("Ana", "Carla")) != nil, "\(raw)")
        }
    }

    /// An unnamed field someone is writing in is still that field.
    @Test func whatIsTypedInAFieldDoesNotChangeTheField() {
        func form(_ value: String?) -> AccessibilitySnapshot {
            Self.screen([Self.element("f", .textField, "AXTextField", value: value, y: 100)])
        }
        #expect(Self.carried("f", from: form(nil), to: form("relatório")) != nil)
    }

    /// Two alike with nothing written near them: kept only while the screen says the same.
    @Test func twoAlikeWithNothingToTellThemApart() {
        func page(_ title: String) -> AccessibilitySnapshot {
            Self.screen([Self.element("t", .staticText, "AXStaticText", value: title, y: 0, width: 300),
                         Self.element("b1", .button, "AXButton", label: "Ver", y: 300),
                         Self.element("b2", .button, "AXButton", label: "Ver", y: 500)])
        }
        #expect(Self.carried("b2", from: page("Hoje"), to: page("Hoje")) != nil)
        #expect(Self.carried("b2", from: page("Hoje"), to: page("Ontem")) == nil)
    }

    /// A click on a point is a click on what is under it.
    @Test func aPointOnARowsButtonFollowsTheSameRule() {
        let before = Self.inbox(["Fatura", "Contrato"], .namedRows)
        let point = ActionStep(id: UUID(), action: .click(target: .point(Point(x: 540, y: 125)), button: .left, count: 1),
                               origin: .planner, provenance: StepProvenance(snapshotGeneration: 1))
        #expect(PlannerRoundPolicy.carriedOver(point, plannedOn: before, now: Self.inbox(["Contrato"], .namedRows), nowGeneration: 2) == nil)
        #expect(PlannerRoundPolicy.carriedOver(point, plannedOn: before, now: Self.inbox(["Fatura"], .namedRows), nowGeneration: 2) != nil)
    }
}

private final class RoundCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var rounds = 0
    var count: Int { lock.withLock { rounds } }
    func add() { lock.withLock { rounds += 1 } }
}
