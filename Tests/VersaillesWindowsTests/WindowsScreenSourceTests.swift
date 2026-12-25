import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// A window of one colour, a small square in a corner of the screen unless told otherwise, for as long as a test lasts.
private final class ColouredSquare: @unchecked Sendable {
    private(set) var window: HWND?

    init(_ x: Int32 = 0, _ y: Int32 = 0, _ width: Int32 = 24, _ height: Int32 = 24, style: Int32 = 0) {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            wideString("VersaillesTestSquare").withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.hbrBackground = CreateSolidBrush(0x00FF_00FF)
                kind.lpfnWndProc = { window, message, wide, long in
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | style), name.baseAddress, nil,
                                         DWORD(WS_POPUP) | DWORD(WS_VISIBLE), x, y, width, height, nil, nil, GetModuleHandleW(nil), nil)
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
        }
        ready.wait()
    }

    func close() { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }
}

/// A window with a password field, for as long as a test lasts. The field has a colour that nothing else on the screen has: a
/// picture with that colour in it shows the field, wherever it went.
private final class PasswordFieldWindow: @unchecked Sendable {
    private(set) var window: HWND?
    private(set) var field: HWND?
    private static let made = LockedCount()
    private let blue = UInt32(PasswordFieldWindow.made.next() % 200)

    init(_ x: Int32, _ y: Int32) {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            wideString("VersaillesTestPassword").withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.hbrBackground = CreateSolidBrush(0x00FF_00FF)
                kind.lpfnWndProc = { window, message, wide, long in
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    if message == UINT(WM_CTLCOLOREDIT), let dc = HDC(bitPattern: UInt(wide)) {
                        let colour = COLORREF(truncatingIfNeeded: GetWindowLongPtrW(window, GWLP_USERDATA))
                        SetBkColor(dc, colour)
                        SetDCBrushColor(dc, colour)
                        return LRESULT(Int(bitPattern: GetStockObject(DC_BRUSH)))
                    }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW), name.baseAddress, nil,
                                         DWORD(WS_POPUP) | DWORD(WS_VISIBLE), x, y, 220, 80, nil, nil, GetModuleHandleW(nil), nil)
                SetWindowLongPtrW(window, GWLP_USERDATA, LONG_PTR(blue << 16 | 0xFA03))
                wideString("Edit").withUnsafeBufferPointer { edit in
                    field = CreateWindowExW(0, edit.baseAddress, wideString("segredo"),
                                            DWORD(WS_CHILD | WS_VISIBLE | ES_PASSWORD | ES_AUTOHSCROLL),
                                            10, 20, 200, 28, window, nil, GetModuleHandleW(nil), nil)
                }
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
        }
        ready.wait()
    }

    func close() { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }

    func move(to x: Int32, _ y: Int32) {
        _ = SetWindowPos(window, nil, x, y, 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
        DwmFlush()
    }

    /// Only the field moves, inside a window that does not: what scrolling a page does to a field.
    func moveField(to y: Int32) {
        _ = SetWindowPos(field, nil, 10, y, 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
        DwmFlush()
    }

    /// One point in four each way is looked at: the field is 200 by 28.
    func shows(in pixels: ScreenPixels) -> Bool {
        let points = pixels.buffer.bindMemory(to: UInt32.self), width = Int(pixels.width), colour = 0x03_FA00 | blue
        return stride(from: 0, to: Int(pixels.height), by: 4).contains { y in
            stride(from: y * width, to: (y + 1) * width, by: 4).contains { points[$0] & 0xFF_FFFF == colour }
        }
    }

    var middle: (x: Int, y: Int) {
        var frame = RECT()
        _ = GetWindowRect(field, &frame)
        return (Int(frame.left + frame.right) / 2, Int(frame.top + frame.bottom) / 2)
    }
}

/// Sixty-five password fields: one more than the reader returns.
private final class ManyPasswordFields: @unchecked Sendable {
    private(set) var window: HWND?
    private(set) var fields: [HWND] = []

    init() {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            wideString("VersaillesTestManyPasswords").withUnsafeBufferPointer { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name.baseAddress
                kind.hInstance = GetModuleHandleW(nil)
                kind.hbrBackground = CreateSolidBrush(0x00FF_00FF)
                kind.lpfnWndProc = { window, message, wide, long in
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    return DefWindowProcW(window, message, wide, long)
                }
                RegisterClassW(&kind)
                window = CreateWindowExW(DWORD(WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW), name.baseAddress, nil,
                                         DWORD(WS_POPUP) | DWORD(WS_VISIBLE), 40, 10, 180, 11 * 65 + 8, nil, nil, GetModuleHandleW(nil), nil)
                wideString("Edit").withUnsafeBufferPointer { edit in
                    for index in 0..<65 {
                        if let field = CreateWindowExW(0, edit.baseAddress, wideString("x"),
                                                       DWORD(WS_CHILD | WS_VISIBLE | ES_PASSWORD | ES_AUTOHSCROLL),
                                                       4, Int32(4 + index * 11), 170, 10, window, nil, GetModuleHandleW(nil), nil) {
                            fields.append(field)
                        }
                    }
                }
            }
            ready.signal()
            var message = MSG()
            while GetMessageW(&message, nil, 0, 0) { DispatchMessageW(&message) }
        }
        ready.wait()
    }

    func close() { PostMessageW(window, UINT(WM_CLOSE), 0, 0) }
}

