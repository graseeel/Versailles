import CWinNative
import CWinUIA
import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// One action delivered by the native Win32 shell (tray menu, global hotkey,
/// invocation bar, settings window, pill buttons).
public enum WindowsUIAction: Sendable, Equatable {
    /// Pill "Parar" button or tray "Parar".
    case stopRequested
    /// Pill confirmation card button; `requestID` matches `ConfirmationRequest.id`.
    case confirmationResolved(requestID: String, approved: Bool)
    /// The shortcut of the bar (`setShortcut`).
    case hotkeyPressed
    /// Tray "Ativar escuta".
    case listenRequested
    /// Text submitted in the invocation bar.
    case invocationTextSubmitted(String)
    /// Invocation bar "Falar" button.
    case invocationVoiceToggle
    /// The icon by the clock, or "Digitar comando…" in its menu.
    case typeRequested
    /// Tray "Configurações…", or the app was opened again.
    case openSettings
    /// Tray "Assistente inicial…".
    case openOnboarding
    /// Tray "Relatar falha…".
    case openReport
    /// Tray "Sair".
    case quitRequested
    /// Tray: look, restart, or open the page of a new version.
    case updateRequested
    /// Tray: the line that says it was updated.
    case updateSeen
    /// The installer, the uninstaller, or the end of the session of Windows.
    case closedFromOutside
    /// The session was unlocked: a good moment to look for a new version.
    case personReturned
    /// A second launch: show the app.
    case showRequested
    /// Invocation bar cancelled with Esc.
    case invocationCancelled
    /// The bar that was listening is typed into or closed.
    case invocationListeningStopped
    /// The bar came, by the shortcut or from the icon.
    case invocationOpened
    /// Nobody is at the computer any more: it was locked, went to sleep or has another user.
    case personLeft
    /// Something done in the Settings window: `"id\tvalue"`.
    case settingsChanged(String)
    /// The person's pointer on a whole answer.
    case answer(AnswerPointer)
    /// Pill "Tentar de novo" / "Try Again" button on an error.
    case retryRequested
    /// The Windows clock, time zone or regional format changed.
    case systemTimeChanged
    /// The person closed the microphone left open after a request.
    case openWindowClosed

    public enum AnswerPointer: String, Sendable {
        case over, away, scrolled
    }
}

/// How the field of the bar is. Never what is written in it.
enum InvocationField: String, Sendable {
    /// Nothing in it, with the keyboard.
    case blank
    /// Typed into, and there is still nothing to read in it.
    case touched
    /// Nothing in it, and the keyboard is in another window.
    case left
    case written
    /// The bar is closed.
    case gone

    var isBlank: Bool { self == .blank || self == .touched || self == .left }
}

