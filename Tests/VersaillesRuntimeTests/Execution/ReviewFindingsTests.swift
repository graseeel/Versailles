import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

private let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

private func element(
    _ id: String, _ role: ElementRole, _ label: String?, x: Double, y: Double, width: Double = 90,
    height: Double = 30, value: String? = nil, parent: String? = nil, rawRole: String? = nil,
    subrole: String? = nil
) -> ScreenElement {
    var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole ?? "", subrole: subrole,
                                label: label, value: value,
                                frame: Rect(x: x, y: y, width: width, height: height), actions: ["AXPress"])
    element.parent = parent.map { ElementID(rawValue: $0) }
    return element
}

private func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date())
}

@Suite("An ad is not the first result")
struct AdMarkerInAValueTests {
    /// The Mac's reader puts the words of a static text in its value.
    @Test(arguments: ["Patrocinado", "Sponsored", "Ad", "Promovido", "Promoted", "Publi", "Publicidade",
                      "Parceria paga"])
    func theMarkerIsReadFromTheValue(_ word: String) throws {
        var elements = [element("m", .staticText, nil, x: 690, y: 190, height: 16, value: word)]
        for (index, title) in ["Loja de ração 2 minutos", "Gatos dormindo 3 minutos", "Gatos pulando 4 minutos"]
            .enumerated() {
            let y = 217 + Double(index) * 267
            elements.append(element("h\(index)", .other, nil, x: 690, y: y, width: 480, height: 24,
                                    rawRole: "AXHeading"))
            elements.append(element("t\(index)", .link, title, x: 690, y: y, width: 480, height: 24,
                                    parent: "h\(index)"))
        }
        let reference = try #require(OrdinalReference.parse("clica no primeiro resultado"))
        #expect(OrdinalTargeting().resolve(reference, on: screen(elements))
            == .ambiguous(candidates: [ElementID(rawValue: "t1"), ElementID(rawValue: "t2")], reason: .advertisement))
    }
}

@Suite("Next outside a player")
struct NextOutsideAPlayerTests {
    private func next(_ elements: [ScreenElement], named: Bool = false) -> ScreenIntentResolution {
        ScreenIntentResolver().resolve(.media(.next), on: screen(elements), audioPlaying: true, namesTheMedia: named)
    }

    @Test(arguments: ["Slide 3", "Próxima etapa", "Next Month", "Próxima foto"])
    func itDoesNotSkipTheSong(_ button: String) {
        #expect(next([element("e", .button, button, x: 20, y: 40)]) == .notScreenResolvable)
    }

    @Test func theScreensOwnNextButtonIsPressed() {
        #expect(next([element("e", .button, "Próximo", x: 20, y: 40)])
            == .actions([.performElementAction(ElementID(rawValue: "e"), name: "AXPress")]))
    }

    @Test func theMediaNamedStillSendsTheKey() {
        #expect(next([], named: true) == .actions([.press(try! KeyCombo(key: "media-next"))]))
    }
}

@Suite("Pause with a floating video window")
struct FloatingPlayerTests {
    private var elements: [ScreenElement] {
        [element("page", .button, "Pause", x: 20, y: 40),
         element("floating", .button, "Pausar", x: 900, y: 700, subrole: ScreenElement.floatingPlayerSubrole)]
    }

    @Test func pausePressesItsButton() {
        #expect(ScreenIntentResolver().resolve(.media(.pause), on: screen(elements), audioPlaying: true)
            == .actions([.performElementAction(ElementID(rawValue: "floating"), name: "AXPress")]))
    }

    /// Nothing but pause looks at that window: its skip buttons are not the page's.
    @Test func nothingElseSeesIt() {
        let back = element("skip", .button, "Avançar 10 segundos", x: 900, y: 700,
                           subrole: ScreenElement.floatingPlayerSubrole)
        #expect(ScreenIntentResolver().resolve(.skip(seconds: 10), on: screen([back]), audioPlaying: true)
            == .notScreenResolvable)
    }
}

@Suite("A page's own field is not the tab search")
struct TabSearchFieldTests {
    @Test func onlyAFieldOutsideThePage() {
        let page = TabSearchFocus(id: "a", rawRole: "AXTextField", names: ["Search tabs and documents"], isInPage: true)
        let own = TabSearchFocus(id: "b", rawRole: "AXTextField", names: ["Search Tabs"])
        #expect(!TabSearch.isSearchField(page))
        #expect(TabSearch.isSearchField(own))
    }
}
