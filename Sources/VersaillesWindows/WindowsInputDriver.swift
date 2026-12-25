import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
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
    private var retainedSelf: UnsafeMutableRawPointer?
    private let agentTag: UInt

    init(agentTag: UInt) {
        self.agentTag = agentTag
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
            var retainedToRelease: UnsafeMutableRawPointer?
            lock.withLock {
                activityContinuations[id] = continuation
                retainedToRelease = ensureHooksLocked()
            }
            if let retainedToRelease {
                Unmanaged<WindowsUserActivityHub>.fromOpaque(retainedToRelease).release()
            }
        }
    }

    var userActivityWithPoint: AsyncStream<(UserInputEvent, Point?)> {
        AsyncStream { continuation in
            let id = Foundation.UUID()
            continuation.onTermination = { [weak self] _ in
                self?.removePoint(id)
            }
            var retainedToRelease: UnsafeMutableRawPointer?
            lock.withLock {
                pointContinuations[id] = continuation
                retainedToRelease = ensureHooksLocked()
            }
            if let retainedToRelease {
                Unmanaged<WindowsUserActivityHub>.fromOpaque(retainedToRelease).release()
            }
        }
    }

    /// Starts the hooks if needed. Returns the `retainedSelf` pointer when
    /// hook installation failed so the caller can release it outside the
    /// lock (releasing inside could deadlock via `deinit -> stopHooks`).
    private func ensureHooksLocked() -> UnsafeMutableRawPointer? {
        guard hookHandle == nil else { return nil }
        if retainedSelf == nil {
            retainedSelf = Unmanaged.passRetained(self).toOpaque()
        }
        guard let handle = versailles_win_hooks_start(agentTag, Self.hookCallback, retainedSelf) else {
            let retained = retainedSelf
            retainedSelf = nil
            return retained
        }
        hookHandle = handle
        return nil
    }

    private static let hookCallback: versailles_win_input_callback = { kind, x, y, timestampMs, context in
        guard let context else { return }
        let hub = Unmanaged<WindowsUserActivityHub>.fromOpaque(context).takeUnretainedValue()
        hub.deliver(kind: Int(kind), x: x, y: y, timestampMs: timestampMs)
    }

    private func deliver(kind: Int, x: Double, y: Double, timestampMs: Int64) {
        let event: UserInputEvent
        switch kind {
        case 0:
            event = .escapePressed(Date(timeIntervalSince1970: Double(timestampMs) / 1000))
        case 1:
            event = .mouseMoved
        case 2:
            event = .mouseClicked
        case 3:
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
            (Array(activityContinuations.values), Array(pointContinuations.values))
        }
        for continuation in activities {
            continuation.yield(event)
        }
        for continuation in points {
            continuation.yield((event, point))
        }
    }

    private func removeActivity(_ id: Foundation.UUID) {
        let shouldStop = lock.withLock { () -> Bool in
            activityContinuations.removeValue(forKey: id)
            return hookHandle != nil && activityContinuations.isEmpty && pointContinuations.isEmpty
        }
        if shouldStop { stopHooks() }
    }

    private func removePoint(_ id: Foundation.UUID) {
        let shouldStop = lock.withLock { () -> Bool in
            pointContinuations.removeValue(forKey: id)
            return hookHandle != nil && activityContinuations.isEmpty && pointContinuations.isEmpty
        }
        if shouldStop { stopHooks() }
    }

    private func stopHooks() {
        let handle: UnsafeMutableRawPointer? = lock.withLock {
            let current = hookHandle
            hookHandle = nil
            return current
        }
        if let handle {
            versailles_win_hooks_stop(handle)
        }
        let retained: UnsafeMutableRawPointer? = lock.withLock {
            let current = retainedSelf
            retainedSelf = nil
            return current
        }
        if let retained {
            Unmanaged<WindowsUserActivityHub>.fromOpaque(retained).release()
        }
    }
}