/// Owns the native Win32 UI thread created by `versailles_win_ui_start`.
///
/// Every `versailles_win_ui_*` entry point is safe to call from any thread:
/// the native side funnels calls through a mutex-protected command queue on
/// its dedicated UI thread. The action callback arrives on that UI thread, so
/// `onAction` handlers must hop to a `Task` before touching actors.
public final class WindowsUIHost: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var opaqueContext: UnsafeMutableRawPointer?
    private var handler: (@Sendable (WindowsUIAction) -> Void)?
    /// What came before anyone listened. The windows are there first: an installer that closed the app right after it opened
    /// was not heard.
    private var early: [WindowsUIAction] = []
    /// The `@` list of the bar, and where its apps come from. Both under `lock`.
    private var mentionPicker = WindowsMentionPicker()
    private var mentionApps: (@Sendable () -> [InstalledApp])?

    /// Invoked on the native UI thread for every shell action.
    public var onAction: (@Sendable (WindowsUIAction) -> Void)? {
        get { lock.withLock { handler } }
        set {
            let missed = lock.withLock { () -> [WindowsUIAction] in
                handler = newValue
                defer { if newValue != nil { early = [] } }
                return newValue == nil ? [] : early
            }
            for action in missed { newValue?(action) }
        }
    }

    /// Called on the thread of the keys. Hand each phase and its time to WindowsHoldToTalk without waiting for the UI.
    /// With no listener the shortcut simply toggles the bar.
    public var onShortcut: (@Sendable (ShortcutPhase, UInt64) -> Void)? {
        get { lock.withLock { shortcutHandler } }
        set { lock.withLock { shortcutHandler = newValue } }
    }
    private var shortcutHandler: (@Sendable (ShortcutPhase, UInt64) -> Void)?

    /// The field of the bar changed. On the native UI thread.
    var onInvocationField: (@Sendable (InvocationField) -> Void)? {
        get { lock.withLock { fieldHandler } }
        set { lock.withLock { fieldHandler = newValue } }
    }
    private var fieldHandler: (@Sendable (InvocationField) -> Void)?
    private var shortcut: WindowsGlobalShortcut?
    /// Only for the test that a refused replacement leaves the previous listener working.
    var shortcutForTest: WindowsGlobalShortcut? { shortcut }
    private var presenceListeners: [Foundation.UUID: @Sendable (SessionPresence.Signal) -> Void] = [:]
    private let narration: WindowsNarration?

    /// - Parameter enableShell: with the tray icon. Everything else exists either way.
    public init(enableShell: Bool = false, languages: [String] = Locale.preferredLanguages,
                narration: WindowsNarration? = nil) {
        if narration == nil {
            self.narration = WindowsNarration { surface, text in
                guard let window = Self.ownWindow(surface == .pill ? "VersaillesPill" : "VersaillesInvocationBar") else { return }
                _ = text.withCString { versailles_uia_notify(UInt(bitPattern: window), $0) }
            }
        } else {
            self.narration = narration
        }
        shortcut = WindowsGlobalShortcut { [weak self] _, phase, at in
            guard let handler = self?.onShortcut else { return false }
            handler(phase, at)
            return true
        }
        let retained = Unmanaged.passRetained(self)
        let portuguese = appText("pt", "en", preferredLanguages: languages) == "pt"
        let started = versailles_win_ui_start(enableShell ? 1 : 0, portuguese ? 1 : 0, Self.actionCallback, retained.toOpaque())
        lock.withLock {
            if let started {
                handle = started
                opaqueContext = retained.toOpaque()
            }
        }
        if started != nil {
            versailles_win_keys_set_presence_callback(Self.presenceCallback, retained.toOpaque())
        } else {
            WindowsTrace.log("windows: not opened, this process has them open already or Windows refused the thread")
            retained.release()
        }
    }

    /// Registers a listener for session presence signals (lock, unlock, sleep, wake, display, user switch).
    @discardableResult
    public func addPresenceListener(_ handler: @escaping @Sendable (SessionPresence.Signal) -> Void) -> Foundation.UUID {
        let id = Foundation.UUID()
        lock.withLock { presenceListeners[id] = handler }
        return id
    }

    public func removePresenceListener(_ id: Foundation.UUID) {
        lock.withLock { _ = presenceListeners.removeValue(forKey: id) }
    }

    private static let presenceCallback: versailles_win_presence_callback = { rawSignal, context in
        guard let context, let signal = WindowsUIHost.presenceSignal(for: rawSignal) else { return }
        let host = Unmanaged<WindowsUIHost>.fromOpaque(context).takeUnretainedValue()
        let listeners = host.lock.withLock { Array(host.presenceListeners.values) }
        for listener in listeners { listener(signal) }
    }

    private static func presenceSignal(for code: Int32) -> SessionPresence.Signal? {
        switch Int(code) {
        case VERSAILLES_WIN_PRESENCE_LOCKED: .screenLocked
        case VERSAILLES_WIN_PRESENCE_UNLOCKED: .screenUnlocked
        case VERSAILLES_WIN_PRESENCE_WILL_SLEEP: .willSleep
        case VERSAILLES_WIN_PRESENCE_DID_WAKE: .didWake
        case VERSAILLES_WIN_PRESENCE_DISPLAY_OFF: .displayOff
        case VERSAILLES_WIN_PRESENCE_DISPLAY_ON: .displayOn
        case VERSAILLES_WIN_PRESENCE_SESSION_RESIGNED: .sessionResigned
        case VERSAILLES_WIN_PRESENCE_SESSION_ACTIVATED: .sessionActivated
        default: nil
        }
    }

    deinit {
        stop()
    }

    /// One of our own top-level windows with that class, never another process's window.
    private static func ownWindow(_ className: String) -> HWND? {
        var window: HWND?, pid = DWORD(0)
        while true {
            window = className.withCString(encodedAs: UTF16.self) { FindWindowExW(nil, window, $0, nil) }
            guard let window else { return nil }
            GetWindowThreadProcessId(window, &pid)
            if pid == GetCurrentProcessId() { return window }
        }
    }

    private func announce(_ text: String?, on surface: WindowsNarration.Surface) {
        narration?.show(text, on: surface)
    }

    private static let actionCallback: versailles_win_ui_action_callback = { actionID, payload, context in
        guard let context else { return }
        let host = Unmanaged<WindowsUIHost>.fromOpaque(context).takeUnretainedValue()
        host.dispatch(actionID: Int(actionID), payload: payload)
    }

    private func dispatch(actionID: Int, payload: UnsafePointer<CChar>?) {
        let text = payload.map { String(cString: $0) } ?? ""
        let action: WindowsUIAction
        switch actionID {
        case 1: action = .stopRequested
        case 2: action = .confirmationResolved(requestID: text, approved: true)
        case 3: action = .confirmationResolved(requestID: text, approved: false)
        case 4: action = .hotkeyPressed
        case 5: action = .invocationTextSubmitted(text)
        case 6: action = .invocationVoiceToggle
        case 9: action = .closedFromOutside
        case 12: action = .invocationCancelled
        case 13: action = .invocationListeningStopped
        case 14:
            lock.withLock { mentionPicker.reset() }
            action = .invocationOpened
        case 15: action = .personLeft
        case 16: action = .settingsChanged(text)
        case 17:
            guard let choice = Int32(text).flatMap(WindowsTray.Choice.init) else { return }
            action = choice.action
        case 18:
            guard let pointer = WindowsUIAction.AnswerPointer(rawValue: text) else { return }
            action = .answer(pointer)
        case 19: action = .retryRequested
        case 20: action = .personReturned
        case 21: action = .showRequested
        case 22: action = .systemTimeChanged
        case 23: action = .openWindowClosed
        case 24:
            if let field = InvocationField(rawValue: text) { onInvocationField?(field) }
            return
        case 25: return mentionField(text)
        case 26: return mentionKey(text)
        default: return
        }
        let heard = lock.withLock { () -> (@Sendable (WindowsUIAction) -> Void)? in
            if handler == nil, early.count < 8 { early.append(action) }
            return handler
        }
        heard?(action)
    }

    /// False once `stop()` ran or when the native thread failed to start.
    public var isRunning: Bool {
        lock.withLock { handle != nil }
    }

    /// Stops the native UI thread and releases the retained context. Idempotent.
    public func stop() {
        let (handle, context) = lock.withLock { () -> (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) in
            let pair = (self.handle, self.opaqueContext)
            self.handle = nil
            self.opaqueContext = nil
            self.presenceListeners.removeAll()
            return pair
        }
        if let handle {
            versailles_win_keys_set_presence_callback(nil, nil)
            // However long it takes: what its thread still uses goes next. Whoever cannot wait ends the process, as the app does.
            versailles_win_ui_stop(handle, .max)
        }
        if let context {
            Unmanaged<WindowsUIHost>.fromOpaque(context).release()
        }
    }

    // MARK: - The `@` list of the bar

    /// The apps that `@` offers in the bar.
    public func offerMentions(_ apps: @escaping @Sendable () -> [InstalledApp]) {
        lock.withLock { mentionApps = apps }
    }

    /// What was tagged with `@` and is still in `text`, to go with the request.
    public func mentions(in text: String) -> [MentionedApplication] {
        lock.withLock { mentionPicker.mentions(in: text) }
    }

    /// `"caret\ttext"`: what is in the field of the bar.
    private func mentionField(_ payload: String) {
        let parts = payload.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let caret = Int(parts[0]) else { return }
        let apps = lock.withLock { mentionApps }
        showMentions { picker in
            picker.typed(String(parts[1]), caret: caret) { apps?() ?? [] }
            return nil
        }
    }

    /// A key or the pointer on the list: `"up"`, `"down"`, `"dismiss"`, `"take"`, `"mark\t<row>"` or `"take\t<row>"`.
    private func mentionKey(_ payload: String) {
        let parts = payload.split(separator: "\t")
        let row = parts.count == 2 ? Int(parts[1]) : nil
        showMentions { picker in
            switch parts.first {
            case "up": picker.move(-1)
            case "down": picker.move(1)
            case "mark": if let row { picker.mark(row) }
            case "dismiss": _ = picker.dismiss()
            case "take": return picker.take(row)
            default: break
            }
            return nil
        }
    }

    /// `change` returns the field's new text and caret when an app was tagged.
    private func showMentions(_ change: (inout WindowsMentionPicker) -> (text: String, caret: Int)?) {
        let (tagged, picker) = lock.withLock { (change(&mentionPicker), mentionPicker) }
        let tags = picker.tags.map { String(decoding: WindowsMentionPicker.written($0), as: UTF16.self) }.joined(separator: "\n")
        let rows = picker.suggestions.map { "\($0.displayName)\t\($0.path)" }.joined(separator: "\n")
        withHandle { handle in
            if let tagged { versailles_win_ui_mention_take(handle, tagged.text, Int32(tagged.caret), tags) }
            versailles_win_ui_mention_list(handle, tags, rows, Int32(picker.selected), picker.isOpen ? 1 : 0)
        }
    }

    private func withHandle(_ body: (UnsafeMutableRawPointer) -> Void) {
        lock.lock()
        let handle = self.handle
        lock.unlock()
        guard let handle else { return }
        body(handle)
    }

    // MARK: - Overlay

    /// `stateCode`: 0=idle, 1=listening, 2=thinking, 3=acting,
    /// 4=awaitingConfirmation, 5=speaking, 6=interrupted, 7=error.
    public func overlayShow(stateCode: Int, title: String? = nil, detail: String? = nil) {
        let state: AgentState? = stateCode == 6 ? .interrupted : stateCode == 7 ? .error : nil
        let hold = state.flatMap { PillReadingTime.hold(for: $0, detail: detail) }
        withHandle { versailles_win_ui_overlay_show($0, Int32(stateCode), title, detail, Self.milliseconds(hold ?? .zero)) }
        let fallback: String? = switch stateCode {
        case 1: AgentState.listening.dobraTitle
        case 2: AgentState.thinking.dobraTitle
        case 3: AgentState.acting.dobraTitle
        case 5: appText("Falando", "Speaking")
        case 6: AgentState.interrupted.dobraTitle
        case 7: AgentState.error.dobraTitle
        default: nil
        }
        let spoken = [detail, title, fallback].first {
            guard let text = $0 else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? nil
        announce(spoken, on: .pill)
    }

    /// Something short from the app itself, with nothing going on: read once, it leaves by itself. False when the place is
    /// taken.
    func overlayNotice(title: String, text: String) -> Bool {
        var shown = false
        withHandle { shown = versailles_win_ui_overlay_notice($0, title, text, Self.milliseconds(PillReadingTime.error)) != 0 }
        if shown { announce("\(title). \(text)", on: .pill) }
        return shown
    }

    private static func milliseconds(_ duration: Duration) -> Int32 { Int32(duration / .milliseconds(1)) }

    public func setAudioLevel(_ level: Float) {
        withHandle { versailles_win_ui_overlay_set_audio_level($0, level) }
    }

    /// `style`: 0=outline, 1=fill, 2=pulse.
    public func overlayHighlight(x: Double, y: Double, width: Double, height: Double, style: Int) {
        withHandle { versailles_win_ui_overlay_highlight($0, x, y, width, height, Int32(style)) }
    }

    public func overlayPointerIntent(x: Double, y: Double) {
        withHandle { versailles_win_ui_overlay_pointer_intent($0, x, y) }
    }

    /// `mode`: 0=hidden, 1=moving, 2=clicking, 3=typing. `settled` starts the small idle float.
    public func pointerUpdate(x: Double, y: Double, mode: Int, angle: Double = 0, settled: Bool = false) {
        withHandle { versailles_win_ui_pointer_update($0, x, y, Int32(mode), angle, settled ? 1 : 0) }
    }

    public func overlayConfirm(requestID: String, summary: String, risk: String, timeoutSeconds: Int) {
        withHandle {
            versailles_win_ui_overlay_confirm($0, requestID, summary, risk, Int32(timeoutSeconds))
        }
        announce(summary, on: .pill)
    }

    public func overlayConfirmHint(_ text: String) {
        withHandle { versailles_win_ui_overlay_confirm_hint($0, text) }
        announce(text, on: .pill)
    }

    public func overlayConfirmInvitation(_ text: String?) {
        withHandle { versailles_win_ui_overlay_confirm_invitation($0, text) }
        announce(text, on: .pill)
    }

    public func overlayAnswer(_ text: String, isComplete: Bool) {
        withHandle { versailles_win_ui_overlay_answer($0, text, isComplete ? 1 : 0) }
        if isComplete { announce(text, on: .pill) }
    }

    /// The time to read a whole answer is over.
    func overlayAnswerRead() {
        withHandle { versailles_win_ui_overlay_answer_read($0) }
    }

    /// Partial or final words being heard right now while listening (invocation bar or listening pill).
    public func overlayLiveWords(_ words: String) {
        withHandle { versailles_win_ui_overlay_live_words($0, words) }
    }

    /// Open-microphone indicator (A12): countdown ring, live words or explanation, close button.
    /// `ofTheSession`: it is the session that listens, and the pill's next state takes this away too.
    public func overlayOpenMicrophone(remaining: Int, total: Int, face: OpenWindowHearing.Face = .ready, ofTheSession: Bool = false) {
        let (code, text): (Int32, String?) = switch face {
        case .ready: (0, nil)
        case .words(let words): (1, words)
        case .explanation(let line): (2, line)
        }
        withHandle { versailles_win_ui_overlay_microphone($0, Int32(remaining), Int32(total), code, text, ofTheSession ? 1 : 0) }
    }

    /// Hides the open-microphone indicator.
    public func hideOpenMicrophone() {
        withHandle { versailles_win_ui_overlay_microphone($0, 0, 0, 0, nil, 0) }
    }

    /// Shows "Ainda transcrevendo / Esc cancela" (A30): thinking ring, stop button, and Esc cancels.
    public func overlayTranscribing() {
        withHandle { versailles_win_ui_overlay_transcribing($0) }
        announce(appText("Ainda transcrevendo. Esc cancela.", "Still transcribing. Esc cancels."), on: .pill)
    }

    public func overlayHide() {
        withHandle { versailles_win_ui_overlay_hide($0) }
        narration?.hide(.pill)
    }

    /// True when `(x, y)` lands on one of our overlay windows (pill, card,
    /// invocation bar). Clicks there must not count as user activity.
    public func isOwnPoint(x: Double, y: Double) -> Bool {
        lock.lock()
        let handle = self.handle
        lock.unlock()
        guard let handle else { return false }
        return versailles_win_ui_is_own_point(handle, x, y) != 0
    }

    /// The icon by the clock and its menu, as `versailles_win_ui_set_tray` reads them.
    func setTray(look: Int, tip: String, menu: String) {
        withHandle { versailles_win_ui_set_tray($0, Int32(look), tip, menu) }
    }

    // MARK: - Invocation bar & settings

    public func showInvocation(focusVoice: Bool) {
        withHandle { versailles_win_ui_show_invocation($0, focusVoice ? 1 : 0) }
        narration?.hide(.invocationBar)
    }

    /// Words were heard: the bar leaves, so the request finds the person's app in front. False when the person is typing.
    func invocationGivesWay() -> Bool {
        var free = true
        withHandle { free = versailles_win_ui_invocation_give_way($0) != 0 }
        return free
    }

    public func hideInvocation() {
        withHandle { versailles_win_ui_hide_invocation($0) }
        narration?.hide(.invocationBar)
    }

    public func invocationSetStatus(_ status: String) {
        withHandle { versailles_win_ui_invocation_set_status($0, status) }
        announce(status, on: .invocationBar)
    }

    /// Optional hint under the typing field teaching hold-to-talk (A29); `nil` or empty removes it.
    public func invocationSetTalkHint(_ hint: String?) {
        withHandle { versailles_win_ui_invocation_set_talk_hint($0, hint) }
    }

    /// Computes and applies the `TalkHint` line for `shortcut`, using the shared `VersaillesRuntime.TalkHint` rule.
    public func applyTalkHint(shortcut: String?, defaults: UserDefaults = .standard,
                              preferredLanguages: [String] = Locale.preferredLanguages) {
        invocationSetTalkHint(TalkHint.line(shortcut: shortcut, defaults: defaults, preferredLanguages: preferredLanguages))
    }

    /// The theme of the bar, the pill and the answer.
    public func setTheme(_ theme: PillTheme) {
        withHandle { versailles_win_ui_set_theme($0, theme == .liquidGlass ? 0 : theme == .dark ? 1 : 2) }
    }

    /// Overrides high-contrast detection (`nil` follows Windows `SPI_GETHIGHCONTRAST`).
    func setHighContrast(_ enabled: Bool?) {
        let mode: Int32 = enabled == nil ? -1 : (enabled == true ? 1 : 0)
        withHandle { versailles_win_ui_set_high_contrast($0, mode) }
    }

    /// Opens Settings, or brings it to the front with what was typed in it. `section`: nil keeps the one it shows.
    /// `hidden`: beyond every screen and never active, for tests.
    func openSettings(_ description: String, section: SettingsSection?, hidden: Bool = false) {
        withHandle { versailles_win_ui_open_settings($0, description, section?.rawValue, hidden ? 1 : 0) }
    }

    /// Does nothing while Settings is closed.
    func updateSettings(_ description: String) {
        withHandle { versailles_win_ui_update_settings($0, description) }
    }

    /// Closes Settings / setup if open.
    func closeSettings() {
        withHandle { versailles_win_ui_close_settings($0) }
    }

    /// The keys that open the bar. False when another program has them: the ones before stay. `name`: what the bar shows.
    func setShortcut(_ shortcut: WindowsShortcut, name: String) -> Bool {
        guard let handle = lock.withLock({ handle }), let listener = self.shortcut else { return false }
        let context = Unmanaged.passUnretained(listener).toOpaque()
        listener.offer(chord: shortcut.physicalModifiers == nil ? nil : shortcut)
        if let physical = shortcut.physicalModifiers {
            return versailles_win_ui_set_modifier_chord(handle, UInt32(physical.rawValue), name, WindowsGlobalShortcut.callback,
                                                        context, WindowsGlobalShortcut.accepted, context) != 0
        }
        return versailles_win_ui_set_hotkey(handle, shortcut.modifiers, shortcut.key, name, WindowsGlobalShortcut.callback,
                                            context, WindowsGlobalShortcut.accepted, context) != 0
    }
}

