import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The Windows applications open, most recently used first.
private struct WindowsOpenApplications: OpenApplicationsListing {
    var apps: [AppRef]
    func openApplications() async -> [AppRef] { apps }
}

/// A Windows computer as the catalog reads it: display name, executable path, and the alternate names the
/// Windows layer gives each application.
private enum WindowsComputer {
    static func app(_ display: String, _ path: String, alternates: [String] = []) -> InstalledApp {
        InstalledApp(displayName: display, bundleID: path, path: path, alternateNames: alternates + [fileName(of: path)])
    }

    static func fileName(of path: String) -> String {
        path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
    }

    static let edge = app("Microsoft Edge", #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#)
    static let notepad = app("Notepad", #"C:\Windows\System32\notepad.exe"#, alternates: ["Bloco de Notas"])
    static let oneNote = app("OneNote", #"C:\Program Files\Microsoft Office\root\Office16\ONENOTE.EXE"#)
    static let stickyNotes = app("Sticky Notes", #"C:\Program Files\WindowsApps\Microsoft.MicrosoftStickyNotes_1.0\Microsoft.Notes.exe"#,
                                 alternates: ["Notas Autoadesivas"])
    static let word = app("Word", #"C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE"#, alternates: ["Microsoft Word"])
    static let excel = app("Excel", #"C:\Program Files\Microsoft Office\root\Office16\EXCEL.EXE"#, alternates: ["Microsoft Excel"])
    static let powerPoint = app("PowerPoint", #"C:\Program Files\Microsoft Office\root\Office16\POWERPNT.EXE"#,
                                alternates: ["Microsoft PowerPoint"])
    static let libreOffice = app("LibreOffice", #"C:\Program Files\LibreOffice\program\soffice.exe"#)
    static let explorer = app("File Explorer", #"C:\Windows\explorer.exe"#,
                              alternates: ["Explorer", "Explorador de Arquivos", "Finder"])
    static let todo = app("Microsoft To Do", #"C:\Program Files\WindowsApps\Microsoft.Todo_1.0\Todo.exe"#,
                          alternates: ["To Do", "Lembretes"])
    static let outlook = app("Outlook", #"C:\Program Files\WindowsApps\Microsoft.OutlookForWindows_1.0\olk.exe"#,
                             alternates: ["Calendário", "Calendar"])
    static let soundRecorder = app("Sound Recorder", #"C:\Program Files\WindowsApps\Microsoft.WindowsSoundRecorder_1.0\SoundRecorder.exe"#,
                                   alternates: ["Gravador de Som"])

    static let all = [edge, notepad, oneNote, stickyNotes, word, excel, powerPoint, libreOffice, explorer, todo, outlook, soundRecorder]

    static func ref(_ installed: InstalledApp, pid: Int32) -> AppRef {
        AppRef(bundleID: installed.bundleID, name: installed.displayName, pid: pid)
    }
}

/// "Cria uma nota"/"cria uma planilha" with a browser in front, on Windows: to the notes application that is open,
/// else to Notepad; a sheet to Excel or LibreOffice; a document to Word or LibreOffice, else Notepad.
@Suite("A new item on Windows")
struct NewItemWindowsTests {
    private func choose(
        _ kind: NewItemKind, installed: [InstalledApp], open: [AppRef]
    ) async -> String? {
        let catalog = InstalledAppsCatalog(initialApps: installed, aliases: FastPathConfig.windowsAppAliases)
        let front = WindowsComputer.ref(WindowsComputer.edge, pid: 1)
        return await NewItemPlace(
            resolver: catalog, listing: WindowsOpenApplications(apps: open), probe: nil,
            timeSource: ManualTimeSource().source, system: .windows
        ).choose(kind, besides: front).application?.displayName
    }

    @Test("A note goes to the notes application that is open, else to Notepad")
    func note() async {
        let edge = WindowsComputer.ref(WindowsComputer.edge, pid: 1)
        let oneNote = WindowsComputer.ref(WindowsComputer.oneNote, pid: 2)
        let sticky = WindowsComputer.ref(WindowsComputer.stickyNotes, pid: 3)
        #expect(await choose(.note, installed: WindowsComputer.all, open: [edge, oneNote]) == "OneNote")
        #expect(await choose(.note, installed: WindowsComputer.all, open: [edge, sticky, oneNote]) == "Sticky Notes")
        #expect(await choose(.note, installed: WindowsComputer.all, open: [edge]) == "Notepad")
        let withoutNotepad = WindowsComputer.all.filter { $0.displayName != "Notepad" }
        #expect(await choose(.note, installed: withoutNotepad, open: [edge]) == "OneNote")
    }

    @Test("A document goes to Word or LibreOffice, else Notepad; a sheet to Excel or LibreOffice; a presentation to PowerPoint or LibreOffice")
    func officeKinds() async {
        let all = WindowsComputer.all
        #expect(await choose(.document, installed: all, open: []) == "Word")
        #expect(await choose(.file, installed: all, open: []) == "Word")
        #expect(await choose(.spreadsheet, installed: all, open: []) == "Excel")
        #expect(await choose(.presentation, installed: all, open: []) == "PowerPoint")
        let noOffice = all.filter { !["Word", "Excel", "PowerPoint"].contains($0.displayName) }
        #expect(await choose(.document, installed: noOffice, open: []) == "LibreOffice")
        #expect(await choose(.spreadsheet, installed: noOffice, open: []) == "LibreOffice")
        #expect(await choose(.presentation, installed: noOffice, open: []) == "LibreOffice")
        let plainOnly = noOffice.filter { $0.displayName != "LibreOffice" }
        #expect(await choose(.document, installed: plainOnly, open: []) == "Notepad")
        #expect(await choose(.spreadsheet, installed: plainOnly, open: []) == nil)
    }

    @Test("The catalog answers to the customary names of Windows, and to nothing close")
    func customaryNames() {
        let catalog = InstalledAppsCatalog(initialApps: WindowsComputer.all, aliases: FastPathConfig.windowsAppAliases)
        for (said, display) in [("finder", "File Explorer"), ("explorador", "File Explorer"),
                                ("lembretes", "Microsoft To Do"), ("to do", "Microsoft To Do"),
                                ("calendário", "Outlook"), ("calendar", "Outlook"),
                                ("notas autoadesivas", "Sticky Notes"), ("gravador de som", "Sound Recorder")] {
            #expect(catalog.resolve(name: said)?.displayName == display, "\(said)")
        }
        for said in ["lembrete de pagar o aluguel", "fotos da praia", "nota compras", "calendário de 2026"] {
            #expect(catalog.resolve(name: said) == nil, "\(said)")
        }
        #expect(catalog.hasApplicationAlias("lembretes"))
        #expect(!catalog.hasApplicationAlias("lembrete de pagar o aluguel"))
    }
}
