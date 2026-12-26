import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Entra no primeiro" is over when the first one opened: on the page it opened, "first" is another thing.
@Suite("A request one press answers")
struct OnePressRequestTests {
    // MARK: The words

    @Test(arguments: [
        "Entra no primeiro.", "abre o terceiro", "Abre o outro.", "volta pra outra aba", "abre ele", "clica nesse aí, por favor", "vai pro último",
        "abre o segundo resultado", "continua a série", "continue o curso",
        "open the third one", "Go to the first link.", "switch to the other tab", "can you open that one please", "open it", "continue the show",
    ])
    func pointsAtOneThing(_ request: String) { #expect(OnePressRequest.way(of: request) == .there) }

    @Test(arguments: [
        "Pula essa.", "próxima", "O próximo.", "passa pra próxima música", "pula a abertura", "vai pra próxima página", "volta pra anterior",
        "Skip this one.", "next", "the next one", "skip the intro", "go to the previous track",
    ])
    func movesOn(_ request: String) { #expect(OnePressRequest.way(of: request) == .onward) }

    /// More to do, a name that may be of another screen, several, or something no single press gives.
    @Test(arguments: [
        "entra no primeiro e rola até o fim", "abre o segundo e o terceiro", "abre o primeiro e-mail da Ana", "abre o último e-mail", "abre os três primeiros",
        "vai pra semana que vem", "volta pra hoje", "abre o mais barato", "abre o primeiro numa aba nova", "toca o segundo", "apaga essa",
        "pula duas faixas", "pula 10 segundos", "avança o vídeo", "continua", "continua escrevendo até o fim", "abre", "",
        "open the first one and scroll down", "open the first email from Daniel", "open the latest one", "open this in a new tab", "send it",
        "skip two songs", "go to next week", "keep going", "write the first line",
    ])
    func leavesTheRestToTheModel(_ request: String) { #expect(OnePressRequest.way(of: request) == nil) }

    @Test(arguments: [
        ("Volta lá pro começo.", ScrollWay.top), ("sobe até o topo da página", .top), ("vai pro fim", .bottom), ("rola até o final", .bottom),
        ("Go back to the top.", .top), ("scroll to the bottom of the page, please", .bottom),
    ])
    func goesToAnEnd(_ request: String, _ end: ScrollWay) { #expect(OnePressRequest.end(of: request) == end) }

    @Test(arguments: [
        "desce até a equação", "desce mais", "volta pro começo da música", "volta pro começo e lê o título", "põe um título no topo", "lê o começo",
        "scroll to the comments", "go back to the top and read the title", "go to the top song", "what is at the top",
    ])
    func hasNoEndToGoTo(_ request: String) { #expect(OnePressRequest.end(of: request) == nil) }

    @Test(arguments: ["Seleciona o primeiro parágrafo.", "selecione tudo", "por favor, seleciona o título", "Select the first paragraph.", "can you select it all"])
    func onlySelects(_ request: String) { #expect(OnePressRequest.asksOnlyToSelect(request)) }

    @Test(arguments: [
        "seleciona o título e copia", "seleciona o título, põe em negrito", "seleciona pra copiar", "copia o título", "abre a seleção",
        "select the title and make it bold", "select the title, then copy it", "select it to copy",
    ])
    func selectsForSomethingElse(_ request: String) { #expect(!OnePressRequest.asksOnlyToSelect(request)) }

    // MARK: The turn

    private static func element(_ id: String, _ name: String, _ role: ElementRole = .link, parent: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: role == .link ? "AXLink" : "AXButton", title: name,
                      frame: Rect(x: 100, y: 200, width: 200, height: 20), actions: ["AXPress"],
                      parent: parent.map(ElementID.init(rawValue:)), app: LoopTestFixtures.sampleApp)
    }

    /// One window title for the screen before the turn and one after each step; the last one stays.
    private static func screens(
        _ titles: [String], button: String = "Item", dialogAfter: Int? = nil
    ) -> @Sendable (Int?) -> AccessibilitySnapshot {
        { index in
            let at = index.map { $0 + 1 } ?? 0
            var elements = [element("e1", button), element("e2", "Outro", .button), element("e3", "Passo \(at)", .button)]
            if let dialogAfter, at > dialogAfter {
                elements.append(ScreenElement(id: ElementID(rawValue: "e8"), role: .other, rawRole: "AXSheet", app: LoopTestFixtures.sampleApp))
                elements.append(element("e9", "OK", .button, parent: "e8"))
            }
            var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: nil)
            snapshot.windowTitle = titles[min(at, titles.count - 1)]
            return snapshot
        }
    }

    @Test("The press opened another page: nothing else is asked nor done", arguments: ["entra no primeiro", "open the first one"])
    func anotherPageEndsIt(_ request: String) async {
        let model = TimedPlannerModel(rounds: [["click @e1"], ["click @e2"], ["done"]], screen: Self.screens(["Busca", "Voos"]))
        let run = await model.run(request)
        #expect(run.executedVerbs == ["click"])
        #expect(model.account.calls == 1)
        #expect(run.shownErrors.isEmpty)
    }

    @Test("So does the page that only shows after a wait")
    func anotherPageAfterAWait() async {
        let model = TimedPlannerModel(rounds: [["click @e1"], ["wait 500"], ["click @e2"]], screen: Self.screens(["Busca", "Busca", "Voos"]))
        let run = await model.run("abre o outro")
        #expect(run.executedVerbs == ["click", "wait"])
        #expect(model.account.calls == 2)
    }

    @Test("The next one, on the same page: the control says so", arguments: ["pula essa", "skip this one"])
    func movedOnTheSamePage(_ request: String) async {
        let named = TimedPlannerModel(rounds: [["click @e1"], ["click @e1"]], screen: Self.screens(["Rádio"], button: "Próxima"))
        #expect(await named.run(request).executedVerbs == ["click"])
        let other = TimedPlannerModel(rounds: [["click @e1"], ["click @e2"], ["done"]], screen: Self.screens(["Rádio"], button: "Mais opções"))
        #expect(await other.run(request).executedVerbs == ["click", "click"], "a menu that opened is only half the way")
    }

    @Test("A request with more to do, the same page, or a question over it goes on", arguments: [
        ("entra no primeiro e rola até o fim", ["Busca", "Voos"], nil), ("abre o primeiro e-mail da Ana", ["Busca", "Voos"], nil),
        ("entra no primeiro", ["Busca"], nil), ("entra no primeiro", ["Busca", "(2) Busca"], nil), ("entra no primeiro", ["Busca", "Abrir?"], 0),
    ] as [(String, [String], Int?)])
    func goesOn(_ request: String, _ titles: [String], _ dialogAfter: Int?) async {
        let model = TimedPlannerModel(rounds: [["click @e1"], ["click @e2", "done"]], screen: Self.screens(titles, dialogAfter: dialogAfter))
        #expect(await model.run(request).executedVerbs == ["click", "click"])
    }

    @Test("One scroll all the way is the whole of it; a shorter one, or to the other end, is not", arguments: [
        ("volta pro começo", "scroll @e2 top", 1), ("go to the bottom", "scroll @e2 bottom", 1), ("volta pro começo", "scroll @e2 up", 2),
        ("desce até a equação", "scroll @e2 bottom", 2),
    ])
    func oneScrollToTheEnd(_ request: String, _ line: String, _ rounds: Int) async {
        let model = TimedPlannerModel(rounds: [[line], ["done"]], screen: Self.screens(["Receita"]))
        #expect(await model.run(request).executedVerbs == ["scroll"])
        #expect(model.account.calls == rounds)
    }

    @Test("On Windows a wheel that moved nothing does not finish the request; on Mac behavior stays unchanged")
    func aStillWheelDoesNotFinishOnWindows() {
        let scroll = Action.scroll(target: .focused, dx: 0, dy: ScrollWay.bottom.dy)
        let still = RepeatedStepGuard.Worked(action: scroll, scene: StepScene(), changedScreen: false, pictureChange: 0, round: 0)
        let before = LoopTestFixtures.snapshot(elements: [])
        #expect(!OnePressRequest.isDone("vai pro fim da página", by: still, on: before, leaving: before, system: .windows))
        #expect(OnePressRequest.isDone("vai pro fim da página", by: still, on: before, leaving: before, system: .mac))
        let moved = RepeatedStepGuard.Worked(action: scroll, scene: StepScene(), changedScreen: true, pictureChange: 0.2, round: 0)
        #expect(OnePressRequest.isDone("vai pro fim da página", by: moved, on: before, leaving: before, system: .windows))
        var other = before
        other.windowTitle = "Bateria Longa scrollY=500"
        #expect(OnePressRequest.isDone("vai pro fim da página", by: still, on: before, leaving: other, system: .windows))
    }

    @Test("What selects the text ends a request to select it; one click does not, nor when there is more to do", arguments: [
        ("seleciona o primeiro parágrafo", "click @e1 x3", 1), ("select all of it", "press cmd+a", 1), ("seleciona o primeiro parágrafo", "click @e1", 2),
        ("seleciona o primeiro parágrafo e copia", "click @e1 x3", 2),
    ])
    func selectsOnce(_ request: String, _ line: String, _ rounds: Int) async {
        let model = TimedPlannerModel(rounds: [[line], ["done"]], screen: Self.screens(["Receita"]))
        #expect(await model.run(request).executedVerbs.count == 1)
        #expect(model.account.calls == rounds)
    }

    @Test("Only a press counts, not an app or an address opened on the way")
    func openingSomethingIsNotThePress() async {
        let model = TimedPlannerModel(rounds: [["open \"Mail\""], ["click @e1", "done"]], screen: Self.screens(["Mesa", "Entrada"]))
        #expect(await model.run("abre o primeiro").executedVerbs == ["open", "click"])
    }

    @Test("Another address is another page, whatever the title and whatever opened over it")
    func anotherAddress() {
        func screen(_ address: UInt64?, sheet: Bool = false) -> AccessibilitySnapshot {
            var snapshot = LoopTestFixtures.snapshot(elements: sheet
                ? [ScreenElement(id: ElementID(rawValue: "e1"), role: .other, rawRole: "AXGroup", subrole: "AXApplicationDialog")] : [])
            snapshot.windowTitle = "Loja"
            snapshot.pageFingerprint = address
            return snapshot
        }
        func isDone(_ now: AccessibilitySnapshot, inDialog: Bool = false, byModel: Bool = true) -> Bool {
            var scene = StepScene(targetRole: .link, targetName: "Fone")
            scene.isInDialog = inDialog
            let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
            return OnePressRequest.isDone("abre o terceiro", by: .init(action: click, scene: scene, changedScreen: true, round: 0, byModel: byModel),
                                          on: screen(1), leaving: now)
        }
        #expect(isDone(screen(2)))
        #expect(isDone(screen(2, sheet: true)), "a notice of cookies on the new page is not part of the request")
        #expect(!isDone(screen(1)) && !isDone(screen(nil)))
        #expect(!isDone(screen(2), inDialog: true), "the answer to a dialog is not what was pointed at")
        #expect(!isDone(screen(2), byModel: false))
        #expect(!OnePressRequest.isDone("abre o terceiro", by: nil, on: screen(1), leaving: screen(2)))
    }
}
