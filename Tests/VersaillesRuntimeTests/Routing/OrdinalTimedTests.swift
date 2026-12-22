import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

/// A results page whose pictures the tree does not show: each result is a link inside a heading, its length at the
/// end of its name. The titles are invented.
private struct Titles {
    var elements: [ScreenElement] = []

    mutating func add(_ id: String, _ name: String, y: Double, height: Double = 47, underHeading: Bool = true) {
        let frame = Rect(x: 690, y: y, width: 480, height: height)
        if underHeading {
            elements.append(ScreenElement(id: ElementID(rawValue: "h" + id), role: .other, rawRole: "AXHeading",
                                          frame: frame, app: browser))
        }
        elements.append(ScreenElement(
            id: ElementID(rawValue: id), role: .link, rawRole: "AXLink", label: name, frame: frame, isEnabled: true,
            actions: ["AXPress"], parent: underHeading ? ElementID(rawValue: "h" + id) : nil, app: browser))
    }

    var page: AccessibilitySnapshot {
        AccessibilitySnapshot(app: browser, windowTitle: "Resultados", elements: elements,
                              capturedAt: Date(timeIntervalSince1970: 1))
    }

    /// Three videos, a list with no length between the first two, and one below the fold.
    static var results: AccessibilitySnapshot {
        var titles = Titles()
        titles.add("a", "Receita de bolo de fubá na panela 19 minutos", y: 217)
        titles.add("list", "Todas as receitas de bolo reunidas", y: 420, height: 24)
        titles.add("b", "Bolo de cenoura sem forno 1 hora e 5 minutos", y: 620, height: 23)
        titles.add("c", "Pão de queijo em três passos 4 minutos e 30 segundos", y: 751, height: 23)
        titles.add("below", "Cocada cremosa de colher 8 minutos", y: 973, height: 0)
        return titles.page
    }
}

@Suite("Ordinal: titles that end with their length")
struct OrdinalTimedTests {
    @Test(arguments: [
        ("clica no primeiro vídeo", "a"), ("abre o segundo vídeo", "b"), ("clica no terceiro vídeo", "c"),
        ("clica no último vídeo", "c"), ("abre o primeiro resultado", "a"),
    ])
    func theAskedOneIsChosen(_ said: String, _ id: String) throws {
        let reference = try #require(OrdinalReference.parse(said))
        #expect(OrdinalTargeting().resolve(reference, on: Titles.results) == .target(ElementID(rawValue: id)))
    }

    @Test(arguments: [
        ("Aprenda a afinar o violão 12 minutos", true), ("Show completo 2 horas", true),
        ("Easy chords for beginners 3 minutes, 46 seconds", true), ("5 minutos", false),
        ("Como fazer arroz em 5 minutos sem queimar", false), ("Entrevista da semana", false),
    ])
    func aTitleThenItsLength(_ name: String, _ isTimed: Bool) {
        #expect(OrdinalTargeting.endsWithLength(name) == isTimed)
    }

    @Test func aLinkOutsideAHeadingIsNoTimedTitle() {
        var titles = Titles()
        titles.add("a", "Receita de bolo de fubá na panela 19 minutos", y: 217, underHeading: false)
        #expect(OrdinalTargeting.timedTitles(in: titles.page).isEmpty)
    }
}
