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
