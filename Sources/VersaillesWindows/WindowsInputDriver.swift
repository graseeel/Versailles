import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import CWinNative

/// Broadcast hub over the `CWinNative` low-level keyboard/mouse hooks.
///
/// The hooks start lazily on the first subscriber across either stream and
/// stop when the last subscriber terminates. The C callback context is an
/// unmanaged retained pointer to this box-free hub; callbacks only ever run
/// on the hook thread, which `versailles_win_hooks_stop` joins before it
/// returns, so delivery after stop is impossible.
final class WindowsUserActivityHub: @unchecked Sendable {
    private let lock = NSLock()
    private var activityContinuations: [Foundation.UUID: AsyncStream<UserInputEvent>.Continuation] = [:]
    private var pointContinuations: [Foundation.UUID: AsyncStream<(UserInputEvent, Point?)>.Continuation] = [:]
    private var hookHandle: UnsafeMutableRawPointer?
    private var hookRetained: UnsafeMutableRawPointer?
    private var hookIncludesMouse = false
    private var watchingKeys = false
    private var lastKeyAt: ContinuousClock.Instant?
    private let agentTag: UInt
    private let now: @Sendable () -> ContinuousClock.Instant

    init(agentTag: UInt, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.agentTag = agentTag
        self.now = now
    }

    var hookState: (hasHook: Bool, includesMouse: Bool) {
        lock.withLock { (hookHandle != nil, hookIncludesMouse) }
    }

    /// Seconds since the person last pressed a non-modifier key (injected and mouse events never count); nil when unknown.
    var secondsSinceLastKey: Double? {
        lock.withLock {
            guard let lastKeyAt else { return nil }
            let elapsed = lastKeyAt.duration(to: now())
            return max(0, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
    }

    deinit {
        stopHooks()
    }

    var userActivity: AsyncStream<UserInputEvent> {
        AsyncStream { continuation in
            let id = Foundation.UUID()
            continuation.onTermination = { [weak self] _ in
                self?.removeActivity(id)
            }
            let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
                activityContinuations[id] = continuation
                return reconcileHooksLocked()
            }
            finishHookTransition(transition)
        }
    }

    var userActivityWithPoint: AsyncStream<(UserInputEvent, Point?)> {
        AsyncStream { continuation in
            let id = Foundation.UUID()
            continuation.onTermination = { [weak self] _ in
                self?.removePoint(id)
            }
            let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
                pointContinuations[id] = continuation
                return reconcileHooksLocked()
            }
            finishHookTransition(transition)
        }
    }

    func setKeyWatching(_ active: Bool) {
        let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
            watchingKeys = active
            return reconcileHooksLocked()
        }
        finishHookTransition(transition)
    }

    /// Keeps the installed hook aligned with `watchingKeys` and active subscribers without dropping `lastKeyAt` on mode switches.
    /// Any replaced handle and its paired retain are returned to stop and release outside the lock (releasing inside could deadlock via `deinit`).
    private func reconcileHooksLocked() -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) {
        let wantsMouse = !activityContinuations.isEmpty || !pointContinuations.isEmpty
        let wantsKeys = watchingKeys || wantsMouse
        guard wantsKeys else {
            let oldHandle = hookHandle
            let oldRetained = hookRetained
            hookHandle = nil
            hookRetained = nil
            hookIncludesMouse = false
            lastKeyAt = nil
            return (oldHandle, oldRetained)
        }
        if hookHandle != nil && hookIncludesMouse == wantsMouse {
            return (nil, nil)
        }
        let newRetained = Unmanaged.passRetained(self).toOpaque()
        let started = wantsMouse
            ? versailles_win_hooks_start(agentTag, Self.hookCallback, newRetained)
            : versailles_win_hooks_start_keyboard(agentTag, Self.hookCallback, newRetained)
        guard let started else {
            return (nil, newRetained)
        }
        let oldHandle = hookHandle
        let oldRetained = hookRetained
        hookHandle = started
        hookRetained = newRetained
        hookIncludesMouse = wantsMouse
        return (oldHandle, oldRetained)
    }

    private func finishHookTransition(_ transition: (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?)) {
        if let handle = transition.stop {
            versailles_win_hooks_stop(handle)
        }
        if let retained = transition.release {
            Unmanaged<WindowsUserActivityHub>.fromOpaque(retained).release()
        }
    }

    private static let hookCallback: versailles_win_input_callback = { kind, x, y, timestampMs, context in
        guard let context else { return }
        let hub = Unmanaged<WindowsUserActivityHub>.fromOpaque(context).takeUnretainedValue()
        hub.deliver(kind: Int(kind), x: x, y: y, timestampMs: timestampMs)
    }

    func deliver(kind: Int, x: Double, y: Double, timestampMs: Int64) {
        let event: UserInputEvent
        switch kind {
        case 0:
            event = .escapePressed(Date(timeIntervalSince1970: Double(timestampMs) / 1000))
        case 1:
            event = .mouseMoved
        case 2:
            event = .mouseClicked
        case 3, 4:
            event = .keyPressed
        default:
            return
        }
        // Click coordinates matter for overlay filtering; keyboard and
        // escape events carry no meaningful point.
        let point: Point? = (kind == 1 || kind == 2) ? Point(x: x, y: y) : nil
        // Copy under the lock, yield outside it: a slow subscriber must
        // never stall the hook thread.
        let (activities, points) = lock.withLock {
            if kind == 0 || kind == 3 { lastKeyAt = now() }
            return (Array(activityContinuations.values), Array(pointContinuations.values))
        }
        for continuation in activities {
            continuation.yield(event)
        }
        for continuation in points {
            continuation.yield((event, point))
        }
    }

    private func removeActivity(_ id: Foundation.UUID) {
        let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
            activityContinuations.removeValue(forKey: id)
            return reconcileHooksLocked()
        }
        finishHookTransition(transition)
    }

    private func removePoint(_ id: Foundation.UUID) {
        let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
            pointContinuations.removeValue(forKey: id)
            return reconcileHooksLocked()
        }
        finishHookTransition(transition)
    }

    func stopHooks() {
        let transition = lock.withLock { () -> (stop: UnsafeMutableRawPointer?, release: UnsafeMutableRawPointer?) in
            watchingKeys = false
            let oldHandle = hookHandle
            let oldRetained = hookRetained
            hookHandle = nil
            hookRetained = nil
            hookIncludesMouse = false
            lastKeyAt = nil
            return (oldHandle, oldRetained)
        }
        finishHookTransition(transition)
    }
}

