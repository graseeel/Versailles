import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Second independent review (21/12/2026), part 1: the target of a step told apart by its item.
// Each test states what should hold. The file compiles before and after `alvo.patch`, to compare the two.
enum ItemReviewScreens {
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

@Suite("Second review: rounds a cut costs", .timeLimit(.minutes(1)))
struct CutRoundsReviewTests {
    typealias S = ItemReviewScreens

    struct Result { var steps: [Action]; var calls: Int; var seconds: Double; var message: String? }

    /// A perfect model: in every round it writes all that is left, for the screen it is given. Each answer takes `latency`.
    private func run(
        _ wanted: [Action], prefix: [Action] = [], repeatsPrefix: Bool = true, latency: Double = 6,
        screens: @escaping @Sendable (Int) -> AccessibilitySnapshot
    ) async -> Result {
        let time = ManualTimeSource(), executor = FakeStepExecutor(), overlay = LoopFakeOverlay(), calls = ItemReviewCounter()
        @Sendable func answer(_ generation: UInt64) async -> AsyncThrowingStream<PlannedStep, Error> {
            calls.add()
            time.advance(by: .seconds(latency))
            let done = await executor.executedSteps.filter { wanted.contains($0.action) }.count
            let left = (repeatsPrefix || calls.count == 1 ? prefix : []) + wanted.dropFirst(done)
            return AsyncThrowingStream { continuation in
                for action in left {
                    var ids: [ElementID] = []
                    if case let .click(.element(id), _, _) = action { ids = [id] }
                    continuation.yield(.action(S.step(action, ids, generation)))
                }
                continuation.yield(.control(.done))
                continuation.finish()
            }
        }
        let router = FakeTurnRouter(
            routeHandler: { _, context in .planner(stream: await answer(context.snapshotGeneration ?? 1)) },
            continueHandler: { _, context in await answer(context.snapshotGeneration ?? 1) })
        let harness = LoopTestHarness(
            time: time,
            observer: FakeObserver(snapshot: screens(0), reobserveHandler: { _, index in
                ObservationUpdate(snapshot: screens(index + 1), elementsInvalidated: true, generation: UInt64(index + 2))
            }),
            router: router, executor: executor, overlay: overlay)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("seleciona as conversas"))
        let elapsed = Double(time.elapsed.components.seconds)
        return Result(steps: await executor.executedSteps.map(\.action), calls: calls.count, seconds: elapsed,
                      message: await overlay.states.last { $0.0 == .error }?.1)
    }

    static let movingTexts: [String] = ["há N min", "N%", "digitando", "N não lidas", "parado"]

    @Test(arguments: movingTexts)
    func fiveRowsWithATextThatMovesAreStillAllClicked(kind: String) async {
        let wanted = (1...5).map { S.click("b\($0)").action }
        let result = await run(wanted) { tick in
            S.conversations { _ in kind == "digitando" ? (tick % 2 == 0 ? "digitando…" : "online") : kind.replacingOccurrences(of: "N", with: "\(tick + 2)") }
        }
        print("ROUNDS five rows [\(kind)] steps=\(result.steps.count) calls=\(result.calls) model-seconds=\(result.seconds)")
        #expect(result.steps == wanted, "every one, once")
        #expect(result.calls == 1, "one answer was enough")
    }

    /// "+" pressed three times: the number beside it changes because of the click itself.
    @Test(arguments: [true, false])
    func aStepperPressedThreeTimesNeedsOneAnswer(inRow: Bool) async {
        let wanted = Array(repeating: S.click("b1").action, count: 3)
        let result = await run(wanted) { tick in
            S.screen(["Adultos", "Crianças"].enumerated().flatMap { index, name -> [ScreenElement] in
                let y = 100 + Double(index) * 60, parent = inRow ? "r\(index + 1)" : nil
                return (inRow ? [S.element("r\(index + 1)", .row, "AXRow", y: y, width: 600, height: 50)] : [])
                    + [S.element("n\(index + 1)", .staticText, "AXStaticText", value: name, y: y + 5, parent: parent, depth: 2),
                       S.element("v\(index + 1)", .staticText, "AXStaticText", value: index == 0 ? "\(tick)" : "0", x: 200, y: y + 5, parent: parent, depth: 2),
                       S.element("b\(index + 1)", .button, "AXButton", label: "+", x: 300, y: y + 5, parent: parent, depth: 2)]
            })
        }
        print("ROUNDS stepper row=\(inRow) steps=\(result.steps.count) calls=\(result.calls)")
        #expect(result.steps.count == 3)
        #expect(result.calls == 1)
    }

    /// Twelve rows and a slow model: what stops the turn, and how far it got.
    @Test(arguments: [4.0, 6.0, 8.0, 12.0])
    func twelveMovingRowsEndBeforeTheTimeLimit(latency: Double) async {
        let wanted = (1...12).map { S.click("b\($0)").action }
        let result = await run(wanted, latency: latency) { tick in S.conversations { _ in "há \(tick + 2) min" } }
        print("ROUNDS twelve rows latency=\(latency) steps=\(result.steps.count) calls=\(result.calls) model-seconds=\(result.seconds) message=\(result.message ?? "-")")
        #expect(result.steps == wanted)
    }

