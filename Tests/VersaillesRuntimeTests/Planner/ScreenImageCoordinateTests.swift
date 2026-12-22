import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// An `X,Y` the text model writes is a pixel of the reduced image it saw; the step carries the global point.
@Suite("Image coordinates in a plan", .timeLimit(.minutes(2)))
struct ScreenImageCoordinateTests {
    /// 1512×982 points (a Retina display, 3024×1964 pixels) reduced to 768 pixels wide.
    private static let main = PlannerScreenImage(
        pixelWidth: 768, pixelHeight: 499, frameInPoints: Rect(x: 0, y: 0, width: 1512, height: 982)
    )!

    private func parse(
        _ text: String,
        image: PlannerScreenImage? = main,
        elements: [ScreenElement] = []
    ) async throws -> [PlannedStep] {
        let stream = PlannerTestFixtures.throwingGenerationStream([.textDelta(text)])
        return try await PlannerTestFixtures.collect(
            StreamingPlanParser(screenImage: image)
                .parse(stream, snapshot: PlannerTestFixtures.snapshot(elements: elements), snapshotGeneration: 3)
        )
    }

    private func isClose(_ point: Point, _ x: Double, _ y: Double) -> Bool {
        abs(point.x - x) < 0.001 && abs(point.y - y) < 0.001
    }

    private func clicked(_ steps: [PlannedStep]) throws -> Point {
        let step = try #require(PlannerTestFixtures.actions(from: steps).first)
        guard case let .click(.point(point), _, _) = step.action else {
            throw VersaillesError.invalidInput("not a click at a point: \(step.action)")
        }
        return point
    }

    @Test func aPixelOfTheReducedRetinaImageBecomesAPointOfTheScreen() async throws {
        #expect(isClose(try clicked(try await parse("click 384,249.5\n")), 756, 491))
        #expect(isClose(try clicked(try await parse("click 0,0\n")), 0, 0))
    }

    @Test func aSecondDisplayWithANegativeOriginKeepsItsPlace() async throws {
        let left = PlannerScreenImage(
            pixelWidth: 768, pixelHeight: 432, frameInPoints: Rect(x: -1920, y: -200, width: 1920, height: 1080)
        )
        #expect(isClose(try clicked(try await parse("click 192,108\n", image: left)), -1440, 70))
    }

    @Test func anImageOfOneWindowIsPlacedByTheWindow() async throws {
        let window = PlannerScreenImage(
            pixelWidth: 600, pixelHeight: 400, frameInPoints: Rect(x: 310, y: 95, width: 900, height: 600)
        )
        #expect(isClose(try clicked(try await parse("click 100,40\n", image: window)), 460, 155))
    }

    @Test func eachAxisHasItsOwnScale() async throws {
        let uneven = PlannerScreenImage(
            pixelWidth: 100, pixelHeight: 100, frameInPoints: Rect(x: 0, y: 0, width: 400, height: 200)
        )
        #expect(isClose(try clicked(try await parse("click 50,50\n", image: uneven)), 200, 100))
    }

