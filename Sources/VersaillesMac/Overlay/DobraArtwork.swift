import SwiftUI
import VersaillesRuntime

extension Color {
    init(dobra rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                  green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static let reflection = Color(dobra: 0xffe4b8)
    static let action = Color(dobra: 0xead1aa)
}

// Compatibility entry points for the HUD and invocation editor.
struct DobraRibbon: View {
    var showTip = true
    var body: some View { AzougueMark().opacity(showTip ? 1 : 0.6) }
}

struct DobraPointer: View {
    var body: some View {
        if let image = AzougueArt.images[.idle] ?? nil {
            Image(nsImage: image).resizable().frame(width: 48, height: 48)
                .offset(x: -5, y: -2).frame(width: 32, height: 38)
        }
    }
}

/// Smooth union of the menu edge and the drop. A pinched neck can produce two disjoint lobes.
struct GlassDrop: View {
    let time: Double
    var theme: PillTheme = .dark
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride

    private var opaque: Bool { opaqueOverride ?? systemOpaque }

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
            let darkAppearance = theme == .dark || (theme == .liquidGlass && colorScheme == .dark)
            if darkAppearance {
                let glassAlpha = theme == .liquidGlass && !opaque ? 0.65 : 1.0
                context.opacity = glassAlpha
                context.fill(path, with: .linearGradient(Gradient(stops: [
                    .init(color: Color(dobra: 0x06070c), location: 0),
                    .init(color: Color(dobra: 0x343740).opacity(0.9), location: 0.4),
                    .init(color: Color(dobra: 0x93969f).opacity(0.68), location: 0.72),
                    .init(color: Color(dobra: 0xffe2b4).opacity(0.88), location: 0.91),
                    .init(color: .white, location: 1)
                ]), startPoint: top, endPoint: base))
                context.opacity = release * glassAlpha
                context.fill(path, with: .linearGradient(Gradient(colors: [Color(dobra: 0x37393e),
                    Color(dobra: 0x09090b), Color(dobra: 0x252528)]), startPoint: top, endPoint: base))
                context.opacity = 1
                context.stroke(path, with: .linearGradient(Gradient(colors: [.clear, .action,
                    Color(dobra: 0xb2b6c0), .white]), startPoint: .zero, endPoint: base), lineWidth: 1.35)
                context.opacity = 0.54 * (1 - release)
                context.fill(path, with: .radialGradient(Gradient(colors: [.white, .clear]),
                             center: CGPoint(x: size.width / 2 - 15, y: y - 5), startRadius: 0, endRadius: 17))
            } else {
                let alpha = theme == .liquidGlass && !opaque ? 0.68 : 0.94
                context.opacity = opaque ? 1.0 : alpha
                context.fill(path, with: .linearGradient(Gradient(stops: [
                    .init(color: Color(dobra: 0xf7f9fc), location: 0),
                    .init(color: Color(dobra: 0xebf0f7), location: 0.55),
                    .init(color: Color(dobra: 0xdbe6f6), location: 0.88),
                    .init(color: .white, location: 1)
                ]), startPoint: top, endPoint: base))
                context.opacity = 1
                context.stroke(path, with: .linearGradient(Gradient(colors: [
                    .white.opacity(0.92), Color(dobra: 0x162a4d).opacity(0.28), .white.opacity(0.8)
                ]), startPoint: .zero, endPoint: base), lineWidth: 1.35)
                context.opacity = 0.6 * (1 - release)
                context.fill(path, with: .radialGradient(Gradient(colors: [.white, .clear]),
                             center: CGPoint(x: size.width / 2 - 15, y: y - 5), startRadius: 0, endRadius: 17))
            }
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
