import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

/// The bar where the person types, and the menu of the icon by the clock. Neither is ever shown: a control is told what the person did.
private final class HiddenBar: @unchecked Sendable {
    let host: WindowsUIHost
    private let lock = NSLock()
    private var actions: [WindowsUIAction] = []

    init(languages: [String] = ["pt-BR"]) {
        host = WindowsUIHost(languages: languages)
        host.onAction = { [weak self] action in self?.lock.withLock { self?.actions.append(action) } }
    }

    /// What was told since the last time.
    func heard() -> [WindowsUIAction] { lock.withLock { defer { actions = [] }; return actions } }

    func controls(_ kind: String) -> [HWND] {
        var found: [HWND] = []
        let bar = ownWindow("VersaillesInvocationBar")
        while let next = kind.withCString(encodedAs: UTF16.self, { FindWindowExW(bar, found.last, $0, nil) }) { found.append(next) }
        return found
    }

    func text(_ control: HWND) -> String {
        var text = [WCHAR](repeating: 0, count: Int(GetWindowTextLengthW(control)) + 1)
        GetWindowTextW(control, &text, Int32(text.count))
        return String(decoding: text.dropLast(), as: UTF16.self)
    }
}

extension WindowsPillTests {
    /// Over 2,047 characters it went out cut in the middle of a word, and nobody was told.
    @Test func aLongRequestGoesWhole() throws {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let field = try #require(bar.controls("EDIT").first), request = String(repeating: "um relatório ", count: 400) + "fim"
        for send in [{ SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0) },
                     { SendMessageW(bar.controls("BUTTON")[0], UINT(BM_CLICK), 0, 0) }] {
            _ = request.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
            _ = send()
            #expect(bar.heard() == [.invocationTextSubmitted(request)])
        }
    }

    /// Whoever cannot see the bar hears them.
    @Test(arguments: [(["pt-BR"], ["Enviar", "Falar", "Fechar"]), (["en-US", "pt-BR"], ["Send", "Speak", "Close"])])
    func theBarSpeaksTheLanguageOfThePerson(_ languages: [String], _ names: [String]) {
        let bar = HiddenBar(languages: languages)
        defer { bar.host.stop() }
        #expect(bar.controls("BUTTON").map(bar.text) == names)
    }

    /// The bar came saying that it listened, and the microphone was never opened.
    @Test func speakingFromTheMenuIsWhatTheShortcutDoes() {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        func choose(_ item: Int32) -> [WindowsUIAction] {
            SendMessageW(ownWindow("VersaillesUIHost"), UINT(WM_COMMAND), WPARAM(item), 0)
            return bar.heard()
        }
        #expect(choose(1002) == [.hotkeyPressed])
        #expect((1003...1006).map(choose) == [[.openSettings], [.openOnboarding], [.stopRequested], [.quitRequested]])
    }
}
