import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Screens made by hand for the choice of what "scroll down" scrolls.
enum ScrollScreens {
    static let app = AppRef(bundleID: "com.example.app", name: "App", pid: 42)
    static let screen = Rect(x: 0, y: 0, width: 1440, height: 900)

    static func element(
        _ id: String, _ rawRole: String, _ frame: Rect?, in parent: String? = nil,
        focused: Bool = false, subrole: String? = nil, title: String? = nil
    ) -> ScreenElement {
        let role: ElementRole = switch rawRole {
        case "AXWindow": .window
        case "AXScrollArea": .scrollArea
        case "AXList", "AXTable", "AXOutline": .list
        case "AXTextArea": .textArea
        case "AXTextField", "AXSecureTextField", "AXSearchField": .textField
        case "AXSlider": .slider
        case "AXToolbar": .toolbar
        case "AXButton": .button
        case "AXGroup", "AXSheet": .group
        default: .other
        }
        return ScreenElement(
            id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, title: title, frame: frame,
            isFocused: focused, parent: parent.map { ElementID(rawValue: $0) }, app: app
        )
    }

    static func snapshot(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: app, windowTitle: "Window", elements: elements, capturedAt: Date(),
            focusedElement: elements.first(where: \.isFocused)?.id
        )
    }

    static let window = element("w", "AXWindow", Rect(x: 0, y: 0, width: 1200, height: 800))

    /// A browser: address bar in the toolbar, the page below it, taller than the window.
    static func browser(addressFocused: Bool = false, extra: [ScreenElement] = []) -> [ScreenElement] {
        [
            window,
            element("bar", "AXToolbar", Rect(x: 0, y: 0, width: 1200, height: 80), in: "w"),
            element("url", "AXTextField", Rect(x: 200, y: 20, width: 700, height: 30), in: "bar",
                    focused: addressFocused),
            element("view", "AXScrollArea", Rect(x: 0, y: 80, width: 1200, height: 720), in: "w"),
            element("page", "AXWebArea", Rect(x: 0, y: -300, width: 1200, height: 3000), in: "view"),
        ] + extra
    }

    /// Mail: a narrow list on the left, the message on the right.
    static func mail(listFocused: Bool) -> [ScreenElement] {
        [
            window,
            element("listScroll", "AXScrollArea", Rect(x: 0, y: 50, width: 300, height: 750), in: "w"),
            element("list", "AXTable", Rect(x: 0, y: 50, width: 300, height: 2000), in: "listScroll",
                    focused: listFocused),
            element("message", "AXScrollArea", Rect(x: 300, y: 50, width: 900, height: 750), in: "w"),
        ]
    }

    static func choose(
        _ elements: [ScreenElement], pointer: Point? = nil, screens: [Rect] = [screen],
        lastClick: Point? = nil, keeping: ScrollAnchor? = nil
    ) -> ScrollChoice? {
        ScrollAreaChooser.choose(
            in: snapshot(elements), surroundings: PointerSurroundings(pointer: pointer, screens: screens),
            lastClick: lastClick, keeping: keeping
        )
    }
}

@Suite("What a scroll without a target scrolls")
struct ScrollAreaChooserTests {
    typealias S = ScrollScreens

    @Test("focus in the address bar: the page")
    func addressBar() throws {
        let choice = try #require(S.choose(S.browser(addressFocused: true)))
        #expect(choice.area.id.rawValue == "view")
        #expect(choice.visible == Rect(x: 0, y: 80, width: 1200, height: 720))
        #expect(choice.point == Point(x: 600, y: 440))
    }

    @Test("nothing focused: the largest area")
    func nothingFocused() {
        #expect(S.choose(S.browser())?.area.id.rawValue == "view")
    }

    @Test("a search field inside the page: the page, and not at the field")
    func searchInPage() throws {
        let field = S.element("q", "AXTextField", Rect(x: 400, y: 420, width: 400, height: 40), in: "page",
                              focused: true)
        let choice = try #require(S.choose(S.browser(extra: [field])))
        #expect(choice.area.id.rawValue == "view")
        #expect(!field.frame!.contains(choice.point))
    }