/// The agent's floating UI: status pill, highlights, pointer guide and
/// interactive confirmations, backed by `WindowsUIHost`.
///
/// In `headless` mode (or with no host) every visual call is a no-op, but
/// `requestConfirmation` still suspends until resolved or expired so the
/// coordinator's own timeout semantics are preserved.
public final class WindowsOverlay: Overlay, @unchecked Sendable {
    private let lock = NSLock()
    private let host: WindowsUIHost?
    private let headless: Bool
    /// Called when the pill's stop button (or tray "Parar") arrives
    /// through `handleAction`.
    public let onStop: (@Sendable () -> Void)?
    /// Called when the error pill's "Tentar de novo" button arrives through `handleAction`.
    public let onRetry: (@Sendable () -> Void)?
    /// The Mac's gate, as it is: one question at a time, none expired, blocked or with nothing to ask, and only a yes in time.
    @MainActor private lazy var gate = ConfirmationGate()
    private var presentedQuestion: Foundation.UUID?
    /// Which showing of that question is on the screen.
    private var presentedToken: Foundation.UUID?
    private var invitation: (question: Foundation.UUID, text: String)?
    private var currentHint: String?
    /// What the held shortcut hears, in the place of the hint.
    private var answerWords: String?
    private var onAnswer: (@Sendable (String) -> Void)?
    /// How long the answer on the screen still stays.
    private var reading = AnswerReadingTime()
    private var answerExpiry: Task<Void, Never>?

