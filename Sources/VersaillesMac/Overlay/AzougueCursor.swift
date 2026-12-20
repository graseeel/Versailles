import AppKit
import QuartzCore

@MainActor
enum AzougueArt {
    enum State: String, CaseIterable { case idle, moving, click, typing }

    static func svg(_ state: State) -> String {
        let arrow = "M16 16 Q14 14 14.5 18 L16 40 Q16.5 43 19 40 L22 36 Q23 35 24 37 L27 44 C29 49 36 46 33 41 L29 34 Q28 32 30 32 L36 32 Q39 32 36 30 Z"
        let accent: String
        switch state {
        case .idle: accent = ""
        case .moving:
            accent = #"<path d="M18 19 Q8 16 3 11 Q9 18 18 21 Z M9 22 a2 2 0 1 0 .01 0" />"#
        case .click:
            accent = #"<circle cx="16" cy="16" r="12" fill="none"/>"#
        case .typing:
            accent = #"<path d="M38 10 h7 M41.5 10 v13 M38 23 h7" fill="none"/>"#
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
        <defs><linearGradient id="metal" x1="0" y1="0" x2="85%" y2="100%">
        <stop stop-color="#ffffff"/><stop offset=".32" stop-color="#a8b3c6"/>
        <stop offset=".45" stop-color="#ffffff"/><stop offset=".61" stop-color="#303747"/>
        <stop offset=".82" stop-color="#88909e"/><stop offset="1" stop-color="#fff2db"/>
        </linearGradient></defs>
        <g stroke-linejoin="round" stroke-linecap="round" fill="url(#metal)">
        <g stroke="white" stroke-width="4">\(accent)<path d="\(arrow)"/></g>
        <g stroke="#141924" stroke-width="2">\(accent)<path d="\(arrow)"/></g>
        <path d="M17 20 L18 33" stroke="white" fill="none"/>
        </g></svg>
        """
    }

    static let images = Dictionary(uniqueKeysWithValues: State.allCases.map {
        ($0, NSImage(data: Data(svg($0).utf8)))
    })

    static func draw(_ state: State, at point: CGPoint, pulse: CGFloat = 0) {
        let origin = CGPoint(x: point.x - 16, y: point.y - 16)
        if state == .click {
            let radius = 12 - 10 * pulse
            let ring = NSBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                   width: radius * 2, height: radius * 2))
            for (color, width) in [(NSColor.white, 4.0), (.black, 2.0)] {
                color.withAlphaComponent(1 - pulse).setStroke()
                ring.lineWidth = width
                ring.stroke()
            }
        }
        let image = images[state == .click ? .idle : state] ?? nil
        image?.draw(in: CGRect(origin: origin, size: CGSize(width: 48, height: 48)),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

@MainActor
public final class AzougueCursor {
    private final class Canvas: NSView {
        override var isFlipped: Bool { true }
        var state = AzougueArt.State.idle
        var pulse: CGFloat = 0
        override func draw(_ dirtyRect: NSRect) {
            dirtyRect.fill(using: .clear)
            AzougueArt.draw(state, at: CGPoint(x: 16, y: 16), pulse: pulse)
        }
    }

    private var panels: [NSPanel] = []
    private var point = CGPoint.zero
    private var animation: Task<Void, Never>?
    private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    public init() {}

    /// Global screen points measured from the top left of the primary display.
    public func show(at target: CGPoint) {
        hide()
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            panel.contentView?.addSubview(Canvas(frame: CGRect(x: 0, y: 0, width: 48, height: 48)))
            panels.append(panel)
        }
        render(target, .idle)
        panels.forEach { $0.orderFrontRegardless() }
    }

    public func hide() {
        animation?.cancel()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    public func typing() {
        animation?.cancel()
        render(point, .typing)
    }

    public func move(to target: CGPoint, milliseconds: Int = 200) {
        let start = point
        animate(to: target, milliseconds: reduced ? 0 : milliseconds) { cursor, t in
            let k = t * t * (3 - 2 * t)
            cursor.render(CGPoint(x: start.x + (target.x - start.x) * k,
                                  y: start.y + (target.y - start.y) * k), .moving)
        }
    }

    public func click() {
        animate(to: point, milliseconds: 160) { cursor, t in
            cursor.render(cursor.point, .click, pulse: cursor.reduced ? 0 : t)
        }
    }

    private func animate(to end: CGPoint, milliseconds: Int,
                         frame: @escaping @MainActor (AzougueCursor, CGFloat) -> Void) {
        animation?.cancel()
        if milliseconds <= 0 {
            render(end, .idle)
            return
        }
        animation = Task { [weak self] in
            let start = CACurrentMediaTime()
            while !Task.isCancelled, let self {
                let t = (CACurrentMediaTime() - start) * 1000 / Double(milliseconds)
                if t >= 1 { self.render(end, .idle); return }
                frame(self, t)
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func render(_ target: CGPoint, _ state: AzougueArt.State, pulse: CGFloat = 0) {
        point = target
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for panel in panels {
            guard let canvas = panel.contentView?.subviews.first as? Canvas else { continue }
            canvas.setFrameOrigin(CGPoint(x: target.x - panel.frame.minX - 16,
                                          y: top - target.y - panel.frame.minY - 32))
            canvas.state = state
            canvas.pulse = pulse
            canvas.needsDisplay = true
        }
    }
}
