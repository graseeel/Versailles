import Testing
@testable import VersaillesCore

@Suite("A video alone in full screen")
struct PlayerOnScreenTests {
    private static func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect, _ depth: Int, _ label: String? = "") -> ScreenElement {
        var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, depth: depth)
        element.label = label
        return element
    }

    private static func screen(_ size: Size, page: Rect? = nil, video: Rect? = nil, more: [ScreenElement] = []) -> [ScreenElement] {
        let whole = Rect(x: 0, y: 0, width: size.width, height: size.height), page = page ?? whole
        return [element("w", .window, "AXWindow", whole, 0, "Navegador"), element("page", .other, "AXWebArea", page, 1),
                element("video", .group, "AXGroup", video ?? page, 2), element("empty", .group, "AXGroup", video ?? page, 3)] + more
    }

    /// The screens of the Macs sold today, and one turned on its side.
    @Test(arguments: [Size(width: 1512, height: 982), Size(width: 1470, height: 956), Size(width: 2560, height: 1080), Size(width: 1080, height: 1920)])
    func itHasTheShapeOfTheScreen(size: Size) {
        let screen = Self.screen(size)
        #expect(PlayerOnScreen.surface(among: screen)?.id.rawValue == "video")
        #expect(PlayerOnScreen.presence(among: screen) == .shapeOfOne)
        #expect(!PlayerOnScreen.isPlainlyThere(among: screen))
    }

    @Test func withAnythingElseToSeeItIsAPage() {
        let size = Size(width: 1512, height: 982), place = Rect(x: 100, y: 100, width: 300, height: 40)
        for other in [Self.element("t", .staticText, "AXStaticText", place, 2, "Título"), Self.element("l", .link, "AXLink", place, 2),
                      Self.element("i", .image, "AXImage", place, 2, "Gráfico"), Self.element("f", .textField, "AXTextField", place, 2)] {
            #expect(PlayerOnScreen.presence(among: Self.screen(size, more: [other])) == .none, "\(other.id)")
        }
    }

    @Test func inAWindowOrWithRoomAroundItNothingIsKnown() {
        let size = Size(width: 1512, height: 982)
        #expect(PlayerOnScreen.presence(among: Self.screen(size, page: Rect(x: 0, y: 87, width: 1512, height: 895))) == .none)
        #expect(PlayerOnScreen.presence(among: Self.screen(size, video: Rect(x: 0, y: 0, width: 1512, height: 700))) == .none)
    }

    /// The browser's own buttons are out of the page, and off the screen: they say nothing of what the page shows.
    @Test func whatIsOutOfThePageDoesNotCount() {
        let button = Self.element("back", .button, "AXButton", Rect(x: 0, y: -41, width: 34, height: 34), 1, "Voltar")
        #expect(PlayerOnScreen.presence(among: Self.screen(Size(width: 1512, height: 982), more: [button])) == .shapeOfOne)
    }
}
