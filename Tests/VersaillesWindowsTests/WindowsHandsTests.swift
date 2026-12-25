import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// What the driver sends and how long it waits, with nothing reaching Windows, and what the person holds meanwhile.
private final class Hands: @unchecked Sendable {
    /// One event, as the program in front would tell it.
    enum Step: Equatable {
        case down(Int32), up(Int32), move, button(Int32), wheel(Int32), sideways(Int32), letter(UInt16), pause(Duration)
    }

    private let lock = NSLock()
    private var recorded: [Step] = []
    private var down: Set<Int32>
    private var held: Set<Int32>?
    /// Of the one that lets go of a key in the instant before it is pressed for them.
    private var letsGoWhenAsked: Int
    private var inputThroughCount = 0

    init(down: Set<Int32> = [], held: Set<Int32>? = [], letsGoWhenAsked: Int = .max) {
        (self.down, self.held, self.letsGoWhenAsked) = (down, held, letsGoWhenAsked)
    }

    var steps: [Step] { lock.withLock { recorded } }
    /// The keys Windows has as down in the end.
    var keysDown: Set<Int32> { lock.withLock { down } }
    var inputThroughCalls: Int { lock.withLock { inputThroughCount } }

    /// `focused`: the field that has the keyboard, as a number.
    func driver(agentTag: UInt = 7, focused: UInt = 0) -> WindowsInputDriver {
        WindowsInputDriver(
            agentTag: agentTag, sink: { inputs in self.lock.withLock { inputs.forEach(self.take) } },
            modifiers: .init(
                down: { self.lock.withLock { Set(self.down.map { WORD($0) }) } },
                held: {
                    self.lock.withLock {
                        self.letsGoWhenAsked -= 1
                        if self.letsGoWhenAsked < 0 { self.held = [] }
                        return self.held.map { Set($0.map { WORD($0) }) }
                    }
                }),
            focusedWindow: { HWND(bitPattern: focused) },
            letInputThrough: { self.lock.withLock { self.inputThroughCount += 1 } },
            pause: { pause in self.lock.withLock { self.recorded.append(.pause(pause)) } },
            runMouseSequence: { work in try work { Task.isCancelled } })
    }

    private func take(_ input: INPUT) {
        let expected: ULONG_PTR = input.type == DWORD(INPUT_KEYBOARD) ? input.ki.dwExtraInfo : input.mi.dwExtraInfo
        #expect(expected == 7, "an event without the mark is taken for the person's")
        if input.type == DWORD(INPUT_KEYBOARD) {
            let isUp = input.ki.dwFlags & DWORD(KEYEVENTF_KEYUP) != 0, key = Int32(input.ki.wVk)
            if input.ki.dwFlags & DWORD(KEYEVENTF_UNICODE) != 0 {
                if !isUp { recorded.append(.letter(input.ki.wScan)) }
                return
            }
            recorded.append(isUp ? .up(key) : .down(key))
            let sided = [VK_CONTROL: VK_LCONTROL, VK_MENU: VK_LMENU, VK_SHIFT: VK_LSHIFT][key] ?? key
            if isUp { down.remove(sided) } else { down.insert(sided) }
        } else if input.mi.dwFlags & DWORD(MOUSEEVENTF_MOVE) != 0 {
            #expect(input.mi.dwFlags == DWORD(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK))
            recorded.append(.move)
        } else if input.mi.dwFlags == DWORD(MOUSEEVENTF_WHEEL) {
            recorded.append(.wheel(Int32(bitPattern: input.mi.mouseData)))
        } else if input.mi.dwFlags == DWORD(MOUSEEVENTF_HWHEEL) {
            recorded.append(.sideways(Int32(bitPattern: input.mi.mouseData)))
        } else {
            recorded.append(.button(Int32(bitPattern: input.mi.dwFlags)))
        }
    }
}

@Suite struct WindowsHandsTests {
    private let point = Point(x: 40, y: 50)
    private static let nothing: [Hands.Step] = [.down(0xE8), .up(0xE8)]
    /// The main button of this computer, which may be the one on the right.
    private static let (press, release) = GetSystemMetrics(SM_SWAPBUTTON) == 0
        ? (Hands.Step.button(MOUSEEVENTF_LEFTDOWN), Hands.Step.button(MOUSEEVENTF_LEFTUP))
        : (.button(MOUSEEVENTF_RIGHTDOWN), .button(MOUSEEVENTF_RIGHTUP))

    // MARK: the wheel