/// Input injection on Windows via `SendInput`.
///
/// Every injected `INPUT` carries `agentTag` in `dwExtraInfo`; the
/// `CWinNative` low-level hooks ignore events carrying that tag (and all
/// `SendInput`-marked events), so `userActivity` only reports the person's
/// input.
public final class WindowsInputDriver: InputDriver, @unchecked Sendable {
    typealias MouseSequence = @Sendable (@escaping @Sendable (_ isCancelled: @Sendable () -> Bool) throws -> Void) async throws -> Void

    /// Spells "VERSAILL" little-endian.
    public static let defaultAgentTag = UInt(truncatingIfNeeded: 0x5645_5253_4149_4C4C)
    /// Marker written into `dwExtraInfo` of every INPUT this driver sends.
    public let agentTag: UInt

    /// The person's Shift, Ctrl, Alt and Windows keys, by their `VK_*`, left and right apart.
    struct Modifiers: Sendable {
        /// The ones Windows has as down, whoever pressed them.
        var down: @Sendable () -> Set<WORD>
        /// The ones under the person's fingers. Nil when nobody is watching the keyboard.
        var held: @Sendable () -> Set<WORD>?
    }

    /// What the agent has in its hands between one event and the next.
    private struct Hands {
        /// The buttons that went down and did not come up yet.
        var buttons: Set<MouseButton> = []
        /// The person's modifiers that were let go for the agent to act.
        var lifted: Set<WORD> = []
    }

    let hub: WindowsUserActivityHub
    private let hands = OSAllocatedUnfairLock(initialState: Hands())
    /// Where the events go: `SendInput` in the app; a test collects them instead.
    private let sink: @Sendable ([INPUT]) throws -> Void
    /// The field that may take text directly. Tests with a sink say there is none, so they never touch a real window.
    private let focusedWindow: @Sendable () -> HWND?
    /// Keeps the agent's overlay from taking the next mouse event. Called before every event, not only before a move.
    private let letInputThrough: @Sendable () -> Void
    private let modifiers: Modifiers
    /// Waits between the halves of a click (`ClickPacing`) and between wheel turns.
    private let pause: @Sendable (Duration) -> Void
    /// Runs one short mouse sequence on its own thread, so a busy cooperative pool cannot stretch its clicks apart.
    private let runMouseSequence: MouseSequence
    /// Runs before a volume key: the volume may be lowered while the person speaks.
    private let beforeVolumeKey: @Sendable () async -> Void

    public convenience init(agentTag: UInt = WindowsInputDriver.defaultAgentTag,
                            beforeVolumeKey: @escaping @Sendable () async -> Void = {}) {
        self.init(agentTag: agentTag, sink: Self.inject, modifiers: .ofThisComputer, beforeVolumeKey: beforeVolumeKey)
    }

