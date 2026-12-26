import AppKit
import QuartzCore

@MainActor
enum AzougueArt {
    enum State { case idle, moving, click, typing }

    static let sapphire = NSColor(srgbRed: 0.06, green: 0.32, blue: 0.97, alpha: 1).cgColor
    static let glow = NSColor(srgbRed: 0.16, green: 0.67, blue: 1, alpha: 1).cgColor
    private static let glass = [
        NSColor.white.cgColor, NSColor(srgbRed: 0.39, green: 0.95, blue: 1, alpha: 1).cgColor,
        sapphire, NSColor(srgbRed: 0.10, green: 0.15, blue: 0.77, alpha: 1).cgColor, glow
    ]
    private static let bounds = arrow.boundingBoxOfPath
    static let arrow: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: 4, y: 0), control: CGPoint(x: 1, y: -2))
        p.addLine(to: CGPoint(x: 26, y: 17))
        p.addCurve(to: CGPoint(x: 24, y: 23), control1: CGPoint(x: 30, y: 20), control2: CGPoint(x: 29, y: 23))
        p.addLine(to: CGPoint(x: 17, y: 23))
        p.addQuadCurve(to: CGPoint(x: 14, y: 25), control: CGPoint(x: 15, y: 23))
        p.addLine(to: CGPoint(x: 10, y: 32))
        p.addCurve(to: CGPoint(x: 4, y: 31), control1: CGPoint(x: 8, y: 36), control2: CGPoint(x: 5, y: 36))
        p.addLine(to: CGPoint(x: -0.6, y: 4))
        p.addQuadCurve(to: .zero, control: CGPoint(x: -1, y: 1))
        p.closeSubpath()
        return p
    }()

    static let images: [State: NSImage?] = [
        .idle: NSImage(size: CGSize(width: 48, height: 48), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: 10, y: 7)
            context.addPath(arrow)
            context.saveGState()
            context.clip()
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: glass as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: bounds.origin,
                                       end: CGPoint(x: bounds.maxX, y: bounds.maxY), options: [])
            context.restoreGState()
            context.addPath(arrow)
            context.setLineJoin(.round)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(2.5)
            context.drawPath(using: .stroke)
            return true
        }
    ]

    static func canvasLayout(for scale: CGFloat) -> (size: CGSize, anchor: CGPoint) {
        let radius = ceil(56 * scale / 1.5)
        return (CGSize(width: radius * 2.6, height: radius * 2.5), CGPoint(x: radius, y: radius))
    }

    static func body() -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.path = arrow
        shape.fillColor = sapphire
        shape.strokeColor = NSColor.white.cgColor
        shape.lineWidth = 2.5
        shape.lineJoin = .round
        shape.shadowPath = arrow
        shape.shadowColor = glow
        shape.shadowOpacity = 0.75
        shape.shadowRadius = 5
        shape.shadowOffset = .zero
        let sheen = CAGradientLayer()
        sheen.frame = bounds
        sheen.colors = glass
        sheen.startPoint = .zero
        sheen.endPoint = CGPoint(x: 1, y: 1)
        let mask = CAShapeLayer()
        mask.path = arrow
        mask.bounds = bounds
        mask.position = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        sheen.mask = mask
        shape.addSublayer(sheen)
        let rim = CAShapeLayer()
        rim.path = arrow
        rim.fillColor = nil
        rim.strokeColor = shape.strokeColor
        rim.lineWidth = shape.lineWidth
        rim.lineJoin = shape.lineJoin
        shape.addSublayer(rim)
        return shape
    }
}

@MainActor
public final class AzougueCursor {
    public static let defaultScale: CGFloat = 1.5

    final class CursorView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class CursorPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let scale: CGFloat
    private let reduceMotion: () -> Bool
    private var panel: CursorPanel?
    private let sprite = CALayer()
    private let arrow = AzougueArt.body()
    private let ring = CAShapeLayer()
    private let caret = CAShapeLayer()
    private var point = CGPoint.zero
    private var settlement: Task<Void, Never>?
    private(set) var currentState = AzougueArt.State.idle

