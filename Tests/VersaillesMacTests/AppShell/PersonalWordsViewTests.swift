import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

@Suite("Personal words view", .serialized) @MainActor
struct PersonalWordsViewTests {
    /// The section in a window that is never on the screen.
    @MainActor private final class Stage {
        let suite = "Versailles.PersonalWordsViewTests." + UUID().uuidString
        let defaults: UserDefaults
        let scene = SetupPresentation()
        let window: NSWindow
        var host: NSView { window.contentView! }
        var saved: [String] { PersonalWords.load(from: defaults).words }

        init(_ words: [String] = [], language: String = "pt-BR", dark: Bool = false, highContrast: Bool = false,
             width: CGFloat = 548, voice: SpeechEngineOption? = .parakeetLocal, prepare: (inout PersonalWordsEditor) -> Void = { _ in }) throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            PersonalWords(words).save(in: defaults)
            var editor = PersonalWordsEditor(store: defaults)
            prepare(&editor)
            let view = PersonalWordsView(editor: editor, scene: scene, voice: voice, preferredLanguages: [language])
            window = Self.window(view.frame(width: width).padding(24), dark: dark, highContrast: highContrast)
        }

        static func window(_ content: some View, dark: Bool, highContrast: Bool = false) -> NSWindow {
            let host = NSHostingView(rootView: content
                .buttonStyle(SetupButtonStyle()).toggleStyle(SetupSwitch()).textFieldStyle(SetupFieldStyle())
                .tint(Color.setupAccent)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\._colorSchemeContrast, highContrast ? .increased : .standard)
                .background(dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5)))
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: highContrast
                ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua) : (dark ? .darkAqua : .aqua))
            window.contentView = host
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            return window
        }

        func clean() {
            window.contentView = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        func settle() async {
            try? await Task.sleep(for: .milliseconds(60))
            host.layoutSubtreeIfNeeded()
        }

        func field() throws -> NSTextField {
            func find(_ view: NSView) -> NSTextField? {
                (view as? NSTextField) ?? view.subviews.lazy.compactMap(find).first
            }
            return try #require(find(host))
        }

        func write() async throws {
            _ = window.makeFirstResponder(try field())
            await settle()
        }

        func press(_ characters: String, code: UInt16, repeating: Bool = false) async throws {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code)))
            await settle()
        }

        func type(_ text: String) async throws {
            for character in text { try await press(String(character), code: 0) }
        }

        func backspace(repeating: Bool = false) async throws { try await press("\u{7F}", code: 51, repeating: repeating) }

        func paste(_ text: String) async throws {
            let board = NSPasteboard(name: .init(suite))
            defer { board.releaseGlobally() }
            board.clearContents()
            board.setString(text, forType: .string)
            let editor = try #require(try field().currentEditor() as? NSTextView)
            #expect(editor.readSelection(from: board))
            await settle()
        }

        func image() throws -> Data { try Self.image(of: host) }

        static func image(of host: NSView) throws -> Data {
            let size = host.bounds.size
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }
    }

    // MARK: Keyboard

    @Test func returnAndCommaAddAndTheFieldIsReadyForTheNext() async throws {
        let stage = try Stage()
        defer { stage.clean() }
        try await stage.write()
        try await stage.type("Zoë")
        #expect(stage.saved.isEmpty)
        try await stage.press("\r", code: 36)
        #expect(stage.saved == ["Zoë"])
        try await stage.type("Go Easy,")
        #expect(stage.saved == ["Zoë", "Go Easy"])
        try await stage.type("Slack")
        #expect(try stage.field().stringValue == "Slack")
    }

    @Test func pastingAListAddsAllOfIt() async throws {
        let stage = try Stage()
        defer { stage.clean() }
        try await stage.write()
        try await stage.paste("GitHub, Slack\nMüller\r\nZoë")
        #expect(stage.saved == ["GitHub", "Slack", "Müller", "Zoë"])
        #expect(try stage.field().stringValue.isEmpty)
    }

    @Test func holdingBackspaceErasesTheTextAndStopsAtTheList() async throws {
        let stage = try Stage(["GitHub", "Slack"])
        defer { stage.clean() }
        try await stage.write()
        try await stage.type("ab")
        try await stage.backspace()
        for _ in 0..<4 { try await stage.backspace(repeating: true) }
        #expect(try stage.field().stringValue.isEmpty)
        #expect(stage.saved == ["GitHub", "Slack"])
        try await stage.backspace()
        #expect(stage.saved == ["GitHub"])
    }

    @Test func tabReachesTheChipsAndDeleteTakesTheSelectedOne() async throws {
        let stage = try Stage(["a", "b", "c"])
        defer { stage.clean() }
        try await stage.write()
        try await stage.type("d")
        // Leaving the field keeps what was written.
        try await stage.press("\t", code: 48)
        for _ in 0..<2 where stage.window.firstResponder is NSTextView { try await stage.press("\t", code: 48) }
        #expect(stage.saved == ["a", "b", "c", "d"])
        try await stage.press("\u{F703}", code: 124)
        try await stage.backspace()
        #expect(stage.saved == ["a", "b", "d"])
        try await stage.press("\u{F728}", code: 117)
        #expect(stage.saved == ["a", "d"])
    }

    // MARK: Escape

    @Test func theWindowGivesEscapeToTheTextAndOnlyThenCloses() async throws {
        try await withModel { model, _ in
            let shell = ShellWindow(model: model, onboarding: false)
            @MainActor func escape() throws {
                shell.window.sendEvent(try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: shell.window.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
            }
            // Never shown: closing is what turns `visible` off.
            shell.scene.visible = true
            var cleared = 0
            shell.scene.clearDraft = { [scene = shell.scene] in
                cleared += 1
                scene.clearDraft = nil
            }
            try escape()
            #expect(cleared == 1 && shell.scene.visible)
            try escape()
            #expect(cleared == 1 && !shell.scene.visible)
        }
    }

    @Test func halfWrittenTextTakesEscapeBeforeTheWindow() async throws {
        let stage = try Stage(["GitHub"])
        defer { stage.clean() }
        #expect(stage.scene.clearDraft == nil)
        try await stage.write()
        try await stage.type("Sla")
        let clear = try #require(stage.scene.clearDraft)
        clear()
        await stage.settle()
        #expect(try stage.field().stringValue.isEmpty)
        #expect(stage.scene.clearDraft == nil, "the next Escape closes the window")
        #expect(stage.saved == ["GitHub"])
    }

    @Test func closingTheWindowKeepsTheWordInTheField() async throws {
        let stage = try Stage()
        defer { stage.clean() }
        try await stage.write()
        try await stage.type("Slack")
        stage.window.contentView = nil
        try await Task.sleep(for: .milliseconds(80))
        #expect(stage.saved == ["Slack"])
        #expect(stage.scene.clearDraft == nil)
    }

    private func withModel(_ body: @MainActor (ShellModel, UserDefaults) async throws -> Void) async throws {
        let suite = "Versailles.PersonalWordsShell." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shortcut = GlobalShortcut {}
        defer {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let model = ShellModel(
            permissions: FakePermissionsProvider(statuses: [:]),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: 8 << 30, hasNeuralEngine: true,
                osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0))),
            secrets: InMemorySecretStore(), transport: MockHTTPTransport(), factories: PlatformProviderFactories(),
            shortcut: shortcut, store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            progress: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json")), defaults: defaults,
            parakeetManager: ParakeetModelManager(modelDirectory: directory.appendingPathComponent("parakeet")),
            runDemo: { _ in .succeeded }, onMute: { _ in })
        try await body(model, defaults)
    }

    // MARK: Size

    @Test func theCardStaysShortWithAHundredWords() throws {
        func height(_ count: Int, all: Bool = false) throws -> CGFloat {
            // The narrowest the window goes: 800 points, less the margins.
            let stage = try Stage(Self.names(count), width: 752) { $0.showsAll = all }
            defer { stage.clean() }
            return stage.host.bounds.height
        }
        let empty = try height(0), six = try height(6), hundred = try height(100)
        #expect(empty < 190)
        #expect(six < empty + 80)
        #expect(hundred < 400, "less than the page the window shows")
        #expect(try height(100, all: true) > hundred + 200)
    }

    // MARK: Pictures

    private static let base = ["GitHub", "Kowalski", "Figma", "Go Easy", "Müller", "Nubank", "Slack", "Anneliese", "Vercel", "Itaú",
                               "Zoë", "Notion", "Guimarães", "Obsidian", "Thaís", "Linear", "São João del-Rei", "Raycast", "Xiaomi", "Beatriz Nakamura"]

    private static func names(_ count: Int) -> [String] {
        (0..<count).map { base[$0 % base.count] + ($0 < base.count ? "" : " \($0 / base.count + 1)") }
    }

    @Test func saysWhenTheChosenVoiceDoesNotReadTheList() throws {
        let copy = PersonalWordsCopy(preferredLanguages: ["pt-BR"])
        #expect(copy.notice(voice: .parakeetLocal) == nil)
        for voice in [SpeechEngineOption.appleSpeech, .cloudBYOK, nil] {
            #expect(copy.notice(voice: voice, appleVoice: true) == "Esta lista só vale com “Apple + Parakeet”.")
            #expect(copy.notice(voice: voice, appleVoice: false) == "Esta lista só vale com a voz Parakeet.")
        }
        let english = PersonalWordsCopy(preferredLanguages: ["en-US"])
        #expect(english.notice(voice: .appleSpeech, appleVoice: true) == "This list only works with “Apple + Parakeet”.")
        #expect(english.notice(voice: .cloudBYOK, appleVoice: false) == "This list only works with the Parakeet voice.")
        let parakeet = try Stage(Self.names(3)), apple = try Stage(Self.names(3), voice: .appleSpeech)
        defer { parakeet.clean(); apple.clean() }
        #expect(apple.host.fittingSize.height > parakeet.host.fittingSize.height + 10, "one more line")
    }

    /// Writes every state to `VERSAILLES_SETTINGS_SNAPSHOTS`. Off otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] != nil), arguments: ["pt-BR", "en"])
    func picturesOfTheSection(language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]))
        let longest = "Associação dos Moradores e Amigos do Jardim das Laranjeiras"
        #expect(longest.count <= PersonalWords.maximumLength && longest.count > 55)
        let states: [(String, [String], (inout PersonalWordsEditor) -> Void)] = [
            ("1-vazia", [], { _ in }),
            ("2-seis", Self.names(6), { _ in }),
            ("3-quarenta", Self.names(40), { _ in }),
            ("4-comprida", ["GitHub", longest, "Slack"], { $0.draft = longest + " e da Vila Nova"; $0.add() }),
            ("5-repetida", Self.names(6), { $0.draft = "figma"; $0.add() }),
            ("6-limite", Self.names(99), { $0.draft = "Zoraide, Slack 9, Figma 9"; $0.add() }),
            ("7-cem-abertas", Self.names(100), { $0.showsAll = true }),
        ]
        for dark in [false, true] {
            let end = "\(language.prefix(2))-\(dark ? "escuro" : "claro").png"
            for (name, words, prepare) in states {
                let stage = try Stage(words, language: language, dark: dark, prepare: prepare)
                defer { stage.clean() }
                await stage.settle()
                try stage.image().write(to: folder.appending(path: "\(name)-\(end)"))
            }
            for highContrast in [false, true] {
                let stage = try Stage(Self.names(6), language: language, dark: dark, highContrast: highContrast)
                defer { stage.clean() }
                try await stage.write()
                for _ in 0..<3 where stage.window.firstResponder is NSTextView { try await stage.press("\t", code: 48) }
                try await stage.press("\u{F703}", code: 124)
                try stage.image().write(to: folder.appending(path: "\(highContrast ? "9-contraste" : "8-selecionada")-\(end)"))
            }
        }
    }

    /// The whole tab, in the order of `ShellView` and in the language of the process.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] != nil))
    func picturesOfTheVoiceTab() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]))
        try await withModel { model, defaults in
            await model.load()
            PersonalWords(Self.names(9)).save(in: defaults)
            let language = SpokenMessages.isPortuguese() ? "pt" : "en"
            for dark in [false, true] {
                let tab = VStack(alignment: .leading, spacing: 10) {
                    VoiceChoices(model: model, active: false, onboarding: false)
                    SpeechLanguageRow(model: model)
                    PersonalWordsView(editor: PersonalWordsEditor(store: defaults)).padding(.top, 8)
                    WakeSettingsView(editor: WakeSettingsEditor(store: defaults), status: model.wake).padding(.top, 8)
                }
                let window = Stage.window(tab.frame(width: 816).padding(24), dark: dark)
                defer { window.contentView = nil }
                try await Task.sleep(for: .milliseconds(120))
                let host = try #require(window.contentView)
                try Stage.image(of: host).write(to: folder.appending(path: "10-aba-voz-\(language)-\(dark ? "escuro" : "claro").png"))
            }
        }
    }
}
