import CWinNative
import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// The pill of a session. What it says is the name of its window.
private struct ShownPill {
    let host: WindowsUIHost
    let overlay: WindowsOverlay
    let actionsLock = NSLock()
    private final class Box: @unchecked Sendable { var actions: [WindowsUIAction] = [] }
    private let box = Box()

    init(languages: [String] = ["pt-BR"], onRetry: (@Sendable () -> Void)? = nil) {
        let host = WindowsUIHost(languages: languages)
        let overlay = WindowsOverlay(host: host, onRetry: onRetry)
        let lock = actionsLock
        let box = self.box
        self.host = host
        self.overlay = overlay
        host.onAction = { action in
            lock.withLock { box.actions.append(action) }
            overlay.handleAction(action)
        }
    }

    func received() -> [WindowsUIAction] {
        actionsLock.withLock { box.actions }
    }

    /// Drawn a few milliseconds after it is asked for, and seconds after on a computer that builds something else meanwhile.
    static func says(_ isIt: (String) -> Bool) async -> String {
        await windowSays("VersaillesPill", isIt)
    }

    static func windowSays(_ className: String, _ isIt: (String) -> Bool) async -> String {
        var said = ""
        for _ in 0..<200 {
            said = windowText(ownWindow(className))
            if isIt(said) { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return said
    }

    /// Takes the pointer to a button at `offsetFromRightPt` points from the right edge of the window, until the cursor is a hand.
    static func pointAtButton(offsetFromRightPt: LONG) async throws -> POINT {
        let pill = try #require(ownWindow("VersaillesPill")), hand = LoadCursorW(nil, UnsafePointer(bitPattern: 32649))
        for turn in 0..<200 {
            var area = RECT(), cursor = CURSORINFO()
            GetWindowRect(pill, &area)
            let dpi = LONG(GetDpiForWindow(pill))
            var at = POINT(x: area.right - offsetFromRightPt * dpi / 96 + LONG(turn % 2), y: (area.top + area.bottom) / 2 - 6 * dpi / 96)
            SetCursorPos(at.x, at.y)
            try? await Task.sleep(for: .milliseconds(50))
            cursor.cbSize = DWORD(MemoryLayout<CURSORINFO>.size)
            GetCursorInfo(&cursor)
            guard cursor.hCursor == hand else { continue }
            ScreenToClient(pill, &at)
            return at
        }
        throw CancellationError()
    }

    /// Takes the pointer to the first button from the right, over which it is a hand, and says where that is in the window.
    static func pointAtLastButton() async throws -> POINT {
        // The margin of the drawing has 30 points, and the button 100, 10 from the edge.
        try await pointAtButton(offsetFromRightPt: 90)
    }
}

private func readClipboardText() -> String? {
    for _ in 0..<10 {
        if OpenClipboard(nil) {
            defer { CloseClipboard() }
            guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)),
                  let raw = GlobalLock(handle) else { return nil }
            defer { GlobalUnlock(handle) }
            let ptr = raw.assumingMemoryBound(to: WCHAR.self)
            var units: [WCHAR] = []
            var i = 0
            while ptr[i] != 0 { units.append(ptr[i]); i += 1 }
            return String(decoding: units, as: UTF16.self)
        }
        Sleep(10)
    }
    return nil
}

private func writeClipboardText(_ text: String) {
    let utf16 = Array(text.utf16) + [0]
    let bytes = utf16.count * MemoryLayout<WCHAR>.size
    guard let mem = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)),
          let dst = GlobalLock(mem) else { return }
    _ = utf16.withUnsafeBytes { memcpy(dst, $0.baseAddress, bytes) }
    GlobalUnlock(mem)
    for _ in 0..<10 {
        if OpenClipboard(nil) {
            EmptyClipboard()
            if SetClipboardData(UINT(CF_UNICODETEXT), mem) == nil { GlobalFree(mem) }
            CloseClipboard()
            return
        }
        Sleep(10)
    }
    GlobalFree(mem)
}

