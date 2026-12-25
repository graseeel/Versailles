import CWinNative
import CWinUIA
import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

// MARK: What a picture must not show

/// A window the person sees, or part of it.
struct ShownWindow {
    var handle: HWND
    var frame: Rect
    var app: AppRef
    var kind: String
    /// Something behind it may show through.
    var isSeeThrough: Bool
}

/// From front to back.
func shownWindows() -> [ShownWindow] {
    collectWindows().compactMap { window in
        guard window.isVisible, window.frame.size.width > 0, window.frame.size.height > 0, !IsIconic(window.handle) else { return nil }
        // One of another desktop, or a Store app put to sleep, is as visible as the others.
        var cloaked: DWORD = 0
        _ = DwmGetWindowAttribute(window.handle, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        guard cloaked == 0 else { return nil }
        return ShownWindow(handle: window.handle, frame: window.frame, app: window.appRef, kind: windowClass(window.handle),
                           isSeeThrough: GetWindowLongPtrW(window.handle, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED) != 0)
    }
}

/// What is painted over because of whose window it is (`CaptureExclusion`), and the windows whose password fields are still to
/// be found. What another window covers is left alone, unless that window may be see-through, or is `absent` from the picture:
/// what is behind it shows there.
func hidden(among windows: [ShownWindow], absent: Set<HWND> = [], excludeOwnWindows: Bool) -> (rects: [Rect], toAsk: [HWND]) {
    var covers: [Rect] = [], rects: [Rect] = [], toAsk: [HWND] = []
    for window in windows where !absent.contains(window.handle) {
        let shown = covers.reduce([window.frame]) { left, cover in left.flatMap { uncovered($0, by: cover) } }
        if CaptureExclusion.leavesOut(
            processID: window.app.pid, bundleIdentifier: window.app.bundleID, name: window.app.name,
            ownProcessID: OwnWindows.process, ownBundleIdentifier: OwnWindows.program, excludeOwnWindows: excludeOwnWindows
        ) {
            rects += shown
            continue
        }
        // The desktop and its bar have nothing to type in.
        if !shown.isEmpty, !["Shell_TrayWnd", "Progman"].contains(window.kind) { toAsk.append(window.handle) }
        if !window.isSeeThrough { covers.append(window.frame) }
    }
    return (rects, toAsk)
}

/// What is painted over in every picture: the password fields of the windows that show, and the windows of password managers.
///
/// Asked for each picture, and not kept up to date meanwhile: that read the window in front once a second, a tenth of a
/// processor for as long as the app was open, and scrambled the rows that `WindowsAccessibilityReader` was reading.
func hiddenRects() -> [Rect] {
    let hidden = hidden(among: shownWindows(), excludeOwnWindows: false)
    return hidden.rects + passwordFields(in: hidden.toAsk)
}

/// The frame of a window as Windows gives it, when it has one with area.
func wholeWindowRect(_ window: HWND) -> Rect? {
    var frame = RECT()
    guard GetWindowRect(window, &frame) else { return nil }
    let rect = Rect(x: Double(frame.left), y: Double(frame.top), width: Double(frame.right - frame.left), height: Double(frame.bottom - frame.top))
    return rect.size.width > 0 && rect.size.height > 0 ? rect : nil
}

/// What one native answer means for covering. A negative count is "could not check": the whole window is covered
/// when its frame is known, and nil when there is no safe area to cover with. A complete read covers only the
/// fields found, except that a full list (64) covers the window too, because the rest would go unpainted.
func passwordCover(count: Int, numbers: [Double], whole: Rect?) -> [Rect]? {
    guard count >= 0 else { return whole.map { [$0] } }
    let written = min(count, numbers.count / 4)
    var rects = (0..<written).map { Rect(x: numbers[4 * $0], y: numbers[4 * $0 + 1], width: numbers[4 * $0 + 2], height: numbers[4 * $0 + 3]) }
    if count >= 64, let whole { rects.append(whole) }
    return rects
}

/// Where the password fields of one window are, asked of its program through UI Automation with the IsPassword
/// condition and the bounding rectangle cached by Windows; nil when they could not be checked and the window has
/// no safe frame, which the caller must treat as no picture at all.
func passwordRects(of window: HWND) -> [Rect]? {
    var numbers = [Double](repeating: 0, count: 4 * 64)
    let count = Int(versailles_uia_password_rects(UInt(bitPattern: window), &numbers, 64))
    return passwordCover(count: count, numbers: numbers, whole: wholeWindowRect(window))
}

/// The fields of one window, or an error when they could not be checked safely.
func passwordCover(of window: HWND) throws -> [Rect] {
    guard let rects = passwordRects(of: window) else {
        throw VersaillesError.system(operation: "capture.passwords", code: 0)
    }
    return rects
}

/// Whether a one-window picture of this app is refused outright: the same exclusion a whole screen applies,
/// Versailles' own windows and the password managers.
func captureWindowRefused(app: AppRef) -> Bool {
    CaptureExclusion.leavesOut(
        processID: app.pid, bundleIdentifier: app.bundleID, name: app.name,
        ownProcessID: OwnWindows.process, ownBundleIdentifier: OwnWindows.program, excludeOwnWindows: true
    )
}

/// Asked of all at the same time: each is another program, which takes from 1 to 250 ms.
func passwordFields(in windows: [HWND]) -> [Rect] {
    let asked = windows.map { UInt(bitPattern: $0) }, lock = NSLock()
    nonisolated(unsafe) var found: [Rect] = []
    DispatchQueue.concurrentPerform(iterations: asked.count) { index in
        guard let window = HWND(bitPattern: asked[index]) else { return }
        // Best effort for the warmup list: an unchecked window with no safe frame contributes nothing here; a
        // picture that must not show it is refused where it is taken.
        if let rects = passwordRects(of: window) { lock.withLock { found += rects } }
    }
    return found
}

/// The parts of `rect` outside `cover`.
func uncovered(_ rect: Rect, by cover: Rect) -> [Rect] {
    guard let common = rect.intersection(cover), common.size.width > 0, common.size.height > 0 else { return [rect] }
    return [
        Rect(x: rect.minX, y: rect.minY, width: rect.size.width, height: common.minY - rect.minY),
        Rect(x: rect.minX, y: common.maxY, width: rect.size.width, height: rect.maxY - common.maxY),
        Rect(x: rect.minX, y: common.minY, width: common.minX - rect.minX, height: common.size.height),
        Rect(x: common.maxX, y: common.minY, width: rect.maxX - common.maxX, height: common.size.height),
    ].filter { $0.size.width > 0 && $0.size.height > 0 }
}

/// The windows of Versailles: Settings and what it opens, besides the bar and the balloons.
enum OwnWindows {
    static let process = ProcessInfo.processInfo.processIdentifier
    static let program = processAppRef(pid: process).bundleID
    private static let turn = NSLock()

    /// Windows itself leaves them out of the picture `take` makes, with what is behind them in their place, and the person goes
    /// on seeing them. Only meanwhile: they can still be shown in a call, or photographed by the person. `take` gets the ones
    /// that are out; a Windows from before 2020 refuses, and those are painted over like the rest.
    static func leftOut<Picture>(_ windows: [HWND], _ take: (Set<HWND>) throws -> Picture) rethrows -> Picture {
        try turn.withLock {
            var out: Set<HWND> = [], changed: [(window: HWND, before: DWORD)] = []
            for window in windows {
                var before: DWORD = 0
                _ = GetWindowDisplayAffinity(window, &before)
                if before != DWORD(WDA_EXCLUDEFROMCAPTURE) {
                    guard SetWindowDisplayAffinity(window, DWORD(WDA_EXCLUDEFROMCAPTURE)) else { continue }
                    changed.append((window, before))
                }
                out.insert(window)
            }
            defer { for (window, before) in changed { _ = SetWindowDisplayAffinity(window, before) } }
            // It is so from the next time Windows draws the screen.
            if !changed.isEmpty { _ = DwmFlush() }
            return try take(out)
        }
    }
}

// MARK: When there is no screen to picture

extension ScreenOutOfReach {
    /// Asked of Windows, before every reading and picture.
    static func now() -> ScreenOutOfReach? {
        reason(isLocked: versailles_win_is_locked() != 0, desktop: inputDesktop(), front: GetForegroundWindow().map(windowClass))
    }

    /// `desktop`: the one that has the keyboard and shows, nil when no program may open it. `front`: the kind of the window in front.
    static func reason(isLocked: Bool, desktop: String?, front: String?) -> ScreenOutOfReach? {
        if isLocked || desktop == "Screen-saver" { return .locked }
        // The permission window dims the screen because it is alone in a desktop of its own, as Ctrl+Alt+Del is.
        guard let desktop, desktop != "Winlogon" else { return .systemWindow }
        // The ones that ask for a password, and that one too where Windows was told not to dim the screen for it.
        return front == "Credential Dialog Xaml Host" ? .systemWindow : nil
    }

    private static func inputDesktop() -> String? {
        guard let desktop = OpenInputDesktop(0, false, DWORD(DESKTOP_READOBJECTS)) else {
            // Any other refusal is of a process with no screen at all, a service.
            return GetLastError() == DWORD(ERROR_ACCESS_DENIED) ? nil : ""
        }
        defer { _ = CloseDesktop(desktop) }
        var name = [WCHAR](repeating: 0, count: 64), needed: DWORD = 0
        _ = GetUserObjectInformationW(desktop, UOI_NAME, &name, DWORD(name.count * MemoryLayout<WCHAR>.size), &needed)
        return String(decoding: name.prefix { $0 != 0 }, as: UTF16.self)
    }
}

// MARK: The picture

/// The pixels of a part of the screen, from the top: blue, green, red and a byte with nothing.
final class ScreenPixels {
    let frame: RECT
    let width: Int32, height: Int32
    let dc: HDC
    private let bitmap: HBITMAP
    private let bytes: UnsafeMutableRawPointer
    var takenWithGraphics = false
    var buffer: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: bytes, count: Int(width) * Int(height) * 4) }

    init(_ frame: RECT) throws {
        self.frame = frame
        (width, height) = (frame.right - frame.left, frame.bottom - frame.top)
        guard width > 0, height > 0 else { throw VersaillesError.system(operation: "capture.empty", code: 0) }
        guard let dc = CreateCompatibleDC(nil) else { throw VersaillesError.system(operation: "capture.createDC", code: lastWin32Error()) }
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = width
        info.bmiHeader.biHeight = -height // from the top
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        var bytes: UnsafeMutableRawPointer?
        guard let bitmap = CreateDIBSection(dc, &info, UINT(DIB_RGB_COLORS), &bytes, nil, 0), let bytes else {
            let code = lastWin32Error()
            _ = DeleteDC(dc)
            throw VersaillesError.system(operation: "capture.createBitmap", code: code)
        }
        (self.dc, self.bitmap, self.bytes) = (dc, bitmap, bytes)
        _ = SelectObject(dc, bitmap)
    }

    deinit {
        _ = DeleteDC(dc)
        _ = DeleteObject(bitmap)
    }

    func takeScreen() throws {
        takenWithGraphics = false
        guard let screen = GetDC(nil) else { throw VersaillesError.system(operation: "capture.getDC", code: lastWin32Error()) }
        defer { _ = ReleaseDC(nil, screen) }
        guard BitBlt(dc, 0, 0, width, height, screen, frame.left, frame.top, DWORD(SRCCOPY)) else {
            throw VersaillesError.system(operation: "capture.bitBlt", code: lastWin32Error())
        }
        _ = GdiFlush()
    }

    /// Windows.Graphics.Capture, when it answers in time. False: the caller uses BitBlt.
    func takeGraphics(timeoutMs: Int32 = 300) -> Bool {
        var captured: UnsafeMutablePointer<UInt8>?, capturedWidth: Int32 = 0, capturedHeight: Int32 = 0
        let status = versailles_win_capture_monitor(frame.left, frame.top, timeoutMs, &captured, &capturedWidth, &capturedHeight)
        defer { versailles_win_free(captured) }
        guard status == 0, let captured, capturedWidth == width, capturedHeight == height else { return false }
        bytes.copyMemory(from: captured, byteCount: Int(width) * Int(height) * 4)
        takenWithGraphics = true
        return true
    }

    func take(preferGraphics: Bool, graphicsOnly: Bool) throws {
        if preferGraphics, takeGraphics() { return }
        if graphicsOnly { throw VersaillesError.system(operation: "capture.graphics", code: 0) }
        try takeScreen()
    }

    /// Only the window's own content: what is over it on the screen is not in the picture. When Windows refuses there is no
    /// picture, instead of one of the screen.
    func take(_ window: HWND) throws {
        guard PrintWindow(window, dc, 0x2 /* PW_RENDERFULLCONTENT */) else {
            throw VersaillesError.system(operation: "capture.printWindow", code: lastWin32Error())
        }
        _ = GdiFlush()
    }

    /// Covers each part of the screen with one flat colour.
    func paint(_ rects: [Rect]) {
        guard let brush = CreateSolidBrush(0x001C_1818) else { return }
        defer { _ = DeleteObject(brush) }
        for rect in rects {
            var part = RECT(left: Self.whole(rect.minX.rounded(.down)) - frame.left, top: Self.whole(rect.minY.rounded(.down)) - frame.top,
                            right: Self.whole(rect.maxX.rounded(.up)) - frame.left, bottom: Self.whole(rect.maxY.rounded(.up)) - frame.top)
            _ = FillRect(dc, &part, brush)
        }
        _ = GdiFlush()
    }

    /// Far outside any screen, and still room to subtract from.
    private static func whole(_ value: Double) -> Int32 { Int32(min(max(value, -1_000_000_000), 1_000_000_000)) }

    /// The arrow, with its point where it is on the screen.
    func drawCursor() {
        var info = CURSORINFO(), icon = ICONINFO()
        info.cbSize = DWORD(MemoryLayout<CURSORINFO>.size)
        guard GetCursorInfo(&info), info.flags == DWORD(CURSOR_SHOWING), GetIconInfo(info.hCursor, &icon) else { return }
        defer { for part in [icon.hbmMask, icon.hbmColor] { if let part { _ = DeleteObject(part) } } }
        _ = DrawIconEx(dc, info.ptScreenPos.x - frame.left - Int32(icon.xHotspot), info.ptScreenPos.y - frame.top - Int32(icon.yHotspot),
                       info.hCursor, 0, 0, 0, nil, UINT(DI_NORMAL))
    }

    /// The same picture with `maxDimension` pixels at the most on its longest side. Every point of the screen counts in it: with
    /// one taken and the next ones skipped, the strokes of small letters are lost.
    func reduced(maxDimension: Int) throws -> ScreenPixels {
        let scale = Double(maxDimension) / Double(max(width, height))
        guard maxDimension > 0, scale < 1 else { return self }
        let small = try ScreenPixels(RECT(left: 0, top: 0, right: max(1, Int32((Double(width) * scale).rounded())),
                                          bottom: max(1, Int32((Double(height) * scale).rounded()))))
        _ = SetStretchBltMode(small.dc, HALFTONE)
        _ = SetBrushOrgEx(small.dc, 0, 0, nil) // what that mode asks for
        guard StretchBlt(small.dc, 0, 0, small.width, small.height, dc, 0, 0, width, height, DWORD(SRCCOPY)) else {
            throw VersaillesError.system(operation: "capture.reduce", code: lastWin32Error())
        }
        _ = GdiFlush()
        return small
    }

    /// As a file wants them: red comes first, and nothing is see-through.
    var rgba: [UInt8] {
        buffer.bindMemory(to: UInt32.self).map { ($0 & 0xFF) << 16 | $0 & 0xFF00 | $0 >> 16 & 0xFF | 0xFF00_0000 }.withUnsafeBytes(Array.init)
    }

    /// The file a model gets. Where Windows cannot make it, a PNG made here, larger, instead of none.
    func encoded(_ format: CaptureFormat) -> ImagePayload {
        let (kind, type, quality): (Int32, String, Float) = switch format {
        case .png: (0, "image/png", 0)
        case let .jpeg(quality): (1, "image/jpeg", Float(quality))
        }
        let rgba = rgba
        var file: UnsafeMutablePointer<UInt8>?, count = 0
        let status = versailles_win_encode_image(rgba, width, height, kind, quality, &file, &count)
        defer { versailles_win_free(file) }
        let made = status == 0 && count > 0 ? file.map { Data(bytes: $0, count: count) } : nil
        return ImagePayload(data: made ?? PNGEncoder.encodeRGBA(width: Int(width), height: Int(height), rgba: rgba),
                            mimeType: made == nil ? "image/png" : type, pixelWidth: Int(width), pixelHeight: Int(height))
    }
}