    /// "Desce", a page, the end of the page, and the continuous scroll: each went up, or hundreds of times too far.
    @Test(arguments: [
        (-400, [Int32](repeating: -120, count: 4)), (-600, [Int32](repeating: -120, count: 6)), (400, [Int32](repeating: 120, count: 4)),
        (-100_000, [Int32](repeating: -1_200, count: 100)), (ScrollWay.top.dy, [Int32](repeating: 1_200, count: 100)),
        // However far it is told to go, it ends.
        (-1e300, [Int32](repeating: -1_200, count: 100)), (-11, [-13]), (-150, [-120, -60]), (0, []), (.nan, []), (-.infinity, []),
    ] as [(Double, [Int32])])
    func thePageMovesAsMuchAsWasAsked(_ points: Double, _ turns: [Int32]) {
        #expect(WindowsInputDriver.wheelTurns(points: points, linesInANotch: 3) == turns)
        #expect(turns.allSatisfy { Int16(exactly: $0) != nil }, "the message has 16 bits for it")
    }

    /// A program multiplies a notch by the lines the person chose, so fewer notches go when they are more.
    @Test(arguments: [(1, -1_440), (3, -480), (10, -144), (.max, -60), (0, -1_440)] as [(UInt32, Int32)])
    func aScrollIsAsLongWhateverTheWheelIsSetTo(_ lines: UInt32, _ turn: Int32) {
        #expect(WindowsInputDriver.wheelTurns(points: -400, linesInANotch: lines).reduce(0, +) == turn)
    }

    @Test func downAndLeftAreWhatTheRestOfTheAppMeans() async throws {
        let hands = Hands()
        try await hands.driver().execute(.scroll(at: point, dx: 10, dy: -10))
        let steps = hands.steps
        #expect(steps.first == .move && steps.contains(.pause(.milliseconds(16))))
        let wheels = steps.compactMap { if case let .wheel(turn) = $0 { turn } else { nil } }
        let sideways = steps.compactMap { if case let .sideways(turn) = $0 { turn } else { nil } }
        #expect(wheels.count == 1 && wheels[0] < 0 && sideways.count == 1 && sideways[0] < 0)
    }

    // MARK: Enter

