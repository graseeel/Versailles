import CWinNative
import CWinUIA
import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// The window of that class of this process: the person may have their own Versailles open.
func ownWindow(_ name: String) -> HWND? {
    var window: HWND?, pid: DWORD = 0
    while true {
        window = name.withCString(encodedAs: UTF16.self) { FindWindowExW(nil, window, $0, nil) }
        guard let window else { return nil }
        GetWindowThreadProcessId(window, &pid)
        if pid == GetCurrentProcessId() { return window }
    }
}

/// Settings, opened beyond every screen and never active: nothing of it reaches the person's desktop.
final class HiddenSettings: @unchecked Sendable {
    let host = WindowsUIHost()
    private let lock = NSLock()
    private var changes: [String] = []

    init(_ page: [SettingsLine], _ section: SettingsSection? = nil) {
        host.onAction = { [weak self] action in
            switch action {
            case let .settingsChanged(change): self?.note(change.replacingOccurrences(of: "\t", with: "="))
            case .hotkeyPressed: self?.note("hotkey")
            default: break
            }
        }
        open(page, section)
    }

    private func note(_ change: String) { lock.withLock { changes.append(change) } }

    func open(_ page: [SettingsLine], _ section: SettingsSection? = nil) {
        host.openSettings(SettingsLine.encode(page), section: section, hidden: true)
        settle()
    }

    func update(_ page: [SettingsLine]) {
        host.updateSettings(SettingsLine.encode(page))
        settle()
    }

    /// Everything asked of the window's thread is done. An answer that gave up took its whole second: ask again.
    func settle() {
        while ContinuousClock().measure({ _ = host.invocationGivesWay() }) >= .seconds(1) {}
    }

    /// What the window told since the last time, `id=value` each, and `hotkey`. A click gives the focus, and with it the window is the
    /// active one of its own thread: not what these tests ask about.
    func heard() -> [String] {
        lock.withLock { defer { changes = [] }; return changes }.filter { $0 != "window.activated=" }
    }

    var window: HWND? { ownWindow("VersaillesSettingsWindow") }

    /// The controls of the page, from top to bottom.
    func controls(_ kind: String) -> [HWND] {
        children("VersaillesSettingsPage", of: window).first.map { children(kind, of: $0) } ?? []
    }

    /// The names of the sections.
    var tabs: [HWND] { children("BUTTON", of: window) }

    private func children(_ kind: String, of parent: HWND?) -> [HWND] {
        var found: [HWND] = []
        while let next = kind.withCString(encodedAs: UTF16.self, { FindWindowExW(parent, found.last, $0, nil) }) { found.append(next) }
        return found
    }

    func text(_ control: HWND) -> String {
        var text = [WCHAR](repeating: 0, count: 1000)
        SendMessageW(control, UINT(WM_GETTEXT), WPARAM(text.count), text.withUnsafeMutableBufferPointer { LPARAM(Int(bitPattern: $0.baseAddress)) })
        return String(decoding: text.prefix { $0 != 0 }, as: UTF16.self)
    }