    var isVisible: Bool { panel?.isVisible == true }
    var travel: CABasicAnimation? { sprite.animation(forKey: "travel") as? CABasicAnimation }
    var isAnimating: Bool { settlement != nil || caret.animation(forKey: "blink") != nil }

    public convenience init(scale: CGFloat = AzougueCursor.defaultScale) {
        self.init(scale: scale, reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })
    }

    init(scale: CGFloat = AzougueCursor.defaultScale, reduceMotion: @escaping () -> Bool) {
        self.scale = max(1, min(3, scale))
        self.reduceMotion = reduceMotion
        // Keep the origin at the tip even when a layer rotates or scales.
        sprite.bounds = CGRect(x: -48, y: -48, width: 96, height: 96)
        let factor = self.scale / 1.5
        sprite.setAffineTransform(CGAffineTransform(scaleX: factor, y: factor))
        ring.path = CGPath(ellipseIn: CGRect(x: -24, y: -24, width: 48, height: 48), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = AzougueArt.glow
        ring.lineWidth = 2
        caret.path = CGPath(roundedRect: CGRect(x: 33, y: 10, width: 5, height: 18),
                            cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        caret.fillColor = AzougueArt.glow
        caret.strokeColor = NSColor.white.cgColor
        caret.lineWidth = 1.5
        for layer in [ring, arrow, caret] {
            layer.bounds = sprite.bounds
            layer.contentsScale = max(2, factor * 2)
            layer.actions = ["hidden": NSNull(), "opacity": NSNull()]
            sprite.addSublayer(layer)
        }
    }

    /// Computes the AppKit bottom-left origin of the floating cursor panel so the arrow's hotSpot
    /// lands exactly on `target` (global top-left y-down points).
    static func panelOrigin(
        for target: CGPoint,
        primaryTop: CGFloat,
        canvasSize: CGSize,
        anchor: CGPoint
    ) -> CGPoint {
        CGPoint(
            x: target.x - anchor.x,
            y: (primaryTop - target.y) - (canvasSize.height - anchor.y)
        )
    }

    /// Global screen points measured from the top left of the primary display.
    public func show(at target: CGPoint) {
        let layout = AzougueArt.canvasLayout(for: scale)
        if panel == nil {
            let created = CursorPanel(
                contentRect: CGRect(origin: .zero, size: layout.size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isReleasedWhenClosed = false
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.hidesOnDeactivate = false
            created.level = .screenSaver
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]

            let host = CursorView(frame: CGRect(origin: .zero, size: layout.size))
            host.wantsLayer = true
            host.layer?.isGeometryFlipped = true
            host.layer?.addSublayer(sprite)
            created.contentView = host
            panel = created
        }
        move(to: target, milliseconds: 0)
        panel?.orderFrontRegardless()
    }

    private func reset() {
        settlement?.cancel()
        settlement = nil
        for layer in [sprite, arrow, ring, caret] { layer.removeAllAnimations() }
        ring.isHidden = true
        caret.isHidden = true
        currentState = .idle
    }

    public func hide() {
        reset()
        panel?.orderOut(nil)
        sprite.removeFromSuperlayer()
        panel?.close()
        panel = nil
    }

    private func animate(_ layer: CALayer, _ key: String, from: CGFloat, to: CGFloat,
                         duration: Double, repeating: Bool = false, name: String) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.autoreverses = repeating
        animation.repeatCount = repeating ? .infinity : 0
        layer.add(animation, forKey: name)
    }

    public func typing() {
        guard panel != nil else { return }
        arrow.removeAnimation(forKey: "float")
        currentState = .typing
        caret.isHidden = false
        if !reduceMotion() {
            animate(caret, "opacity", from: 1, to: 0.35, duration: 0.55, repeating: true, name: "blink")
        }
    }

    public func click() {
        guard panel != nil, currentState != .typing else { return }
        let offset = arrow.presentation()?.transform.m42 ?? 0
        move(to: point, milliseconds: 0)
        arrow.removeAllAnimations()
        currentState = .click
        let reduced = reduceMotion()
        ring.opacity = reduced ? 1 : 0
        ring.isHidden = false
        if !reduced {
            if offset != 0 {
                animate(arrow, "transform.translation.y", from: offset, to: 0, duration: 0.100, name: "land")
            }
            animate(ring, "transform.scale", from: 0.2, to: 1, duration: 0.2, name: "expand")
            animate(ring, "opacity", from: 1, to: 0, duration: 0.2, name: "fade")
        }
        settle(after: reduced ? 120 : 200)
    }

    func waitForClickPulse() async {
        guard currentState == .click, !reduceMotion(), let settlement else { return }
        await withTaskCancellationHandler {
            await settlement.value
        } onCancel: {
            settlement.cancel()
        }
    }

    private func settle(after milliseconds: Int) {
        settlement = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            guard let self else { return }
            if self.currentState == .typing, let panel = self.panel {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                defer { CATransaction.commit() }
                self.settlement = nil
                self.sprite.removeAnimation(forKey: "travel")
                self.arrow.removeAnimation(forKey: "lean")
                self.ring.isHidden = true
                self.place(in: panel, from: self.point, to: self.point)
            } else {
                self.move(to: self.point, milliseconds: 0)
            }
        }
    }

    private var displayedPoint: CGPoint {
        guard let travel else { return point }
        // Before the first commit the presentation still belongs to the previous panel frame.
        let shown = travel.beginTime == 0 ? nil : sprite.presentation()?.position
        guard let position = shown ?? (travel.fromValue as? CGPoint) else { return point }
        return CGPoint(x: point.x + position.x - sprite.position.x, y: point.y + position.y - sprite.position.y)
    }

    @discardableResult
    private func place(in panel: NSPanel, from start: CGPoint, to target: CGPoint) -> CGPoint {
        // Cover the travel segment so WindowServer never needs per-frame window moves.
        let layout = AzougueArt.canvasLayout(for: scale)
        let corner = CGPoint(x: min(start.x, target.x), y: min(start.y, target.y))
        let size = CGSize(width: ceil(layout.size.width + abs(start.x - target.x)),
                          height: ceil(layout.size.height + abs(start.y - target.y)))
        let origin = Self.panelOrigin(for: corner, primaryTop: NSScreen.screens.first?.frame.maxY ?? 0,
                                      canvasSize: size, anchor: layout.anchor)
        panel.setFrame(CGRect(origin: origin, size: size), display: false)
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x - corner.x + layout.anchor.x, y: p.y - corner.y + layout.anchor.y)
        }
        sprite.position = local(target)
        return local(start)
    }

    public func move(to target: CGPoint, milliseconds: Int = 200) {
        guard let panel else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let reduced = reduceMotion()
        let start = milliseconds > 0 && !reduced ? displayedPoint : target
        reset()
        point = target
        let origin = place(in: panel, from: start, to: target)
        if start != target {
            currentState = .moving
            let duration = Double(milliseconds) / 1000
            let travel = CABasicAnimation(keyPath: "position")
            travel.fromValue = origin
            travel.toValue = sprite.position
            travel.duration = duration
            travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0, 0.78, 1)
            sprite.add(travel, forKey: "travel")
            let tilt = (target.x - start.x) / hypot(target.x - start.x, target.y - start.y)
            let lean = CAKeyframeAnimation(keyPath: "transform.rotation")
            lean.values = [0, -0.06 * tilt, 0]
            lean.keyTimes = [0, 0.4, 1]
            lean.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 2)
            lean.duration = duration
            arrow.add(lean, forKey: "lean")
            settle(after: milliseconds)
        } else if !reduced {
            animate(arrow, "transform.translation.y", from: 0, to: -2, duration: 2, repeating: true, name: "float")
        }
    }
}