    init(agentTag: UInt = WindowsInputDriver.defaultAgentTag, sink: @escaping @Sendable ([INPUT]) throws -> Void, modifiers: Modifiers,
         focusedWindow: @escaping @Sendable () -> HWND? = WindowsInputDriver.focusedWindow,
         letInputThrough: @escaping @Sendable () -> Void = versailles_win_ui_let_input_through,
         pause: @escaping @Sendable (Duration) -> Void = WindowsInputDriver.pauseMouse,
         runMouseSequence: MouseSequence? = nil,
         beforeVolumeKey: @escaping @Sendable () async -> Void = {}) {
        self.agentTag = agentTag
        self.hub = WindowsUserActivityHub(agentTag: agentTag)
        self.sink = sink
        self.focusedWindow = focusedWindow
        self.letInputThrough = letInputThrough
        self.modifiers = modifiers
        self.pause = pause
        self.runMouseSequence = runMouseSequence ?? Self.runOnThread
        self.beforeVolumeKey = beforeVolumeKey
    }

    public var userActivity: AsyncStream<UserInputEvent> {
        hub.userActivity
    }

    public var userActivityWithPoint: AsyncStream<(UserInputEvent, Point?)> {
        hub.userActivityWithPoint
    }

    var secondsSinceLastKey: Double? { hub.secondsSinceLastKey }
    func setKeyWatching(_ active: Bool) { hub.setKeyWatching(active) }

    public func pointerSurroundings() async -> PointerSurroundings {
        var cursor = POINT()
        return PointerSurroundings(
            pointer: GetCursorPos(&cursor) ? Point(x: Double(cursor.x), y: Double(cursor.y)) : nil,
            screens: collectDisplays().map {
                Rect(x: Double($0.left), y: Double($0.top), width: Double($0.width), height: Double($0.height))
            })
    }

    public func execute(_ primitive: InputPrimitive) async throws {
        // A button that went down always comes up, also for a drag that was stopped.
        if case .mouseUp = primitive {} else { try Task.checkCancellation() }
        defer { giveBackModifiers() }
        switch primitive {
        case let .moveMouse(to: point):
            try Self.refuseIfOutOfReach()
            try move(to: point)
        case let .mouseDown(button, at: point):
            try Self.refuseIfOutOfReach()
            try move(to: point)
            hands.withLock { _ = $0.buttons.insert(button) }
            try send([mouseInput(button, isDown: true)])
        case let .mouseUp(button, at: point):
            defer { hands.withLock { _ = $0.buttons.remove(button) } }
            try? move(to: point)
            try send([mouseInput(button, isDown: false)])
        case let .click(button, at: point, count):
            try Self.refuseIfOutOfReach()
            guard count >= 1 else { throw VersaillesError.invalidInput("click count must be at least 1") }
            try await runMouseSequence { isCancelled in
                try self.move(to: point)
                for index in 1...count {
                    if isCancelled() { throw CancellationError() }
                    if index > 1 { self.pause(ClickPacing.betweenClicks) }
                    try self.send([self.mouseInput(button, isDown: true)])
                    // Held for a moment, as a finger would: some controls miss a press whose release arrives in the same instant.
                    self.pause(ClickPacing.pressHold)
                    try self.send([self.mouseInput(button, isDown: false)])
                }
            }
        case let .scroll(at: point, dx, dy):
            try Self.refuseIfOutOfReach()
            let vertical = Self.wheelTurns(points: dy, linesInANotch: Self.wheelSetting(SPI_GETWHEELSCROLLLINES))
            let horizontal = Self.wheelTurns(points: -dx, linesInANotch: Self.wheelSetting(SPI_GETWHEELSCROLLCHARS))
            try await runMouseSequence { isCancelled in
                try self.move(to: point)
                // The wheel goes to the window under the cursor: the move has to land first.
                self.pause(.milliseconds(16))
                // Up and left are positive for the rest of the app; for the wheel of Windows, up and right are.
                // One turn at a time, with a breath between: a burst is coalesced into 16 bits and the way wraps round.
                try self.wheel(vertical, flags: DWORD(MOUSEEVENTF_WHEEL), isCancelled: isCancelled)
                try self.wheel(horizontal, flags: DWORD(MOUSEEVENTF_HWHEEL), isCancelled: isCancelled)
            }
        case .press(var combo):
            if combo.key.hasPrefix("volume-") { await beforeVolumeKey() }
            try Self.refuseIfOutOfReach()
            if combo.key == "return", combo.modifiers.isEmpty, let field = focusedWindow(), Self.hasManyLines(field),
               try Self.insert("\r", into: field) { return }
            if combo.key == "w", combo.modifiers == [.command], let front = foregroundWindow() {
                let program = executableStem(ofPath: processExecutablePath(pid: front.pid) ?? "")
                guard let keys = Self.closingKeys(of: program, windowClass: windowClass(front.handle)) else {
                    guard PostMessageW(front.handle, UINT(WM_SYSCOMMAND), WPARAM(SC_CLOSE), 0) else {
                        throw VersaillesError.system(operation: "input.closeWindow", code: lastWin32Error())
                    }
                    return
                }
                combo = try KeyCombo(key: "w", modifiers: keys)
            }
            let inputs = try Self.pressInputs(combo, agentTag: agentTag)
            // The combination lets go of its own keys at the end, and they are the person's too.
            let own = Set(inputs.compactMap { Self.sides[$0.ki.wVk]?.first })
            hands.withLock { $0.lifted.formUnion(own.intersection(modifiers.down())) }
            try send(inputs, with: Set(inputs.flatMap { Self.sides[$0.ki.wVk] ?? [] }))
        case let .typeText(text):
            try Self.refuseIfOutOfReach()
            if try Self.insert(text, into: focusedWindow()) { return }
            for block in UnicodeTypingChunker.chunk(text) {
                try Task.checkCancellation()
                try send(block.flatMap { [Self.unicodeInput($0, keyUp: false, agentTag: agentTag), Self.unicodeInput($0, keyUp: true, agentTag: agentTag)] })
            }
        }
    }

