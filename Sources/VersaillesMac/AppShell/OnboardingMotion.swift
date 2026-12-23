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
    var tab = SettingsTab.providers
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
    /// The voice page goes to "Acionar pela voz", once.
    var showsWake = false
    var showingDemo = false { didSet { if showingDemo != oldValue { demoShown?(showingDemo) } } }
    /// The page of the final test came or went.
    @ObservationIgnored var demoShown: ((Bool) -> Void)?
    /// Set while a field has half-written text: Escape clears it instead of closing the window.
    @ObservationIgnored var clearDraft: (() -> Void)?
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
        let dock = DobraMotion.ease((t - 2.11) / 0.91)
        let approach = DobraMotion.ease((t + 0.22) / 1.54)
        let coast = DobraMotion.spring(t - 0.65, response: 1.54, damping: 0.76)
        let dx = -size.width * 0.78 * (1 - approach) + 28 * approach
        let dy = size.height * (0.78 - 0.31 * approach + 0.05 * sin(approach * 6.28)) - 18 * coast
        return CGPoint(x: source.x + dx * (1 - dock) + sin(dock * .pi) * size.width * 0.097,
                       y: source.y + dy * (1 - dock) - dock * 16)
    }

    static func crease(_ t: Double) -> Double { DobraMotion.ease((t - 1.05) / 0.29) }
    static func bend(_ t: Double) -> Double { DobraMotion.spring(t - 1.03, response: 1.2, damping: 0.72) }
}

struct SetupFlight: View {
    let scene: SetupPresentation
    let geometry: SetupGeometry

