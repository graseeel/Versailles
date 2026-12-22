import CoreGraphics
import CoreText
import Foundation
import ImageIO
import VersaillesCore

/// The scene as the app would capture it: 768 px wide, JPEG 0.55 (`ScreenObserverConfiguration`).
func picture(of scene: Scene) -> ImagePayload {
    let (width, height) = (768, 480)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.97, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.scaleBy(x: 768.0 / 1440, y: 480.0 / 900)
    for item in scene.items { draw(item, in: context) }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return ImagePayload(data: data as Data, mimeType: "image/jpeg", pixelWidth: width, pixelHeight: height)
}

private func draw(_ item: Item, in context: CGContext) {
    let r = CGRect(x: item.frame.minX, y: 900 - item.frame.maxY, width: item.frame.size.width, height: item.frame.size.height)
    func fill(_ red: Double, _ green: Double, _ blue: Double) { context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1)) }
    func text(_ size: Double, _ gray: Double = 0.1, inset: Double = 10) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: item.name, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
        ]))
        context.saveGState()
        context.clip(to: r)
        context.textPosition = CGPoint(x: r.minX + inset, y: r.midY - size * 0.35)
        CTLineDraw(line, context)
        context.restoreGState()
    }
    func triangle(_ box: CGRect) {
        context.beginPath()
        context.move(to: CGPoint(x: box.minX, y: box.minY))
        context.addLine(to: CGPoint(x: box.maxX, y: box.minY))
        context.addLine(to: CGPoint(x: box.midX, y: box.maxY))
        context.closePath()
        context.fillPath()
    }
    switch item.look {
    case .plain: text(17)
    case .title: text(26)
    case .glyph:
        fill(1, 1, 1); context.fill(r); text(22, 0.1, inset: 8)
    case .selected:
        fill(0.78, 0.86, 0.98); context.fill(r); text(17)
    case .box, .field:
        fill(1, 1, 1); context.fill(r)
        context.setStrokeColor(CGColor(gray: 0.7, alpha: 1)); context.stroke(r)
        if case .field = item.look { text(16, 0.5) } else { text(16) }
    case .video:
        fill(0.08, 0.08, 0.12); context.fill(r)
        fill(0.45, 0.3, 0.15); context.fillEllipse(in: r.insetBy(dx: 330, dy: 130))
    case .thumbnail:
        fill(0.3, 0.35, 0.5); context.fill(r)
    case .closeLight: fill(1, 0.37, 0.34); context.fillEllipse(in: r)
    case .minimizeLight: fill(1, 0.74, 0.18); context.fillEllipse(in: r)
    case .zoomLight: fill(0.16, 0.78, 0.25); context.fillEllipse(in: r)
    case .bar:
        fill(0.6, 0.6, 0.6); context.fill(r)
        fill(0.9, 0.1, 0.1); context.fill(CGRect(x: r.minX, y: r.minY, width: r.width * 0.3, height: r.height))
    case .play:
        fill(1, 1, 1)
        context.beginPath()
        context.move(to: CGPoint(x: r.minX + 4, y: r.minY)); context.addLine(to: CGPoint(x: r.minX + 4, y: r.maxY))
        context.addLine(to: CGPoint(x: r.maxX, y: r.midY)); context.closePath(); context.fillPath()
    case .pause:
        fill(1, 1, 1)
        context.fill(CGRect(x: r.minX + 4, y: r.minY + 3, width: 7, height: 22)); context.fill(CGRect(x: r.minX + 17, y: r.minY + 3, width: 7, height: 22))
    case .volume:
        fill(1, 1, 1)
        context.fill(CGRect(x: r.minX + 2, y: r.midY - 5, width: 8, height: 10)); triangle(CGRect(x: r.minX + 6, y: r.midY - 10, width: 12, height: 20))
    case .fullScreen:
        context.setStrokeColor(CGColor(gray: 1, alpha: 1)); context.setLineWidth(4)
        let b = r.insetBy(dx: 4, dy: 4), arm = 7.0
        for (x, y, dx, dy) in [(b.minX, b.minY, arm, arm), (b.maxX, b.minY, -arm, arm), (b.minX, b.maxY, arm, -arm), (b.maxX, b.maxY, -arm, -arm)] {
            context.move(to: CGPoint(x: x + dx, y: y)); context.addLine(to: CGPoint(x: x, y: y)); context.addLine(to: CGPoint(x: x, y: y + dy))
        }
        context.strokePath(); context.setLineWidth(1)
    case let .circle(red, green, blue): fill(red, green, blue); context.fillEllipse(in: r)
    case let .square(red, green, blue): fill(red, green, blue); context.fill(r)
    case let .triangle(red, green, blue): fill(red, green, blue); triangle(r)
    }
}
