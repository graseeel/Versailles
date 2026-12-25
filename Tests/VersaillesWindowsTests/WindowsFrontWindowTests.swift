import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

private let notes: Int32 = 40, shell: Int32 = 50, browser: Int32 = 60

private func window(
    _ handle: UInt, of pid: Int32, _ kind: String = "KamiKitWindow", width: Double = 900, height: Double = 600, owner: UInt? = nil,
    accessory: Bool = false, bare: Bool = false, onTop: Bool = false, enabled: Bool = true, cloaked: Bool = false
) -> TopLevelWindow {
    TopLevelWindow(
        handle: handle, pid: pid, frame: Rect(x: 0, y: 0, width: width, height: height), className: kind, owner: owner,
        isCloaked: cloaked, isAccessory: accessory, isBare: bare, isOnTop: onTop, isEnabled: enabled)
}

@Suite("The window in front of a program")
struct WindowsFrontWindowTests {
    /// The largest one was read: "clica em Cancelar" looked for it in the window behind the dialog.
    @Test func aDialogIsReadAndNotTheLargerWindowBehindIt() {
        let dialog = window(2, of: notes, "#32770", width: 400, height: 300, owner: 1), main = window(1, of: notes, enabled: false)
        #expect(WindowChoice.front(of: notes, in: [dialog, main], foreground: 2)?.handle == 2)
        // The same with another program in front of both.
        let other = window(9, of: browser)
        #expect(WindowChoice.front(of: notes, in: [other, dialog, main], foreground: 9)?.handle == 2)
        // A dialog that is not over the window it stops: that one still answers to nothing.
        #expect(WindowChoice.front(of: notes, in: [main, dialog], foreground: 9)?.handle == 2)
    }

    @Test func ofTwoWindowsTheOneInUseIsRead() {
        let small = window(3, of: notes, width: 300, height: 200), large = window(4, of: notes)
        #expect(WindowChoice.front(of: notes, in: [small, large], foreground: 3)?.handle == 3)
        #expect(WindowChoice.front(of: notes, in: [small, large], foreground: 9)?.handle == 3)
        #expect(WindowChoice.front(of: notes, in: [small, large], foreground: 4)?.handle == 4)
    }

    @Test func theDesktopAndTheTaskbarAreNotTheWindowOfAFolder() {
        let bar = window(5, of: shell, "Shell_TrayWnd", width: 1280, height: 48, accessory: true, bare: true, onTop: true)
        let folder = window(6, of: shell, "CabinetWClass", width: 800), desktop = window(7, of: shell, "Progman", width: 1280, height: 800, accessory: true, bare: true)
        #expect(WindowChoice.front(of: shell, in: [bar, folder, desktop], foreground: 9)?.handle == 6)
        // With no folder open they are all there is.
        #expect(WindowChoice.front(of: shell, in: [bar, desktop], foreground: 9)?.handle == 7)
        #expect(WindowChoice.front(of: shell, in: [bar, folder, desktop], foreground: 7)?.handle == 7)
    }

    @Test func aFloatingVideoAndWhatIsOnAnotherDesktopAreNotTheOneInUse() {
        let video = window(1, of: browser, width: 300, height: 170, onTop: true), away = window(2, of: browser, cloaked: true)
        let page = window(3, of: browser)
        #expect(WindowChoice.front(of: browser, in: [video, away, page], foreground: 9)?.handle == 3)
        #expect(WindowChoice.front(of: browser, in: [video, away], foreground: 9)?.handle == 1)
        #expect(WindowChoice.front(of: browser, in: [page], foreground: nil)?.handle == 3)
        #expect(WindowChoice.front(of: notes, in: [page], foreground: 3) == nil)
    }

    /// Its choices were nowhere in what was read: "clica em Propriedades" found nothing.
    @Test func anOpenMenuIsReadWithTheWindowItIsOver() {
        let menu = window(10, of: shell, "#32768", width: 200, height: 230, accessory: true, bare: true)
        let hint = window(11, of: shell, "tooltips_class32", width: 90, height: 20, accessory: true, bare: true)
        let bar = window(12, of: shell, "Shell_TrayWnd", width: 1280, height: 48, accessory: true, bare: true, onTop: true)
        let folder = window(13, of: shell, "CabinetWClass"), behind = window(14, of: shell, "#32768", accessory: true, bare: true)
        let another = window(15, of: notes, "#32768", accessory: true, bare: true), second = window(16, of: shell, "CabinetWClass")
        let all = [menu, hint, another, bar, second, folder, behind]
        #expect(WindowChoice.popups(over: folder, in: all).map(\.handle) == [10])
        // The list of a box and what a program draws by itself, the front one first.
        let list = window(17, of: notes, "ComboLBox", accessory: true), own = window(18, of: notes, "KamiKitPopup", accessory: true, bare: true)
        #expect(WindowChoice.popups(over: window(1, of: notes), in: [own, list, window(1, of: notes)]).map(\.handle) == [18, 17])
        // One with nothing to see.
        let empty = window(19, of: notes, "KamiKitPopup", width: 0, accessory: true, bare: true)
        #expect(WindowChoice.popups(over: window(1, of: notes), in: [empty, window(1, of: notes)]).isEmpty)
    }
}

