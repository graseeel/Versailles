import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// The words of the setup over whatever is behind its window. The system's glass draws only on a real screen, so here it
/// is not there at all: what is behind arrives whole, sharper and stronger than any glass lets it through.
@MainActor
enum Backdrop: String, CaseIterable {
    case white, black, photo

    /// A picture full of detail: every tone beside every other.
    static let detail: CGImage = {
        let side = 256
        var state: UInt64 = 42
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                if x % 3 == 0 { state ^= state << 13; state ^= state >> 7; state ^= state << 17 }
                for c in 0..<3 { bytes[(y * side + x) * 4 + c] = UInt8(truncatingIfNeeded: state >> UInt64(8 * c)) }
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }()

    @ViewBuilder func view(_ picture: NSImage? = nil) -> some View {
        switch self {
        case .white: Color.white
        case .black: Color.black
        case .photo:
            if let picture { Image(nsImage: picture).resizable().scaledToFill() }
            else { Image(decorative: Self.detail, scale: 1).resizable(resizingMode: .tile) }
        }
    }
}

struct Pixels {
    let image: NSBitmapImageRep

    /// Relative luminance, as WCAG defines it.
    func luminance(_ x: Int, _ y: Int) -> Double {
        guard let data = image.bitmapData else { return 0 }
        let at = data + y * image.bytesPerRow + x * image.samplesPerPixel
        return Self.linear.withUnsafeBufferPointer { 0.2126 * $0[Int(at[0])] + 0.7152 * $0[Int(at[1])] + 0.0722 * $0[Int(at[2])] }
    }

