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

    // MARK: The page itself

    /// A browser's window whose page is as wide for its height as a video: the boxes the browser puts around the page are as large as it.
    private static func window(_ height: Double, inside: [ScreenElement]) -> [ScreenElement] {
        let window = Rect(x: 0, y: 30, width: 1512, height: height), page = Rect(x: 0, y: 117, width: 1512, height: height - 87)
        return [element("w", .window, "AXWindow", window, 0, "Navegador"), element("frame", .group, "AXGroup", window, 1),
                element("tools", .group, "AXGroup", Rect(x: 0, y: 71, width: 1512, height: 46), 2),
                element("around", .group, "AXGroup", Rect(x: 0, y: 116, width: 1512, height: height - 86), 2),
                element("holder", .group, "AXGroup", page, 3), element("scroll", .scrollArea, "AXScrollArea", page, 4),
                element("page", .other, "AXWebArea", page, 5)] + inside
    }

    private static func video(_ frame: Rect, controls: Bool, depth: Int = 6) -> [ScreenElement] {
        let box = [element("video", .group, "AXGroup", frame, depth), element("empty", .group, "AXGroup", frame, depth + 1)]
        guard controls else { return box }
        return box + [element("play", .button, "AXButton", Rect(x: frame.minX + 16, y: frame.maxY - 88, width: 64, height: 64), depth + 2, "reproduzir"),
                      element("bar", .slider, "AXSlider", Rect(x: frame.minX, y: frame.maxY - 24, width: frame.size.width, height: 24), depth + 1,
                              "barra de progressão de vídeo")]
    }

    /// The windows of a Mac of 14 inches, with and without the menu bar and the Dock.
    @Test(arguments: [944.0, 982, 930, 952, 915], [true, false])
    func thePageIsNeverThePlayer(height: Double, controls: Bool) {
        let frame = Rect(x: 306, y: 190, width: 900, height: 507)
        let title = Self.element("title", .staticText, "AXStaticText", Rect(x: 306, y: 140, width: 300, height: 30), 6, "Aula")
        #expect(PlayerOnScreen.surface(among: Self.window(height, inside: [title] + Self.video(frame, controls: controls)))?.id.rawValue == "video")
        // With no video in it, nothing is one.
        #expect(PlayerOnScreen.presence(among: Self.window(height, inside: [title])) == .none)
    }

    /// A box of the page as large as the page, with the player inside.
    @Test(arguments: [Rect(x: 306, y: 190, width: 900, height: 507), Rect(x: 40, y: 200, width: 640, height: 360), Rect(x: 500, y: 200, width: 640, height: 480)])
    func norIsABoxAsLargeAsThePageThatHoldsOne(frame: Rect) {
        let whole = Self.element("main", .group, "AXGroup", Rect(x: 0, y: 117, width: 1512, height: 857), 6)
        let screen = Self.window(944, inside: [whole] + Self.video(frame, controls: true, depth: 7))
        #expect(PlayerOnScreen.surface(among: screen)?.id.rawValue == "video", "\(frame)")
    }

    /// The video that does fill its page is still the player, with its controls or without them.
    @Test(arguments: [true, false])
    func aVideoAsLargeAsThePageIsThePlayer(controls: Bool) {
        let screen = Self.window(944, inside: Self.video(Rect(x: 0, y: 117, width: 1512, height: 857), controls: controls))
        #expect(PlayerOnScreen.surface(among: screen)?.id.rawValue == "video")
    }

    /// The browser's own buttons are out of the page, and off the screen: they say nothing of what the page shows.
    @Test func whatIsOutOfThePageDoesNotCount() {
        let button = Self.element("back", .button, "AXButton", Rect(x: 0, y: -41, width: 34, height: 34), 1, "Voltar")
        #expect(PlayerOnScreen.presence(among: Self.screen(Size(width: 1512, height: 982), more: [button])) == .shapeOfOne)
    }
}
