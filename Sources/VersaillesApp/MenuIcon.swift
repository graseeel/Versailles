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
            context.move(to: CGPoint(x: 1, y: 6))
            context.addQuadCurve(to: CGPoint(x: 3, y: 4), control: CGPoint(x: 0.3, y: 3))
            context.addLine(to: CGPoint(x: 10, y: 7))
            context.addQuadCurve(to: CGPoint(x: 10, y: 9), control: CGPoint(x: 11.8, y: 7.9))
            context.addLine(to: CGPoint(x: 8.4, y: 10))
            context.addLine(to: CGPoint(x: 12, y: 17))
            if state == .idle {
                context.addLine(to: CGPoint(x: 18, y: 5))
                context.addQuadCurve(to: CGPoint(x: 21.6, y: 3.6), control: CGPoint(x: 19.2, y: 2.4))
                context.addQuadCurve(to: CGPoint(x: 22.6, y: 7.3), control: CGPoint(x: 24, y: 4.7))
            } else {
                context.addLine(to: CGPoint(x: 13.6, y: 13.7))
                context.addQuadCurve(to: CGPoint(x: 17, y: 12.7), control: CGPoint(x: 14.8, y: 11.6))
                context.addQuadCurve(to: CGPoint(x: 18, y: 16), control: CGPoint(x: 19.1, y: 13.8))
            }
            context.addLine(to: CGPoint(x: 16, y: 20))
            context.addQuadCurve(to: CGPoint(x: 8.8, y: 20), control: CGPoint(x: 12.3, y: 25.6))
            context.addLine(to: CGPoint(x: 5.3, y: 12.7))
            context.addQuadCurve(to: CGPoint(x: 2.9, y: 12), control: CGPoint(x: 3.2, y: 14.2))
            context.closePath()
            context.fillPath()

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
