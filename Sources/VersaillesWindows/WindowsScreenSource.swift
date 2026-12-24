import CWinUIA
import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// What is painted over in every picture: the password fields of the windows that show, and the windows of password managers.
/// What another window covers is left alone, unless that window may be see-through.
///
/// Asked for each picture, and not kept up to date meanwhile: that read the window in front once a second, a tenth of a
/// processor for as long as the app was open, and scrambled the rows that `WindowsAccessibilityReader` was reading.
func hiddenRects() -> [Rect] {
    // Front to back: `covers` is what is in front of the window being looked at.
    var covers: [Rect] = [], hidden: [Rect] = [], toAsk: [HWND] = []
    for window in collectWindows() where window.isVisible && window.frame.size.width > 0 && window.frame.size.height > 0 {
        // One of another desktop, or a Store app put to sleep, is as visible as the others.
        var cloaked: DWORD = 0
        _ = DwmGetWindowAttribute(window.handle, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
        guard cloaked == 0, !IsIconic(window.handle) else { continue }
        let shown = covers.reduce([window.frame]) { left, cover in left.flatMap { uncovered($0, by: cover) } }
        let app = window.appRef
        if KnownApplications.isPasswordManager(app.bundleID, name: app.name) {
            hidden += shown
            continue
        }
        // The desktop and its bar have nothing to type in.
        if !shown.isEmpty, !["Shell_TrayWnd", "Progman"].contains(windowClass(window.handle)) { toAsk.append(window.handle) }
        if GetWindowLongPtrW(window.handle, GWL_EXSTYLE) & LONG_PTR(WS_EX_LAYERED) == 0 { covers.append(window.frame) }
    }
    return hidden + passwordFields(in: toAsk)
}

/// Asked of all at the same time: each is another program, which takes from 1 to 250 ms.
func passwordFields(in windows: [HWND]) -> [Rect] {
    let asked = windows.map { UInt(bitPattern: $0) }, lock = NSLock()
    nonisolated(unsafe) var found: [Rect] = []
    DispatchQueue.concurrentPerform(iterations: asked.count) { index in
        var numbers = [Double](repeating: 0, count: 4 * 64)
        let count = Int(versailles_uia_password_rects(asked[index], &numbers, 64))
        lock.withLock {
            found += (0..<count).map { Rect(x: numbers[4 * $0], y: numbers[4 * $0 + 1], width: numbers[4 * $0 + 2], height: numbers[4 * $0 + 3]) }
        }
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
import CWinNative

/// Screen capture on Windows via GDI `BitBlt` + `GetDIBits`, encoded with
/// WIC (PNG/JPEG). Points are pixels: the frame size is the encoded image
/// size before any `maxDimension` downscale, and `scale` is the ratio
/// between the two. Password fields and password managers (`hiddenRects`)
/// are painted opaque before encoding so credentials never reach a provider.
public final class WindowsScreenSource: ScreenSource, @unchecked Sendable {
    private struct RawCapture {
        var rgba: [UInt8]
        var width: Int
        var height: Int
        var displayIndex: Int
        var originX: Int32
        var originY: Int32
        var fullWidth: Int32
        var fullHeight: Int32
    }

    private let lock = NSLock()
    private var activity: CaptureActivity = .idle
    private var nextFrameID: UInt64 = 1

    public init() {}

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
        let raw = try captureRaw(config)
        return makeFrame(raw, config: config, changeRatio: nil)
    }

    public func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var previous: [UInt8]?
                do {
                    while !Task.isCancelled {
                        let raw = try captureRaw(config)
                        var ratio: Double?
                        if let prior = previous {
                            ratio = Self.sampledChangeRatio(prior, raw.rgba)
                            if let ratio, ratio < config.changeThreshold {
                                previous = raw.rgba
                                try await sleep(for: config)
                                continue
                            }
                        }
                        previous = raw.rgba
                        continuation.yield(makeFrame(raw, config: config, changeRatio: ratio))
                        try await sleep(for: config)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func setActivity(_ level: CaptureActivity) async {
        lock.withLock { activity = level }
    }

    private func currentActivity() -> CaptureActivity {
        lock.withLock { activity }
    }

    private func sleep(for config: CaptureConfiguration) async throws {
        let fps = currentActivity() == .active ? config.activeFPS : config.idleFPS
        let seconds = fps > 0 ? 1.0 / fps : 0.25
        try await Task.sleep(nanoseconds: UInt64(min(seconds, 5) * 1_000_000_000))
    }

    private func makeFrame(_ raw: RawCapture, config: CaptureConfiguration, changeRatio: Double?) -> ScreenFrame {
        let (rgba, width, height) = Self.downscaled(raw, maxDimension: config.maxDimension)
        let (payload, mimeType) = Self.encode(rgba: rgba, width: width, height: height, format: config.format)
        let id = lock.withLock { () -> UInt64 in
            let current = nextFrameID
            nextFrameID += 1
            return current
        }
        return ScreenFrame(
            id: id,
            display: DisplayID(rawValue: UInt32(raw.displayIndex + 1)),
            capturedAt: Date(),
            frameInPoints: Rect(x: Double(raw.originX), y: Double(raw.originY), width: Double(raw.fullWidth), height: Double(raw.fullHeight)),
            scale: width > 0 ? Double(raw.width) / Double(width) : 1,
            image: ImagePayload(data: payload, mimeType: mimeType, pixelWidth: width, pixelHeight: height),
            changeRatio: changeRatio
        )
    }

    /// Encodes RGBA8 pixels through WIC; PNG falls back to the in-tree
    /// encoder when WIC fails, and a failed JPEG degrades to PNG rather
    /// than emitting an empty payload.
    private static func encode(rgba: [UInt8], width: Int, height: Int, format: CaptureFormat) -> (Data, String) {
        let (wicFormat, mimeType, quality): (Int32, String, Float) = switch format {
        case .jpeg(let requested): (1, "image/jpeg", Float(requested))
        case .png: (0, "image/png", 0)
        }
        var outData: UnsafeMutablePointer<UInt8>?
        var outSize = 0
        let status = rgba.withUnsafeBufferPointer { buffer in
            versailles_win_encode_image(
                buffer.baseAddress, Int32(width), Int32(height), wicFormat, quality, &outData, &outSize
            )
        }
        if status == 0, let outData, outSize > 0 {
            let data = Data(bytes: outData, count: outSize)
            versailles_win_free(outData)
            return (data, mimeType)
        }
        if let outData { versailles_win_free(outData) }
        return (PNGEncoder.encodeRGBA(width: width, height: height, rgba: rgba), "image/png")
    }

    /// Paints each screen-space rect opaque `(0x18, 0x18, 0x1C, 0xFF)` into
    /// the capture, clipped to `[originX, originY) + (width, height)`.
    public static func maskRects(_ rects: [Rect], in rgba: inout [UInt8], width: Int, height: Int, originX: Int32, originY: Int32) {
        guard !rects.isEmpty, width > 0, height > 0, rgba.count >= width * height * 4 else { return }
        for rect in rects {
            let x0 = max(0, Int(rect.minX.rounded(.down)) - Int(originX))
            let y0 = max(0, Int(rect.minY.rounded(.down)) - Int(originY))
            let x1 = min(width, Int(rect.maxX.rounded(.up)) - Int(originX))
            let y1 = min(height, Int(rect.maxY.rounded(.up)) - Int(originY))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 {
                var index = (y * width + x0) * 4
                for _ in x0..<x1 {
                    rgba[index] = 0x18
                    rgba[index + 1] = 0x18
                    rgba[index + 2] = 0x1C
                    rgba[index + 3] = 0xFF
                    index += 4
                }
            }
        }
    }

    private func captureRaw(_ config: CaptureConfiguration) throws -> RawCapture {
        let monitors = collectDisplays()
        guard !monitors.isEmpty else {
            throw VersaillesError.system(operation: "capture.displays", code: lastWin32Error())
        }
        var index = monitors.firstIndex(where: { $0.isPrimary }) ?? 0
        if let display = config.display, display.rawValue >= 1, Int(display.rawValue - 1) < monitors.count {
            index = Int(display.rawValue - 1)
        }
        let monitor = monitors[index]
        let width = Int(monitor.width)
        let height = Int(monitor.height)
        guard width > 0, height > 0 else {
            throw VersaillesError.system(operation: "capture.emptyDisplay", code: 0)
        }
        var raw = try captureRawRect(
            originX: monitor.left, originY: monitor.top,
            width32: monitor.width, height32: monitor.height,
            displayIndex: index, showsCursor: config.showsCursor
        )
        Self.maskRects(hiddenRects(), in: &raw.rgba, width: raw.width, height: raw.height, originX: raw.originX, originY: raw.originY)
        return raw
    }

    /// Captures only one window's rectangle. Scoped (--app-pid) runs use
    /// this so a provider never receives the rest of the monitor.
    public func captureWindow(pid: Int32, maxDimension: Int, format: CaptureFormat = .png) throws -> ScreenFrame {
        guard let window = largestVisibleWindow(pid: pid), window.frame.size.width > 0, window.frame.size.height > 0 else {
            throw VersaillesError.system(operation: "capture.window", code: 0)
        }
        let monitors = collectDisplays()
        let center = window.frame.center
        let displayIndex = monitors.firstIndex(where: { monitor in
            center.x >= Double(monitor.left) && center.x < Double(monitor.left + monitor.width)
                && center.y >= Double(monitor.top) && center.y < Double(monitor.top + monitor.height)
        }) ?? 0
        var raw = try captureRawRect(
            originX: Int32(window.frame.origin.x.rounded()),
            originY: Int32(window.frame.origin.y.rounded()),
            width32: Int32(window.frame.size.width.rounded()),
            height32: Int32(window.frame.size.height.rounded()),
            displayIndex: displayIndex,
            window: window.handle
        )
        // Of the window itself: what covers it is not in the picture.
        Self.maskRects(passwordFields(in: [window.handle]), in: &raw.rgba, width: raw.width, height: raw.height, originX: raw.originX, originY: raw.originY)
        let config = CaptureConfiguration(display: nil, maxDimension: maxDimension, format: format, idleFPS: 1, activeFPS: 2, changeThreshold: 0, excludeOwnWindows: false, showsCursor: false)
        return makeFrame(raw, config: config, changeRatio: nil)
    }

    private func captureRawRect(originX: Int32, originY: Int32, width32: Int32, height32: Int32, displayIndex: Int, window: HWND? = nil, showsCursor: Bool = false) throws -> RawCapture {
        let width = Int(width32)
        let height = Int(height32)
        guard let screenDC = GetDC(nil) else {
            throw VersaillesError.system(operation: "capture.getDC", code: lastWin32Error())
        }
        defer { _ = ReleaseDC(nil, screenDC) }
        guard let memoryDC = CreateCompatibleDC(screenDC) else {
            throw VersaillesError.system(operation: "capture.createDC", code: lastWin32Error())
        }
        defer { _ = DeleteDC(memoryDC) }
        guard let bitmap = CreateCompatibleBitmap(screenDC, Int32(width), Int32(height)) else {
            throw VersaillesError.system(operation: "capture.createBitmap", code: lastWin32Error())
        }
        defer { _ = DeleteObject(bitmap) }
        _ = SelectObject(memoryDC, bitmap)
        if let window {
            // Render only this window's own content (PW_RENDERFULLCONTENT):
            // windows overlapping it on screen must never reach the
            // provider. Refuse on failure instead of falling back to
            // visible-screen pixels.
            guard PrintWindow(window, memoryDC, 0x2) else {
                throw VersaillesError.system(operation: "capture.printWindow", code: lastWin32Error())
            }
        } else {
            guard BitBlt(memoryDC, 0, 0, Int32(width), Int32(height), screenDC, originX, originY, DWORD(SRCCOPY)) else {
                throw VersaillesError.system(operation: "capture.bitBlt", code: lastWin32Error())
            }
        }
        if showsCursor {
            Self.drawCursor(into: memoryDC, originX: originX, originY: originY)
        }

        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = Int32(width)
        info.bmiHeader.biHeight = Int32(height) // positive: bottom-up rows
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        let lines = bgra.withUnsafeMutableBufferPointer { buffer in
            GetDIBits(memoryDC, bitmap, 0, DWORD(height), buffer.baseAddress, &info, DWORD(DIB_RGB_COLORS))
        }
        guard lines == UINT(height) else {
            throw VersaillesError.system(operation: "capture.getDIBits", code: lastWin32Error())
        }

        // GetDIBits returns BGRA rows bottom-up; flip to top-down RGBA.
        var rgba = [UInt8](repeating: 0, count: bgra.count)
        let rowBytes = width * 4
        for row in 0..<height {
            let sourceRow = height - 1 - row
            for column in 0..<width {
                let source = sourceRow * rowBytes + column * 4
                let target = row * rowBytes + column * 4
                rgba[target] = bgra[source + 2]
                rgba[target + 1] = bgra[source + 1]
                rgba[target + 2] = bgra[source]
                rgba[target + 3] = 0xFF // GDI leaves the alpha byte undefined
            }
        }
        return RawCapture(
            rgba: rgba, width: width, height: height, displayIndex: displayIndex,
            originX: originX, originY: originY, fullWidth: width32, fullHeight: height32
        )
    }

    /// Draws the system cursor onto the capture DC, offset so its hotspot
    /// lands on the cursor's screen position relative to the capture origin.
    private static func drawCursor(into dc: HDC, originX: Int32, originY: Int32) {
        var info = CURSORINFO()
        info.cbSize = DWORD(MemoryLayout<CURSORINFO>.size)
        guard GetCursorInfo(&info), info.flags == DWORD(CURSOR_SHOWING) else { return }
        var icon = ICONINFO()
        guard GetIconInfo(info.hCursor, &icon) else { return }
        defer {
            if let mask = icon.hbmMask { _ = DeleteObject(mask) }
            if let color = icon.hbmColor { _ = DeleteObject(color) }
        }
        let x = Int(info.ptScreenPos.x) - Int(originX) - Int(icon.xHotspot)
        let y = Int(info.ptScreenPos.y) - Int(originY) - Int(icon.yHotspot)
        _ = DrawIconEx(dc, Int32(x), Int32(y), info.hCursor, 0, 0, 0, nil, DWORD(DI_NORMAL))
    }

    private static func downscaled(_ raw: RawCapture, maxDimension: Int) -> ([UInt8], Int, Int) {
        guard maxDimension > 0, max(raw.width, raw.height) > maxDimension else {
            return (raw.rgba, raw.width, raw.height)
        }
        let scale = Double(maxDimension) / Double(max(raw.width, raw.height))
        let width = max(1, Int(Double(raw.width) * scale))
        let height = max(1, Int(Double(raw.height) * scale))
        var output = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let sourceY = min(raw.height - 1, Int(Double(y) / scale))
            for x in 0..<width {
                let sourceX = min(raw.width - 1, Int(Double(x) / scale))
                let source = (sourceY * raw.width + sourceX) * 4
                let target = (y * width + x) * 4
                output[target] = raw.rgba[source]
                output[target + 1] = raw.rgba[source + 1]
                output[target + 2] = raw.rgba[source + 2]
                output[target + 3] = raw.rgba[source + 3]
            }
        }
        return (output, width, height)
    }

    private static func sampledChangeRatio(_ previous: [UInt8], _ current: [UInt8]) -> Double {
        guard previous.count == current.count, !current.isEmpty else { return 1 }
        var sampled = 0
        var changed = 0
        var index = 0
        while index < current.count {
            sampled += 1
            if previous[index] != current[index] { changed += 1 }
            index += 251
        }
        return sampled > 0 ? Double(changed) / Double(sampled) : 0
    }
}