    // MARK: The person's own keys

    /// Each modifier as a combination presses it, and the keys of the two sides that are it.
    private static let sides: [WORD: [WORD]] = [
        WORD(VK_SHIFT): [WORD(VK_LSHIFT), WORD(VK_RSHIFT)], WORD(VK_CONTROL): [WORD(VK_LCONTROL), WORD(VK_RCONTROL)],
        WORD(VK_MENU): [WORD(VK_LMENU), WORD(VK_RMENU)], WORD(VK_LWIN): [WORD(VK_LWIN), WORD(VK_RWIN)],
    ]

    /// Sends `inputs` in one piece. The person may still hold the keys that called the assistant, and with Ctrl or Alt down a
    /// letter is a command and a click another one: every modifier that is not in `wanted` goes up first.
    private func send(_ inputs: [INPUT], with wanted: Set<WORD> = []) throws {
        guard !inputs.isEmpty else { return }
        letInputThrough()
        let theirs = modifiers.down().subtracting(wanted)
        hands.withLock { $0.lifted.formUnion(theirs) }
        try sink(Self.modifierInputs(theirs, areUp: true, agentTag: agentTag) + inputs)
    }

    /// Presses again what `send` let go, if the finger is still there. While a button is down they stay up: Ctrl at the end of
    /// a drag makes a copy.
    private func giveBackModifiers() {
        let lifted = hands.withLock { hands -> Set<WORD> in
            guard hands.buttons.isEmpty else { return [] }
            defer { hands.lifted = [] }
            return hands.lifted
        }
        guard !lifted.isEmpty, let held = modifiers.held()?.intersection(lifted), !held.isEmpty else { return }
        try? sink(Self.modifierInputs(held, areUp: false, agentTag: agentTag))
        // One let go in this very instant came up before it was pressed here, and nothing else would bring it up.
        let late = held.subtracting(modifiers.held() ?? [])
        if !late.isEmpty { try? sink(Self.modifierInputs(late, areUp: true, agentTag: agentTag)) }
    }

    /// Alt alone opens the menu of a window, and the Windows key alone the Start menu: a key that means nothing goes between.
    static func modifierInputs(_ keys: Set<WORD>, areUp: Bool, agentTag: UInt) -> [INPUT] {
        guard !keys.isEmpty else { return [] }
        let changes = keys.sorted().map { key in
            let isExtended = [VK_RCONTROL, VK_RMENU, VK_LWIN, VK_RWIN].contains(Int32(key))
            return keyInput(virtualKey: key, flags: (isExtended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0) | (areUp ? DWORD(KEYEVENTF_KEYUP) : 0), agentTag: agentTag)
        }
        guard !keys.isDisjoint(with: [VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN].map { WORD($0) }) else { return changes }
        let nothing = [keyInput(virtualKey: 0xE8, agentTag: agentTag), keyInput(virtualKey: 0xE8, flags: DWORD(KEYEVENTF_KEYUP), agentTag: agentTag)]
        return areUp ? nothing + changes : changes + nothing
    }

    // MARK: The mouse