    public init(host: WindowsUIHost? = nil, headless: Bool = false,
                onStop: (@Sendable () -> Void)? = nil, onRetry: (@Sendable () -> Void)? = nil) {
        self.host = host
        self.headless = headless
        self.onStop = onStop
        self.onRetry = onRetry
    }

    deinit {
        answerExpiry?.cancel()
    }

    // MARK: - Overlay protocol

    public func show(state: AgentState, detail: String?) async {
        if state != .idle && state != .listening {
            lock.withLock { answerExpiry?.cancel(); answerExpiry = nil }
        }
        host?.overlayShow(stateCode: Self.stateCode(for: state), detail: detail.map(Self.drawn))
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        let styleCode: Int32
        switch style {
        case .outline: styleCode = 0
        case .fill: styleCode = 1
        case .pulse: styleCode = 2
        }
        host?.overlayHighlight(
            x: rect.origin.x, y: rect.origin.y,
            width: rect.size.width, height: rect.size.height,
            style: Int(styleCode)
        )
    }

    public func showPointerIntent(at point: Point) async {
        host?.overlayPointerIntent(x: point.x, y: point.y)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await ask(request)
    }

    @MainActor
    private func ask(_ request: ConfirmationRequest) async -> Bool {
        var presentation: Foundation.UUID?
        let approved = await gate.ask(request) { token in
            presentation = token
            present(request, token)
        }
        // A newer question may have taken this one's place: its card stays.
        let wasOnScreen = lock.withLock { () -> Bool in
            guard let presentation, presentedToken == presentation else { return false }
            (presentedQuestion, presentedToken, invitation) = (nil, nil, nil)
            (currentHint, answerWords) = (nil, nil)
            return true
        }
        if wasOnScreen { host?.overlayHide() }
        return approved
    }

