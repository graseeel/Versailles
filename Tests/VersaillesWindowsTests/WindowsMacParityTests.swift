import CWinNative
import CWinUIA
import Foundation
import Testing
import WinSDK
@testable import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesWindows

@Suite struct WindowsMacParityTests {
    // MARK: identity

    @Test func identityHidesThePersonsFolderAndComesBack() throws {
        let profile = try #require(ProcessInfo.processInfo.environment["USERPROFILE"])
        let path = profile + "\\AppData\\Local\\Vendor\\App.exe"
        let identity = applicationIdentity(ofPath: path)
        #expect(identity == "%userprofile%\\appdata\\local\\vendor\\app.exe")
        #expect(applicationPath(ofIdentity: identity).lowercased() == path.lowercased())
        #expect(applicationIdentity(ofPath: "C:\\Windows\\Notepad.exe") == "c:\\windows\\notepad.exe")
    }

    @Test func browsersAndTheFileManagerAreKnownByTheirExecutable() {
        #expect(KnownApplications.isBrowser("c:\\program files\\google\\chrome\\application\\chrome.exe"))
        #expect(KnownApplications.isBrowser("%userprofile%\\appdata\\local\\vivaldi\\vivaldi.exe"))
        #expect(!KnownApplications.isBrowser("c:\\chrome\\notepad.exe"))
        #expect(KnownApplications.isFileManager("c:\\windows\\explorer.exe"))
        #expect(!KnownApplications.isFileManager("explorer"))
    }

    // MARK: keys

    @Test(arguments: [
        ("f", [Modifier.command, .control], "f11", []), ("q", [.command], "f4", [Modifier.option]),
        ("up", [.command], "home", [.control]), ("left-bracket", [.command], "left", [.option]),
        ("w", [.command], "w", [.command]), ("q", [.control], "q", [.control]),
    ] as [(String, [Modifier], String, [Modifier])])
    func macCommandsBecomeTheirWindowsChord(key: String, modifiers: [Modifier], to: String, with: [Modifier]) throws {
        let chord = WindowsInputDriver.windowsChord(for: try KeyCombo(key: key, modifiers: Set(modifiers)))
        #expect(chord.key == to)
        #expect(chord.modifiers == Set(with))
    }

    /// What the model writes in Windows' own words is typed as written, though the safety gate reads the Mac's name for it.
    @Test func aWindowsShortcutIsTypedAsTheModelWroteIt() throws {
        func typed(_ key: String, _ modifiers: Set<Modifier>) -> String {
            "\(key) \(Set(modifiers.map { $0 == .command ? Modifier.control : $0 }).map(\.rawValue).sorted())"
        }
        for key in KeyName.allCases where !(try KeyCombo(key: key.rawValue).isSystemKey) {
            for modifiers in [[], [.control], [.control, .shift], [.shift], [.option], [.control, .option]] as [Set<Modifier>] {
                if modifiers == [.control], ["q", "f4"].contains(key.rawValue) { continue }
                let chord = WindowsInputDriver.windowsChord(for: try KeyCombo(key: key.rawValue, modifiers: modifiers).fromWindows)
                #expect(typed(chord.key, chord.modifiers) == typed(key.rawValue, modifiers))
            }
        }
    }

    @Test func everyCanonicalKeyHasAVirtualKey() {
        for key in KeyName.allCases.map(\.rawValue) + WindowsCommand.allCases.compactMap(\.pressedWithTheWindowsKey?.key) {
            #expect(throws: Never.self) { try WindowsInputDriver.virtualKey(for: key) }
        }
    }

    /// They are done to the window: nothing may go to the keyboard by mistake.
    @Test func whatHasNoKeyIsNeverTyped() {
        for command in WindowsCommand.allCases where command.isDoneWithoutKeys {
            #expect(throws: VersaillesError.self) { try WindowsInputDriver.pressInputs(KeyCombo(command), agentTag: 0) }
        }
    }

