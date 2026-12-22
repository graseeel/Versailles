import SwiftUI
import VersaillesRuntime

extension Color {
    init(dobra rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                  green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    /// `rgb` over `other`, `amount` of it from 0 to 1.
    init(dobra rgb: Int, mixedInto other: Int, _ amount: Double) {
        func channel(_ shift: Int) -> Double {
            let from = Double(other >> shift & 255), to = Double(rgb >> shift & 255)
            return (from + (to - from) * amount) / 255
        }
        self.init(.sRGB, red: channel(16), green: channel(8), blue: channel(0))
    }

    static let reflection = Color(dobra: 0x65f3ff)
    static let action = Color(dobra: 0xa9edff)
}

let prism = LinearGradient(
    colors: [.white, Color(dobra: 0x9eeaff), Color(dobra: 0x3abfff), Color(dobra: 0x1162ff),
             Color(dobra: 0x1925c4), Color(dobra: 0xa185ff), .white],
    startPoint: .topLeading, endPoint: .bottomTrailing
)

struct DobraPointer: View {
    var body: some View {
        if let image = AzougueArt.images[.idle] ?? nil {
            Image(nsImage: image).resizable().frame(width: 48, height: 48)
                .offset(x: -5, y: -2).frame(width: 32, height: 38)
        }
    }
}

struct DobraRibbon: View {
    var showTip = true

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


    var body: some View {
        let tail = Path { p in
            p.move(to: CGPoint(x: 144, y: 305))
            p.addCurve(to: CGPoint(x: 266, y: 70), control1: CGPoint(x: 179, y: 246), control2: CGPoint(x: 237, y: 121))
            p.addCurve(to: CGPoint(x: 346, y: 44), control1: CGPoint(x: 284, y: 38), control2: CGPoint(x: 317, y: 30))
            p.addCurve(to: CGPoint(x: 367, y: 124), control1: CGPoint(x: 378, y: 60), control2: CGPoint(x: 382, y: 91))
            p.addLine(to: CGPoint(x: 265, y: 324))
            p.addCurve(to: CGPoint(x: 144, y: 305), control1: CGPoint(x: 238, y: 378), control2: CGPoint(x: 164, y: 373))
        }
        let tip = Self.tip()
        let rim = LinearGradient(colors: [.white, .reflection, Color(dobra: 0x669cff), .white],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            tail.fill(prism)
            tail.stroke(rim, lineWidth: 10)
            Path { p in
                p.move(to: CGPoint(x: 240, y: 237))
                p.addCurve(to: CGPoint(x: 357, y: 56), control1: CGPoint(x: 283, y: 134), control2: CGPoint(x: 314, y: 25))
            }.stroke(.white.opacity(0.92), lineWidth: 9)
            tip.fill(LinearGradient(colors: [.white, .reflection, Color(dobra: 0x309fff),
                                             Color(dobra: 0x305bff), .action],
                                    startPoint: .top, endPoint: .bottom))
                .overlay(tip.fill(RadialGradient(colors: [.white, .white.opacity(0.55), .clear],
                                                 center: UnitPoint(x: 0.2, y: 0.1), startRadius: 5, endRadius: 158)))
                .overlay(tip.stroke(rim, lineWidth: 10))
                .opacity(showTip ? 1 : 0)
        }
        .frame(width: 400, height: 400)
        .scaleEffect(0.08)
        .frame(width: 32, height: 32)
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
            // Where the glass really ends: near the notch it is wider than the drop and reaches lower.
            let bottom = max(1, path.boundingRect.maxY)
            let base = CGPoint(x: 0, y: bottom)
            let glow = Self.glow(bottom: bottom)
            func lit(_ light: Int, over body: Int, _ opacity: Double, _ bodyOpacity: Double) -> Color {
                Color(dobra: light, mixedInto: body, glow).opacity(bodyOpacity + (opacity - bodyOpacity) * glow)
            }
            let darkAppearance = theme == .dark || (theme == .liquidGlass && colorScheme == .dark)
            if darkAppearance {
                let glassAlpha = theme == .liquidGlass && !opaque ? 0.65 : 1.0
                context.opacity = glassAlpha
                context.fill(path, with: .linearGradient(Gradient(stops: [
                    .init(color: Color(dobra: 0x06070c), location: 0),
                    .init(color: Color(dobra: 0x12265e).opacity(0.9), location: 0.4),
                    .init(color: Color(dobra: 0x2559b1).opacity(0.68), location: 0.72),
                    .init(color: lit(0x84eeff, over: 0x2559b1, 0.88, 0.68), location: 0.91),
                    .init(color: lit(0xffffff, over: 0x2559b1, 1, 0.68), location: 1)
                ]), startPoint: top, endPoint: base))
                context.opacity = release * glassAlpha
                context.fill(path, with: .linearGradient(Gradient(colors: [Color(dobra: 0x233866),
                    Color(dobra: 0x070e25), Color(dobra: 0x171d43)]), startPoint: top, endPoint: base))
                context.opacity = 1
                context.stroke(path, with: .linearGradient(Gradient(colors: [.clear, .action,
                    Color(dobra: 0x85acff), lit(0xffffff, over: 0x85acff, 1, 0.6)]), startPoint: .zero, endPoint: base), lineWidth: 1.35)
                context.opacity = 0.54 * (1 - release) * glow
                context.fill(path, with: .radialGradient(Gradient(colors: [.white, .white.opacity(0)]),
                             center: CGPoint(x: size.width / 2 - 15, y: y - 5), startRadius: 0, endRadius: 17))
            } else {
                let alpha = theme == .liquidGlass && !opaque ? 0.68 : 0.94
                context.opacity = opaque ? 1.0 : alpha
                context.fill(path, with: .linearGradient(Gradient(stops: [
                    .init(color: Color(dobra: 0xf7f9fc), location: 0),
                    .init(color: Color(dobra: 0xc7eaff), location: 0.55),
                    .init(color: Color(dobra: 0x8ac6ff), location: 0.88),
                    .init(color: lit(0xffffff, over: 0x8ac6ff, 1, 1), location: 1)
                ]), startPoint: top, endPoint: base))
                context.opacity = 1
                context.stroke(path, with: .linearGradient(Gradient(colors: [
                    .white.opacity(0.92), Color(dobra: 0x162a4d).opacity(0.28), .white.opacity(0.8)
                ]), startPoint: .zero, endPoint: base), lineWidth: 1.35)
                context.opacity = 0.6 * (1 - release) * glow
                context.fill(path, with: .radialGradient(Gradient(colors: [.white, .white.opacity(0)]),
                             center: CGPoint(x: size.width / 2 - 15, y: y - 5), startRadius: 0, endRadius: 17))
            }
        }
        .frame(width: 180, height: 116)
    }

    /// How much of the white light at the base is left: all of it on a whole drop, none on the last sliver of glass
    /// going into the notch, which otherwise was all light (22/12/2026: a white flash in the last 100 ms).
    nonisolated static func glow(bottom: CGFloat) -> Double { DobraMotion.ease((bottom - 16) / 32) }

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
