import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// After a spoken yes that does not count, the question says how to answer it.
@Suite("The question on the pill says how to answer it")
@MainActor
struct ConfirmationHintTests {
    private func render(_ hint: String?) throws -> NSBitmapImageRep {
        let signals = PillSignals()
        signals.confirmationHint = hint
        let view = DobraButtons(controls: .confirmation("Enviar para Ana?"), signals: signals, initiallyVisible: true) { _ in }
            .environment(\.pillThemeOverride, .dark)
            .environment(\.pillReduceTransparencyOverride, true)
            .frame(width: 528, height: 36)
            .background(Color.black)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 528, height: 36)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// Lit points of the words, left of the buttons, in the upper and in the lower part.
    private func ink(_ rep: NSBitmapImageRep) -> (upper: Int, lower: Int) {
        let scale = rep.pixelsHigh / 36
        var upper = 0, lower = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<(300 * scale) where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.4 {
                if y < 20 * scale { upper += 1 } else { lower += 1 }
            }
        }
        return (upper, lower)
    }

    @Test func theLineGoesUnderTheQuestion() throws {
        let plain = try render(nil), hinted = try render("Clique no botão ou segure Fn+Control e diga “pode mandar”")
        if let folder = ProcessInfo.processInfo.environment["PILL_IMAGES"] {
            let longest = try render("Clique no botão ou segure Option+Espaço e diga “pode mandar”")
            for (name, rep) in [("sem", plain), ("com", hinted), ("longa", longest)] {
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("dica-\(name).png"))
            }
        }
        #expect(ink(hinted).upper > 0 && ink(hinted).lower > 0, "the question and the line are both there")
        #expect(ink(hinted).upper + ink(hinted).lower > ink(plain).upper + ink(plain).lower)
    }

    @Test func theOverlaysInFrontPassItOn() async {
        final class Base: Overlay, @unchecked Sendable {
            var hints: [String] = []
            func show(state: AgentState, detail: String?) async {}
            func highlight(_ rect: Rect, style: HighlightStyle) async {}
            func showPointerIntent(at point: VersaillesCore.Point) async {}
            func requestConfirmation(_ request: ConfirmationRequest) async -> Bool { false }
            func showConfirmationHint(_ text: String) async { hints.append(text) }
            func hide() async {}
        }
        let base = Base()
        await HeldSpeechOverlay(base: HumanOverlay(base: base), absorb: { _, _ in true }).showConfirmationHint("clique")
        #expect(base.hints == ["clique"])
    }
}