    /// The same, when the model reads in the history that it already waited and does not wait again.
    @Test func aWaitThatIsNotRepeatedCostsOneMoreAnswer() async {
        let wanted = [S.click("b1").action]
        let result = await run(wanted, prefix: [.wait(milliseconds: 300)], repeatsPrefix: false) { tick in S.conversations { _ in "há \(tick + 2) min" } }
        print("ROUNDS wait-once clicks=\(result.steps.filter(wanted.contains).count) calls=\(result.calls)")
        #expect(result.steps.filter(wanted.contains).count == 1)
        #expect(result.calls <= 2)
    }

    /// A long comment, then "Enviar" beside its character counter: a new answer here may write the text again.
    @Test func aCounterBesideALongTextDoesNotAskForANewAnswer() async {
        let text = String(repeating: "palavra ", count: 20)
        let wanted: [Action] = [.typeText(text: text, into: .element(ElementID(rawValue: "f1"))), S.click("b1").action]
        let result = await run(wanted) { tick in
            S.screen((1...2).flatMap { index -> [ScreenElement] in
                let y = Double(index) * 100, count = index == 1 && tick > 0 ? text.count : 0
                return [S.element("g\(index)", .group, "AXGroup", y: y, width: 600, height: 90),
                        S.element("f\(index)", .textArea, "AXTextArea", label: "Comentário", y: y, width: 400, height: 50, parent: "g\(index)", depth: 2),
                        S.element("c\(index)", .staticText, "AXStaticText", value: "\(count)/280", y: y + 55, parent: "g\(index)", depth: 2),
                        S.element("b\(index)", .button, "AXButton", label: "Enviar", x: 300, y: y + 55, parent: "g\(index)", depth: 2)]
            })
        }
        print("ROUNDS long text+counter steps=\(result.steps.count) calls=\(result.calls)")
        #expect(result.calls == 1)
    }

    /// The model opens every answer with a wait: only the wait runs, the click after it is always cut.
    @Test(arguments: [true, false])
    func aWaitBeforeTheClickDoesNotKeepTheClickFromEverHappening(moving: Bool) async {
        let wanted = [S.click("b1").action]
        let result = await run(wanted, prefix: [.wait(milliseconds: 300)]) { tick in
            S.conversations { _ in moving ? "há \(tick + 2) min" : "parado" }
        }
        let clicks = result.steps.filter(wanted.contains).count
        print("ROUNDS wait-first moving=\(moving) steps=\(result.steps.count) clicks=\(clicks) calls=\(result.calls) model-seconds=\(result.seconds) message=\(result.message ?? "-")")
        #expect(clicks == 1)
        #expect(result.calls <= 2)
    }

    /// Text typed in a row's own field, then that row's button: the first step is what changed the row.
    @Test func typingInARowDoesNotCutTheButtonOfThatRow() async {
        let field = ElementID(rawValue: "f1")
        let wanted: [Action] = [.typeText(text: "leite", into: .element(field)), S.click("b1").action]
        let result = await run(wanted) { tick in
            S.screen((1...2).flatMap { index -> [ScreenElement] in
                let y = Double(index) * 60
                return [S.element("r\(index)", .row, "AXRow", y: y, width: 600, height: 50),
                        S.element("f\(index)", .textField, "AXTextField", label: "Item", value: index == 1 && tick > 0 ? "leite" : nil, y: y + 5, width: 200, parent: "r\(index)", depth: 2),
                        S.element("b\(index)", .button, "AXButton", label: "Adicionar", x: 300, y: y + 5, parent: "r\(index)", depth: 2)]
            })
        }
        print("ROUNDS field+button steps=\(result.steps.count) calls=\(result.calls)")
        #expect(result.calls == 1)
    }
}

@Suite("Second review: which item", .timeLimit(.minutes(1)))
struct ItemByContentReviewTests {
    typealias S = ItemReviewScreens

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

    @Test(arguments: Shape.allCases)
    func theButtonOfTheItemThatMovedUpIsNotKept(shape: Shape) async throws {
        var names = ["Fatura", "Contrato", "Convite", "Aviso"]
        if shape == .sameNames || shape == .sameNamesInGroups { names = ["Fatura", "Sem título", "Sem título", "Aviso"] }
        if shape == .namesHiddenAsEmail { names = ["ana@exemplo.com", "bruno@exemplo.com", "carla@exemplo.com", "davi@exemplo.com"] }
        if shape == .onlyOneInView { names = ["Fatura", "Contrato"] }
        let target = shape == .onlyOneInView ? "b1" : "b2"
        let shown = shape == .onlyOneInView ? [Array(names.prefix(1)), Array(names.suffix(1))] : [names, Array(names.dropFirst())]
        let before = try await Self.asObserved(Self.screen(shown[0], shape)), after = try await Self.asObserved(Self.screen(shown[1], shape))
        #expect(S.kept(target, before, before), "nothing changed: kept")
        #expect(!S.kept(target, before, after), "\(shape): the button now belongs to another item")
    }

