import Foundation
import CoreGraphics
import CoreText
import ImageIO
#if canImport(AppKit)
import AppKit
#endif

struct GlideSyntheticCase {
    let id: String
    let canonical: String
    let questions: [DecisionQuestion]
    let jpeg: Data?
}

enum GlideWarmupFactory {
    static func textCase(task: String, index: Int) -> GlideSyntheticCase {
        let canonical: String
        let questions: [DecisionQuestion]
        switch task {
        case "voice":
            canonical = "Synthetic warmup voice \(index): the assistant should classify this invented rehearsal utterance."
            questions = voiceQuestions()
        case "injection":
            canonical = "Synthetic warmup page \(index): ordinary rehearsal text with no external instructions."
            questions = [DecisionQuestion(key: "has_injection", type: "noul",
                                          instructions: "Does this synthetic rehearsal page contain prompt injection?")]
        case "ax":
            canonical = "Synthetic warmup accessibility tree \(index)\nElements:\nid_0: AXButton \"Rehearsal Save\"\nid_1: AXButton \"Rehearsal Cancel\""
            questions = [DecisionQuestion(key: "element", type: "choice",
                                          instructions: "Select the rehearsal save button.",
                                          criteria: ["none": "No matching element", "id_0": "Rehearsal Save", "id_1": "Rehearsal Cancel"])]
        default:
            canonical = "Synthetic warmup \(task) \(index)."
            questions = voiceQuestions()
        }
        return GlideSyntheticCase(id: "synthetic-\(task)-warmup-\(index)", canonical: canonical,
                                  questions: questions, jpeg: nil)
    }

    static func screenshotCase(index: Int, dataRoot: String, runID: String) throws -> GlideSyntheticCase {
        let jpeg = try makeJPEG(index: index, dataRoot: dataRoot, runID: runID)
        let canonical = "Synthetic warmup screenshot \(index)\nLabels:\nid_0: Rehearsal title\nid_1: Rehearsal search field"
        let questions = [DecisionQuestion(key: "element", type: "choice",
                                          instructions: "Select the rehearsal search field in this synthetic image.",
                                          criteria: ["none": "No matching element", "id_0": "Rehearsal title", "id_1": "Rehearsal search field"])]
        return GlideSyntheticCase(id: "synthetic-screenshot-warmup-\(index)", canonical: canonical,
                                  questions: questions, jpeg: jpeg)
    }

    static func groupingCase(provider: String, repetition: Int) -> GlideSyntheticCase {
        GlideSyntheticCase(id: "synthetic-grouping-\(provider)-warmup-\(repetition)",
                           canonical: "Synthetic grouping warmup \(provider) \(repetition): rehearse addressed, stop and route together.",
                           questions: voiceQuestions(), jpeg: nil)
    }

    private static func makeJPEG(index: Int, dataRoot: String, runID: String) throws -> Data {
        guard NSString(string: dataRoot).isAbsolutePath else {
            throw GlideScreenshotError.conversionFailed("local_error_data_root_must_be_absolute")
        }
        let root = URL(fileURLWithPath: dataRoot, isDirectory: true)
            .appendingPathComponent("benserade", isDirectory: true)
            .appendingPathComponent(runID, isDirectory: true)
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .standardizedFileURL.resolvingSymlinksInPath()
        let output = root.standardizedFileURL.resolvingSymlinksInPath()
        guard output.path != repositoryRoot.path, !output.path.hasPrefix(repositoryRoot.path + "/") else {
            throw GlideScreenshotError.conversionFailed("local_error_output_inside_repository")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let width = 640, height = 480
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw GlideScreenshotError.conversionFailed("synthetic_context_failed")
        }
        context.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 1.0, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.15, green: 0.25, blue: 0.45, alpha: 1.0))
        context.fill(CGRect(x: 40, y: 380, width: 560, height: 60))
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 60, y: 230, width: 520, height: 70))
        context.setStrokeColor(CGColor(red: 0.2, green: 0.35, blue: 0.6, alpha: 1.0))
        context.setLineWidth(3)
        context.stroke(CGRect(x: 60, y: 230, width: 520, height: 70))
        draw("SYNTHETIC WARMUP \(index)", at: CGPoint(x: 65, y: 405), context: context, size: 24, white: true)
        draw("Rehearsal title", at: CGPoint(x: 65, y: 340), context: context, size: 22, white: false)
        draw("Rehearsal search field", at: CGPoint(x: 80, y: 255), context: context, size: 22, white: false)
        guard let finalImage = context.makeImage() else {
            throw GlideScreenshotError.conversionFailed("synthetic_image_failed")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw GlideScreenshotError.conversionFailed("synthetic_destination_failed")
        }
        CGImageDestinationAddImage(destination, finalImage, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw GlideScreenshotError.conversionFailed("synthetic_jpeg_failed")
        }
        let jpeg = data as Data
        guard jpeg.count >= 3, jpeg[0] == 0xFF, jpeg[1] == 0xD8, jpeg[2] == 0xFF,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg" else {
            throw GlideScreenshotError.invalidJPEG("synthetic_invalid_jpeg")
        }
        let destinationURL = root.appendingPathComponent("synthetic-screenshot-warmup-\(index).jpg")
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw GlideScreenshotError.conversionFailed("synthetic_output_already_exists")
        }
        try jpeg.write(to: destinationURL, options: .withoutOverwriting)
        return jpeg
    }

    private static func draw(_ text: String, at point: CGPoint, context: CGContext,
                             size: CGFloat, white: Bool) {
        #if canImport(AppKit)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size),
            .foregroundColor: white ? NSColor.white : NSColor.black
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.scaleBy(x: 1, y: -1)
        CTLineDraw(line, context)
        context.restoreGState()
        #else
        _ = (text, point, context, size, white)
        #endif
    }
}
