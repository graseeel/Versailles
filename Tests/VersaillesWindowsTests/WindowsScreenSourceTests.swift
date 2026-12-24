import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

@Suite("WindowsScreenSource")
struct WindowsScreenSourceTests {
    private func captureConfig(format: CaptureFormat, maxDimension: Int = 512) -> CaptureConfiguration {
        CaptureConfiguration(
            display: nil,
            maxDimension: maxDimension,
            format: format,
            idleFPS: 1,
            activeFPS: 2,
            changeThreshold: 0,
            excludeOwnWindows: false,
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

    @Test("maskRects fills target pixels and leaves the rest untouched")
    func maskRectsFills() {
        // 4x4 RGBA buffer, all pixels start as opaque red.
        var rgba = [UInt8](repeating: 0, count: 4 * 4 * 4)
        for index in stride(from: 0, to: rgba.count, by: 4) {
            rgba[index] = 0xFF
            rgba[index + 3] = 0xFF
        }
        // Capture origin at (0,0): mask the 2x2 block at screen (1,1).
        WindowsScreenSource.maskRects(
            [Rect(x: 1, y: 1, width: 2, height: 2)],
            in: &rgba, width: 4, height: 4, originX: 0, originY: 0
        )
        func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8, UInt8) {
            let i = (y * 4 + x) * 4
            return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
        }
        #expect(pixel(1, 1) == (0x18, 0x18, 0x1C, 0xFF))
        #expect(pixel(2, 2) == (0x18, 0x18, 0x1C, 0xFF))
        #expect(pixel(0, 0) == (0xFF, 0x00, 0x00, 0xFF))
        #expect(pixel(3, 3) == (0xFF, 0x00, 0x00, 0xFF))
    }

    @Test("maskRects clips partial and negative-origin rects safely")
    func maskRectsClips() {
        var rgba = [UInt8](repeating: 0xAA, count: 4 * 4 * 4)
        // Rect straddling the top-left corner in screen space; capture
        // origin is (10, 10) so only the bottom-right quadrant lands inside.
        WindowsScreenSource.maskRects(
            [Rect(x: 8, y: 8, width: 4, height: 4)],
            in: &rgba, width: 4, height: 4, originX: 10, originY: 10
        )
        // Screen (10,10)-(11,11) -> buffer (0,0)-(1,1) masked; (8,8)-(9,9) clipped away.
        #expect(rgba[0] == 0x18 && rgba[3] == 0xFF)
        #expect(rgba[((1 * 4 + 1) * 4)] == 0x18)
        // Bottom-right pixel untouched.
        #expect(rgba[((3 * 4 + 3) * 4)] == 0xAA)
    }

    @Test("maskRects tolerates empty and zero-area rect lists")
    func maskRectsDegenerate() {
        var rgba = [UInt8](repeating: 0xAA, count: 4 * 4 * 4)
        WindowsScreenSource.maskRects([], in: &rgba, width: 4, height: 4, originX: 0, originY: 0)
        WindowsScreenSource.maskRects(
            [Rect(x: 1, y: 1, width: 0, height: 0), Rect(x: -50, y: -50, width: 2, height: 2)],
            in: &rgba, width: 4, height: 4, originX: 0, originY: 0
        )
        #expect(rgba.allSatisfy { $0 == 0xAA })
        // Malformed buffers must not crash either.
        WindowsScreenSource.maskRects([Rect(x: 0, y: 0, width: 4, height: 4)], in: &rgba, width: 0, height: 0, originX: 0, originY: 0)
    }
}