    @Test("mail, nothing focused or the narrow list focused by the app: the message")
    func mail() {
        #expect(S.choose(S.mail(listFocused: false))?.area.id.rawValue == "message")
        #expect(S.choose(S.mail(listFocused: true))?.area.id.rawValue == "message")
    }

    @Test("the narrow list counts when it was clicked last, or the pointer is on it")
    func clickedList() {
        let inList = Point(x: 100, y: 300)
        #expect(S.choose(S.mail(listFocused: true), lastClick: inList)?.area.id.rawValue == "listScroll")
        let pointed = S.choose(S.mail(listFocused: true), pointer: inList)
        #expect(pointed?.area.id.rawValue == "listScroll")
        #expect(pointed?.point == inList)
    }

    @Test("a narrow list that is the only area counts")
    func onlyList() {
        let elements = Array(S.mail(listFocused: true).prefix(3))
        #expect(S.choose(elements)?.area.id.rawValue == "listScroll")
    }

    @Test("no readable area: the middle of the front window; no window: nothing")
    func noArea() {
        let button = S.element("b", "AXButton", Rect(x: 10, y: 10, width: 50, height: 20), in: "w")
        let choice = S.choose([S.window, button])
        #expect(choice?.area.id.rawValue == "w")
        #expect(choice?.point == Point(x: 600, y: 400))
        #expect(S.choose([]) == nil)
    }

    @Test("a sheet in front rules over the window behind it")
    func sheet() {
        let sheet = S.element("s", "AXSheet", Rect(x: 300, y: 100, width: 600, height: 400), in: "w")
        let inside = S.element("l", "AXScrollArea", Rect(x: 320, y: 150, width: 560, height: 300), in: "s")
        #expect(S.choose(S.browser(extra: [sheet, inside]))?.area.id.rawValue == "l")
        let bare = S.choose(S.browser(extra: [sheet]))
        #expect(bare?.area.id.rawValue == "s")
        #expect(bare?.point == Point(x: 600, y: 300))
    }

    @Test("a page's dialog rules only while it holds the focus: a cookie notice does not take the scroll")
    func webDialog() {
        let banner = S.element("d", "AXGroup", Rect(x: 0, y: 700, width: 1200, height: 100), in: "page",
                               subrole: "AXApplicationDialog")
        #expect(S.choose(S.browser(extra: [banner]))?.area.id.rawValue == "view")
        let button = S.element("ok", "AXButton", Rect(x: 20, y: 720, width: 80, height: 30), in: "d", focused: true)
        #expect(S.choose(S.browser(extra: [banner, button]))?.area.id.rawValue == "d")
    }

    @Test("a window half off the screen: never a point outside it")
    func halfOffScreen() throws {
        let window = S.element("w", "AXWindow", Rect(x: 1000, y: 0, width: 1200, height: 800))
        let area = S.element("a", "AXScrollArea", Rect(x: 1000, y: 0, width: 1200, height: 800), in: "w")
        let choice = try #require(S.choose([window, area]))
        #expect(S.screen.contains(choice.point))
        #expect(choice.point.x == 1220)
    }