    /// The history of a browser, Replace in an editor: whoever asks for the key gets the key, and only "hide" hides.
    @Test(arguments: [("ctrl+h", 0x48), ("ctrl+m", 0x4D), ("ctrl+left", 0x25)] as [(String, WORD)])
    func aKeyThatIsAskedForStaysThatKey(_ line: String, _ key: WORD) throws {
        guard case let .press(combo)? = Action(line: "press \(line)", on: .windows) else { throw VersaillesError.invalidInput(line) }
        #expect(combo.windowsCommand == nil)
        #expect(try WindowsInputDriver.pressInputs(combo, agentTag: 0).map(\.ki.wVk) == [0x11, key, key, 0x11])
    }

    /// Windows, D: down in that order and up in the other, so that the Start menu does not open.
    @Test(arguments: [
        (.showDesktop, [0x5B, 0x44, 0x44, 0x5B]), (.printScreen, [0x5B, 0x2C, 0x2C, 0x5B]), (.startMenu, [0x5B, 0x5B]),
        (.allWindows, [0x5B, 0x09, 0x09, 0x5B]), (.searchWindows, [0x5B, 0x53, 0x53, 0x5B]), (.emojiPanel, [0x5B, 0xBE, 0xBE, 0x5B]),
        (.captureArea, [0x5B, 0x10, 0x53, 0x53, 0x10, 0x5B]), (.desktopLeft, [0x5B, 0x11, 0x25, 0x25, 0x11, 0x5B]),
        (.desktopRight, [0x5B, 0x11, 0x27, 0x27, 0x11, 0x5B]),
    ] as [(WindowsCommand, [WORD])])
    func theWindowsKeyIsHeldAndLetGo(_ command: WindowsCommand, _ expected: [WORD]) throws {
        let inputs = try WindowsInputDriver.pressInputs(KeyCombo(command), agentTag: 0)
        #expect(inputs.map(\.ki.wVk) == expected)
        #expect(inputs.map { $0.ki.dwFlags & DWORD(KEYEVENTF_KEYUP) == 0 } == expected.indices.map { $0 < expected.count / 2 })
    }

