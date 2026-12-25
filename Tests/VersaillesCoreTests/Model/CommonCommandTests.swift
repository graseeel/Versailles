import Foundation
import Testing
@testable import VersaillesCore

@Suite("What a request asks for, and the key that does it on each system")
struct CommonCommandTests {
    /// Written out here, and not read from the table: a wrong key there is what this has to see. On Windows `cmd` is how a step says Ctrl.
    static let table: [(CommonCommand, mac: String, windows: [String])] = [
        (.redo, "cmd+shift+z", ["cmd+y"]), (.lineStart, "cmd+left", ["home"]), (.lineEnd, "cmd+right", ["end"]),
        (.previousWord, "opt+left", ["cmd+left"]), (.nextWord, "opt+right", ["cmd+right"]), (.deleteWord, "opt+delete", ["ctrl+delete"]),
        (.renameFile, "return", ["f2"]), (.openItem, "cmd+down", ["return"]), (.folderAround, "cmd+up", ["opt+up"]),
        (.duplicateFile, "cmd+d", ["cmd+c", "cmd+v"]), (.properties, "cmd+i", ["opt+return"]), (.previewFile, "cmd+y", ["opt+p"]),
        (.deleteItem, "cmd+delete", ["forward-delete"]), (.eraseItem, "cmd+opt+delete", ["cmd+opt+delete"]),
        (.hideApp, "cmd+h", ["hide-app"]), (.minimizeWindow, "cmd+m", ["minimize-window"]), (.maximizeWindow, "ctrl+cmd+f", ["maximize-window"]),
        (.windowLeft, "ctrl+fn+left", ["window-left"]), (.windowRight, "ctrl+fn+right", ["window-right"]), (.allWindows, "ctrl+up", ["all-windows"]),
        (.desktopLeft, "ctrl+left", ["desktop-left"]), (.desktopRight, "ctrl+right", ["desktop-right"]), (.switchApp, "cmd+tab", ["opt+tab"]),
        (.forceQuit, "cmd+opt+escape", ["cmd+shift+escape"]), (.lockScreen, "ctrl+cmd+q", ["lock-screen"]), (.search, "cmd+space", ["search-windows"]),
        (.captureArea, "cmd+shift+4", ["capture-area"]), (.captureScreen, "cmd+shift+3", ["print-screen"]), (.emoji, "ctrl+cmd+space", ["emoji-panel"]),
        (.sendMail, "cmd+shift+d", ["cmd+return"]),
    ]

    private static func key(_ line: String, on system: HostSystem) -> KeyCombo? {
        if case let .press(combo)? = Action(line: "press \(line)", on: system) { combo } else { nil }
    }

    @Test func everyCommandHasItsKeyOnEachSystem() {
        #expect(Set(Self.table.map(\.0)) == Set(CommonCommand.allCases) && Self.table.count == CommonCommand.allCases.count)
        for (command, mac, windows) in Self.table {
            #expect(command.keys(on: .mac) == [Self.key(mac, on: .mac)], "\(command)")
            #expect(command.keys(on: .windows) == windows.map { Self.key($0, on: .windows) }, "\(command)")
        }
    }

    /// The three of the brief: Enter opened the file, Ctrl+D threw it away and Ctrl+H showed the history.
    @Test func noneOfThemIsTheMacsKeyWithControl() {
        for (command, wrong) in [(CommonCommand.renameFile, "return"), (.duplicateFile, "cmd+d"), (.hideApp, "cmd+h"), (.minimizeWindow, "cmd+m"), (.lockScreen, "ctrl+cmd+q")] {
            #expect(!command.keys(on: .windows).contains { $0 == Self.key(wrong, on: .windows) }, "\(command)")
        }
    }

    /// The table is for what was asked for. A key that somebody wrote is that key: Ctrl+H stays the history, and the gate judges it as such.
    @Test func aKeyThatWasWrittenIsNotTranslatedWhenItIsTyped() throws {
        for (key, modifiers) in [("h", [.command]), ("m", [.command]), ("d", [.command]), ("return", [])] as [(String, Set<Modifier>)] {
            let typed = try KeyCombo(key: key, modifiers: modifiers).typedOnWindows
            #expect(typed.key == key && typed.modifiers == modifiers)
        }
    }

    @Test func theNamesOfWindowsAreNoKeysOfAMac() throws {
        for command in WindowsCommand.allCases {
            #expect(Self.key(command.rawValue, on: .mac) == nil && Self.key(command.rawValue, on: .windows) == KeyCombo(command))
            for held in ["ctrl", "shift", "cmd", "opt", "fn"] { #expect(Self.key("\(held)+\(command.rawValue)", on: .windows) == nil, "\(held)+\(command)") }
            // A key of its own never hides behind one of them.
            #expect(KeyName(rawValue: command.rawValue) == nil)
        }
    }

    @Test("What a model writes for a Mac is read as what it does there, only with a key that no PC has")
    func theOtherWayAround() {
        let files = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 1), other = AppRef(bundleID: #"c:\apps\loja.exe"#, name: "loja", pid: 2)
        for (command, mac, _) in Self.table {
            guard let keys = Self.key(mac, on: .mac), command != .maximizeWindow, command != .deleteItem else { continue }
            let found = CommonCommand(macKeys: keys, in: files), saysAMac = !keys.modifiers.isDisjoint(with: [.command, .function])
            #expect(found == (saysAMac && command != .sendMail ? command : nil), "\(command)")
            if [.openItem, .folderAround, .duplicateFile, .properties, .previewFile].contains(command) { #expect(CommonCommand(macKeys: keys, in: other) == nil, "\(command)") }
        }
    }
}
