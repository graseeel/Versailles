import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("Router session context")
struct RouterSessionContextTests {
    /// The app's own router once rebuilt this by hand and forgot `audioPlaying`: "pausa a música" then never used
    /// the media key there, while every test of the engine passed. A new field fails here until it is carried.
    @Test func everyFieldOfTheLoopContextReachesTheRouter() {
        var full = RoutingContext(
            history: [JournalEntry(redactedLine: "press cmd+n", outcome: .success, duration: .zero,
                                   undoStrategy: .none(reason: "test"))],
            sessionOpen: true, snapshotGeneration: 3,
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 10, height: 10),
            observationMetadata: ObservationMetadata())
        full.pictureCheck = ScreenPictureCheck { true }
        full.audioPlaying = true
        full.mediaPosition = 70
        full.pointer = Point(x: 3, y: 4)
        full.chosenItem = ItemButtonFinder(PostScreens.feed()).items(for: .like).first
        full.chosenName = "IMG_0412.jpg"
        full.writesInAnItem = true
        full.earlier = [.init(said: "abre o Safari", outcome: .did(["open \"Safari\""]))]
        full.plannerHint = "App fact"

        let blank = Mirror(reflecting: RouterSessionContext(RoutingContext())).children
        let filled = Mirror(reflecting: RouterSessionContext(full)).children
        #expect(blank.count == filled.count)
        for (empty, carried) in zip(blank, filled) {
            #expect(String(reflecting: empty.value) != String(reflecting: carried.value),
                    "\(carried.label ?? "?") does not reach the router")
        }
    }

    @Test func theRequestOfAnEarlierTurnStandsInForAMissingHistory() {
        var context = RoutingContext()
        context.recentRequestLine = "scroll down 3"
        #expect(RouterSessionContext(context).lastActionLine == "scroll down 3")
    }
}