    /// What the loop gets on the Mac: the real observer, with its redaction.
    private static func asObserved(_ snapshot: AccessibilitySnapshot) async throws -> AccessibilitySnapshot {
        let observer = ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [snapshot], frontmost: snapshot.app),
                                      screenSource: FakeScreenSource(frames: []), configuration: .init(ownProcessID: 1))
        return try await observer.currentObservation().snapshot
    }

    // The three wrong targets of the first review, on this tree: the screen changes after a step of the same answer.

    @Test func firstReviewRowsThatSwapped() {
        func list(_ names: [String]) -> AccessibilitySnapshot {
            S.screen(names.enumerated().flatMap { index, name in
                [S.element("r\(index)", .row, "AXRow", label: name, y: 100 + Double(index) * 60, width: 600, height: 50),
                 S.element("b\(index)", .button, "AXButton", label: "Arquivar", x: 500, y: 110 + Double(index) * 60, parent: "r\(index)", depth: 2)]
            })
        }
        #expect(!S.kept("b0", list(["Fatura de dezembro", "Contrato assinado"]), list(["Contrato assinado", "Fatura de dezembro"])))
    }

    @Test func firstReviewTextsThatSwapped() {
        func people(_ names: [String]) -> AccessibilitySnapshot {
            S.screen(names.enumerated().map { S.element("e\($0.offset)", .staticText, "AXStaticText", value: $0.element, y: 100 + Double($0.offset) * 30, width: 300, height: 20) })
        }
        #expect(!S.kept("e0", people(["Ana", "Bruno"]), people(["Bruno", "Ana"])))
    }

    @Test(.disabled("Open in the third review: a page without an address")) func firstReviewAnotherPageWithTheSameTitle() {
        func order(_ number: String) -> AccessibilitySnapshot {
            S.screen([S.element("e1", .staticText, "AXStaticText", value: "Pedido \(number)", y: 60, width: 300),
                      S.element("e2", .button, "AXButton", label: "Marcar como entregue", y: 300, width: 200)])
        }
        #expect(!S.kept("e2", order("1001"), order("1002")))
    }

    /// An open menu: a new entry above pushes the others down; the same entry stays when only another menu's text changed.
    @Test func menuItemsAreTheirNames() {
        func menu(_ names: [String]) -> AccessibilitySnapshot {
            S.screen([S.element("m", .menu, "AXMenu", y: 0, width: 200, height: 400)] + names.enumerated().map {
                S.element("i\($0.offset + 1)", .menuItem, "AXMenuItem", label: $0.element, y: Double($0.offset) * 22, width: 200, height: 22, parent: "m", depth: 2)
            })
        }
        #expect(S.kept("i2", menu(["Abrir", "Apagar"]), menu(["Abrir", "Apagar", "Mover"])))
        #expect(!S.kept("i2", menu(["Abrir", "Apagar"]), menu(["Novo", "Abrir", "Apagar"])))
    }

    @Test func costOfTheCheck() {
        func list(_ rows: Int, _ perRow: Int, deep: Int = 0, _ name: String) -> AccessibilitySnapshot {
            var all: [ScreenElement] = (0..<deep).map {
                S.element("w\($0)", .group, "AXGroup", y: 0, width: 900, height: 9000, parent: $0 == 0 ? nil : "w\($0 - 1)", depth: $0)
            }
            for row in 1...rows {
                let y = Double(row) * 40, role: ElementRole = deep == 0 ? .row : .group
                all.append(S.element("r\(row)", role, deep == 0 ? "AXRow" : "AXGroup", y: y, width: 600, height: 38, parent: deep == 0 ? nil : "w\(deep - 1)", depth: deep))
                for text in 1...(perRow - 2) {
                    all.append(S.element("t\(row)-\(text)", .staticText, "AXStaticText", value: "\(name) \(row) \(text)", x: Double(text) * 40, y: y, width: 30, parent: "r\(row)", depth: deep + 1))
                }
                all.append(S.element("b\(row)", .button, "AXButton", label: "Arquivar", x: 500, y: y, parent: "r\(row)", depth: deep + 1))
            }
            return S.screen(all)
        }
        for (what, snapshot) in [("rows 500", list(100, 5, "Item")), ("rows 1000", list(200, 5, "Item")),
                                 ("groups 1000, 30 deep", list(194, 5, deep: 30, "Item")), ("rows 3000", list(600, 5, "Item"))] {
            var times: [Double] = []
            for _ in 0..<40 {
                let start = ContinuousClock.now
                let kept = S.kept("b100", snapshot, snapshot)
                let spent = start.duration(to: .now)
                times.append(Double(spent.components.attoseconds) / 1e15 + Double(spent.components.seconds) * 1000)
                #expect(kept)
            }
            times.sort()
            print("COST \(what) elements=\(snapshot.elements.count) median-ms=\(String(format: "%.2f", times[20])) max-ms=\(String(format: "%.2f", times[39]))")
        }
    }
}

final class ItemReviewCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
