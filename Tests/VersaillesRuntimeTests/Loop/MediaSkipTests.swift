import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Pula 10 segundos" ends when the bar has gone that far. A request with something else in it does not end there.
@Suite("A time forward, and whether it is the whole request")
struct MediaSkipTests {
    private static let screen: AccessibilitySnapshot = {
        var bar = ScreenElement(id: ElementID(rawValue: "bar"), role: .slider, rawRole: "AXSlider", label: "Barra de progresso",
                                frame: Rect(x: 0, y: 580, width: 1_000, height: 6))
        (bar.minValue, bar.maxValue, bar.value, bar.valueDescription) = (0, 600, "120", "2 minutos de 10 minutos")
        return AccessibilitySnapshot(app: AppRef(bundleID: "dev.test.browser", name: "Navegador", pid: 50), windowTitle: "Aula", elements: [bar], capturedAt: Date(timeIntervalSince1970: 0))
    }()

    private func skip(_ text: String) -> MediaSkip? {
        MediaSkip(LoopTestFixtures.transcript(text), on: Self.screen, at: .now, playing: true)
    }

    @Test(arguments: ["pula 10 segundos", "volta 10 segundos", "avança 30 segundos"])
    func aloneItIs(text: String) { #expect(skip(text) != nil) }

    @Test(arguments: [
        "pula 10 segundos e pausa", "pula 10 segundos e abre as notas", "pula 10 segundos e depois aumenta o volume",
        "pula 10 segundos, coloca em tela cheia", "avança 30 segundos e clica em inscrever-se", "volta 10 segundos e tira o som",
        "abre as notas e pula 10 segundos", "pausa e volta 10 segundos",
    ])
    func withSomethingElseItIsNot(text: String) { #expect(skip(text) == nil) }
}