    /// Lets the window take each turn before the next: coalesced, a hundred of −1 200 wrap in 16 bits and go the other way.
    private func wheel(_ turns: [Int32], flags: DWORD, isCancelled: () -> Bool) throws {
        for (index, turn) in turns.enumerated() {
            if isCancelled() { throw CancellationError() }
            if index > 0 { pause(.milliseconds(8)) }
            try send([Self.mouseInput(flags: flags, data: turn, agentTag: agentTag)])
        }
    }

    private static func pauseMouse(_ duration: Duration) {
        let (seconds, attoseconds) = duration.components
        Thread.sleep(forTimeInterval: TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18)
    }

    private static func runOnThread(_ work: @escaping @Sendable (_ isCancelled: @Sendable () -> Bool) throws -> Void) async throws {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                Thread.detachNewThread {
                    do {
                        try work { cancelled.withLock { $0 } }
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// The person sees the page move by `points`. One notch of the wheel (120) is three lines, which programs show as 100
    /// points, unless the person asked for another number of lines, or for a page at a time.
    ///
    /// A message carries the turn in 16 bits, and some programs take each for a notch whatever its size: a short way goes
    /// notch by notch, and the way to the end of a page in larger pieces.
    static func wheelTurns(points: Double, linesInANotch: UInt32) -> [Int32] {
        guard points.isFinite, points != 0 else { return [] }
        let notch = linesInANotch == UInt32.max ? 800 : Double(max(1, linesInANotch)) * 100 / 3
        var left = Int32((min(max(points, -100_000), 100_000) * 120 / notch).rounded())
        let most: Int32 = abs(left) > 1_200 ? 1_200 : 120
        var turns: [Int32] = []
        while left != 0 {
            let turn = min(max(left, -most), most)
            turns.append(turn)
            left -= turn
        }
        return turns
    }

    private static func wheelSetting(_ setting: Int32) -> UInt32 {
        var value: UINT = 3
        return SystemParametersInfoW(UINT(setting), 0, &value, 0) ? value : 3
    }

    /// As the hand on the mouse, and not by putting the cursor there: programs follow a drag by the events of the mouse.
    private func move(to point: Point) throws {
        letInputThrough()
        let screen = (x: GetSystemMetrics(SM_XVIRTUALSCREEN), y: GetSystemMetrics(SM_YVIRTUALSCREEN),
                      width: GetSystemMetrics(SM_CXVIRTUALSCREEN), height: GetSystemMetrics(SM_CYVIRTUALSCREEN))
        var input = Self.mouseInput(flags: DWORD(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK), agentTag: agentTag)
        input.mi.dx = Self.place(point.x, from: screen.x, count: screen.width)
        input.mi.dy = Self.place(point.y, from: screen.y, count: screen.height)
        try sink([input])
    }

    /// A pixel as `SendInput` wants it, in 65536ths of all the screens: the middle of the pixel, so that no rounding leaves it.
    static func place(_ pixel: Double, from first: Int32, count: Int32) -> LONG {
        guard count > 0, pixel.isFinite else { return 0 }
        let index = min(max(pixel.rounded(.down) - Double(first), 0), Double(count - 1))
        return LONG((index * 65_536 + 32_768) / Double(count))
    }

    private func mouseInput(_ button: MouseButton, isDown: Bool) -> INPUT {
        Self.mouseInput(flags: Self.buttonFlags(button, isDown: isDown, areSwapped: GetSystemMetrics(SM_SWAPBUTTON) != 0), agentTag: agentTag)
    }

    private static func focusedWindow() -> HWND? {
        var info = GUITHREADINFO()
        info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        return GetGUIThreadInfo(GetWindowThreadProcessId(GetForegroundWindow(), nil), &info) ? info.hwndFocus : nil
    }

    /// An app opened as administrator, or a Windows password or permission window, throws away keys and clicks without a word.
    static func refuseIfOutOfReach() throws {
        guard let front = foregroundWindow() else { return }
        let program = executableStem(ofPath: processExecutablePath(pid: front.pid) ?? "")
        if let message = reachRefusal(program: program, frontElevated: Self.isElevated(front.pid),
                                       selfElevated: Self.isElevated(Int32(bitPattern: GetCurrentProcessId()))) {
            throw VersaillesError.invalidInput(message)
        }
    }

    /// Why the window in front cannot be reached, or nil when it can. A window of our own elevation can be reached.
    static func reachRefusal(program: String, frontElevated: Bool, selfElevated: Bool,
                             preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        if ["consent", "credentialuibroker", "logonui", "lockapp"].contains(program.lowercased()) {
            return InputFailureText.windowsAsksForPassword(preferredLanguages: preferredLanguages)
        }
        if frontElevated, !selfElevated {
            return InputFailureText.administratorWindow(preferredLanguages: preferredLanguages)
        }
        return nil
    }

    /// One opened with the password of another account may not even answer: Windows throws the keys away all the same.
    static func isElevated(_ pid: Int32) -> Bool {
        func isRefused() -> Bool { GetLastError() == DWORD(ERROR_ACCESS_DENIED) }
        guard pid > 0 else { return false }
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else { return isRefused() }
        defer { _ = CloseHandle(process) }
        var token: HANDLE?
        guard OpenProcessToken(process, DWORD(TOKEN_QUERY), &token), let token else { return isRefused() }
        defer { _ = CloseHandle(token) }
        var elevation = TOKEN_ELEVATION()
        var size = DWORD(MemoryLayout<TOKEN_ELEVATION>.size)
        return GetTokenInformation(token, TokenElevation, &elevation, size, &size) && elevation.TokenIsElevated != 0
    }

    /// Editors of Windows take the text itself, at the caret, even when the field already has some. False for any other
    /// window: it gets keys.
    static func insert(_ text: String, into window: HWND?) throws -> Bool {
        guard let window else { return false }
        // Each library writes the name of its class in its own case ("RICHEDIT50W"), which counts for nothing in Windows.
        guard ["richeditd2dpt", "richedit20w", "richedit50w", "edit"].contains(windowClass(window).lowercased()) else { return false }
        let answered = text.withCString(encodedAs: UTF16.self) {
            SendMessageTimeoutW(window, UINT(EM_REPLACESEL), 1, LPARAM(Int(bitPattern: $0)), UINT(SMTO_ABORTIFHUNG), 2_000, nil)
        }
        // It may still arrive: sending it again as keys could write it twice.
        guard answered != 0 else { throw VersaillesError.system(operation: "input.insertText", code: lastWin32Error()) }
        return true
    }

    /// Where Enter begins a line. In a field of one line it confirms: the Run box, a name to save with, a new name of a file.
    static func hasManyLines(_ window: HWND) -> Bool {
        windowClass(window).lowercased() == "richeditd2dpt" || GetWindowLongPtrW(window, GWL_STYLE) & LONG_PTR(ES_MULTILINE) != 0
    }

    @Sendable private static func inject(_ inputs: [INPUT]) throws {
        guard !inputs.isEmpty else { return }
        var inputs = inputs
        let count = inputs.count
        let sent = inputs.withUnsafeMutableBufferPointer { buffer in
            SendInput(UINT(count), buffer.baseAddress, Int32(MemoryLayout<INPUT>.size))
        }
        guard sent == UINT(inputs.count) else {
            throw VersaillesError.system(operation: "input.sendInput", code: lastWin32Error())
        }
    }

    private static func mouseInput(flags: DWORD, data: Int32 = 0, agentTag: UInt = 0) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_MOUSE)
        input.mi.dwFlags = flags
        input.mi.mouseData = DWORD(bitPattern: data)
        input.mi.dwExtraInfo = ULONG_PTR(truncatingIfNeeded: agentTag)
        return input
    }

    private static func keyInput(virtualKey: WORD, flags: DWORD = 0, agentTag: UInt = 0) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        input.ki.wVk = virtualKey
        input.ki.dwFlags = flags
        input.ki.dwExtraInfo = ULONG_PTR(truncatingIfNeeded: agentTag)
        return input
    }

