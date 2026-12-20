import AppKit
import SwiftUI

/// Positions in the temporary window, measured from its upper left.
struct SetupGeometry {
    let stage: CGRect
    let destination: CGRect
    let source: CGPoint
    let center: CGPoint

    init(screen: NSScreen, panel: CGRect) {
        let layout = DobraLayout(screen: screen.frame, topInset: screen.safeAreaInsets.top,
                                 menuHeight: NSStatusBar.system.thickness,
                                 left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
        stage = screen.visibleFrame
        destination = panel
        source = CGPoint(x: layout.anchor.x - stage.minX, y: max(0, stage.maxY - layout.anchor.y))
        center = CGPoint(x: panel.midX - stage.minX, y: stage.maxY - panel.midY)
    }
}

@MainActor @Observable
final class SetupPresentation {
    var providers = ProviderSelection()
    var geometry: SetupGeometry?
    var start: TimeInterval = 0
    var closing = false
    var expanded = true
    var glassVisible = true
    var contentVisible = true
    var visible = false
    var key = false
    var optionDown = false
    var pointer = CGPoint(x: 516, y: 70)
    var showingDemo = false
    var animating: Bool { geometry != nil }

    func reset() {
        geometry = nil
        closing = false
        expanded = true
        glassVisible = true
        contentVisible = true
    }
}

enum MareFlight {
    static func track(_ t: Double, size: CGSize, source: CGPoint) -> CGPoint {
        let u = DobraMotion.ease(t / 1.6)
        let rise = min(212, size.height * 0.34)
        return CGPoint(x: source.x + 22 * sin(.pi * u),
                       y: source.y + rise * (1 - u) - 32 * u)
    }

    static func crease(_ t: Double) -> Double { DobraMotion.ease((t - 1.05) / 0.29) }
    static func bend(_ t: Double) -> Double { DobraMotion.spring(t - 1.03, response: 1.2, damping: 0.72) }
}

struct SetupFlight: View {
    let scene: SetupPresentation
    let geometry: SetupGeometry

    var body: some View {
        TimelineView(.animation(paused: !scene.visible)) { _ in
            let elapsed = CACurrentMediaTime() - scene.start
            let t = scene.closing ? (elapsed - 0.42) * 2.5 : elapsed * 1.8
            let point = MareFlight.track(t, size: geometry.stage.size, source: geometry.source)
            let y = scene.closing ? geometry.source.y + 64 - 96 * DobraMotion.ease(t / 1.6) : point.y
            FoldingArrow(seconds: t)
                .position(x: scene.closing ? geometry.source.x : point.x, y: y)
            if !scene.closing && elapsed > 0.78 {
                GlassDrop(time: elapsed - 0.78)
                    .position(x: geometry.source.x, y: geometry.source.y + 58)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Surface tension narrows the bridge as the leading lobe meets the bezel.
struct FoldingArrow: View {
    let seconds: Double

    var body: some View {
        let pinch = MareFlight.crease(seconds)
        let stretch = sin(.pi * MareFlight.bend(seconds))
        AzougueMark(size: 52)
            .rotationEffect(.degrees(-38 * DobraMotion.ease(seconds)))
            .scaleEffect(x: 1 - 0.62 * pinch, y: 1 + 0.4 * stretch - 0.42 * pinch)
            .opacity(DobraMotion.ease(seconds / 0.32))
            .frame(width: 112, height: 112)
    }
}
