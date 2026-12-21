import Testing
import VersaillesPlatform

@Suite("Pointer travel")
struct PointerTravelTests {
    @Test func aHopTakesTheMinimumAndALongTripTheMaximum() {
        #expect(PointerTravel.duration(distance: 0) == .milliseconds(90))
        #expect(PointerTravel.duration(distance: 10) == .milliseconds(91))
        #expect(PointerTravel.duration(distance: 3_000) == .milliseconds(200))
    }

    @Test func theTimeGrowsWithTheDistanceAndStaysInsideTheRange() {
        var previous = Duration.zero
        for distance in stride(from: 0.0, through: 2_000.0, by: 50.0) {
            let duration = PointerTravel.duration(distance: distance)
            #expect(duration >= PointerTravel.minimum)
            #expect(duration <= PointerTravel.maximum)
            #expect(duration >= previous)
            previous = duration
        }
    }

    @Test func nonsenseDistancesFallBackToTheMinimum() {
        #expect(PointerTravel.duration(distance: .nan) == PointerTravel.minimum)
        #expect(PointerTravel.duration(distance: .infinity) == PointerTravel.minimum)
        #expect(PointerTravel.duration(distance: -5) == PointerTravel.minimum)
    }
}
