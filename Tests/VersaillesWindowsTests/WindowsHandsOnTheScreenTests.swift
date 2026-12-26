import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import CWinNative
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// A window of this test, over the others, that writes down what the mouse and the keyboard bring it.
final class TouchedWindow: @unchecked Sendable {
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

    /// `isSizable`: with the frame of an ordinary window, which can be made larger and smaller.
    init(withField: Bool = false, isSizable: Bool = false) {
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
                window = CreateWindowExW(DWORD(WS_EX_TOPMOST), name.baseAddress, wideString("Versailles test"), (isSizable ? DWORD(WS_OVERLAPPEDWINDOW) : DWORD(WS_POPUP) | DWORD(WS_MINIMIZEBOX)) | DWORD(WS_VISIBLE),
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
    /// Which window is under the cursor: another suite opening one on top takes the wheel and the drag.
    var underTheCursor: String {
        var cursor = POINT()
        GetCursorPos(&cursor)
        let at = " at \(cursor.x),\(cursor.y)"
        guard let under = WindowFromPoint(cursor) else { return "none" + at }
        if under == window { return "ours" + at }
        var pid: DWORD = 0
        _ = GetWindowThreadProcessId(under, &pid)
        return windowClass(under) + " " + (processAppRef(pid: Int32(bitPattern: pid)).name) + at
    }
    var heard: [Heard] { lock.withLock { recorded } }
    /// Notches of the wheel, 120 each.
    var turns: [Int] { heard.filter { $0.message == UINT(WM_MOUSEWHEEL) }.map { Int(Int16(truncatingIfNeeded: $0.wide >> 16)) } }
    /// Where the cursor was, inside, at each movement with the main button down.
    var dragged: [Point] {
        heard.filter { $0.message == UINT(WM_MOUSEMOVE) && $0.wide & WPARAM(MK_LBUTTON) != 0 }
            .map { Point(x: Double($0.long & 0xFFFF), y: Double($0.long >> 16 & 0xFFFF)) }
    }
    var text: String {
        var units = [WCHAR](repeating: 0, count: Int(GetWindowTextLengthW(field)) + 1)
        let count = GetWindowTextW(field, &units, Int32(units.count))
        return String(decoding: units.prefix(Int(count)), as: UTF16.self)
    }

    /// It is there in a few milliseconds, and in seconds on a computer that builds something else meanwhile.
    func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}

// With the pill suite: that one already runs one test at a time, so no other window is born beside these.
extension WindowsPillTests {
    private var driver: WindowsInputDriver { WindowsInputDriver() }
    private var apps: WindowsApplicationController { WindowsApplicationController() }

    /// One window after the other: argument cases of a test still share the mouse, even in a serialized suite.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func theWheelTurnsAsMuchAsWasAsked() async throws {
        var lines: UINT = 0
        SystemParametersInfoW(UINT(SPI_GETWHEELSCROLLLINES), 0, &lines, 0)
        try #require(lines == 3)
        for (points, turned) in [(-400.0, -480), (-600.0, -720), (-100_000.0, -120_000), (-11.0, -13), (400.0, 480)] {
            let window = TouchedWindow()
            try #require(await window.isUnderTheMouse())
            try await driver.execute(.moveMouse(to: window.middle))
            try #require(await window.settles { WindowFromPoint(POINT(x: LONG(window.middle.x), y: LONG(window.middle.y))) == window.window })
            try await driver.execute(.scroll(at: window.middle, dx: 0, dy: points))
            let arrived = await window.settles { window.turns.reduce(0, +) == turned }
            #expect(arrived, "\(points): \(window.turns) under=\(window.underTheCursor)")
            window.close()
        }
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func twoClicksAreADoubleClick() async throws {
        let window = TouchedWindow()
        defer { window.close() }
        try #require(await window.isUnderTheMouse())
        try await driver.execute(.click(button: .left, at: window.middle, count: 2))
        let kinds = [WM_LBUTTONDOWN, WM_LBUTTONUP, WM_LBUTTONDBLCLK, WM_RBUTTONDOWN].map { UINT($0) }
        #expect(await window.settles { window.heard.filter { $0.message == UINT(WM_LBUTTONUP) }.count == 2 })
        #expect(window.heard.map(\.message).filter(kinds.contains) == [WM_LBUTTONDOWN, WM_LBUTTONUP, WM_LBUTTONDBLCLK, WM_LBUTTONUP].map { UINT($0) })
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func theWindowSeesEachStepOfADrag() async throws {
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
        #expect(await window.settles { window.heard.contains { $0.message == UINT(WM_LBUTTONUP) } }, "under=\(window.underTheCursor)")
        let seen = Set(window.dragged)
        #expect(steps.dropFirst().allSatisfy { seen.contains(Point(x: $0.x - 200, y: $0.y - 200)) }, "\(window.dragged) under=\(window.underTheCursor)")
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func theCursorGoesToThePixelAsked() async throws {
        for (x, y) in [(0, 0), (1, 1), (333, 222), (GetSystemMetrics(SM_CXSCREEN) - 1, GetSystemMetrics(SM_CYSCREEN) - 1)] as [(Int32, Int32)] {
            try await driver.execute(.moveMouse(to: Point(x: Double(x), y: Double(y))))
            var place = POINT()
            let read = GetCursorPos(&place)
            #expect(read && place.x == x && place.y == y,
                    "requested (\(x), \(y)), read (\(place.x), \(place.y)), GetCursorPos returned \(read)")
        }
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func aMinimizedWindowComesBackInFrontWithItsText() async throws {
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

    /// D10: after opening, the wait for the app in front. The Calculator used to take the whole 3 s.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func howLongUntilTheOpenedAppIsSeenInFront() async throws {
        _ = apps.readAgain()
        let waiter = WindowsFrontApplicationWaiter()
        for name in ["Calculator", "Notepad", "File Explorer", "Microsoft Edge"] {
            let already = Set(applicationWindows().map { handleValue($0.handle) })
            let openedAt = ContinuousClock.now
            let opened = try await apps.open(application: name)
            let openMs = Int((ContinuousClock.now - openedAt) / .milliseconds(1))
            let start = ContinuousClock.now
            let came = await waiter.waitUntilFront(opened, timeout: .seconds(3))
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let front = foregroundWindow()
            let otherPID = AppRef(bundleID: opened.bundleID, name: opened.name, pid: opened.pid &+ 10_000)
            let otherStart = ContinuousClock.now
            let cameByName = await waiter.waitUntilFront(otherPID, timeout: .milliseconds(200))
            let otherMs = Int((ContinuousClock.now - otherStart) / .milliseconds(1))
            print("WAIT \(name): open \(openMs) ms, came=\(came) in \(ms) ms, other pid came=\(cameByName) in \(otherMs) ms, opened pid=\(opened.pid) id=\(opened.bundleID ?? "-") front pid=\(front?.pid ?? -1) id=\(front?.appRef.bundleID ?? "-") class=\(front.map { windowClass($0.handle) } ?? "-")")
            fflush(stdout)
            #expect(came && ms < 500, "\(name) wait \(ms) ms")
            #expect(cameByName && otherMs < 200, "\(name) was not known by its program")
            for window in applicationWindows() where !already.contains(handleValue(window.handle)) {
                PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            }
        }
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func minimizeMaximizeAndHalfAreAskedOfTheWindow() async throws {
        let window = TouchedWindow(isSizable: true)
        defer { window.close() }
        try #require(await window.isUnderTheMouse())
        let own = processAppRef(pid: Int32(bitPattern: GetCurrentProcessId()))
        try await apps.perform(.minimizeWindow, in: own)
        #expect(await window.settles { IsIconic(window.window) })
        #expect(await WindowsApplicationController.bringForward(window.window))
        try await apps.perform(.maximizeWindow, in: own)
        #expect(await window.settles { IsZoomed(window.window) })
        try await apps.perform(.windowLeft, in: own)
        var place = RECT()
        #expect(GetWindowRect(window.window, &place))
        let mid = GetSystemMetrics(SM_CXSCREEN) / 2
        #expect(place.left < 40 && place.right <= mid + 40, "left \(place.left) right \(place.right) mid \(mid)")
        try await apps.perform(.hideApp, in: own)
        #expect(await window.settles { IsIconic(window.window) })
    }

    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func theClassicMenuIsReadWithoutOpeningIt() async throws {
        let opened = try await apps.open(application: "Notepad")
        defer {
            for window in applicationWindows() where window.pid == opened.pid {
                PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            }
        }
        let window = try #require(largestVisibleWindow(pid: opened.pid))
        #expect(await WindowsApplicationController.bringForward(window.handle))
        let menus = try #require(WindowsMenuCommand.readClassic(opened))
        let items = menus.flatMap { $0.items }
        let new = try #require(items.first { ["novo", "new"].contains(ScreenIntentResolver.normalizedName($0.title)) })
        #expect(new.enabled)
        #expect(new.command > 0)
        #expect(new.accelerator?.contains("N") == true)
        let title = await WindowsNewItemMenuProbe().commandNMenuItemTitle(in: opened, timeout: .seconds(1))
        #expect(title.map(ScreenIntentResolver.normalizedName) == ScreenIntentResolver.normalizedName(new.title))
    }

    /// "Delete" is grey while nothing is selected, which Notepad says only as its menu is about to open.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func theMenuOfNotepadDoesWhatItsItemsSay() async throws {
        let opened = try await apps.open(application: "Notepad")
        defer {
            for window in applicationWindows() where window.pid == opened.pid { PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0) }
        }
        let window = try #require(largestVisibleWindow(pid: opened.pid))
        let text = try #require("Edit".withWide { FindWindowExW(window.handle, nil, $0, nil) })
        func length() -> Int { Int(SendMessageW(text, UINT(WM_GETTEXTLENGTH), 0, 0)) }
        _ = "um dois".withWide { SendMessageW(text, UINT(WM_SETTEXT), 0, LPARAM(Int(bitPattern: $0))) }
        #expect(length() == 7)
        // The machine of the tests is busy, and each reading may take longer than the app waits.
        let menu = WindowsMenuCommand(), delete = ["Excluir", "Delete"], limit = Duration.seconds(2)
        #expect(await menu.pressMenuItem(titledAnyOf: delete, in: opened, timeout: limit) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: ["Selecionar tudo", "Select All"], in: opened, timeout: limit) == .pressed)
        #expect(await settles { SendMessageW(text, UINT(EM_GETSEL), 0, 0) == 7 << 16 })
        #expect(length() == 7)
        #expect(await menu.pressMenuItem(titledAnyOf: delete, in: opened, timeout: limit) == .pressed)
        #expect(await settles { length() == 0 })
        #expect(await menu.offersMenuItem(beginningWithAnyOf: ["desfazer", "undo"], in: opened, timeout: limit))
    }

    /// "Volta pro Bloco de Notas" and "fecha o Bloco de Notas" used to open another window and leave the work behind.
    @Test(.enabled(if: TouchedWindow.hasScreen, "there is no desktop to touch"))
    func askingAgainForAnOpenAppBringsTheSameWindow() async throws {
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

    /// What no key of Windows does: from the middle of the screen, from the whole of it and from the taskbar.
    @Test func aWindowIsPlacedOnEachHalfAndFillsTheScreen() async throws {
        typealias Apps = WindowsWindowPlacement
        let window = TouchedWindow(isSizable: true), handle: HWND = try #require(window.window)
        defer { window.close() }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        #expect(GetMonitorInfoW(MonitorFromWindow(handle, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor))
        let area = monitor.rcWork, middle = area.left + (area.right - area.left) / 2
        func seen() -> RECT {
            var frame = RECT()
            _ = DwmGetWindowAttribute(handle, DWORD(DWMWA_EXTENDED_FRAME_BOUNDS.rawValue), &frame, DWORD(MemoryLayout<RECT>.size))
            return frame
        }
        func covers(_ left: LONG, _ right: LONG) -> Bool {
            let frame = seen()
            return abs(frame.left - left) <= 2 && abs(frame.right - right) <= 2 && abs(frame.top - area.top) <= 2 && abs(frame.bottom - area.bottom) <= 2
        }
        #expect(await Apps.place(handle, onTheRight: false))
        #expect(await window.settles { covers(area.left, middle) }, "\(seen()) in \(area)")
        #expect(await Apps.maximize(handle) && IsZoomed(handle))
        #expect(await Apps.place(handle, onTheRight: true) && !IsZoomed(handle))
        #expect(await window.settles { covers(middle, area.right) }, "\(seen()) in \(area)")
        #expect(await Apps.minimize([handle]) && IsIconic(handle))
        #expect(await Apps.place(handle, onTheRight: false) && !IsIconic(handle))
        #expect(await window.settles { covers(area.left, middle) }, "\(seen()) in \(area)")

        // One of a single size stays as it is, and whoever asked is told.
        let fixed = TouchedWindow()
        defer { fixed.close() }
        #expect(await !Apps.maximize(fixed.window) && !IsZoomed(fixed.window))
        #expect(await !Apps.place(fixed.window, onTheRight: true))
    }

    /// "Aperta control h" and "esconde esse app" are not the same: the first types, and the window stays where it is.
    @Test func controlHIsTypedAndHidesNothing() async throws {
        let window = TouchedWindow(isSizable: true), handle: HWND = try #require(window.window)
        defer { window.close() }
        #expect(await WindowsApplicationController.bringForward(handle))
        for line in ["ctrl+h", "ctrl+m"] {
            guard case let .press(combo)? = Action(line: "press \(line)", on: .windows) else { throw VersaillesError.invalidInput(line) }
            try await driver.execute(.press(combo))
        }
        func pressed() -> Set<WPARAM> { Set(window.heard.filter { $0.message == UINT(WM_KEYDOWN) }.map(\.wide)) }
        #expect(await window.settles { pressed().isSuperset(of: [0x11, 0x48, 0x4D]) }, "\(pressed())")
        #expect(!IsIconic(handle) && IsWindowVisible(handle))
        #expect(await WindowsWindowPlacement.minimize([handle]) && IsIconic(handle))
    }

    /// The whole of it over another program, as a step does it: one without a field, where the text of another test could go.
    @Test func anotherProgramIsMinimizedFilledAndHidden() async throws {
        _ = apps.readAgain()
        func paints() -> [WindowInfo] {
            applicationWindows().filter { executableStem(ofPath: processExecutablePath(pid: $0.pid) ?? "").lowercased() == "mspaint" }
        }
        let already = Set(paints().map { handleValue($0.handle) })
        let paint = try await apps.open(application: "Paint")
        defer {
            Self.close(paints().filter { !already.contains(handleValue($0.handle)) }.map(\.handle))
        }
        #expect(await settles { !WindowsApplicationController.windows(of: paint).isEmpty })
        try await apps.perform(.maximizeWindow, in: paint)
        #expect(WindowsApplicationController.windows(of: paint).contains { IsZoomed($0.handle) })
        try await apps.perform(.minimizeWindow, in: paint)
        #expect(WindowsApplicationController.windows(of: paint).contains { IsIconic($0.handle) })
        try await apps.activate(paint)
        try await apps.perform(.hideApp, in: paint)
        #expect(WindowsApplicationController.windows(of: paint).allSatisfy { IsIconic($0.handle) })
        // What is typed is not done to a window, and an application that shows none has nothing to do it to.
        await #expect(throws: VersaillesError.self) { try await apps.perform(.allWindows, in: paint) }
        await #expect(throws: VersaillesError.self) { try await apps.perform(.minimizeWindow, in: AppRef(bundleID: #"c:\nada\nada.exe"#, name: "nada", pid: 0)) }
    }

    /// A disk of this computer has a bin, and a folder of the network has none. Nothing is deleted.
    @Test func theExplorerSaysWhereAFileWouldGo() async throws {
        #expect(versailles_win_path_has_no_bin(#"C:\Windows\notepad.exe"#) == 0)
        #expect(versailles_win_path_has_no_bin(#"\\servidor\contas\Aluguel.pdf"#) == 1)
        #expect(versailles_win_path_has_no_bin("") == 1 && versailles_win_path_has_no_bin(nil) == 0)

        func explorers() -> [WindowInfo] { applicationWindows().filter { windowClass($0.handle) == "CabinetWClass" } }
        let already = Set(explorers().map { handleValue($0.handle) })
        func opened() -> WindowInfo? { explorers().first { !already.contains(handleValue($0.handle)) } }
        defer { Self.close(opened().map { [$0.handle] } ?? []) }
        for (folder, hasNoBin) in [(FileManager.default.temporaryDirectory.path.replacingOccurrences(of: "/", with: "\\"), false), (#"\\localhost\C$\Windows"#, true)] {
            var isDirectory: ObjCBool = false
            // The second one needs the share of the disk, which not every account opens.
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
                #expect(hasNoBin, "\(folder) is not there")
                continue
            }
            try await openFolder(folder)
            #expect(await settles { opened() != nil })
            let window = try #require(opened())
            #expect(await settles { (versailles_win_explorer_has_no_bin(UnsafeMutableRawPointer(window.handle)) != 0) == hasNoBin }, "\(folder)")
            PostMessageW(window.handle, UINT(WM_CLOSE), 0, 0)
            #expect(await settles { opened() == nil })
        }
        #expect(versailles_win_explorer_has_no_bin(nil) == 0)
    }

    /// What is inside a .zip has no place on the disk, as a photo of a phone has not: deleted there, it is gone. The .zip itself goes to the bin.
    @Test func whatIsInsideAZipHasNoBin() async throws {
        let around = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-zip-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: around, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: around) }
        // "Aluguel.txt", with an "a" in it.
        let name = Array("Aluguel.txt".utf8), entry: [UInt8] = [20, 0, 0, 0, 0, 0, 0, 0, 0x21, 0x50, 0x43, 0xBE, 0xB7, 0xE8, 1, 0, 0, 0, 1, 0, 0, 0, UInt8(name.count), 0, 0, 0]
        let file: [UInt8] = [0x50, 0x4B, 3, 4] + entry + name + [0x61]
        let listed: [UInt8] = [0x50, 0x4B, 1, 2, 20, 0] + entry + [UInt8](repeating: 0, count: 14) + name
        let end: [UInt8] = [0x50, 0x4B, 5, 6, 0, 0, 0, 0, 1, 0, 1, 0, UInt8(listed.count), 0, 0, 0, UInt8(file.count), 0, 0, 0, 0, 0]
        let zip = around.appendingPathComponent("contas-\(around.lastPathComponent).zip")
        try Data(file + listed + end).write(to: zip)

        func opened() -> WindowInfo? {
            applicationWindows().first { windowClass($0.handle) == "CabinetWClass" && $0.title.contains(around.lastPathComponent) }
        }
        defer { Self.close(opened().map { [$0.handle] } ?? []) }
        try await openFolder(zip.path.replacingOccurrences(of: "/", with: "\\"))
        #expect(await settles { opened() != nil })
        let window = try #require(opened()), reader = WindowsAccessibilityReader()
        #expect(await WindowsApplicationController.bringForward(window.handle))
        func item() async throws -> ScreenElement? {
            try await reader.snapshot(AccessibilityQuery(app: window.appRef, maxElements: 600, maxDepth: 40, interactiveOnly: false, includeOffscreen: false))
                .elements.first { $0.role == .row && $0.title?.hasPrefix("Aluguel") == true }
        }
        var found: ScreenElement?
        for _ in 0..<60 where found == nil {
            found = try await item()
            if found == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await reader.perform("AXPress", on: try #require(found).id)
        #expect(await settles { versailles_win_explorer_has_no_bin(UnsafeMutableRawPointer(window.handle)) == 1 })
        #expect(versailles_win_path_has_no_bin(zip.path.replacingOccurrences(of: "/", with: "\\")) == 0)
    }

    /// "Abre a pasta downloads", through the executor as the session has it: what comes next is done in the window of that folder, and another one
    /// of the Explorer was in front.
    @Test func aFolderThatWindowsKnowsOpensInFront() async throws {
        func folders() -> [WindowInfo] { applicationWindows().filter { windowClass($0.handle) == "CabinetWClass" } }
        let already = Set(folders().map { handleValue($0.handle) })
        defer { Self.close(folders().filter { !already.contains(handleValue($0.handle)) }.map(\.handle)) }
        try await openFolder(#"C:\Windows"#)
        #expect(await settles { folders().contains { !already.contains(handleValue($0.handle)) } })
        let other = try #require(folders().first { !already.contains(handleValue($0.handle)) })
        #expect(await WindowsApplicationController.bringForward(other.handle))

        let opened = try await apps.open(application: "shell:Downloads")
        let front = try #require(foregroundWindow())
        #expect(windowClass(front.handle) == "CabinetWClass" && handleValue(front.handle) != handleValue(other.handle))
        #expect(opened.pid == front.pid && KnownApplications.isExplorer(opened.bundleID))
        // The same again: the window that is already there.
        #expect(try await apps.open(application: "shell:Downloads").pid == front.pid)
        #expect(foregroundWindow().map { handleValue($0.handle) } == handleValue(front.handle))
    }

    /// Of two windows of a program, what is said is about the one in front, not about the largest.
    @Test func theWindowInFrontIsTheOneThatIsRead() async throws {
        let large = TouchedWindow(isSizable: true), small = TouchedWindow()
        defer { small.close(); large.close() }
        let own = Int32(bitPattern: GetCurrentProcessId())
        #expect(await WindowsWindowPlacement.maximize(large.window))
        for window in [small, large, small] {
            let handle: HWND = try #require(window.window)
            #expect(await WindowsApplicationController.bringForward(handle))
            let read = largestVisibleWindow(pid: own)
            #expect(read.map { handleValue($0.handle) } == handleValue(handle))
        }
    }

    /// One click on a file chooses it, as by hand: what opens it is the second one. What comes next reaches it: the field of its
    /// name, the bin. The folder is of this test, and comes back from the bin before it is thrown away.
    @Test func oneClickOnAFileChoosesItWithoutOpeningIt() async throws {
        let around = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-escolha-\(UUID().uuidString.prefix(8))")
        let name = "Boletos de teste", folder = around.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: around) }
        func opened() -> WindowInfo? {
            applicationWindows().first { windowClass($0.handle) == "CabinetWClass" && $0.title.contains(around.lastPathComponent) }
        }
        try await openFolder(around.path.replacingOccurrences(of: "/", with: "\\"))
        #expect(await settles { opened() != nil })
        let window = try #require(opened())
        defer { Self.close([window.handle]) }
        // Smaller than the desktop, which is of the same program.
        ShowWindow(window.handle, SW_RESTORE)
        #expect(SetWindowPos(window.handle, nil, 40, 40, 1000, 640, UINT(SWP_NOZORDER | SWP_NOACTIVATE)))
        #expect(await WindowsApplicationController.bringForward(window.handle))

        let reader = WindowsAccessibilityReader()
        func screen() async throws -> AccessibilitySnapshot {
            try await reader.snapshot(AccessibilityQuery(app: window.appRef, maxElements: 600, maxDepth: 40, interactiveOnly: false, includeOffscreen: false))
        }
        func seen(_ isDone: (AccessibilitySnapshot) -> Bool) async throws -> AccessibilitySnapshot? {
            for _ in 0..<60 {
                let now = try await screen()
                if isDone(now) { return now }
                try await Task.sleep(for: .milliseconds(50))
            }
            return nil
        }
        func item(_ screen: AccessibilitySnapshot) -> ScreenElement? { screen.elements.first { $0.role == .row && $0.title == name } }

        let first = try await seen { item($0) != nil }
        let read = try await screen(), rows = read.elements.filter { $0.role == .row }.map { $0.title ?? "-" }
        let file = try #require(first.flatMap(item), "\(read.windowTitle ?? "-"): \(rows)")
        // A list item announces AXSelect rather than AXPress so single clicks select the row like on Mac.
        #expect(!file.actions.contains("AXPress") && file.actions.contains("AXSelect"))
        // Put focus in the address bar first so select must return keyboard focus to the chosen file.
        try await driver.execute(.press(try KeyCombo(key: "l", modifiers: [.command])))
        try await reader.select(file.id)
        let chosen = try await seen { item($0)?.isSelected == true }
        #expect(chosen != nil)
        #expect(opened() != nil, "it was opened")

        // Its name is the field that is being written in, and Escape leaves it as it was.
        try await driver.execute(.press(try KeyCombo(key: "f2")))
        func isWriting() async -> Bool { await reader.focusedElement()?.role == .textField }
        for _ in 0..<60 where await !isWriting() { try await Task.sleep(for: .milliseconds(50)) }
        let written = await isWriting()
        #expect(written)
        try await driver.execute(.press(try KeyCombo(key: "escape")))
        for _ in 0..<60 where await isWriting() { try await Task.sleep(for: .milliseconds(50)) }
        let isStillWritten = await isWriting()
        #expect(!isStillWritten)

        try await driver.execute(.press(try KeyCombo(key: "forward-delete")))
        #expect(await settles { !FileManager.default.fileExists(atPath: folder.path) }, "it was not deleted")
        // Explorer can only undo it some milliseconds after the folder leaves the disk, and a key pressed before that may be lost.
        // Its list letting go of the item is what says so, and what the app waits for after a deletion.
        let emptied = try await seen { item($0) == nil }
        #expect(emptied != nil, "it stayed in the list")
        try await driver.execute(.press(try KeyCombo(key: "z", modifiers: [.command])))
        #expect(await settles { FileManager.default.fileExists(atPath: folder.path) }, "it did not come back")

        if let restored = try await seen({ item($0) != nil }).flatMap(item) {
            try await reader.perform("AXPress", on: restored.id)
            #expect(opened() != nil, "direct AXPress opened the folder")
        }
    }

    /// And waits for it: the window that goes away late takes the front from the next test.
    private static func close(_ windows: [HWND]) {
        for window in windows { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }
        for _ in 0..<200 where windows.contains(where: { IsWindow($0) && IsWindowVisible($0) }) { Sleep(20) }
    }

    private func openFolder(_ path: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #"C:\Windows\explorer.exe"#)
        process.arguments = [path]
        try process.run()
    }

    private func settles(_ isDone: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}