/// Which way the last picture was taken.
public enum CaptureWay: String, Sendable {
    case graphics
    case gdi
}

/// Where the time of the last picture went, in milliseconds.
public struct CaptureTiming: Sendable {
    public var way: CaptureWay
    public var windows: Double
    public var capture: Double
    public var paint: Double
    public var reduce: Double
    public var encode: Double
    public var total: Double { windows + capture + paint + reduce + encode }
}

/// Pictures of the screen. Points are pixels: the frame has the size of the display, and `scale` is how many of them each pixel
/// of the encoded image stands for. What must not be seen (`hidden`) is painted over before anything else is done with it.
public final class WindowsScreenSource: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var activity: CaptureActivity = .idle
    private var nextFrameID: UInt64 = 1

    /// Password rects asked of Windows a moment ago, per window. They serve only the list taken before a picture:
    /// a field can move inside a window whose frame does not (the person scrolls, opens a panel, changes tab), and
    /// the list taken after the picture therefore always asks again. The fresh answers renew what is kept here.
    /// Windows that left are forgotten, so a reused handle inherits nothing.
    private struct PasswordCacheEntry {
        var frame: Rect
        var rects: [Rect]
        var at: ContinuousClock.Instant
    }
    private static let passwordCacheTTL: Duration = .seconds(2)
    private let passwordCacheLock = NSLock()
    private var passwordCache: [HWND: PasswordCacheEntry] = [:]
    private let away: @Sendable () -> ScreenOutOfReach?
    /// Nil: Graphics Capture when it answers, otherwise BitBlt.
    public var forcedWay: CaptureWay?
    /// Called after the picture and before the second list of windows, so a test can move a password window.
    var afterThePicture: (() -> Void)?
    public private(set) var lastWay: CaptureWay = .gdi
    public private(set) var lastTiming = CaptureTiming(way: .gdi, windows: 0, capture: 0, paint: 0, reduce: 0, encode: 0)

    public convenience init() { self.init(outOfReach: ScreenOutOfReach.now) }
    init(outOfReach: @escaping @Sendable () -> ScreenOutOfReach?) { away = outOfReach }

    public var outOfReach: ScreenOutOfReach? { away() }

    public func displays() async throws -> [DisplayInfo] {
        let monitors = collectDisplays()
        return monitors.enumerated().map { index, monitor in
            DisplayInfo(
                id: DisplayID(rawValue: UInt32(index + 1)),
                frame: Rect(x: Double(monitor.left), y: Double(monitor.top), width: Double(monitor.width), height: Double(monitor.height)),
                scale: 1,
                isMain: monitor.isPrimary || (index == 0 && !monitors.contains(where: { $0.isPrimary }))
            )
        }
    }

    public func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        let (pixels, display) = try take(config)
        return try frame(of: pixels, display: display, maxDimension: config.maxDimension, format: config.format)
    }

    public func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var previous: [UInt8]?
                do {
                    while !Task.isCancelled {
                        let (pixels, display) = try take(config)
                        let sample = stride(from: 0, to: pixels.buffer.count, by: 251).map { pixels.buffer[$0] }
                        let ratio = previous.map { Self.changeRatio($0, sample) }
                        previous = sample
                        if ratio.map({ $0 >= config.changeThreshold }) ?? true {
                            continuation.yield(try frame(of: pixels, display: display, maxDimension: config.maxDimension,
                                                         format: config.format, changeRatio: ratio))
                        }
                        try await sleep(for: config)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func setActivity(_ level: CaptureActivity) async {
        lock.withLock { activity = level }
    }

    private func sleep(for config: CaptureConfiguration) async throws {
        let fps = lock.withLock { activity } == .active ? config.activeFPS : config.idleFPS
        let seconds = fps > 0 ? 1.0 / fps : 0.25
        try await Task.sleep(nanoseconds: UInt64(min(seconds, 5) * 1_000_000_000))
    }

    /// The password fields of these windows, per window, asked of their programs all at the same time. With the
    /// cache trusted (the list before a picture) a still window's fresh answer is reused; without it (the list
    /// after the picture) every window is asked again, because its fields may have moved inside it, and the
    /// answers renew the cache. A window that could not be checked is covered whole; when even its frame is not
    /// safe there is no picture.
    func passwordFieldsByWindow(of windows: [ShownWindow], trustCache: Bool = true) throws -> [HWND: [Rect]] {
        let now = ContinuousClock.now
        var byWindow: [HWND: [Rect]] = [:], missing: [ShownWindow] = []
        passwordCacheLock.withLock {
            for window in windows {
                if trustCache, let entry = passwordCache[window.handle], entry.frame == window.frame,
                   entry.at.duration(to: now) < Self.passwordCacheTTL {
                    byWindow[window.handle] = entry.rects
                } else {
                    missing.append(window)
                }
            }
        }
        guard !missing.isEmpty else { return byWindow }
        let asked = missing.map { UInt(bitPattern: $0.handle) }, frames = missing.map(\.frame), askedLock = NSLock()
        nonisolated(unsafe) var fresh: [(handle: HWND, frame: Rect, rects: [Rect])] = []
        nonisolated(unsafe) var unchecked = false
        DispatchQueue.concurrentPerform(iterations: asked.count) { index in
            guard let window = HWND(bitPattern: asked[index]) else { return }
            // The frame Windows gave for this listed window is the safe area when it cannot be checked; a window
            // whose own frame is not safe makes the picture impossible, and is refused below.
            let found = passwordRects(of: window) ?? (frames[index].size.width > 0 && frames[index].size.height > 0 ? [frames[index]] : nil)
            askedLock.withLock {
                if let found { fresh.append((window, frames[index], found)) } else { unchecked = true }
            }
        }
        let at = ContinuousClock.now
        passwordCacheLock.withLock {
            for entry in fresh {
                passwordCache[entry.handle] = PasswordCacheEntry(frame: entry.frame, rects: entry.rects, at: at)
                byWindow[entry.handle] = entry.rects
            }
        }
        if unchecked { throw VersaillesError.system(operation: "capture.passwords", code: 0) }
        return byWindow
    }

    /// Whether two lists of rects cover the same places, in any order.
    func samePlaces(_ first: [Rect], _ second: [Rect]) -> Bool {
        func key(_ rects: [Rect]) -> [(Double, Double, Double, Double)] {
            rects.map { ($0.minX, $0.minY, $0.size.width, $0.size.height) }.sorted { $0 < $1 }
        }
        return key(first).elementsEqual(key(second), by: ==)
    }

    /// What to paint for the password fields of one picture. A window whose before and after lists are not in the
    /// same places - it moved, its page scrolled, the before list came from the cache - is covered whole: painting
    /// only the places either list happened to name could leave a field that moved between them showing.
    func passwordPaint(before: [HWND: [Rect]], after: [HWND: [Rect]], frames: [HWND: Rect]) -> [Rect] {
        var rects: [Rect] = []
        for (handle, found) in before {
            if let fresh = after[handle] {
                rects += samePlaces(found, fresh) ? fresh : frames[handle].map { [$0] } ?? fresh
            } else {
                rects += found
            }
        }
        for (handle, found) in after where before[handle] == nil {
            rects += found
        }
        return rects
    }

    /// Windows that left are forgotten: a handle reused by a new window must not inherit its fields.
    func forgetPasswordFields(notIn handles: Set<HWND>) {
        passwordCacheLock.withLock { passwordCache = passwordCache.filter { handles.contains($0.key) } }
    }

    /// The whole of one display, without what must not be seen. The windows are listed before the picture and after it, as on the
    /// Mac: one that closed, or moved, right after it is still in it.
    func take(_ config: CaptureConfiguration) throws -> (ScreenPixels, DisplayID) {
        if let reason = outOfReach { throw reason }
        let displays = collectDisplays()
        guard !displays.isEmpty else { throw VersaillesError.system(operation: "capture.displays", code: lastWin32Error()) }
        let index = config.display.map { Int($0.rawValue) - 1 } ?? displays.firstIndex { $0.isPrimary } ?? 0
        guard displays.indices.contains(index) else {
            throw VersaillesError.invalidInput("No display matches DisplayID \(index + 1)")
        }
        let display = displays[index]
        let pixels = try ScreenPixels(RECT(left: display.left, top: display.top, right: display.left + display.width, bottom: display.top + display.height))
        var windowsMs = 0.0, captureMs = 0.0, paintMs = 0.0
        let listed = ContinuousClock.now
        let before = shownWindows()
        forgetPasswordFields(notIn: Set(before.map(\.handle)))
        let beforeHidden = hidden(among: before, excludeOwnWindows: config.excludeOwnWindows)
        // Only the windows that appear in this display can appear in its picture: asking the others buys nothing.
        let displayRect = Rect(x: Double(display.left), y: Double(display.top), width: Double(display.width), height: Double(display.height))
        let beforeWindows = before.filter { beforeHidden.toAsk.contains($0.handle) && $0.frame.intersection(displayRect) != nil }
        let beforeSecrets = try passwordFieldsByWindow(of: beforeWindows)
        windowsMs += Self.ms(listed)
        let own = config.excludeOwnWindows ? before.filter { $0.app.pid == OwnWindows.process }.map(\.handle) : []
        let captureStarted = ContinuousClock.now
        let absent = try OwnWindows.leftOut(own) { absent in
            try pixels.take(preferGraphics: forcedWay != .gdi, graphicsOnly: forcedWay == .graphics)
            lock.withLock { lastWay = pixels.takenWithGraphics ? .graphics : .gdi }
            return absent
        }
        captureMs = Self.ms(captureStarted)
        afterThePicture?()
        // A picture of the lock, or of nothing.
        if let reason = outOfReach { throw reason }
        let paintStarted = ContinuousClock.now
        let afterShown = shownWindows()
        let after = hidden(among: afterShown, absent: absent, excludeOwnWindows: config.excludeOwnWindows)
        // What Windows left out is already not in the picture: painting it over would cover what is behind it.
        // A window whose exclusion Windows refused is not absent, and is painted here as before.
        let beforePaint = hidden(among: before, absent: absent, excludeOwnWindows: config.excludeOwnWindows)
        let afterWindows = afterShown.filter { after.toAsk.contains($0.handle) && $0.frame.intersection(displayRect) != nil }
        let afterSecrets = try passwordFieldsByWindow(of: afterWindows, trustCache: false)
        let frames = Dictionary((beforeWindows + afterWindows).map { ($0.handle, $0.frame) }, uniquingKeysWith: { first, _ in first })
        pixels.paint(beforePaint.rects + after.rects + passwordPaint(before: beforeSecrets, after: afterSecrets, frames: frames))
        if config.showsCursor { pixels.drawCursor() }
        paintMs = Self.ms(paintStarted)
        lock.withLock {
            lastTiming = CaptureTiming(way: lastWay, windows: windowsMs, capture: captureMs, paint: paintMs, reduce: 0, encode: 0)
        }
        return (pixels, DisplayID(rawValue: UInt32(index + 1)))
    }

    private func frame(of pixels: ScreenPixels, display: DisplayID, maxDimension: Int, format: CaptureFormat, changeRatio: Double? = nil) throws -> ScreenFrame {
        let reduceStarted = ContinuousClock.now
        let small = try pixels.reduced(maxDimension: maxDimension)
        let reduceMs = Self.ms(reduceStarted)
        let encodeStarted = ContinuousClock.now
        let image = small.encoded(format)
        let encodeMs = Self.ms(encodeStarted)
        lock.withLock {
            lastTiming.reduce = reduceMs
            lastTiming.encode = encodeMs
        }
        let id = lock.withLock { () -> UInt64 in
            defer { nextFrameID += 1 }
            return nextFrameID
        }
        return ScreenFrame(
            id: id,
            display: display,
            capturedAt: Date(),
            frameInPoints: Rect(x: Double(pixels.frame.left), y: Double(pixels.frame.top), width: Double(pixels.width), height: Double(pixels.height)),
            scale: Double(pixels.width) / Double(image.pixelWidth),
            image: image,
            changeRatio: changeRatio
        )
    }

    /// Captures only one window's rectangle. Scoped (--app-pid) runs use
    /// this so a provider never receives the rest of the monitor.
    public func captureWindow(pid: Int32, maxDimension: Int, format: CaptureFormat = .png) throws -> ScreenFrame {
        if let reason = outOfReach { throw reason }
        guard pid != OwnWindows.process else { throw VersaillesError.invalidInput("capture.window") }
        guard let window = largestVisibleWindow(pid: pid) else { throw VersaillesError.system(operation: "capture.window", code: 0) }
        // The same rule as a whole screen: a window of Versailles, or of a password manager, never goes into a picture.
        guard !captureWindowRefused(app: window.appRef) else { throw VersaillesError.invalidInput("capture.window") }
        let displays = collectDisplays(), center = window.frame.center
        let index = displays.firstIndex { display in
            center.x >= Double(display.left) && center.x < Double(display.left + display.width)
                && center.y >= Double(display.top) && center.y < Double(display.top + display.height)
        } ?? 0
        let left = Int32(window.frame.minX.rounded()), top = Int32(window.frame.minY.rounded())
        let pixels = try ScreenPixels(RECT(left: left, top: top, right: left + Int32(window.frame.size.width.rounded()),
                                           bottom: top + Int32(window.frame.size.height.rounded())))
        // As on a whole screen: the fields are measured before the picture and after it, and both places are covered.
        let before = try passwordCover(of: window.handle)
        try pixels.take(window.handle)
        // Of the window itself: what covers it is not in the picture.
        pixels.paint(before + (try passwordCover(of: window.handle)))
        return try frame(of: pixels, display: DisplayID(rawValue: UInt32(index + 1)), maxDimension: maxDimension, format: format)
    }

    private static func changeRatio(_ previous: [UInt8], _ current: [UInt8]) -> Double {
        guard previous.count == current.count, !current.isEmpty else { return 1 }
        return Double(zip(previous, current).count { $0 != $1 }) / Double(current.count)
    }

    private static func ms(_ start: ContinuousClock.Instant) -> Double {
        let t = start.duration(to: .now)
        return Double(t.components.seconds) * 1000 + Double(t.components.attoseconds) / 1e15
    }
}
