import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The last step of the setup, said with the shortcut held.
@Suite("Spoken test", .serialized, .timeLimit(.minutes(5))) @MainActor
struct SpokenTestTests {
    private let catalog = InstalledAppsCatalog(initialApps: [
        InstalledApp(displayName: "Calculator", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app"),
        InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        InstalledApp(displayName: "Notes", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
    ])
    private var fastPath: FastPathEngine { RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath }

    // MARK: Only Calculator

    @Test(arguments: ["Abre a Calculadora", "abre a calculadora.", "Abra a calculadora", "Versailles, abre a calculadora",
                      "Open Calculator", "open the calculator."])
    func theRequestOfThePageIsUnderstood(said: String) {
        #expect(SpokenTestRequest.opensCalculator(transcript(said), fastPath: fastPath, applications: catalog))
    }

    @Test(arguments: ["Abre o Safari", "open Notes", "abre a calculadora e o Safari", "abre a calculadora e apaga tudo",
                      "fecha a calculadora", "não abre a calculadora", "manda um e-mail para a Ana", "aumenta o volume",
                      "abre o site da calculadora", "para", "calculadora", "oi, tudo bem?", ""])
    func nothingElseIs(said: String) {
        #expect(!SpokenTestRequest.opensCalculator(transcript(said), fastPath: fastPath, applications: catalog))
    }

    @Test(arguments: ["Abre o Safari", "abre a calculadora e apaga tudo", "manda um e-mail para a Ana"])
    func anythingElseOpensNothingAndIsShown(said: String) async {
        let pill = await Pill(self, says: said)
        await pill.holdAndRelease()
        #expect(pill.test.phase == .heardOther(said))
        #expect(pill.opened.value == 0)
    }

    // MARK: How each try ends

    @Test func theRequestOpensCalculatorOnlyAfterTheRelease() async {
        let pill = await Pill(self, says: "Abre a Calculadora")
        pill.hold()
        await pill.voice.say("Abre a Calculadora")
        await waitWhile(every: .milliseconds(2)) { pill.test.words.isEmpty }
        #expect(pill.test.phase == .listening)
        #expect(pill.opened.value == 0)
        await pill.release()
        #expect(pill.test.phase == .opened)
        #expect(pill.opened.value == 1)
        #expect(pill.confirmed.value == 1)
    }

    @Test func nothingHeardNamesTheMicrophone() async {
        let pill = await Pill(self, says: "")
        await pill.holdAndRelease()
        #expect(pill.test.phase == .heardNothing(microphone: "Studio Mic"))
        #expect(pill.opened.value == 0)
    }

    @Test func aTapSaysToHoldAndOpensNoField() async {
        let pill = await Pill(self, says: "")
        pill.hold()
        pill.test.released(after: ShortcutHold.tapLimit)
        pill.controller.cancel()
        #expect(pill.test.phase == .tapped)
        #expect(!pill.controller.isActive)
    }

    @Test func escapeWaitsAgain() async {
        let pill = await Pill(self, says: "")
        pill.hold()
        pill.controller.cancel()
        #expect(pill.test.phase == .waiting)
    }

    @Test(arguments: [CalculatorDemoResult.actionDidNotRun, .actionFailed])
    func calculatorThatDidNotOpenIsNotASuccess(result: CalculatorDemoResult) async throws {
        let pill = await Pill(self, says: "Abre a Calculadora", result: result)
        await pill.holdAndRelease()
        #expect(pill.test.phase == .problem(try #require(DemoFailurePresentation.message(for: result))))
        #expect(pill.confirmed.value == 0)
    }

    @Test func whatWasHeardIsForgottenWithThePageAndNeverWritten() async {
        let pill = await Pill(self, says: "o segredo da Ana")
        pill.controller.transcripts = TranscriptDebugLog(isEnabled: { true }, write: { Issue.record("wrote \($0)") })
        pill.controller.configureListeningOnly(fastPath: fastPath)
        await pill.holdAndRelease()
        #expect(pill.test.phase == .heardOther("o segredo da Ana"))
        pill.test.end()
        #expect(pill.test.words.isEmpty)
        #expect(pill.test.phase == .waiting)
        pill.test.pressed()
        pill.test.failed()
        #expect(pill.test.phase == .waiting, "a pill that ends late changes nothing")
    }

    // MARK: The voice still loading

    @Test func theShortcutWaitsForTheVoice() async {
        let test = SpokenTest()
        let (loaded, load) = AsyncStream<Void>.makeStream()
        test.begin { for await _ in loaded { break }; return nil }
        #expect(test.phase == .preparing)
        #expect(!test.takesTheShortcut)
        load.yield()
        await waitWhile(every: .milliseconds(2)) { test.phase == .preparing }
        #expect(test.phase == .waiting)
        #expect(test.takesTheShortcut)
    }

    @Test func aVoiceThatCannotLoadSaysWhy() async {
        let test = SpokenTest()
        test.begin { "no voice" }
        await waitWhile(every: .milliseconds(2)) { test.phase == .preparing }
        #expect(test.phase == .problem("no voice"))
    }

    // MARK: The shortcut goes back to normal

    enum WayOut: CaseIterable { case back, skip, close, microphoneOff }

    @Test(arguments: WayOut.allCases)
    func leavingThePageGivesTheShortcutBack(way: WayOut) async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.reachTest()
        let model = setup.model, shell = ShellWindow(model: model, onboarding: true)
        #expect(!model.spokenTest.isOn, "the page of the shortcut is not the test")
        shell.scene.showingDemo = true
        await waitWhile(every: .milliseconds(2)) { !model.spokenTest.takesTheShortcut }
        var closed = 0
        model.spokenTest.closePill = { closed += 1 }
        switch way {
        case .back: shell.scene.showingDemo = false
        case .skip: try await model.skipDemo()
        case .close: shell.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        case .microphoneOff:
            setup.permissions.set(.denied, for: .microphone)
            await model.refreshPermissions()
        }
        #expect(!model.spokenTest.isOn)
        #expect(!model.spokenTest.takesTheShortcut)
        #expect(closed == 1)
        await model.refreshPermissions()
        #expect(!model.spokenTest.isOn)
    }

    @Test func speakingCompletesTheTest() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.reachTest()
        setup.model.demoPageChanged(shown: true)
        #expect(!setup.model.canContinue)
        await setup.model.spokenTest.judge(transcript("Abre a Calculadora"), isTheRequest: true) { .succeeded }
        #expect(setup.model.state.demoCompleted)
        #expect(setup.model.canContinue)
        #expect(setup.model.notice == nil, "the page says it; the footer would say it twice")
    }

