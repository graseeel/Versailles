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

    static func settles(_ isIt: () -> Bool) async -> Bool {
        for _ in 0..<200 where !isIt() { try? await Task.sleep(for: .milliseconds(50)) }
        return isIt()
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

/// The colours at these points of the pill, once it came in: it falls from the top and opens before it is there to be read.
private func stillColours(_ window: HWND, _ points: (_ width: Int, _ dpi: Int) -> [(x: Int, y: Int)]) async -> [UInt32] {
    var last: [UInt32] = []
    for _ in 0..<100 {
        try? await Task.sleep(for: .milliseconds(100))
        let now = colours(window, points)
        if now == last, now.contains(where: { $0 != 0 }) { break }
        last = now
    }
    return last
}

private func colours(_ window: HWND, _ points: (_ width: Int, _ dpi: Int) -> [(x: Int, y: Int)]) -> [UInt32] {
    var r = RECT()
    GetWindowRect(window, &r)
    let screen = GetDC(nil), dc = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, r.right - r.left, r.bottom - r.top)
    defer { DeleteDC(dc); DeleteObject(bitmap); ReleaseDC(nil, screen) }
    SelectObject(dc, bitmap)
    guard PrintWindow(window, dc, UINT(PW_RENDERFULLCONTENT)) else { return [] }
    return points(Int(r.right - r.left), Int(GetDpiForWindow(window))).map { UInt32(GetPixel(dc, Int32($0.x), Int32($0.y))) }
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
        let session = WindowsSessionAssembly(uiHost: host, voicesFolder: folderWithNoVoices())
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
            pill.host.setHighContrast(nil)
            pill.host.stop()
        }
        SetCursorPos(10, 10)
        // On a solid surface: the glass shows what is behind it, which changes pixels although no text moved.
        pill.host.setHighContrast(true)
        let long = (1...10).map { "Linha \($0): esta resposta longa precisa começar no topo e permitir rolar." }.joined(separator: "\n")
        await pill.overlay.showAnswer(long, isComplete: true)
        #expect(await ShownPill.says { $0.hasPrefix("Linha 1:") }.hasPrefix("Linha 1:"))
        try? await Task.sleep(for: .milliseconds(900))
        let window = try #require(ownWindow("VersaillesPill"))
        let atTop = sampleTextMask(window)
        #expect(atTop.contains(true) && atTop.contains(false))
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

    /// D22: in light theme, the border gradient fades smoothly instead of stepping abruptly from white to grey.
    @Test func lightGlassBorderBlendsSmoothly() async throws {
        let pill = ShownPill()
        defer {
            pill.host.setTheme(.liquidGlass)
            pill.host.stop()
        }
        pill.host.setTheme(.light)
        await pill.overlay.show(state: .thinking, detail: nil)
        var visible = false
        let ready = await ShownPill.settles {
            let window = ownWindow("VersaillesPill")
            visible = IsWindowVisible(window)
            return visible && windowText(window).contains("Pensando")
        }
        try #require(visible, "the pill never became visible")
        try #require(ready, "the visible pill never said Pensando")
        let window = try #require(ownWindow("VersaillesPill"))
        // PrintWindow can succeed with every pixel black while the pill is excluded from capture.
        try #require(SetWindowDisplayAffinity(window, DWORD(WDA_NONE)), "could not allow capture of the pill")
        defer { SetWindowDisplayAffinity(window, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
        _ = DwmFlush()
        var affinity = DWORD.max
        let read = GetWindowDisplayAffinity(window, &affinity)
        try #require(read && affinity == DWORD(WDA_NONE), "pill capture is still blocked")
        // Sample along the straight top border of the pill card (`y = 18 pt`, skipping the rounded corners).
        let border = await stillColours(window) { width, dpi in
            (width / 2 - 40 * dpi / 96...width / 2 + 40 * dpi / 96).map { ($0, 18 * dpi / 96 + 1) }
        }
        let lums = border.map { Int((($0 & 0xFF) + (($0 >> 8) & 0xFF) + (($0 >> 16) & 0xFF)) / 3) }
        #expect(lums.contains { $0 > 0 }, "black, or not read: \(lums.count) points")
        let maxJump = zip(lums, lums.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        #expect(maxJump < 25, "light border should blend smoothly, max step was \(maxJump)")
    }

    /// A12: open-microphone pill shows countdown, widens for live words and explanation, and closes on click.
    @Test func openMicrophoneCountdownWordsExplanationAndClickCloses() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        pill.overlay.showOpenMicrophone(remaining: 15, total: 20, face: .ready)
        let ready = await ShownPill.windowSays("VersaillesMicrophone") { $0.contains("Pode falar") && $0.contains("Microfone aberto") }
        #expect(ready.contains("Pode falar"))
        #expect(ready.contains("Microfone aberto"))
        let mic = try #require(ownWindow("VersaillesMicrophone"))
        var readyRect = RECT()
        GetWindowRect(mic, &readyRect)

        pill.overlay.showOpenMicrophone(remaining: 14, total: 20, face: .words("abre o bloco de notas"))
        let words = await ShownPill.windowSays("VersaillesMicrophone") { $0 == "abre o bloco de notas" }
        #expect(words == "abre o bloco de notas")
        var wideRect = RECT()
        GetWindowRect(mic, &wideRect)
        #expect((wideRect.right - wideRect.left) > (readyRect.right - readyRect.left), "words face widens the open-microphone pill")

        pill.overlay.showOpenMicrophone(remaining: 12, total: 20, face: .explanation("Não entendi como um pedido"))
        let note = await ShownPill.windowSays("VersaillesMicrophone") { $0 == "Não entendi como um pedido" }
        #expect(note == "Não entendi como um pedido")

        SendMessageW(mic, UINT(WM_LBUTTONDOWN), 1, LPARAM(10 << 16 | 10))
        var closed = false
        for _ in 0..<40 {
            if !IsWindowVisible(mic) { closed = true; break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(closed)
        // As on the Mac, the button ends the window: nothing is under way to be stopped.
        #expect(pill.received().contains(.openWindowClosed))
    }

    /// The open window after a request has the pill of the open microphone, with the words in it, and no pill of
    /// listening. Closing it there stops nothing.
    @Test func theOpenWindowIsShownByTheOpenMicrophone() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        let listening = await WindowsSessionAssembly.listenInOpenWindow(pill.overlay, seconds: 20) {
            await pill.overlay.show(state: .listening, detail: nil)
            return true
        }
        #expect(listening)
        let ready = await ShownPill.windowSays("VersaillesMicrophone") { $0.contains("Pode falar") }
        #expect(ready.contains("Microfone aberto"), "\(ready)")
        let status = ownWindow("VersaillesPill")
        #expect(status == nil || !IsWindowVisible(status), "no pill of listening beside the open microphone")

        pill.overlay.showLiveWords("abre o bloco de notas")
        let words = await ShownPill.windowSays("VersaillesMicrophone") { $0 == "abre o bloco de notas" }
        #expect(words == "abre o bloco de notas")

        let mic = try #require(ownWindow("VersaillesMicrophone"))
        SendMessageW(mic, UINT(WM_LBUTTONDOWN), 1, LPARAM(10 << 16 | 10))
        for _ in 0..<40 where !pill.received().contains(.openWindowClosed) { try await Task.sleep(for: .milliseconds(30)) }
        #expect(pill.received().contains(.openWindowClosed))
        #expect(!pill.received().contains(.stopRequested))
        #expect(!IsWindowVisible(mic))
    }

    /// Another request came first: nothing says that the microphone is open.
    @Test func anOpenWindowThatDidNotOpenLeavesNoMicrophone() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        let listening = await WindowsSessionAssembly.listenInOpenWindow(pill.overlay, seconds: 20) { false }
        #expect(!listening)
        try await Task.sleep(for: .milliseconds(200))
        let mic = ownWindow("VersaillesMicrophone")
        #expect(mic == nil || !IsWindowVisible(mic))
    }

    /// A30: "Ainda transcrevendo / Esc cancela" shows in PT and EN, ignores agent Esc, and cancels on person Esc.
    @Test func stillTranscribingShowsAndEscapeCancels() async throws {
        let pt = ShownPill(languages: ["pt-BR"])
        defer { pt.host.stop() }
        pt.overlay.showTranscribing()
        let ptText = await ShownPill.says { $0.contains("Ainda transcrevendo") && $0.contains("Esc cancela") }
        #expect(ptText == "Ainda transcrevendo\nEsc cancela")
        let window = try #require(ownWindow("VersaillesPill"))

        sendEscapeKey(extraInfo: ULONG_PTR(VERSAILLES_WIN_AGENT_TAG))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(IsWindowVisible(window), "agent-tagged Escape does not cancel transcription")

        sendEscapeKey(extraInfo: 0)
        var stopped = false
        for _ in 0..<40 {
            if !IsWindowVisible(window) && pt.received().contains(.stopRequested) { stopped = true; break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        #expect(stopped)
        pt.host.stop()

        let en = ShownPill(languages: ["en-US"])
        defer { en.host.stop() }
        en.overlay.showTranscribing()
        let enText = await ShownPill.says { $0.contains("Still transcribing") && $0.contains("Esc cancels") }
        #expect(enText == "Still transcribing\nEsc cancels")
    }

    /// A11 & A14: pure geometry follows secondary monitors (including negative coordinates) and clips highlights to front window.
    @Test func overlayGeometryFollowsActiveMonitorAndClipsHighlights() {
        let secondary = Rect(x: -1920, y: 40, width: 1920, height: 1040)
        let origin = WindowsOverlayGeometry.pillOrigin(workArea: secondary, width: 320, topInset: 18)
        #expect(origin == Point(x: -1120, y: 58))

        let monitor = Rect(x: 0, y: 0, width: 1920, height: 1080)
        let front = Rect(x: 100, y: 100, width: 800, height: 600)
        // Target extending outside front window gets clipped to front window inset by 10pt.
        let clipped = WindowsOverlayGeometry.clipHighlight(Rect(x: 50, y: 150, width: 200, height: 100), frontWindow: front, monitor: monitor)
        #expect(clipped == Rect(x: 110, y: 150, width: 140, height: 100))
        // Target mostly outside front window (<10% overlap) is suppressed.
        let outside = WindowsOverlayGeometry.clipHighlight(Rect(x: 895, y: 150, width: 200, height: 100), frontWindow: front, monitor: monitor)
        #expect(outside == nil)
    }

    @Test func pointerGuideKeepsTypingThroughALateClick() async {
        let (updates, continuation) = AsyncStream.makeStream(of: Int.self)
        let guide = WindowsPointerGuide(readCursor: { nil }, isReducedMotion: { true }) { _, _, mode in
            continuation.yield(mode)
        }
        await guide.travel(to: Point(x: 10, y: 20))
        await guide.beginTyping(near: nil)
        await guide.click()
        await guide.finish()
        continuation.finish()
        var modes: [Int] = []
        for await mode in updates { modes.append(mode) }
        #expect(modes == [1, 3, 0])
    }

    @Test func pointerGuideDoesNotPauseWhenThePointerIsAlreadyAtTheTarget() async {
        let updates = OSAllocatedUnfairLock<[(Double, Double, Int)]>(initialState: [])
        let guide = WindowsPointerGuide(readCursor: { Point(x: 80, y: 120) }, isReducedMotion: { false }) { x, y, mode in
            updates.withLock { $0.append((x, y, mode)) }
        }
        await guide.travel(to: Point(x: 80, y: 120))
        #expect(updates.withLock { $0.count } == 1)
    }

    @Test func pointerGuideUsesAnEasedTravelCurve() async {
        let updates = OSAllocatedUnfairLock<[Double]>(initialState: [])
        let guide = WindowsPointerGuide(readCursor: { Point(x: 0, y: 0) }, isReducedMotion: { false }) { x, _, _ in
            updates.withLock { $0.append(x) }
        }
        await guide.travel(to: Point(x: 600, y: 0))
        let positions = updates.withLock { $0 }
        let deltas = zip(positions, positions.dropFirst()).map { $1 - $0 }
        #expect(deltas.count > 2)
        #expect(deltas.dropLast().contains { abs($0 - deltas[0]) > 0.5 })
    }

    @Test func pointerGuideKeepsTheClickPulseUntilItIsFinished() async {
        let modes = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let guide = WindowsPointerGuide(readCursor: { Point(x: 80, y: 120) }, isReducedMotion: { false }) { _, _, mode in
            modes.withLock { $0.append(mode) }
        }
        await guide.travel(to: Point(x: 80, y: 120))
        await guide.click()
        let started = ContinuousClock.now
        await guide.waitForClickPulse()
        let elapsed = started.duration(to: ContinuousClock.now)
        #expect(elapsed >= .milliseconds(180))
        await guide.finish()
        #expect(modes.withLock { $0.suffix(2) } == [2, 0])
    }

    @Test func cancelledPointerTripDoesNotRaceToItsOldTarget() async {
        let (updates, continuation) = AsyncStream.makeStream(of: Double.self)
        let guide = WindowsPointerGuide(readCursor: { Point(x: 0, y: 0) }, isReducedMotion: { false }) { x, _, _ in
            continuation.yield(x)
        }
        let old = Task { await guide.travel(to: Point(x: 1200, y: 0)) }
        var positions = updates.makeAsyncIterator()
        let first = await positions.next()
        old.cancel()
        await old.value
        await guide.travel(to: Point(x: 0, y: 0))
        continuation.finish()
        var rest: [Double] = []
        while let x = await positions.next() { rest.append(x) }
        #expect(first != nil)
        #expect(!rest.contains(1200))
        #expect(rest.last == 0)
    }

    /// T39: pointer guide starts from real cursor position and jumps without animation under reduced motion.
    @Test func pointerGuideStartsFromRealCursorAndRespectsReducedMotion() async {
        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var points: [(Double, Double, Int)] = []
            func add(_ x: Double, _ y: Double, _ mode: Int) { lock.withLock { points.append((x, y, mode)) } }
            func all() -> [(Double, Double, Int)] { lock.withLock { points } }
        }
        let normal = Recorder()
        let guide = WindowsPointerGuide(readCursor: { Point(x: 200, y: 300) }, isReducedMotion: { false }, onUpdate: normal.add)
        await guide.travel(to: Point(x: 600, y: 300))
        let steps = normal.all()
        #expect(steps.count > 2)
        #expect(steps.first!.0 > 200 && steps.first!.0 < 400, "starts travelling from the real cursor instead of teleporting")
        #expect(steps.last!.0 == 600 && steps.last!.1 == 300)

        let reduced = Recorder()
        let stillGuide = WindowsPointerGuide(readCursor: { Point(x: 200, y: 300) }, isReducedMotion: { true }, onUpdate: reduced.add)
        await stillGuide.travel(to: Point(x: 800, y: 500))
        let jumped = reduced.all()
        #expect(jumped.count == 1)
        #expect(jumped.first?.0 == 800 && jumped.first?.1 == 500)
    }

    /// A20: high contrast switches pill surface to solid system window color and restores cleanly.
    @Test func highContrastUsesSolidSurface() async throws {
        let pill = ShownPill()
        defer {
            pill.host.setHighContrast(nil)
            pill.host.stop()
        }
        pill.host.setHighContrast(true)
        await pill.overlay.show(state: .thinking, detail: nil)
        _ = await ShownPill.says { $0.contains("Pensando") }
        let window = try #require(ownWindow("VersaillesPill"))
        #expect(IsWindowVisible(window))
        SetWindowDisplayAffinity(window, DWORD(WDA_NONE))
        defer { SetWindowDisplayAffinity(window, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
        // Sample inside the pill's solid area (to the right of text): matches COLOR_WINDOW.
        let expected = GetSysColor(COLOR_WINDOW)
        let solid = await stillColours(window) { [($0 / 2 + 45 * $1 / 96, 28 * $1 / 96)] }
        let px = try #require(solid.first)
        #expect(abs(Int(px & 0xFF) - Int(expected & 0xFF)) <= 4)
        #expect(abs(Int((px >> 8) & 0xFF) - Int((expected >> 8) & 0xFF)) <= 4)
        #expect(abs(Int((px >> 16) & 0xFF) - Int((expected >> 16) & 0xFF)) <= 4)
    }
}

/// Counts a click with its own mark as one of the person's: what a program sends never does for the app's own hook, and a hand on the
/// mouse is not to be had in a test.
private final class HandOnTheMouse: @unchecked Sendable {
    private static let mark: ULONG_PTR = 0x48414E44
    private var thread: DWORD = 0
    private let isOver = DispatchSemaphore(value: 0)

    init() {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            let hook = SetWindowsHookExW(WH_MOUSE_LL, { code, message, details in
                if code == HC_ACTION, message == WPARAM(WM_LBUTTONDOWN),
                   let mouse = UnsafePointer<MSLLHOOKSTRUCT>(bitPattern: Int(details)), mouse.pointee.dwExtraInfo == HandOnTheMouse.mark,
                   versailles_win_ui_takes_press(Double(mouse.pointee.pt.x), Double(mouse.pointee.pt.y), 1) != 0 {
                    return 1
                }
                return CallNextHookEx(nil, code, message, details)
            }, GetModuleHandleW(nil), 0)
            thread = GetCurrentThreadId()
            var message = MSG()
            PeekMessageW(&message, nil, 0, 0, UINT(PM_NOREMOVE))
            ready.signal()
            while GetMessageW(&message, nil, 0, 0) {}
            UnhookWindowsHookEx(hook)
            isOver.signal()
        }
        ready.wait()
    }

    func click() { Self.send(Self.mark) }
    static func appClicks() { send(ULONG_PTR(VERSAILLES_WIN_AGENT_TAG)) }
    func leave() {
        PostThreadMessageW(thread, UINT(WM_QUIT), 0, 0)
        isOver.wait()
    }

    private static func send(_ mark: ULONG_PTR) {
        for flags in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
            var click = INPUT()
            click.type = DWORD(INPUT_MOUSE)
            click.mi.dwFlags = DWORD(flags)
            click.mi.dwExtraInfo = mark
            _ = SendInput(1, &click, Int32(MemoryLayout<INPUT>.size))
        }
    }
}

extension WindowsPillTests {
    private func isShown(_ name: String) -> Bool { ownWindow(name).map { IsWindowVisible($0) } ?? false }
    private func frame(_ name: String) -> RECT {
        var frame = RECT()
        GetWindowRect(ownWindow(name), &frame)
        return frame
    }

    /// The window after a request has a microphone of its own: it goes on while the session is made again, fails or says something.
    @Test func theNoticeStaysForAsLongAsTheMicrophoneOfTheWindowIsOpen() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        /// What was asked of the windows before this was done.
        func done() { _ = pill.host.invocationGivesWay() }
        pill.overlay.showOpenMicrophone(remaining: 50, total: 60)
        done()
        try #require(isShown("VersaillesMicrophone"))

        await pill.overlay.hide()
        done()
        #expect(isShown("VersaillesMicrophone"), "a session made again")
        for state in [AgentState.error, .interrupted, .idle] {
            await pill.overlay.show(state: state, detail: "Sem microfone")
            done()
            #expect(isShown("VersaillesMicrophone"), "\(state)")
        }
        // Each in its own place: the glass of both has 30 points of margin.
        await pill.overlay.show(state: .error, detail: "Sem microfone")
        done()
        try await Task.sleep(for: .milliseconds(700))
        let margin = LONG(GetDpiForWindow(ownWindow("VersaillesPill"))) * 30 / 96
        #expect(isShown("VersaillesPill") && frame("VersaillesMicrophone").top + margin >= frame("VersaillesPill").bottom - margin)
        await pill.overlay.hide()
        done()
        #expect(isShown("VersaillesMicrophone"), "what went wrong was read")

        pill.overlay.hideOpenMicrophone()
        done()
        #expect(!isShown("VersaillesMicrophone"))
    }

    /// "Ativar escuta" chosen while the window is still open: it listens already as the notice of the window goes.
    @Test func aSessionThatListensIsShownOnceTheWindowCloses() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        pill.overlay.showOpenMicrophone(remaining: 50, total: 60)
        await pill.overlay.show(state: .listening, detail: nil)
        _ = pill.host.invocationGivesWay()
        #expect(isShown("VersaillesMicrophone") && !isShown("VersaillesPill"), "one notice for the microphone")
        pill.overlay.hideOpenMicrophone()
        _ = pill.host.invocationGivesWay()
        #expect(!isShown("VersaillesMicrophone") && isShown("VersaillesPill"))
        // Over, nothing says that it listens.
        await pill.overlay.hide()
        pill.overlay.showOpenMicrophone(remaining: 50, total: 60)
        pill.overlay.hideOpenMicrophone()
        #expect(await ShownPill.settles { !isShown("VersaillesMicrophone") && !isShown("VersaillesPill") })
    }

    /// The bar stays to type in when the microphone could not open for it, and the window goes on under it.
    @Test func theNoticeIsUnderTheBar() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        pill.host.showInvocation(focusVoice: true)
        pill.overlay.showOpenMicrophone(remaining: 50, total: 60)
        _ = await ShownPill.windowSays("VersaillesMicrophone") { $0.contains("Microfone aberto") }
        let margin = LONG(GetDpiForWindow(ownWindow("VersaillesMicrophone"))) * 30 / 96
        #expect(isShown("VersaillesInvocationBar") && isShown("VersaillesMicrophone"))
        #expect(frame("VersaillesMicrophone").top + margin >= frame("VersaillesInvocationBar").bottom)
    }

    /// A notice of the app itself, as a new version, comes while "Ativar escuta" listens.
    @Test func aNoticeOfTheAppLeavesTheNoticeOfTheMicrophone() async throws {
        let pill = ShownPill()
        defer { pill.host.stop() }
        #expect(await WindowsSessionAssembly.listenInOpenWindow(pill.overlay, seconds: 60) { true })
        #expect(pill.overlay.showNotice("Versão nova", "Reinicie quando puder."))
        #expect(isShown("VersaillesMicrophone"))
        // This microphone is the session's, and closes with it.
        await pill.overlay.show(state: .error, detail: "Sem microfone")
        _ = pill.host.invocationGivesWay()
        #expect(!isShown("VersaillesMicrophone"))
    }

    /// The mouse goes through the pill while the app acts. The press fell in the program below, and nothing stopped.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func aPressOnStopWhileTheAppActsStopsAndGoesNoFurther() async throws {
        let below = TouchedWindow(), pill = ShownPill(), hand = HandOnTheMouse()
        var before = POINT()
        GetCursorPos(&before)
        defer {
            hand.leave()
            pill.host.stop()
            below.close()
            SetCursorPos(before.x, before.y)
        }
        func presses() -> Int { below.heard.filter { $0.message == UINT(WM_LBUTTONDOWN) || $0.message == UINT(WM_LBUTTONDBLCLK) }.count }
        await pill.overlay.show(state: .acting, detail: "Abrindo o Bloco de Notas")
        _ = await ShownPill.says { $0.contains("Bloco de Notas") }
        let place = frame("VersaillesPill")
        SetWindowPos(below.window, ownWindow("VersaillesPill"), place.left, place.top, place.right - place.left, place.bottom - place.top, UINT(SWP_NOACTIVATE))
        // The button has 36 points, 10 from the edge of the card, and the glass 30 around it.
        _ = try await ShownPill.pointAtButton(offsetFromRightPt: 58)

        versailles_win_ui_let_input_through()
        HandOnTheMouse.appClicks()
        #expect(await below.settles { presses() == 1 }, "what the app does reaches the program below")
        #expect(!pill.received().contains(.stopRequested))

        versailles_win_ui_let_input_through()
        hand.click()
        #expect(await below.settles { pill.received().contains(.stopRequested) }, "the person stopped it")
        #expect(presses() == 1, "and pressed nothing below")
    }

    /// The press is handed to the pill by the app itself, and that is not the hand that approves.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func aPressOnConfirmWhileTheAppActsAnswersNothing() async throws {
        let below = TouchedWindow(), pill = ShownPill(), hand = HandOnTheMouse()
        var before = POINT()
        GetCursorPos(&before)
        let asked = Task { await pill.overlay.requestConfirmation(question("Apagar o arquivo?", seconds: 60)) }
        defer {
            asked.cancel()
            hand.leave()
            pill.host.stop()
            below.close()
            SetCursorPos(before.x, before.y)
        }
        _ = try await ShownPill.pointAtLastButton()
        let place = frame("VersaillesPill")
        SetWindowPos(below.window, ownWindow("VersaillesPill"), place.left, place.top, place.right - place.left, place.bottom - place.top, UINT(SWP_NOACTIVATE))
        versailles_win_ui_let_input_through()
        hand.click()
        try await Task.sleep(for: .milliseconds(500))
        #expect(pill.overlay.pendingConfirmationCount == 1)
        #expect(!below.heard.contains { $0.message == UINT(WM_LBUTTONDOWN) })
    }
}
