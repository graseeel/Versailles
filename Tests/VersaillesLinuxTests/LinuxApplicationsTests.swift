import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("Programs installed on Linux")
struct LinuxApplicationsTests {
    static let calculator = """
        # a comment
        [Desktop Entry]
        Name=Calculator
        Name[pt_BR]=Calculadora
        Name[pt]=Calculadora de bolso
        GenericName=Adding machine
        Exec=gnome-calculator %U
        Type=Application
        Categories=GNOME;Utility;
        [Desktop Action new]
        Name=New Window
        Exec=gnome-calculator --new-window
        """

    @Test("The name follows the language, and the actions of the file are not the program")
    func names() throws {
        let entry = try #require(DesktopEntry(id: "org.example.Calculator.desktop", path: "/x", contents: Self.calculator))
        #expect(entry.identifier == "org.example.Calculator")
        #expect(entry.name(in: ["pt-BR", "en-US"]) == "Calculadora")
        #expect(entry.name(in: ["pt-PT"]) == "Calculadora de bolso")
        #expect(entry.name(in: ["en-US", "pt-BR"]) == "Calculator")
        #expect(entry.name(in: ["fr-FR"]) == "Calculator")
        #expect(entry.program == "gnome-calculator")
        #expect(entry.isShown)
    }

    @Test("Control-N of a program that is not for documents or messages makes no note")
    func newItems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-items-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, categories) in [("sums", "Utility;Calculator;"), ("pages", "Utility;TextEditor;"), ("mail", "Network;Email;"), ("days", "GNOME;Calendar;")] {
            try "[Desktop Entry]\nType=Application\nName=\(name)\nCategories=\(categories)\n"
                .write(to: root.appendingPathComponent(name + ".desktop"), atomically: true, encoding: .utf8)
        }
        let probe = LinuxNewItemProbe(entries: DesktopEntries(folders: [root.path]))
        func title(_ name: String) async -> String? {
            await probe.commandNMenuItemTitle(in: AppRef(bundleID: name, name: name, pid: 1), timeout: .milliseconds(50))
        }
        let sums = await title("sums")
        #expect(!ItemApplications.isMade(.note, by: "sums", menuItem: sums))
        #expect(ItemApplications.isMade(.window, by: "sums", menuItem: sums))
        for name in ["pages", "mail", "days", "unknown"] { #expect(await title(name) == nil, "\(name)") }
    }

    @Test("What is hidden, not a program or of another desktop is not offered", arguments: [
        ("Type=Link\nName=A", nil), ("Type=Application\nName=A\nHidden=true", nil), ("Type=Application", nil),
        ("Type=Application\nName=A\nNoDisplay=true", false), ("Type=Application\nName=A\nOnlyShowIn=KDE;", false),
        ("Type=Application\nName=A\nNotShowIn=GNOME;", false), ("Type=Application\nName=A\nOnlyShowIn=Unity;GNOME;", true),
    ] as [(String, Bool?)])
    func shown(contents: String, expected: Bool?) {
        #expect(DesktopEntry(id: "a.desktop", path: "/x", contents: "[Desktop Entry]\n" + contents)?.isShown == expected)
    }

    @Test("The person's own file takes the place of the system's, and folders inside count in the name")
    func folders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-entries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ name: String) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "[Desktop Entry]\nType=Application\nName=\(name)\n".write(to: file, atomically: true, encoding: .utf8)
        }
        try write("own/a.desktop", "Mine")
        try write("system/a.desktop", "Theirs")
        try write("system/kde/b.desktop", "Inside")
        let entries = DesktopEntries(folders: ["own", "system"].map { root.appendingPathComponent($0).path })
        #expect(entries.entry("A.desktop")?.names[""] == "Mine")
        #expect(entries.entry("kde-b")?.names[""] == "Inside")
    }

    @Test("The folders are the ones of the system's rules, the person's first")
    func whereTheyAre() {
        let folders = DesktopEntries.folders(["HOME": "/home/ana", "XDG_DATA_DIRS": "/usr/share/ubuntu:/usr/share/"])
        #expect(folders.first == "/home/ana/.local/share/applications")
        #expect(folders.contains("/usr/share/ubuntu/applications"))
        #expect(folders.filter { $0 == "/usr/share/applications" }.count == 1)
        #expect(folders.contains("/var/lib/snapd/desktop/applications"))
    }

    private func entry(_ id: String, _ contents: String) -> (String, DesktopEntry) {
        (id.lowercased(), DesktopEntry(id: id + ".desktop", path: "/x", contents: "[Desktop Entry]\nType=Application\n" + contents)!)
    }

    @Test("What the grammar calls the programs of the Mac finds the ones of here")
    func otherNames() {
        let apps = LinuxApplicationController.applications(Dictionary(uniqueKeysWithValues: [
            entry("org.gnome.Settings", "Name=Settings"), entry("org.gnome.Nautilus", "Name=Files"), entry("libreoffice-writer", "Name=LibreOffice Writer"),
        ]), languages: ["en"])
        func who(_ name: String) -> String? { apps.first { ([$0.displayName] + $0.alternateNames).contains(name) }?.bundleID }
        #expect(who("System Settings") == "org.gnome.Settings")
        #expect(who("Arquivos") == "org.gnome.Nautilus")
        #expect(who("Word") == "libreoffice-writer")
    }

    @Test("An installed program keeps its name from its likeness")
    func realOnesFirst() {
        let apps = LinuxApplicationController.applications(Dictionary(uniqueKeysWithValues: [
            entry("word-web", "Name=Word"), entry("libreoffice-writer", "Name=LibreOffice Writer"),
        ]), languages: ["en"])
        #expect(apps.filter { ([$0.displayName] + $0.alternateNames).contains("Word") }.map(\.bundleID) == ["word-web"])
    }

    @Test("The person's folders are where their own file says")
    func personFolders() {
        let dirs = "# x\nXDG_DOWNLOAD_DIR=\"$HOME/Transferências\"\nXDG_MUSIC_DIR=\"/data/music\"\nXDG_VIDEOS_DIR=\"relative\"\n"
        #expect(LinuxApplicationController.folder("DOWNLOAD", dirs: dirs, home: "/home/ana") == "/home/ana/Transferências")
        #expect(LinuxApplicationController.folder("MUSIC", dirs: dirs, home: "/home/ana") == "/data/music")
        #expect(LinuxApplicationController.folder("VIDEOS", dirs: dirs, home: "/home/ana") == "/home/ana/Videos")
        #expect(LinuxApplicationController.folder("DOWNLOAD", dirs: nil, home: "/home/ana") == "/home/ana/Downloads")
    }

    @Test("A folder said by name is a step that may be opened; the applications, which are no folder here, are not",
          arguments: [("abre a pasta downloads", "DOWNLOAD"), ("open the documents folder", "DOCUMENTS"), ("abre a pasta de fotos", "PICTURES"),
                      ("abre a pasta aplicativos", nil)] as [(String, String?)])
    func opensFolders(_ text: String, _ directory: String?) throws {
        var config = FastPathConfig.default
        config.systemFolders = LinuxApplicationController.systemFolders
        let said = Transcript(id: UUID(), text: text, isFinal: true, locale: text.hasPrefix("open") ? "en-US" : "pt-BR", startedAt: .now,
                              updatedAt: .now, providerID: FastPathEngine.typedProviderID)
        let actions = FastPathEngine(config: config).evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions
        guard let directory else { return #expect(actions.isEmpty) }
        let name = try #require(LinuxApplicationController.folders.first { $0.directory == directory }).name
        #expect(actions == [.openApplication(name: name)])
        #expect(CatalogAndFolders(catalog: InstalledAppsCatalog(initialApps: [])).resolveExactApplication(named: name)?.bundleID == name)
    }

    @Test("A terminal nobody heard of is still a terminal for the gate")
    func unknownTerminal() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "[Desktop Entry]\nType=Application\nName=Shiny\nCategories=System;TerminalEmulator;\n"
            .write(to: folder.appendingPathComponent("org.example.shiny.desktop"), atomically: true, encoding: .utf8)
        let app = applicationReference(pid: 1, desktopFile: "org.example.shiny.desktop", entries: DesktopEntries(folders: [folder.path]))
        #expect(app.bundleID == "org.example.shiny")
        #expect(KnownApplications.terminalNames.contains(app.name.lowercased()))
    }

    @Test("A program without a desktop file is known by its executable")
    func bareProgram() {
        let own = ProcessInfo.processInfo.processIdentifier
        let app = applicationReference(pid: own, desktopFile: nil, entries: DesktopEntries(folders: []))
        #expect(app.bundleID == processExecutablePath(pid: own))
        #expect(app.pid == own)
        #expect(parentProcess(of: own) == getppid())
    }
}