/// Not so in a service, which is what a connection from another computer runs the suites as.
private let hasScreen = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)).map { CloseDesktop($0) } ?? false

@Suite("WindowsScreenSource")
struct WindowsScreenSourceTests {
    private func captureConfig(format: CaptureFormat, maxDimension: Int = 512, excludeOwnWindows: Bool = false) -> CaptureConfiguration {
        CaptureConfiguration(
            display: nil,
            maxDimension: maxDimension,
            format: format,
            idleFPS: 1,
            activeFPS: 2,
            changeThreshold: 0,
            excludeOwnWindows: excludeOwnWindows,
            showsCursor: false
        )
    }

    @Test("displays returns at least one positive-size display with a main")
    func displays() async throws {
        let displays = try await WindowsScreenSource().displays()
        #expect(displays.count >= 1)
        #expect(displays.contains { $0.isMain })
        for display in displays {
            #expect(display.frame.size.width > 0)
            #expect(display.frame.size.height > 0)
        }
    }

    @Test("jpeg capture emits image/jpeg within the pixel budget")
    func jpegCapture() async throws {
        let frame = try await WindowsScreenSource().capture(captureConfig(format: .jpeg(quality: 0.75)))
        #expect(frame.image.mimeType == "image/jpeg")
        let bytes = [UInt8](frame.image.data)
        #expect(bytes.count >= 4)
        #expect(bytes[0] == 0xFF && bytes[1] == 0xD8)
        #expect(bytes[bytes.count - 2] == 0xFF && bytes[bytes.count - 1] == 0xD9)
        #expect(max(frame.image.pixelWidth, frame.image.pixelHeight) <= 512)
    }

    @Test("png capture emits image/png smaller than raw RGBA")
    func pngCapture() async throws {
        let frame = try await WindowsScreenSource().capture(captureConfig(format: .png))
        #expect(frame.image.mimeType == "image/png")
        let bytes = [UInt8](frame.image.data)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        #expect(bytes.count >= signature.count)
        #expect(Array(bytes.prefix(signature.count)) == signature)
        #expect(frame.image.data.count < frame.image.pixelWidth * frame.image.pixelHeight * 4)
    }

