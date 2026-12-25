import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
#if os(Linux)
@testable import VersaillesLinux
#else
@testable import VersaillesWindows
#endif

/// The router of the app has what the Mac's `InvokedRouter` has. What it leaves out falls to a default of the protocol, which
/// no compiler tells.
@Suite struct WindowsInvokedRouterTests {
    private static let front = AppRef(bundleID: "org.example.Ardia", name: "Ardia", pid: 4_242)
    private static let screen = AccessibilitySnapshot(app: front, elements: [], capturedAt: Date(timeIntervalSince1970: 0))

    private struct Applications: FastPathApplicationResolving {
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            TextNormalizer.normalize(name) == "ardia" ? FastPathApplication(displayName: "Ardia", bundleID: "org.example.Ardia") : nil
        }
    }

    private struct WindowMenu: MenuCommandPressing {
        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome { .notPressed }
        func pressMenuItem(
            titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
        ) async -> MenuCommandOutcome { .pressed }
    }

    private func router(_ generator: FakeGeneratorProvider? = nil, menu: WindowMenu? = nil) -> WindowsInvokedRouter {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Applications()), generator: generator)
        engine.citedApplications = CitedApplicationFinder(applications: Applications(), openBundleIDs: { ["org.example.Ardia"] })
        engine.menuCommand = menu
        return WindowsInvokedRouter(engine: engine, agent: AgentProcessIdentity(pids: [1], bundleIDPrefixes: ["dev.versailles"]))
    }

    @Test("A window that was put in its half leaves nothing to run, and nothing to explain", arguments: [
        "põe o Ardia na esquerda", "põe essa janela na direita", "put Ardia on the left",
    ])
    func placesTheFrontWindow(_ request: String) async throws {
        let now = Date(timeIntervalSince1970: 0)
        let transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                    providerID: FastPathEngine.typedProviderID, origin: .typed)
        let route = try await router(menu: WindowMenu()).route(
            transcript: transcript, context: RoutingContext(snapshot: Self.screen, sessionOpen: true))
        guard case let .local(steps, reply) = route else { Issue.record("not local: \(route)"); return }
        #expect(steps.isEmpty && reply == nil)
    }

    @Test("What is told names what there is on this system")
    func namesWhatThereIs() {
        #expect(WindowsOverlay.asCalledHere("Conecte um em Ajustes › Provedores.") == "Conecte um em Configurações › Provedores.")
        #expect(WindowsOverlay.asCalledHere("No celular, abra Ajustes › Wi-Fi.") == "No celular, abra Ajustes › Wi-Fi.")
        for language in ["pt-BR", "en-US"] {
            for half in WindowHalf.allCases { #expect(!SpokenMessages.windowNotPlaced(half, preferredLanguages: [language]).contains("macOS")) }
        }
    }

    @Test("A text there is can be written again, gone on with and corrected by the text model")
    func writesAgain() async throws {
        func words(_ stream: (WindowsInvokedRouter) -> AsyncThrowingStream<String, Error>?) async throws -> String? {
            let generator = FakeGeneratorProvider(events: [.textDelta("O mar é azul."), .finished(GenerationUsage(model: "fake", total: .zero))])
            guard let stream = stream(router(generator)) else { return nil }
            var text = ""
            for try await piece in stream { text += piece }
            return text
        }
        let old = "O mar e azul."
        #expect(try await words { $0.directTextStream(instruction: "mais curto", rewriting: old, goingOn: false, locale: "pt-BR") } == "O mar é azul.")
        #expect(try await words { $0.directTextStream(instruction: "continua", rewriting: old, goingOn: true, locale: "pt-BR") } == "O mar é azul.")
        #expect(try await words { $0.directTextStream(instruction: "corrige", revising: old, isAgain: false, locale: "pt-BR") } == "O mar é azul.")
    }
}
