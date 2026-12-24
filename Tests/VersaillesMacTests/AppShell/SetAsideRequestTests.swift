import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// Field log (18:41, t=213828): "thinking", then idle 60 ms later, nothing done and nothing said. In the
/// app every request comes from a deliberate press of the shortcut, so one set aside is answered on the pill.
@Suite("Set-aside requests in the app")
struct SetAsideRequestTests {
    private let screen = AccessibilitySnapshot(
        app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 777),
        elements: [ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton",
                                 label: "Nova nota", actions: ["AXPress"])],
        capturedAt: Date()
    )

    private func spoken(_ text: String) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                   startedAt: Date(), updatedAt: Date(), providerID: "parakeet")
    }

    private func reply(to text: String) async throws -> String? {
        let services = RoutingServices(registry: ProviderRegistry())
        let router = await services.makeRouter()
        let route = try await router.route(
            transcript: spoken(text), context: RoutingContext(snapshot: screen, sessionOpen: true)
        )
        guard case let .local(steps, spokenReply) = route else {
            Issue.record("expected an answer on the pill for “\(text)”, got \(route)")
            return nil
        }
        #expect(steps.isEmpty)
        return spokenReply
    }

    @Test func aShortSoundIsAnsweredNotDropped() async throws {
        #expect(try await reply(to: "hum") == SpokenMessages.notARequest(.nothingHeard))
    }

    /// Nobody said that these are for the assistant, and with no text model nobody can: whoever talks there gets no answer.
    @Test(arguments: ["hum", "abre o", "aumenta o volume"])
    func wordsThatMayBeForSomebodyElseAreDropped(_ text: String) async throws {
        var transcript = spoken(text)
        transcript.origin = .openMicrophone
        transcript.goesOn = .perhaps
        let router = await RoutingServices(registry: ProviderRegistry()).makeRouter()
        let route = try await router.route(transcript: transcript, context: RoutingContext(snapshot: screen, sessionOpen: true))
        guard case .ignore = route else {
            Issue.record("expected silence for “\(text)”, got \(route)")
            return
        }
    }

    @Test func aCutRequestSaysItWasCut() async throws {
        #expect(try await reply(to: "abre o") == SpokenMessages.notARequest(.incomplete))
    }

    /// It used to be set aside with "I cannot yet": the system's volume keys do it now.
    @Test func aVolumeRequestPressesTheSystemsVolumeKey() async throws {
        let router = await RoutingServices(registry: ProviderRegistry()).makeRouter()
        let route = try await router.route(
            transcript: spoken("aumenta o volume"), context: RoutingContext(snapshot: screen, sessionOpen: true)
        )
        guard case let .local(steps, _) = route else {
            Issue.record("expected local steps, got \(route)")
            return
        }
        let up = try #require(Action(line: "press volume-up"))
        #expect(steps.map(\.action) == [up, up])
    }

    @Test func aPartialStillNeverActsNorAnswers() async throws {
        let services = RoutingServices(registry: ProviderRegistry())
        let router = await services.makeRouter()
        var partial = spoken("abre o")
        partial.isFinal = false
        guard case .ignore = try await router.route(
            transcript: partial, context: RoutingContext(snapshot: screen, sessionOpen: true)
        ) else {
            Issue.record("a partial must stay silent")
            return
        }
    }

    @Test func everyReasonHasAPortugueseAndAnEnglishSentence() {
        for reason in [SpokenMessages.NotARequestReason.nothingHeard, .incomplete, .notACommand] {
            let pt = SpokenMessages.notARequest(reason, preferredLanguages: ["pt-BR"])
            let en = SpokenMessages.notARequest(reason, preferredLanguages: ["en-US"])
            #expect(!pt.isEmpty && !en.isEmpty && pt != en)
        }
    }
}