    var body: some View {
        TimelineView(.animation(paused: !scene.visible)) { _ in
            let t = CACurrentMediaTime() - scene.start
            let drop = scene.closing ? (1.16 - t) * 0.88 : (t - 2.96) * 0.84
            if !scene.closing && t < 3.08 { arrow(t) }
            if drop >= 0 && drop < 0.49 {
                FlightDrop(time: drop)
                    .opacity(DobraMotion.ease(drop / 0.09) * (1 - DobraMotion.ease((drop - 0.41) / 0.08)))
                    .position(x: geometry.source.x, y: geometry.source.y + 58)
                let contact = scene.closing ? 1.16 - t : t - 2.96
                Ellipse().stroke(Color(dobra: 0xa9edff).opacity(0.72), lineWidth: 1.6)
                    .frame(width: 36 + 270 * DobraMotion.ease(contact / 0.44), height: 12 + 52 * contact)
                    .opacity(1 - DobraMotion.ease(contact / 0.44)).position(geometry.source)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func arrow(_ t: Double) -> some View {
        let approach = DobraMotion.ease(t / 1.34)
        let dock = DobraMotion.ease((t - 2.11) / 0.91)
        let turn = DobraMotion.spring(t - 0.87, response: 1.67, damping: 0.67)
        let size = geometry.stage.size, anchor = geometry.source
        let angle = sin(.pi * dock)
        let yaw = 31 * sin(approach * 4.5) + 24 * MareFlight.bend(t) - 42 * angle
        let scale = (1.36 - 0.32 * approach + 0.06 * sin(MareFlight.bend(t) * .pi)) * (1 - dock) + 0.062 * dock
        let fuel = (1 - DobraMotion.ease((t - 0.65) / 0.61)) * DobraMotion.ease(t / 0.39)
            + 0.65 * DobraMotion.ease((t - 2.17) / 0.25) * (1 - DobraMotion.ease((t - 2.77) / 0.25))
        return ZStack {
            if fuel > 0 {
                Canvas { context, _ in
                    for j in -3...3 {
                        let trail = Path { p in
                            for k in (1...24).reversed() {
                                var point = MareFlight.track(max(0, t - Double(k) * 0.023), size: size, source: anchor)
                                point.x += CGFloat(j * k) * 0.72
                                point.y += CGFloat(j * k) * 0.7
                                if k == 24 { p.move(to: point) } else { p.addLine(to: point) }
                            }
                        }
                        context.stroke(trail, with: .linearGradient(Gradient(colors: [.clear, Color(dobra: 0xa9edff), .white]),
                            startPoint: MareFlight.track(t - 0.55, size: size, source: anchor),
                            endPoint: MareFlight.track(t, size: size, source: anchor)), lineWidth: j == 1 ? 2 : 0.7)
                    }
                }.opacity(fuel * 0.57)
            }
            FoldingArrow(seconds: t)
                .scaleEffect(scale)
                .rotationEffect(.degrees(96 - 98 * turn + 24 * angle))
                .rotation3DEffect(.degrees(6 - 4 * turn + 12 * sin(t * 4)), axis: (1, 0, 0), perspective: 0.28)
                .rotation3DEffect(.degrees(yaw), axis: (0, 1, 0), perspective: 0.28)
                .position(MareFlight.track(t, size: size, source: anchor))
        }
    }
}

/// The tail starts parallel to the pointer. The tangent turns behind the lip
/// while the ribbon unrolls, ending on the same right stroke as the HUD.
struct FoldingArrow: View {
    let seconds: Double

    var body: some View {
        let crease = MareFlight.crease(seconds)
        let tip = FlightRibbon.tip(reach: 1 - crease)
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: 0.55, y: 0.55)
            context.translateBy(x: -200, y: -250)
            let bend = MareFlight.bend(seconds)
            let angle = 1.09 - 2.08 * bend
            let length = 15 + 212 * bend
            let end = CGPoint(x: 207 + cos(angle) * length, y: 294 + sin(angle) * length)
            let control = CGPoint(x: 207 + length * (0.345 + 0.41 * sin(.pi * bend)),
                                  y: 294 + length * (0.45 - 0.90 * bend))
            let tail = Path { path in
                path.move(to: CGPoint(x: 215, y: 294))
                path.addQuadCurve(to: end, control: control)
            }
            let edge = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.white, Color(dobra: 0x65f3ff), Color(dobra: 0x99acff)]),
                startPoint: .zero, endPoint: CGPoint(x: 320, y: 400))
            // A single outer boundary keeps the fold free of cap, rim and shadow seams.
            let ribbon = tail.strokedPath(StrokeStyle(lineWidth: 122 * crease, lineCap: .round))
            let silhouette = crease == 0 ? tip : tip.union(ribbon)
            context.fill(silhouette.offsetBy(dx: -4, dy: 7), with: .color(Color(dobra: 0x153ba9)))
            context.fill(silhouette, with: .linearGradient(Gradient(colors: [.white, Color(dobra: 0x65f3ff), Color(dobra: 0x229fff),
                Color(dobra: 0x2a5bff), Color(dobra: 0xb9e9ff)]), startPoint: CGPoint(x: 30, y: 50),
                endPoint: CGPoint(x: 54, y: 365 + 110 * (1 - crease))))
            var back = context
            back.clip(to: silhouette)
            back.opacity = crease
            let tint = GraphicsContext.Shading.linearGradient(Gradient(stops: [
                .init(color: Color(dobra: 0x65f3ff), location: 0),
                .init(color: Color(dobra: 0x087bff), location: 0.32),
                .init(color: Color(dobra: 0x1925c4), location: 0.55),
                .init(color: Color(dobra: 0x1925c4).opacity(0), location: 0.67)
            ]), startPoint: CGPoint(x: 340, y: 28), endPoint: CGPoint(x: 186, y: 367))
            back.fill(ribbon, with: tint)
            let glint = Path { path in
                path.move(to: CGPoint(x: 218, y: 245))
                path.addQuadCurve(to: CGPoint(x: end.x - 6, y: end.y - 40),
                                  control: CGPoint(x: control.x - 28, y: control.y - 36))
            }
            back.stroke(glint, with: .color(.white.opacity(0.86 * DobraMotion.ease((seconds - 1.18) / 0.42))),
                           style: StrokeStyle(lineWidth: 8, lineCap: .round))
            let seam = Path { p in
                p.move(to: CGPoint(x: 38, y: 90))
                p.addQuadCurve(to: CGPoint(x: 86, y: 68), control: CGPoint(x: 32, y: 40))
                p.addLine(to: CGPoint(x: 199, y: 120))
                p.addQuadCurve(to: CGPoint(x: 191, y: 147), control: CGPoint(x: 218, y: 129))
                p.move(to: CGPoint(x: 42, y: 109))
                p.addLine(to: CGPoint(x: 74, y: 235))
                p.addQuadCurve(to: CGPoint(x: 91, y: 244), control: CGPoint(x: 76, y: 253))
                p.addQuadCurve(to: CGPoint(x: 119, y: 259), control: CGPoint(x: 105, y: 233))
                p.addLine(to: CGPoint(x: 151, y: 318))
            }
            context.stroke(seam, with: .color(.white.opacity(0.84)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            let x = -175 + 860 * DobraMotion.ease((seconds - 1.41) / 0.91)
            let flash = GraphicsContext.Shading.linearGradient(Gradient(colors: [.clear, .white.opacity(0.81), .clear]),
                startPoint: CGPoint(x: x - 51, y: 0), endPoint: CGPoint(x: x + 51, y: -22))
            context.fill(silhouette, with: flash)
            context.fill(tip, with: .radialGradient(Gradient(colors: [.white, .clear]),
                center: CGPoint(x: 65, y: 82), startRadius: 2, endRadius: 116))
            context.stroke(silhouette, with: edge, style: StrokeStyle(lineWidth: 10, lineJoin: .round))
        }
        // Keep the original pivot (200, 250) and scale. A bend reaches at most 1.039,
        // so the rounded back spans at most 236 + 61 + 5 from (207, 294).
        // The tip control hull spans x=19...311, y=39...494. Reserve an extra
        // three shadow radii plus the shadow offset in screen points.
        .frame(width: 448, height: 424)
        .shadow(color: .black.opacity(0.21), radius: 14, y: 16)
    }
}

