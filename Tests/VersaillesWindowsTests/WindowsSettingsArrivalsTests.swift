import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

private extension HiddenSettings {
    /// The mouse, as Windows says it: by the queue of the window. A screen reader presses a control by its name, without it (`click`).
    func mouse(_ control: HWND, second: Bool = false) {
        for message in [second ? WM_LBUTTONDBLCLK : WM_LBUTTONDOWN, WM_LBUTTONUP] { PostMessageW(control, UINT(message), 0, 0) }
        settle()
    }

    func place(_ title: String) throws -> RECT {
        var r = RECT()
        GetWindowRect(try button(title), &r)
        return r
    }
}

/// Late is for as long as a double click may take. A busy computer may take longer than that between two lines of a test: then, again.
private func withinADoubleClick(_ body: () throws -> Void) throws {
    for _ in 0..<50 {
        let began = ContinuousClock.now
        try body()
        if .now - began < .milliseconds(Int(GetDoubleClickTime())) { return }
    }
    Issue.record("the computer was too busy")
}

/// A page with one voice, and the row about removing it. What is above that voice never moves.
private func voice(_ buttons: [SettingsLine], asks: Bool = false) -> [SettingsLine] {
    [.page(.voice, title: "Voz"), .row("O de cima"), .button("above", "Escolher"), .row("Um modelo", "Explica o modelo")] + buttons
        + (asks ? [.row(""), .status(.plain, "Remover mesmo?"), .button("remove", "Remover modelo"), .button("keep", "Cancelar")] : [])
        + [.row("Outro modelo"), .button("get", "Baixar"), .row("Um texto"), .text("text", value: "", width: 200)]
}
private let downloading = voice([.progress(99), .button("cancel", "Parar")])
private let here = [SettingsLine.button("ask", "Remover"), .button("use", "Usar")]

/// What comes to a place on the page while the person was about to click there, or had the keyboard there.
extension WindowsPillTests {
    @Test func aLateClickIsNotForTheButtonThatTookThePlace() throws {
        for second in [false, true] {
            let settings = HiddenSettings(downloading)
            defer { settings.host.stop() }
            settings.mouse(try settings.button("Parar"))
            #expect(settings.heard() == ["cancel="], "a page that has just opened hears the mouse at once")
            try withinADoubleClick {
                settings.update(downloading)
                _ = settings.heard()
                settings.update(voice(here))
                settings.mouse(try settings.button("Usar"), second: second)
            }
            #expect(settings.heard().isEmpty)
            settings.mouse(try settings.button("Escolher"), second: second)
            #expect(settings.heard() == ["above="], "it was there all along")
            try settings.click("Usar")
            #expect(settings.heard() == ["use="], "a screen reader says which one it wants")
        }
    }

    /// "Cancelar" takes the row of the question with it, and what was below comes up to where the mouse is.
    @Test func norForWhatMovedToIt() throws {
        let settings = HiddenSettings(voice(here, asks: true))
        defer { settings.host.stop() }
        let below = try settings.place("Baixar").top
        try withinADoubleClick {
            settings.update(voice(here, asks: true))
            settings.update(voice(here))
            settings.mouse(try settings.button("Baixar"), second: true)
        }
        #expect(try settings.place("Baixar").top < below && settings.heard().isEmpty)
        settings.mouse(try settings.button("Remover"))
        #expect(settings.heard() == ["ask="], "above, nothing moved")
        // A field can always be entered.
        settings.mouse(settings.controls("EDIT")[0])
        #expect(settings.focused == settings.controls("EDIT")[0])
    }

    @Test func enterHeldDownPressesOnce() throws {
        let settings = HiddenSettings(voice(here))
        defer { settings.host.stop() }
        settings.enter(try settings.button("Usar"))
        #expect(settings.heard() == ["use="])
        settings.press(VK_RETURN)
        #expect(settings.heard() == ["use="])
        for _ in 0..<3 { PostMessageW(settings.focused, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 1 | 1 << 30) }
        settings.settle()
        #expect(settings.heard().isEmpty)
    }

    /// The keyboard stays at the same end of the row: at the other one is what removes.
    @Test func theFocusStaysWhereTheButtonWasInItsRow() throws {
        let settings = HiddenSettings(downloading)
        defer { settings.host.stop() }
        settings.enter(try settings.button("Parar"))
        let inUse: [SettingsLine] = [.status(.ok, "Em uso"), .button("ask", "Remover", enabled: false), .button("off", "Não usar")]
        for (page, title) in [(here, "Usar"), (inUse, "Não usar"), (here, "Usar")] {
            settings.update(voice(page))
            #expect(try settings.focused == settings.button(title))
        }
    }

    @Test func theFocusComesBackToTheButtonThatAsked() throws {
        let settings = HiddenSettings(voice(here))
        defer { settings.host.stop() }
        settings.enter(try settings.button("Remover"))
        settings.update(voice(here, asks: true))
        #expect(try settings.focused == settings.button("Remover"), "the question is said, and the keyboard is where it was")
        settings.enter(try settings.button("Cancelar"))
        settings.update(voice(here, asks: true))
        settings.update(voice(here))
        #expect(try settings.focused == settings.button("Remover"))
        // With that button gone too, what comes before the question.
        settings.update(voice(here, asks: true))
        settings.enter(try settings.button("Remover modelo"))
        settings.update(voice([.status(.plain, "Removendo…")]))
        #expect(try settings.focused == settings.button("Escolher"))
    }
}