/// Input injection on Windows via `SendInput`.
///
/// Every injected `INPUT` carries `agentTag` in `dwExtraInfo`; the
/// `CWinNative` low-level hooks ignore events carrying that tag (and all
/// `SendInput`-marked events), so `userActivity` only reports the person's
/// input.
public final class WindowsInputDriver: InputDriver, @unchecked Sendable {
    /// Marker written into `dwExtraInfo` of every INPUT this driver sends.
    /// Default spells "VERSAILL" little-endian.
    public let agentTag: UInt

    private let hub: WindowsUserActivityHub
    /// Runs before a volume key: the volume may be lowered while the person speaks.
    private let beforeVolumeKey: @Sendable () async -> Void

    public init(agentTag: UInt = UInt(truncatingIfNeeded: 0x5645_5253_4149_4C4C),
                beforeVolumeKey: @escaping @Sendable () async -> Void = {}) {
        self.beforeVolumeKey = beforeVolumeKey
        self.agentTag = agentTag
        self.hub = WindowsUserActivityHub(agentTag: agentTag)
    }

    public var userActivity: AsyncStream<UserInputEvent> {
        hub.userActivity
    }

    public var userActivityWithPoint: AsyncStream<(UserInputEvent, Point?)> {
        hub.userActivityWithPoint
    }

    public func pointerSurroundings() async -> PointerSurroundings {
        var cursor = POINT()
        return PointerSurroundings(
            pointer: GetCursorPos(&cursor) ? Point(x: Double(cursor.x), y: Double(cursor.y)) : nil,
            screens: collectDisplays().map {
                Rect(x: Double($0.left), y: Double($0.top), width: Double($0.width), height: Double($0.height))
            })
    }

    public func execute(_ primitive: InputPrimitive) async throws {
        if case let .press(combo) = primitive, combo.key.hasPrefix("volume-") { await beforeVolumeKey() }
        try Self.executeSync(primitive, agentTag: agentTag)
    }

    static func executeSync(_ primitive: InputPrimitive, agentTag: UInt = 0) throws {
        switch primitive {
        case let .moveMouse(to: point):
            move(to: point)
        case let .mouseDown(button, at: point):
            move(to: point)
            try send([mouseInput(flags: buttonFlags(button, isDown: true), agentTag: agentTag)])
        case let .mouseUp(button, at: point):
            move(to: point)
            try send([mouseInput(flags: buttonFlags(button, isDown: false), agentTag: agentTag)])
        case let .click(button, at: point, count):
            move(to: point)
            for _ in 0..<max(1, count) {
                try send([
                    mouseInput(flags: buttonFlags(button, isDown: true), agentTag: agentTag),
                    mouseInput(flags: buttonFlags(button, isDown: false), agentTag: agentTag),
                ])
            }
        case let .scroll(at: point, dx, dy):
            move(to: point)
            var inputs: [INPUT] = []
            let vertical = Self.wheel(dy), horizontal = Self.wheel(-dx)
            inputs += vertical.map { mouseInput(flags: DWORD(MOUSEEVENTF_WHEEL), data: $0, agentTag: agentTag) }
            inputs += horizontal.map { mouseInput(flags: DWORD(MOUSEEVENTF_HWHEEL), data: $0, agentTag: agentTag) }
            if !inputs.isEmpty { try send(inputs) }
        case let .press(combo):
            if Self.putsAway(combo) { return try Self.minimizeFrontWindow() }
            if combo.key == "return", combo.modifiers.isEmpty, try insert("\r", into: focusedWindow()) { return }
            try send(pressInputs(combo, agentTag: agentTag))
        case let .typeText(text):
            if try insert(text, into: focusedWindow()) { return }
            var inputs: [INPUT] = []
            inputs.reserveCapacity(text.utf16.count * 2)
            for unit in text.utf16 {
                inputs.append(unicodeInput(unit, keyUp: false, agentTag: agentTag))
                inputs.append(unicodeInput(unit, keyUp: true, agentTag: agentTag))
            }
            if !inputs.isEmpty { try send(inputs) }
        }
    }