    private func present(_ request: ConfirmationRequest, _ token: Foundation.UUID) {
        let invited = lock.withLock { () -> String? in
            (presentedQuestion, presentedToken) = (request.id, token)
            (currentHint, answerWords) = (nil, nil)
            return invitation?.question == request.id ? invitation?.text : nil
        }
        guard !headless else { return }
        host?.overlayConfirm(requestID: request.id.uuidString, summary: Self.drawn(request.onScreen), risk: Self.riskLabel(request.risk),
                             timeoutSeconds: max(1, Int(request.expiresAt.timeIntervalSinceNow.rounded(.up))))
        if let invited { host?.overlayConfirmInvitation(invited) }
    }

    public func showConfirmationHint(_ text: String) async {
        let active = lock.withLock { () -> Bool in
            guard presentedToken != nil else { return false }
            (currentHint, answerWords) = (text, nil)
            return true
        }
        guard active else { return }
        host?.overlayConfirmHint(text)
    }

    public func inviteSpokenAnswer(_ text: String?, to question: Foundation.UUID) async {
        let apply = lock.withLock { () -> Bool in
            invitation = text.map { (question, $0) }
            return presentedQuestion == question
        }
        guard apply, !headless else { return }
        host?.overlayConfirmInvitation(text)
    }

    /// A question waits for its answer on the pill.
    var isAsking: Bool { lock.withLock { presentedQuestion != nil } }

