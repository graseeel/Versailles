import CLinux
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Pictures of the screen, taken by the shell. Password fields and password managers are painted over before anything else
/// is done with them, so that they never reach a provider.
public final class LinuxScreenSource: ScreenSource, @unchecked Sendable {
    /// The pixels of a picture, four bytes each: red, green, blue and one that counts for nothing.
    struct Pixels: Equatable {
        var bytes: [UInt8]
        var width: Int
        var height: Int
    }

    private let shell = GnomeShell()
    private let reader: LinuxAccessibilityReader
    private let lock = NSLock()
    private var activity: CaptureActivity = .idle
    private var nextFrameID: UInt64 = 1

    public init(reader: LinuxAccessibilityReader) { self.reader = reader }
    public convenience init() { self.init(reader: LinuxAccessibilityReader(includeConsoleHostsAsOwn: false)) }

    public func displays() async throws -> [DisplayInfo] {
        try await shell.state().screens.enumerated().map { index, screen in
            DisplayInfo(id: DisplayID(rawValue: UInt32(index + 1)), frame: screen.rect, scale: screen.scale, isMain: screen.primary)
        }
    }

    public func setActivity(_ level: CaptureActivity) async { lock.withLock { activity = level } }

    public func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { try await take(config).frame }

    public func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var previous: Pixels?
                do {
                    while !Task.isCancelled {
                        var (frame, pixels) = try await take(config)
                        let ratio = previous.map { Self.changeRatio($0, pixels) }
                        previous = pixels
                        frame.changeRatio = ratio
                        if ratio.map({ $0 >= config.changeThreshold }) ?? true { continuation.yield(frame) }
                        let fps = lock.withLock { activity } == .active ? config.activeFPS : config.idleFPS
                        try await Task.sleep(for: .seconds(fps > 0 ? min(1 / fps, 5) : 0.25))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func take(_ config: CaptureConfiguration) async throws -> (frame: ScreenFrame, pixels: Pixels) {
        let state = try await shell.state()
        async let hidden = reader.hiddenRects(in: state)
        guard var whole = Self.decode(try await shell.picture(cursor: config.showsCursor)) else {
            throw VersaillesError.system(operation: "capture.decode", code: 0)
        }
        let asked = config.display.map { Int($0.rawValue) - 1 }
        guard let index = asked.flatMap({ state.screens.indices.contains($0) ? $0 : nil })
            ?? state.screens.firstIndex(where: \.primary) ?? state.screens.indices.first else {
            throw VersaillesError.system(operation: "capture.displays", code: 0)
        }
        // The picture is of all the screens together, in the pixels of the finest one.
        let screens = state.screens.map(\.rect)
        let origin = Point(x: screens.map(\.minX).min()!, y: screens.map(\.minY).min()!)
        let scale = Double(whole.width) / max(1, screens.map(\.maxX).max()! - origin.x)
        // What moved while the picture was taken is covered where it was and where it is.
        let after = try await shell.state()
        let secrets = await hidden + (after.windows == state.windows ? [] : reader.hiddenRects(in: after))
        func inPixels(_ rect: Rect) -> Rect {
            Rect(x: (rect.minX - origin.x) * scale, y: (rect.minY - origin.y) * scale, width: rect.size.width * scale, height: rect.size.height * scale)
        }
        Self.cover(secrets.map(inPixels), in: &whole)
        let area = screens[index]
        let pixels = Self.scaled(Self.cropped(whole, to: inPixels(area)), maxDimension: config.maxDimension)
        guard let (data, type) = Self.encode(pixels, config.format) else { throw VersaillesError.system(operation: "capture.encode", code: 0) }
        let id = lock.withLock { () -> UInt64 in defer { nextFrameID += 1 }; return nextFrameID }
        return (ScreenFrame(
            id: id, display: DisplayID(rawValue: UInt32(index + 1)), capturedAt: Date(), frameInPoints: area,
            scale: Double(pixels.width) / max(1, area.size.width),
            image: ImagePayload(data: data, mimeType: type, pixelWidth: pixels.width, pixelHeight: pixels.height), changeRatio: nil), pixels)
    }

    // MARK: Pictures

    static func decode(_ png: Data) -> Pixels? {
        var image = png_image()
        image.version = png_uint_32(PNG_IMAGE_VERSION)
        return png.withUnsafeBytes { file -> Pixels? in
            guard let base = file.baseAddress, png_image_begin_read_from_memory(&image, base, file.count) != 0 else { return nil }
            image.format = png_uint_32(PNG_FORMAT_FLAG_COLOR | PNG_FORMAT_FLAG_ALPHA)
            var pixels = Pixels(bytes: [UInt8](repeating: 0, count: Int(image.width) * Int(image.height) * 4), width: Int(image.width), height: Int(image.height))
            guard png_image_finish_read(&image, nil, &pixels.bytes, 0, nil) != 0 else { return nil }
            return pixels
        }
    }

    static func encode(_ pixels: Pixels, _ format: CaptureFormat) -> (Data, String)? {
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        switch format {
        case let .jpeg(quality):
            guard let encoder = tjInitCompress() else { return nil }
            defer { tjDestroy(encoder) }
            var file: UnsafeMutablePointer<UInt8>?, size: UInt = 0
            let percent = Int32(min(max(quality <= 1 ? quality * 100 : quality, 1), 100))
            guard tjCompress2(encoder, pixels.bytes, Int32(pixels.width), 0, Int32(pixels.height), Int32(TJPF_RGBX.rawValue), &file, &size,
                              Int32(TJSAMP_420.rawValue), percent, TJFLAG_FASTDCT) == 0, let file else { return nil }
            defer { tjFree(file) }
            return (Data(bytes: file, count: Int(size)), "image/jpeg")
        case .png:
            var image = png_image()
            image.version = png_uint_32(PNG_IMAGE_VERSION)
            (image.width, image.height) = (png_uint_32(pixels.width), png_uint_32(pixels.height))
            image.format = png_uint_32(PNG_FORMAT_FLAG_COLOR | PNG_FORMAT_FLAG_ALPHA)
            var size = png_alloc_size_t(0)
            guard png_image_write_to_memory(&image, nil, &size, 0, pixels.bytes, 0, nil) != 0 else { return nil }
            var data = Data(count: Int(size))
            let written = data.withUnsafeMutableBytes { png_image_write_to_memory(&image, $0.baseAddress, &size, 0, pixels.bytes, 0, nil) }
            return written != 0 ? (data.prefix(Int(size)), "image/png") : nil
        }
    }

    /// Paints over each place, whole pixels outwards.
    static func cover(_ rects: [Rect], in pixels: inout Pixels) {
        for rect in rects {
            let left = max(0, Int(rect.minX.rounded(.down))), right = min(pixels.width, Int(rect.maxX.rounded(.up)))
            let top = max(0, Int(rect.minY.rounded(.down))), bottom = min(pixels.height, Int(rect.maxY.rounded(.up)))
            guard left < right, top < bottom else { continue }
            for y in top..<bottom {
                for x in left..<right {
                    let at = (y * pixels.width + x) * 4
                    (pixels.bytes[at], pixels.bytes[at + 1], pixels.bytes[at + 2], pixels.bytes[at + 3]) = (0x18, 0x18, 0x1C, 0xFF)
                }
            }
        }
    }

    static func cropped(_ pixels: Pixels, to area: Rect) -> Pixels {
        let left = min(max(0, Int(area.minX.rounded())), pixels.width), top = min(max(0, Int(area.minY.rounded())), pixels.height)
        let width = min(Int(area.size.width.rounded()), pixels.width - left), height = min(Int(area.size.height.rounded()), pixels.height - top)
        guard width != pixels.width || height != pixels.height else { return pixels }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in top..<(top + height) { bytes += pixels.bytes[((y * pixels.width + left) * 4)..<((y * pixels.width + left + width) * 4)] }
        return Pixels(bytes: bytes, width: width, height: height)
    }

    /// Smaller by the average of what falls in each pixel: letters stay readable for the model.
    static func scaled(_ pixels: Pixels, maxDimension: Int) -> Pixels {
        guard maxDimension > 0, max(pixels.width, pixels.height) > maxDimension else { return pixels }
        let scale = Double(maxDimension) / Double(max(pixels.width, pixels.height))
        let width = max(1, Int(Double(pixels.width) * scale)), height = max(1, Int(Double(pixels.height) * scale))
        var output = Pixels(bytes: [UInt8](repeating: 0xFF, count: width * height * 4), width: width, height: height)
        let columns = (0...width).map { min(pixels.width, Int(Double($0) / scale)) }
        pixels.bytes.withUnsafeBufferPointer { source in
            output.bytes.withUnsafeMutableBufferPointer { target in
                for y in 0..<height {
                    let top = min(pixels.height - 1, Int(Double(y) / scale)), bottom = max(top + 1, min(pixels.height, Int(Double(y + 1) / scale)))
                    for x in 0..<width {
                        let left = min(pixels.width - 1, columns[x]), right = max(left + 1, columns[x + 1])
                        var (red, green, blue) = (0, 0, 0)
                        for row in top..<bottom {
                            for column in left..<right {
                                let at = (row * pixels.width + column) * 4
                                red += Int(source[at]); green += Int(source[at + 1]); blue += Int(source[at + 2])
                            }
                        }
                        let count = (bottom - top) * (right - left), at = (y * width + x) * 4
                        (target[at], target[at + 1], target[at + 2]) = (UInt8(red / count), UInt8(green / count), UInt8(blue / count))
                    }
                }
            }
        }
        return output
    }

    static func changeRatio(_ previous: Pixels, _ current: Pixels) -> Double {
        guard previous.bytes.count == current.bytes.count, !current.bytes.isEmpty else { return 1 }
        let sampled = stride(from: 0, to: current.bytes.count, by: 251)
        let changed = sampled.reduce(0) { $0 + (previous.bytes[$1] == current.bytes[$1] ? 0 : 1) }
        return Double(changed) / Double((current.bytes.count + 250) / 251)
    }
}
