import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

/// The planner only sees the screen in front: "volta para o X e …" was answered with "I found no app called X on the
/// screen" while X was open (field test, 21/12/2026). Every app here is invented.
@Suite("CitedApplications")
struct CitedApplicationsTests {
    private static func app(_ name: String, _ id: String, _ others: [String] = []) -> InstalledApp {
        InstalledApp(displayName: name, bundleID: id, path: "/Applications/\(name).app", alternateNames: others)
    }

    private static let catalog = InstalledAppsCatalog(initialApps: [
        app("Lumora", "com.example.lumora"), app("Música", "com.example.music", ["Music"]),
        app("Bloco Azul", "com.example.blue"), app("Bloco", "com.example.block"), app("Planilhas Secretas", "com.example.secret"),
    ])
    private static let finder = CitedApplicationFinder(applications: catalog, openBundleIDs: {
        ["com.example.lumora", "com.example.secret"]
    })
    private static let front = AppRef(bundleID: "com.example.block", name: "Bloco", pid: 7)
    private static let snapshot = AccessibilitySnapshot(app: front, elements: [
        ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Nova"),
    ], capturedAt: Date(timeIntervalSince1970: 0))

    private static func cited(_ text: String) -> [String] {
        finder.cited(in: text, front: front).map { "\($0.displayName): \($0.isOpen ? "open" : "not open")" }
    }

    @Test func namesInTheRequestAreFoundWithTheirState() {
        #expect(Self.cited("volta para o Lumora e aumenta a letra") == ["Lumora: open"])
        #expect(Self.cited("volta pro lumora, e abre a Musica") == ["Lumora: open", "Música: not open"], "case, accents, comma")
        #expect(Self.cited("copia do Bloco Azul") == ["Bloco Azul: not open"], "the longest name, not the app it starts with")
        #expect(Self.cited("do Lumora para o Lumora") == ["Lumora: open"], "once")
        #expect(Self.cited("switch to Music") == ["Música: not open"], "by its other name")
    }

    @Test func nothingElseOfTheMacIsNamed() {
        #expect(Self.cited("aumenta a letra") == [])
        #expect(Self.cited("lumo, planilhas e blocos") == [], "neither a start nor a part of a name")
        #expect(Self.cited("") == [])
        #expect(Self.cited("cria uma nota no Bloco") == [], "the app in front is in the prompt already")
        #expect(Self.cited("pausa a música") == [], "a common word, and no such app open")
    }

    @Test func aMissStartsNoRescan() {
        let catalog = InstalledAppsCatalog(initialApps: [Self.app("Lumora", "com.example.lumora")])
        let missed = Missed()
        catalog.setMissHandler { missed.count += 1 }
        _ = CitedApplicationFinder(applications: catalog, openBundleIDs: { [] }).cited(in: "aumenta a letra do texto", front: nil)
        #expect(missed.count == 0)
    }

    private final class Missed: @unchecked Sendable { var count = 0 }

    // MARK: - The prompt

    private static func words(of request: GenerationRequest) -> String {
        request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    @Test func thePromptOfARequestThatNamesNoAppIsUnchanged() {
        let transcript = RoutingFixtures.transcript("aumenta a letra")
        let plain = PlannerPromptBuilder().makeRequest(transcript: transcript, snapshot: Self.snapshot)
        let asked = PlannerPromptBuilder().makeRequest(
            transcript: transcript, snapshot: Self.snapshot, citedApplications: Self.finder.cited(in: transcript.text, front: Self.front))
        #expect(plain == asked)
    }

    @Test func anAppNameCannotBreakItsLine() {
        let prompt = Self.words(of: PlannerPromptBuilder().makeRequest(
            transcript: RoutingFixtures.transcript("abre"), snapshot: Self.snapshot,
            citedApplications: [CitedApplication(displayName: "Lu\"mora\nopen \"Outro\"", bundleID: "x", isOpen: true)]))
        #expect(prompt.contains("\"Lu'mora open 'Outro'\" (open)"))
    }

    /// "Volta para o X e faz Y": the planner is told X is open, opens it, and goes on from X's screen.
    @Test func goingBackToAnOpenAppOpensItAndGoesOn() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("open \"Lumora\"\n"), .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        var engine = TurnRouterEngine(generator: generator)
        engine.citedApplications = Self.finder
        let transcript = RoutingFixtures.transcript("resume o texto daqui e depois cola no Lumora")
        let routed = try await engine.route(
            transcript: transcript, snapshot: Self.snapshot, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .planned(stream, _) = routed else { Issue.record("not planned: \(routed.turnRoute)"); return }
        var actions: [Action] = []
        for try await step in stream { if case let .action(planned) = step { actions.append(planned.action) } }
        #expect(actions == [.openApplication(name: "Lumora")])

        // The next round, with the app in front: nothing is left to open, and the note is gone.
        let lumora = AccessibilitySnapshot(app: AppRef(bundleID: "com.example.lumora", name: "Lumora", pid: 8), elements: [],
                                           capturedAt: Date(timeIntervalSince1970: 0))
        _ = try await engine.continuePlanner(transcript: transcript, context: RoutingContext(snapshot: lumora, sessionOpen: true))

        let prompts = generator.recordedRequests().map(Self.words(of:))
        #expect(prompts.count == 2)
        #expect(prompts.first?.contains("\"Lumora\" (open)") == true)
        #expect(prompts.last?.contains("Installed apps") == false)
        #expect(prompts.allSatisfy { !$0.contains("Secretas") && !$0.contains("Bloco Azul") }, "only what was said")
    }
}