    @Test(arguments: [true, false])
    func withoutAVoiceOrAMicrophoneTheOldTestStays(skippedVoice: Bool) async throws {
        let setup = try Setup(microphone: skippedVoice)
        defer { setup.clean() }
        try await setup.reachTest(voice: !skippedVoice)
        setup.model.demoPageChanged(shown: true)
        #expect(!setup.model.canTestBySpeaking)
        #expect(!setup.model.spokenTest.isOn)
        try await setup.model.testDemo()
        #expect(setup.model.state.demoCompleted)
    }

    @Test func aFinishedSetupHasNoSpokenTest() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.reachTest()
        try await setup.model.skipDemo()
        setup.model.demoPageChanged(shown: true)
        #expect(!setup.model.spokenTest.isOn)
    }

    // MARK: Words

    @Test func thePageUsesThePersonsShortcutInBothLanguages() {
        let portuguese = SpokenTestText(shortcut: "Option+V", preferredLanguages: ["pt-BR"])
        #expect(portuguese.hold == "Segure ⌥ V e diga:")
        #expect(portuguese.spokenPrompt == "Segure Option V e diga: Abre a Calculadora")
        #expect(portuguese.line(.tapped, words: "").0 == "Você tocou e soltou. Segure enquanto fala.")
        // Before the press, nothing invites the person to speak.
        #expect(portuguese.line(.waiting, words: "") == ("Segure o atalho para começar.", "Solte quando terminar de falar."))
        let english = SpokenTestText(shortcut: "Fn+Control", preferredLanguages: ["en-US"])
        #expect(english.hold == "Hold Fn ⌃ and say:")
        #expect(english.line(.waiting, words: "") == ("Hold the shortcut to start.", "Release it when you finish speaking."))
        #expect(english.line(.heardNothing(microphone: "Studio Mic"), words: "").1 == "Microphone in use: Studio Mic")
    }

    /// "Start or stop listening" made people tap, and a tap only opens the field.
    @Test func theShortcutIsDescribedAsItWorks() {
        #expect(ShortcutStrings.howToUse == appText("Segure para falar, toque para digitar", "Hold to talk, tap to type"))
    }

    @Test func nothingIsAnnouncedWhileTheMicrophoneIsOpen() {
        let text = SpokenTestText(shortcut: "Option+V")
        #expect(text.announcement(.listening) == nil)
        #expect(text.announcement(.understanding) == nil)
        for phase in [SpokenTest.Phase.preparing, .waiting, .tapped, .heardNothing(microphone: nil), .heardOther("x"), .opened] {
            #expect(text.announcement(phase)?.isEmpty == false)
        }
    }

    private func transcript(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "fake", origin: .shortcut)
    }

    /// The pill as the app builds it for the test, with a voice that says one thing.
    @MainActor private final class Pill {
        let test = SpokenTest()
        let voice: TestVoice
        let controller: InvocationPanelController
        let opened = Count(), confirmed = Count()

        init(_ suite: SpokenTestTests, says words: String, result: CalculatorDemoResult = .succeeded) async {
            voice = TestVoice(final: words)
            let test = test, opened = opened, confirmed = confirmed
            controller = InvocationPanelController(
                model: InvocationPanelModel(), voice: test.following(CalledVoice(voice, origin: .shortcut)),
                coordinator: test.coordinator(fastPath: suite.fastPath, applications: suite.catalog,
                                              open: { opened.add(); return result }, interrupt: { _ in }),
                idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .zero, watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: { test.closed() }, announce: { _ in }, onFailure: { _ in test.failed() })
            controller.configureListeningOnly(fastPath: suite.fastPath)
            test.microphoneName = { "Studio Mic" }
            test.succeeded = { confirmed.add() }
            test.begin { nil }
            await waitWhile(every: .milliseconds(2)) { test.phase == .preparing }
        }

        func hold() {
            test.pressed()
            controller.open(hold: true)
        }

        func release() async {
            test.released(after: .seconds(2))
            controller.endHold(.talk)
            await waitWhile(every: .milliseconds(2)) { [controller] in controller.isActive }
        }

        func holdAndRelease() async {
            hold()
            await release()
        }
    }

    @MainActor final class Setup {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("spoken-test-\(UUID().uuidString)")
        let suite = "Versailles.SpokenTestTests." + UUID().uuidString
        let shortcut = GlobalShortcut {}
        let permissions: FakePermissionsProvider
        let model: ShellModel

        init(microphone: Bool = true) throws {
            var statuses = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, PermissionStatus.granted) })
            if !microphone { statuses[.microphone] = .denied }
            permissions = FakePermissionsProvider(statuses: statuses)
            model = ShellModel(
                permissions: permissions,
                hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                    chip: "Test", architecture: "arm64", physicalMemoryBytes: 8 << 30, hasNeuralEngine: true,
                    osName: "macOS", osVersion: OSVersion(major: 27, minor: 0, patch: 0))),
                secrets: InMemorySecretStore(), transport: MockHTTPTransport(),
                factories: PlatformProviderFactories(
                    makeJev: { entry, _, _ in FakeDecisionProvider(id: entry.id) },
                    makeAppleSpeech: { entry in FakeSpeechToText(id: entry.id) }),
                shortcut: shortcut,
                store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
                progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")),
                defaults: try #require(UserDefaults(suiteName: suite)),
                appleSpeechAssets: AppleSpeechAssets(readiness: { _ in .ready }, install: { _ in .ready }),
                runDemo: { _ in .succeeded }, onMute: { _ in })
        }

        func reachTest(voice: Bool = true, shortcut wanted: String? = nil) async throws {
            await model.load()
            try await model.next()
            try await model.next(skip: !model.canContinue)
            if voice { try await model.choose(.appleSpeech) }
            try await model.next(skip: !voice)
            try await model.next(skip: true)
            try #require(model.state.currentStep == .shortcutAndDemo)
            // Another run of these tests on the same Mac holds a key of its own.
            let keys = wanted.map { [$0] } ?? (13...20).shuffled().map { "Ctrl+Opt+F\($0)" }
            for key in keys where !model.shortcutRegistered || model.state.globalShortcut == "Option+Space" {
                model.shortcutDraft = key
                try? await model.applyShortcut()
            }
            model.shortcutDraft = model.state.globalShortcut
            model.notice = nil
            try #require(model.shortcutRegistered)
        }

        func clean() {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private actor TestVoice: InvocationVoiceControlling {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let heard: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level: AsyncStream<Float>
    private let levels: AsyncStream<Float>.Continuation
    private let final: String

    init(final: String) {
        self.final = final
        (events, heard) = AsyncStream.makeStream(of: VoiceEvent.self)
        (level, levels) = AsyncStream.makeStream(of: Float.self)
    }

    func startListening(locale: String, format: AudioFormat) async throws { levels.yield(0.2) }
    func stopListening() async {}
    func say(_ text: String) { heard.yield(.transcript(words(text, isFinal: false))) }
    func finishUtterance() async {
        heard.yield(.transcript(words(final, isFinal: true)))
        heard.yield(.endpointReached)
    }

    private func words(_ text: String, isFinal: Bool) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "fake")
    }
}

