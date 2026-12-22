import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private typealias F = OrdinalFixtures

/// A page of videos as sites draw it today: a column of titles read out with their length, and other things around it.
struct ResultsPage {
    var elements: [ScreenElement] = [
        OrdinalFixtures.element("web", .other, nil, x: 0, y: 160, width: 1_400, height: 800, rawRole: "AXWebArea"),
    ]

    mutating func add(_ id: String, x: Double = 600, y: Double, width: Double = 480) {
        elements.append(OrdinalFixtures.element("h" + id, .other, nil, x: x, y: y, width: width, height: 24, rawRole: "AXHeading", parent: "web"))
        elements.append(OrdinalFixtures.element(id, .link, "Gatos dormindo no telhado \(id) 3 minutos", x: x, y: y, width: width, height: 24, parent: "h" + id))
    }

    /// `count` videos, one under another.
    init(_ count: Int = 5) {
        for index in 0..<count { add("v\(index + 1)", y: 200 + Double(index) * 140) }
    }

    /// Three cards side by side, under the videos.
    mutating func addCards(y: Double, rows: Int = 1) {
        for index in 0..<(3 * rows) { add("card\(index + 1)", x: 200 + Double(index % 3) * 300, y: y + Double(index / 3) * 200, width: 260) }
    }

    /// Something drawn over the page with no box of its own, such as the small window of a player.
    mutating func cover(_ id: String) {
        guard let frame = elements.first(where: { $0.id == OrdinalFixtures.id(id) })?.frame else { return }
        elements.append(OrdinalFixtures.element("over", .button, "Fechar", x: frame.minX + 100, y: frame.minY - 10, width: 200, height: 44, parent: "web"))
    }

    var snapshot: AccessibilitySnapshot { OrdinalFixtures.page(elements, windowTitle: "gatos") }

    func resolve(_ text: String) -> OrdinalTargetResolution {
        OrdinalReference.parse(text).map { OrdinalTargeting().resolve($0, on: snapshot) } ?? .noCandidates
    }

    func isSettled(_ text: String) -> Bool {
        if case .target = resolve(text) { true } else { false }
    }
}

@Suite("Ordinal: what is further down the page does not change the first one")
struct OrdinalResultsPageTests {
    @Test func cardsSideBySideBelowTheAskedVideo() {
        for rows in [1, 2] {
            var page = ResultsPage(3)
            page.addCards(y: 700, rows: rows)
            #expect(page.resolve("clica no primeiro vídeo") == .target(F.id("v1")))
            #expect(page.resolve("clica no terceiro vídeo") == .target(F.id("v3")))
            // Among the cards, or from the end, there is no one order.
            #expect(!page.isSettled("clica no quarto vídeo"))
            #expect(!page.isSettled("clica no último vídeo"))
        }
    }

    @Test func cardsAboveTheVideosAreStillADoubt() {
        var page = ResultsPage(0)
        page.addCards(y: 180)
        for index in 0..<4 { page.add("v\(index + 1)", y: 400 + Double(index) * 140) }
        #expect(!page.isSettled("clica no primeiro vídeo"))
    }

    /// Two short videos in a column at the left, higher than the list: the list is the other one, or nobody knows.
    @Test func aSmallColumnBesideTheListIsNotTheList() {
        for count in [3, 6] {
            var page = ResultsPage(0)
            page.add("side1", x: 40, y: 180, width: 300)
            page.add("side2", x: 40, y: 230, width: 300)
            for index in 0..<count { page.add("v\(index + 1)", y: 280 + Double(index) * 100) }
            #expect(page.resolve("clica no primeiro vídeo") != .target(F.id("side1")))
        }
    }

    @Test func somethingOverAnItemFurtherDown() {
        for covered in ["v4", "v5"] {
            var page = ResultsPage()
            page.cover(covered)
            #expect(page.resolve("clica no primeiro vídeo") == .target(F.id("v1")))
            #expect(page.resolve("clica no terceiro vídeo") == .target(F.id("v3")))
            #expect(!page.isSettled("clica no quinto vídeo"))
            #expect(!page.isSettled("clica no último vídeo"))
        }
    }

    @Test func somethingOverTheAskedItemOrOneBeforeIt() {
        var page = ResultsPage()
        page.cover("v2")
        #expect(page.resolve("clica no primeiro vídeo") == .target(F.id("v1")))
        #expect(!page.isSettled("clica no segundo vídeo"))
        #expect(!page.isSettled("clica no terceiro vídeo"))
    }
}
