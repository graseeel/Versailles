import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The line that says why "the first video" was left to the model: a code and counts, and no word of the page.
@Suite("Ordinal: why the screen did not settle it")
struct OrdinalGiveUpTests {
    @Test func theCodeAndTheCounts() {
        var page = ResultsPage()
        page.cover("v2")
        #expect(LocalScreenTargets.ordinalGiveUp(for: "clica no segundo vídeo", on: page.snapshot)?.logLine
            == "ordinal gaveUp=covered noun=video position=2 items=5 timed=5 columns=1 ads=0 hidden=0 unclear=1 cut=no offscreen=read")
        #expect(LocalScreenTargets.ordinalGiveUp(for: "clica no nono vídeo", on: ResultsPage().snapshot)?.cause == .tooFew)
        #expect(LocalScreenTargets.ordinalGiveUp(for: "clica no primeiro vídeo", on: ResultsPage(1).snapshot)?.cause == .oneItem)
        #expect(LocalScreenTargets.ordinalGiveUp(for: "clica no primeiro vídeo", on: ResultsPage(0).snapshot)?.cause == .noList)
        var rest = ResultsPage().snapshot
        rest.offscreenLeftOut = true
        #expect(LocalScreenTargets.ordinalGiveUp(for: "clica no último vídeo", on: rest)?.cause == .restNotRead)
    }

    @Test func nothingIsSaidOfWhatWasSettledOrIsNoOrdinal() {
        for text in ["clica no primeiro vídeo", "abre o Safari"] {
            #expect(LocalScreenTargets.ordinalGiveUp(for: text, on: ResultsPage().snapshot) == nil)
        }
    }

    @Test func theRouterTellsItWhenItLooksForAWayWithoutTheModel() {
        let lines = PortableLock(initialState: [String]())
        var engine = TurnRouterEngine()
        engine.onOrdinalGiveUp = { report in lines.withLock { $0.append(report.logLine) } }
        func ask(_ text: String, _ page: ResultsPage) -> Bool {
            engine.needsNoModel(LoopTestFixtures.transcript(text), on: page.snapshot, context: RoutingContext(sessionOpen: true))
        }
        #expect(ask("clica no primeiro vídeo", ResultsPage()))
        #expect(lines.withLock { $0 }.isEmpty)
        #expect(!ask("clica no primeiro vídeo", ResultsPage(1)))
        #expect(lines.withLock { $0 }.count == 1 && lines.withLock { $0 }.first?.hasPrefix("ordinal gaveUp=oneItem ") == true)
        #expect(lines.withLock { $0 }.allSatisfy { !$0.lowercased().contains("gatos") })
    }
}
