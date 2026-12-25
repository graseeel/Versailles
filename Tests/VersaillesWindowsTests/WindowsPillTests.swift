import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// The pill of a session. What it says is the name of its window.
private struct ShownPill {
    let host = WindowsUIHost(languages: ["pt-BR"])
    let overlay: WindowsOverlay

    init() {
        let overlay = WindowsOverlay(host: host)
        self.overlay = overlay
        host.onAction = { overlay.handleAction($0) }
    }

    /// Drawn a few milliseconds after it is asked for, and seconds after on a computer that builds something else meanwhile.
    static func says(_ isIt: (String) -> Bool) async -> String {
        var said = ""
        for _ in 0..<200 {
            said = windowText(ownWindow("VersaillesPill"))
            if isIt(said) { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return said
    }
}

private func windowText(_ window: HWND?) -> String {
    var text = [WCHAR](repeating: 0, count: Int(GetWindowTextLengthW(window)) + 1)
    let count = GetWindowTextW(window, &text, Int32(text.count))
    return String(decoding: text.prefix(Int(count)), as: UTF16.self)
}

private func question(_ summary: String, seconds: TimeInterval = 4) -> ConfirmationRequest {
    ConfirmationRequest(id: UUID(), summary: summary, risk: .high,
                        step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner), expiresAt: Date() + seconds)
}

extension WindowsPillTests {
    /// `open "Notepad"` was what the person read.
    @Test func thePillSaysInPlainWordsWhatIsBeingDone() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"])
        defer { host.stop() }
        let session = WindowsSessionAssembly(uiHost: host)
        await session.overlay.show(state: .acting, detail: #"open "Notepad""#)
        let said = await ShownPill.says { $0.contains("Notepad") }
        #expect(said == "Agindo\n" + appText("Abrindo Notepad", "Opening Notepad"))
    }

    @Test func noSecretIsEverOnThePill() async {
        let pill = ShownPill()
        defer { pill.host.stop() }
        let text = "Não deu: password=hunter22, a senha é Trocada99, cartão 4111 1111 1111 1111, CPF 529.982.247-25, fim"
        func isHidden(_ said: String) -> Bool { !["hunter22", "Trocada99", "4111", "529", "redacted"].contains(where: said.contains) }
        await pill.overlay.show(state: .error, detail: text)
        let failure = await ShownPill.says { $0.contains("Não deu") }
        #expect(failure.contains("Não deu") && isHidden(failure), "\(failure)")
        let asked = Task { await pill.overlay.requestConfirmation(question(text, seconds: 1)) }
        let summary = await ShownPill.says { !$0.hasPrefix("Erro") }
        #expect(summary.contains("Não deu") && isHidden(summary), "\(summary)")
        _ = await asked.value
    }

    /// The question has more on the screen than in the voice: the text it is about.
    @Test func theQuestionIsTheOneToBeRead() async {
        let pill = ShownPill()
        defer { pill.host.stop() }
        var request = question("Mandar a mensagem?", seconds: 1)
        request.shown = "Mandar \u{201C}chego às nove\u{201D}?"
        let asked = Task { [request] in await pill.overlay.requestConfirmation(request) }
        #expect(await ShownPill.says { $0.hasPrefix("Mandar") } == "Mandar \u{201C}chego às nove\u{201D}?")
        _ = await asked.value
    }
}
