import CWinNative
import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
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
    @Test func aLongRequestGoesWhole() async throws {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let window = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require(bar.controls("EDIT").first), request = String(repeating: "um relatório ", count: 400) + "fim"
        bar.host.showInvocation(focusVoice: false)
        for _ in 0..<100 {
            if IsWindowVisible(window), GetForegroundWindow() == window { break }
            SetForegroundWindow(window)
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(IsWindowVisible(window))
        SendMessageW(window, UINT(WM_SETFOCUS), 0, 0)
        _ = bar.heard()
        _ = request.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
        #expect(bar.heard() == [.invocationTextSubmitted(request)])
    }

    /// W2-3: another program cannot submit a request via WM_COMMAND 2003, BM_CLICK or synthetic clicks, hidden or visible.
    @Test func noProgramSubmitsARequestFromTheBar() async throws {
        let bar = HiddenBar()
        var before = POINT()
        GetCursorPos(&before)
        defer {
            SetCursorPos(before.x, before.y)
            bar.host.hideInvocation()
            bar.host.stop()
        }
        let window = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require(bar.controls("EDIT").first)
        let sendButton = try #require(bar.controls("BUTTON").first)
        func write(_ text: String) { _ = text.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) } }
        func submitted(_ actions: [WindowsUIAction]) -> Bool {
            actions.contains { if case .invocationTextSubmitted = $0 { return true }; return false }
        }

        // Hidden bar: WM_COMMAND 2003, BM_CLICK and Enter do nothing.
        write("que horas são")
        SendMessageW(window, UINT(WM_COMMAND), WPARAM(2003), 0)
        PostMessageW(window, UINT(WM_COMMAND), WPARAM(2003), 0)
        SendMessageW(sendButton, UINT(BM_CLICK), 0, 0)
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!submitted(bar.heard()), "a hidden bar must never submit")

        // Visible bar: forged WM_COMMAND 2003, BM_CLICK, window mouse messages and injected SendInput clicks do nothing.
        bar.host.showInvocation(focusVoice: false)
        for _ in 0..<100 where !IsWindowVisible(window) { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(IsWindowVisible(window))
        _ = bar.heard()
        write("que horas são")
        SendMessageW(window, UINT(WM_COMMAND), WPARAM(2003), 0)
        PostMessageW(window, UINT(WM_COMMAND), WPARAM(2003), 0)
        SendMessageW(sendButton, UINT(BM_CLICK), 0, 0)
        let mid = LPARAM(10 << 16 | 10)
        SendMessageW(sendButton, UINT(WM_LBUTTONDOWN), 1, mid)
        SendMessageW(sendButton, UINT(WM_LBUTTONUP), 0, mid)
        var r = RECT()
        GetWindowRect(sendButton, &r)
        SetCursorPos((r.left + r.right) / 2, (r.top + r.bottom) / 2)
        for flags in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
            var click = INPUT()
            click.type = DWORD(INPUT_MOUSE)
            click.mi.dwFlags = DWORD(flags)
            #expect(SendInput(1, &click, Int32(MemoryLayout<INPUT>.size)) == 1)
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!submitted(bar.heard()), "forged commands and synthetic clicks on Send must not submit")
        #expect(IsWindowVisible(window))
    }

    /// Tab and Shift+Tab walk through the field and the three buttons, in both directions.
    @Test func tabWalksTheFieldAndButtonsInBothDirections() async throws {
        let bar = HiddenBar()
        var shiftDown = false
        func sendKey(_ vk: Int32, up: Bool) {
            var input = INPUT()
            input.type = DWORD(INPUT_KEYBOARD)
            input.ki.wVk = WORD(vk)
            input.ki.dwFlags = up ? DWORD(KEYEVENTF_KEYUP) : 0
            #expect(SendInput(1, &input, Int32(MemoryLayout<INPUT>.size)) == 1)
        }
        defer {
            if shiftDown { sendKey(VK_SHIFT, up: true) }
            bar.host.hideInvocation()
            bar.host.stop()
        }
        let window = try #require(ownWindow("VersaillesInvocationBar"))
        bar.host.showInvocation(focusVoice: false)
        for _ in 0..<100 {
            if IsWindowVisible(window), GetForegroundWindow() == window { break }
            SetForegroundWindow(window)
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(IsWindowVisible(window))
        let field = try #require(bar.controls("EDIT").first)
        let buttons = bar.controls("BUTTON")
        #expect(buttons.count == 3)
        func focused() -> HWND? {
            var thread = GUITHREADINFO()
            thread.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
            GetGUIThreadInfo(GetWindowThreadProcessId(window, nil), &thread)
            return thread.hwndFocus
        }
        func waitFocus(_ expected: HWND) async -> HWND? {
            for _ in 0..<50 {
                let current = focused()
                if current == expected { return current }
                try? await Task.sleep(for: .milliseconds(15))
            }
            return focused()
        }
        func pressTab(shift: Bool = false) {
            if shift { sendKey(VK_SHIFT, up: false); shiftDown = true }
            sendKey(VK_TAB, up: false)
            sendKey(VK_TAB, up: true)
            if shift { sendKey(VK_SHIFT, up: true); shiftDown = false }
        }

        SendMessageW(window, UINT(WM_SETFOCUS), 0, 0)
        #expect(await waitFocus(field) == field, "starts on the field")
        pressTab()
        #expect(await waitFocus(buttons[0]) == buttons[0], "Tab from the field reaches Send")
        pressTab()
        #expect(await waitFocus(buttons[1]) == buttons[1], "Tab reaches Speak")
        pressTab()
        #expect(await waitFocus(buttons[2]) == buttons[2], "Tab reaches Close")
        pressTab()
        #expect(await waitFocus(field) == field, "Tab wraps to the field")
        pressTab(shift: true)
        #expect(await waitFocus(buttons[2]) == buttons[2], "Shift+Tab wraps to Close")
        pressTab(shift: true)
        #expect(await waitFocus(buttons[1]) == buttons[1], "Shift+Tab reaches Speak")
        pressTab(shift: true)
        #expect(await waitFocus(buttons[0]) == buttons[0], "Shift+Tab reaches Send")
        pressTab(shift: true)
        #expect(await waitFocus(field) == field, "Shift+Tab returns to the field")
        #expect(bar.text(field).isEmpty, "Tab never writes a tab character into the field")
    }

    /// A101: confirming a security question still requires a click or voice; Tab and Enter never confirm it.
    @Test func tabAndEnterNeverConfirmASecurityQuestion() async throws {
        let host = WindowsUIHost(languages: ["pt-BR"])
        let overlay = WindowsOverlay(host: host)
        host.onAction = { overlay.handleAction($0) }
        let request = ConfirmationRequest(
            id: UUID(),
            summary: "Apagar o arquivo?",
            risk: .high,
            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner),
            expiresAt: Date() + 60
        )
        let asked = Task { await overlay.requestConfirmation(request) }
        var shiftDown = false
        func sendKey(_ vk: Int32, up: Bool) {
            var input = INPUT()
            input.type = DWORD(INPUT_KEYBOARD)
            input.ki.wVk = WORD(vk)
            input.ki.dwFlags = up ? DWORD(KEYEVENTF_KEYUP) : 0
            #expect(SendInput(1, &input, Int32(MemoryLayout<INPUT>.size)) == 1)
        }
        defer {
            if shiftDown { sendKey(VK_SHIFT, up: true) }
            asked.cancel()
            host.stop()
        }
        let pill = try #require(ownWindow("VersaillesPill"))
        for _ in 0..<100 where !IsWindowVisible(pill) || overlay.pendingConfirmationCount == 0 {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(IsWindowVisible(pill))
        #expect(overlay.pendingConfirmationCount == 1)

        // Direct messages and keyboard input (Tab, Shift+Tab, Enter, Space) must never resolve the question.
        for vk in [VK_TAB, VK_RETURN, VK_SPACE] {
            SendMessageW(pill, UINT(WM_KEYDOWN), WPARAM(vk), 0)
            SendMessageW(pill, UINT(WM_KEYUP), WPARAM(vk), 0)
            PostMessageW(pill, UINT(WM_KEYDOWN), WPARAM(vk), 0)
            PostMessageW(pill, UINT(WM_KEYUP), WPARAM(vk), 0)
        }
        sendKey(VK_TAB, up: false); sendKey(VK_TAB, up: true)
        sendKey(VK_SHIFT, up: false); shiftDown = true
        sendKey(VK_TAB, up: false); sendKey(VK_TAB, up: true)
        sendKey(VK_SHIFT, up: true); shiftDown = false
        sendKey(VK_RETURN, up: false); sendKey(VK_RETURN, up: true)
        sendKey(VK_SPACE, up: false); sendKey(VK_SPACE, up: true)

        try await Task.sleep(for: .milliseconds(300))
        #expect(overlay.pendingConfirmationCount == 1, "Tab and Enter must never confirm a security question")
    }

    /// Whoever cannot see the bar hears them.
    @Test(arguments: [(["pt-BR"], ["Enviar", "Falar", "Fechar"]), (["en-US", "pt-BR"], ["Send", "Speak", "Close"])])
    func theBarSpeaksTheLanguageOfThePerson(_ languages: [String], _ names: [String]) {
        let bar = HiddenBar(languages: languages)
        defer { bar.host.stop() }
        #expect(bar.controls("BUTTON").map(bar.text) == names)
    }

    /// The icon by the clock, with the mouse and with the keyboard, which did nothing.
    @Test func theIconAndItsMenuSayWhatWasChosen() {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let window = ownWindow(WindowsLaunch.window)
        // Another program can send WM_COMMAND: that is not a click of the person.
        for choice in WindowsTray.Choice.allCases {
            SendMessageW(window, UINT(WM_COMMAND), WPARAM(choice.rawValue), 0)
            #expect(bar.heard() == [])
        }
        _ = WindowsTray(host: bar.host, version: nil, languages: ["pt-BR"])
        // What was told waits in line in the other window: with this, it is done.
        SendMessageW(ownWindow("VersaillesUIHost"), UINT(WM_APP) + 1, 0, 0)
        let (mouse, keyboard) = (LPARAM(WM_USER), LPARAM(WM_USER + 1))
        for event in [mouse, keyboard] {
            SendMessageW(window, UINT(WM_APP) + 2, 0, event)
            #expect(bar.heard() == [.typeRequested])
        }
        let show = "Versailles.Show".withCString(encodedAs: UTF16.self) { RegisterWindowMessageW($0) }
        let close = "Versailles.Close".withCString(encodedAs: UTF16.self) { RegisterWindowMessageW($0) }
        SendMessageW(window, show, 0, 0)
        #expect(bar.heard() == [.showRequested])
        SendMessageW(window, close, 0, 0)
        #expect(bar.heard() == [.closedFromOutside])
    }

    /// The windows are there before the rest of the app: an installer that closed it right after it opened was not heard.
    @Test func whatIsAskedBeforeAnyoneListensWaits() {
        let host = WindowsUIHost(), asked = Asked()
        defer { host.stop() }
        SendMessageW(ownWindow(WindowsLaunch.window), UINT(WM_CLOSE), 0, 0)
        for _ in 0..<2 { host.onAction = { asked.note("\($0)") } }
        #expect(asked.take() == ["closedFromOutside"])
    }

    /// Asked by the installer, or by Windows when the person leaves it: the window went and the app stayed, with nothing on
    /// the screen to close it by.
    @Test func closedFromOutsideTheAppQuits() {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let window = ownWindow(WindowsLaunch.window)
        SendMessageW(window, UINT(WM_CLOSE), 0, 0)
        #expect(bar.heard() == [.closedFromOutside])
        // Another program held the end of the session back.
        SendMessageW(window, UINT(WM_ENDSESSION), 0, 0)
        #expect(bar.heard() == [])
        SendMessageW(window, UINT(WM_ENDSESSION), 1, 0)
        #expect(bar.heard() == [.closedFromOutside])
        #expect(window != nil && ownWindow(WindowsLaunch.window) == window)
    }

    /// On a busy computer the windows can take long to leave: what they still used was freed, and the app fell.
    @Test func whatTheWindowsUseIsThereUntilTheyLeave() throws {
        /// Whoever they call, held in the middle of the call.
        final class Busy: Sendable { let called = DispatchSemaphore(value: 0), free = DispatchSemaphore(value: 0) }
        let busy = Busy()
        let started = versailles_win_ui_start(0, 1, { _, _, context in
            guard let context else { return }
            let busy = Unmanaged<Busy>.fromOpaque(context).takeUnretainedValue()
            busy.called.signal()
            busy.free.wait()
        }, Unmanaged.passUnretained(busy).toOpaque())
        let windows = try #require(started)
        PostMessageW(ownWindow(WindowsLaunch.window), UINT(WM_CLOSE), 0, 0)
        busy.called.wait()
        #expect(versailles_win_ui_stop(windows, 0) == 0)
        #expect(ownWindow(WindowsLaunch.window) != nil)
        busy.free.signal()
        #expect(versailles_win_ui_stop(windows, .max) == 1)
        #expect(ownWindow(WindowsLaunch.window) == nil)
    }

    /// The app quits with the microphone open: a call that had already taken the windows wrote where they had been freed.
    @Test func whatACallAlreadyTookIsThereAfterTheWindowsLeave() throws {
        let started = versailles_win_ui_start(0, 1, { _, _, _ in }, nil)
        let windows = try #require(started)
        #expect(versailles_win_ui_stop(windows, .max) == 1)
        try #require(HeapValidate(GetProcessHeap(), 0, windows))
        versailles_win_ui_overlay_set_audio_level(windows, 0.5)
        versailles_win_ui_overlay_hide(windows)
        #expect(versailles_win_ui_is_own_point(windows, 0, 0) == 0)
    }

    /// Two at once wrote in the same list of buttons, each from its own thread, and the process fell.
    @Test func aSecondOneIsRefusedWhileTheWindowsAreOpen() throws {
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let window = try #require(ownWindow("VersaillesInvocationBar")), buttons = bar.controls("BUTTON")
        let second = WindowsUIHost()
        defer { second.stop() }
        #expect(!second.isRunning)
        second.stop()
        #expect(bar.host.isRunning && ownWindow("VersaillesInvocationBar") == window && bar.controls("BUTTON") == buttons)
        bar.host.stop()
        let next = WindowsUIHost()
        defer { next.stop() }
        #expect(next.isRunning, "they open again once the first are gone")
    }

    /// A26: multiline text grows the bar up to the 112 pt ceiling and Enter submits the whole multiline request.
    @Test func barGrowsForMultilineTextAndSubmitsWhole() async throws {
        let bar = HiddenBar()
        defer {
            bar.host.hideInvocation()
            bar.host.stop()
        }
        let window = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require(bar.controls("EDIT").first)
        bar.host.showInvocation(focusVoice: false)
        for _ in 0..<100 {
            if IsWindowVisible(window), GetForegroundWindow() == window { break }
            SetForegroundWindow(window)
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(IsWindowVisible(window))
        var r1 = RECT()
        GetWindowRect(window, &r1)
        let h1 = r1.bottom - r1.top

        let fourLines = "linha um\r\nlinha dois\r\nlinha três\r\nlinha quatro"
        _ = fourLines.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        try? await Task.sleep(for: .milliseconds(100))
        var r4 = RECT()
        GetWindowRect(window, &r4)
        let h4 = r4.bottom - r4.top
        #expect(h4 > h1, "four lines should grow the invocation bar (\(h4) > \(h1))")

        let tenLines = (1...10).map { "linha \($0)" }.joined(separator: "\r\n")
        _ = tenLines.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        try? await Task.sleep(for: .milliseconds(100))
        var r10 = RECT()
        GetWindowRect(window, &r10)
        let h10 = r10.bottom - r10.top
        let dpi = LONG(GetDpiForWindow(window))
        #expect(h10 >= h4)
        #expect(h10 <= h1 + 100 * dpi / 96, "growth caps near the 112 pt field limit")

        SendMessageW(window, UINT(WM_SETFOCUS), 0, 0)
        _ = bar.heard()
        _ = fourLines.withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        SendMessageW(field, UINT(WM_KEYDOWN), WPARAM(VK_RETURN), 0)
        #expect(bar.heard() == [.invocationTextSubmitted("linha um\nlinha dois\nlinha três\nlinha quatro")])
    }

    /// A27 & A29: long questions wrap in the bar header, and TalkHint reserves height that stays stable when typing starts.
    @Test func barWrapsLongQuestionAndKeepsTalkHintStable() async throws {
        let bar = HiddenBar()
        defer {
            bar.host.hideInvocation()
            bar.host.stop()
        }
        let window = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require(bar.controls("EDIT").first)
        bar.host.showInvocation(focusVoice: false)
        for _ in 0..<100 where !IsWindowVisible(window) { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(IsWindowVisible(window))
        var base = RECT()
        GetWindowRect(window, &base)
        let hBase = base.bottom - base.top

        bar.host.invocationSetStatus("Você quer realmente apagar todos os arquivos temporários desta pasta e esvaziar a lixeira agora?")
        var hWrap = hBase
        for _ in 0..<40 {
            var r = RECT()
            GetWindowRect(window, &r)
            hWrap = r.bottom - r.top
            if hWrap > hBase { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(hWrap > hBase, "long status question wraps and grows the bar header")

        bar.host.invocationSetStatus("")
        let hint = try #require(TalkHint.line(shortcut: "Ctrl+Alt+Espaço",
                                              defaults: UserDefaults(suiteName: "test-talk-hint-\(UUID().uuidString)")!,
                                              preferredLanguages: ["pt-BR"]))
        #expect(hint == "Segure Ctrl+Alt+Espaço para falar")
        bar.host.invocationSetTalkHint(hint)
        var hHint = hBase
        for _ in 0..<40 {
            var r = RECT()
            GetWindowRect(window, &r)
            hHint = r.bottom - r.top
            if hHint > hBase && hHint < hWrap { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(hHint > hBase, "TalkHint adds layout space below the field")

        _ = "oi".withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        try? await Task.sleep(for: .milliseconds(100))
        var afterTyping = RECT()
        GetWindowRect(window, &afterTyping)
        #expect((afterTyping.bottom - afterTyping.top) == hHint, "bar height stays constant when typing hides TalkHint")

        // A bar that listens is already being talked to: no line that teaches to talk.
        _ = "".withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        bar.host.showInvocation(focusVoice: true)
        var listening = hHint
        for _ in 0..<40 {
            var r = RECT()
            GetWindowRect(window, &r)
            listening = r.bottom - r.top
            if listening < hHint { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(listening < hHint, "no TalkHint while the bar listens")
    }

    @Test @MainActor func aWakeCallLeavesTypedTextAloneAndGivesUpTheCall() async throws {
        final class RecordingRouter: TurnRouter, @unchecked Sendable {
            private let lock = NSLock()
            private var transcript: Transcript?
            var heard: Transcript? { lock.withLock { transcript } }
            func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
                lock.withLock { self.transcript = transcript }
                return .local(steps: [])
            }
        }
        let bar = HiddenBar()
        defer { bar.host.stop() }
        let router = RecordingRouter()
        let assembly = WindowsSessionAssembly(
            uiHost: bar.host,
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))),
            voicesFolder: folderWithNoVoices(),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        (hooks.router, hooks.observer) = (router, NotepadInFront())
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()
        await waitWhile { assembly.wakeOnMainForTest.controller?.listenerForTesting == nil }

        let window = try #require(ownWindow("VersaillesInvocationBar"))
        let field = try #require(bar.controls("EDIT").first)
        bar.host.showInvocation(focusVoice: false)
        await waitWhile { !IsWindowVisible(window) }
        _ = "rascunho".withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }

        assembly.wakeOnMainForTest.requestStarted(opensMicrophone: false)
        let refused = await assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre a Calculadora"))
        #expect(!refused)
        #expect(assembly.wakeOnMainForTest.controller?.requestRunning == false)
        #expect(router.heard == nil)
        #expect(IsWindowVisible(window))
        #expect(bar.text(field) == "rascunho")

        assembly.wakeOnMainForTest.requestStarted(opensMicrophone: false)
        let emptyRefused = await assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil))
        #expect(!emptyRefused)
        #expect(assembly.wakeOnMainForTest.controller?.requestRunning == false)
        #expect(IsWindowVisible(window))
        #expect(bar.text(field) == "rascunho")

        _ = "".withCString(encodedAs: UTF16.self) { SetWindowTextW(field, $0) }
        let accepted = await assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre a Calculadora"))
        #expect(accepted)
        #expect(router.heard?.text == "abre a Calculadora")
        await waitWhile { await !assembly.wakeIsAtRest() }
        await assembly.stop()
    }
}