    @Test("a second monitor, left of the main one")
    func secondMonitor() throws {
        let second = Rect(x: -1920, y: 0, width: 1920, height: 1080)
        let window = S.element("w", "AXWindow", Rect(x: -1600, y: 100, width: 1000, height: 700))
        let area = S.element("a", "AXScrollArea", Rect(x: -1600, y: 100, width: 1000, height: 700), in: "w")
        let choice = try #require(S.choose([window, area], pointer: Point(x: 500, y: 500),
                                           screens: [S.screen, second]))
        #expect(choice.point == Point(x: -1100, y: 450))
    }

    @Test("a password field in the middle of the page is not the point, nor is a map or an inner list")
    func obstaclesInTheMiddle() throws {
        for role in ["AXSecureTextField", "AXSlider", "AXMap", "AXScrollArea"] {
            let thing = S.element("x", role, Rect(x: 450, y: 340, width: 300, height: 200), in: "page")
            let choice = try #require(S.choose(S.browser(extra: [thing])))
            #expect(choice.area.id.rawValue == "view", "\(role)")
            #expect(!thing.frame!.contains(choice.point), "\(role)")
            #expect(choice.visible.contains(choice.point), "\(role)")
        }
    }

    @Test("the pointer already inside the area stays; outside, or over a field, it moves")
    func pointerStays() {
        let inside = Point(x: 900, y: 700)
        #expect(S.choose(S.browser(), pointer: inside)?.point == inside)
        #expect(S.choose(S.browser(), pointer: Point(x: 600, y: 10))?.point == Point(x: 600, y: 440))
        let field = S.element("q", "AXTextField", Rect(x: 880, y: 680, width: 100, height: 40), in: "page")
        #expect(S.choose(S.browser(extra: [field]), pointer: inside)?.point == Point(x: 600, y: 440))
    }

    @Test("a toolbar's list is never the area, even when focused")
    func toolbarList() {
        let menu = S.element("m", "AXList", Rect(x: 200, y: 50, width: 700, height: 500), in: "bar", focused: true)
        #expect(S.choose(S.browser(extra: [menu]))?.area.id.rawValue == "view")
    }

    @Test("the kept area stays while it exists, whatever takes the focus; gone, another is chosen")
    func keptArea() throws {
        let first = try #require(S.choose(S.mail(listFocused: true), lastClick: Point(x: 100, y: 300)))
        #expect(first.area.id.rawValue == "listScroll")
        let later = S.choose(S.mail(listFocused: false), keeping: first.anchor)
        #expect(later?.area.id.rawValue == "listScroll")
        let gone = S.mail(listFocused: false).filter { !["listScroll", "list"].contains($0.id.rawValue) }
        #expect(S.choose(gone, keeping: first.anchor)?.area.id.rawValue == "message")
    }

    /// Ten times the elements cost about ten times the time, and one choice costs about as much as a few plain
    /// passes over the same elements. Both are told against work timed on the same core in the same rounds, so a
    /// slower machine moves both sides alike. (On a fast Mac: under 1 ms with 300 elements, under 5 ms with 3 000.)
    @Test("the choice grows with the number of elements, not with its square, and costs a few passes over them")
    func cost() async {
        let small = Self.page(elements: 300), large = Self.page(elements: 3_000)
        let surroundings = PointerSurroundings(pointer: nil, screens: [S.screen])
        let choose: @Sendable (AccessibilitySnapshot) -> Void = {
            _ = ScrollAreaChooser.choose(in: $0, surroundings: surroundings, lastClick: nil, keeping: nil)
        }
        let times = await fastestThreadCPUTimes(rounds: 15, [
            { choose(small) }, { choose(large) }, { Self.plainPass(large) },
        ])
        let growth = times[1] / times[0], passes = times[1] / times[2]
        print("scroll-choice 300=\(times[0]) 3000=\(times[1]) growth=\(growth) passes=\(passes)")
        #expect(growth < 20, "300: \(times[0]), 3 000: \(times[1])")
        #expect(passes < 4, "3 000: \(times[1]), one plain pass: \(times[2])")
    }

    private static func page(elements count: Int) -> AccessibilitySnapshot {
        let filler = (0..<(count - 5)).map { index in
            S.element("f\(index)", index % 40 == 0 ? "AXTextField" : "AXButton",
                      Rect(x: Double(index % 30) * 40, y: 90 + Double(index / 30) * 20, width: 36, height: 16),
                      in: "page")
        }
        return S.snapshot(S.browser(extra: filler))
    }

    /// The least a choice has to do: find every element by its id once.
    private static func plainPass(_ snapshot: AccessibilitySnapshot) {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let children = snapshot.elements.reduce(into: 0) { if let parent = $1.parent, byID[parent] != nil { $0 += 1 } }
        precondition(children > 0) // portable-allow-trap: test helper, keeps the pass from being optimised away
    }
}
