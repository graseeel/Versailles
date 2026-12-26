import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("WindowsApplicationController name validation")
struct WindowsApplicationNameTests {
    @Test("plain display names are accepted")
    func acceptsPlainNames() {
        #expect(WindowsApplicationController.isPlainApplicationName("Notepad"))
        #expect(WindowsApplicationController.isPlainApplicationName("Visual Studio Code"))
    }

    @Test("quotes, separators, metacharacters and control chars are rejected")
    func rejectsUnsafeNames() {
        let rejected = [
            "a\"b", "a/b", "a\\b", "a|b", "a&b", "a;b", "a%b", "a^b", "a<b", "a>b", "a`b",
            "a\nb", "a\rb", "a\0b", "", "   ",
        ]
        for name in rejected {
            #expect(!WindowsApplicationController.isPlainApplicationName(name), "expected rejection: \(name.debugDescription)")
        }
        #expect(!WindowsApplicationController.isPlainApplicationName(String(repeating: "a", count: 257)))
    }
}

@Suite("WindowsApplicationController URL opening")
struct WindowsApplicationURLOpenTests {
    @Test("non-browser schemes are rejected before any launch")
    func rejectsUnsafeSchemes() async {
        let controller = WindowsApplicationController()
        for raw in ["file:///C:/Windows/win.ini", "ms-msdt:id", "javascript:alert(1)"] {
            let url = URL(string: raw)!
            do {
                try await controller.open(url: url)
                Issue.record("expected invalidInput for \(raw)")
            } catch let error as VersaillesError {
                guard case .invalidInput = error else {
                    Issue.record("expected invalidInput for \(raw), got \(error)")
                    continue
                }
            } catch {
                Issue.record("expected VersaillesError for \(raw), got \(error)")
            }
        }
    }
}

@Suite("WindowsApplicationController installed applications")
struct WindowsInstalledApplicationsTests {
    @Test("catalog is non-empty with unique paths and resolves system apps")
    func installedApplications() {
        let controller = WindowsApplicationController()
        let apps = controller.installedApplications()
        #expect(!apps.isEmpty)
        #expect(Set(apps.map(\.path)).count == apps.count)

        let catalog = InstalledAppsCatalog(initialApps: apps)
        let windir = ProcessInfo.processInfo.environment["WINDIR"] ?? "C:\\Windows"
        let system32 = windir + "\\System32"
        if FileManager.default.fileExists(atPath: system32 + "\\notepad.exe") {
            #expect(catalog.resolve(name: "notepad") != nil || catalog.resolve(name: "bloco de notas") != nil)
        }
        if FileManager.default.fileExists(atPath: system32 + "\\calc.exe") {
            #expect(catalog.resolveExact(name: "calculator") != nil)
            #expect(catalog.resolveExact(name: "calculadora") != nil)
        }
    }
}

@Suite("WindowsApplicationController names of the apps of Windows")
struct WindowsApplicationNamesTests {
    typealias Resolved = WindowsApplicationController.ResolvedApplication