    /// In Run, in Save as and in an old form it wrote a line break that nobody saw, and the step was told as done.
    @Test(arguments: [("EDIT", 0, true), ("EDIT", ES_MULTILINE, false), ("RICHEDIT50W", 0, true), ("RICHEDIT50W", ES_MULTILINE, false),
                      ("BUTTON", ES_MULTILINE, true)] as [(String, Int32, Bool)])
    func enterConfirmsWhereThereIsOneLine(_ kind: String, _ style: Int32, _ isPressed: Bool) async throws {
        LoadLibraryW(wideString("Msftedit.dll"))
        let stage = Stage { let top = Stage.top(); return [top, Stage.child(kind, "calc", of: top, style)] }
        let field = UInt(bitPattern: try #require(stage.made.last))
        let hands = Hands()
        try await hands.driver(focused: field).execute(.press(KeyCombo(key: "return", modifiers: [])))
        #expect(hands.steps == (isPressed ? [.down(VK_RETURN), .up(VK_RETURN)] : []))
        let written = GetWindowTextLengthW(HWND(bitPattern: field))
        #expect(isPressed ? written == 4 : written > 4, "the line break is in the text only where there are many")
    }

    // MARK: clicks and drags

    @Test func everyWheelTurnKeepsTheOverlayFromTakingTheMouse() async throws {
        let hands = Hands()
        try await hands.driver().execute(.scroll(at: point, dx: 0, dy: -100_000))
        #expect(hands.inputThroughCalls == 101, "one before the move and one before each of the 100 turns")
    }

    @Test func aCancelledScrollOnTheMouseThreadStopsEarly() async {
        let state = OSAllocatedUnfairLock(initialState: (turns: 0, task: Optional<Task<Void, Error>>.none))
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let driver = WindowsInputDriver(
            agentTag: 7,
            sink: { inputs in
                guard inputs.contains(where: { $0.type == DWORD(INPUT_MOUSE) && $0.mi.dwFlags == DWORD(MOUSEEVENTF_WHEEL) }) else { return }
                let task = state.withLock { state -> Task<Void, Error>? in
                    state.turns += 1
                    return state.turns == 2 ? state.task : nil
                }
                task?.cancel()
            },
            modifiers: .init(down: { [] }, held: { [] }),
            focusedWindow: { nil },
            letInputThrough: {},
            pause: { _ in Thread.sleep(forTimeInterval: 0.005) })
        let point = self.point
        let task = Task {
            for await _ in ready { break }
            try await driver.execute(.scroll(at: point, dx: 0, dy: -100_000))
        }
        state.withLock { $0.task = task }
        signal.yield()
        signal.finish()
        #expect(await task.result.isFailure)
        let sent = state.withLock { $0.turns }
        #expect(sent >= 2 && sent < 100, "stopped after cancellation instead of sending all \(sent)")
    }

    @Test func aPressLastsAsLongAsAFinger() async throws {
        let hands = Hands()
        try await hands.driver().execute(.click(button: .left, at: point, count: 2))
        #expect(hands.steps == [.move, Self.press, .pause(ClickPacing.pressHold), Self.release, .pause(ClickPacing.betweenClicks),
                                Self.press, .pause(ClickPacing.pressHold), Self.release])
    }

    /// The step that was stopped in the middle of a press still lets the button go.
    @Test func aStoppedClickLetsTheButtonGo() async {
        let hands = Hands(), driver = hands.driver(), point = self.point
        let stopped = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await driver.execute(.click(button: .left, at: point, count: 1))
        }
        #expect(await stopped.result.isFailure && hands.steps.isEmpty, "stopped before it began")
        let released = Task {
            try await driver.execute(.mouseDown(button: .left, at: point))
            withUnsafeCurrentTask { $0?.cancel() }
            try await driver.execute(.mouseUp(button: .left, at: point))
        }
        #expect(await !released.result.isFailure)
        #expect(hands.steps == [.move, Self.press, .move, Self.release])
    }

    @Test(arguments: [(MouseButton.left, MOUSEEVENTF_RIGHTDOWN), (.right, MOUSEEVENTF_LEFTDOWN), (.middle, MOUSEEVENTF_MIDDLEDOWN)])
    func theMainButtonOfALeftHandedPersonIsTheOneOnTheRight(_ button: MouseButton, _ flag: Int32) {
        #expect(WindowsInputDriver.buttonFlags(button, isDown: true, areSwapped: true) == DWORD(flag))
    }

    /// Windows multiplies back and cuts the rest off: every pixel of the screens has to come back as itself.
    @Test(arguments: [(0, 1_024), (0, 1_920), (-1_920, 3_840), (-2_560, 7_680), (100, 15_360)] as [(Int32, Int32)])
    func theCursorGoesToThePixelAsked(_ first: Int32, _ count: Int32) {
        for pixel in first..<(first + count) {
            let place = Int64(WindowsInputDriver.place(Double(pixel) + 0.4, from: first, count: count))
            #expect(Int32(place * Int64(count) / 65_536) + first == pixel)
        }
        #expect(WindowsInputDriver.place(-1e12, from: first, count: count) >= 0)
        #expect(WindowsInputDriver.place(1e12, from: first, count: count) < 65_536)
    }

    // MARK: the keys the person holds

    /// Ctrl+Alt+Space called the assistant and is still down: each letter would be a command of the menu.
    @Test func whatIsTypedIsNotACommandOfTheKeysStillHeld() async throws {
        let hands = Hands(down: [VK_LCONTROL, VK_LMENU], held: [VK_LCONTROL, VK_LMENU])
        try await hands.driver().execute(.typeText("oi"))
        #expect(hands.steps == Self.nothing + [.up(VK_LCONTROL), .up(VK_LMENU), .letter(0x6F), .letter(0x69), .down(VK_LCONTROL), .down(VK_LMENU)]
            + Self.nothing)
        #expect(hands.keysDown == [VK_LCONTROL, VK_LMENU])
    }

    /// With nobody watching the keyboard, or with the key already let go, pressing it again would leave it down for good.
    @Test(arguments: [nil, []] as [Set<Int32>?]) func aKeyNoLongerHeldIsNotPressedAgain(_ held: Set<Int32>?) async throws {
        let hands = Hands(down: [VK_RSHIFT], held: held)
        try await hands.driver().execute(.typeText("a"))
        #expect(hands.steps == [.up(VK_RSHIFT), .letter(0x61)])
        #expect(hands.keysDown.isEmpty)
    }

    @Test func aKeyLetGoWhileItWasGivenBackIsNotLeftDown() async throws {
        let hands = Hands(down: [VK_LSHIFT], held: [VK_LSHIFT], letsGoWhenAsked: 1)
        try await hands.driver().execute(.typeText("a"))
        #expect(hands.steps == [.up(VK_LSHIFT), .letter(0x61), .down(VK_LSHIFT), .up(VK_LSHIFT)])
        #expect(hands.keysDown.isEmpty)
    }

    /// Ctrl+T while the person holds Ctrl and Alt: Alt would make it another one, and Ctrl comes up with the combination.
    @Test func aCombinationIsOnlyItsOwnKeys() async throws {
        let hands = Hands(down: [VK_LCONTROL, VK_LMENU], held: [VK_LCONTROL, VK_LMENU])
        try await hands.driver().execute(.press(KeyCombo(key: "t", modifiers: [.command])))
        #expect(hands.steps == Self.nothing + [.up(VK_LMENU), .down(VK_CONTROL), .down(0x54), .up(0x54), .up(VK_CONTROL),
                                               .down(VK_LCONTROL), .down(VK_LMENU)] + Self.nothing)
        #expect(hands.keysDown == [VK_LCONTROL, VK_LMENU])
    }

    /// Ctrl and a click open another tab, Ctrl and the wheel change the zoom.
    @Test func aClickAndTheWheelAreNotTheOnesOfTheKeysStillHeld() async throws {
        for act in [InputPrimitive.click(button: .left, at: point, count: 1), .scroll(at: point, dx: 0, dy: -400)] {
            let hands = Hands(down: [VK_LCONTROL], held: [VK_LCONTROL])
            try await hands.driver().execute(act)
            #expect(hands.steps.first == .move)
            #expect(hands.steps.contains(.up(VK_LCONTROL)))
            #expect(hands.steps.last == .down(VK_LCONTROL))
        }
    }

    /// Ctrl at the end of a drag makes a copy instead of moving: it only comes back after the button is up.
    @Test func theKeysHeldComeBackAfterADrag() async throws {
        let hands = Hands(down: [VK_LCONTROL], held: [VK_LCONTROL]), driver = hands.driver()
        try await driver.execute(.mouseDown(button: .left, at: point))
        try await driver.execute(.moveMouse(to: Point(x: 60, y: 70)))
        try await driver.execute(.mouseUp(button: .left, at: Point(x: 80, y: 90)))
        #expect(hands.steps == [.move, .up(VK_LCONTROL), Self.press, .move, .move, Self.release, .down(VK_LCONTROL)])
    }

    @Test func nothingIsAddedWhenThePersonHoldsNothing() async throws {
        let hands = Hands()
        try await hands.driver().execute(.press(KeyCombo(key: "c", modifiers: [.command])))
        #expect(hands.steps == [.down(VK_CONTROL), .down(0x43), .up(0x43), .up(VK_CONTROL)])
    }

    /// Ctrl+W does nothing in the Calculator, asks for a size in Paint and erases a word in a terminal.
    @Test(arguments: [
        ("CalculatorApp", "ApplicationFrameWindow", nil), ("mspaint", "MSPaintApp", nil), ("SystemSettings", "ApplicationFrameWindow", nil),
        ("cmd", "ConsoleWindowClass", nil), ("WindowsTerminal", "CASCADIA_HOSTING_WINDOW_CLASS", [.control, .shift]),
        ("msedge", "Chrome_WidgetWin_1", [.command]), ("explorer", "CabinetWClass", [.command]), ("WINWORD", "OpusApp", [.command]),
    ] as [(String, String, Set<Modifier>?)])
    func aWindowClosesTheWayItsProgramKnows(_ program: String, _ windowClass: String, _ keys: Set<Modifier>?) {
        #expect(WindowsInputDriver.closingKeys(of: program, windowClass: windowClass) == keys)
    }

    // MARK: typing

    /// A long text can be stopped, and a figure of two halves goes out whole.
    @Test func aLongTextGoesInPiecesWithEachFigureWhole() async throws {
        let sizes = OSSizes(), text = String(repeating: "ação ", count: 30) + String(repeating: "🥛", count: 15)
        let driver = WindowsInputDriver(sink: { sizes.add($0) }, modifiers: .init(down: { [] }, held: { [] }),
                                        focusedWindow: { nil }, letInputThrough: {})
        try await driver.execute(.typeText(text))
        #expect(sizes.text == text)
        #expect(sizes.pieces.allSatisfy { $0.count <= UnicodeTypingChunker.defaultMaxUTF16Units && String(validating: $0, as: UTF16.self) != nil })
    }

    private final class OSSizes: @unchecked Sendable {
        private(set) var pieces: [[UInt16]] = []
        var text: String { String(decoding: pieces.joined(), as: UTF16.self) }
        func add(_ inputs: [INPUT]) {
            pieces.append(inputs.filter { $0.ki.dwFlags & DWORD(KEYEVENTF_KEYUP) == 0 }.map(\.ki.wScan))
        }
    }
}

private extension Result {
    var isFailure: Bool { if case .failure = self { true } else { false } }
}