/// Every state of the page, in the window's two layouts, light and dark, in the language of the process. Only when
/// images are asked for.
@Suite("Spoken test: images", .serialized, .timeLimit(.minutes(4)),
       .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] != nil))
@MainActor
struct SpokenTestGalleryTests {
    @Test func everyState() async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] ?? "/")
        let language = appText("pt", "en")
        let request = appText("Abre a Calculadora", "Open Calculator")
        let other = appText("Abre a cal", "Open Cal")
        let states: [(String, Bool, (SpokenTest) async -> Void)] = [
            ("1-esperando", false, { _ in }),
            ("2-segurando", true, { $0.pressed() }),
            ("3-ouvindo", true, { $0.pressed(); $0.heard(other) }),
            ("4-entendendo", false, { $0.pressed(); $0.heard(request); $0.released(after: .seconds(2)) }),
            ("5-tocou-e-soltou", false, { $0.pressed(); $0.released(after: .milliseconds(90)) }),
            ("6-nada-ouvido", false, { $0.pressed(); $0.failed() }),
            ("7-ouviu-outra-coisa", false, {
                $0.pressed()
                $0.heard(appText("Abre a cortina da sala e liga para a minha mãe depois do almoço",
                                 "Open the living room curtain and call my mother after lunch"))
                $0.failed()
            }),
            ("8-problema", false, { $0.couldNotListen(DemoFailurePresentation.message(for: .actionFailed) ?? "") }),
        ]
        for (name, page) in [("11-atalho", Page.shortcut), ("12-ajustes-atalho", .settings)] {
            try await draw(name, wide: true, language: language, folder: folder, page: page) { _ in }
        }
        try await draw("11-atalho", wide: false, language: language, folder: folder, page: .shortcut) { _ in }
        for wide in [true, false] {
            for (name, down, act) in states {
                try await draw(name, wide: wide, language: language, folder: folder, pressed: down) { await act($0.spokenTest) }
            }
            try await draw("0-preparando", wide: wide, language: language, folder: folder) {
                $0.spokenTest.end()
                $0.spokenTest.begin { try? await Task.sleep(for: .seconds(60)); return nil }
            }
            try await draw("9-pronto", wide: wide, language: language, folder: folder, after: .milliseconds(3_600)) {
                await $0.spokenTest.judge(Transcript(id: UUID(), text: request, isFinal: true, locale: "", startedAt: .now,
                                                     updatedAt: .now, providerID: ""), isTheRequest: true) { .succeeded }
            }
            try await draw("10-sem-voz", wide: wide, language: language, folder: folder, voice: false) { _ in }
        }
    }

    private enum Page { case test, shortcut, settings }

    private func draw(_ name: String, wide: Bool, language: String, folder: URL, pressed: Bool = false, voice: Bool = true, page: Page = .test,
                      after: Duration = .milliseconds(500), act: (ShellModel) async -> Void) async throws {
        _ = NSApplication.shared
        let setup = try SpokenTestTests.Setup()
        defer { setup.clean() }
        // One short and one long, and never the same key in the two languages drawn at once.
        try await setup.reachTest(voice: voice, shortcut: appText("Option+V", "Ctrl+Opt+Space"))
        let model = setup.model, size = CGSize(width: wide ? 864 : 720, height: 554)
        model.spokenTest.microphoneName = { appText("Microfone (MacBook Air)", "MacBook Air Microphone") }
        let scene = SetupPresentation()
        scene.demoShown = { model.demoPageChanged(shown: $0) }
        scene.visible = true
        scene.tab = .shortcut
        scene.showingDemo = page == .test
        await waitWhile(every: .milliseconds(2)) { model.spokenTest.phase == .preparing }
        await act(model)
        setup.shortcut.feedback.update(pressed, lifetime: .seconds(60))
        let windows = [ColorScheme.light, .dark].map { scheme in
            let host = NSHostingView(rootView: ShellView(model: model, onboarding: page != .settings, scene: scene, close: {})
                .environment(\.colorScheme, scheme).frame(width: size.width, height: size.height)
                .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xe9edf4)))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                                  defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
            window.orderFrontRegardless()
            return (scheme, host, window)
        }
        try await Task.sleep(for: after)
        for (scheme, host, window) in windows {
            host.layoutSubtreeIfNeeded()
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            image.size = size
            host.cacheDisplay(in: host.bounds, to: image)
            let file = "\(name)-\(language)-\(scheme == .dark ? "escuro" : "claro")\(wide ? "" : "-estreita").png"
            try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(file))
            window.orderOut(nil)
            window.contentView = nil
        }
    }
}
