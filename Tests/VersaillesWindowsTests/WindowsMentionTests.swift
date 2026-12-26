import CWinNative
import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

private let apps = [
    InstalledApp(displayName: "Bloco de Notas", bundleID: "test.notepad", path: "C:\\Windows\\System32\\notepad.exe", alternateNames: ["Notepad"]),
    InstalledApp(displayName: "Calculadora", bundleID: "test.calc", path: "C:\\Windows\\System32\\calc.exe"),
    InstalledApp(displayName: "Paint", bundleID: "test.paint", path: "C:\\Windows\\System32\\mspaint.exe"),
]

@Suite("the @ list of the bar")
struct WindowsMentionPickerTests {
    private func picker(_ field: String) -> WindowsMentionPicker {
        var picker = WindowsMentionPicker()
        picker.typed(field, caret: field.utf16.count) { apps }
        return picker
    }

    @Test func whatFollowsTheAtNarrowsTheListAndATagTakesItsPlace() throws {
        var picker = picker("abre o @blo")
        #expect(picker.isOpen && picker.suggestions.map(\.displayName) == ["Bloco de Notas"])
        let first = picker.take()
        let taken = try #require(first)
        #expect(taken.text == "abre o @Bloco de Notas" && taken.caret == taken.text.utf16.count)
        #expect(!picker.isOpen)
        #expect(picker.mentions(in: taken.text + " e escreve oi") == [MentionedApplication(bundleID: "test.notepad", displayName: "Bloco de Notas")])
    }

    @Test func aTagTypedIntoIsATagNoLonger() {
        var picker = picker("@pai")
        let taken = picker.take()
        #expect(taken?.text == "@Paint")
        #expect(picker.mentions(in: "@Pain e mais").isEmpty)
        picker.typed("@Pain", caret: 5) { apps }
        #expect(picker.tags.isEmpty)
    }

    @Test func escapeClosesTheListOfThatAtOnly() {
        var picker = picker("abre @ca")
        let closed = picker.dismiss(), again = picker.dismiss()
        #expect(closed)
        #expect(!again, "nothing to close: the key is the bar's")
        picker.typed("abre @cal", caret: 9) { apps }
        #expect(!picker.isOpen)
        picker.typed("abre @cal e @pa", caret: 15) { apps }
        #expect(picker.isOpen && picker.suggestions.map(\.displayName) == ["Paint"])
    }

    @Test func theMarkedRowGoesRoundTheList() {
        var picker = picker("@")
        #expect(picker.suggestions.map(\.displayName) == ["Bloco de Notas", "Calculadora", "Paint"] && picker.selected == 0)
        picker.move(-1)
        #expect(picker.selected == 2)
        picker.move(1)
        picker.move(1)
        let taken = picker.take()
        #expect(taken?.text == "@Calculadora")
    }

    /// The caret may be anywhere, and a tag before it is one mark for the rule and a whole name in the field.
    @Test func aSecondTagInTheMiddleKeepsBothInOrder() throws {
        var picker = picker("@pai")
        let first = picker.take()
        #expect(first?.text == "@Paint")
        let field = "@Paint junta com @ca depois"
        picker.typed(field, caret: "@Paint junta com @ca".utf16.count) { apps }
        let second = picker.take()
        let taken = try #require(second)
        #expect(taken.text == "@Paint junta com @Calculadora depois")
        #expect(taken.caret == "@Paint junta com @Calculadora".utf16.count)
        #expect(picker.mentions(in: taken.text).map(\.bundleID) == ["test.paint", "test.calc"])
    }

    @Test func anAddressIsNotACall() {
        #expect(!picker("mande para ana@pai").isOpen)
        #expect(picker("abra @zzz").isOpen && picker("abra @zzz").suggestions.isEmpty, "the list says that nothing was found")
    }
}

/// The list and the field of the real bar.
private struct MentionBar {
    let host = WindowsUIHost(languages: ["pt-BR"])
    let bar: HWND, field: HWND
    private final class Sent: @unchecked Sendable {
        let lock = NSLock()
        var actions: [WindowsUIAction] = []
    }
    private let sent = Sent()

    init() async throws {
        host.offerMentions { apps }
        host.onAction = { [sent] action in sent.lock.withLock { sent.actions.append(action) } }
        host.showInvocation(focusVoice: false)
        let opened = try #require(ownWindow("VersaillesInvocationBar") as HWND?)
        for _ in 0..<100 where !IsWindowVisible(opened) { try await Task.sleep(for: .milliseconds(20)) }
        let typing = "EDIT".withCString(encodedAs: UTF16.self) { FindWindowExW(opened, nil, $0, nil) }
        bar = opened
        field = try #require(typing)
    }

    var actions: [WindowsUIAction] { sent.lock.withLock { sent.actions } }

