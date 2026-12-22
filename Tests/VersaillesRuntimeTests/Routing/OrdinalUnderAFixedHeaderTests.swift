import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private typealias F = OrdinalFixtures

/// A page of results with a header that stays in place while the list goes under it.
private struct Page {
    enum Header { case landmark, group, looseControls, none }

    var header = Header.landmark
    var headerHeight = 90.0
    /// How far down the page was scrolled.
    var scrolled = 0.0
    var count = 6
    var bottomBar = false
    /// Safari gives the page its whole length, inside the area that scrolls.
    var pageIsWhole = false

    static let top = 160.0, height = 700.0, pitch = 110.0

    func snapshot() -> AccessibilitySnapshot {
        let area = F.element("area", .other, nil, x: 0, y: Self.top, width: 1_200, height: Self.height, rawRole: "AXScrollArea")
        let web = pageIsWhole
            ? F.element("web", .other, nil, x: 0, y: Self.top - scrolled, width: 1_200, height: 3_000, rawRole: "AXWebArea", parent: "area")
            : F.element("web", .other, nil, x: 0, y: Self.top, width: 1_200, height: Self.height, rawRole: "AXWebArea", parent: "area")
        var elements = [area, web]
        let inside = header == .looseControls ? "web" : "header"
        switch header {
        case .landmark:
            elements.append(F.element("header", .group, nil, x: 0, y: Self.top, width: 1_200, height: headerHeight,
                                      rawRole: "AXGroup", subrole: "AXLandmarkBanner", parent: "web"))
        case .group:
            elements.append(F.element("header", .group, nil, x: 0, y: Self.top, width: 1_200, height: headerHeight,
                                      rawRole: "AXGroup", parent: "web"))
        case .looseControls, .none: break
        }
        if header != .none {
            let middle = Self.top + headerHeight / 2
            elements.append(F.element("logo", .link, "Receitas", x: 20, y: middle - 10, width: 80, height: 20, parent: inside))
            elements.append(F.element("field", .textField, nil, x: 120, y: middle - 16, width: 500, height: 32,
                                      placeholder: "Pesquisar receitas", parent: inside))
        }
        // The list starts under the header.
        let first = Self.top + headerHeight + 20 - scrolled
        for index in 0..<count {
            let y = first + Double(index) * Self.pitch
            elements.append(F.element("r\(index + 1)", .link, F.titles[index % F.titles.count] + " \(index)", x: 100, y: y, parent: "web"))
            elements.append(F.element("u\(index + 1)", .link, "receitas.exemplo.com.br › bolo › \(index + 1)", x: 100, y: y + 32,
                                      width: 300, height: 18, parent: "web"))
        }
        if bottomBar {
            elements.append(F.element("bar", .group, nil, x: 0, y: Self.top + Self.height - 80, width: 1_200, height: 80,
                                      rawRole: "AXGroup", parent: "web"))
            elements.append(F.element("accept", .button, "Aceitar", x: 1_000, y: Self.top + Self.height - 60, width: 120, height: 40, parent: "bar"))
        }
        return F.page(elements, windowTitle: "bolo - Receitas")
    }
}

private func resolve(_ text: String, _ page: Page) -> OrdinalTargetResolution {
    guard let reference = OrdinalReference.parse(text) else { return .noCandidates }
    return OrdinalTargeting().resolve(reference, on: page.snapshot())
}

private func isClick(_ resolution: OrdinalTargetResolution) -> Bool {
    if case .target = resolution { true } else { false }
}

@Suite("Ordinal: a list that goes under a fixed header")
struct OrdinalUnderAFixedHeaderTests {
    /// The first item is right under the middle of the header, the second one is the first in sight.
    @Test(arguments: [60.0, 90, 120], [Page.Header.landmark, .group])
    private func whatTheHeaderCoversIsNotCounted(height: Double, header: Page.Header) {
        for pageIsWhole in [false, true] {
            let page = Page(header: header, headerHeight: height, scrolled: 20 + height / 2 + 14, pageIsWhole: pageIsWhole)
            #expect(resolve("clica no primeiro resultado", page) == .target(F.id("r2")))
            #expect(resolve("clica no segundo resultado", page) == .target(F.id("r3")))
            #expect(resolve("clica no último resultado", page) == .target(F.id("r6")))
        }
    }

