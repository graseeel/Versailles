import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// What the gate, and the steps that write, ask of one element right before they act on it.
@Suite("Asked of an element right before a step")
struct WindowsAskedOfAnElementTests {
    private static let app = AppRef(bundleID: nil, name: "folha", pid: Int32(GetCurrentProcessId()))
    /// One that may look at the windows of the test.
    private let reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false, ownProcessIDs: [], longestLookAround: .seconds(60))

    /// The elements of a window as a reading brings them.
    private func seen(_ window: HWND?) throws -> [ScreenElement] {
        let text = try #require(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 1000, 0, 12, 0, 1))
        defer { versailles_uia_free(text) }
        return WindowsAccessibilityReader.elements(ofReading: String(cString: text), app: Self.app)
    }

    // MARK: What is selected

    @Test func theSelectedWordsOfAText() async throws {
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("EDIT", "primeira linha\r\nsegunda linha", of: main, ES_MULTILINE)]
        }
        let field = try #require(try seen(stage.made[0]).first { $0.role == .textArea || $0.role == .textField })
        #expect(await reader.selection(in: field) == .text(""))
        SendMessageW(stage.made[1], UINT(EM_SETSEL), 9, 23)
        #expect(await reader.selection(in: field) == .text("linha\nsegunda"))
        #expect(await reader.selectedRange(in: field, holding: "primeira linha\nsegunda linha") == 9..<22)
        // Other words by now, for whoever goes by the ones that were read.
        #expect(await reader.selectedRange(in: field, holding: "outra coisa, muito mais longa, no mesmo campo") == nil)
        // The field is known by what it is; one that changed its name is another.
        var other = field
        other.title = "Outro campo"
        #expect(await reader.selection(in: other) == nil)
    }

    @Test func aPasswordNeverSaysWhatIsSelected() async throws {
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("EDIT", "nao pode sair", of: main, ES_PASSWORD)]
        }
        SendMessageW(stage.made[1], UINT(EM_SETSEL), 0, -1)
        let field = try #require(try seen(stage.made[0]).first { $0.subrole == "AXSecureTextField" })
        #expect(field.value == nil)
        #expect(await reader.selection(in: field) == nil)
        #expect(try await reader.place(.atEnd, in: field) == nil)
        // Nor to one that asks the control itself, whatever the element was said to be.
        #expect(versailles_uia_writing(field.id.rawValue) == nil)
    }

    @Test func howManyOfAListAndTheFirstOfThem() async throws {
        let stage = Stage {
            let main = Stage.top(), list = Stage.child("LISTBOX", "", of: main, LBS_EXTENDEDSEL | WS_VSCROLL)
            for number in 1...60 { "Nota \(number)".withWide { _ = SendMessageW(list, UINT(LB_ADDSTRING), 0, LPARAM(Int(bitPattern: $0))) } }
            return [main, list]
        }
        let list = try #require(try seen(stage.made[0]).first { $0.role == .list })
        let none = await reader.selection(in: list)
        #expect(none == .items(0, first: nil))
        for place in [1, 2, 55] { SendMessageW(stage.made[1], UINT(LB_SETSEL), 1, LPARAM(place)) }
        let three = await reader.selection(in: list)
        #expect(three == .items(3, first: "Nota 2"))
    }

    // MARK: The cursor

    /// "Troca uva por abacate": with no cursor to put anywhere, another word was typed over.
    @Test func onlyTheWordThatChangesIsSelected() async throws {
        let text = "maçã, uva e pera\r\numa lista de uvas 😀\r\nfim"
        // One that does not scroll takes no more letters than the ones that fit in it.
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("EDIT", text, of: main, ES_MULTILINE | ES_AUTOVSCROLL | ES_AUTOHSCROLL)]
        }
        let field = try #require(try seen(stage.made[0]).first { $0.value?.contains("uva") == true }), old = try #require(field.value)
        #expect(old == ProgramLines.plain(text))
        #expect(field.rawRole == "AXTextArea", "a field with lines, whichever name Windows gives it")
        let change = try #require(TextChange.difference(from: old, to: old.replacingOccurrences(of: "fim", with: "fim da lista")))
        let place = try #require(try await reader.place(.instead(of: old, only: change.range), in: field))
        #expect(place.foundText)
        change.text.withWide { _ = SendMessageW(stage.made[1], UINT(EM_REPLACESEL), 1, LPARAM(Int(bitPattern: $0))) }
        let now = try seen(stage.made[0]).first { $0.id == field.id }?.value
        #expect(now == old + " da lista")

        // What was asked to be another is not there any more: nothing is to be typed.
        let gone = try await reader.place(.instead(of: "maçã, uva e figo"), in: field)
        #expect(gone?.foundText == false)
        #expect(try await reader.place(.atTop, in: field)?.range == 0..<0)
        #expect(await reader.selectedRange(in: field, holding: old) == 0..<0)
    }

    /// The text of these is moved in by letters, and one may be two units or the end of a line.
    @Test func theCursorGoesWhereItIsAskedInARichTextToo() async throws {
        "Msftedit.dll".withWide { _ = LoadLibraryW($0) }
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("RICHEDIT50W", "um 😀 dois\r\ntrês, dois e meio\r\nquatro", of: main, ES_MULTILINE)]
        }
        let field = try #require(try seen(stage.made[0]).first { $0.value?.contains("meio") == true }), value = try #require(field.value)
        let units = Array(value.utf16), meio = try #require(units.indices.first { units[$0...].starts(with: "meio".utf16) })
        let place = try #require(try await reader.place(.instead(of: value, only: meio..<meio + 4), in: field))
        #expect(place.range == meio..<meio + 4)
        #expect(await reader.selection(in: field) == .text("meio"))
        #expect(await reader.selectedRange(in: field, holding: value) == place.range)
    }

    @Test(arguments: [("um\r\ndois", "um\ndois"), ("um\rdois", "um\ndois"), ("um\ndois", "um\ndois"), ("\r\n\r\n", "\n\n"), ("", ""), ("😀\r\n", "😀\n")])
    func theEndOfALineIsOneLetter(told: String, plain: String) {
        let lines = ProgramLines(told)
        #expect(lines.plain == plain && ProgramLines.plain(told) == plain)
        for start in 0...plain.utf16.count {
            for end in start...plain.utf16.count {
                #expect(lines.inProgram(start..<end).flatMap(lines.inPlain) == start..<end)
            }
        }
        #expect(lines.inProgram(0..<plain.utf16.count) == 0..<told.utf16.count)
        #expect(lines.inProgram(0..<plain.utf16.count + 1) == nil)
    }

    // MARK: What is around

    @Test func everyFieldOfTheWindowInSightOrNot() async throws {
        let stage = Stage {
            let main = Stage.top(), far = Stage.child("EDIT", "rascunho esquecido", of: main), secret = Stage.child("EDIT", "segredo", of: main, ES_PASSWORD)
            SetWindowPos(far, nil, 10, 5_000, 100, 30, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            return [main, Stage.child("BUTTON", "Responder", of: main), Stage.child("EDIT", "", of: main), far, secret]
        }
        let button = try #require(try seen(stage.made[0]).first { $0.role == .button && $0.title == "Responder" })
        let fields = try #require(await reader.textFields(around: button))
        #expect(fields.count == 3)
        #expect(fields.contains { $0.value == "rascunho esquecido" })
        #expect(!fields.contains { $0.value == "segredo" })
        #expect(StepReread(isSomethingWritten: fields.contains { $0.value?.isEmpty == false }).isSomethingWritten == true)
    }

    @Test func theWordsBesideAButtonAndTheWindowThatHoldsThem() async throws {
        let stage = Stage {
            let main = Stage.top("Pedidos"), group = Stage.child("VersaillesStage", "Pedido 12", of: main)
            SetWindowPos(group, nil, 0, 0, 280, 120, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            let button = Stage.child("BUTTON", "Excluir", of: group), hidden = Stage.child("STATIC", "não se vê", of: group)
            SetWindowPos(button, nil, 0, 50, 120, 40, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            ShowWindow(hidden, SW_HIDE)
            return [main, group, button, Stage.child("STATIC", "Relatório de vendas", of: group), Stage.child("EDIT", "nota", of: group)]
        }
        let button = try #require(try seen(stage.made[0]).first { $0.title == "Excluir" })
        let piece = try #require(await reader.surroundings(of: button))
        #expect(!piece.truncated && piece.elements.first?.role == .window)
        #expect(piece.elements.first?.title == "Pedidos")
        #expect(piece.elements.contains { $0.title == "Relatório de vendas" })
        #expect(!piece.elements.contains { $0.title == "não se vê" })
        #expect(piece.elements.first { $0.id == button.id }?.title == "Excluir", "the control keeps its number")
        #expect(piece.elements.count == Set(piece.elements.map(\.id)).count)
        // Nothing is known of what is gone.
        SendMessageW(stage.made[2], UINT(WM_CLOSE), 0, 0)
        #expect(await reader.surroundings(of: button) == nil)
        #expect(await reader.textFields(around: button) == nil)
    }

    @Test func onlyALinkHasAnAddress() async throws {
        let stage = Stage {
            let main = Stage.top()
            return [main, Stage.child("BUTTON", "https://exemplo.com/enviar", of: main)]
        }
        var button = try #require(try seen(stage.made[0]).first { $0.role == .button })
        #expect(await reader.address(of: button) == nil)
        (button.role, button.rawRole) = (.link, "AXLink")
        #expect(await reader.address(of: button) == nil)
    }

    // MARK: Everything, a part at a time

    /// The end of a long page was never read, and an order hidden there was not found.
    @Test func aLongWindowIsReadToTheEndInParts() throws {
        let stage = Stage {
            let main = Stage.top("Página comprida")
            for number in 1...150 {
                let text = Stage.child("STATIC", "Parágrafo \(number)", of: main)
                SetWindowPos(text, nil, 0, Int32(number) * 60, 200, 40, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            }
            return [main]
        }
        struct Part: Decodable {
            struct Element: Decodable { var name: String, parent: Int? }
            var truncated: Bool, elements: [Element]
        }
        let sweep = try #require(versailles_uia_sweep_start([UInt(bitPattern: stage.made[0])], 1))
        defer { versailles_uia_sweep_end(sweep) }
        var names: [String] = [], parts = 0
        while true {
            let text = try #require(versailles_uia_sweep_next(sweep, 40, 60_000))
            defer { versailles_uia_free(text) }
            let part = try JSONDecoder().decode(Part.self, from: Data(String(cString: text).utf8))
            #expect(part.elements.count <= 40)
            #expect(part.elements.allSatisfy { ($0.parent ?? -1) < names.count + part.elements.count })
            names += part.elements.map(\.name)
            parts += 1
            guard part.truncated, !part.elements.isEmpty else { break }
        }
        #expect(parts > 3)
        #expect(names.first == "Página comprida")
        #expect((1...150).allSatisfy { number in names.count { $0 == "Parágrafo \(number)" } == 1 })
    }

    // MARK: What a reading says of each

    @Test func addressesAreNotReadAsTextAndAFixedFieldIsOne() throws {
        func element(_ role: String, _ more: String) -> String {
            """
            {"id":"1,\(role)","name":"Ver","role":"\(role)","rect":[0,0,90,20],"enabled":true,"focusable":false,"focused":false,"offscreen":false,"password":false,
            "depth":0,"parent":null,"pid":9,"class_name":"","framework":"","automation_id":"","web":false,"dialog":false,"scrolls":false,"multiline":false,\(more)}
            """
        }
        let json = """
        {"truncated":false,"offscreen_left_out":false,"focused_id":null,"elements":[
        \(element("Hyperlink", #""value":"https://exemplo.com/?chave=1""#)),
        \(element("Edit", #""value":"12 KB","read_only":true"#)),
        \(element("Group", #""value":"um\r\ndois""#)),
        \(element("Group", #""value":"um rascunho","takes_text":true"#))]}
        """
        let read = WindowsAccessibilityReader.elements(ofReading: json, app: Self.app)
        #expect(read.map(\.value) == [nil, "12 KB", "um\ndois", "um rascunho"])
        #expect(read.map(\.role) == [.link, .staticText, .group, .textArea])
    }

    @Test func eachWindowHasANumberOfItsOwn() async throws {
        var pid: DWORD = 0
        // The one that is always there on a desktop. Without a desktop there is nothing to read.
        guard let desktop = GetShellWindow(), GetWindowThreadProcessId(desktop, &pid) != 0 else { return }
        let shell = AppRef(bundleID: nil, name: "shell", pid: Int32(pid))
        let one = try await reader.snapshot(AccessibilityQuery(shortCheckOf: shell)), other = try await reader.snapshot(AccessibilityQuery(shortCheckOf: shell))
        #expect(one.windowIdentity != nil && one.windowIdentity == other.windowIdentity)
    }

    // MARK: What is over what

    private func window(_ handle: UInt, pid: Int32, x: Double, kind: String = "", owner: UInt? = nil, enabled: Bool = true) -> TopLevelWindow {
        var window = TopLevelWindow(handle: handle, pid: pid, frame: Rect(x: x, y: 0, width: 100, height: 100), className: kind, owner: owner)
        window.isEnabled = enabled
        return window
    }

    @Test func onlyWhatTakesTheMouseIsOverAWindow() {
        let calculator = window(1, pid: 20, x: 50), veil = window(2, pid: 30, x: 0), far = window(3, pid: 40, x: 500), home = window(4, pid: 10, x: 0)
        let behind = window(5, pid: 50, x: 0)
        // The mouse goes through the veil, to what is behind it.
        let cover = WindowChoice.cover(over: home, in: [calculator, veil, far, home, behind], mouseTarget: { $0.x < 60 ? 4 : 1 }) {
            AppRef(bundleID: nil, name: "app", pid: $0.pid)
        }
        #expect(cover.home == home.frame)
        #expect(cover.windows == [WindowCover.Window(frame: calculator.frame, app: AppRef(bundleID: nil, name: "app", pid: 20))])
        #expect(WindowChoice.cover(over: home, in: [home, calculator], mouseTarget: { _ in 4 }) { _ in nil }.windows.isEmpty)
    }

    @Test func aDialogOfTheProgramAsksForAnAnswerAndItsPaletteDoesNot() {
        func asks(_ over: TopLevelWindow, homeEnabled: Bool) -> [Bool] {
            WindowChoice.cover(over: window(4, pid: 10, x: 0, enabled: homeEnabled), in: [over, window(4, pid: 10, x: 0, enabled: homeEnabled)], mouseTarget: { _ in nil }) {
                AppRef(bundleID: nil, name: "app", pid: $0.pid)
            }.windows.map(\.asksForAnAnswer)
        }
        #expect(asks(window(1, pid: 10, x: 0, kind: "#32770"), homeEnabled: true) == [true])
        #expect(asks(window(1, pid: 10, x: 0, owner: 4), homeEnabled: false) == [true])
        #expect(asks(window(1, pid: 10, x: 0, owner: 4), homeEnabled: true) == [false])
        #expect(asks(window(1, pid: 11, x: 0), homeEnabled: true) == [false])
    }
}