    func button(_ title: String) throws -> HWND { try #require(controls("BUTTON").first { text($0) == title }, "\(title)") }
    func click(_ title: String) throws { SendMessageW(try button(title), UINT(BM_CLICK), 0, 0) }

    /// Types over what the field has, without leaving it.
    func type(_ words: String, in field: HWND) {
        SendMessageW(field, UINT(EM_SETSEL), 0, -1)
        _ = words.withCString(encodedAs: UTF16.self) { SendMessageW(field, UINT(EM_REPLACESEL), 0, LPARAM(Int(bitPattern: $0))) }
    }
    func leave(_ field: HWND) { SendMessageW(field, UINT(WM_KILLFOCUS), 0, 0) }

    /// Clicks in a field.
    func enter(_ field: HWND) { for message in [WM_LBUTTONDOWN, WM_LBUTTONUP] { SendMessageW(field, UINT(message), 0, 0) } }

    /// A key of the keyboard, where the focus is.
    func press(_ key: Int32, letGo: Bool = false) {
        PostMessageW(focused, UINT(letGo ? WM_KEYUP : WM_KEYDOWN), WPARAM(key), letGo ? 0xC000_0001 : 1)
        settle()
    }

    /// Opens a list. Windows brings what drops down into the screen, so it is one nobody sees.
    func drop(_ list: HWND) {
        var parts = COMBOBOXINFO()
        parts.cbSize = DWORD(MemoryLayout<COMBOBOXINFO>.size)
        GetComboBoxInfo(list, &parts)
        SetWindowLongW(parts.hwndList, GWL_EXSTYLE, WS_EX_LAYERED | WS_EX_TOOLWINDOW)
        SetLayeredWindowAttributes(parts.hwndList, 0, 0, DWORD(LWA_ALPHA))
        SendMessageW(list, UINT(CB_SHOWDROPDOWN), 1, 0)
    }

    var focused: HWND? {
        var thread = GUITHREADINFO()
        thread.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        GetGUIThreadInfo(GetWindowThreadProcessId(window, nil), &thread)
        return thread.hwndFocus
    }

    /// What a screen reader finds: kind, name, what it says besides, value.
    func read() throws -> [String] {
        let json = try #require(versailles_uia_snapshot_for_window(UInt(bitPattern: window), 1000, 0, 20, 0, 1))
        defer { versailles_uia_free(json) }
        let root = try #require(try JSONSerialization.jsonObject(with: Data(String(cString: json).utf8)) as? [String: Any])
        return try #require(root["elements"] as? [[String: Any]]).map { element in
            let state = (element["toggle"] as? Int).map { $0 == 1 ? "on" : "off" } ?? (element["selected"] as? Bool).map { $0 ? "chosen" : "" }
            let name = (element["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "?"
            let off = element["enabled"] as? Bool == false ? "disabled" : nil
            return [element["role"], name, element["help"], element["value"], state, off].compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " | ")
        }
    }
}

private func sample(typed: Bool = false, on: Bool = true, status: String = "Tudo certo", more: Bool = false) -> [SettingsLine] {
    [
        .window(title: "Janela de teste"),
        .page(.providers, title: "Primeira"),
        .group("Um grupo"),
        .row("Uma escolha"), .list("list", value: "b", width: 200, [.init(value: "a", title: "Letra A"), .init(value: "b", title: "Letra B")]),
        .row("Um texto", "Explica o texto"), .text("text", value: "antes", width: 200),
        .row("Um segredo"), .secret("secret", typed: typed, hint: "Já existe"),
        .row("Um interruptor", "Explica o interruptor"), .toggle("switch", on),
        .row("Um estado"), .status(.ok, status), .button("button", "Fazer", .main),
    ] + (more ? [.row("Mais uma"), .toggle("more", false)] : []) + [
        .page(.actions, title: "Segunda"),
        .option("option", value: "x", on: true, title: "Letra X", detail: "Explica X"),
        .option("option", value: "y", on: false, title: "Letra Y", detail: "", badge: "Padrão"),
    ]
}

/// The windows that changed what a screen reader is to say by itself. What Windows calls has no room to say for whom.
private nonisolated(unsafe) var announced: [HWND?] = []

@Suite struct SettingsLineTests {
    @Test func whatWouldEndAFieldBecomesASpace() {
        #expect(SettingsLine.encode([.row("a\tb", "c\r\nd\u{2028}e\0f"), .text("id", value: "g\nh", width: 9)]) == "row\ta b\tc d e f\ntext\tid\tg h\t9\t")
        #expect(SettingsLine.encode([.list("id", value: "b", width: 9, [.init(value: "a", title: "A")])]) == "list\tid\tb\t9\nitem\ta\tA")
    }
}

extension WindowsPillTests {
    @Test func aScreenReaderFindsWhatIsOnThePage() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        let first = try settings.read()
        #expect(first.filter { ["RadioButton", "ComboBox", "Edit", "CheckBox"].contains($0.prefix { $0 != " " }) } == [
            "RadioButton | Primeira | chosen", "RadioButton | Segunda",
            "ComboBox | Uma escolha | Letra B",
            "Edit | Um texto | Explica o texto | antes",
            "Edit | Um segredo | Já existe",
            "CheckBox | Um interruptor | Explica o interruptor | on",
        ])
        #expect(first.contains("Button | Fazer | Um estado"), "a button says whose it is")
        #expect(first.contains("Text | Tudo certo"))
        settings.open(sample(), .actions)
        #expect(try settings.read().filter { $0.hasPrefix("RadioButton") } == [
            "RadioButton | Primeira", "RadioButton | Segunda | chosen",
            "RadioButton | Letra X | Explica X | chosen", "RadioButton | Letra Y | Padrão",
        ])
    }

    /// In whichever window, in front or not: the key typed in Settings is one.
    @Test func aPictureOfTheScreenHidesPasswordFields() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        let fields = settings.controls("EDIT").map { field in
            var frame = RECT()
            GetWindowRect(field, &frame)
            return Rect(x: Double(frame.left), y: Double(frame.top), width: Double(frame.right - frame.left), height: Double(frame.bottom - frame.top))
        }
        try #require(fields.count == 2)
        let hidden = hiddenRects()
        #expect(!hidden.contains(fields[0]))
        #expect(hidden.contains(fields[1]))
    }

    @Test func tabGoesOverThePageAndComesBack() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        var stop = GetNextDlgTabItem(settings.window, nil, false), order: [String] = []
        for _ in 0..<7 {
            order.append(settings.text(try #require(stop)))
            stop = GetNextDlgTabItem(settings.window, stop, false)
        }
        #expect(order == ["Primeira", "Letra B", "antes", "", "Um interruptor", "Fazer", "Primeira"])
    }

    @Test func theArrowsGoToTheNextSectionAndTheNextOption() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        settings.enter(settings.tabs[0])
        settings.press(VK_RIGHT)
        #expect(settings.focused == settings.tabs[1])
        settings.press(VK_TAB)
        settings.press(VK_DOWN)
        #expect(try settings.focused == settings.button("Letra Y"))
        #expect(settings.heard() == ["option=y"])
    }

    @Test func leavingAPageWithALevelBarTellsTheApp() throws {
        let pages: [SettingsLine] = [
            .page(.voice, title: "Voz"),
            .row("Microfone", "Nível"), .level, .button("voice.micTest", "Testar"),
            .page(.general, title: "Geral"),
            .row("Versailles"), .status(.plain, "Ok"),
        ]
        let settings = HiddenSettings(pages, .voice)
        defer { settings.host.stop() }
        settings.enter(settings.tabs[0])
        settings.press(VK_RIGHT)
        #expect(settings.focused == settings.tabs[1])
        #expect(settings.heard() == ["window.section=general"])
    }

    /// The result of a test comes by itself, with the focus elsewhere.
    @Test func aNewStateIsSaidToAScreenReaderOnce() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        let hook = SetWinEventHook(DWORD(EVENT_OBJECT_LIVEREGIONCHANGED), DWORD(EVENT_OBJECT_LIVEREGIONCHANGED), nil,
                                   { _, _, window, _, _, _, _ in announced.append(window) }, GetCurrentProcessId(), 0, DWORD(WINEVENT_OUTOFCONTEXT))
        defer { UnhookWinEvent(hook) }
        func said() -> [String] {
            var message = MSG()
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {} // Windows calls the hook in here
            defer { announced = [] }
            return announced.compactMap { $0.map(settings.text) }
        }
        settings.update(sample(status: "Falta espaço"))
        #expect(said() == ["Falta espaço"])
        settings.update(sample(on: false, status: "Falta espaço"))
        settings.update(sample(status: "Falta espaço", more: true))
        #expect(said().isEmpty)
    }

    @Test func theKeysPressedWhileRecordingAreTheAnswer() throws {
        let settings = HiddenSettings([.page(.shortcut, title: "Atalho"), .row("Trocar"), .recorder("record", "Gravar", recording: "Pressione")])
        defer { settings.host.stop() }
        let button = try settings.button("Gravar")
        func begin() {
            settings.enter(button)
            #expect(settings.heard() == ["record="] && settings.text(button) == "Pressione")
        }
        func isOver() -> Bool { settings.text(button) == "Gravar" }
        for (keys, told) in [([VK_CONTROL, VK_MENU, 0x4A], "record=3,74"), ([VK_TAB], "record=0,9")] {
            begin()
            for key in keys { settings.press(key) }
            #expect(settings.heard() == [told] && isOver() && settings.focused == button)
        }
        begin()
        for letGo in [false, true] { for key in [VK_CONTROL, VK_SHIFT] { settings.press(key, letGo: letGo) } }
        #expect(settings.heard() == ["record=6,0"] && isOver(), "the other key went to the program that has the combination")
        begin()
        settings.press(VK_ESCAPE)
        #expect(settings.heard().isEmpty && isOver(), "Esc gives up")
        begin()
        settings.enter(settings.tabs[0])
        #expect(settings.heard().isEmpty && isOver(), "and so does leaving")
    }

    @Test func aCombinationWithAnOwnerIsNotRecordedAsAMereModifierChord() throws {
        let settings = HiddenSettings([.page(.shortcut, title: "Atalho"), .row("Trocar"), .recorder("record", "Gravar", recording: "Pressione")])
        defer { settings.host.stop() }
        let button = try settings.button("Gravar")
        func key(_ vk: Int32, scan: LPARAM, up: Bool) {
            PostMessageW(settings.focused, UINT(up ? WM_KEYUP : WM_KEYDOWN), WPARAM(vk), scan << 16 | (up ? 0xC000_0001 : 1))
            settings.settle()
        }
        settings.enter(button)
        // A real chord keeps its physical mask.
        key(VK_CONTROL, scan: 0x1D, up: false)
        key(VK_SHIFT, scan: 0x2A, up: false)
        key(VK_SHIFT, scan: 0x2A, up: true)
        key(VK_CONTROL, scan: 0x1D, up: true)
        #expect(settings.heard() == ["record=", "record=6,0,17"], "Ctrl+Shift is a physical chord")

        // Another program consumed Space: only its release reaches the recorder. It must not become Ctrl+Shift alone.
        settings.enter(button)
        key(VK_CONTROL, scan: 0x1D, up: false)
        key(VK_SHIFT, scan: 0x2A, up: false)
        key(VK_SPACE, scan: 0x39, up: true)
        key(VK_SHIFT, scan: 0x2A, up: true)
        key(VK_CONTROL, scan: 0x1D, up: true)
        #expect(settings.heard().last == "record=6,0", "a combination with an owner says it has one, not a modifier chord")

        // Releasing Enter right after activating the recorder by keyboard must not poison a subsequent modifier chord.
        settings.enter(button)
        key(VK_RETURN, scan: 0x1C, up: true)
        key(VK_CONTROL, scan: 0x1D, up: false)
        key(VK_MENU, scan: 0x38, up: false)
        key(VK_MENU, scan: 0x38, up: true)
        key(VK_CONTROL, scan: 0x1D, up: true)
        #expect(settings.heard().last == "record=3,0,5", "Ctrl+Alt stays a physical chord after an unrelated Enter release")

        // If modifiers are released while the stolen ordinary key is still physically down, it must still say taken.
        var f23Down = INPUT()
        f23Down.type = DWORD(INPUT_KEYBOARD)
        f23Down.ki.wVk = WORD(VK_F23)
        var f23Up = f23Down
        f23Up.ki.dwFlags = DWORD(KEYEVENTF_KEYUP)
        defer { _ = SendInput(1, &f23Up, Int32(MemoryLayout<INPUT>.size)) }
        settings.enter(button)
        key(VK_CONTROL, scan: 0x1D, up: false)
        key(VK_MENU, scan: 0x38, up: false)
        #expect(SendInput(1, &f23Down, Int32(MemoryLayout<INPUT>.size)) == 1)
        for _ in 0..<20 where GetAsyncKeyState(VK_F23) >= 0 { Thread.sleep(forTimeInterval: 0.005) }
        #expect(GetAsyncKeyState(VK_F23) < 0)
        key(VK_MENU, scan: 0x38, up: true)
        key(VK_CONTROL, scan: 0x1D, up: true)
        _ = SendInput(1, &f23Up, Int32(MemoryLayout<INPUT>.size))
        let recorded = try #require(settings.heard().last)
        #expect(recorded == "record=3,0", "modifiers released while an owned key is still down must not become Ctrl+Alt alone")
        #expect(WindowsShortcut(String(recorded.dropFirst("record=".count)))?.refusal() == .taken)
    }

    @Test func eachThingDoneIsToldOnce() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        #expect(settings.heard().isEmpty)
        try settings.click("Um interruptor")
        #expect(settings.heard() == ["switch=0"])
        SendMessageW(settings.controls("COMBOBOX")[0], UINT(WM_KEYDOWN), WPARAM(VK_UP), 1)
        #expect(settings.heard() == ["list=a"])
        let field = try #require(settings.controls("EDIT").first)
        settings.type("depois", in: field)
        #expect(settings.heard().isEmpty, "not while it is typed")
        settings.leave(field)
        settings.leave(field)
        #expect(settings.heard() == ["text=depois"])
        try settings.click("Fazer")
        #expect(settings.heard() == ["button="])
        settings.open(sample(), .actions)
        try settings.click("Letra X")
        #expect(settings.heard().isEmpty, "it already was")
        try settings.click("Letra Y")
        #expect(settings.heard() == ["option=y"])
        settings.update(sample(on: false))
        #expect(settings.heard().isEmpty, "what the program changes is not the person's")
    }

    @Test func anUpdateLeavesWhatIsBeingTyped() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        func fields() -> [String] { settings.controls("EDIT").map(settings.text) }
        settings.type("depois", in: settings.controls("EDIT")[0])
        settings.type("chave inventada", in: settings.controls("EDIT")[1])
        settings.update(sample(status: "Outro"))
        #expect(fields() == ["depois", "chave inventada"])
        settings.update(sample(more: true))
        #expect(fields() == ["depois", "chave inventada"], "the page was made again")
        #expect(settings.heard().isEmpty)
        settings.controls("EDIT").forEach(settings.leave)
        #expect(settings.heard() == ["text=depois", "secret=chave inventada"])
        settings.update(sample(typed: true))
        #expect(fields() == ["antes", "chave inventada"], "heard and not saved")
        settings.update(sample())
        #expect(fields() == ["antes", ""], "saved: it does not stay in the window")
    }

    /// A download that ends while a field is being filled in makes the page again.
    @Test func theFocusAndTheCaretStayWhereTheyWere() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        settings.enter(settings.controls("EDIT")[0])
        for (typed, more) in [(false, true), (true, false)] {
            if typed { settings.type("depois", in: settings.controls("EDIT")[0]) }
            SendMessageW(settings.focused, UINT(EM_SETSEL), 2, 4)
            settings.update(sample(more: more))
            #expect(settings.focused == settings.controls("EDIT")[0])
            #expect(SendMessageW(settings.focused, UINT(EM_GETSEL), 0, 0) == 4 << 16 | 2, "typed: \(typed)")
        }
        #expect(settings.text(settings.controls("EDIT")[0]) == "depois")
        #expect(settings.heard().isEmpty)
    }

    /// "Baixar" becomes "Cancelar" in the same row, and the keyboard goes on from there.
    @Test func theFocusGoesToTheButtonThatTookThePlace() throws {
        func page(_ id: String, _ title: String) -> [SettingsLine] {
            [.page(.voice, title: "Voz"), .row("Um modelo"), .button(id, title), .row("Outro modelo"), .button("other", "Outro")]
        }
        let settings = HiddenSettings(page("get", "Baixar"))
        defer { settings.host.stop() }
        settings.enter(try settings.button("Baixar"))
        settings.update(page("cancel", "Cancelar"))
        #expect(try settings.focused == settings.button("Cancelar"))
    }

    /// Clicking away from a field can add a line that says why it was refused, while the button of the mouse is still down.
    @Test func aClickIsNotLostWhenThePageChangesUnderIt() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        SendMessageW(try settings.button("Um interruptor"), UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0)
        settings.update(sample(more: true))
        SendMessageW(try settings.button("Um interruptor"), UINT(WM_LBUTTONUP), 0, 0)
        settings.settle()
        #expect(settings.heard() == ["switch=0"])
        #expect(throws: Never.self) { try settings.button("Mais uma") }
    }

    /// A download that ends does not close a list in the hand of the person.
    @Test func anOpenListWaitsForTheChoice() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        let list = settings.controls("COMBOBOX")[0]
        func press(_ keys: Int32...) { for key in keys { SendMessageW(list, UINT(WM_KEYDOWN), WPARAM(key), 1) } }
        settings.drop(list)
        press(VK_UP, VK_ESCAPE)
        #expect(settings.heard().isEmpty && settings.text(list) == "Letra B", "Esc gives up")
        settings.drop(list)
        settings.update(sample(more: true))
        #expect(settings.controls("COMBOBOX") == [list] && SendMessageW(list, UINT(CB_GETDROPPEDSTATE), 0, 0) != 0)
        press(VK_UP, VK_RETURN)
        settings.settle()
        #expect(settings.heard() == ["list=a"])
        #expect(throws: Never.self) { try settings.button("Mais uma") }
    }

    /// The hint is of an empty field, also when it is the program that fills it in or empties it.
    @Test func theHintGoesWhenAValueArrivesAndComesBackAfterSaving() throws {
        func page(_ value: String, typed: Bool = false) -> [SettingsLine] {
            [.page(.providers, title: "Primeira"), .row("Um texto"), .text("text", value: value, width: 200, hint: "Padrão"),
             .row("Um segredo"), .secret("secret", typed: typed, hint: "Já existe")]
        }
        func picture(_ field: HWND) -> [COLORREF] {
            let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, 120, 20)
            defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
            SelectObject(dc, bitmap)
            SendMessageW(field, UINT(WM_PRINTCLIENT), WPARAM(UInt(bitPattern: dc)), LPARAM(PRF_CLIENT | PRF_ERASEBKGND))
            return (0..<2400).map { GetPixel(dc, $0 % 120, $0 / 120) }
        }
        let settings = HiddenSettings(page(""))
        defer { settings.host.stop() }
        let fields = settings.controls("EDIT"), empty = fields.map(picture)
        #expect(Set(empty[0]).count > 1 && empty[0] != empty[1], "each shows its hint")
        settings.update(page("antes"))
        let arrived = picture(fields[0])
        settings.type("antes", in: fields[0])
        #expect(arrived == picture(fields[0]), "nothing is drawn over the value")
        settings.type("chave inventada", in: fields[1])
        settings.leave(fields[1])
        settings.update(page("antes", typed: true))
        settings.update(page(""))
        #expect(fields.map(picture) == empty)
    }

    /// Windows also asks a field to paint itself when only a strip of it, or nothing at all, changed.
    @Test func theHintIsNotWrittenOverItself() throws {
        let settings = HiddenSettings([.page(.providers, title: "Primeira"), .row("Um texto"), .text("text", value: "", width: 200, hint: "Padrão")])
        defer { settings.host.stop() }
        let window = try #require(settings.window), field = settings.controls("EDIT")[0]
        var frame = RECT(), place = RECT()
        GetWindowRect(window, &frame)
        GetWindowRect(field, &place)
        let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, frame.right - frame.left, frame.bottom - frame.top)
        defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
        SelectObject(dc, bitmap)
        func greens(_ x: LONG, _ y: LONG) -> [Int] { (0..<1440).map { Int(GetPixel(dc, x + LONG($0 % 80), y + LONG($0 / 80)) >> 8 & 0xFF) } }
        func ink(_ greens: [Int]) -> Int { greens.map { abs($0 - greens[0]) }.reduce(0, +) }
        SendMessageW(field, UINT(WM_PRINT), WPARAM(UInt(bitPattern: dc)), LPARAM(PRF_CLIENT | PRF_ERASEBKGND))
        let once = greens(0, 0)
        let shown = (0..<10).map { _ in
            DwmFlush()
            PrintWindow(window, dc, UINT(PW_RENDERFULLCONTENT))
            return greens(place.left - frame.left, place.top - frame.top)
        }
        // A picture may come before the hint is there, so the one with the most ink counts. Windows may round a color by one.
        let most = try #require(shown.max { ink($0) < ink($1) })
        #expect(ink(once) > 0 && zip(once, most).allSatisfy { abs($0 - $1) <= 2 }, "\(ink(once)) and \(shown.map(ink))")
    }

    @Test func changingThePageCountRebuildsTabsWithoutLosingTheWindow() throws {
        let allPages: [SettingsLine] = [
            .window(title: "Configurações"),
            .page(.providers, title: "Provedores"),
            .row("Provedor"), .button("provider", "Abrir"),
            .page(.privacy, title: "Privacidade"),
            .row("Registro"), .toggle("privacy.log", true),
        ]
        let reportPage: [SettingsLine] = [
            .window(title: "Relatar falha"),
            .page(.privacy, title: "Relatar falha"),
            .row("O que aconteceu?"),
            .paragraph("report.comment", value: "", lines: 3),
            .preview("Prévia", lines: 4),
        ]
        let settings = HiddenSettings(allPages, .privacy)
        defer { settings.host.stop() }
        #expect(settings.tabs.count == 2)

        settings.open(reportPage, .privacy)

        #expect(settings.tabs.count == 1)
        #expect(settings.text(try #require(settings.tabs.first)) == "Relatar falha")
        #expect(settings.controls("EDIT").count == 2)
        #expect(settings.text(settings.controls("EDIT")[1]) == "Prévia")
        #expect(try !settings.read().contains { $0.contains(" | ?") })

        settings.update(allPages)

        #expect(settings.tabs.map(settings.text) == ["Provedores", "Privacidade"])
        #expect(SendMessageW(settings.tabs[1], UINT(BM_GETCHECK), 0, 0) == BST_CHECKED)
        #expect(SendMessageW(try settings.button("Registro"), UINT(BM_GETCHECK), 0, 0) == BST_CHECKED)

        settings.open(reportPage, .privacy)
        settings.open(allPages, .privacy)

        #expect(settings.tabs.map(settings.text) == ["Provedores", "Privacidade"])
        #expect(SendMessageW(settings.tabs[1], UINT(BM_GETCHECK), 0, 0) == BST_CHECKED)
        #expect(SendMessageW(try settings.button("Registro"), UINT(BM_GETCHECK), 0, 0) == BST_CHECKED)
    }

    @Test func nothingTypedIsLostByOpeningAgainOrClosing() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        settings.type("depois", in: settings.controls("EDIT")[0])
        settings.open(sample())
        #expect(settings.text(settings.controls("EDIT")[0]) == "depois", "it was open: this is not starting over")
        SendMessageW(settings.window, UINT(WM_SETTINGCHANGE), 0, 0)
        #expect(settings.text(settings.controls("EDIT")[0]) == "depois", "nor is Windows going dark at night")
        #expect(settings.heard().isEmpty)
        SendMessageW(settings.window, UINT(WM_CLOSE), 0, 0)
        #expect(settings.heard() == ["text=depois", "window.closed="])
    }

    @Test func enterDoesWhatTheButtonDoesAndEscNothing() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        let field = settings.controls("EDIT")[0]
        settings.enter(field)
        settings.type("depois", in: field)
        settings.press(VK_ESCAPE)
        #expect(settings.window != nil && settings.text(field) == "depois")
        #expect(settings.heard().isEmpty)
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["text=depois", "button="])
    }

    @Test func aLongPageGoesWithTheWheelAndTheFocus() throws {
        let page = sample().prefix(5) + (1...20).flatMap { [SettingsLine.row("Linha \($0)"), .toggle("t\($0)", false)] }
        let settings = HiddenSettings(Array(page))
        defer { settings.host.stop() }
        func place(_ control: HWND) -> RECT {
            var r = RECT()
            GetWindowRect(control, &r)
            return r
        }
        let list = settings.controls("COMBOBOX")[0], window = place(try #require(settings.window)), before = place(list).top
        SendMessageW(list, UINT(WM_MOUSEWHEEL), WPARAM(bitPattern: -120 << 16), 0)
        #expect(place(list).top < before)
        #expect(settings.text(list) == "Letra B" && settings.heard().isEmpty, "a choice is not changed by scrolling over it")
        #expect(place(try settings.button("Linha 20")).bottom > window.bottom)
        try settings.click("Linha 20")
        #expect(place(try settings.button("Linha 20")).bottom < window.bottom)
        let edge = UInt32(UInt16(bitPattern: Int16(window.right - 4))) | UInt32(UInt16(bitPattern: Int16(window.bottom - 50))) << 16
        #expect(SendMessageW(GetParent(list), UINT(WM_NCHITTEST), 0, LPARAM(edge)) == HTVSCROLL, "and with the mouse, at the edge")
    }

    @Test func itFollowsTheScaleWhileOpen() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        func width() -> LONG {
            var r = RECT()
            GetWindowRect(settings.controls("EDIT")[0], &r)
            return r.right - r.left
        }
        settings.type("depois", in: settings.controls("EDIT")[0])
        let before = Int(width()) * 96 / Int(GetDpiForWindow(settings.window))
        for scale in [96, 144, 192, 96] {
            var there = RECT(left: -9000, top: -9000, right: -9000 + LONG(860 * scale / 96), bottom: -9000 + LONG(680 * scale / 96))
            _ = withUnsafeMutablePointer(to: &there) { SendMessageW(settings.window, UINT(WM_DPICHANGED), WPARAM(scale << 16 | scale), LPARAM(Int(bitPattern: $0))) }
            #expect(abs(Int(width()) - before * scale / 96) <= 2, "\(width()) at \(scale)")
        }
        #expect(settings.text(settings.controls("EDIT")[0]) == "depois")
    }

    /// Whatever Windows uses, the bar is dark or light as chosen, at once.
    @Test func theBarFollowsTheChosenTheme() throws {
        let host = WindowsUIHost()
        defer { host.stop() }
        func brightness(_ theme: PillTheme) throws -> Int {
            host.setTheme(theme)
            host.overlayAnswer("Paris", isComplete: true)
            _ = host.invocationGivesWay()
            let window = try #require(ownWindow("VersaillesPill"))
            SetWindowDisplayAffinity(window, DWORD(WDA_NONE)) // it leaves itself out of every picture of the screen
            var r = RECT()
            GetWindowRect(window, &r)
            let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, r.right - r.left, r.bottom - r.top)
            defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
            SelectObject(dc, bitmap)
            #expect(PrintWindow(window, dc, UINT(PW_RENDERFULLCONTENT)))
            var sum = 0
            for x in stride(from: (r.right - r.left) / 4, to: (r.right - r.left) * 3 / 4, by: 7) { sum += Int(GetPixel(dc, x, (r.bottom - r.top) / 2) & 0xFF) }
            return sum
        }
        let (dark, light) = (try brightness(.dark), try brightness(.light))
        #expect(light > dark)
    }

    @Test func closingLeavesNothingBehind() throws {
        let settings = HiddenSettings(sample())
        defer { settings.host.stop() }
        func objects() -> [Int] { [GR_GDIOBJECTS, GR_USEROBJECTS].map { Int(GetGuiResources(GetCurrentProcess(), DWORD($0))) } }
        func close() { SendMessageW(settings.window, UINT(WM_CLOSE), 0, 0) }
        close()
        let before = objects()
        for _ in 0..<20 {
            settings.open(sample())
            settings.open(sample(), .actions)
            close()
        }
        // Other suites draw too, so not zero: less than one for each time it opened.
        for (now, then) in zip(objects(), before) { #expect(now - then < 20) }
        #expect(settings.heard() == Array(repeating: "window.closed=", count: 21))
        settings.update(sample())
        #expect(settings.window == nil)
    }
}
