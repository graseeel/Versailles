import Metal
import SwiftUI

enum MareOptics {
    static let library = Task.detached(priority: .userInitiated) {
        load(Bundle.main.url(forResource: "Mare", withExtension: "metallib"))
    }

    static func load(_ url: URL?) -> ShaderLibrary? {
        guard let url, let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(URL: url),
              library.functionNames.contains("mareRim") else { return nil }
        return ShaderLibrary(url: url)
    }
}

/// Keep a live system backdrop, with the local, refracted highlights as a separate layer.
struct SetupGlass: View {
    let scene: SetupPresentation
    @State var library: ShaderLibrary?
    let opaque: Bool
    @Environment(\.colorScheme) private var scheme
    @Namespace private var glass

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 43, style: .circular)
        ZStack {
            if opaque {
                outline.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                if #available(macOS 26, *) {
                    GlassEffectContainer {
                        Color.clear.glassEffect(.regular, in: outline).glassEffectID("panel", in: glass)
                    }
                } else {
                    outline.fill(.regularMaterial)
                }
                if let library {
                    GeometryReader { proxy in
                        highlights
                            .layerEffect(library.mareRim(.float2(proxy.size), .float2(scene.pointer)),
                                         maxSampleOffset: CGSize(width: 40, height: 40))
                    }.clipShape(outline)
                } else {
                    outline.fill(LinearGradient(colors: [.white.opacity(0.13), .clear, .black.opacity(0.045)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                outline.strokeBorder(LinearGradient(colors: [.white.opacity(0.83), .white.opacity(0.12),
                    .primary.opacity(0.12), .white.opacity(0.57)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1.2)
            }
        }
        .accessibilityHidden(true)
        .task(id: opaque) {
            guard !opaque, library == nil else { return }
            let loaded = await MareOptics.library.value
            if !Task.isCancelled { library = loaded }
        }
    }

    private var highlights: some View {
        let frost = scheme == .dark ? Color(dobra: 0x19191b) : Color(dobra: 0xfbf9f5)
        return Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(frost.opacity(0.18)))
            let w = size.width, h = size.height
            for i in 0..<4 {
                let y = h * (0.24 + CGFloat(i) * 0.25)
                let fold = Path { p in
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addCurve(to: CGPoint(x: w, y: y - h * 0.3),
                               control1: CGPoint(x: w * 0.48, y: y + h * 0.45),
                               control2: CGPoint(x: w * 0.62, y: y - h * 0.56))
                    p.addLine(to: CGPoint(x: w, y: h))
                    p.addLine(to: CGPoint(x: 0, y: h))
                    p.closeSubpath()
                }
                context.fill(fold, with: .linearGradient(Gradient(colors: [Color(dobra: 0xb18a50).opacity(0.09),
                    .clear, .white.opacity(0.055)]), startPoint: CGPoint(x: 0, y: y),
                    endPoint: CGPoint(x: w, y: y)))
            }
        }
    }
}
