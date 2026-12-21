import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import VersaillesCore
import VersaillesPlatform

/// A small grayscale representation of a frame, used only for inexpensive change detection.
struct ReducedFrame: Hashable, Sendable {
    let width: Int
    let height: Int
    let samples: [UInt8]
}

/// Pure image-sizing, encoding and frame-diff helpers shared by one-shot and streaming capture.
enum ScreenImageProcessing {
    static let reducedDiffWidth = 96
    static let diffThresholdOutOf255 = 12

    /// Computes the output pixel size for a display capture.
    ///
    /// `maxDimension` is a pixel budget. The source size is estimated in physical pixels from
    /// points multiplied by the display scale, and the result never scales beyond that source.
    static func outputSize(
        pointWidth: Double,
        pointHeight: Double,
        nativeScale: Double,
        maxDimension: Int
    ) -> (width: Int, height: Int)? {
        guard pointWidth.isFinite,
              pointHeight.isFinite,
              pointWidth > 0,
              pointHeight > 0,
              nativeScale.isFinite,
              nativeScale > 0,
              maxDimension > 0 else {
            return nil
        }

        let sourceWidth = max(1.0, pointWidth * nativeScale)
        let sourceHeight = max(1.0, pointHeight * nativeScale)
        let scale = min(1.0, Double(maxDimension) / max(sourceWidth, sourceHeight))
        return (
            max(1, Int((sourceWidth * scale).rounded())),
            max(1, Int((sourceHeight * scale).rounded()))
        )
    }

    /// Returns the effective output scale in pixels per point for an encoded image.
    static func outputScale(imagePixelWidth: Int, framePointWidth: Double) -> Double {
        guard imagePixelWidth > 0, framePointWidth.isFinite, framePointWidth > 0 else { return 1 }
        return Double(imagePixelWidth) / framePointWidth
    }

    /// Resizes a CGImage preserving aspect ratio when it exceeds the pixel budget.
    static func resize(_ image: CGImage, maxDimension: Int) -> CGImage? {
        let inputWidth = image.width
        let inputHeight = image.height
        guard inputWidth > 0, inputHeight > 0, maxDimension > 0 else { return nil }
        let scale = min(1.0, Double(maxDimension) / Double(max(inputWidth, inputHeight)))
        let outputWidth = max(1, Int((Double(inputWidth) * scale).rounded()))
        let outputHeight = max(1, Int((Double(inputHeight) * scale).rounded()))
        guard outputWidth != inputWidth || outputHeight != inputHeight else { return image }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let context = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: outputWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        return context.makeImage()
    }

    /// Encodes a CGImage in the format requested by the capture contract.
    static func encode(_ image: CGImage, format: CaptureFormat) -> ImagePayload? {
        let output = NSMutableData()
        let typeIdentifier: CFString
        var properties: CFDictionary?
        var mimeType: String

        switch format {
        case .jpeg(let quality):
            typeIdentifier = "public.jpeg" as CFString
            mimeType = "image/jpeg"
            let clampedQuality = min(1.0, max(0.0, quality))
            properties = [kCGImageDestinationLossyCompressionQuality: clampedQuality] as CFDictionary
        case .png:
            typeIdentifier = "public.png" as CFString
            mimeType = "image/png"
            properties = nil
        }

        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            typeIdentifier,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return ImagePayload(
            data: output as Data,
            mimeType: mimeType,
            pixelWidth: image.width,
            pixelHeight: image.height
        )
    }

    /// MIME type produced by `encode(_:format:)` for `format`.
    static func mimeType(for format: CaptureFormat) -> String {
        switch format {
        case .jpeg: return "image/jpeg"
        case .png: return "image/png"
        }
    }