    /// Points, negative towards the end, as on the Mac. For Windows 120 is one click of the wheel, which moves about 100
    /// points, with the same sign up and down and the other one to the sides. A message has 16 bits for it: the way to the end
    /// of a page (`ScrollWay.bottom`) takes several.
    static func wheel(_ points: Double) -> [Int32] {
        guard points.isFinite else { return [] }
        let most = 32_767, all = Int(min(max(points * 1.2, -1_000_000), 1_000_000))
        return (Array(repeating: all.signum() * most, count: abs(all) / most) + [all % most]).filter { $0 != 0 }.map(Int32.init)
    }

    /// Cmd+M and Cmd+H: "minimiza a janela", "esconde o Edge". No key here does it to every window: Win+Down only makes a maximized one
    /// smaller, and with Ctrl they are other commands.
    static func putsAway(_ combo: KeyCombo) -> Bool { combo.modifiers == [.command] && ["m", "h"].contains(combo.key) }

    // ponytail: the other windows of an app being hidden stay; go through all of its windows if somebody misses it.
    private static func minimizeFrontWindow() throws {
        guard let window = foregroundWindow(), !isTheDesktop(window) else {
            throw VersaillesError.invalidInput("No application window in front to minimize")
        }
        ShowWindowAsync(window.handle, SW_MINIMIZE)
    }

    private static func isTheDesktop(_ window: WindowInfo) -> Bool {
        ["Progman", "WorkerW", "Shell_TrayWnd"].contains(windowClass(window.handle))
    }

    private static func focusedWindow() -> HWND? {
        var info = GUITHREADINFO()
        info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        return GetGUIThreadInfo(GetWindowThreadProcessId(GetForegroundWindow(), nil), &info) ? info.hwndFocus : nil
    }

    /// The editor of Windows 11's Notepad drops and repeats letters sent as fast keys, and still loses some at 15 ms each.
    /// It takes the text itself, at the caret, and answers once it has it. False for any other window: it gets keys.
    static func insert(_ text: String, into window: HWND?) throws -> Bool {
        guard let window else { return false }
        var name = [WCHAR](repeating: 0, count: 64)
        let length = GetClassNameW(window, &name, Int32(name.count))
        guard String(decoding: name.prefix(Int(length)), as: UTF16.self) == "RichEditD2DPT" else { return false }
        let answered = text.withCString(encodedAs: UTF16.self) {
            SendMessageTimeoutW(window, UINT(EM_REPLACESEL), 1, LPARAM(Int(bitPattern: $0)), UINT(SMTO_ABORTIFHUNG), 2_000, nil)
        }
        // It may still arrive: sending it again as keys could write it twice.
        guard answered != 0 else { throw VersaillesError.system(operation: "input.insertText", code: lastWin32Error()) }
        return true
    }

    private static func move(to point: Point) {
        versailles_win_ui_let_input_through()
        _ = SetCursorPos(clampedInt32(point.x), clampedInt32(point.y))
    }

    /// Double-to-Int32 conversion that cannot trap on model-supplied values.
    private static func clampedInt32(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        return Int32(min(max(value, -2_000_000_000), 2_000_000_000))
    }