    @Test func settingsIsAnAppThatAsksFirst() throws {
        let catalog = InstalledAppsCatalog(initialApps: WindowsApplicationController().installedApplications())
        for name in ["Settings", "Definições", "configurações"] {
            let app = try #require(catalog.resolveExact(name: name))
            #expect(app.bundleID.hasSuffix("systemsettings.exe"))
            let step = ActionStep(id: UUID(), action: .openApplication(name: name), origin: .planner)
            #expect(RiskClassifier.openApplicationNeedsConfirmation(
                step: step, bundleIdentifier: app.bundleID, applicationNameFromUserRequest: true))
        }
    }

    /// What is typed in the Start menu runs, as in a terminal.
    @Test(arguments: ["SearchHost", "StartMenuExperienceHost"]) func theStartMenuIsATerminal(_ name: String) {
        #expect(SurfaceClassifier.isShellSurface(app: AppRef(bundleID: nil, name: name, pid: 1)))
    }

    @Test func foldersOpenByTheShellsOwnNames() {
        var config = FastPathConfig.default
        config.systemFolders = WindowsApplicationController.systemFolders
        let engine = FastPathEngine(config: config)
        let said = Transcript(id: UUID(), text: "abre a pasta downloads", isFinal: true, locale: "pt-BR", startedAt: .now,
                              updatedAt: .now, providerID: FastPathEngine.typedProviderID)
        let decision = engine.evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect("\(decision)".contains("shell:Downloads"))
    }

    /// The rest of table F3, by their own names and with "pasta", through the controller's folder table.
    @Test(arguments: [
        ("abre a lixeira", "shell:RecycleBinFolder"), ("open the recycle bin", "shell:RecycleBinFolder"),
        ("abre meus vídeos", "shell:My Video"), ("abre a pasta Música", "shell:My Music"),
        ("abre este computador", "shell:MyComputerFolder"), ("abre o onedrive", "shell:OneDrive"),
        ("abre a rede", "shell:NetworkPlacesFolder"), ("abre os recentes", "shell:Recent"),
        ("abre as capturas de tela", "shell:Screenshots"), ("abre meu perfil", "shell:Profile"),
    ])
    func windowsFoldersByName(text: String, shell: String) {
        var config = FastPathConfig.default
        config.systemFolders = WindowsApplicationController.systemFolders
        let engine = FastPathEngine(config: config)
        let said = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: .now,
                              updatedAt: .now, providerID: FastPathEngine.typedProviderID)
        let decision = engine.evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.actions == [.openApplication(name: shell)], "\(text): \(decision.actions)")
    }

    /// The customary names answer to the known applications of Windows, as the catalog reads them.
    @Test func knownApplicationsAnswerToCustomaryNames() {
        typealias Resolved = WindowsApplicationController.ResolvedApplication
        let catalog: [String: Resolved] = [
            "explorer.exe": Resolved(path: #"C:\Windows\explorer.exe"#, displayName: "explorer", isShortcut: false),
            "todo.exe": Resolved(path: #"C:\Program Files\WindowsApps\Microsoft.Todo_1.0\Todo.exe"#, displayName: "todo", isShortcut: false),
            "olk.exe": Resolved(path: #"C:\Program Files\WindowsApps\Microsoft.OutlookForWindows_1.0\olk.exe"#, displayName: "olk", isShortcut: false),
            "microsoft.notes.exe": Resolved(path: #"C:\Program Files\WindowsApps\Microsoft.MicrosoftStickyNotes_1.0\Microsoft.Notes.exe"#,
                                             displayName: "microsoft.notes", isShortcut: false),
            "soundrecorder.exe": Resolved(path: #"C:\Program Files\WindowsApps\Microsoft.WindowsSoundRecorder_1.0\SoundRecorder.exe"#,
                                           displayName: "soundrecorder", isShortcut: false),
            "taskmgr.exe": Resolved(path: #"C:\Windows\System32\taskmgr.exe"#, displayName: "taskmgr", isShortcut: false),
        ]
        let resolver = InstalledAppResolver(apps: WindowsApplicationController.installedApplications(in: catalog),
                                            aliases: WindowsApplicationController.aliases)
        #expect(resolver.resolve(name: "finder")?.displayName == "File Explorer")
        #expect(resolver.resolve(name: "lembretes")?.displayName == "Microsoft To Do")
        #expect(resolver.resolve(name: "calendário")?.displayName == "Outlook")
        #expect(resolver.resolve(name: "notas autoadesivas")?.displayName == "Sticky Notes")
        #expect(resolver.resolve(name: "gravador de som")?.displayName == "Sound Recorder")
        #expect(resolver.resolve(name: "gerenciador de tarefas")?.displayName == "Task Manager")
        #expect(resolver.resolve(name: "lembrete de pagar o aluguel") == nil)
    }

    // MARK: screen

    /// A button of the taskbar reads as a Dock item, so pressing it waits for the application it opens.
    @Test func aTaskbarButtonReadsAsADockItem() async throws {
        let tray = try #require(FindWindowW(wideString("Shell_TrayWnd"), nil), "no taskbar on this machine")
        var rect = RECT()
        #expect(GetWindowRect(tray, &rect))
        let reader = WindowsAccessibilityReader()
        let midY = Double(rect.top + rect.bottom) / 2
        var button: ScreenElement?
        var x = Double(rect.left) + 4
        while x < Double(rect.right) - 4, button == nil {
            let hit = try await reader.element(at: Point(x: x, y: midY))
            if hit?.role == .button { button = hit }
            x += 10
        }
        let found = try #require(button, "no taskbar button along the tray")
        let json = nativeString(versailles_uia_element_from_point(Int32(found.frame?.center.x ?? x), Int32(midY))) ?? "-"
        #expect(found.rawRole == "AXDockItem", "\(found.rawRole) \(String(json.prefix(300)))")
    }

    @Test func rolesHaveTheNamesThePortableCodeReads() {
        #expect(WindowsAccessibilityReader.rawRole(controlType: "Document", isPage: true) == "AXWebArea")
        #expect(WindowsAccessibilityReader.rawRole(controlType: "Document") == "AXTextArea")
        #expect(WindowsAccessibilityReader.rawRole(controlType: "Tab") == "AXTabGroup")
        #expect(WindowsAccessibilityReader.rawRole(controlType: "Pane", scrolls: true) == "AXScrollArea")
        // The strip is not one of its tabs, or "the first tab" would be the strip.
        #expect(WindowsAccessibilityReader.role(forControlTypeName: "Tab") == .group)
        #expect(WindowsAccessibilityReader.role(forControlTypeName: "TabItem") == .tab)
    }

    /// Buttons on the XAML taskbar have generic class names like ToggleButton, so the taskbar window identifies them.
    @Test func xamlTaskbarButtonsReadAsDockItems() {
        let app = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "Explorer", pid: 1)
        let reading = """
        {"truncated":false,"offscreen_left_out":false,"focused_id":null,"elements":[
          {"id":"tray","name":"Taskbar","role":"Pane","rect":[0,752,1280,48],"enabled":true,"focusable":false,"focused":false,"offscreen":false,"password":false,"value":null,"depth":0,"parent":null,"pid":1,"class_name":"Shell_TrayWnd","help":"","selected":false,"framework":"Win32","automation_id":"","web":false,"dialog":false,"scrolls":false,"multiline":false,"actions":[]},
          {"id":"start","name":"Start","role":"Button","rect":[396,752,45,48],"enabled":true,"focusable":true,"focused":false,"offscreen":false,"password":false,"value":null,"depth":1,"parent":0,"pid":1,"class_name":"ToggleButton","help":"","selected":false,"framework":"XAML","automation_id":"StartButton","web":false,"dialog":false,"scrolls":false,"multiline":false,"actions":["AXPress"]},
          {"id":"plain","name":"Other","role":"Button","rect":[10,10,45,30],"enabled":true,"focusable":true,"focused":false,"offscreen":false,"password":false,"value":null,"depth":0,"parent":null,"pid":1,"class_name":"ToggleButton","help":"","selected":false,"framework":"XAML","automation_id":"Other","web":false,"dialog":false,"scrolls":false,"multiline":false,"actions":["AXPress"]}
        ]}
        """
        let elements = WindowsAccessibilityReader.elements(ofReading: reading, app: app)
        #expect(elements.first { $0.id.rawValue == "start" }?.rawRole == "AXDockItem")
        #expect(elements.first { $0.id.rawValue == "plain" }?.rawRole == "AXButton")
    }

    @Test func whatIsInFrontIsTakenOutOfTheMask() {
        let vault = Rect(x: 0, y: 0, width: 100, height: 100)
        #expect(uncovered(vault, by: Rect(x: 0, y: 0, width: 200, height: 200)).isEmpty)
        #expect(uncovered(vault, by: Rect(x: 200, y: 0, width: 10, height: 10)) == [vault])
        let left = uncovered(vault, by: Rect(x: 25, y: 25, width: 50, height: 50))
        #expect(left.reduce(0) { $0 + $1.size.width * $1.size.height } == 7500)
    }

    // MARK: gate

    private func enrichment(_ action: Action, app: String, field: ScreenElement, clipboard: String? = nil,
                            page: WebPageFacts? = nil) async -> StepGateContextEnrichment {
        let snapshot = AccessibilitySnapshot(app: AppRef(bundleID: app, name: executableStem(ofPath: app), pid: 1), windowTitle: "x",
                                             elements: [field], capturedAt: .now, focusedElement: field.id)
        return await SessionGateEnrichment(readClipboard: { clipboard }, readPage: { _ in page })
            .enrichment(for: ActionStep(id: UUID(), action: action, rationale: "", origin: .planner), snapshot: snapshot)
    }

    private let field = ScreenElement(id: ElementID(rawValue: "1"), role: .textField, rawRole: "AXTextField", title: "x",
                                      isEnabled: true, isFocused: true, isSelected: false, actions: [], depth: 1)

    @Test func theGateLearnsOfPagesConversationsAndTheClipboard() async throws {
        let typing = Action.typeText(text: "oi", into: nil)
        let bank = await enrichment(typing, app: "c:\\chrome.exe", field: field, page: WebPageFacts(url: URL(string: "https://www.bank.example/pix")))
        #expect(bank.isWebPage == true && bank.sensitiveFlows.contains(.banking))
        #expect(await enrichment(typing, app: "c:\\slack.exe", field: field).sensitiveFlows.contains(.messaging))
        #expect(await enrichment(typing, app: "c:\\notepad.exe", field: field).sensitiveFlows.contains(.documentEditing))
        let paste = Action.press(try KeyCombo(key: "v", modifiers: [.command]))
        #expect(await enrichment(paste, app: "c:\\notepad.exe", field: field, clipboard: "sudo rm -rf /").clipboard?.containsShellSyntax == true)
        #expect(await enrichment(paste, app: "c:\\notepad.exe", field: field).clipboard == nil)
    }

    /// One of the system's own: in the Windows folder and signed by Microsoft. A signed copy elsewhere is not,
    /// and neither is an unsigned (or absent) program that merely sits in the folder.
    @Test func aSystemProgramIsKnownByFolderAndSignature() async throws {
        let calc = #"C:\Windows\System32\calc.exe"#
        #expect(versailles_win_is_microsoft_signed(calc) == 1, "calc.exe of this Windows is signed by Microsoft")
        #expect(versailles_win_is_microsoft_signed(Bundle.main.executablePath) == 0, "this test program is not")
        let declared = await ApplicationDeclaration.installed(AppRef(bundleID: calc, name: "Calculator", pid: 1))
        #expect(declared?.isSystemProgram == true)
        #expect(declared?.editsDocuments == true)

        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("calc-\(UUID().uuidString).exe")
        try FileManager.default.copyItem(atPath: calc, toPath: copy.path)
        defer { try? FileManager.default.removeItem(at: copy) }
        #expect(versailles_win_is_microsoft_signed(copy.path) == 1, "the signature travels with the copy")
        let copied = await ApplicationDeclaration.installed(AppRef(bundleID: copy.path, name: "Calculator", pid: 1))
        #expect(copied?.isSystemProgram != true, "outside the folder, a signature alone is not the system's own")

        let absent = await ApplicationDeclaration.installed(
            AppRef(bundleID: #"C:\Windows\System32\versailles-not-there.exe"#, name: "Nope", pid: 1))
        #expect(absent == nil, "in the folder without Microsoft's signature is not the system's own")
    }

    @Test func remoteDesktopHostsAreNotSystemPrograms() async {
        for name in ["mstsc.exe", "msra.exe", "wwahost.exe", "applicationframehost.exe"] {
            let path = #"C:\Windows\System32\"# + name
            let declared = await ApplicationDeclaration.installed(AppRef(bundleID: path, name: name, pid: 1))
            #expect(declared?.isSystemProgram != true, "\(path) must ask for confirmation on a blind click")
        }
    }

    /// Many programs of Windows carry no signature in the file: the system's catalog names them by their hash.
    /// The function must answer for those too, and fast enough not to hold up a request; the reader remembers
    /// the answer by file and date, so the second reading does not walk the catalogs again.
    @Test func systemProgramsSignedThroughTheCatalog() async throws {
        let system32 = #"C:\Windows\System32"#
        let programs = [
            #"C:\Windows\explorer.exe"#, system32 + #"\notepad.exe"#, system32 + #"\taskmgr.exe"#,
            system32 + #"\cmd.exe"#, system32 + #"\mmc.exe"#,
            #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#,
        ]
        for path in programs {
            let started = ContinuousClock.now
            let signed = versailles_win_is_microsoft_signed(path)
            let took = started.duration(to: .now)
            #expect(signed == 1, "\(path): \(took)")
            #expect(took < .seconds(10), "\(path) took \(took)")
        }
        // The new Notepad and Calculator of the Store count as the system's own where this machine has them.
        let windowsApps = #"C:\Program Files\WindowsApps"#
        func storeProgram(_ prefix: String, _ exe: String) -> String? {
            let folders = (try? FileManager.default.contentsOfDirectory(atPath: windowsApps)) ?? []
            guard let folder = folders.first(where: { $0.hasPrefix(prefix) }) else { return nil }
            let path = windowsApps + "\\" + folder + "\\" + exe
            return FileManager.default.fileExists(atPath: path) ? path : nil
        }
        let storePrograms = [storeProgram("Microsoft.WindowsNotepad_", "Notepad.exe"),
                             storeProgram("Microsoft.WindowsCalculator_", "CalculatorApp.exe")].compactMap { $0 }
        for path in storePrograms {
            #expect(versailles_win_is_microsoft_signed(path) == 1, "\(path)")
            let declared = await ApplicationDeclaration.installed(AppRef(bundleID: path, name: "App", pid: 1))
            #expect(declared?.isSystemProgram == true, "\(path): \(String(describing: declared))")
        }
        let notepad = system32 + #"\notepad.exe"#
        let first = ContinuousClock.now
        _ = await ApplicationDeclaration.installed(AppRef(bundleID: notepad, name: "Notepad", pid: 1))
        let firstTook = first.duration(to: .now)
        let second = ContinuousClock.now
        _ = await ApplicationDeclaration.installed(AppRef(bundleID: notepad, name: "Notepad", pid: 1))
        let secondTook = second.duration(to: .now)
        #expect(firstTook < .seconds(10), "first reading took \(firstTook)")
        #expect(secondTook < .seconds(2), "cached reading took \(secondTook)")
    }

    /// A Store app that talks stays a conversation: WindowsApps is not the system's folder, and only the
    /// closed list of system packages may be declared the system's own.
    @Test func storeConversationsAreStillConversations() async {
        for (path, name) in [
            (#"C:\Program Files\WindowsApps\5319275A.WhatsApp_2.0_x64__8wekyb3d8bbwe\WhatsApp.exe"#, "WhatsApp"),
            (#"C:\Program Files\WindowsApps\MSTeams_1.0_x64__8wekyb3d8bbwe\ms-teams.exe"#, "MSTeams"),
            (#"C:\Program Files\WindowsApps\Microsoft.OutlookForWindows_1.0_x64__8wekyb3d8bbwe\olk.exe"#, "Outlook"),
        ] {
            let declared = await ApplicationDeclaration.installed(AppRef(bundleID: path, name: name, pid: 1))
            #expect(declared?.isSystemProgram != true, "\(path)")
            #expect(declared?.isSocial == true, "\(path): \(String(describing: declared))")
        }
    }

    /// With the declaration that says "system program", the gate learns no conversation; without one it still asks.
    @Test func aSystemProgramIsNotCountedAsConversation() async {
        func enriched(_ declared: ApplicationDeclaration?) async -> StepGateContextEnrichment {
            let snapshot = AccessibilitySnapshot(
                app: AppRef(bundleID: #"C:\Windows\System32\calc.exe"#, name: "Calculator", pid: 1), windowTitle: "x",
                elements: [field], capturedAt: .now, focusedElement: field.id)
            return await SessionGateEnrichment(
                readClipboard: { nil }, readPage: { _ in nil }, readDeclaration: { _ in declared }, system: .windows
            ).enrichment(for: ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), rationale: "", origin: .planner),
                         snapshot: snapshot)
        }
        let system = await enriched(.init(category: nil, editsDocuments: true, isSystemProgram: true))
        #expect(system.sensitiveFlows.contains(.documentEditing))
        #expect(!system.sensitiveFlows.contains(.messaging))
        let unknown = await enriched(nil)
        #expect(!unknown.sensitiveFlows.contains(.documentEditing))
    }

    // MARK: sound and history

    @Test func callsAndGamesAreNotMedia() {
        #expect(CoreAudioPlaybackProbe.countsAsMedia(path: "C:\\Spotify\\Spotify.exe"))
        #expect(!CoreAudioPlaybackProbe.countsAsMedia(path: "C:\\Apps\\ms-teams.exe"))
        #expect(!CoreAudioPlaybackProbe.countsAsMedia(path: "D:\\SteamLibrary\\steamapps\\common\\Game\\game.exe"))
    }

    @Test func theVolumeComesBackAfterListening() async {
        final class Output: SoundOutput, @unchecked Sendable {
            let lock = NSLock()
            var level: Float = 0.8, lowest: Float = 1
            func outputToLower() -> String? { "speakers" }
            func volume(of output: String) -> Float? { lock.withLock { level } }
            func setVolume(_ volume: Float, of output: String) -> Bool {
                lock.withLock { level = volume; lowest = min(lowest, volume) }
                return true
            }
        }
        let output = Output()
        let volume = ListeningVolume(output: output, anotherAppIsAudible: { true }, isEnabled: { true },
                                     record: .init(load: { [:] }, save: { _ in }), sleep: { _ in })
        volume.listeningBegan()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(abs(output.lowest - 0.16) < 0.01)
        volume.listeningEnded()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(output.volume(of: "speakers") == 0.8)
    }

    @Test func aHistoryIsReadWithTheSQLiteOfWindows() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + " é/History")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var database: OpaquePointer?
        #expect(sqlite3_open(file.path, &database) == SQLITE_OK)
        sqlite3_exec(database, "CREATE TABLE urls(url TEXT, visit_count INTEGER); INSERT INTO urls VALUES('https://www.example.com/a', 7);", nil, nil, nil)
        sqlite3_close(database)
        let entries = BrowserHistoryReader.visits(in: file, limit: 10)
        #expect(entries.map(\.visits) == [7])
        #expect(BrowserHistoryIndex(entries: entries).site(named: "example")?.host() == "www.example.com")
    }

    /// On this very computer: only that the answers have the right form.
    @Test func theSystemAnswers() async throws {
        let controller = WindowsApplicationController()
        if let browser = controller.defaultBrowser() { #expect(KnownApplications.isBrowser(browser.bundleID)) }
        let apps = controller.installedApplications()
        #expect(apps.contains { $0.bundleID.hasSuffix(".exe") })
        #expect(!apps.contains { $0.bundleID.contains("\\windows\\installer\\") })
        #expect(await CoreAudioPlaybackProbe().isAnySoundPlaying() != nil || versailles_win_audio_processes(0, 0, nil, 0) < 0)
        #expect(!(await WindowsInputDriver().pointerSurroundings().screens.isEmpty))
        let output = SystemSoundOutput()
        if let name = output.outputToLower() { #expect((0...1).contains(output.volume(of: name) ?? -1)) }
        #expect(output.volume(of: "no such device") == nil)
    }

    @Test func historiesAreFoundByShape() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["Local/Vendor/Product/User Data/Default/History", "Local/Vendor/Product/User Data/Profile 2/History",
                     "Local/Vendor/Product/User Data/Crashpad/History", "Roaming/Vendor/Fox/Profiles/abc.default/places.sqlite",
                     "Roaming/Opera Software/Opera Stable/History"].map(root.appendingPathComponent)
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let found = BrowserHistorySources.locate(environment: ["LOCALAPPDATA": root.appendingPathComponent("Local").path,
                                                               "APPDATA": root.appendingPathComponent("Roaming").path])
        #expect(found.count == 4)
        #expect(!found.contains { $0.path.contains("Crashpad") })
    }
}

// One after the other: a program has one window host, and a second one is refused while the first is open.
@Suite(.serialized) struct WindowsPillTests {
    /// The native window of this process with that class, if it is on the screen.
    private func shown(_ name: String) -> Bool {
        var window: HWND?
        while true {
            window = name.withCString(encodedAs: UTF16.self) { FindWindowExW(nil, window, $0, nil) }
            guard let window else { return false }
            var pid: DWORD = 0
            GetWindowThreadProcessId(window, &pid)
            if pid == GetCurrentProcessId() { return IsWindowVisible(window) }
        }
    }

    /// It is there in a few milliseconds, and in seconds on a computer that builds or tests something else meanwhile.
    private func settles(_ name: String, shown wanted: Bool) async -> Bool {
        for _ in 0..<200 {
            if shown(name) == wanted { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// Windows tells the window of the shortcut, and so does this test: what was said must not wait for whoever comes next.
    @Test func lockingTheComputerSaysThatThePersonLeft() async throws {
        let host = WindowsUIHost(), (actions, action) = AsyncStream<WindowsUIAction>.makeStream()
        defer { host.stop() }
        host.onAction = { action.yield($0) }
        let window = try #require(ownWindow("VersaillesKeys"))
        func tell(_ message: Int32, _ what: Int32) { SendMessageW(window, UINT(message), WPARAM(what), 0) }
        tell(WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK)
        tell(WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK)
        tell(WM_POWERBROADCAST, PBT_APMSUSPEND)
        action.finish()
        var heard: [WindowsUIAction] = []
        for await one in actions { heard.append(one) }
        #expect(heard == [.personReturned, .personLeft, .personLeft])
    }

    /// Texts written for the Mac and shown here too.
    @Test func whatItSaysNamesThisComputer() {
        let refused = SafetyEvaluation(
            verdict: .block, risk: .high, reasons: [.permissionDialog], summary: "",
            requiresPhysicalConfirmation: false, voiceConfirmationAllowed: false, sessionRememberAllowed: false)
        let step = ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), origin: .planner)
        for language in ["pt-BR", "en-US"] {
            var said = [SmallTalk.Kind.whoItIs, .itsModel, .whatItDoes].map { SmallTalk(kind: $0, portuguese: language == "pt-BR").reply(0) }
            said.append(SafetyBlockMessage.message(for: refused, step: step, preferredLanguages: [language]))
            for name in ["", "Exemplo"] {
                said.append(ApplicationOpenFailure.userMessage(
                    appName: name, reason: ApplicationOpenFailure.launchFailedPrefix, preferredLanguages: [language]) ?? "Mac")
            }
            for text in said { #expect(!text.contains("Mac") && !text.contains("macOS") && !text.contains("Safari"), "\(text)") }
        }
    }

    @Test func thePillAndTheAnswerReallyAppearAndLeave() async {
        let host = WindowsUIHost()
        defer { host.stop() }
        let overlay = WindowsOverlay(host: host)
        await overlay.show(state: .thinking, detail: nil)
        #expect(await settles("VersaillesPill", shown: true))
        await overlay.showAnswer("Paris", isComplete: false)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(shown("VersaillesPill"))
        await overlay.hide()
        #expect(await settles("VersaillesPill", shown: false))
        // The session ends right after a failure: its words stay.
        await overlay.show(state: .error, detail: "Falhou")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(shown("VersaillesPill"))
    }
}