    /// Copies a packed (non-planar) pixel buffer into a buffer this code owns, so a deferred
    /// encode never holds a ScreenCaptureKit pool buffer (the stream has a queue depth of 4).
    static func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard !CVPixelBufferIsPlanar(source) else { return nil }
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            CVPixelBufferGetPixelFormatType(source), attributes, &created
        ) == kCVReturnSuccess, let destination = created else { return nil }

        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(destination, [])
        defer {
            CVPixelBufferUnlockBaseAddress(destination, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(source),
              let to = CVPixelBufferGetBaseAddress(destination) else { return nil }
        let fromStride = CVPixelBufferGetBytesPerRow(source)
        let toStride = CVPixelBufferGetBytesPerRow(destination)
        let rowBytes = min(fromStride, toStride)
        for row in 0..<height {
            memcpy(to + row * toStride, from + row * fromStride, rowBytes)
        }
        // Keep colour tagging so the deferred render matches an immediate one.
        CVBufferPropagateAttachments(source, destination)
        return destination
    }

    /// Creates a CGImage from a BGRA video pixel buffer using CoreImage.
    static func cgImage(from pixelBuffer: CVPixelBuffer, context: CIContext) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.origin.x.isFinite,
              extent.origin.y.isFinite,
              extent.width.isFinite,
              extent.height.isFinite,
              !extent.isEmpty else {
            return nil
        }
        return context.createCGImage(image, from: extent)
    }

    /// Reduces a CGImage to a small grayscale representation using CoreGraphics.
    static func reducedSamples(from image: CGImage, targetWidth: Int = reducedDiffWidth) -> ReducedFrame? {
        guard image.width > 0, image.height > 0, targetWidth > 0 else { return nil }
        let targetHeight = max(1, Int((Double(targetWidth) * Double(image.height) / Double(image.width)).rounded()))
        guard let graySpace = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray() as CGColorSpace?,
              let context = CGContext(
                  data: nil,
                  width: targetWidth,
                  height: targetHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: targetWidth,
                  space: graySpace,
                  bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        guard let data = context.data else { return nil }
        let pointer = data.assumingMemoryBound(to: UInt8.self)
        let samples = Array(UnsafeBufferPointer(start: pointer, count: targetWidth * targetHeight))
        return ReducedFrame(width: targetWidth, height: targetHeight, samples: samples)
    }

    /// Compares two reduced frames, returning the fraction of samples changed beyond the threshold.
    static func compare(
        _ current: ReducedFrame,
        _ previous: ReducedFrame,
        threshold: Int = diffThresholdOutOf255
    ) -> Double {
        guard current.width == previous.width,
              current.height == previous.height,
              current.samples.count == previous.samples.count,
              !current.samples.isEmpty else {
            return 1.0
        }
        var changed = 0
        for index in 0..<current.samples.count {
            let delta = abs(Int(current.samples[index]) - Int(previous.samples[index]))
            if delta >= threshold {
                changed += 1
            }
        }
        return Double(changed) / Double(current.samples.count)
    }

    /// Samples a BGRA pixel buffer directly at reduced-grid positions, avoiding a full-image copy.
    static func reducedSamples(fromBGRA pixelBuffer: CVPixelBuffer, targetWidth: Int = reducedDiffWidth) -> ReducedFrame? {
        guard !CVPixelBufferIsPlanar(pixelBuffer),
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0, targetWidth > 0 else { return nil }
        let targetHeight = max(1, Int((Double(targetWidth) * Double(height) / Double(width)).rounded()))

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard bytesPerRow >= width * 4 else { return nil }

        var samples = [UInt8]()
        samples.reserveCapacity(targetWidth * targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(height - 1, Int((Double(y) + 0.5) * Double(height) / Double(targetHeight)))
            let row = baseAddress.advanced(by: sourceY * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<targetWidth {
                let sourceX = min(width - 1, Int((Double(x) + 0.5) * Double(width) / Double(targetWidth)))
                let pixel = row.advanced(by: sourceX * 4)
                let blue = Int(pixel[0])
                let green = Int(pixel[1])
                let red = Int(pixel[2])
                samples.append(UInt8((77 * red + 150 * green + 29 * blue) >> 8))
            }
        }
        return ReducedFrame(width: targetWidth, height: targetHeight, samples: samples)
    }
}
