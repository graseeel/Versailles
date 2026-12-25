import CWinNative
import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// A plain sheet on the screen for a picture to be taken over: one color, or a page with lines where words would be. Its own thread,
/// because a window nobody answers for is taken for a stuck program.
private final class Backdrop: @unchecked Sendable {
    private var thread: DWORD = 0
    private(set) var window: HWND?

    init(_ color: COLORREF, lines: Bool) {
        let ready = DispatchSemaphore(value: 0)
        Thread { [self] in
            thread = GetCurrentThreadId()
            var work = RECT()
            SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &work, 0)
            let style = DWORD(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE)
            let sheet = Self.kind(color), ink = Self.kind(rgb(0x30, 0x34, 0x3a))
            window = CreateWindowExW(style, wide(sheet), wide(""), DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | DWORD(WS_CLIPCHILDREN),
                                     work.left, work.top, work.right - work.left, 620, nil, nil, GetModuleHandleW(nil), nil)
            if lines {
                for row in Int32(0)..<24 {
                    CreateWindowExW(0, wide(ink), wide(""), DWORD(WS_CHILD) | DWORD(WS_VISIBLE), 80 + (row % 3) * 24, 14 + row * 26,
                                    (work.right - work.left) - 200 - (row * 97) % 320, 7, window, nil, GetModuleHandleW(nil), nil)
                }
            }
            UpdateWindow(window)
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
            DestroyWindow(window)
        }.start()
        ready.wait()
    }

    /// Right behind `front`, which stays above it.
    func goBehind(_ front: HWND) {
        SetWindowPos(window, front, 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
    }

    /// Above everything, so that a window shown next reads the sheet as what is behind it.
    func toTop() {
        SetWindowPos(window, HWND(bitPattern: -1), 0, 0, 0, 0, UINT(SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW))
    }

    func close() { PostThreadMessageW(thread, UINT(WM_QUIT), 0, 0) }

    private static func kind(_ color: COLORREF) -> String {
        let name = "VersaillesTestSheet-\(color)"
        name.withCString(encodedAs: UTF16.self) { wideName in
            var type = WNDCLASSEXW()
            type.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            type.lpfnWndProc = { DefWindowProcW($0, $1, $2, $3) }
            type.hInstance = GetModuleHandleW(nil)
            type.hbrBackground = CreateSolidBrush(color)
            type.lpszClassName = wideName
            _ = RegisterClassExW(&type)
        }
        return name
    }
}

private func rgb(_ red: Int, _ green: Int, _ blue: Int) -> COLORREF { COLORREF(red | green << 8 | blue << 16) }

private func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }

/// The window that draws the edge and the shadow of the bar: the one of ours behind it, a margin wider on each side.
private func glass(behind bar: HWND) -> HWND? {
    var inner = RECT()
    GetWindowRect(bar, &inner)
    var window: HWND?
    while true {
        window = "VersaillesOverlayFx".withCString(encodedAs: UTF16.self) { FindWindowExW(nil, window, $0, nil) }
        guard let window else { return nil }
        var pid: DWORD = 0, outer = RECT()
        GetWindowThreadProcessId(window, &pid)
        GetWindowRect(window, &outer)
        if pid == GetCurrentProcessId(), IsWindowVisible(window), outer.left < inner.left, outer.top < inner.top, outer.right > inner.right {
            return window
        }
    }
}

/// What is on the screen where the window is, as the person sees it: the glass, its edge and its shadow. The window is left out of
/// pictures of the screen, so that it never sees itself; it is let in only while its thread stands still, or it would draw itself.
private struct Picture {
    /// Red, green, blue and an alpha that is always full, row by row from the top.
    var pixels: [UInt8], width: Int32, height: Int32

    func light(_ x: Int32, _ y: Int32) -> Int {
        let at = Int(y * width + x) * 4
        return (Int(pixels[at]) + Int(pixels[at + 1]) + Int(pixels[at + 2])) / 3
    }
}

