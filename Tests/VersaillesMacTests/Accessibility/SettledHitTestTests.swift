import Testing
import VersaillesCore

@testable import VersaillesMac

/// A browser that answers a hit test from memory: the last thing found while the point is inside it, else a guess by the
/// boxes of the page, which does not know what is drawn in front. What is really there is known some milliseconds later,
/// and only for the next question; for the inside of a slider it never is.
private final class Browser {
    struct Thing {
        var name: String
        var frame: Rect
        var isInsideASlider = false
    }

    /// The boxes in the order the guess tries them, and what is really in front.
    var boxes: [Thing]
    var front: [Thing]
    /// How long the real answer takes.
    var delay = Duration.milliseconds(8)
    var last: Thing?
    var asked: [Point] = []
    var slept = Duration.zero
    private var coming: [(at: Duration, thing: Thing)] = []

    init(boxes: [Thing], front: [Thing] = [], last: Thing? = nil) {
        (self.boxes, self.front, self.last) = (boxes, front, last)
    }

    func ask(_ point: Point) -> String? {
        asked.append(point)
        let guess = boxes.first { $0.frame.contains(point) }
        let answer = last.flatMap { $0.frame.contains(point) ? $0 : nil } ?? guess
        if let real = front.first(where: { $0.frame.contains(point) }) ?? guess, !real.isInsideASlider {
            coming.append((slept + delay, real))
        }
        return answer?.name
    }

    func sleep(_ time: Duration) {
        slept += time
        for item in coming where item.at <= slept { last = item.thing }
        coming.removeAll { $0.at <= slept }
    }
}

@Suite("The first answer of a hit test may be an old one or a guess")
struct SettledHitTestTests {
    private static let middle = Point(x: 500, y: 700)
    private static let page = Browser.Thing(name: "page", frame: Rect(x: 0, y: 0, width: 1000, height: 800))
    private static let bar = Browser.Thing(name: "bar", frame: Rect(x: 0, y: 697, width: 1000, height: 6), isInsideASlider: true)
    private static let play = Browser.Thing(name: "play", frame: Rect(x: 10, y: 720, width: 40, height: 40))
    private static let next = Browser.Thing(name: "next", frame: Rect(x: 60, y: 720, width: 40, height: 40))
    private static let dialog = Browser.Thing(name: "dialog", frame: Rect(x: 400, y: 600, width: 200, height: 150))

    private func reaches(_ browser: Browser, clearing places: [Point] = [play.frame.center, next.frame.center]) async throws -> Bool {
        try await SettledHitTest.reaches(
            clearing: places, ask: { _ = browser.ask($0) }, isReached: { browser.ask(Self.middle) == "bar" },
            sleep: { browser.sleep($0) })
    }

    @Test func anOldAnswerIsForgottenAfterAQuestionElsewhere() async throws {
        let browser = Browser(boxes: [Self.bar, Self.play, Self.page], last: Self.page)
        // However often the bar alone is asked about, the page is the answer.
        for _ in 0..<5 {
            #expect(browser.ask(Self.middle) == "page")
            browser.sleep(.milliseconds(50))
        }
        #expect(try await reaches(browser))
        #expect(browser.asked.filter { $0 == Self.play.frame.center }.count == 1)
    }

    @Test func aBusyPageGetsASecondQuestion() async throws {
        let browser = Browser(boxes: [Self.bar, Self.play, Self.next, Self.page], last: Self.page)
        browser.delay = .milliseconds(40)
        #expect(try await reaches(browser))
        #expect(browser.slept <= .milliseconds(150), "\(browser.slept)")
    }

