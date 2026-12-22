import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesMac

/// The app's own router, not the engine alone: what the session knows about sound must get through it.
@Suite("AppShell router context")
struct InvokedRouterContextTests {
    @Test(arguments: [true, false])
    func pauseTheMusicUsesTheMediaKeyOnlyWithSoundPlaying(playing: Bool) async throws {
        let engine = RoutingServices(registry: ProviderRegistry(),
                                     applications: InstalledAppsCatalog(initialApps: []))
        let router = InvokedRouter(engine: TurnRouterEngine(fastPath: engine.fastPath))
        let app = AppRef(bundleID: "com.twitter.twitter-mac", name: "X", pid: 7)
        let button = ScreenElement(id: ElementID(rawValue: "pause"), role: .button, rawRole: "AXButton",
                                   label: "Pause", frame: Rect(x: 10, y: 10, width: 40, height: 40),
                                   isEnabled: true, actions: ["AXPress"], app: app)
        var context = RoutingContext(snapshot: AccessibilitySnapshot(
            app: app, windowTitle: "Video", elements: [button], capturedAt: Date(timeIntervalSince1970: 1_000)),
            sessionOpen: true)
        context.audioPlaying = playing
        let now = Date()
        let route = try await router.route(transcript: Transcript(
            id: UUID(), text: "pausa a música", isFinal: true, locale: "pt-BR",
            startedAt: now, updatedAt: now, providerID: "apple-speech"), context: context)
        guard case let .local(steps, _) = route else {
            Issue.record("expected a local route")
            return
        }
        #expect((steps.map(\.action) == [ScreenIntentResolver.mediaKey]) == playing, "\(steps.map(\.action))")
    }
}