    @Test func aLowerQualityIsASmallerPicture() {
        let pixels = (0..<256 * 256 * 4).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) }
        func size(_ quality: Float) -> Int {
            var bytes: UnsafeMutablePointer<UInt8>?, count = 0
            versailles_win_encode_image(pixels, 256, 256, 1, quality, &bytes, &count)
            versailles_win_free(bytes)
            return count
        }
        #expect(size(0.3) > 0 && size(0.3) < size(0.9))
    }

    // MARK: Small letters

    /// Their strokes are one point wide. One point of every so many was taken, and all of these lines were lost.
    @Test func everyPointOfTheScreenCountsInTheSmallerPicture() throws {
        let page = try pixels(0, 0, 100)
        for line in 0..<10 as Range<Int32> { PatBlt(page.dc, 10 * line + 3, 0, 1, 100, DWORD(BLACKNESS)) }
        GdiFlush()
        let small = try page.reduced(maxDimension: 40)
        try #require(small.width == 40 && small.height == 40)
        let row = (0..<40).map { small.buffer[(20 * 40 + $0) * 4] }
        #expect(row.indices.allSatisfy { (row[$0] < 230) == ($0 % 4 == 1) }, "\(row)")
        #expect(try page.reduced(maxDimension: 768) === page && page.reduced(maxDimension: 0) === page)
    }

    /// Painted before the picture is made smaller: at either size, the secret is still covered.
    @Test(arguments: [50, 25])
    func aPaintedSecretStaysCoveredWhenThePictureIsMadeSmaller(maxDimension: Int) throws {
        let page = try pixels(0, 0, 100)
        page.paint([Rect(x: 20, y: 20, width: 40, height: 40)])
        let small = try page.reduced(maxDimension: maxDimension)
        let x = 40 * Int(small.width) / 100, y = 40 * Int(small.height) / 100
        let first = (y * Int(small.width) + x) * 4
        #expect(Array(small.buffer[first..<first + 3]) == [0x1C, 0x18, 0x18], "\(maxDimension): \(Array(small.buffer[first..<first + 3]))")
    }

    /// Blue comes first on the screen, and red in the file.
    @Test func theColoursAreTheOnesOfTheScreen() throws {
        let page = try pixels(0, 0, 2)
        page.paint([Rect(x: 1, y: 0, width: 1, height: 2)])
        let white: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF], painted: [UInt8] = [0x18, 0x18, 0x1C, 0xFF]
        #expect(page.rgba == white + painted + white + painted)
    }

    // MARK: Whose windows are not seen

    /// The person goes on seeing it, and so does the picture where it is asked for.
    @Test(.enabled(if: hasScreen)) func aWindowOfVersaillesIsNotInThePictureAndStaysOnTheScreen() throws {
        let square = ColouredSquare(), source = WindowsScreenSource(outOfReach: { nil })
        defer { square.close() }
        let colour: [UInt8] = [0xFF, 0, 0xFF], painted: [UInt8] = [0x1C, 0x18, 0x18]
        func middle(excluded: Bool) throws -> [UInt8] {
            let pixels = try source.take(captureConfig(format: .png, excludeOwnWindows: excluded)).0
            let first = (12 * Int(pixels.width) + 12) * 4
            return Array(pixels.buffer[first..<first + 3])
        }
        var tries = 0
        while try middle(excluded: false) != colour, tries < 100 { tries += 1; DwmFlush() } // it was only just opened
        #expect(try middle(excluded: false) == colour)
        let behind = try middle(excluded: true)
        #expect(behind != colour && behind != painted, "what is behind it shows in its place: \(behind)")
        #expect(try middle(excluded: false) == colour)
        // In turn: the picture of another test leaves out every window of this process while it is taken.
        let affinity = OwnWindows.leftOut([]) { _ in
            var affinity: DWORD = 1
            return GetWindowDisplayAffinity(square.window, &affinity) ? affinity : nil
        }
        #expect(affinity == DWORD(WDA_NONE), "a call can still show it")
    }

    private func window(_ number: Int, _ name: String, _ frame: Rect = Rect(x: 0, y: 0, width: 100, height: 100), pid: Int32 = 1_000_000,
                        seeThrough: Bool = false) throws -> ShownWindow {
        ShownWindow(handle: try #require(HWND(bitPattern: number)), frame: frame,
                    app: AppRef(bundleID: "c:\\exemplo\\\(name.lowercased()).exe", name: name, pid: pid), kind: "Exemplo", isSeeThrough: seeThrough)
    }

    /// Windows leaves Settings out of the picture, and what is behind it shows there in its place.
    @Test func aPasswordManagerBehindSettingsIsPainted() throws {
        let settings = try window(1, "Versailles", pid: OwnWindows.process), vault = try window(2, "Bitwarden")
        #expect(hidden(among: [settings, vault], absent: [settings.handle], excludeOwnWindows: true).rects == [vault.frame])
        // Seen, it covers the other one.
        let seen = hidden(among: [settings, vault], excludeOwnWindows: false)
        #expect(seen.rects.isEmpty && seen.toAsk == [settings.handle])
    }

    /// A Windows that cannot leave a window out of a picture: it is painted over, and another Versailles that is open too.
    @Test func aWindowOfVersaillesThatStayedInThePictureIsPainted() throws {
        let settings = try window(1, "Versailles", pid: OwnWindows.process)
        var other = try window(2, "Versailles", Rect(x: 200, y: 0, width: 50, height: 50))
        other.app.bundleID = OwnWindows.program
        let page = try window(3, "Navegador", Rect(x: 0, y: 0, width: 300, height: 300))
        let hidden = hidden(among: [settings, other, page], excludeOwnWindows: true)
        #expect(hidden.rects == [settings.frame, other.frame] && hidden.toAsk == [page.handle])
    }

    // MARK: When there is no screen to picture

    @Test func whatIsOverTheScreen() {
        func reason(locked: Bool = false, _ desktop: String? = "Default", front: String? = "Exemplo") -> ScreenOutOfReach? {
            .reason(isLocked: locked, desktop: desktop, front: front)
        }
        #expect(reason() == nil && reason(front: nil) == nil && reason("") == nil)
        #expect(reason(nil) == .systemWindow && reason("Winlogon") == .systemWindow)
        #expect(reason(locked: true, nil) == .locked && reason("Screen-saver") == .locked)
        #expect(reason(front: "Credential Dialog Xaml Host") == .systemWindow)
    }

    @Test(arguments: ScreenOutOfReach.allCases)
    func aScreenNobodySeesGivesTheReasonAndNoPicture(_ reason: ScreenOutOfReach) async {
        let config = captureConfig(format: .png)
        let source: any ScreenSource = WindowsScreenSource(outOfReach: { reason })
        #expect(source.outOfReach == reason, "asked before each reading of the screen too")
        await #expect(throws: reason) { try await source.capture(config) }
        #expect(throws: reason) { try WindowsScreenSource(outOfReach: { reason }).captureWindow(pid: 1, maxDimension: 512) }
        // It came while the picture was taken.
        let asked = LockedCount()
        await #expect(throws: reason) { try await WindowsScreenSource(outOfReach: { asked.next() > 1 ? reason : nil }).capture(config) }
    }

    /// The model's picture of one window is never a window of Versailles.
    @Test func aWindowOfVersaillesIsRefusedAsAScopedPicture() {
        #expect(throws: VersaillesError.invalidInput("capture.window")) {
            try WindowsScreenSource(outOfReach: { nil }).captureWindow(pid: OwnWindows.process, maxDimension: 512)
        }
    }

    /// One window is refused by the same rule as a whole screen: password managers never go into a picture.
    @Test func aPasswordManagerIsRefusedAsAScopedPicture() {
        let manager = AppRef(bundleID: "c:\\exemplo\\bitwarden.exe", name: "Bitwarden", pid: 424242)
        let ordinary = AppRef(bundleID: "c:\\exemplo\\navegador.exe", name: "Navegador", pid: 424243)
        #expect(captureWindowRefused(app: manager))
        #expect(!captureWindowRefused(app: ordinary))
    }

    /// The fields alone when both lists agree, and the whole window when they do not: in the picture the field may have been
    /// anywhere between them.
    @Test func fieldsThatMovedBetweenTheListsCoverTheWholeWindow() throws {
        let window = try #require(HWND(bitPattern: 7))
        let here = Rect(x: 20, y: 30, width: 100, height: 20), there = Rect(x: 20, y: 90, width: 100, height: 20)
        let frame = Rect(x: 10, y: 20, width: 300, height: 200), moved = Rect(x: 400, y: 500, width: 300, height: 200)
        func painted(_ before: (Rect, [Rect])?, _ after: (Rect, [Rect])?) -> [Rect] {
            func list(_ one: (Rect, [Rect])?) -> [HWND: WindowSecrets] { one.map { [window: WindowSecrets(frame: $0.0, fields: $0.1)] } ?? [:] }
            return passwordPaint(before: list(before), after: list(after))
        }
        #expect(painted((frame, [here, there]), (frame, [there, here])) == [there, here])
        #expect(painted((frame, []), (moved, [])).isEmpty, "a window with no field may move at will")
        #expect(painted((frame, [here]), (frame, [there])).contains(frame))
        #expect(painted((frame, []), (frame, [there])).contains(frame) && painted((frame, [here]), (frame, [])).contains(frame))
        #expect(painted((frame, [here]), nil).contains(frame) && painted(nil, (frame, [there])).contains(frame))
        #expect(painted((frame, [here]), (moved, [there])).contains(Rect(x: 10, y: 20, width: 690, height: 680)), "and all the way between")
    }

    /// "Could not check" is not "no fields": the window is covered whole, and with no safe frame there is no cover.
    @Test func anUncheckedWindowIsCoveredWholeAndWithoutAFrameHasNoCover() {
        let frame = Rect(x: 10, y: 20, width: 300, height: 200)
        #expect(passwordCover(count: -1, numbers: [], whole: frame) == [frame])
        #expect(passwordCover(count: -1, numbers: [], whole: nil) == nil)
        #expect(passwordCover(count: 0, numbers: [], whole: frame) == [])
        let numbers = [Double](repeating: 1, count: 256)
        let full = passwordCover(count: 64, numbers: numbers, whole: frame)
        #expect(full?.count == 65 && full?.last == frame)
        let two = passwordCover(count: 2, numbers: numbers, whole: frame)
        #expect(two == [Rect(x: 1, y: 1, width: 1, height: 1), Rect(x: 1, y: 1, width: 1, height: 1)])
    }

    /// On a desktop the person can see, nothing is in the way.
    @Test(.enabled(if: hasScreen)) func aDesktopInReachHasNoReason() {
        #expect(ScreenOutOfReach.now() == nil)
        #expect(versailles_win_is_locked() == 0)
    }

    // MARK: What is painted over

    private func pixels(_ left: Int32, _ top: Int32, _ size: Int32 = 4) throws -> ScreenPixels {
        let pixels = try ScreenPixels(RECT(left: left, top: top, right: left + size, bottom: top + size))
        PatBlt(pixels.dc, 0, 0, size, size, DWORD(WHITENESS))
        GdiFlush()
        return pixels
    }

    private func isPainted(_ pixels: ScreenPixels, _ x: Int, _ y: Int) -> Bool {
        guard x >= 0, y >= 0, x < Int(pixels.width), y < Int(pixels.height) else { return false }
        let first = (y * Int(pixels.width) + x) * 4
        return Array(pixels.buffer[first..<first + 3]) == [0x1C, 0x18, 0x18]
    }

    /// The field is painted on the picture of the screen, and stays covered after it is made smaller.
    @Test(.enabled(if: hasScreen), arguments: [512, 256])
    func aPasswordFieldIsPaintedAtMoreThanOneScale(maxDimension: Int) throws {
        let box = PasswordFieldWindow(240, maxDimension == 512 ? 40 : 140), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        let taken = try pictureThatHadTheField(of: box, source), middle = box.middle
        #expect(isPainted(taken, middle))
        // A program behind it that did not answer yet is covered whole, and this window with it.
        var aroundIsSeen = !isPainted(taken, (middle.x, middle.y + 40))
        for _ in 0..<50 where !aroundIsSeen { aroundIsSeen = !isPainted(try pictureThatHadTheField(of: box, source), (middle.x, middle.y + 40)) }
        #expect(aroundIsSeen, "what is around a field that did not move is left alone")
        let small = try taken.reduced(maxDimension: maxDimension)
        let x = (middle.x - Int(taken.frame.left)) * Int(small.width) / Int(taken.width)
        let y = (middle.y - Int(taken.frame.top)) * Int(small.height) / Int(taken.height)
        let first = (y * Int(small.width) + x) * 4
        let colour = Array(small.buffer[first..<first + 3])
        #expect(colour[0] < 40 && colour[1] < 40 && colour[2] < 40, "\(maxDimension): \(colour)")
    }

    /// Takes pictures until one had the field in it before it was painted, because another window may be over it for a moment.
    /// None of them may show it.
    private func pictureThatHadTheField(
        of box: PasswordFieldWindow, _ source: WindowsScreenSource,
        first: () throws -> Void = {}, before: @escaping () -> Void = {}, after: @escaping () -> Void = {}
    ) throws -> ScreenPixels {
        var taken: ScreenPixels?
        for _ in 0..<50 where taken == nil {
            (source.beforeThePicture, source.afterThePicture) = (nil, nil)
            try first()
            var hadIt = false
            source.beforeThePicture = before
            source.afterThePicture = { hadIt = box.shows(in: $0); after() }
            let pixels = try source.take(captureConfig(format: .png)).0
            try #require(!box.shows(in: pixels), "the field is in the picture")
            if hadIt { taken = pixels } else { DwmFlush() }
        }
        return try #require(taken, "the field was never on the screen")
    }

    private func isPainted(_ pixels: ScreenPixels, _ point: (x: Int, y: Int)) -> Bool {
        isPainted(pixels, point.x - Int(pixels.frame.left), point.y - Int(pixels.frame.top))
    }

    /// The window moved after the picture: both places of the field stay covered.
    @Test(.enabled(if: hasScreen)) func aPasswordFieldThatMovedAfterThePictureIsStillPainted() throws {
        let box = PasswordFieldWindow(500, 40), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        let was = box.middle
        let pixels = try pictureThatHadTheField(of: box, source, first: { box.move(to: 500, 40) }, after: { box.move(to: 500, 140) })
        #expect(isPainted(pixels, was), "the place it had in the picture")
        #expect(isPainted(pixels, box.middle), "the place it has now")
    }

    /// The person drags the window: it is in one place in the first list, in another in the picture and in a third in the last list.
    @Test(.enabled(if: hasScreen), arguments: [false, true])
    func aPasswordFieldOfAWindowBeingMovedIsPaintedWhereThePictureHasIt(goesOnMoving: Bool) throws {
        let y: Int32 = goesOnMoving ? 440 : 240
        let box = PasswordFieldWindow(500, y), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        _ = try pictureThatHadTheField(of: box, source, first: { box.move(to: 500, y) }, before: { box.move(to: 620, y + 90) },
                                       after: { if goesOnMoving { box.move(to: 740, y + 180) } })
    }

    /// The field moved inside a window that did not, before the picture and again after it: a still frame says nothing about
    /// where the field is inside it.
    @Test(.enabled(if: hasScreen)) func aPasswordFieldThatMovesInsideAStillWindowIsPainted() throws {
        let box = PasswordFieldWindow(760, 40), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        _ = try pictureThatHadTheField(of: box, source)
        box.moveField(to: 44)
        let between = box.middle
        #expect(isPainted(try pictureThatHadTheField(of: box, source), between), "the place it moved to before this picture")
        let third = try pictureThatHadTheField(of: box, source, first: { box.moveField(to: 44) }, after: { box.moveField(to: 8) })
        #expect(isPainted(third, between), "the place it had when this picture was taken")
        #expect(isPainted(third, box.middle), "the place it moved to during this picture")
    }

    /// Between two pictures the field left and, right after the second, came back: what the first one found cannot stand for
    /// the list before the second, or both lists agree on a place the picture does not have it in.
    @Test(.enabled(if: hasScreen)) func aPasswordFieldThatWentAndCameBackIsPainted() throws {
        let box = PasswordFieldWindow(760, 140), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        _ = try pictureThatHadTheField(of: box, source, first: {
            box.moveField(to: 8)
            _ = try source.take(captureConfig(format: .png))
            box.moveField(to: 44)
        }, after: { box.moveField(to: 8) })
    }

    /// A window may have nothing of its own to show, and then what is behind it is in the picture.
    @Test(.enabled(if: hasScreen)) func aPasswordFieldBehindAClearWindowIsPainted() throws {
        let box = PasswordFieldWindow(240, 640), source = WindowsScreenSource(outOfReach: { nil })
        let clear = ColouredSquare(240, 640, 220, 80, style: WS_EX_NOREDIRECTIONBITMAP)
        defer { clear.close(); box.close() }
        _ = try pictureThatHadTheField(of: box, source)
    }

    @Test func whatMayShowWhatIsBehindIt() {
        let frame = LONG_PTR(WS_THICKFRAME), layered = LONG_PTR(WS_EX_LAYERED), direct = LONG_PTR(WS_EX_NOREDIRECTIONBITMAP)
        #expect(isSeeThrough(style: 0, extended: direct) && isSeeThrough(style: frame, extended: layered))
        #expect(!isSeeThrough(style: frame, extended: direct), "a browser")
        #expect(!isSeeThrough(style: 0, extended: 0))
    }

    /// The reader stops at 64 fields: the 65th would otherwise go to the model.
    @Test(.enabled(if: hasScreen)) func aWindowWithMorePasswordFieldsThanTheReaderKeepsIsPaintedWhole() throws {
        let box = ManyPasswordFields(), source = WindowsScreenSource(outOfReach: { nil })
        defer { box.close() }
        let last = try #require(box.fields.last)
        var frame = RECT()
        try #require(GetWindowRect(last, &frame))
        let middle = (x: Int(frame.left + frame.right) / 2, y: Int(frame.top + frame.bottom) / 2)
        var painted = false
        for _ in 0..<80 {
            let pixels = try source.take(captureConfig(format: .png, excludeOwnWindows: false)).0
            if isPainted(pixels, middle.x - Int(pixels.frame.left), middle.y - Int(pixels.frame.top)) { painted = true; break }
            DwmFlush()
        }
        #expect(painted)
    }

    /// The part is given on the screen, and the picture may be of another display.
    @Test(arguments: [0, -1280] as [Int32])
    func onlyThatPartIsPainted(corner: Int32) throws {
        let pixels = try pixels(corner, corner)
        let start = Double(corner)
        pixels.paint([Rect(x: start + 1.2, y: start + 1, width: 1.2, height: 2)])
        for y in 0..<4 { for x in 0..<4 { #expect(isPainted(pixels, x, y) == ((1...2).contains(x) && (1...2).contains(y)), "\(x) \(y)") } }
    }

    // MARK: The two ways of taking the picture

    /// BitBlt always works on this machine. Graphics Capture is tried, and the automatic choice falls back when it cannot.
    @Test(.enabled(if: hasScreen)) func bothWaysTakeAPictureAndSayWhichAndHowLong() async throws {
        let gdi = WindowsScreenSource(outOfReach: { nil })
        gdi.forcedWay = .gdi
        let gdiFrame = try await gdi.capture(captureConfig(format: .jpeg(quality: 0.55), maxDimension: 768))
        #expect(gdi.lastWay == .gdi)
        #expect(gdiFrame.image.pixelWidth > 0)
        print("FOTO gdi \(String(format: "%.0f", gdi.lastTiming.total)) ms janelas=\(String(format: "%.0f", gdi.lastTiming.windows)) captura=\(String(format: "%.0f", gdi.lastTiming.capture)) pintura=\(String(format: "%.0f", gdi.lastTiming.paint)) reducao=\(String(format: "%.0f", gdi.lastTiming.reduce)) jpeg=\(String(format: "%.0f", gdi.lastTiming.encode))")

        let graphics = WindowsScreenSource(outOfReach: { nil })
        graphics.forcedWay = .graphics
        var graphicsWorked = false
        do {
            let frame = try await graphics.capture(captureConfig(format: .jpeg(quality: 0.55), maxDimension: 768))
            graphicsWorked = true
            #expect(graphics.lastWay == .graphics)
            #expect(frame.image.pixelWidth > 0)
            print("FOTO graphics \(String(format: "%.0f", graphics.lastTiming.total)) ms")
        } catch {
            print("FOTO graphics falhou: \(error)")
        }

        let automatic = WindowsScreenSource(outOfReach: { nil })
        let started = ContinuousClock.now
        let frame = try await automatic.capture(captureConfig(format: .jpeg(quality: 0.55), maxDimension: 768))
        let ms = Double(started.duration(to: .now).components.seconds) * 1000
            + Double(started.duration(to: .now).components.attoseconds) / 1e15
        #expect(frame.image.pixelWidth > 0)
        #expect(automatic.lastWay == (graphicsWorked ? .graphics : .gdi))
        print("FOTO automatica \(automatic.lastWay.rawValue) \(String(format: "%.0f", ms)) ms")
    }

    /// Each connected display can be photographed. Two scales, when the machine has them.
    @Test(.enabled(if: hasScreen)) func eachDisplayIsPhotographed() async throws {
        let source = WindowsScreenSource(outOfReach: { nil })
        let displays = try await source.displays()
        #expect(!displays.isEmpty)
        for display in displays {
            var config = captureConfig(format: .png, maxDimension: 512)
            config = CaptureConfiguration(display: display.id, maxDimension: 512, format: .png, idleFPS: 1, activeFPS: 2,
                                          changeThreshold: 0, excludeOwnWindows: true, showsCursor: false)
            let frame = try await source.capture(config)
            #expect(frame.display == display.id)
            #expect(frame.image.pixelWidth > 0 && frame.image.pixelHeight > 0)
            print("FOTO tela #\(display.id.rawValue) \(Int(display.frame.size.width))x\(Int(display.frame.size.height)) scale=\(display.scale) \(source.lastWay.rawValue)")
        }
        if displays.count < 2 { print("FOTO uma tela so nesta maquina") }
    }

    @Test func whatIsOutsideThePictureIsNoTrouble() throws {
        let pixels = try pixels(10, 10)
        pixels.paint([
            Rect(x: 8, y: 8, width: 4, height: 4), Rect(x: 12, y: 12, width: 0, height: 0), Rect(x: -50, y: -50, width: 2, height: 2),
            Rect(x: 13, y: -.greatestFiniteMagnitude, width: 1, height: .greatestFiniteMagnitude),
        ])
        for y in 0..<4 { for x in 0..<4 { #expect(isPainted(pixels, x, y) == (x < 2 && y < 2), "\(x) \(y)") } }
    }
}
