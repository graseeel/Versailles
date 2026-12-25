import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

/// A window of this test, over the others, that writes down what the mouse and the keyboard bring it.
private final class TouchedWindow: @unchecked Sendable {
    struct Heard { var message: UINT, wide: WPARAM, long: LPARAM }

    nonisolated(unsafe) private static var byHandle: [Int: TouchedWindow] = [:]
    private static let table = NSLock()
    private let lock = NSLock()
    private var recorded: [Heard] = []
    private(set) var window: HWND!
    /// A field to write in, all over it.
    private(set) var field: HWND?
    private let className: String

    /// Whether there is a desktop to touch: a service has none, and neither has a computer that is locked.
    static let hasScreen: Bool = {
        var session: DWORD = 0
        guard ProcessIdToSessionId(GetCurrentProcessId(), &session), session != 0,
              let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else { return false }
        return CloseDesktop(desktop)
    }()

    init(withField: Bool = false) {
        className = "VersaillesTouchedWindow-\(UUID().uuidString)"
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            wideString(className).withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.style = UINT(CS_DBLCLKS)
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.lpfnWndProc = { window, message, wide, long in
                    if let window, let owner = TouchedWindow.table.withLock({ TouchedWindow.byHandle[handleValue(window)] }) {
                        owner.lock.withLock { owner.recorded.append(Heard(message: message, wide: wide, long: long)) }
                    }
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_TOPMOST), name.baseAddress, wideString("Versailles test"), DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | DWORD(WS_MINIMIZEBOX),
                                         200, 200, 400, 300, nil, nil, GetModuleHandleW(nil), nil)
                if let window { TouchedWindow.table.withLock { TouchedWindow.byHandle[handleValue(window)] = self } }
                if withField {
                    field = CreateWindowExW(0, wideString("EDIT"), nil, DWORD(WS_CHILD | WS_VISIBLE | ES_MULTILINE | ES_AUTOVSCROLL), 0, 0, 400, 300,
                                            window, nil, GetModuleHandleW(nil), nil)
                    SendMessageW(field, UINT(EM_SETLIMITTEXT), 100_000, 0)
                }
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) {
                if message.message == UINT(WM_APP) { SetFocus(field) }
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
        }
        ready.wait()
    }

    func close() {
        if let window {
            TouchedWindow.table.withLock { TouchedWindow.byHandle[handleValue(window)] = nil }
            PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        }
        _ = wideString(className).withUnsafeBufferPointer { UnregisterClassW($0.baseAddress, GetModuleHandleW(nil)) }
    }
    func focusField() { PostMessageW(window, UINT(WM_APP), 0, 0) }

    /// It exists before the mouse finds it, and what comes in between goes to the window behind.
    func isUnderTheMouse() async -> Bool {
        guard await WindowsApplicationController.bringForward(window) else { return false }
        return await settles { WindowFromPoint(POINT(x: LONG(middle.x), y: LONG(middle.y))) == window }
    }

    var middle: Point { Point(x: 400, y: 350) }
    var heard: [Heard] { lock.withLock { recorded } }
    /// Notches of the wheel, 120 each.
    var turns: [Int] { heard.filter { $0.message == UINT(WM_MOUSEWHEEL) }.map { Int(Int16(truncatingIfNeeded: $0.wide >> 16)) } }
    /// Where the cursor was, inside, at each movement with the main button down.
    var dragged: [Point] {
        heard.filter { $0.message == UINT(WM_MOUSEMOVE) && $0.wide & WPARAM(MK_LBUTTON) != 0 }
            .map { Point(x: Double($0.long & 0xFFFF), y: Double($0.long >> 16 & 0xFFFF)) }
    }
    var text: String { windowTitle(field!) }

    /// It is there in a few milliseconds, and in seconds on a computer that builds something else meanwhile.
    func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}

