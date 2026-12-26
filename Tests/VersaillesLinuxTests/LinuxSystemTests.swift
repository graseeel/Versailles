import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("What Linux says of itself, and the keys")
struct LinuxSystemTests {
    @Test("The shell gets the keys by its own names", arguments: [
        ("3,32", "<Control><Alt>space", ["Ctrl", "Alt", "Espaço"]), ("6,118", "<Control><Shift>U76", ["Ctrl", "Shift", "V"]),
        ("2,65365", "<Control>Page_Up", ["Ctrl", "Page Up"]), ("0,65478", "F9", ["F9"]), ("3,231", "<Control><Alt>UE7", ["Ctrl", "Alt", "Ç"]),
    ])
    func accelerators(_ saved: String, _ accelerator: String, _ names: [String]) throws {
        let shortcut = try #require(LinuxShortcut(saved))
        #expect(shortcut.text == saved)
        #expect(shortcut.accelerator == accelerator)
        #expect(shortcut.names(["pt-BR"]) == names)
    }

    @Test("Keys that belong to the programs or to the system are refused", arguments: [
        "2,99", "1,65473", "8,32", "3,65473", "0,97", "4,97", "0,65481",
    ])
    func refused(_ saved: String) throws { #expect(try #require(LinuxShortcut(saved)).refusal() == .keys) }

    @Test("The ones of the factory, and the ones people choose, are not", arguments: ["3,32", "6,32", "2,32", "1,32", "0,65478", "6,118"])
    func accepted(_ saved: String) throws { #expect(try #require(LinuxShortcut(saved)).refusal() == nil) }

    @Test("What was not written by this app is no shortcut", arguments: ["", "3", "3,32,1", "16,32", "-1,32", "a,b", "3,99999999"])
    func garbage(_ saved: String) { #expect(LinuxShortcut(saved) == nil) }

    @Test("The computer as the system's files describe it")
    func hardware() {
        let info = LinuxHardwareProfileProvider.read(cpu: "processor\t: 0\nmodel name\t: Example CPU @ 2.00GHz\n",
                                                     release: "PRETTY_NAME=\"Example 9\"\nNAME=\"Example\"\nVERSION_ID=\"26.04\"\n")
        #expect(info.chip == "Example CPU @ 2.00GHz")
        #expect(info.osName == "Example")
        #expect((info.osVersion.major, info.osVersion.minor) == (26, 4))
        #expect(LinuxHardwareProfileProvider.read(cpu: nil, release: nil).osName == "Linux")
    }

    @Test("The languages of the person come from the environment, and the plain one of the machine is English", arguments: [
        (["LANG": "pt_BR.UTF-8"], ["pt-BR"]),
        (["LANG": "en_US.UTF-8", "LANGUAGE": "pt_BR:pt:en"], ["pt-BR", "pt", "en", "en-US"]),
        (["LANG": "pt_BR.UTF-8", "LC_ALL": "en_GB.UTF-8"], ["en-GB"]),
        (["LANG": "ca_ES@valencia", "LC_MESSAGES": ""], ["ca-ES"]),
        (["LANG": "C.UTF-8", "LANGUAGE": "pt_BR"], ["en"]), ([:], ["en"]),
    ])
    func languages(_ environment: [String: String], _ expected: [String]) {
        #expect(Locale.languages(in: environment) == expected)
    }

    @Test("Who has the system in English with the dates or the money of Brazil is heard in Portuguese", arguments: [
        (["LANG": "en_US.UTF-8", "LC_TIME": "pt_BR.UTF-8"], "pt-BR"), (["LANG": "en_US.UTF-8", "LC_MONETARY": "pt_BR.UTF-8"], "pt-BR"),
        (["LANG": "en_US.UTF-8", "LANGUAGE": "en:pt_BR"], "pt-BR"), (["LANG": "pt_PT.UTF-8"], "pt-BR"),
        (["LANG": "en_US.UTF-8", "LC_TIME": "en_GB.UTF-8"], "en-US"), ([:], "en-US"),
    ])
    func speech(_ environment: [String: String], _ expected: String) {
        #expect(WindowsSessionAssembly.speechLocale(in: environment) == expected)
    }

    @Test("The history of a browser is found wherever it was installed from, and only of browsers")
    func history() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("casa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let wanted = [
            ".config/google-chrome/Default/History", ".config/google-chrome/Profile 1/History", ".config/BraveSoftware/Brave-Browser/Default/History",
            "snap/chromium/common/chromium/Default/History", "snap/firefox/common/.mozilla/firefox/abc.default/places.sqlite",
            ".mozilla/firefox/xyz.default-release/places.sqlite", ".var/app/com.google.Chrome/config/google-chrome/Default/History",
        ]
        for file in wanted + [".config/notes/History", ".config/google-chrome/System Profile/History"] {
            let place = home.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: place)
        }
        let root = home.resolvingSymlinksInPath().path + "/"
        let found = BrowserHistorySources.locate(home: home).map { $0.path.replacingOccurrences(of: root, with: "") }
        #expect(Set(found) == Set(wanted))
        #expect(found.count == wanted.count)
    }

    @Test("Every state of the windows is read, with what a newer extension adds left aside")
    func windows() throws {
        let state = try JSONDecoder().decode(ShellState.self, from: Data("""
            {"windows":[{"id":7,"pid":40,"title":"Notes","kind":0,"app":"org.example.Notes.desktop","wmClass":null,"frame":[10,20,300,200],
            "focused":true,"x11":false,"shown":true,"new":1}],"screens":[{"frame":[0,0,1600,900],"primary":true,"scale":1}],"pointer":[5,6],"overview":false}
            """.utf8))
        #expect(state.front?.id == 7)
        #expect(state.window(of: 40)?.id == 7)
        #expect(state.window(of: 41) == nil)
        #expect(throws: Never.self, "an older extension does not say whether the system asks") { try state.whenFree() }
        var asking = state
        asking.asking = true
        #expect(throws: VersaillesError.self) { try asking.whenFree() }
        var overview = state
        overview.windows[0].focused = false
        #expect(overview.front?.id == 7, "the one on top gets the keyboard back")
        overview.windows[0].shown = false
        #expect(overview.front == nil)
    }

    @Test("A program that counts from the shadow of its window is told by the size it gives, so a password is covered where it is")
    func shadow() throws {
        var window = try JSONDecoder().decode(ShellWindow.self, from: Data("""
            {"id":7,"pid":40,"title":"Notes","kind":0,"frame":[100,40,780,840],"surface":[88,30,804,865],"focused":true,"x11":false,"shown":true}
            """.utf8))
        func offset(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Point {
            window.layout(root: Rect(x: x, y: y, width: width, height: height)).offset
        }
        #expect(offset(0, 0, 804, 865) == Point(x: 88, y: 30), "from the shadow")
        #expect(offset(0, 0, 780, 840) == Point(x: 100, y: 40), "from the window")
        #expect(offset(12, 10, 780, 840) == Point(x: 88, y: 30), "from the shadow, said in the place")
        #expect(offset(0, 0, 500, 500) == Point(x: 100, y: 40), "neither")
        #expect(window.layout(root: nil).offset == Point(x: 100, y: 40))
        window.surface = nil
        #expect(offset(0, 0, 804, 865) == Point(x: 100, y: 40), "an older extension")
    }

    @Test("On a screen at 200% an old program and the page of Chrome count twice, so a password is covered where it is")
    func enlarged() throws {
        var window = try JSONDecoder().decode(ShellWindow.self, from: Data("""
            {"id":7,"pid":40,"title":"Old","kind":0,"frame":[490,277,300,279],"surface":[477,264,326,305],"focused":true,"x11":true,"shown":true}
            """.utf8))
        let old = window.layout(root: Rect(x: 0, y: -38, width: 600, height: 558))
        #expect(old.onScreen(Rect(x: 14, y: 430, width: 572, height: 34)) == Rect(x: 497, y: 511, width: 286, height: 17))
        #expect(old.inWindow(Point(x: 497, y: 511)) == Point(x: 14, y: 430))
        window.x11 = false
        #expect(window.layout(root: Rect(x: 0, y: 0, width: 600, height: 558)).scale == 1, "only the old ones count in pixels")

        let holder = Rect(x: 0, y: 87, width: 1280, height: 681)
        #expect(AccessibilityBus.scale(ofPage: Rect(x: 0, y: 174, width: 2560, height: 1362), in: holder) == 2)
        #expect(AccessibilityBus.scale(ofPage: Rect(x: 0, y: 109, width: 1600, height: 851), in: holder) == 1.25)
        #expect(AccessibilityBus.scale(ofPage: holder, in: holder) == 1, "Firefox")
        #expect(AccessibilityBus.scale(ofPage: Rect(x: 0, y: 87, width: 1280, height: 5000), in: holder) == 1, "a long page, not a large one")
        #expect(AccessibilityBus.scale(ofPage: nil, in: holder) == 1)
    }

    @Test("Without the extension the page says how to turn it on, and nothing is said when it is on")
    func permissions() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let off = await bench.settings.linuxPermissionsPage(.unknown, reads: false), on = await bench.settings.linuxPermissionsPage(.granted, reads: true)
        #expect(off.contains(.status(.bad, "Desligada")) && off.contains(.status(.plain, "Nenhum microfone encontrado")))
        #expect(off.contains { if case let .note(text) = $0 { text.contains("Saia da sua conta") } else { false } })
        #expect(on.filter { $0 == .status(.ok, "Liberado") }.count == 2)
        #expect(!on.contains { if case .note = $0 { true } else { false } })
    }
}
