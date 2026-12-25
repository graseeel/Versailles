import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// The request that opens Calculator, with programs that do not open.
@Suite struct WindowsCalculatorTests {
    @Test func calculatorIsKnownByWhatTheSystemSaysItIs() {
        let windows = [
            #"c:\program files\windowsapps\microsoft.windowscalculator_11.2_x64__8wekyb3d8bbwe\calculatorapp.exe"#, #"C:\Windows\System32\calc.exe"#,
            #"shell:appsfolder\microsoft.windowscalculator_8wekyb3d8bbwe!app"#,
        ]
        for program in windows {
            #expect(CalculatorDemoResult.isCalculator(program, on: .windows) && !CalculatorDemoResult.isCalculator(program, on: .mac), "\(program)")
        }
        #expect(CalculatorDemoResult.isCalculator("com.apple.calculator", on: .mac) && !CalculatorDemoResult.isCalculator("com.apple.calculator", on: .windows))
        // A folder with its name, and a package of somebody else.
        for other in [nil, "", "Calculator", #"d:\calc.exe\outro.exe"#, #"shell:appsfolder\exemplo.windowscalculator_abc!app"#] {
            #expect(!CalculatorDemoResult.isCalculator(other, on: .windows), "\(other ?? "nil")")
        }
    }

    /// The whole way of a request, as in the app: the phrase, the route, the gate and what opened.
    @Test(arguments: OnboardingLocale.allCases, [#"c:\windows\system32\calc.exe"#, #"d:\programas\outra.exe"#])
    func theRequestSaysWhatOpened(_ locale: OnboardingLocale, _ program: String) async throws {
        let applications = FakeApplicationController(), journal = ActionJournal(), events = EventBus()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: program, path: program, alternateNames: ["Calculadora", "calc.exe"]),
        ], aliases: WindowsApplicationController.aliases)
        let desktop = AccessibilitySnapshot(app: AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "Explorer", pid: 10), elements: [], capturedAt: Date())
        let accessibility = FakeAccessibilityReader(snapshots: [desktop])
        let session = SessionCoordinator(dependencies: .init(
            router: WindowsInvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog)), agent: AgentProcessIdentity()),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
            executor: ActionExecutor(input: FakeInputDriver(), applications: applications, accessibility: accessibility, eventBus: events, applicationResolver: catalog),
            observer: ScreenObserver(accessibilityReader: accessibility, screenSource: FakeScreenSource()),
            voice: VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText(), textToSpeech: FakeTextToSpeech(), audioOutput: FakeAudioOutput())),
            overlay: FakeOverlay(), journal: journal, eventBus: events), configuration: .init(silentMode: true), applicationResolver: catalog)
        await session.start()
        let result = await CalculatorDemoResult.running(OnboardingStrings.demoCommand(locale: locale), using: session, journal: journal, on: .windows)
        let ended = "\(await session.state), \(await journal.entries().map(\.redactedLine))"
        #expect(result == (program.hasSuffix("calc.exe") ? .succeeded : .actionFailed), "\(ended)")
        #expect(applications.recordedOpenedApplications() == [program])
        #expect(await CalculatorDemoResult.running("apaga tudo", using: session, journal: journal, on: .windows) == .actionDidNotRun, "no other request goes this way")
        await session.stop()
    }

    @Test(arguments: [CalculatorDemoResult.actionDidNotRun, .actionFailed], ["pt-BR", "en-US"])
    func whatWentWrongSpeaksOfWhatIsOnThePage(_ result: CalculatorDemoResult, _ language: String) throws {
        let said = try #require(DemoFailurePresentation.message(for: result, inSetup: false, preferredLanguages: [language]))
        #expect(MacWords.found(in: said).isEmpty && !said.contains("Pular") && !said.contains("Skip"), "\(said)")
    }
}