// One after the other: there is one mouse.
@Suite(.serialized, .enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch")) struct WindowsHandsOnTheScreenTests {
    private let driver = WindowsInputDriver()
    private let apps = WindowsApplicationController()

    /// One window after the other: argument cases of a test still share the mouse, even in a serialized suite.
    @Test func theWheelTurnsAsMuchAsWasAsked() async throws {
        var lines: UINT = 0
        SystemParametersInfoW(UINT(SPI_GETWHEELSCROLLLINES), 0, &lines, 0)
        try #require(lines == 3)
        for (points, turned) in [(-400.0, -480), (-600.0, -720), (-100_000.0, -120_000), (-11.0, -13), (400.0, 480)] {
            let window = TouchedWindow()
            try #require(await window.isUnderTheMouse())
            try await driver.execute(.moveMouse(to: window.middle))
            try #require(await window.settles { WindowFromPoint(POINT(x: LONG(window.middle.x), y: LONG(window.middle.y))) == window.window })
            try await driver.execute(.scroll(at: window.middle, dx: 0, dy: points))
            #expect(await window.settles { window.turns.reduce(0, +) == turned }, "\(points): \(window.turns)")
            window.close()
        }
    }

    @Test func twoClicksAreADoubleClick() async throws {
        let window = TouchedWindow()
        defer { window.close() }
        try #require(await window.isUnderTheMouse())
        try await driver.execute(.click(button: .left, at: window.middle, count: 2))
        let kinds = [WM_LBUTTONDOWN, WM_LBUTTONUP, WM_LBUTTONDBLCLK, WM_RBUTTONDOWN].map { UINT($0) }
        #expect(await window.settles { window.heard.filter { $0.message == UINT(WM_LBUTTONUP) }.count == 2 })
        #expect(window.heard.map(\.message).filter(kinds.contains) == [WM_LBUTTONDOWN, WM_LBUTTONUP, WM_LBUTTONDBLCLK, WM_LBUTTONUP].map { UINT($0) })
    }

    @Test func theWindowSeesEachStepOfADrag() async throws {
        let window = TouchedWindow()
        defer { window.close() }
        try #require(await window.isUnderTheMouse())
        let steps = [(250, 250), (260, 255), (300, 280), (380, 330)].map { Point(x: $0.0, y: $0.1) }
        try await driver.execute(.mouseDown(button: .left, at: steps[0]))
        for step in steps.dropFirst() {
            try await driver.execute(.moveMouse(to: step))
            try await Task.sleep(for: .milliseconds(20))
        }
        try await driver.execute(.mouseUp(button: .left, at: steps[3]))
        #expect(await window.settles { window.heard.contains { $0.message == UINT(WM_LBUTTONUP) } })
        let seen = Set(window.dragged)
        #expect(steps.dropFirst().allSatisfy { seen.contains(Point(x: $0.x - 200, y: $0.y - 200)) }, "\(window.dragged)")
    }

    @Test func theCursorGoesToThePixelAsked() async throws {
        for (x, y) in [(0, 0), (1, 1), (333, 222), (GetSystemMetrics(SM_CXSCREEN) - 1, GetSystemMetrics(SM_CYSCREEN) - 1)] as [(Int32, Int32)] {
            try await driver.execute(.moveMouse(to: Point(x: Double(x), y: Double(y))))
            var place = POINT()
            GetCursorPos(&place)
            #expect(place.x == x && place.y == y)
        }
    }

    @Test func aMinimizedWindowComesBackInFrontWithItsText() async throws {
        let window = TouchedWindow(withField: true)
        defer { window.close() }
        ShowWindow(window.window, SW_MINIMIZE)
        #expect(await window.settles { IsIconic(window.window) })
        #expect(await WindowsApplicationController.bringForward(window.window))
        #expect(!IsIconic(window.window) && foregroundWindow().map { handleValue($0.handle) } == handleValue(window.window))

        window.focusField()
        let text = String(repeating: "Pão de queijo às 9h, ação e emoção. 🥛 ", count: 25)
        try await driver.execute(.typeText(text))
        #expect(await window.settles { window.text == text }, "\(window.text.utf16.count) of \(text.utf16.count)")
    }

    /// "Volta pro Bloco de Notas" and "fecha o Bloco de Notas" used to open another window and leave the work behind.
    @Test func askingAgainForAnOpenAppBringsTheSameWindow() async throws {
        _ = apps.readAgain()
        func pads() -> [WindowInfo] {
            applicationWindows().filter { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "notepad" }
        }
        let already = Set(pads().map { handleValue($0.handle) })
        let first = try await apps.open(application: "Notepad")
        defer {
            for window in pads() where !already.contains(handleValue(window.handle)) {
                PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            }
        }
        #expect(await settles { pads().contains { $0.pid == first.pid } || !pads().isEmpty })
        let opened = pads()
        try #require(!opened.isEmpty)
        if let window = opened.first { ShowWindow(window.handle, SW_MINIMIZE) }
        #expect(await settles { opened.contains { IsIconic($0.handle) } || pads().contains { IsIconic($0.handle) } })
        let again = try await apps.open(application: "Notepad")
        #expect(pads().count == opened.count, "opened another Notepad: \(pads().count) instead of \(opened.count)")
        #expect(again.pid == first.pid || pads().contains { $0.pid == again.pid && !IsIconic($0.handle) })
        #expect(await settles {
            guard let front = foregroundWindow() else { return false }
            return pads().contains { handleValue($0.handle) == handleValue(front.handle) && !IsIconic($0.handle) }
        })
    }

    private func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
