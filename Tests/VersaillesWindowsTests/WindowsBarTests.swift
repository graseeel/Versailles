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
    /// Whoever cannot see the bar hears them.
    @Test(arguments: [(["pt-BR"], ["Enviar", "Falar", "Fechar"]), (["en-US", "pt-BR"], ["Send", "Speak", "Close"])])
    func theBarSpeaksTheLanguageOfThePerson(_ languages: [String], _ names: [String]) {
        let bar = HiddenBar(languages: languages)
        defer { bar.host.stop() }
        #expect(bar.controls("BUTTON").map(bar.text) == names)
    }
}