private func look(_ window: HWND, over under: HWND? = nil) throws -> Picture {
    var area = RECT()
    GetWindowRect(under ?? window, &area)
    let (width, height) = (area.right - area.left, area.bottom - area.top)
    let ours = [window] + (under.map { [$0] } ?? [])
    let screen = GetDC(nil), memory = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, width, height)
    defer { DeleteDC(memory); DeleteObject(bitmap); ReleaseDC(nil, screen) }
    let old = SelectObject(memory, bitmap)
    let drawing = try #require(OpenThread(DWORD(THREAD_SUSPEND_RESUME), false, GetWindowThreadProcessId(window, nil)))
    defer { CloseHandle(drawing) }
    SuspendThread(drawing)
    for one in ours { SetWindowDisplayAffinity(one, DWORD(WDA_NONE)) }
    DwmFlush()
    DwmFlush()
    BitBlt(memory, 0, 0, width, height, screen, area.left, area.top, DWORD(SRCCOPY) | DWORD(CAPTUREBLT))
    for one in ours { SetWindowDisplayAffinity(one, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
    ResumeThread(drawing)
    SelectObject(memory, old)
    var info = BITMAPINFO(), pixels = [UInt8](repeating: 0, count: Int(width * height) * 4)
    info.bmiHeader = BITMAPINFOHEADER(biSize: DWORD(MemoryLayout<BITMAPINFOHEADER>.size), biWidth: width, biHeight: -height, biPlanes: 1,
                                      biBitCount: 32, biCompression: DWORD(BI_RGB), biSizeImage: 0, biXPelsPerMeter: 0,
                                      biYPelsPerMeter: 0, biClrUsed: 0, biClrImportant: 0)
    #expect(GetDIBits(memory, bitmap, 0, UINT(height), &pixels, &info, UINT(DIB_RGB_COLORS)) == height)
    for at in stride(from: 0, to: pixels.count, by: 4) { (pixels[at], pixels[at + 2], pixels[at + 3]) = (pixels[at + 2], pixels[at], 255) }
    return Picture(pixels: pixels, width: width, height: height)
}

private func photograph(_ window: HWND, over under: HWND? = nil, to file: URL) throws {
    let picture = try look(window, over: under)
    var bytes: UnsafeMutablePointer<UInt8>?, count = 0
    #expect(versailles_win_encode_image(picture.pixels, picture.width, picture.height, 0, 0, &bytes, &count) == 0)
    defer { versailles_win_free(bytes) }
    try Data(bytes: try #require(bytes), count: count).write(to: file)
}

private struct Sheet {
    let name: String, color: COLORREF, lines: Bool
}

extension WindowsPillTests {
    /// The Mac's "Dark" is navy and its "Light" nearly white, whatever is behind them; neither is the glass of "Same as Windows",
    /// which is grey over a white page when dark and over a black one when light.
    @Test func darkIsNavyAndLightIsNearlyWhite() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), overlay = WindowsOverlay(host: host)
        defer {
            host.setTheme(.liquidGlass)
            host.stop()
        }
        let pill = try #require(ownWindow("VersaillesPill"))
        func face(_ theme: PillTheme, over color: COLORREF) async throws -> (red: Int, green: Int, blue: Int) {
            let backdrop = Backdrop(color, lines: false)
            defer { backdrop.close() }
            host.setTheme(theme)
            await overlay.show(state: .thinking, detail: nil)
            backdrop.goBehind(pill)
            try await Task.sleep(for: .milliseconds(900))
            SetWindowDisplayAffinity(pill, DWORD(WDA_NONE))
            defer { SetWindowDisplayAffinity(pill, DWORD(WDA_EXCLUDEFROMCAPTURE)) }
            var area = RECT()
            GetWindowRect(pill, &area)
            let width = area.right - area.left, height = area.bottom - area.top, dpi = Int32(GetDpiForWindow(pill))
            let screen = GetDC(nil), memory = CreateCompatibleDC(screen), bitmap = CreateCompatibleBitmap(screen, width, height)
            defer { DeleteDC(memory); DeleteObject(bitmap); ReleaseDC(nil, screen) }
            SelectObject(memory, bitmap)
            #expect(PrintWindow(pill, memory, UINT(PW_RENDERFULLCONTENT)))
            // Between the words and the button.
            let pixel = GetPixel(memory, width / 2 + 45 * dpi / 96, 28 * dpi / 96)
            await overlay.hide()
            try await Task.sleep(for: .milliseconds(600))
            return (Int(pixel & 0xFF), Int((pixel >> 8) & 0xFF), Int((pixel >> 16) & 0xFF))
        }

        let navy = try await face(.dark, over: rgb(0xff, 0xff, 0xff))
        #expect(navy.red < 60 && navy.blue > navy.red + 12, "dark over a white page should be navy, was \(navy)")
        let paper = try await face(.light, over: rgb(0, 0, 0))
        #expect(paper.red > 200 && paper.green > 200 && paper.blue > 200, "light over a black page should be nearly white, was \(paper)")
    }

    /// The rim of the glass turns color along the edge, as on the Mac. Where its white met a white page the outline was
    /// lost, and the line seemed to move half way (at 150%): the top edge starts on the same row of pixels on both sides.
    @Test(arguments: [100, 150, 200]) func theOutlineOfTheGlassDoesNotJump(_ scale: Int) async throws {
        let host = WindowsUIHost(languages: ["pt-BR"]), overlay = WindowsOverlay(host: host)
        defer { host.stop() }
        let pill = try #require(ownWindow("VersaillesPill"))
        let backdrop = Backdrop(rgb(0xff, 0xff, 0xff), lines: false)
        defer { backdrop.close() }
        host.setTheme(.liquidGlass)
        let dpi = scale * 96 / 100
        var place = RECT(left: 0, top: 0, right: 100, bottom: 100)
        _ = withUnsafeMutablePointer(to: &place) {
            SendMessageW(pill, UINT(WM_DPICHANGED), WPARAM(dpi << 16 | dpi), LPARAM(Int(bitPattern: $0)))
        }
        await overlay.show(state: .thinking, detail: nil)
        backdrop.goBehind(pill)
        try await Task.sleep(for: .milliseconds(900))
        let seen = try look(pill)
        func firstRow(_ x: Int32) -> Int32? {
            (1..<seen.height / 2).first { seen.light(x, 0) - seen.light(x, $0) > 12 }
        }
        let near = try #require(firstRow(seen.width * 3 / 10)), far = try #require(firstRow(seen.width * 7 / 10))
        #expect(near == far, "the outline starts at row \(near) on the left and \(far) on the right")
    }

    /// Every state of the pill, of the open microphone and of the bar, for the eye. `VERSAILLES_PILL_PICTURES=<folder>`, and only
    /// this test: the theme is of the whole program. `VERSAILLES_PILL_LANGUAGE=pt-BR` or `en-US` takes one language, and
    /// `VERSAILLES_PILL_STATES=08,13` only those states, so a run stays short on a desktop that is shared.
    /// `VERSAILLES_PILL_THEMES` (of `claro`, `escuro`, `vidro`, the glass of "same as Windows") and `VERSAILLES_PILL_SCALES`
    /// (percent) narrow or widen what is taken.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_PILL_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfEveryState(_ language: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        if let only = environment["VERSAILLES_PILL_LANGUAGE"], only != language { return }
        let folder = URL(fileURLWithPath: try #require(environment["VERSAILLES_PILL_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let portuguese = language == "pt-BR"
        func say(_ pt: String, _ en: String) -> String { portuguese ? pt : en }
        let sheets = [Sheet(name: "cinza", color: rgb(0x55, 0x55, 0x55), lines: false),
                      Sheet(name: "branco", color: rgb(0xff, 0xff, 0xff), lines: true)]
        let host = WindowsUIHost(languages: [language]), overlay = WindowsOverlay(host: host)
        host.onAction = { overlay.handleAction($0) }
        defer {
            host.setTheme(.liquidGlass)
            host.hideInvocation()
            host.stop()
        }
        let pill = try #require(ownWindow("VersaillesPill")), mic = try #require(ownWindow("VersaillesMicrophone"))
        let bar = try #require(ownWindow("VersaillesInvocationBar"))
        let themes = environment["VERSAILLES_PILL_THEMES"]?.split(separator: ",").map(String.init) ?? ["claro", "escuro", "vidro"]
        let scales = environment["VERSAILLES_PILL_SCALES"]?.split(separator: ",").compactMap { Int($0) }
        for (theme, themeName) in [(PillTheme.light, "claro"), (.dark, "escuro"), (.liquidGlass, "vidro")] where themes.contains(themeName) {
            host.setTheme(theme)
            for sheet in portuguese ? sheets : [sheets[0]] {
                for dpi in scales?.map({ $0 * 96 / 100 }) ?? (portuguese && sheet.name == "cinza" ? [96, 144] : [96]) {
                    // The scale of another screen, told the way Windows tells it: with the place the window is to take.
                    var place = RECT(left: 0, top: 0, right: 100, bottom: 100)
                    for window in [pill, mic, bar] {
                        _ = withUnsafeMutablePointer(to: &place) {
                            SendMessageW(window, UINT(WM_DPICHANGED), WPARAM(dpi << 16 | dpi), LPARAM(Int(bitPattern: $0)))
                        }
                    }
                    let backdrop = Backdrop(sheet.color, lines: sheet.lines)
                    defer { backdrop.close() }
                    let prefix = "\(say("pt", "en"))-\(themeName)-\(dpi * 100 / 96)-\(sheet.name)"
                    try await pictures(host, overlay, backdrop, say: say, windows: (pill, mic, bar)) { window, under, state in
                        try photograph(window, over: under, to: folder.appendingPathComponent("\(prefix)-\(state).png"))
                    }
                    await overlay.hide()
                    overlay.hideOpenMicrophone()
                    host.hideInvocation()
                    try await Task.sleep(for: .milliseconds(700))
                }
            }
        }
    }

    private func pictures(_ host: WindowsUIHost, _ overlay: WindowsOverlay, _ backdrop: Backdrop, say: (String, String) -> String,
                          windows: (pill: HWND, mic: HWND, bar: HWND), take: (HWND, HWND?, String) throws -> Void) async throws {
        let (pill, mic, bar) = windows
        func settle(_ window: HWND, _ milliseconds: Int = 900) async throws {
            backdrop.goBehind(window == bar ? glass(behind: bar) ?? bar : window)
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        let only = ProcessInfo.processInfo.environment["VERSAILLES_PILL_STATES"]?.split(separator: ",")
        func shot(_ state: String, _ window: HWND) async throws {
            if let only, !only.contains(where: { state.hasPrefix($0) }) { return }
            try await settle(window)
            let began = Date()
            try take(window, window == bar ? glass(behind: bar) : nil, state)
            print("photo \(state) \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        }

        await overlay.show(state: .thinking, detail: nil)
        try await shot("01-pensando", pill)
        await overlay.show(state: .listening, detail: nil)
        try await shot("02-ouvindo", pill)
        overlay.showLiveWords(say("abre o bloco de notas e escreve a lista de compras de sábado",
                                        "open the notepad and write down the shopping list for Saturday"))
        try await shot("03-ouvindo-palavras", pill)
        await overlay.show(state: .acting, detail: say("Abrindo o Bloco de Notas", "Opening Notepad"))
        try await shot("04-agindo", pill)
        await overlay.show(state: .interrupted, detail: nil)
        try await shot("05-parado", pill)
        await overlay.show(state: .error, detail: say("Confira sua conexão com a internet.", "Check your internet connection."))
        try await shot("06-erro", pill)
        overlay.showTranscribing()
        try await shot("07-transcrevendo", pill)

        let request = ConfirmationRequest(id: Foundation.UUID(), summary: say("Apagar para sempre o arquivo relatório.docx?",
                                                                               "Delete the file report.docx for good?"),
                                          risk: .high, step: ActionStep(id: Foundation.UUID(), action: .wait(milliseconds: 1), origin: .planner),
                                          expiresAt: Date() + 60)
        let asked = Task { await overlay.requestConfirmation(request) }
        try await settle(pill, 300)
        await overlay.inviteSpokenAnswer(say("Diga “sim” ou “não”", "Say “yes” or “no”"), to: request.id)
        try await shot("08-confirmacao", pill)
        // What the held shortcut hears, while it is being said.
        overlay.showAnswerWords(say("pode apagar", "yes, delete it"))
        try await shot("08b-confirmacao-resposta", pill)
        overlay.showAnswerWords(nil)
        asked.cancel()
        _ = await asked.value
        await overlay.hide()
        try await Task.sleep(for: .milliseconds(600))

        _ = overlay.showNotice(say("Versão nova", "New version"), say("Versailles 0.2.2 está pronto", "Versailles 0.2.2 is ready"))
        try await shot("09-aviso", pill)
        await overlay.showAnswer(say("A capital da Austrália é Camberra. Sydney é a maior cidade e Melbourne foi a capital provisória até 1927, quando o parlamento se mudou.\nSe quiser, posso abrir um mapa ou procurar mais sobre a história da escolha.",
                                     "The capital of Australia is Canberra. Sydney is the largest city and Melbourne was the temporary capital until 1927, when parliament moved.\nIf you like, I can open a map or look up more about how it was chosen."),
                                 isComplete: true)
        try await shot("10-resposta", pill)
        await overlay.show(state: .interrupted, detail: say("Qual arquivo você quer que eu abra?", "Which file do you want me to open?"))
        try await shot("11-pergunta", pill)
        // Why the microphone closed by itself.
        await overlay.show(state: .interrupted, detail: SpokenMessages.heardNoRequest(preferredLanguages: [say("pt-BR", "en-US")]))
        try await shot("11b-ninguem-falou", pill)
        await overlay.show(state: .interrupted, detail: SpokenMessages.transcriptionSilent(preferredLanguages: [say("pt-BR", "en-US")]))
        try await shot("11c-sem-transcricao", pill)
        await overlay.hide()
        try await Task.sleep(for: .milliseconds(600))

        overlay.showOpenMicrophone(remaining: 14, total: 20, face: .ready)
        try await shot("12-microfone-pronto", mic)
        overlay.showOpenMicrophone(remaining: 12, total: 20, face: .words(say("agora fecha essa janela e volta pro navegador",
                                                                              "now close this window and go back to the browser")))
        try await shot("13-microfone-palavras", mic)
        overlay.showOpenMicrophone(remaining: 9, total: 20, face: .explanation(say("Não entendi como um pedido", "That didn’t sound like a request")))
        try await shot("14-microfone-explicacao", mic)
        overlay.hideOpenMicrophone()
        try await Task.sleep(for: .milliseconds(400))

        // The bar reads what is behind it once, as it comes.
        backdrop.toTop()
        host.showInvocation(focusVoice: false)
        for _ in 0..<100 where !IsWindowVisible(bar) { try await Task.sleep(for: .milliseconds(20)) }
        let field = try #require("EDIT".withCString(encodedAs: UTF16.self) { FindWindowExW(bar, nil, $0, nil) })
        func write(_ text: String) { _ = text.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) } }
        try await shot("15-barra-vazia", bar)
        write(say("abre o bloco de notas", "open the notepad"))
        try await shot("16-barra-digitada", bar)
        write(say("escreve um convite de aniversário\r\ncom a data de sábado\r\ne o endereço da festa\r\nem tom animado",
                  "write a birthday invitation\r\nwith Saturday’s date\r\nand the address of the party\r\nin a cheerful tone"))
        try await shot("17-barra-varias-linhas", bar)
        write("")
        host.invocationSetTalkHint(say("Segure Ctrl+Alt+Espaço para falar", "Hold Ctrl+Alt+Space to talk"))
        try await shot("18-barra-dica", bar)
        host.invocationSetTalkHint(nil)
        host.invocationSetStatus(say("Você quer mesmo apagar todos os arquivos temporários desta pasta e esvaziar a lixeira agora? Diga o que manter, se houver.",
                                     "Do you really want to delete every temporary file in this folder and empty the recycle bin now? Say what to keep, if anything."))
        try await shot("19-barra-pergunta", bar)
        host.invocationSetStatus("")
        host.showInvocation(focusVoice: true)
        try await settle(bar, 300)
        overlay.showLiveWords(say("o céu fica laranja no fim da tarde", "the sky turns orange late in the afternoon"))
        try await shot("20-barra-ouvindo", bar)

        // The `@` list, with applications invented for it, and the bar with one of them tagged.
        let invented = [(say("Bloco de Notas", "Notepad"), "notepad"), (say("Calculadora", "Calculator"), "calc"), ("Paint", "mspaint")].map {
            InstalledApp(displayName: $0.0, bundleID: "test.\($0.1)", path: "C:\\Windows\\System32\\\($0.1).exe")
        }
        host.offerMentions { invented }
        host.hideInvocation()
        try await Task.sleep(for: .milliseconds(700))
        backdrop.toTop()
        host.showInvocation(focusVoice: false)
        for _ in 0..<100 where !IsWindowVisible(bar) { try await Task.sleep(for: .milliseconds(20)) }
        func type(_ words: String) { for unit in words.utf16 { SendMessageW(field, UINT(WM_CHAR), WPARAM(unit), 0) } }
        func listed() async throws -> HWND {
            for _ in 0..<150 where ownWindow("VersaillesMentions").map({ IsWindowVisible($0) }) != true {
                try await Task.sleep(for: .milliseconds(20))
            }
            return try #require(ownWindow("VersaillesMentions") as HWND?)
        }
        type(say("abre o @", "open @"))
        try await shot("21-barra-arroba", try await listed())
        type("zzz")
        try await shot("22-barra-arroba-nada", try await listed())
        for _ in 0..<3 { SendMessageW(field, UINT(WM_CHAR), WPARAM(VK_BACK), 0) }
        _ = try await listed()
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
        type(say(" e escreve oi", " and write hi"))
        try await shot("23-barra-marcada", bar)
    }
}