    @Test func movingDraggingScrollingAndTypingAtAPointAreConvertedToo() async throws {
        let double = PlannerScreenImage(
            pixelWidth: 700, pixelHeight: 400, frameInPoints: Rect(x: 0, y: 0, width: 1400, height: 800)
        )
        let steps = try await parse(
            "move 10,20\ndrag 10,20 30,40\nscroll 10,20 0,-300\ntype \"oi\" 10,20\nclick 10,20 right x2\n", image: double
        )
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
        #expect(PlannerTestFixtures.actions(from: steps).map(\.action) == [
            .moveMouse(to: Point(x: 20, y: 40)),
            .drag(from: Point(x: 20, y: 40), to: Point(x: 60, y: 80)),
            // The distance is not a position: it stays as written.
            .scroll(target: .point(Point(x: 20, y: 40)), dx: 0, dy: -300),
            .typeText(text: "oi", into: .point(Point(x: 20, y: 40))),
            .click(target: .point(Point(x: 20, y: 40)), button: .right, count: 2),
        ])
    }

    @Test(arguments: ["click 768,10", "click 10,499", "click -1,10", "click 1310,820", "drag 10,10 900,10", "move 10,-5"])
    func aPointOutsideTheImageIsCutAndTheReasonGoesToTheNextRound(_ line: String) async throws {
        let steps = try await parse(line + "\n")
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
        #expect(PlannerTestFixtures.lineErrors(from: steps).map(\.reason) == ["X,Y outside the 768x499 screen image"])
    }

    @Test(arguments: ["click 10,10", "move 10,10", "drag 10,10 20,20", "scroll 10,10 0,-100", "type \"oi\" 10,10"])
    func withoutAnImageACoordinateIsCut(_ line: String) async throws {
        let steps = try await parse(line + "\n", image: nil)
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
        #expect(PlannerTestFixtures.lineErrors(from: steps).map(\.reason)
            == ["X,Y without a screen image to read it from; use an element reference"])
    }

    @Test func stepsWithoutCoordinatesNeedNoImage() async throws {
        let steps = try await parse(
            "click @e1\nscroll focused 0,-100\npress cmd+n\ndone\n", image: nil,
            elements: [PlannerTestFixtures.element("e1", label: "Novo")]
        )
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
        #expect(PlannerTestFixtures.actions(from: steps).count == 3)
    }

    @Test func anImageThatCannotBePlacedIsNoImage() {
        #expect(PlannerScreenImage(pixelWidth: 0, pixelHeight: 10, frameInPoints: Rect(x: 0, y: 0, width: 1, height: 1)) == nil)
        #expect(PlannerScreenImage(pixelWidth: 10, pixelHeight: 10, frameInPoints: Rect(x: 0, y: 0, width: 0, height: 1)) == nil)
        #expect(PlannerScreenImage(pixelWidth: 10, pixelHeight: 10, frameInPoints: Rect(x: .nan, y: 0, width: 1, height: 1)) == nil)
    }

    // MARK: The control a point is part of

    private static let full = PlannerScreenImage(
        pixelWidth: 500, pixelHeight: 500, frameInPoints: Rect(x: 0, y: 0, width: 500, height: 500)
    )!

    private func element(_ id: String, _ role: ElementRole, _ frame: Rect, parent: String? = nil, depth: Int = 2,
                         label: String? = nil, enabled: Bool = true) -> ScreenElement {
        var element = PlannerTestFixtures.element(id, role: role, label: label, enabled: enabled, frame: frame, depth: depth)
        element.parent = parent.map(ElementID.init(rawValue:))
        return element
    }

    private func target(_ elements: [ScreenElement], at line: String = "click 110,110\n") async throws -> ActionTarget? {
        let steps = try await parse(line, image: Self.full, elements: elements)
        guard case let .click(target, _, _) = PlannerTestFixtures.actions(from: steps).first?.action else { return nil }
        return target
    }

    @Test func theIconInsideAButtonIsTheButton() async throws {
        let button = element("e1", .button, Rect(x: 100, y: 100, width: 60, height: 40), label: "Enviar")
        let group = element("e2", .group, Rect(x: 102, y: 102, width: 40, height: 30), parent: "e1", depth: 3)
        let icon = element("e3", .image, Rect(x: 105, y: 105, width: 16, height: 16), parent: "e2", depth: 4)
        #expect(try await target([button, group, icon]) == .element(ElementID(rawValue: "e1")))
    }

    @Test func anythingElseStaysAPoint() async throws {
        let point = ActionTarget.point(Point(x: 110, y: 110))
        let button = element("e1", .button, Rect(x: 100, y: 100, width: 60, height: 40), label: "Tocar")
        // The button itself is what is there: the loop finds it at the point.
        #expect(try await target([button]) == point)
        // A video, an icon of no control, a text in a list row.
        let row = element("e4", .row, Rect(x: 0, y: 90, width: 400, height: 40))
        let text = element("e5", .staticText, Rect(x: 90, y: 100, width: 60, height: 20), parent: "e4", depth: 3)
        #expect(try await target([element("e2", .group, Rect(x: 0, y: 0, width: 400, height: 300))]) == point)
        #expect(try await target([row, text]) == point)
        // Something smaller over the button that is no part of it.
        let badge = element("e6", .image, Rect(x: 105, y: 105, width: 10, height: 10))
        #expect(try await target([button, badge]) == point)
        #expect(try await target([]) == point)
    }

    @Test func theIconOfADisabledButtonIsCutLikeTheButton() async throws {
        let button = element("e1", .button, Rect(x: 100, y: 100, width: 60, height: 40), label: "Enviar", enabled: false)
        let icon = element("e3", .image, Rect(x: 105, y: 105, width: 16, height: 16), parent: "e1", depth: 3)
        let steps = try await parse("click 110,110\n", image: Self.full, elements: [button, icon])
        #expect(PlannerTestFixtures.lineErrors(from: steps).map(\.reason) == ["disabled element reference"])
    }
}
