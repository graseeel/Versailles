import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import VersaillesCore
import VersaillesPlatform

/// Allocates monotonically increasing frame identifiers for every frame produced by one source.
final class ScreenFrameIDAllocator: @unchecked Sendable {
    private let state = MacLockedState(UInt64(0))

    func next() -> UInt64 {
        state.withValue { value in
            value += 1
            return value
        }
    }
}

/// The privately owned pixels of one streamed frame, waiting to be turned into image bytes.
/// The pixel buffer is a copy that nothing mutates, and `CIContext` is documented as thread safe,
/// so crossing threads is sound.
private struct DeferredFrameEncoding: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let context: CIContext
    let format: CaptureFormat

    func encode() -> Data {
        guard let image = ScreenImageProcessing.cgImage(from: pixels, context: context),
              let payload = ScreenImageProcessing.encode(image, format: format) else {
            return Data()
        }
        return payload.data
    }
}

/// Converts captured images and video frames into portable `ScreenFrame` values.
///
/// One processor owns one frame-to-frame diff history. Streaming sessions therefore get their own
/// processor, while one-shot captures share the processor owned by `ScreenCaptureKitSource`.
final class ScreenFrameProcessor: @unchecked Sendable {
    private struct State {
        var previousReduced: [DisplayID: ReducedFrame] = [:]
    }

    private let state = MacLockedState(State())
    private let ids: ScreenFrameIDAllocator
    private let ciContext = CIContext(options: nil)

    init(ids: ScreenFrameIDAllocator) {
        self.ids = ids
    }

    /// Builds a one-shot frame. Change gating does not apply to explicit captures, but the
    /// frame-to-frame ratio is still reported when a previous reduced frame exists.
    func makeOneShotFrame(
        image: CGImage,
        display: DisplayID,
        frameInPoints: Rect,
        format: CaptureFormat,
        maxDimension: Int,
        capturedAt: Date = Date()
    ) throws -> ScreenFrame {
        guard let outputImage = ScreenImageProcessing.resize(image, maxDimension: maxDimension) else {
            throw VersaillesError.unsupported("Unable to resize the captured screen image")
        }
        let reduced = ScreenImageProcessing.reducedSamples(from: outputImage)
        guard let payload = ScreenImageProcessing.encode(outputImage, format: format) else {
            throw VersaillesError.unsupported("Unable to encode the captured screen image")
        }
        let ratio = updateChangeHistory(display: display, reduced: reduced)
        return makeFrame(
            payload: payload,
            display: display,
            frameInPoints: frameInPoints,
            capturedAt: capturedAt,
            changeRatio: ratio
        )
    }

    /// Builds a streamed frame when the sample contains new content and passes the change gate.
    func makeStreamFrame(
        sampleBuffer: CMSampleBuffer,
        display: DisplayID,
        frameInPoints: Rect,
        format: CaptureFormat,
        changeThreshold: Double
    ) throws -> ScreenFrame? {
        guard isContentSample(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }

        let reduced = ScreenImageProcessing.reducedSamples(fromBGRA: pixelBuffer)
        let evaluation = evaluateStreamChange(
            display: display,
            reduced: reduced,
            threshold: changeThreshold
        )
        guard evaluation.shouldEmit else { return nil }

        // Only the cheap 96 px diff above runs for every frame. The CGImage conversion and the
        // JPEG encode are deferred until someone reads the payload (the planner, a report).
        guard let snapshot = ScreenImageProcessing.copyPixelBuffer(pixelBuffer) else {
            throw VersaillesError.unsupported("Unable to copy a streamed screen frame")
        }
        let width = CVPixelBufferGetWidth(snapshot)
        let height = CVPixelBufferGetHeight(snapshot)
        let job = DeferredFrameEncoding(pixels: snapshot, context: ciContext, format: format)
        let mimeType = ScreenImageProcessing.mimeType(for: format)
        let payload = ImagePayload(mimeType: mimeType, pixelWidth: width, pixelHeight: height) {
            job.encode()
        }

        return makeFrame(
            payload: payload,
            display: display,
            frameInPoints: frameInPoints,
            capturedAt: Date(),
            changeRatio: evaluation.ratio
        )
    }

    private func makeFrame(
        payload: ImagePayload,
        display: DisplayID,
        frameInPoints: Rect,
        capturedAt: Date,
        changeRatio: Double?
    ) -> ScreenFrame {
        ScreenFrame(
            id: ids.next(),
            display: display,
            capturedAt: capturedAt,
            frameInPoints: frameInPoints,
            scale: ScreenImageProcessing.outputScale(
                imagePixelWidth: payload.pixelWidth,
                framePointWidth: frameInPoints.size.width
            ),
            image: payload,
            changeRatio: changeRatio
        )
    }

    private func updateChangeHistory(display: DisplayID, reduced: ReducedFrame?) -> Double? {
        guard let reduced else { return nil }
        return state.withValue { value in
            let previous = value.previousReduced[display]
            value.previousReduced[display] = reduced
            guard let previous else { return nil }
            return ScreenImageProcessing.compare(reduced, previous)
        }
    }

    private func evaluateStreamChange(
        display: DisplayID,
        reduced: ReducedFrame?,
        threshold: Double
    ) -> (ratio: Double?, shouldEmit: Bool) {
        guard let reduced else { return (nil, true) }
        return state.withValue { value in
            let previous = value.previousReduced[display]
            value.previousReduced[display] = reduced
            let ratio = previous.map { ScreenImageProcessing.compare(reduced, $0) }
            guard let ratio else { return (nil, true) }
            return (ratio, ratio >= threshold)
        }
    }

    private func isContentSample(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let status = Self.frameStatus(of: sampleBuffer) else { return true }
        return status == .complete || status == .started
    }

    /// Reads the ScreenCaptureKit frame status attachment without retaining image contents.
    static func frameStatus(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let raw = first[.status] as? Int else {
            return nil
        }
        return SCFrameStatus(rawValue: raw)
    }
}