    /// Further down: two items are above the page's edge, one is behind the header.
    @Test(arguments: [Page.Header.landmark, .group])
    private func whatWentPastTheTopIsNotCountedEither(header: Page.Header) {
        for pageIsWhole in [false, true] {
            let page = Page(header: header, scrolled: 20 + 45 + 14 + 2 * Page.pitch, pageIsWhole: pageIsWhole)
            #expect(resolve("clica no primeiro resultado", page) == .target(F.id("r4")))
            #expect(resolve("clica no terceiro resultado", page) == .target(F.id("r6")))
            // Three in sight: a fourth would be a guess, and "there are only three" is not said of a page with more.
            guard case let .ambiguous(candidates, _) = resolve("clica no quarto resultado", page) else {
                Issue.record("the fourth of three is the model's")
                return
            }
            #expect(candidates == ["r4", "r5", "r6"].map(F.id))
        }
    }

    /// Its middle shows: it is the first one the person sees.
    @Test func anItemTheHeaderOnlyTouchesIsCounted() {
        let page = Page(scrolled: 20 + 10)
        #expect(resolve("clica no primeiro resultado", page) == .target(F.id("r1")))
    }

    /// Nothing says how tall a header with no box of its own is: the model looks at the picture.
    @Test func aHeaderWithNoBoxOfItsOwnLeavesItToTheModel() {
        for scrolled in [79.0, 79 + 2 * Page.pitch] {
            #expect(!isClick(resolve("clica no primeiro resultado", Page(header: .looseControls, scrolled: scrolled))))
        }
    }

    @Test func whatABarAtTheBottomCoversIsNotTheLast() {
        // The sixth item's middle is under the bar.
        let page = Page(count: 6, bottomBar: true)
        let covered = Page(scrolled: 0, count: 6, bottomBar: true).snapshot().elements.first { $0.id == F.id("r6") }
        #expect((covered?.frame?.center.y ?? 0) > Page.top + Page.height - 80)
        #expect(resolve("clica no último resultado", page) == .target(F.id("r5")))
        #expect(resolve("clica no primeiro resultado", page) == .target(F.id("r1")))
    }

    @Test(arguments: [Page.Header.landmark, .group, .looseControls, .none])
    private func atTheTopOfThePageNothingChanges(header: Page.Header) {
        for pageIsWhole in [false, true] {
            // Eight items: the last two are below the fold, and were counted before.
            let page = Page(header: header, count: 8, pageIsWhole: pageIsWhole)
            for (text, id) in [("primeiro", "r1"), ("segundo", "r2"), ("sétimo", "r7"), ("último", "r8")] {
                #expect(resolve("clica no \(text) resultado", page) == .target(F.id(id)), "\(text)")
            }
            #expect(resolve("clica no nono resultado", page) == .tooFew(available: 8))
        }
    }

    /// The box around an item is no header, wherever it is on the page.
    @Test func theBoxAroundAnItemDoesNotCoverIt() {
        var snapshot = Page(header: .none, headerHeight: 0).snapshot()
        snapshot.elements.insert(
            F.element("card", .group, nil, x: 0, y: Page.top, width: 1_200, height: 100, rawRole: "AXGroup", parent: "web"), at: 2)
        for id in ["r1", "u1"] {
            guard let at = snapshot.elements.firstIndex(where: { $0.id == F.id(id) }) else { continue }
            snapshot.elements[at].parent = F.id("card")
        }
        #expect(OrdinalTargeting().resolve(OrdinalReference(position: 1, noun: .result), on: snapshot) == .target(F.id("r1")))
    }
}