    /// What the held shortcut hears, under the question; nil gives the line back. The question itself does not move.
    func showAnswerWords(_ words: String?) {
        let line = lock.withLock { () -> String? in
            guard presentedQuestion != nil, answerWords != words else { return nil }
            answerWords = words
            return words.map(Self.drawn) ?? currentHint ?? ""
        }
        if let line, !headless { host?.overlayConfirmHint(line) }
    }

    /// The line currently under the question (what is heard, then the hint, take precedence over the invitation).
    var presentedHint: String? {
        lock.withLock {
            guard let question = presentedQuestion else { return nil }
            if let answerWords { return answerWords }
            if let currentHint, !currentHint.isEmpty { return currentHint }
            return invitation?.question == question ? invitation?.text : nil
        }
    }

    public func showAnswer(_ text: String, isComplete: Bool) async {
        guard !text.isEmpty else { return }
        if isComplete {
            lock.withLock { onAnswer }?(text)
        } else {
            lock.withLock { answerExpiry?.cancel(); answerExpiry = nil }
        }
        host?.overlayAnswer(text, isComplete: isComplete)
        if isComplete { countReading { $0 = AnswerReadingTime(characters: text.count) } }
    }

    public func showCourtesy(_ text: String) async {
        guard !text.isEmpty else { return }
        lock.withLock { onAnswer }?(text)
        host?.overlayAnswer(text, isComplete: true)
        countReading { $0 = AnswerReadingTime(lasting: AnswerReadingTime.courtesy) }
    }

    /// An answer is still there to be read, also with the pointer on it.
    var hasAnAnswer: Bool { lock.withLock { answerExpiry != nil && reading.remaining() != .zero } }

    /// The answer leaves when its reading time is over; asked again whenever the pointer stops or restarts it.
    private func countReading(_ change: (inout AnswerReadingTime) -> Void) {
        lock.withLock {
            change(&reading)
            answerExpiry?.cancel()
            guard let left = reading.remaining() else { return }
            answerExpiry = Task { [weak host] in
                do { try await Task.sleep(for: left) } catch { return }
                host?.overlayAnswerRead()
            }
        }
    }

    /// Something short from the app itself, with nothing going on: read once, it leaves by itself. False when the place is
    /// taken.
    public func showNotice(_ title: String, _ text: String) -> Bool {
        host?.overlayNotice(title: Self.drawn(title), text: Self.drawn(text)) ?? false
    }

    /// A test run writes down what the pill answered.
    func watchAnswers(_ answered: @escaping @Sendable (String) -> Void) { lock.withLock { onAnswer = answered } }

