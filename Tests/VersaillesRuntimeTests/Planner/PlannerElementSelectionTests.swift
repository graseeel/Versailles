import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// What the request lists when the window has more than fits, and how each line is written.
@Suite("PlannerPromptBuilder element selection")
struct PlannerElementSelectionTests {
    private func element(
        _ id: String, _ role: ElementRole, _ label: String? = nil, value: String? = nil, depth: Int = 2,
        x: Double = 10, y: Double = 20, width: Double = 100, parent: String? = nil, enabled: Bool = true,
        focused: Bool = false, selected: Bool = false, actions: [String] = [], subrole: String? = nil,
        onScreen: Bool = true
    ) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: "AX\(role.rawValue)", subrole: subrole, label: label,
            value: value, frame: onScreen ? Rect(x: x, y: y, width: width, height: 20) : nil, isEnabled: enabled,
            isFocused: focused, isSelected: selected, actions: actions,
            parent: parent.map { ElementID(rawValue: $0) }, depth: depth)
    }

    private func prompt(_ elements: [ScreenElement], saying say: String = "faz isso", budget: Int = 1_200) -> String {
        let request = PlannerPromptBuilder(configuration: PlannerPromptConfiguration(snapshotTokenBudget: budget))
            .makeRequest(transcript: PlannerTestFixtures.transcript(say),
                         snapshot: PlannerTestFixtures.snapshot(elements: elements))
        return request.messages[1].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    private func line(_ id: String, in prompt: String) -> String? {
        prompt.split(separator: "\n").map(String.init).first { $0.hasPrefix("@\(id) ") }
    }

    /// The shape of a real window: a long list first, the toolbar at the end of the tree.
    private func listThenToolbar(rows: Int = 200) -> [ScreenElement] {
        var elements = (1...rows).map { index in
            element("r\(index)", .row, "Registro número \(index)", depth: 4, y: Double(index * 22), width: 600)
        }
        elements.append(element("new", .button, "Nova Pasta", depth: 2, x: 700, width: 30))
        elements.append(element("share", .button, "Compartilhar", depth: 2, x: 740, width: 30))
        return elements
    }

    @Test func aControlAfterALongListIsListedAndTheListKeepsItsBeginningAndSaysHowMuchIsLeft() {
        let user = prompt(listThenToolbar(), budget: 300)

        #expect(line("new", in: user) != nil)
        #expect(line("share", in: user) != nil)
        #expect(line("r1", in: user) != nil)
        #expect(line("r2", in: user) != nil)
        #expect(line("r200", in: user) == nil)
        let shown = user.split(separator: "\n").filter { $0.hasPrefix("@r") }.count
        #expect(user.contains("not listed: \(200 - shown) row\n</screen>"))
    }

    @Test func nothingIsCountedAsLeftOutWhenEverythingFits() {
        #expect(!prompt(listThenToolbar(rows: 3)).contains("not listed"))
    }

    @Test func whatTheRequestNamesIsListedHoweverLateItComes() {
        let user = prompt(listThenToolbar(), saying: "abre o registro 187", budget: 300)

        #expect(line("r187", in: user) != nil)
        #expect(line("new", in: user) != nil)
    }

    @Test func aWordThatFitsManyElementsDoesNotPushEverythingElseOut() {
        let user = prompt(listThenToolbar(), saying: "apaga um registro", budget: 300)

        #expect(line("new", in: user) != nil)
        #expect(line("share", in: user) != nil)
    }

    @Test func aPassageWithTheRequestsWordsDoesNotPassForAName() {
        var elements = (1...12).map { index in
            element("p\(index)", .staticText,
                    value: "Parágrafo \(index) sobre a reunião de quinta e tudo o que ficou combinado nela para o mês",
                    y: Double(index * 22), width: 700)
        }
        elements.append(element("send", .button, "Enviar", x: 700, width: 30))
        let user = prompt(elements, saying: "avisa que a reunião de quinta mudou", budget: 40)

        #expect(line("send", in: user) != nil)
        #expect(line("p1", in: user) == nil)
    }

    @Test func focusAndSelectionSurviveATightBudget() {
        var elements = listThenToolbar()
        elements[149].isSelected = true
        elements.append(element("f", .textArea, "Corpo", value: "Oi", x: 300, focused: true))
        let user = prompt(elements, budget: 60)

        #expect(line("f", in: user) != nil)
        #expect(line("r150", in: user) != nil)
    }

    @Test func usableControlsComeBeforeLooseTextAndDisabledOnes() {
        let elements = [
            element("t", .staticText, value: "Um texto solto qualquer da janela"),
            element("off", .button, "Avançar", x: 200, enabled: false),
            element("hidden", .button, "Recolhido", x: 300, onScreen: false),
            element("ok", .button, "Continuar", x: 400),
        ]
        let user = prompt(elements, budget: 12)

        #expect(line("ok", in: user) != nil)
        #expect(line("t", in: user) == nil)
        #expect(line("off", in: user) == nil)
        #expect(line("hidden", in: user) == nil)
    }

    @Test func aTextThatOnlyRepeatsItsRowGivesWayFirstAndIsStillListedWhenThereIsRoom() {
        let elements = [
            element("row", .row, "Transferências"),
            element("text", .staticText, value: "Transferências", depth: 3, parent: "row"),
            element("other", .staticText, value: "Atualizado ontem", depth: 3, parent: "row"),
        ]
        let tight = prompt(elements, budget: 24)
        #expect(line("row", in: tight) != nil)
        #expect(line("other", in: tight) != nil)
        #expect(line("text", in: tight) == nil)
        // Not counted as something the model is missing.
        #expect(!tight.contains("not listed"))

        #expect(line("text", in: prompt(elements)) != nil)
    }

    @Test func aDefaultStateAndWhatClickAlreadyDoesAreNotWritten() {
        let elements = [
            element("b", .button, "Salvar", actions: ["AXPress", "AXShowMenu", "AXScrollToVisible"]),
            element("row", .row, "Item", x: 200, actions: ["AXShowDefaultUI", "AXShowAlternateUI"]),
            element("f", .textField, "Nome", value: "Ana", x: 300, actions: ["AXConfirm"]),
            element("t", .staticText, value: "Total", x: 400),
        ]
        let user = prompt(elements)

        #expect(line("b", in: user) == #"@b button "Salvar""#)
        #expect(line("row", in: user) == #"@row row "Item""#)
        #expect(line("f", in: user) == #"@f textField "Nome" value="Ana""#)
        #expect(line("t", in: user) == #"@t text "Total""#)
    }

    @Test func statesAndTheActionsClickDoesNotCoverAreKept() {
        let elements = [
            element("s", .slider, "Volume", value: "0,5", actions: ["AXIncrement", "AXDecrement"]),
            element("g", .group, "Cartão", x: 200, actions: ["AXPress"]),
            element("off", .checkbox, "Avisar", value: "1", x: 300, enabled: false, selected: true,
                    actions: ["AXPress"]),
        ]
        let user = prompt(elements)

        #expect(line("s", in: user) == #"@s slider "Volume" value="0,5" actions=["AXIncrement","AXDecrement"]"#)
        #expect(line("g", in: user) == #"@g group "Cartão" actions=["AXPress"]"#)
        #expect(line("off", in: user) == #"@off checkbox "Avisar" value="1" state=disabled,selected"#)
    }

    /// Password, card and CPF stay hidden in every place a line can take text from.
    @Test func passwordsCardsAndCPFStayHiddenInEveryFormOfLine() {
        let password = "trocar-esta-senha-9"
        let card = "4111 1111 1111 1111"
        let cpf = "529.982.247-25"
        let plainCPF = "52998224725"
        let elements = [
            element("row", .row, "CPF \(cpf)"),
            element("inRow", .staticText, value: "CPF \(cpf)", depth: 3, parent: "row"),
            element("loose", .staticText, value: card),
            element("field", .textField, "Documento", value: plainCPF),
            element("secret", .textField, "Senha", value: password, subrole: "AXSecureTextField"),
            element("named", .button, "Pagar com \(card)"),
        ]
        for say in ["mostra o cpf", "usa \(card) e \(cpf)", "a senha é \(password)"] {
            let user = prompt(elements, saying: say)
            let screen = user.components(separatedBy: "<screen>").last ?? ""

            #expect(!screen.contains(password))
            #expect(!screen.contains(card))
            #expect(!screen.contains(cpf))
            #expect(!screen.contains(plainCPF))
            #expect(screen.contains(#"value="⟦secure⟧""#))
            #expect(screen.contains("⟦redacted:credit-card⟧"))
            #expect(screen.contains("⟦redacted:government-id⟧"))
        }
    }

    @Test func theSystemTextSaysWhatXAndYAre() {
        let request = PlannerPromptBuilder().makeRequest(
            transcript: PlannerTestFixtures.transcript(), snapshot: PlannerTestFixtures.snapshot())
        let system = request.messages[0].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()

        #expect(system.contains("X,Y in attached-image pixels"))
        #expect(system.contains("never without an image, never from <history>"))
        #expect(!system.contains("never read X,Y off it"))
    }
}