    private static let linear = (0...255).map { value -> Double in
        let c = Double(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
}

@Suite("Setup: words over the glass", .serialized, .timeLimit(.minutes(5))) @MainActor
struct SetupContrastTests {
    /// Solid patches in the colours of the words, beside the bare glass: letters are thin, and their edges are not the colour.
    @Test(arguments: Backdrop.allCases, [ColorScheme.light, .dark])
    func smallTextAndTitlesStandOut(backdrop: Backdrop, scheme: ColorScheme) throws {
        let size = CGSize(width: 864, height: 554), step: CGFloat = 8
        let kinds: [(String, AnyShapeStyle, Double)] = [
            ("small text", AnyShapeStyle(Color.setupSecondary), 4.5), ("links", AnyShapeStyle(Color.setupAccent), 4.5),
            ("errors", AnyShapeStyle(Color.setupError), 4.5), ("title", AnyShapeStyle(Color.primary), 3),
        ]
        for (name, style, least) in kinds {
            let view = ZStack {
                backdrop.view()
                SetupLight(scene: SetupPresentation(), library: nil, outline: RoundedRectangle(cornerRadius: 43, style: .circular))
                Canvas { context, size in
                    // Every other square is the colour of the words, over all of the page where words go.
                    for row in 0..<Int(size.height / step) {
                        for column in 0..<Int(size.width / step) where (row + column).isMultiple(of: 2) {
                            let square = CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step, width: step, height: step)
                            if square.minX >= 24, square.maxX <= size.width - 24, square.minY >= 24, square.maxY <= size.height - 24 {
                                context.fill(Path(square), with: .style(style))
                            }
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let pixels = Pixels(image: try draw(host, size: size, scale: 1))
            var worst = Double.infinity
            for row in 4..<Int(size.height / step) - 4 {
                var left: Double?
                for column in 4..<Int(size.width / step) - 5 {
                    // The mean light of each square: a letter is read against what surrounds it, not against one dot.
                    func mean(_ column: Int) -> Double {
                        var sum = 0.0
                        for y in 1..<7 { for x in 1..<7 { sum += pixels.luminance(column * 8 + x, row * 8 + y) } }
                        return sum / 36
                    }
                    // The square on the right is the one on the left of the next pair.
                    let right = mean(column + 1)
                    worst = min(worst, Pixels.contrast(left ?? mean(column), right))
                    left = right
                }
            }
            print("CONTRASTE fundo=\(backdrop.rawValue) modo=\(scheme == .dark ? "escuro" : "claro") \(name)=\(String(format: "%.2f", worst))")
            #expect(worst >= least, "\(name) over \(backdrop.rawValue), \(scheme)")
        }
    }

    /// The words themselves, as the page draws them: a colour that no text uses proves nothing.
    @Test(arguments: Backdrop.allCases, [ColorScheme.light, .dark])
    func theSmallWordsOfThePagesAreWritten(backdrop: Backdrop, scheme: ColorScheme) throws {
        let size = CGSize(width: 864, height: 554)
        let screen = PermissionItemState(permission: .screenRecording, status: .granted, title: "", reason: "", panelName: "",
                                         openSettingsLabel: "", isRequired: false)
        let rows: [AnyView] = [AnyView(FailureLogSetupRow()), AnyView(BrowserHistorySetupRow()),
                               AnyView(PermissionHelpText(item: screen, asked: false, onboarding: true))]
        let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
            backdrop.view().blur(radius: 9, opaque: true)
            SetupLight(scene: SetupPresentation(), library: nil, outline: RoundedRectangle(cornerRadius: 43, style: .circular))
            ForEach(rows.indices, id: \.self) { index in
                rows[index].frame(width: 420, height: 60, alignment: .bottomLeading).offset(x: 48, y: 60 + CGFloat(index) * 100)
            }
        }.frame(width: size.width, height: size.height).environment(\.colorScheme, scheme))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let pixels = Pixels(image: try Self.draw(host, size: size, scale: 2))
        for index in rows.indices {
            // The last line of each row, letter by letter: the strongest dots against what is behind them.
            let bottom = (120 + index * 100) * 2
            var light: [Double] = []
            for y in bottom - 26..<bottom { for x in 96..<420 { light.append(pixels.luminance(x, y)) } }
            light.sort()
            let ground = light[light.count / 2], dark = light[light.count / 300], bright = light[light.count - 1 - light.count / 300]
            let found = max(Pixels.contrast(ground, dark), Pixels.contrast(ground, bright))
            print("CONTRASTE letras fundo=\(backdrop.rawValue) modo=\(scheme == .dark ? "escuro" : "claro") linha=\(index) \(String(format: "%.2f", found))")
            #expect(found >= 4.5, "row \(index) over \(backdrop.rawValue), \(scheme)")
        }
    }

    private func draw(_ host: NSView, size: CGSize, scale: Int) throws -> NSBitmapImageRep { try Self.draw(host, size: size, scale: scale) }

    static func draw(_ host: NSView, size: CGSize, scale: Int) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        image.size = size
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }
}

/// The pages of the setup over the three backgrounds. Only when images are asked for.
@Suite("Setup over the glass: images", .serialized, .timeLimit(.minutes(4)),
       .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_GLASS_SNAPSHOTS"] != nil))
@MainActor
struct SetupGlassGalleryTests {
    @Test func everyPage() async throws {
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: environment["VERSAILLES_GLASS_SNAPSHOTS"] ?? "/")
        let tag = environment["VERSAILLES_GLASS_TAG"].map { $0 + "-" } ?? ""
        let picture = environment["VERSAILLES_GLASS_PICTURE"].flatMap { NSImage(contentsOfFile: $0) }
        let library = MareOptics.load(environment["VERSAILLES_GLASS_LIBRARY"].map { URL(fileURLWithPath: $0) })
        let language = appText("pt", "en")
        let pages = (environment["VERSAILLES_GLASS_PAGES"] ?? "permissoes,teste").split(separator: ",").map(String.init)
        for page in pages {
            let setup = try SpokenTestTests.Setup()
            defer { setup.clean() }
            let model = setup.model, scene = SetupPresentation()
            scene.visible = true
            scene.glassVisible = false
            scene.demoShown = { model.demoPageChanged(shown: $0) }
            switch page {
            case "boas-vindas": await model.load()
            case "permissoes": await model.load(); try await model.next()
            case "voz": await model.load(); try await model.next(); try await model.next()
            case "provedores":
                await model.load(); try await model.next(); try await model.next()
                try await model.choose(.appleSpeech); try await model.next()
            default:
                try await setup.reachTest(shortcut: appText("Option+V", "Ctrl+Opt+Space"))
                scene.showingDemo = page == "teste"
                await waitWhile(every: .milliseconds(2)) { model.spokenTest.isOn && model.spokenTest.phase == .preparing }
            }
            var windows: [(String, NSView, NSWindow, CGSize)] = []
            for wide in [true, false] {
                let size = CGSize(width: wide ? 864 : 720, height: 554)
                for scheme in [ColorScheme.light, .dark] {
                    for backdrop in Backdrop.allCases {
                        let host = NSHostingView(rootView: ZStack {
                            // The glass blurs what is behind it: so does this.
                            backdrop.view(picture).frame(width: size.width, height: size.height).blur(radius: 9, opaque: true)
                            SetupLight(scene: scene, library: library, outline: RoundedRectangle(cornerRadius: 43, style: .circular))
                            ShellView(model: model, onboarding: true, scene: scene, close: {})
                        }.frame(width: size.width, height: size.height).clipped().environment(\.colorScheme, scheme))
                        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                                              backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                        window.contentView = host
                        window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
                        window.orderFrontRegardless()
                        let ground = ["white": "branco", "black": "preto", "photo": "foto"][backdrop.rawValue] ?? ""
                        windows.append(("\(tag)\(page)-\(language)-\(scheme == .dark ? "escuro" : "claro")-\(ground)\(wide ? "" : "-estreita")",
                                        host, window, size))
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(900))
            for (name, host, window, size) in windows {
                let image = try SetupContrastTests.draw(host, size: size, scale: 2)
                try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }
}