private func sampleTextMask(_ window: HWND) -> [Bool] {
    SetWindowDisplayAffinity(window, DWORD(WDA_NONE))
    defer { SetWindowDisplayAffinity(window, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
    var r = RECT()
    GetWindowRect(window, &r)
    let w = Int(r.right - r.left), h = Int(r.bottom - r.top)
    guard w > 10, h > 10 else { return [] }
    let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, Int32(w), Int32(h))
    defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
    SelectObject(dc, bitmap)
    guard PrintWindow(window, dc, UINT(PW_RENDERFULLCONTENT)) else { return [] }
    var mask: [Bool] = []
    for y in stride(from: h / 5, to: h * 4 / 5, by: 3) {
        for x in stride(from: w / 5, to: w * 4 / 5, by: 4) {
            let px = UInt32(GetPixel(dc, Int32(x), Int32(y)))
            let lum = ((px & 0xFF) + ((px >> 8) & 0xFF) + ((px >> 16) & 0xFF)) / 3
            mask.append(lum > 165)
        }
    }
    return mask
}

private func sendEscapeKey(extraInfo: ULONG_PTR) {
    var inputs = [INPUT(), INPUT()]
    inputs[0].type = DWORD(INPUT_KEYBOARD)
    inputs[0].ki.wVk = WORD(VK_ESCAPE)
    inputs[0].ki.dwExtraInfo = extraInfo
    inputs[1].type = DWORD(INPUT_KEYBOARD)
    inputs[1].ki.wVk = WORD(VK_ESCAPE)
    inputs[1].ki.dwFlags = DWORD(KEYEVENTF_KEYUP)
    inputs[1].ki.dwExtraInfo = extraInfo
    _ = SendInput(2, &inputs, Int32(MemoryLayout<INPUT>.size))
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
    /// Any program of the person's computer could press "Confirmar" for them.
    @Test func noProgramAnswersAQuestion() async throws {
        let pill = ShownPill()
        var before = POINT()
        GetCursorPos(&before)
        let asked = Task { await pill.overlay.requestConfirmation(question("Apagar o arquivo?", seconds: 60)) }
        defer {
            asked.cancel()
            SetCursorPos(before.x, before.y)
            pill.host.stop()
        }
        let at = try await ShownPill.pointAtLastButton(), confirm = LPARAM(at.y) << 16 | LPARAM(at.x)
        let window = try #require(ownWindow("VersaillesPill"))
        SendMessageW(window, UINT(WM_LBUTTONDOWN), 1, confirm)
        SendMessageW(window, UINT(WM_LBUTTONUP), 0, confirm)
        PostMessageW(window, UINT(WM_LBUTTONDOWN), 1, confirm)
        PostMessageW(window, UINT(WM_LBUTTONUP), 0, confirm)
        for flags in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
            var click = INPUT()
            click.type = DWORD(INPUT_MOUSE)
            click.mi.dwFlags = DWORD(flags)
            #expect(SendInput(1, &click, Int32(MemoryLayout<INPUT>.size)) == 1)
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(pill.overlay.pendingConfirmationCount == 1)
    }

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

    /// D8: a long answer starts at its first lines and scrolls down with the wheel instead of jumping to the end.
    @Test func aLongAnswerShowsItsBeginningAndScrolls() async throws {
        let pill = ShownPill()
        var before = POINT()
        GetCursorPos(&before)
        defer {
            SetCursorPos(before.x, before.y)
            pill.host.stop()
        }
        SetCursorPos(10, 10)
        // A long answer starts at line 1 (top) and scrolls down with the wheel.
        pill.host.setTheme(.dark)
        let long = (1...10).map { "Linha \($0): esta resposta longa precisa começar no topo e permitir rolar." }.joined(separator: "\n")
        await pill.overlay.showAnswer(long, isComplete: true)
        #expect(await ShownPill.says { $0.hasPrefix("Linha 1:") }.hasPrefix("Linha 1:"))
        try? await Task.sleep(for: .milliseconds(900))
        let window = try #require(ownWindow("VersaillesPill"))
        let atTop = sampleTextMask(window)
        #expect(atTop.contains(true))
        // Scrolling up when already at the top moves no text.
        let up = WPARAM(UInt64(UInt16(bitPattern: Int16(120))) << 16)
        SendMessageW(window, UINT(WM_MOUSEWHEEL), up, 0)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(sampleTextMask(window) == atTop, "already at the beginning")
        // Scrolling down moves the text from the beginning and notifies reading-time restart.
        let down = WPARAM(UInt64(UInt16(bitPattern: Int16(-120))) << 16)
        SendMessageW(window, UINT(WM_MOUSEWHEEL), down, 0)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(sampleTextMask(window) != atTop, "the wheel moves down from the beginning")
        #expect(pill.received().contains(.answer(.scrolled)))
        pill.host.setTheme(.liquidGlass)
    }

    /// A5: live words appear while speaking in the invocation bar and in the listening pill, with secrets hidden.
    @Test func liveWordsAppearInTheBarAndPillWhileListening() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        pill.host.showInvocation(focusVoice: true)
        try? await Task.sleep(for: .milliseconds(250))
        pill.overlay.showLiveWords("Me explica em poucas palavras")
        #expect(await ShownPill.windowSays("VersaillesInvocationBar") { $0.contains("poucas") } == "Me explica em poucas palavras")
        let longer = "Me explica em poucas palavras por que o céu fica laranja no fim da tarde"
        pill.overlay.showLiveWords(longer)
        #expect(await ShownPill.windowSays("VersaillesInvocationBar") { $0.contains("tarde") } == longer)
        pill.overlay.showLiveWords("minha senha é Segredo99")
        let redacted = await ShownPill.windowSays("VersaillesInvocationBar") { $0.contains("minha") }
        #expect(!redacted.contains("Segredo99"), "\(redacted)")
        pill.host.hideInvocation()
        try? await Task.sleep(for: .milliseconds(150))

        await pill.overlay.show(state: .listening, detail: nil)
        try? await Task.sleep(for: .milliseconds(250))
        pill.overlay.showLiveWords("abre a calculadora")
        #expect(await ShownPill.says { $0.contains("calculadora") } == "abre a calculadora")
    }

    /// A8: a question asked back stays past 3 s on the pill and also appears in the bar when listening.
    @Test func aQuestionAskedBackStaysLongerAndShowsInTheBar() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        await pill.overlay.show(state: .interrupted, detail: "Qual nota você quer apagar?")
        #expect(await ShownPill.says { $0.contains("Qual nota") } == "Interrompido\nQual nota você quer apagar?")
        await pill.overlay.show(state: .idle, detail: nil)
        await pill.overlay.hide()
        // Past the 3 s of a refusal, a question is still there for its 6 s.
        try? await Task.sleep(for: .milliseconds(3500))
        let window = try #require(ownWindow("VersaillesPill"))
        #expect(IsWindowVisible(window), "a question stays for 6 s, not 3 s")

        pill.host.showInvocation(focusVoice: true)
        try? await Task.sleep(for: .milliseconds(200))
        await pill.overlay.show(state: .interrupted, detail: "Qual deles?")
        #expect(await ShownPill.windowSays("VersaillesInvocationBar") { $0.contains("Qual deles?") } == "Qual deles?")
        pill.host.hideInvocation()
    }

    /// A10: handing off from listening bar to Thinking keeps a pill on screen immediately.
    @Test func listeningBarHandsOffDirectlyToThinking() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        pill.host.showInvocation(focusVoice: true)
        try? await Task.sleep(for: .milliseconds(250))
        #expect(pill.host.invocationGivesWay())
        let window = try #require(ownWindow("VersaillesPill"))
        #expect(IsWindowVisible(window))
        #expect(await ShownPill.says { $0 == "Pensando" } == "Pensando")
    }

    /// A4: clicking "Tentar de novo" on an error pill hides it and fires retry.
    @Test func clickingTryAgainOnAnErrorRequestsRetry() async throws {
        final class Flag: @unchecked Sendable { let lock = NSLock(); var fired = false }
        let flag = Flag()
        let pill = ShownPill(onRetry: { flag.lock.withLock { flag.fired = true } })
        var before = POINT()
        GetCursorPos(&before)
        defer {
            SetCursorPos(before.x, before.y)
            pill.host.stop()
        }
        await pill.overlay.show(state: .error, detail: "Não foi possível conectar.")
        #expect(await ShownPill.says { $0.contains("conectar") }.contains("conectar"))
        // Retry button is 124 pt wide, placed 56 pt from the card's right edge (30 pt margin => ~148 pt from window right).
        let at = try await ShownPill.pointAtButton(offsetFromRightPt: 148)
        let window = try #require(ownWindow("VersaillesPill"))
        SendMessageW(window, UINT(WM_LBUTTONDOWN), 1, LPARAM(at.y) << 16 | LPARAM(at.x))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(flag.lock.withLock { flag.fired })
        #expect(pill.received().contains(.retryRequested))
    }

    /// A7: app notices show only when the pill is free, and yield to a request.
    @Test func aNoticeAppearsOnlyWhenThePillIsFree() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        #expect(pill.overlay.showNotice("Versão nova", "Versailles 0.2.2 está pronto"))
        #expect(await ShownPill.says { $0.contains("Versão nova") } == "Versão nova\nVersailles 0.2.2 está pronto")
        let window = try #require(ownWindow("VersaillesPill"))
        #expect(IsWindowVisible(window))
        #expect(!pill.overlay.showNotice("Outro aviso", "Não deve substituir"))
        await pill.overlay.show(state: .thinking, detail: nil)
        #expect(await ShownPill.says { $0 == "Pensando" } == "Pensando")
        #expect(!pill.overlay.showNotice("Mais um", "Ocupado"))
    }

    /// A22: clicking a complete answer copies it to the clipboard; an incomplete one does not.
    @Test func clickingACompleteAnswerCopiesItToTheClipboard() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        writeClipboardText("antes")
        await pill.overlay.showAnswer("Camberra", isComplete: false)
        try? await Task.sleep(for: .milliseconds(300))
        let window = try #require(ownWindow("VersaillesPill"))
        var area = RECT()
        GetWindowRect(window, &area)
        let dpi = LONG(GetDpiForWindow(window))
        let center = LPARAM(((area.bottom - area.top) / 2 - 6 * dpi / 96)) << 16 | LPARAM((area.right - area.left) / 2)
        SendMessageW(window, UINT(WM_LBUTTONDOWN), 1, center)
        SendMessageW(window, UINT(WM_LBUTTONUP), 0, center)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(readClipboardText() == "antes", "an incomplete answer is not copied")

        await pill.overlay.showAnswer("A capital é Camberra.\nSegunda linha.", isComplete: true)
        #expect(await ShownPill.says { $0.contains("Segunda") } == "A capital é Camberra.\nSegunda linha.")
        try? await Task.sleep(for: .milliseconds(300))
        GetWindowRect(window, &area)
        let mid = LPARAM(((area.bottom - area.top) / 2 - 6 * dpi / 96)) << 16 | LPARAM((area.right - area.left) / 2)
        SendMessageW(window, UINT(WM_LBUTTONDOWN), 1, mid)
        SendMessageW(window, UINT(WM_LBUTTONUP), 0, mid)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(readClipboardText() == "A capital é Camberra.\r\nSegunda linha.")
    }

    /// A23 & A24: courtesy leaves shortly on its own; pointer hover holds an answer; agent Esc is ignored, person Esc closes it.
    @Test func courtesyLeavesSoonPointerHoldsAndEscapeCloses() async throws {
        let pill = ShownPill()
        var before = POINT()
        GetCursorPos(&before)
        defer {
            SetCursorPos(before.x, before.y)
            pill.host.stop()
        }
        SetCursorPos(10, 10)
        await pill.overlay.showCourtesy("De nada!")
        #expect(await ShownPill.says { $0 == "De nada!" } == "De nada!")
        let window = try #require(ownWindow("VersaillesPill"))
        // Left alone, courtesy (1.5 s) plus closing motion leaves by itself.
        var closed = false
        for _ in 0..<70 {
            if !IsWindowVisible(window) { closed = true; break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(closed, "courtesy leaves on its own")

        // With the pointer over it, courtesy stays past its 1.5 s.
        SetCursorPos(10, 10)
        await pill.overlay.showCourtesy("De nada!")
        #expect(await ShownPill.says { $0 == "De nada!" } == "De nada!")
        try? await Task.sleep(for: .milliseconds(250))
        var area = RECT()
        GetWindowRect(window, &area)
        let dpi = LONG(GetDpiForWindow(window))
        let cx = (area.left + area.right) / 2, cy = (area.top + area.bottom) / 2 - 6 * dpi / 96
        SetCursorPos(cx, cy)
        try? await Task.sleep(for: .milliseconds(50))
        SetCursorPos(cx + 2, cy)
        try? await Task.sleep(for: .milliseconds(2000))
        #expect(IsWindowVisible(window), "pointer over the answer holds it past 1.5 s")
        #expect(pill.received().contains(.answer(.over)))

        // An Escape sent by the agent itself does not close the answer.
        sendEscapeKey(extraInfo: ULONG_PTR(VERSAILLES_WIN_AGENT_TAG))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(IsWindowVisible(window), "the agent's own Escape leaves the answer up")

        // The person's Escape closes it.
        sendEscapeKey(extraInfo: 0)
        var escaped = false
        for _ in 0..<40 {
            if !IsWindowVisible(window) { escaped = true; break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(escaped, "Escape closes the answer")
    }
}