    /// Partial or final words being heard right now while listening: drawn live in the bar or listening pill.
    public func showLiveWords(_ words: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        host?.overlayLiveWords(trimmed.isEmpty ? "" : Self.drawn(trimmed))
    }

    /// Open-microphone indicator (A12): countdown ring, words or explanation, close button.
    public func showOpenMicrophone(remaining: Int, total: Int, face: OpenWindowHearing.Face = .ready, ofTheSession: Bool = false) {
        let safeFace: OpenWindowHearing.Face = switch face {
        case .ready: .ready
        case .words(let words): .words(Self.drawn(words))
        case .explanation(let line): .explanation(Self.drawn(line))
        }
        host?.overlayOpenMicrophone(remaining: remaining, total: total, face: safeFace, ofTheSession: ofTheSession)
    }

    /// Hides the open-microphone indicator.
    public func hideOpenMicrophone() {
        host?.hideOpenMicrophone()
    }

    /// Shows "Ainda transcrevendo / Esc cancela" (A30): thinking ring, stop button, and Esc cancels.
    public func showTranscribing() {
        lock.withLock { answerExpiry?.cancel(); answerExpiry = nil }
        host?.overlayTranscribing()
    }

    public func hide() async {
        host?.overlayHide()
    }

    // MARK: - Extras

    /// Live microphone level (0...1) for the pill's listening animation.
    public func setAudioLevel(_ level: Float) {
        host?.setAudioLevel(level)
    }

    /// True when the point is on our own overlay UI; used to filter
    /// `userActivityWithPoint` before it reaches the interrupt detector.
    public func isOwnPoint(_ point: Point) -> Bool {
        host?.isOwnPoint(x: point.x, y: point.y) ?? false
    }

    /// Resolves a pending `requestConfirmation`, exactly once. Called by the
    /// host action routing (`handleAction`) and directly by tests.
    public func resolveConfirmation(id: String, approved: Bool) {
        guard let token = lock.withLock({ presentedQuestion?.uuidString == id ? presentedToken : nil }) else { return }
        Task { @MainActor [weak self] in self?.gate.answer(approved, token: token) }
    }

    /// Routes one `WindowsUIAction` arriving from `WindowsUIHost.onAction`.
    /// Confirmation actions resolve the pending card; the stop action reaches
    /// `onStop`. Everything else is left for the caller's own switch.
    public func handleAction(_ action: WindowsUIAction) {
        switch action {
        case let .confirmationResolved(requestID, approved):
            resolveConfirmation(id: requestID, approved: approved)
        case .stopRequested:
            onStop?()
        case .retryRequested:
            onRetry?()
        case .answer(.over):
            countReading { $0.pause() }
        case .answer(.away):
            countReading { $0.resume() }
        case .answer(.scrolled):
            // Read by the wheel: the time starts over.
            countReading { $0.restart() }
        default:
            break
        }
    }

    /// Number of confirmations still waiting for a resolution (tests/diagnostics).
    public var pendingConfirmationCount: Int {
        lock.withLock { presentedToken == nil ? 0 : 1 }
    }

    /// V59: say no to the question on the screen, never yes. Nil when there is none.
    public func declinePresentedConfirmation() {
        let id = lock.withLock { presentedQuestion?.uuidString }
        guard let id else { return }
        resolveConfirmation(id: id, approved: false)
    }

    // MARK: - Mapping helpers

    /// Words as they may be on the screen: with no key, password, card or identity number.
    static func drawn(_ text: String) -> String {
        PlainPassword.hidden(in: PrivacyRedactor().redactText(Redactor.redact(text)).text)
            .replacingOccurrences(of: "<redacted[a-z:-]*>", with: PlainPassword.mask, options: .regularExpression)
    }

    static func stateCode(for state: AgentState) -> Int {
        switch state {
        case .idle: return 0
        case .listening: return 1
        case .thinking: return 2
        case .acting: return 3
        case .awaitingConfirmation: return 4
        case .interrupted: return 6
        case .error: return 7
        }
    }

    static func riskLabel(_ risk: RiskLevel) -> String {
        switch risk {
        case .none: return "none"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .blocked: return "blocked"
        }
    }
}

/// Pure geometry helpers for multi-monitor overlay placement (A11) and front-window highlight clipping (A14).
enum WindowsOverlayGeometry {
    /// Centers an overlay of width `width` at the top of `workArea` (with `topInset` padding).
    static func pillOrigin(workArea: Rect, width: Double, topInset: Double) -> Point {
        Point(x: workArea.origin.x + (workArea.size.width - width) / 2, y: workArea.origin.y + topInset)
    }