    private static func send(_ inputs: [INPUT]) throws {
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

    private static func buttonFlags(_ button: MouseButton, isDown: Bool) -> DWORD {
        switch (button, isDown) {
        case (.left, true): return DWORD(MOUSEEVENTF_LEFTDOWN)
        case (.left, false): return DWORD(MOUSEEVENTF_LEFTUP)
        case (.right, true): return DWORD(MOUSEEVENTF_RIGHTDOWN)
        case (.right, false): return DWORD(MOUSEEVENTF_RIGHTUP)
        case (.middle, true): return DWORD(MOUSEEVENTF_MIDDLEDOWN)
        case (.middle, false): return DWORD(MOUSEEVENTF_MIDDLEUP)
        }
    }

    /// Commands whose Mac chord is another one on Windows, not the same key with Ctrl. The rest of the app, the safety
    /// gate included, speaks the Mac's; only what is typed changes.
    static func windowsChord(for combo: KeyCombo) -> (key: String, modifiers: Set<Modifier>) {
        switch (combo.key, combo.modifiers) {
        case ("f", [.command, .control]): ("f11", [])
        case ("q", [.command]): ("f4", [.option])
        case ("delete", [.command, .option]): ("forward-delete", [.shift])
        case ("up", [.command]): ("home", [.control])
        case ("down", [.command]): ("end", [.control])
        case ("left-bracket", [.command]): ("left", [.option])
        case ("right-bracket", [.command]): ("right", [.option])
        case ("show-desktop", []): ("d", [])
        default: (combo.key, combo.modifiers)
        }
    }

    static func pressInputs(_ combo: KeyCombo, agentTag: UInt) throws -> [INPUT] {
        let chord = windowsChord(for: combo)
        // With the desktop or the taskbar in front, Alt+F4 asks to shut the computer down.
        if chord.key == "f4", chord.modifiers.contains(.option),
           foregroundWindow().map(isTheDesktop) ?? true {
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
        if ["print-screen", "show-desktop"].contains(combo.key) { heldVirtualKeys.append(WORD(VK_LWIN)) }
        for virtualKey in heldVirtualKeys {
            inputs.append(keyInput(virtualKey: virtualKey, agentTag: agentTag))
        }
        // .function has no Windows modifier key; it is dropped rather than
        // mapped to something unrelated.
        let (key, extended) = try virtualKey(for: chord.key)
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
        let named: [String: (UInt32, Bool)] = [
            "return": (0x0D, false), "escape": (0x1B, false), "tab": (0x09, false),
            "space": (0x20, false), "delete": (0x08, false), "forward-delete": (0x2E, true),
            "home": (0x24, true), "end": (0x23, true), "page-up": (0x21, true),
            "page-down": (0x22, true), "up": (0x26, true), "down": (0x28, true),
            "left": (0x25, true), "right": (0x27, true),
            "comma": (0xBC, false), "period": (0xBE, false), "slash": (0xBF, false),
            "backslash": (0xDC, false), "minus": (0xBD, false), "equal": (0xBB, false),
            "left-bracket": (0xDB, false), "right-bracket": (0xDD, false),
            "semicolon": (0xBA, false), "quote": (0xDE, false), "grave": (0xC0, false),
            "media-play-pause": (0xB3, true), "media-next": (0xB0, true), "media-previous": (0xB1, true),
            "volume-up": (0xAF, true), "volume-down": (0xAE, true), "volume-mute": (0xAD, true),
            "print-screen": (0x2C, true), "show-desktop": (0x44, false), "start-menu": (0x5B, true),
        ]
        if let entry = named[canonicalKey] {
            return (WORD(entry.0), entry.1)
        }
        if let rangeIndex = canonicalKey.firstIndex(where: { _ in true }), canonicalKey.count == 1 {
            let character = canonicalKey[rangeIndex]
            if character.isLetter, let ascii = character.asciiValue {
                return (WORD(ascii & 0xDF), false) // VK_A...VK_Z layout-independent
            }
            if character.isNumber, let ascii = character.asciiValue {
                return (WORD(ascii), false) // VK_0...VK_9
            }
        }
        if canonicalKey.hasPrefix("f"), let number = Int(canonicalKey.dropFirst()), (1...24).contains(number) {
            return (WORD(0x6F + number), false) // VK_F1...VK_F24
        }
        // No fallback: every canonical key is listed above, so an unmapped
        // key (e.g. f13 before this table covered it) must fail loudly
        // instead of silently injecting some other character.
        throw VersaillesError.invalidInput("No Windows virtual key for canonical key: \(canonicalKey)")
    }
}
