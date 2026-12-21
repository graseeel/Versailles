import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Input injection on Windows via `SendInput`.
///
/// `userActivity` never emits: real-user interruption needs low-level hooks
/// (`WH_KEYBOARD_LL`/`WH_MOUSE_LL`), whose callbacks cannot be expressed as
/// Swift closures without a C shim. The CLI loop substitutes console
/// interruption (Esc/Ctrl+C between steps) until that shim exists.
public final class WindowsInputDriver: InputDriver, @unchecked Sendable {
    public var userActivity: AsyncStream<UserInputEvent> {
        AsyncStream { _ in }
    }

    public init() {}

    public func execute(_ primitive: InputPrimitive) async throws {
        try Self.executeSync(primitive)
    }

    static func executeSync(_ primitive: InputPrimitive) throws {
        switch primitive {
        case let .moveMouse(to: point):
            move(to: point)
        case let .mouseDown(button, at: point):
            move(to: point)
            try send([mouseInput(flags: buttonFlags(button, isDown: true))])
        case let .mouseUp(button, at: point):
            move(to: point)
            try send([mouseInput(flags: buttonFlags(button, isDown: false))])
        case let .click(button, at: point, count):
            move(to: point)
            for _ in 0..<max(1, count) {
                try send([
                    mouseInput(flags: buttonFlags(button, isDown: true)),
                    mouseInput(flags: buttonFlags(button, isDown: false)),
                ])
            }
        case let .scroll(at: point, dx, dy):
            move(to: point)
            var inputs: [INPUT] = []
            let clampedDy = min(max(dy, -10_000), 10_000)
            let clampedDx = min(max(dx, -10_000), 10_000)
            if clampedDy != 0 {
                // Positive dy scrolls down (Windows wheel delta is negative for that).
                inputs.append(mouseInput(flags: DWORD(MOUSEEVENTF_WHEEL), data: Int32(-clampedDy * 120)))
            }
            if clampedDx != 0 {
                inputs.append(mouseInput(flags: DWORD(MOUSEEVENTF_HWHEEL), data: Int32(clampedDx * 120)))
            }
            if !inputs.isEmpty { try send(inputs) }
        case let .press(combo):
            try send(pressInputs(combo))
        case let .typeText(text):
            var inputs: [INPUT] = []
            inputs.reserveCapacity(text.utf16.count * 2)
            for unit in text.utf16 {
                inputs.append(unicodeInput(unit, keyUp: false))
                inputs.append(unicodeInput(unit, keyUp: true))
            }
            if !inputs.isEmpty { try send(inputs) }
        }
    }

    private static func move(to point: Point) {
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

    private static func mouseInput(flags: DWORD, data: Int32 = 0) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_MOUSE)
        input.mi.dwFlags = flags
        input.mi.mouseData = DWORD(bitPattern: data)
        return input
    }

    private static func keyInput(virtualKey: WORD, flags: DWORD = 0) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        input.ki.wVk = virtualKey
        input.ki.dwFlags = flags
        return input
    }

    private static func unicodeInput(_ unit: UInt16, keyUp: Bool) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        input.ki.wScan = WORD(unit)
        input.ki.dwFlags = DWORD(KEYEVENTF_UNICODE) | (keyUp ? DWORD(KEYEVENTF_KEYUP) : 0)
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

    private static func pressInputs(_ combo: KeyCombo) throws -> [INPUT] {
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
        for (modifier, virtualKey) in modifierKeys where combo.modifiers.contains(modifier) {
            if !heldVirtualKeys.contains(virtualKey) {
                heldVirtualKeys.append(virtualKey)
            }
        }
        for virtualKey in heldVirtualKeys {
            inputs.append(keyInput(virtualKey: virtualKey))
        }
        // .function has no Windows modifier key; it is dropped rather than
        // mapped to something unrelated.
        let (key, extended) = try virtualKey(for: combo.key)
        let flags = extended ? DWORD(KEYEVENTF_EXTENDEDKEY) : 0
        inputs.append(keyInput(virtualKey: key, flags: flags))
        inputs.append(keyInput(virtualKey: key, flags: flags | DWORD(KEYEVENTF_KEYUP)))
        for virtualKey in heldVirtualKeys.reversed() {
            inputs.append(keyInput(virtualKey: virtualKey, flags: DWORD(KEYEVENTF_KEYUP)))
        }
        return inputs
    }

    private static func virtualKey(for canonicalKey: String) throws -> (WORD, Bool) {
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
