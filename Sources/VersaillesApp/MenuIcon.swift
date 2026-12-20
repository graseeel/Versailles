import AppKit
import VersaillesCore

enum MenuIcon {
    static func image(for state: AgentState) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width / 24, y: rect.height / 24)
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // Leave the upper right corner free for activity indicators.
            context.fillEllipse(in: CGRect(x: 1, y: 9, width: 14, height: 14))
            if state == .idle {
                context.fillEllipse(in: CGRect(x: 14, y: 1, width: 9, height: 9))
                context.move(to: CGPoint(x: 8, y: 9))
                context.addCurve(to: CGPoint(x: 14, y: 5),
                                 control1: CGPoint(x: 12, y: 9.5),
                                 control2: CGPoint(x: 13, y: 9))
                context.addLine(to: CGPoint(x: 19, y: 10))
                context.addCurve(to: CGPoint(x: 15, y: 16),
                                 control1: CGPoint(x: 15, y: 10),
                                 control2: CGPoint(x: 14, y: 12))
                context.fillPath()
            }
            context.setLineWidth(2.3)
            func line(_ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x + dx, y: y + dy))
            }
            switch state {
            case .idle: break
            case .listening:
                line(14, 4, 0, 6)
                line(18, 1, 0, 12)
                line(22, 4, 0, 6)
            case .thinking:
                context.setLineWidth(3)
                for x: CGFloat in [13, 17.8, 22] { line(x, 7, 0.1, 0) }
            case .acting:
                line(15, 7, 6, -5)
                line(14, 2, 0, -1.2)
                line(21, 8.8, 2, 0)
            case .awaitingConfirmation:
                line(13, 7, 3, 3)
                context.addLine(to: CGPoint(x: 23, y: 2))
            case .interrupted:
                context.setLineWidth(3)
                line(15, 3, 0, 8)
                line(21, 3, 0, 8)
            case .error:
                line(18, 2, 0, 5)
                line(18, 11, 0.1, 0)
            }
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Versailles · \(state.dobraTitle)"
        return image
    }
}
