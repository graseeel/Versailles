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
            // Where Windows has no Store, the Start menu opens this one.
            #"{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\win32calc.exe"#,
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
            router: InvokedRouter(engine: TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog)), agent: AgentProcessIdentity(), isOfOnePress: false, log: { _ in }),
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

/// The button of the Shortcut page.
@Suite struct WindowsShortcutTestButtonTests {
    private static func page(_ bench: Bench) async -> [SettingsLine] {
        let page = await bench.settings.shortcutPage
        return Array(page[page.firstIndex { $0.id == "shortcut.test" }!...])
    }
    private static let button = SettingsLine.button("shortcut.test", "Testar abertura da Calculadora")

    @Test func thereHasToBeAShortcutInForce() async throws {
        let bench = try Bench { [asked = Asked()] in
            $0.setShortcut = { _, _ in false }
            $0.openCalculator = { asked.note("opened"); return .succeeded }
        }
        defer { bench.end() }
        await bench.settings.start()
        #expect(await Self.page(bench) == [.button("shortcut.test", "Testar abertura da Calculadora", enabled: false)])
        await bench.take("shortcut.test")
        #expect(await bench.settings.shortcut.test == nil)
    }

    @Test(arguments: [
        (CalculatorDemoResult.succeeded, SettingsLine.status(.ok, "A Calculadora foi aberta pelo Versailles.")),
        (.actionFailed, .status(.bad, "A ação rodou, mas a Calculadora não abriu. Confira se ela está instalada e tente de novo.")),
        (.actionDidNotRun, .status(.bad, "A ação não rodou. Tente de novo.")),
    ] as [(CalculatorDemoResult, SettingsLine)])
    func itSaysThatItIsOpeningAndThenHowItEnded(_ result: CalculatorDemoResult, _ says: SettingsLine) async throws {
        let (answers, answer) = AsyncStream<CalculatorDemoResult>.makeStream(), opened = Asked()
        let bench = try Bench { $0.openCalculator = { opened.note("opened"); return await answers.first { _ in true } ?? .actionDidNotRun } }
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.test", "shortcut.test")
        #expect(await Self.page(bench) == [Self.button, .row(""), .status(.plain, "Abrindo a Calculadora…")])
        let test = await bench.settings.shortcut.test
        answer.yield(result)
        await test?.value
        #expect(await Self.page(bench) == [Self.button, .row(""), says])
        #expect(opened.take() == ["opened"], "one at a time")
        await bench.take("shortcut.record\t6,120")
        #expect(await Self.page(bench) == [Self.button], "of the shortcut before")
    }

    @Test func closingTheWindowForgetsIt() async throws {
        let (answers, answer) = AsyncStream<CalculatorDemoResult>.makeStream()
        let bench = try Bench { $0.openCalculator = { await answers.first { _ in true } ?? .actionDidNotRun } }
        defer { bench.end() }
        await bench.settings.start()
        await bench.take("shortcut.test")
        let test = await bench.settings.shortcut.test
        await bench.take("window.closed")
        answer.yield(.succeeded)
        await test?.value
        #expect(await Self.page(bench) == [Self.button])
    }
}