    private static func unicodeInput(_ unit: UInt16, keyUp: Bool, agentTag: UInt = 0) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        input.ki.wScan = WORD(unit)
        input.ki.dwFlags = DWORD(KEYEVENTF_UNICODE) | (keyUp ? DWORD(KEYEVENTF_KEYUP) : 0)
        input.ki.dwExtraInfo = ULONG_PTR(truncatingIfNeeded: agentTag)
        return input
    }

    /// `areSwapped`: a left-handed person made the button on the right the main one, and `SendInput` counts them by their place.
    static func buttonFlags(_ button: MouseButton, isDown: Bool, areSwapped: Bool) -> DWORD {
        let button: MouseButton = switch button {
        case .left where areSwapped: .right
        case .right where areSwapped: .left
        default: button
        }
        return switch (button, isDown) {
        case (.left, true): DWORD(MOUSEEVENTF_LEFTDOWN)
        case (.left, false): DWORD(MOUSEEVENTF_LEFTUP)
        case (.right, true): DWORD(MOUSEEVENTF_RIGHTDOWN)
        case (.right, false): DWORD(MOUSEEVENTF_RIGHTUP)
        case (.middle, true): DWORD(MOUSEEVENTF_MIDDLEDOWN)
        case (.middle, false): DWORD(MOUSEEVENTF_MIDDLEUP)
        }
    }

    /// Commands whose Mac chord is another one on Windows, not the same key with Ctrl. The rest of the app, the safety
    /// gate included, speaks the Mac's; only what is typed changes. The table is in the common code, so that what a question
    /// says will be pressed and what is typed never differ.
    static func windowsChord(for combo: KeyCombo) -> (key: String, modifiers: Set<Modifier>) { combo.typedOnWindows }

    /// What goes with W to close the tab or the window in front: Ctrl in browsers, editors and the Explorer. Nil for the programs of
    /// Windows that do nothing with it, or another thing (Paint asks for the size of the drawing): those close as by the X of the
    /// window, and ask about what is not saved. In a terminal Ctrl+W erases a word.
    static func closingKeys(of program: String, windowClass: String) -> Set<Modifier>? {
        if windowClass == "ConsoleWindowClass" || closedByTheirFrame.contains(program.lowercased()) { return nil }
        return program.lowercased() == "windowsterminal" ? [.control, .shift] : [.command]
    }

    private static let closedByTheirFrame: Set<String> = [
        "calculatorapp", "win32calc", "systemsettings", "mspaint", "taskmgr", "regedit", "mmc", "control", "charmap", "msinfo32", "perfmon", "resmon",
        "snippingtool", "time", "windowscamera", "photos", "winstore.app", "microsoft.media.player", "wmplayer", "magnify", "osk",
    ]

    static func pressInputs(_ combo: KeyCombo, agentTag: UInt) throws -> [INPUT] {
        if let command = combo.windowsCommand, command.isDoneWithoutKeys {
            throw VersaillesError.unsupported("No key does this on Windows: \(command.rawValue)")
        }
        let chord = windowsChord(for: combo)
        // With the desktop or the taskbar in front, Alt+F4 asks to shut the computer down.
        if chord.key == "f4", chord.modifiers.contains(.option),
           foregroundWindow().map({ ["Progman", "WorkerW", "Shell_TrayWnd"].contains(windowClass($0.handle)) }) ?? true {
            throw VersaillesError.invalidInput("No application window in front to close")
        }
        var inputs: [INPUT] = []
        // Modifier press order: ctrl, alt, shift; release in reverse.
        // `.command` maps to Ctrl, never the Win key: canonical planner lines
        // say `press cmd+l` for "go to address bar", and Win+L locks the
        // workstation. `.option` is Alt; `.function` has no Windows key and
        // is dropped below.
        let modifierKeys: [(Modifier, WORD)] = [
            (.control, WORD(VK_CONTROL)),
            (.command, WORD(VK_CONTROL)),
            (.option, WORD(VK_MENU)),
            (.shift, WORD(VK_SHIFT)),
        ]
        var heldVirtualKeys: [WORD] = []
        for (modifier, virtualKey) in modifierKeys where chord.modifiers.contains(modifier) {
            if !heldVirtualKeys.contains(virtualKey) {
                heldVirtualKeys.append(virtualKey)
            }
        }
        // .function has no Windows modifier key; it is dropped rather than
        // mapped to something unrelated.
        let stroke = try keyStroke(for: chord.key)
        // The key of this keyboard for a punctuation sign may only type it shifted (on the Brazilian keyboard, for
        // instance, a sign sits shifted on its key): pressing it plain would type the sign under it.
        if stroke.shift, !heldVirtualKeys.contains(WORD(VK_SHIFT)) { heldVirtualKeys.append(WORD(VK_SHIFT)) }
        // The Windows key goes down only for what `WindowsCommand` names, and first of all: Shift with S alone would write a letter.
        if let command = combo.windowsCommand, command != .startMenu { heldVirtualKeys.insert(WORD(VK_LWIN), at: 0) }
        for virtualKey in heldVirtualKeys {
            inputs.append(keyInput(virtualKey: virtualKey, agentTag: agentTag))
        }
        let (key, extended) = (stroke.key, stroke.extended)
        let flags = extended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0
        inputs.append(keyInput(virtualKey: key, flags: flags, agentTag: agentTag))
        inputs.append(keyInput(virtualKey: key, flags: flags | DWORD(KEYEVENTF_KEYUP), agentTag: agentTag))
        for virtualKey in heldVirtualKeys.reversed() {
            inputs.append(keyInput(virtualKey: virtualKey, flags: DWORD(KEYEVENTF_KEYUP), agentTag: agentTag))
        }
        return inputs
    }

    /// Internal (not private) so tests can exercise the key table.
    static func virtualKey(for canonicalKey: String) throws -> (WORD, Bool) {
        let stroke = try keyStroke(for: canonicalKey)
        return (stroke.key, stroke.extended)
    }

    /// The key, its extended flag, and whether this keyboard types it only shifted.
    static func keyStroke(for canonicalKey: String) throws -> (key: WORD, extended: Bool, shift: Bool) {
        let named: [String: (UInt32, Bool, Bool)] = [
            "return": (0x0D, false, false), "escape": (0x1B, false, false), "tab": (0x09, false, false),
            "space": (0x20, false, false), "delete": (0x08, false, false), "forward-delete": (0x2E, true, false),
            "home": (0x24, true, false), "end": (0x23, true, false), "page-up": (0x21, true, false),
            "page-down": (0x22, true, false), "up": (0x26, true, false), "down": (0x28, true, false),
            "left": (0x25, true, false), "right": (0x27, true, false),
            "comma": Self.punctuation(",", fallback: 0xBC), "period": Self.punctuation(".", fallback: 0xBE),
            "slash": Self.punctuation("/", fallback: 0xBF),
            "backslash": Self.punctuation("\\", fallback: 0xDC), "minus": Self.punctuation("-", fallback: 0xBD),
            "equal": Self.punctuation("=", fallback: 0xBB),
            "left-bracket": Self.punctuation("[", fallback: 0xDB), "right-bracket": Self.punctuation("]", fallback: 0xDD),
            "semicolon": Self.punctuation(";", fallback: 0xBA), "quote": Self.punctuation("'", fallback: 0xDE),
            "grave": Self.punctuation("`", fallback: 0xC0),
            "media-play-pause": (0xB3, true, false), "media-next": (0xB0, true, false), "media-previous": (0xB1, true, false),
            "volume-up": (0xAF, true, false), "volume-down": (0xAE, true, false), "volume-mute": (0xAD, true, false),
            "print-screen": (0x2C, true, false), "start-menu": (0x5B, true, false),
        ]
        if let entry = named[canonicalKey] {
            return (WORD(entry.0), entry.1, entry.2)
        }
        if let rangeIndex = canonicalKey.firstIndex(where: { _ in true }), canonicalKey.count == 1 {
            let character = canonicalKey[rangeIndex]
            if character.isLetter, let ascii = character.asciiValue {
                return (WORD(ascii & 0xDF), false, false) // VK_A...VK_Z layout-independent
            }
            if character.isNumber, let ascii = character.asciiValue {
                return (WORD(ascii), false, false) // VK_0...VK_9
            }
        }
        if canonicalKey.hasPrefix("f"), let number = Int(canonicalKey.dropFirst()), (1...24).contains(number) {
            return (WORD(0x6F + number), false, false) // VK_F1...VK_F24
        }
        // No fallback: every canonical key is listed above, so an unmapped
        // key (e.g. f13 before this table covered it) must fail loudly
        // instead of silently injecting some other character.
        throw VersaillesError.invalidInput("No Windows virtual key for canonical key: \(canonicalKey)")
    }

    /// The key that types `character` on the keyboard of the window in front, with the Shift it may need. The American
    /// codes stay when Windows cannot say.
    static func punctuation(_ character: Character, fallback: UInt32) -> (UInt32, Bool, Bool) {
        let thread = GetWindowThreadProcessId(GetForegroundWindow(), nil)
        let scan = VkKeyScanExW(WCHAR(character.unicodeScalars.first?.value ?? 0), GetKeyboardLayout(thread))
        let decoded = Self.decodePunctuation(Int32(scan), fallback: fallback)
        return (decoded.key, false, decoded.shift)
    }

    /// What `VkKeyScanExW` answers: the key in the low byte, the state it needs in the next (1 is Shift).
    static func decodePunctuation(_ scan: Int32, fallback: UInt32) -> (key: UInt32, shift: Bool) {
        guard scan != -1 else { return (fallback, false) }
        return (UInt32(bitPattern: scan) & 0xFF, scan & 0x100 != 0)
    }
}

extension WindowsInputDriver.Modifiers {
    /// In the order of the bits of `versailles_win_hooks_held_modifiers`.
    private static let keys = [VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN].map { WORD($0) }

    static let ofThisComputer = WindowsInputDriver.Modifiers(
        down: { Set(keys.filter { GetAsyncKeyState(Int32($0)) < 0 }) },
        held: {
            let held = versailles_win_hooks_held_modifiers()
            return held < 0 ? nil : Set(keys.indices.filter { held & (1 << $0) != 0 }.map { keys[$0] })
        })
}
