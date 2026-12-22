import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The free part of a target under other windows")
struct FreePartTests {
    private let target = Rect(x: 100, y: 100, width: 200, height: 40)

    @Test func theCentreWhenNothingIsOverIt() {
        #expect(FreePart.point(of: target, under: []) == target.center)
        // Over a corner only, or over nothing of it.
        #expect(FreePart.point(of: target, under: [Rect(x: 0, y: 0, width: 150, height: 120)]) == target.center)
        #expect(FreePart.point(of: target, under: [Rect(x: 400, y: 0, width: 50, height: 500)]) == target.center)
    }

    @Test func theMiddleOfTheLargestPartLeft() {
        #expect(FreePart.point(of: target, under: [Rect(x: 0, y: 0, width: 220, height: 500)]) == Point(x: 260, y: 120))
        // Two windows leave 30 on the left and 50 between them.
        let two = [Rect(x: 130, y: 90, width: 100, height: 100), Rect(x: 280, y: 90, width: 100, height: 100)]
        #expect(FreePart.point(of: target, under: two) == Point(x: 255, y: 120))
    }

    @Test func nothingWhenAllIsCovered() {
        #expect(FreePart.point(of: target, under: [Rect(x: 90, y: 90, width: 300, height: 300)]) == nil)
        let halves = [Rect(x: 90, y: 90, width: 110, height: 90), Rect(x: 200, y: 90, width: 110, height: 90)]
        #expect(FreePart.point(of: target, under: halves) == nil)
        #expect(FreePart.point(of: target, under: [Rect(x: 101, y: 90, width: 300, height: 300)]) == nil, "one point is a line")
    }

    @Test func thePlacesOfAPageAreAllFree() {
        let page = Rect(x: 0, y: 0, width: 1000, height: 800)
        let window = Rect(x: 0, y: 500, width: 600, height: 300)
        let places = FreePart.places(in: page, under: [window], near: Point(x: 100, y: 700))
        #expect(!places.isEmpty && places.count <= 8)
        #expect(places.allSatisfy { page.contains($0) && !window.contains($0) })
        #expect(FreePart.places(in: page, under: [page], near: page.center).isEmpty)
        // Less than the grid sees is still found.
        let nearlyAll = Rect(x: 0, y: 0, width: 1000, height: 760)
        #expect(FreePart.places(in: page, under: [nearlyAll], near: page.center) == [Point(x: 500, y: 780)])
    }

    @Test func thePlaceOnABarIsTheNearestFreeOne() {
        let bar = Rect(x: 0, y: 700, width: 1000, height: 6)
        let window = Rect(x: 100, y: 500, width: 300, height: 300)
        #expect(FreePart.along(bar, nearest: 700, under: [window]) == Point(x: 700, y: 703))
        #expect(FreePart.along(bar, nearest: 350, under: [window]) == Point(x: 404, y: 703))
        #expect(FreePart.along(bar, nearest: 120, under: [window]) == Point(x: 96, y: 703))
        #expect(FreePart.along(bar, nearest: 350, under: [Rect(x: -10, y: 500, width: 1100, height: 300)]) == nil)
    }

    @Test func theShorterWayOutIsTaken() {
        let page = Rect(x: 0, y: 0, width: 1000, height: 800)
        let button = Rect(x: 50, y: 600, width: 80, height: 30)
        #expect(FreePart.shift(of: button, under: [Rect(x: 0, y: 500, width: 400, height: 300)], within: page) == -142)
        #expect(FreePart.shift(of: button, under: [Rect(x: 0, y: 400, width: 400, height: 240)], within: page) == 52)
        #expect(FreePart.shift(of: button, under: [page], within: page) == nil)
    }

    @Test func theSizeOfAStepIgnoresTheSecondThatPlayedMeanwhile() {
        #expect(ProgressBarSteps.size(from: 60, to: 66, forward: true) == 5)
        #expect(ProgressBarSteps.size(from: 60, to: 56, forward: false) == 5)
        #expect(ProgressBarSteps.size(from: 60, to: 61, forward: true) == nil)
        #expect(ProgressBarSteps.size(from: 60, to: 55, forward: true) == nil)
    }

    @Test func theRestNeverGoesPastWhatWasAsked() {
        #expect(ProgressBarSteps.next(at: 66, goal: 70, step: 5, forward: true) == .go(1))
        #expect(ProgressBarSteps.next(at: 65, goal: 67, step: 5, forward: true) == .go(0))
        #expect(ProgressBarSteps.next(at: 70, goal: 65, step: 10, forward: true) == .takeBack)
        #expect(ProgressBarSteps.next(at: 55, goal: 30, step: 5, forward: false) == .go(5))
        #expect(ProgressBarSteps.next(at: 62, goal: 120, step: 2, forward: true) == .takeBack, "too many")
    }
}