    var text: String {
        var units = [WCHAR](repeating: 0, count: 512)
        let count = GetWindowTextW(field, &units, 512)
        return String(decoding: units.prefix(Int(count)), as: UTF16.self)
    }

    func type(_ words: String) {
        for unit in words.utf16 { SendMessageW(field, UINT(WM_CHAR), WPARAM(unit), 0) }
    }

    func press(_ key: Int32) { SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(key), 0) }

    /// What the list says it shows; nil once it is gone.
    func listed(_ isIt: (String?) -> Bool) async -> String? {
        var said: String?
        for _ in 0..<150 {
            said = nil
            if let list = ownWindow("VersaillesMentions"), IsWindowVisible(list) {
                var units = [WCHAR](repeating: 0, count: 512)
                let count = GetWindowTextW(list, &units, 512)
                said = String(decoding: units.prefix(Int(count)), as: UTF16.self)
            }
            if isIt(said) { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return said
    }

    func wait(_ isIt: () -> Bool) async {
        for _ in 0..<150 where !isIt() { try? await Task.sleep(for: .milliseconds(20)) }
    }
}

extension WindowsPillTests {
    @Test(.timeLimit(.minutes(1))) func anAtInTheBarListsAppsAndEnterTagsTheMarkedOne() async throws {
        let bar = try await MentionBar()
        defer { bar.host.stop() }
        bar.type("abre o @")
        let all = await bar.listed { $0?.contains("Paint") == true }
        #expect(all == "Aplicativos sugeridos: Bloco de Notas, Calculadora, Paint")
        var list = RECT(), over = RECT()
        let window = try #require(ownWindow("VersaillesMentions") as HWND?)
        GetWindowRect(window, &list)
        GetWindowRect(bar.bar, &over)
        #expect(list.top > over.top && list.left < over.left, "under the bar, the shadow wider than it")

        bar.press(VK_DOWN)
        bar.press(VK_RETURN)
        await bar.wait { bar.text == "abre o @Calculadora" }
        #expect(bar.text == "abre o @Calculadora")
        let gone = await bar.listed { $0 == nil }
        #expect(gone == nil)
        #expect(IsWindowVisible(bar.bar), "Enter chose from the list: nothing was sent")
        #expect(bar.host.mentions(in: bar.text).map(\.bundleID) == ["test.calc"])

        // The next Enter sends it, with what was tagged.
        bar.press(VK_RETURN)
        await bar.wait { bar.actions.contains(.invocationTextSubmitted("abre o @Calculadora")) }
        #expect(bar.actions.contains(.invocationTextSubmitted("abre o @Calculadora")))
        #expect(bar.host.mentions(in: "abre o @Calculadora").map(\.bundleID) == ["test.calc"])
    }

    @Test(.timeLimit(.minutes(1))) func aTagIsErasedWholeAndEscapeClosesTheListFirst() async throws {
        let bar = try await MentionBar()
        defer { bar.host.stop() }
        bar.type("veja @pai")
        _ = await bar.listed { $0?.contains("Paint") == true }
        bar.press(VK_TAB)
        await bar.wait { bar.text == "veja @Paint" }
        #expect(bar.text == "veja @Paint")
        _ = await bar.listed { $0 == nil }

        SendMessageW(bar.field, UINT(WM_CHAR), WPARAM(VK_BACK), 0)
        await bar.wait { bar.text == "veja " }
        #expect(bar.text == "veja ", "the whole name goes at once")
        #expect(bar.host.mentions(in: bar.text).isEmpty)

        bar.type("@zzz")
        let none = await bar.listed { $0?.contains("Nenhum") == true }
        #expect(none == "Aplicativos sugeridos: Nenhum aplicativo encontrado")
        bar.press(VK_ESCAPE)
        let closed = await bar.listed { $0 == nil }
        #expect(closed == nil && IsWindowVisible(bar.bar), "Esc closed the list and left the bar")
    }

    /// A click on a row tags it, and the bar keeps the keyboard.
    @Test(.timeLimit(.minutes(1))) func aClickOnARowTagsIt() async throws {
        let bar = try await MentionBar()
        defer { bar.host.stop() }
        bar.type("@")
        _ = await bar.listed { $0?.contains("Paint") == true }
        let list = try #require(ownWindow("VersaillesMentions"))
        let s = Int(GetDpiForWindow(bar.bar))
        // The third row: past the shadow, the header and two rows.
        let x = (30 + 60) * s / 96, y = (30 + 28 + 2 * 38 + 18) * s / 96
        SendMessageW(list, UINT(WM_LBUTTONDOWN), 1, LPARAM(y << 16 | x))
        await bar.wait { bar.text == "@Paint" }
        #expect(bar.text == "@Paint")
        #expect(SendMessageW(list, UINT(WM_MOUSEACTIVATE), 0, 0) == LRESULT(MA_NOACTIVATE))
    }
}
