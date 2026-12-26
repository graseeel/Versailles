import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("AppMention")
struct AppMentionTests {
    private var sampleApps: [InstalledApp] {
        [
            InstalledApp(displayName: "Ajustes do Sistema", bundleID: "com.apple.systempreferences", path: "/System/Applications/System Settings.app", alternateNames: ["System Settings"]),
            InstalledApp(displayName: "Ardia", bundleID: "com.ardia.app", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app", alternateNames: ["Calculator"]),
            InstalledApp(displayName: "Calendário", bundleID: "com.apple.iCal", path: "/System/Applications/Calendar.app", alternateNames: ["Calendar"]),
            InstalledApp(displayName: "Fotos", bundleID: "com.apple.Photos", path: "/System/Applications/Photos.app", alternateNames: ["Photos"]),
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
            InstalledApp(displayName: "Música", bundleID: "com.apple.Music", path: "/System/Applications/Music.app", alternateNames: ["Music"]),
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app", alternateNames: ["Notes"]),
            InstalledApp(displayName: "Pré-Visualização", bundleID: "com.apple.Preview", path: "/System/Applications/Preview.app", alternateNames: ["Preview"]),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        ]
    }

    @Test func filterLimitsToSixAndMatchesLocalizedNamesIgnoringCaseAndAccents() {
        let filter = AppMentionFilter(apps: sampleApps)

        let initial = filter.filter(query: "")
        #expect(initial.count == 6)
        #expect(initial.first?.displayName == "Ajustes do Sistema")

        let calcMatches = filter.filter(query: "CALC")
        #expect(calcMatches.map(\.displayName) == ["Calculadora"])

        let accentMatches = filter.filter(query: "pre")
        #expect(accentMatches.first?.displayName == "Pré-Visualização")

        let musicMatches = filter.filter(query: "musica")
        #expect(musicMatches.map(\.displayName) == ["Música"])

        let musicUpperAccent = filter.filter(query: "MÚSICA")
        #expect(musicUpperAccent.map(\.displayName) == ["Música"])

        // Alternate English name still finds and displays the system-language name.
        let alternateMatches = filter.filter(query: "calculator")
        #expect(alternateMatches.map(\.displayName) == ["Calculadora"])

        // Word-boundary match finds "Google Chrome" for "chrome".
        let wordMatches = filter.filter(query: "chrome")
        #expect(wordMatches.map(\.displayName) == ["Google Chrome"])
    }

    @Test func triggerDetectionIgnoresSlashEmailsAndSpaceAfterAt() {
        var composer = AppMentionComposer(rawText: "abre /notas")
        #expect(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count) == nil)

        composer.setPlainText("envia para marina@example.com")
        #expect(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count) == nil)

        composer.setPlainText("encontro @ casa")
        #expect(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count) == nil)

        composer.setPlainText("abre @")
        let emptyTrigger = composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count)
        #expect(emptyTrigger == AppMentionTrigger(anchorUTF16Offset: 5, lengthUTF16: 1, query: ""))

        composer.setPlainText("abre @google ch")
        let spacedTrigger = composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count)
        #expect(spacedTrigger == AppMentionTrigger(anchorUTF16Offset: 5, lengthUTF16: 10, query: "google ch"))
    }

    @Test func composerInsertsPillAndSingleBackspaceDeletesEntireMention() throws {
        var composer = AppMentionComposer(rawText: "abre @ard")
        let trigger = try #require(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count))
        let ardia = MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")

        let cursorAfterInsert = composer.insertMention(ardia, replacing: trigger)
        #expect(cursorAfterInsert == 6)
        #expect(composer.rawText == "abre \(AppMentionComposer.attachmentString)")
        #expect(composer.mentions == [ardia])
        #expect(composer.serializedText == "abre @Ardia")

        // Single backspace right after the pill removes the entire mention atomically.
        let cursorAfterBackspace = composer.deleteBackward(cursorUTF16Offset: cursorAfterInsert)
        #expect(cursorAfterBackspace == 5)
        #expect(composer.rawText == "abre ")
        #expect(composer.mentions.isEmpty)
        #expect(composer.serializedText == "abre ")
    }

    @Test func composerHandlesMultipleMentionsAndSelectiveAtomicDeletion() throws {
        let safari = MentionedApplication(bundleID: "com.apple.Safari", displayName: "Safari")
        let notas = MentionedApplication(bundleID: "com.apple.Notes", displayName: "Notas")
        var composer = AppMentionComposer(rawText: "copia de @saf")

        let firstTrigger = try #require(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count))
        _ = composer.insertMention(safari, replacing: firstTrigger)
        composer.replace(rawText: composer.rawText + " para @not", mentions: composer.mentions)
        let secondTrigger = try #require(composer.activeTrigger(cursorUTF16Offset: composer.rawText.utf16.count))
        let endCursor = composer.insertMention(notas, replacing: secondTrigger)

        #expect(composer.serializedText == "copia de @Safari para @Notas")
        #expect(composer.mentions == [safari, notas])

        _ = composer.deleteBackward(cursorUTF16Offset: endCursor)
        #expect(composer.serializedText == "copia de @Safari para ")
        #expect(composer.mentions == [safari])
    }

    @Test func onlyTaggedApplicationReachesPlannerAndDecisionModelsNeverTheCatalog() {
        let ardia = InstalledApp(displayName: "Ardia", bundleID: "com.ardia.app", path: "/Applications/Ardia.app")
        let secretApps = [
            InstalledApp(displayName: "SentinelPrivateVault", bundleID: "com.example.vault", path: "/Applications/SentinelPrivateVault.app"),
            InstalledApp(displayName: "SentinelMedicalRecords", bundleID: "com.example.med", path: "/Applications/SentinelMedicalRecords.app"),
            InstalledApp(displayName: "1Password", bundleID: "com.1password.1password", path: "/Applications/1Password.app"),
        ]
        let catalog = InstalledAppsCatalog(initialApps: [ardia] + secretApps)
        let filter = AppMentionFilter(apps: catalog.snapshot())
        let chosen = filter.filter(query: "ard").first!

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(
            id: UUID(),
            text: "cria uma nota no @Ardia",
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: "keyboard",
            mentionedApplications: [MentionedApplication(bundleID: chosen.bundleID, displayName: chosen.displayName)]
        )
        let snapshot = AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 100),
            windowTitle: "Desktop",
            elements: [],
            capturedAt: now,
            truncated: false,
            focusedElement: nil
        )

        let plannerRequest = PlannerPromptBuilder().makeRequest(transcript: transcript, snapshot: snapshot)
        let plannerText = plannerRequest.messages.flatMap(\.content).compactMap { part -> String? in
            if case let .text(text) = part { return text }
            return nil
        }.joined(separator: "\n")

        #expect(plannerText.contains("Ardia"))
        #expect(plannerText.contains("com.ardia.app"))
        for secret in secretApps {
            #expect(!plannerText.contains(secret.displayName), "Planner leaked unchosen app \(secret.displayName)")
            #expect(!plannerText.contains(secret.bundleID), "Planner leaked unchosen bundle \(secret.bundleID)")
        }

        let decisionRequest = DecisionBatchBuilder().makeRequest(
            transcript: transcript,
            snapshot: snapshot,
            fastPathReason: .unresolvedTarget,
            needsAddressedCheck: false,
            needsTargetBox: false
        )
        let decisionText = decisionRequest.evidence.compactMap { item -> String? in
            if case let .text(text) = item.value { return "\(item.key)=\(text)" }
            return nil
        }.joined(separator: "\n")

        #expect(decisionText.contains("mentioned_apps="))
        #expect(decisionText.contains("Ardia"))
        #expect(decisionText.contains("com.ardia.app"))
        for secret in secretApps {
            #expect(!decisionText.contains(secret.displayName), "Decision leaked unchosen app \(secret.displayName)")
            #expect(!decisionText.contains(secret.bundleID), "Decision leaked unchosen bundle \(secret.bundleID)")
        }
    }

    @Test func sessionCoordinatorOpensMentionedAppDirectlyByBundleIDAndShowsLocalizedName() async throws {
        let ardia = InstalledApp(displayName: "Ardia", bundleID: "com.ardia.app", path: "/Applications/Ardia.app")
        let catalog = InstalledAppsCatalog(initialApps: [ardia])
        let apps = FakeApplicationController()
        let overlay = FakeOverlay()
        let gateSpy = MentionGateSpy()

        let router = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: nil) // Prove open works without FastPath name recognition.
        )
        let session = SessionCoordinator(
            dependencies: .init(
                router: MentionRouterAdapter(engine: router),
                gate: gateSpy,
                executor: ActionExecutor(
                    input: FakeInputDriver(),
                    applications: apps,
                    accessibility: FakeAccessibilityReader(),
                    applicationResolver: catalog,
                    clock: RecordingClock()
                ),
                observer: MentionObserverFake(),
                voice: MentionVoiceFake(),
                overlay: overlay,
                journal: ActionJournal(),
                eventBus: EventBus()
            ),
            applicationResolver: catalog
        )
        await session.start()

        let now = Date()
        let transcript = Transcript(
            id: UUID(),
            text: "abre @Ardia",
            isFinal: true,
            locale: "pt-BR",
            startedAt: now,
            updatedAt: now,
            providerID: "keyboard",
            mentionedApplications: [MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")]
        )
        await session.runTurn(transcript: transcript)
        await session.stop()

        #expect(apps.recordedOpenedApplications() == ["com.ardia.app"])
        #expect(await gateSpy.bundleIDs == ["com.ardia.app"])
        #expect(await gateSpy.namedByUser == [true])

        let actingDetails = overlay.recordedStates().filter { $0.state == .acting }.compactMap(\.detail)
        #expect(actingDetails.contains("open \"Ardia\""))
        #expect(!actingDetails.contains { $0.contains("com.ardia.app") })
    }

    /// "Abre as configurações do wi-fi": the model opens Settings, and the gate hears that the person named it.
    @Test func openingTheSettingsOfSomethingCountsAsNamedByThePerson() async throws {
        let path = #"C:\Windows\ImmersiveControlPanel\SystemSettings.exe"#
        let settings = InstalledApp(displayName: "Configurações", bundleID: path, path: path, alternateNames: ["Settings"])
        let catalog = InstalledAppsCatalog(initialApps: [settings])
        for (request, name, isNamed) in [
            ("abre as configurações do wi-fi", "Settings", true), ("open the display settings", "Settings", true), ("conecta no wi-fi", "Settings", false),
            ("abre as configurações do wi-fi", "configurações do wi-fi", true), ("conecta no wi-fi", "configurações do wi-fi", false),
        ] {
            let step = ActionStep(id: UUID(), action: .openApplication(name: name), origin: .planner)
            let gateSpy = MentionGateSpy()
            let session = SessionCoordinator(
                dependencies: .init(
                    router: MentionStepRouter(step: step),
                    gate: gateSpy,
                    executor: ActionExecutor(
                        input: FakeInputDriver(), applications: FakeApplicationController(), accessibility: FakeAccessibilityReader(),
                        applicationResolver: catalog),
                    observer: MentionObserverFake(), voice: MentionVoiceFake(), overlay: FakeOverlay(), journal: ActionJournal(),
                    eventBus: EventBus()),
                applicationResolver: catalog, system: .windows)
            await session.start()
            let now = Date()
            await session.runTurn(transcript: Transcript(
                id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"))
            await session.stop()
            #expect(await gateSpy.bundleIDs.first == path, "\(request)")
            #expect(await gateSpy.namedByUser.first == isNamed, "\(request)")
        }
    }
}

private struct MentionStepRouter: TurnRouter {
    let step: ActionStep
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute { .decision(steps: [step]) }
}

private actor MentionGateSpy: StepGate {
    private(set) var bundleIDs: [String?] = []
    private(set) var namedByUser: [Bool] = []

    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        bundleIDs.append(context.resolvedApplicationBundleID)
        namedByUser.append(context.applicationNameFromUserRequest)
        return .allow
    }
}

private struct MentionRouterAdapter: TurnRouter {
    let engine: TurnRouterEngine

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        let session = RouterSessionContext(sessionOpen: context.sessionOpen)
        switch try await engine.route(
            transcript: transcript,
            snapshot: context.snapshot,
            screenImage: context.screenImage,
            context: session,
            speculated: nil
        ) {
        case let .steps(steps, _, .local): return .local(steps: steps)
        case let .steps(steps, _, .decision): return .decision(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        default: return .ignore
        }
    }
}

private struct MentionObserverFake: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
            elements: [],
            capturedAt: Date()
        ))
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await currentObservation()
    }
}

private actor MentionVoiceFake: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}