@Suite("What a reading becomes")
struct WindowsReadingTests {
    private let app = AppRef(bundleID: nil, name: "KamiKit", pid: 40)

    /// One element as the native side tells it.
    private func told(_ id: String, _ role: String, _ name: String = "", parent: Int? = nil, y: Int = 0, _ more: [String: Any] = [:]) -> [String: Any] {
        var element: [String: Any] = [
            "id": id, "name": name, "role": role, "rect": [0, y, 100, 20], "enabled": true, "focusable": false, "focused": false,
            "offscreen": false, "password": false, "depth": parent == nil ? 0 : 1, "pid": 40, "class_name": "", "framework": "XAML",
            "automation_id": "", "web": false, "dialog": false, "scrolls": false, "multiline": false,
        ]
        element["parent"] = parent
        return element.merging(more) { $1 }
    }

    private func reading(_ elements: [[String: Any]]) throws -> String {
        let all: [String: Any] = ["truncated": false, "offscreen_left_out": false, "elements": elements]
        return String(decoding: try JSONSerialization.data(withJSONObject: all), as: UTF8.self)
    }

    private func read(_ elements: [[String: Any]]) throws -> [ScreenElement] {
        WindowsAccessibilityReader.elements(ofReading: try reading(elements), app: app)
    }

    /// A conversation in a list says nothing of itself: its name is a text inside it.
    @Test func aRowWithNoNameIsKnownByWhatIsWrittenInIt() throws {
        let elements = try read([
            told("w", "Window", "Conversas"), told("r1", "ListItem", parent: 0),
            told("t1", "Text", "Até amanhã", parent: 1, y: 30), told("t2", "Text", "Marcela", parent: 1, y: 5),
            told("r2", "ListItem", "Arquivadas", parent: 0), told("t3", "Text", "12", parent: 4),
        ])
        #expect(elements.first { $0.id.rawValue == "r1" }?.label == "Marcela")
        #expect(elements.first { $0.id.rawValue == "r2" }?.label == nil)
        #expect(elements.first { $0.id.rawValue == "t2" }?.parent?.rawValue == "r1")
    }

    /// Read alone it has no name, and every step on it stopped at "changed".
    @Test func aRowIsStillTheOneThatWasReadWhileItHoldsTheSameTexts() throws {
        let row = [told("r1", "ListItem"), told("t2", "Text", "Marcela", parent: 0)], moved = [told("r1", "ListItem"), told("t2", "Text", "Otávio", parent: 0)]
        let approved = try #require(try read(row).first), alone = try #require(try read([told("r1", "ListItem")]).first)
        #expect(approved.label == "Marcela" && alone.label == nil)
        let same = try reading(row), other = try reading(moved)
        #expect(ElementIdentity.mismatch(approved: approved, live: WindowsAccessibilityReader.named(alone, as: approved) { same }) == nil)
        #expect(ElementIdentity.mismatch(approved: approved, live: WindowsAccessibilityReader.named(alone, as: approved) { other }) == "label")
        #expect(ElementIdentity.mismatch(approved: approved, live: WindowsAccessibilityReader.named(alone, as: approved) { nil }) == "label")
        // One that never had a name is not read again.
        _ = WindowsAccessibilityReader.named(alone, as: alone) { Issue.record("read for nothing"); return nil }
    }

    @Test func aFieldTellsItsLabelAndTheExampleItShowsWhileEmpty() throws {
        let elements = try read([
            told("a", "Edit", "Nome completo", ["help": "Como no documento"]),
            told("b", "Edit", "Cidade", ["help": "Onde você mora", "description": "Onde você mora"]),
            told("c", "Edit", ["label": "Telefone"]),
            told("d", "Button", "Atualizar", ["description": "Recarrega a página"]),
            told("e", "Edit", "Buscar", ["help": "Pesquise aqui", "description": "Só neste site"]),
        ])
        #expect(elements.map(\.placeholder) == ["Como no documento", nil, nil, nil, "Pesquise aqui"])
        #expect(elements.map(\.help) == [nil, "Onde você mora", nil, "Recarrega a página", "Só neste site"])
        #expect(elements[2].label == "Telefone")
    }

    private func told(_ id: String, _ role: String, _ more: [String: Any]) -> [String: Any] { told(id, role, "", more) }
    private func told(_ id: String, _ role: String, _ name: String, _ more: [String: Any]) -> [String: Any] {
        told(id, role, name, parent: nil, y: 0, more)
    }
}