    /// What a Windows 11 in English has: the programs of old, which only open the app that took their place, and that app.
    private static let catalog: InstalledAppsCatalog = {
        let system = [
            "calc": Resolved(path: #"C:\Windows\System32\calc.exe"#, displayName: "Calculator", isShortcut: false),
            "calculadora": Resolved(path: #"C:\Windows\System32\calc.exe"#, displayName: "Calculator", isShortcut: false),
            "regedit": Resolved(path: #"C:\Windows\regedit.exe"#, displayName: "Registry Editor", isShortcut: false),
            "winword.exe": Resolved(path: #"C:\Program Files\Office16\WINWORD.EXE"#, displayName: "WINWORD", isShortcut: false),
            "word": Resolved(path: #"C:\Program Files\Office16\WINWORD.EXE"#, displayName: "Word", isShortcut: false),
            "excel": Resolved(path: #"C:\Program Files\Office16\EXCEL.EXE"#, displayName: "Excel", isShortcut: false),
            "powerpoint": Resolved(path: #"C:\Program Files\Office16\POWERPNT.EXE"#, displayName: "PowerPoint", isShortcut: false),
        ]
        func store(_ name: String, _ path: String, _ id: String) -> (String, Resolved) {
            (name.lowercased(), Resolved(path: path, displayName: name, isShortcut: false, storeID: id))
        }
        let packages = Dictionary(uniqueKeysWithValues: [
            store("Calculator", #"C:\Program Files\WindowsApps\Calc_1\CalculatorApp.exe"#, "Calc_x!App"),
            store("Settings", #"C:\Windows\ImmersiveControlPanel\SystemSettings.exe"#, "settings_x!settings"),
            store("Outlook", #"C:\Program Files\WindowsApps\Outlook_1\olk.exe"#, "Outlook_x!Outlook"),
            store("Clock", #"C:\Program Files\WindowsApps\Clock_1\Time.exe"#, "Clock_x!App"),
        ])
        let apps = WindowsApplicationController.installedApplications(in: WindowsApplicationController.together(store: packages, system: system))
        return InstalledAppsCatalog(initialApps: apps, aliases: WindowsApplicationController.aliases)
    }()

    /// The Mac's table sends these names to its own apps, which are never here: the answer was "I could not find the app".
    @Test(arguments: [
        ("abra a calculadora", "Calculator"), ("open calculator", "Calculator"), ("open the calculator", "Calculator"),
        ("abre as configurações", "Settings"), ("abre os ajustes", "Settings"), ("open settings", "Settings"),
        ("abre as preferências do sistema", "Settings"), ("abre o correio", "Outlook"), ("open mail", "Outlook"),
        ("abre o relógio", "Clock"), ("open the clock", "Clock"),
        ("abre o Word", "Word"), ("open Word", "Word"), ("abre o Microsoft Word", "Word"), ("abre o Excel", "Excel"),
        ("open Microsoft Excel", "Excel"), ("abre o PowerPoint", "PowerPoint"), ("abre o Microsoft PowerPoint", "PowerPoint"),
    ])
    func whatWindowsBringsOpensByItsName(_ request: String, _ app: String) {
        #expect(Self.actions(for: request) == [.openApplication(name: app)])
    }

    @Test(arguments: ["abra a calculadora de juros do banco", "open the settings of this page", "abre o excel de vendas de julho",
                      "open the word document on the desktop"])
    func aThingThatOnlyStartsLikeAnAppIsNotOne(_ request: String) {
        #expect(Self.actions(for: request).isEmpty)
    }

    /// calc.exe starts the app of the Store and ends: nothing would tell which window is its.
    @Test func theProgramOfOldGivesWayToTheAppThatTookItsPlace() {
        let calculators = Self.catalog.snapshot().filter { $0.displayName == "Calculator" }
        #expect(calculators.map(\.path) == [#"C:\Program Files\WindowsApps\Calc_1\CalculatorApp.exe"#])
        #expect(Self.catalog.resolve(name: "calc.exe") == calculators.first)
        #expect(Self.catalog.resolve(name: "editor do registro")?.displayName == "Registry Editor")
    }

    /// In Portuguese Windows itself says "Calculadora", and so does the assistant: never the name in the table of this app.
    @Test func whatWindowsCallsAnAppOfTheStoreIsTheNameToShow() {
        let old = Resolved(path: #"C:\Windows\System32\calc.exe"#, displayName: "Calculator", isShortcut: false)
        let app = Resolved(path: #"C:\Program Files\WindowsApps\Calc_1\CalculatorApp.exe"#, displayName: "Calculadora", isShortcut: false, storeID: "Calc_x!App")
        let apps = WindowsApplicationController.installedApplications(in: WindowsApplicationController.together(
            store: ["calculadora": app], system: ["calc": old, "calculator": old]))
        #expect(apps.map(\.displayName) == ["Calculadora"])
        #expect(apps.first?.alternateNames.contains("Calculator") == true)
    }

    /// The same program is there by its file ("ex1.exe") and by its name in the Start menu or in the Store. Which one was
    /// shown changed from one opening of the app to the next: twenty of each, so that it cannot be right by luck.
    @Test(arguments: [nil, "Exemplo_x!App"])
    func aProgramIsShownByItsNameAndNotByItsFile(_ storeID: String?) {
        var catalog: [String: Resolved] = [:]
        for number in 1...20 {
            let path = #"C:\Exemplo\ex\#(number).exe"#
            catalog["ex\(number).exe"] = Resolved(path: path, displayName: "ex\(number)", isShortcut: false)
            catalog["exemplo \(number)"] = Resolved(path: path, displayName: "Exemplo \(number)", isShortcut: false, storeID: storeID)
        }
        let apps = WindowsApplicationController.installedApplications(in: catalog)
        #expect(Set(apps.map(\.displayName)) == Set((1...20).map { "Exemplo \($0)" }))
        #expect(apps.allSatisfy { app in app.alternateNames.contains { $0.hasPrefix("ex") && !$0.hasSuffix(".exe") } })
    }

    @Test func aManifestSaysTheProgramOfEachOfItsApps() {
        let manifest = #"""
        <Package><Identity Name="Exemplo" Version="1.0.0.0"/>
          <Applications>
            <Application Id="Outro" Executable="Outro.exe" EntryPoint="Windows.FullTrustApplication"/>
            <Application Executable="Pasta\Exemplo.exe"
                         Id="App"><uap:VisualElements DisplayName="Exemplo" Executable="Errado.exe"/></Application>
            <Application Id="Pagina" StartPage="https://example.com"/>
          </Applications></Package>
        """#
        #expect(WindowsApplicationController.program(of: "Exemplo_x!App", manifest: manifest) == #"Pasta\Exemplo.exe"#)
        #expect(WindowsApplicationController.program(of: "Exemplo_x!Outro", manifest: manifest) == "Outro.exe")
        #expect(WindowsApplicationController.program(of: "Exemplo_x!Pagina", manifest: manifest) == nil)
        #expect(WindowsApplicationController.program(of: "Exemplo_x!Ap", manifest: manifest) == nil)
    }

    private static func actions(for request: String) -> [Action] {
        let said = Transcript(id: UUID(), text: request, isFinal: true, locale: "pt-BR", startedAt: .now, updatedAt: .now,
                              providerID: FastPathEngine.typedProviderID)
        return FastPathEngine(config: .default, appResolver: catalog)
            .evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
    }
}

/// "Volta pro Edge" and "fecha o Bloco de Notas" opened another window, and the one with the person's work stayed behind.
@Suite("WindowsApplicationController the window that is already open")
struct WindowsOpenWindowTests {
    typealias Resolved = WindowsApplicationController.ResolvedApplication

    private static let edge = Resolved(path: #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#, displayName: "Microsoft Edge", isShortcut: false)
    private static let notepad = Resolved(path: #"C:\Windows\System32\notepad.exe"#, displayName: "Notepad", isShortcut: false)
    private static let calculator = Resolved(path: #"C:\Windows\System32\calc.exe"#, displayName: "Calculator", isShortcut: false)
    private static let clock = Resolved(path: #"C:\Program Files\WindowsApps\Clock_1\Time.exe"#, displayName: "Clock", isShortcut: false, storeID: "Clock_x!App")
    private static let chat = Resolved(path: #"C:\Menu\Conversa.lnk"#, displayName: "Conversa", isShortcut: true)

    private func likeness(_ program: String, _ windowID: String? = nil, _ app: Resolved, _ id: String? = nil) -> Int {
        WindowsApplicationController.likeness(of: program, windowID: windowID, to: app, id: id ?? app.storeID)
    }

    @Test func aWindowIsKnownByItsProgram() {
        #expect(likeness(#"c:\program files (x86)\microsoft\edge\application\MSEDGE.exe"#, "MSEdge", Self.edge) > 0)
        // The one that came with Windows only opens the one of the Store, and an update moves a program to another folder.
        #expect(likeness(#"C:\Program Files\WindowsApps\Notepad_11\Notepad\Notepad.exe"#, "Notepad_x!App", Self.notepad) > 0)
        #expect(likeness(#"C:\Windows\System32\win32calc.exe"#, nil, Self.calculator) > 0)
        #expect(likeness(#"C:\Program Files\WindowsApps\Calc_1\CalculatorApp.exe"#, "Calc_x!App", Self.calculator) > 0)
        #expect(likeness(#"C:\Windows\explorer.exe"#, nil, Self.edge) == 0)
        #expect(likeness("", nil, Self.edge) == 0, "a program that cannot be read")
    }

    /// Minimized, an app of the Store leaves its frame, which belongs to a process of Windows.
    @Test func anAppOfTheStoreIsKnownByItsNameInTheTaskbar() {
        #expect(likeness(#"C:\Windows\System32\ApplicationFrameHost.exe"#, "clock_x!app", Self.clock) > 0)
        #expect(likeness(#"C:\Windows\System32\ApplicationFrameHost.exe"#, "Calc_x!App", Self.clock) == 0)
    }

    /// An installed page runs in the browser: it is not the window of "volta pro Edge", and it is the one of its own name.
    @Test func aPageInstalledAsAnAppIsNotTheBrowser() {
        let page = Resolved(path: #"C:\Menu\Exemplo.lnk"#, displayName: "Exemplo", isShortcut: true)
        #expect(likeness(Self.edge.path, "MSEdge._crx_abc.Default", Self.edge) == 0)
        #expect(likeness(Self.edge.path, "MSEdge._crx_abc.Default", page, "MSEdge._crx_abc.Default") > 0)
        #expect(likeness(Self.edge.path, "MSEdge", page, "MSEdge._crx_abc.Default") == 0)
    }

    /// Its shortcut opens a program that looks for updates, and that one opens the chat.
    @Test func aShortcutIsKnownByTheProgramOfItsName() {
        #expect(likeness(#"C:\Users\x\AppData\Local\Conversa\app-1.2\Conversa.exe"#, nil, Self.chat) > 0)
        #expect(likeness(#"C:\Users\x\AppData\Local\Outro\Outro.exe"#, nil, Self.chat) == 0)
    }

    /// The shortcut of Edge says more than the program, and the one of the Explorer names none: each of them opened another window.
    @Test func aShortcutWithoutAProgramIsKnownByWhatPeopleCallIt() {
        let edge = Resolved(path: #"C:\Menu\Microsoft Edge.lnk"#, displayName: "Microsoft Edge", isShortcut: true)
        #expect(likeness(Self.edge.path, "MSEdge.Trabalho", edge, "MSEdge") > 0)
        #expect(likeness(Self.edge.path, "MSEdge._crx_abc.Default", edge, "MSEdge") == 0)
        let files = Resolved(path: #"C:\Menu\File Explorer.lnk"#, displayName: "File Explorer", isShortcut: true)
        #expect(likeness(#"C:\Windows\explorer.exe"#, nil, files) > 0)
        #expect(likeness(Self.edge.path, nil, files) == 0)
    }

    /// The same program is surer than one of the same name in another folder.
    @Test func theSameProgramComesFirst() {
        #expect(likeness(Self.notepad.path, nil, Self.notepad) > likeness(#"C:\Outra\notepad.exe"#, nil, Self.notepad))
        #expect(likeness(#"C:\Outra\notepad.exe"#, nil, Self.notepad) > likeness(#"C:\Windows\System32\win32calc.exe"#, nil, Self.notepad))
    }

    /// The desktop and the taskbar belong to the Explorer, which was open for as long as the computer was on.
    @Test func theDesktopIsNoWindowOfAnApplication() {
        #expect(!applicationWindows().contains { ["Progman", "WorkerW", "Shell_TrayWnd"].contains(windowClass($0.handle)) })
    }

    @Test func anAppThatIsNotThereIsSaidByItsName() async {
        await #expect(throws: VersaillesError.invalidInput(ApplicationOpenFailure.notFoundReason("Aplicativo Que Nao Existe"))) {
            _ = try await WindowsApplicationController().open(application: "Aplicativo Que Nao Existe")
        }
    }
}