private enum FlightRibbon {
    static func tip(reach: CGFloat = 0) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 27, y: 89))
            p.addCurve(to: CGPoint(x: 70, y: 51), control1: CGPoint(x: 19, y: 57), control2: CGPoint(x: 40, y: 39))
            p.addLine(to: CGPoint(x: 200, y: 111))
            p.addQuadCurve(to: CGPoint(x: 203, y: 149), control: CGPoint(x: 237, y: 128))
            p.addLine(to: CGPoint(x: 179, y: 163))
            p.addQuadCurve(to: CGPoint(x: 176, y: 193), control: CGPoint(x: 166, y: 171))
            p.addLine(to: CGPoint(x: 229 + 69 * reach, y: 290 + 135 * reach))
            p.addQuadCurve(to: CGPoint(x: 265 + 18 * reach, y: 324 + 144 * reach),
                           control: CGPoint(x: 247 + 64 * reach, y: 326 + 125 * reach))
            p.addCurve(to: CGPoint(x: 140 + 51 * reach, y: 325 + 97 * reach),
                       control1: CGPoint(x: 243 + 10 * reach, y: 376 + 118 * reach),
                       control2: CGPoint(x: 168 + 46 * reach, y: 376 + 113 * reach))
            p.addLine(to: CGPoint(x: 109, y: 263))
            p.addQuadCurve(to: CGPoint(x: 90, y: 259), control: CGPoint(x: 102, y: 249))
            p.addQuadCurve(to: CGPoint(x: 66, y: 247), control: CGPoint(x: 73, y: 274))
            p.closeSubpath()
        }
    }


}

private struct FlightDrop: View {
    let time: Double

    var body: some View {
        Canvas { context, size in
            let y = -23 + 75 * DobraMotion.ease(time / 0.47)
                + 12 * DobraMotion.spring(time - 0.34, response: 0.46, damping: 0.81)
            let radius = 18 + 10 * DobraMotion.ease(time / 0.325)
            let neck = 35 * (1 - DobraMotion.ease((time - 0.285) / 0.145))
            let release = min(1, max(0, (time - 0.31) / 0.18))
            let path = Self.outline(center: CGPoint(x: size.width / 2, y: y), radius: radius, neck: neck)
            let top = CGPoint(x: 0, y: max(0, y - radius))
            let base = CGPoint(x: 0, y: max(1, y + radius))
            context.fill(path, with: .linearGradient(Gradient(stops: [
                .init(color: Color(dobra: 0x06070c), location: 0),
                .init(color: Color(dobra: 0x12265e).opacity(0.9), location: 0.4),
                .init(color: Color(dobra: 0x2559b1).opacity(0.68), location: 0.72),
                .init(color: Color(dobra: 0x84eeff).opacity(0.88), location: 0.91),
                .init(color: .white, location: 1)
            ]), startPoint: top, endPoint: base))
            context.opacity = release
            context.fill(path, with: .linearGradient(Gradient(colors: [Color(dobra: 0x233866),
                Color(dobra: 0x070e25), Color(dobra: 0x171d43)]), startPoint: top, endPoint: base))
            context.opacity = 1
            context.stroke(path, with: .linearGradient(Gradient(colors: [.clear, Color(dobra: 0xa9edff),
                Color(dobra: 0x85acff), .white]), startPoint: .zero, endPoint: base), lineWidth: 1.35)
            context.opacity = 0.54 * (1 - release)
            context.fill(path, with: .radialGradient(Gradient(colors: [.white, .clear]),
                         center: CGPoint(x: size.width / 2 - 15, y: y - 5), startRadius: 0, endRadius: 17))
        }
        .frame(width: 180, height: 116)
    }

    nonisolated static func outline(center: CGPoint, radius: CGFloat, neck: CGFloat) -> Path {
        var path = Path()
        var edge = [CGPoint]()
        func closeLobe() {
            guard !edge.isEmpty else { return }
            path.addLines(edge)
            for point in edge.reversed() {
                path.addLine(to: CGPoint(x: 2 * center.x - point.x, y: point.y))
            }
            path.closeSubpath()
            edge.removeAll(keepingCapacity: true)
        }
        for y in stride(from: 0.0, to: 112, by: 0.32) {
            let r = radius + (y < neck ? pow(sqrt(neck) - sqrt(y), 2) : 0)
            let squared = r * r - (y - center.y) * (y - center.y)
            if squared > 0 {
                edge.append(CGPoint(x: center.x - sqrt(squared), y: y))
            } else {
                closeLobe()
            }
        }
        closeLobe()
        return path
    }
}
