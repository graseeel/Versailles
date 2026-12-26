import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// The sum of "abre a calculadora e calcula 85 vezes 28", typed with the keys of the computer.
private let sum = "85*28=", digits = "2380"

/// A window as the Calculator of Windows 11 is: the display has the focus, and says in its name what it shows.
private final class CalculatorWindow: @unchecked Sendable {
    private struct State { var words: String, number = "0", left: Int? = nil, isNext = false }
    nonisolated(unsafe) private static var states: [Int: State] = [:]
    private static let table = NSLock()
    private let stage: Stage
    var window: HWND { stage.made[0] }
    var shown: String { windowTitle(stage.made[1]) }

    init(_ words: String) {
        stage = Stage {
            let main = Stage.top("Versailles test"), display = Stage.child("STATIC", words + "0", of: main)
            guard let display else { return [main] }
            CalculatorWindow.table.withLock { CalculatorWindow.states[handleValue(display)] = State(words: words) }
            let types: WNDPROC = { window, message, wide, long in
                guard let window, message == UINT(WM_CHAR), let key = Unicode.Scalar(UInt32(wide)).map(Character.init) else {
                    return DefWindowProcW(window, message, wide, long)
                }
                CalculatorWindow.take(key, in: window)
                return 0
            }
            SetWindowLongPtrW(display, GWLP_WNDPROC, unsafeBitCast(types, to: LONG_PTR.self))
            return [main, display]
        }
    }

    private static func take(_ key: Character, in window: HWND) {
        let name: String? = table.withLock {
            guard var state = states[handleValue(window)] else { return nil }
            if key.isNumber {
                state.number = state.isNext || state.number == "0" ? String(key) : state.number + String(key)
                state.isNext = false
            } else if key == "*" {
                (state.left, state.isNext) = (Int(state.number), true)
            } else if key == "=", let left = state.left, let right = Int(state.number) {
                (state.number, state.left, state.isNext) = (String(left * right), nil, true)
            }
            states[handleValue(window)] = state
            return state.words + state.number
        }
        if let name { name.withWide { _ = SetWindowTextW(window, $0) } }
    }
}

extension WindowsPillTests {
    private static let hasScreen: Bool = {
        var session: DWORD = 0
        return ProcessIdToSessionId(GetCurrentProcessId(), &session) && session != 0
    }()

    private static func executor(_ reader: WindowsAccessibilityReader) -> ActionExecutor {
        ActionExecutor(input: WindowsInputDriver(), applications: WindowsApplicationController(), accessibility: reader,
                       textInserter: WindowsTextInserter(reader: reader), style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
    }

    private static func step(_ action: Action) -> ActionStep { ActionStep(id: UUID(), action: action, origin: .fastPath) }

    /// What has the focus, once a window that has just come forward gives it to somebody.
    private static func focused(_ reader: WindowsAccessibilityReader, where isIt: (ScreenElement) -> Bool = { _ in true }) async throws -> ScreenElement? {
        for _ in 0..<200 {
            if let focused = await reader.focusedElement(), isIt(focused) { return focused }
            try await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    @Test(.enabled(if: hasScreen, "there is no desktop to touch"), arguments: ["A exibição é ", "Display is "])
    func aDisplayNamedByWhatItShowsTakesTheWholeSum(_ words: String) async throws {
        let calculator = CalculatorWindow(words), reader = WindowsAccessibilityReader(includeConsoleHostsAsOwn: false, ownProcessIDs: [])
        try #require(await WindowsApplicationController.bringForward(calculator.window))
        let display = try #require(try await Self.focused(reader) { $0.title == words + "0" })
        #expect(display.role == .staticText)
        let outcome = await Self.executor(reader).execute(Self.step(.typeText(text: sum, into: .focused)), approvedTarget: display)
        #expect(outcome == .success, "\(outcome)")
        for _ in 0..<100 where calculator.shown != words + digits { try await Task.sleep(for: .milliseconds(20)) }
        #expect(calculator.shown == words + digits)
        // For anything but the next key, the name says which one it is.
        await #expect(throws: ApprovedElementError.changed(display.id, attribute: "title")) { try await reader.pin(display) }
    }

    /// The Calculator of this computer, in the language it is in. It opens a program, so only who asks for it runs it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_CALCULATOR_TEST"] != nil), .timeLimit(.minutes(1)))
    func theCalculatorOfThisComputerTakesTheWholeSum() async throws {
        let reader = WindowsAccessibilityReader(), executor = Self.executor(reader), before = Set(applicationWindows().map { handleValue($0.handle) })
        let app = try await WindowsApplicationController().open(application: "calculator")
        let window = applicationWindows().first { $0.pid == app.pid && !before.contains(handleValue($0.handle)) }
        // One that was already open is the person's, and stays.
        defer { if let window { PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0) } }
        let focus = try #require(try await Self.focused(reader) { $0.app?.pid == app.pid })
        #expect(await executor.execute(Self.step(.press(try KeyCombo(key: "escape"))), approvedTarget: focus) == .success)
        let display = try #require(try await Self.focused(reader) { $0.app?.pid == app.pid })
        let outcome = await executor.execute(Self.step(.typeText(text: sum, into: .focused)), approvedTarget: display)
        #expect(outcome == .success, "\(outcome) on \(display.rawRole)")
        var shown: [String] = []
        for _ in 0..<40 {
            shown = try await reader.snapshot(AccessibilityQuery(app: app, maxElements: 400, maxDepth: 30, interactiveOnly: false, includeOffscreen: false)).elements.filter { $0.role == .staticText }
                .map { ($0.title ?? $0.value ?? "").filter(\.isNumber) }
            if shown.contains(digits) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(shown.contains(digits), "\(shown)")
    }
}