    /// Clips a highlight target rect to the visible portion of `frontWindow` on `monitor`, inset by `10 * scale`
    /// (matching Mac `TargetClip.panel`). Returns nil when less than 10% of the target is visible or too narrow.
    static func clipHighlight(_ target: Rect, frontWindow: Rect, monitor: Rect, scale: Double = 1) -> Rect? {
        func intersect(_ a: Rect, _ b: Rect) -> Rect? {
            let x1 = max(a.origin.x, b.origin.x), y1 = max(a.origin.y, b.origin.y)
            let x2 = min(a.origin.x + a.size.width, b.origin.x + b.size.width)
            let y2 = min(a.origin.y + a.size.height, b.origin.y + b.size.height)
            guard x2 > x1, y2 > y1 else { return nil }
            return Rect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
        }
        guard let region = intersect(frontWindow, monitor),
              region.size.width > 20, region.size.height > 20,
              let overlap = intersect(target, region) else { return nil }
        let targetArea = target.size.width * target.size.height
        let overlapArea = overlap.size.width * overlap.size.height
        guard targetArea > 0, overlapArea >= targetArea * 0.1 else { return nil }
        let inset = 10 * scale
        let safe = Rect(x: region.origin.x + inset, y: region.origin.y + inset,
                        width: region.size.width - 2 * inset, height: region.size.height - 2 * inset)
        guard safe.size.width > 0, safe.size.height > 0,
              let clipped = intersect(target, safe),
              clipped.size.width >= 4 * scale, clipped.size.height >= 4 * scale else { return nil }
        return clipped
    }
}

/// The visible cursor that travels to each point before the real mouse acts,
/// drawn by the native pointer-guide window (`mode` 1=moving, 2=clicking,
/// 3=typing). Never receives input itself.
public actor WindowsPointerGuide: PointerGuide {
    private let host: WindowsUIHost?
    private let readCursor: @Sendable () -> Point?
    private let isReducedMotion: @Sendable () -> Bool
    private let onUpdate: (@Sendable (Double, Double, Int) -> Void)?
    private var current: Point?
    private var trip = 0
    private var typing = false
    private var clicking = false

    public init(host: WindowsUIHost? = nil) {
        self.host = host
        self.readCursor = {
            var pt = POINT()
            return GetCursorPos(&pt) ? Point(x: Double(pt.x), y: Double(pt.y)) : nil
        }
        self.isReducedMotion = {
            var animated: WindowsBool = true
            return SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &animated, 0) && !animated.boolValue
        }
        self.onUpdate = nil
    }

    init(readCursor: @escaping @Sendable () -> Point?,
         isReducedMotion: @escaping @Sendable () -> Bool,
         onUpdate: @escaping @Sendable (Double, Double, Int) -> Void) {
        self.host = nil
        self.readCursor = readCursor
        self.isReducedMotion = isReducedMotion
        self.onUpdate = onUpdate
    }

    private func emit(x: Double, y: Double, mode: Int, angle: Double = 0, settled: Bool = false) {
        host?.pointerUpdate(x: x, y: y, mode: mode, angle: angle, settled: settled)
        onUpdate?(x, y, mode)
    }

    public func travel(to point: Point) async {
        guard !Task.isCancelled else { return }
        trip += 1
        let active = trip
        typing = false
        clicking = false
        let origin = current ?? readCursor() ?? point
        let stationary = origin == point
        let reduced = isReducedMotion()
        if !reduced, !stationary {
            let distance = hypot(point.x - origin.x, point.y - origin.y)
            let steps = max(1, Self.milliseconds(PointerTravel.duration(distance: distance)) / 16)
            let tilt = (point.x - origin.x) / distance
            for step in 1...steps {
                guard active == trip, !Task.isCancelled else { return }
                let t = Self.easedProgress(Double(step) / Double(steps))
                let leanProgress = t <= 0.4 ? t / 0.4 : (1 - t) / 0.6
                draw(at: Point(x: origin.x + (point.x - origin.x) * t,
                               y: origin.y + (point.y - origin.y) * t),
                     angle: -0.06 * tilt * max(0, leanProgress))
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        guard active == trip, !Task.isCancelled else { return }
        draw(at: point, settled: !reduced)
    }

    private func draw(at point: Point, angle: Double = 0, settled: Bool = false) {
        current = point
        emit(x: point.x, y: point.y, mode: typing ? 3 : 1, angle: angle, settled: settled)
    }

    public func click() async {
        guard !Task.isCancelled, !typing, let current else { return }
        clicking = true
        emit(x: current.x, y: current.y, mode: 2)
    }

    public func beginTyping(near point: Point?) async {
        if current == nil, let point {
            await travel(to: point)
        }
        guard !Task.isCancelled, let current else { return }
        clicking = false
        typing = true
        emit(x: current.x, y: current.y, mode: 3)
    }

    public func waitForClickPulse() async {
        guard clicking, !isReducedMotion() else { return }
        do { try await Task.sleep(for: .milliseconds(200)) } catch { }
    }

    public func finish() async {
        trip += 1
        current = nil
        typing = false
        clicking = false
        emit(x: 0, y: 0, mode: 0)
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let components = duration.components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    private static func easedProgress(_ value: Double) -> Double {
        let target = min(1, max(0, value))
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let t = (low + high) / 2
            let x = 3 * 0.22 * pow(1 - t, 2) * t + 3 * 0.78 * (1 - t) * pow(t, 2) + pow(t, 3)
            if x < target { low = t } else { high = t }
        }
        let t = (low + high) / 2
        return 3 * (1 - t) * pow(t, 2) + pow(t, 3)
    }
}