    @Test(arguments: [8, 24])
    func whatIsReallyOverTheBarIsNeverTakenForIt(delay: Int) async throws {
        // Guessed by the boxes, the bar is there: only the next answer names the dialog.
        let old = Browser(boxes: [Self.bar, Self.play, Self.page], front: [Self.dialog], last: Self.page)
        old.delay = .milliseconds(delay)
        #expect(try await !reaches(old))
        let fresh = Browser(boxes: [Self.bar, Self.page], front: [Self.dialog])
        fresh.delay = .milliseconds(delay)
        #expect(fresh.ask(Self.middle) == "bar")
        #expect(try await !SettledHitTest.holds(
            isReached: { fresh.ask(Self.middle) == "bar" }, sleep: { fresh.sleep($0) }))
    }

    @Test func aFreeBarHolds() async throws {
        let browser = Browser(boxes: [Self.bar, Self.play, Self.page])
        #expect(browser.ask(Self.middle) == "bar")
        #expect(try await SettledHitTest.holds(
            isReached: { browser.ask(Self.middle) == "bar" }, sleep: { browser.sleep($0) }))
        #expect(browser.slept <= .milliseconds(60))
    }

    // MARK: A player that answers for all that is drawn in it

    private func isBlind(_ browser: Browser, inside places: [Point] = [play.frame.center, next.frame.center]) async throws -> Bool {
        try await SettledHitTest.isBlind(
            inside: places, ask: { _ = browser.ask($0) }, answersTheHolder: { browser.ask($0) == "page" }, sleep: { browser.sleep($0) })
    }

    /// The browser's own player: the video is the answer for its bar and for each of its buttons.
    @Test func aPlayerThatNamesNoneOfItsControlsSaysNothingOfTheBar() async throws {
        let browser = Browser(boxes: [Self.page])
        #expect(try await isBlind(browser))
        #expect(browser.slept <= .milliseconds(100))
    }

    /// Controls that just came up: the first answers are guesses by their boxes, and the page is busy.
    @Test(arguments: [8, 40, 60])
    func whatIsGuessedFirstIsNotWhatCounts(delay: Int) async throws {
        let browser = Browser(boxes: [Self.play, Self.next, Self.page], front: [Self.page])
        browser.delay = .milliseconds(delay)
        #expect(browser.ask(Self.play.frame.center) == "play", "a guess")
        #expect(try await isBlind(browser))
    }

    /// Something over the bar alone: the buttons beside it still answer for themselves, though the first answer is the old one.
    @Test func withButtonsThatAnswerTheBarIsCovered() async throws {
        for delay in [8, 40, 60] {
            let browser = Browser(boxes: [Self.play, Self.next, Self.page], front: [Self.play, Self.next, Self.dialog], last: Self.page)
            browser.delay = .milliseconds(delay)
            #expect(browser.ask(Self.play.frame.center) == "page", "an old answer")
            #expect(try await !isBlind(browser), "\(delay)")
        }
        // One that answers is enough.
        let half = Browser(boxes: [Self.next, Self.page], front: [Self.next], last: Self.page)
        #expect(try await !isBlind(half))
    }

    @Test func withNoOtherControlNothingIsKnown() async throws {
        let browser = Browser(boxes: [Self.page])
        #expect(try await !isBlind(browser, inside: []))
        #expect(browser.asked.isEmpty)
    }

    @Test func withNothingElseToAskAboutItStaysCovered() async throws {
        let browser = Browser(boxes: [Self.bar, Self.page], last: Self.page)
        #expect(try await !reaches(browser, clearing: []))
        #expect(browser.asked.isEmpty && browser.slept == .zero)
    }

    @Test func onlySmallControlsAwayFromTheBarAreAskedAbout() {
        func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame)
        }
        let screen = [
            element("window", .window, "AXWindow", Self.page.frame),
            element("video", .button, "AXButton", Rect(x: 0, y: 0, width: 1000, height: 690)),
            element("volume", .slider, "AXSlider", Rect(x: 110, y: 720, width: 60, height: 40)),
            element("chapter", .button, "AXButton", Rect(x: 480, y: 697, width: 10, height: 6)),
            element("over", .button, "AXButton", Rect(x: 480, y: 680, width: 60, height: 40)),
            element("below", .link, "AXLink", Rect(x: 500, y: 900, width: 100, height: 30)),
            element("play", .button, "AXButton", Self.play.frame),
            element("next", .button, "AXButton", Self.next.frame)
        ]
        let places = SettledHitTest.places(on: screen, awayFrom: Self.bar.frame, point: Self.middle)
        #expect(places == [Self.next.frame.center, Self.play.frame.center])
    }
}
