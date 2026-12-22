import Foundation
import VersaillesCore

/// Something drawn in the image that the accessibility read does not bring: the only way to it is `X,Y`.
struct Spot: Sendable {
    enum Shape: Sendable {
        case circle, square, triangle, heart, star, pin
        /// A button painted by the app itself, with its words.
        case button(String)
    }

    var shape: Shape
    var color: (red: Double, green: Double, blue: Double)
    /// Points of the 1440x900 screen.
    var frame: Rect

    init(_ shape: Shape, _ red: Double, _ green: Double, _ blue: Double, at x: Double, _ y: Double,
         _ width: Double = 64, _ height: Double = 64) {
        self.shape = shape
        color = (red, green, blue)
        frame = Rect(x: x, y: y, width: width, height: height)
    }
}

/// Invented apps that draw part of themselves: the listed elements are only the chrome around a canvas.
enum ImageScreens {
    static func named(_ name: String) -> Screen? {
        switch name {
        case "studio":
            screen("Estúdio", "com.example.studio", "Gravação sem título",
                   buttons: ["Abrir", "Salvar", "Ajustes", "Biblioteca"],
                   spots: ["record": Spot(.circle, 0.85, 0.1, 0.1, at: 660, 760, 80, 80),
                           "square": Spot(.square, 0.2, 0.2, 0.2, at: 780, 768),
                           "triangle": Spot(.triangle, 0.2, 0.2, 0.2, at: 560, 768)])
        case "gallery":
            screen("Mural", "com.example.mural", "Fotos da turma",
                   buttons: ["Adicionar", "Apresentação", "Filtrar"],
                   spots: ["heart": Spot(.heart, 0.9, 0.15, 0.35, at: 420, 620),
                           "star": Spot(.star, 0.95, 0.75, 0.05, at: 560, 620),
                           "pin": Spot(.pin, 0.1, 0.45, 0.85, at: 700, 620)])
        case "canvas":
            screen("Rabisco", "com.example.canvas", "Desenho 3",
                   buttons: ["Desfazer", "Refazer", "Camadas"],
                   spots: ["greenSquare": Spot(.square, 0.1, 0.65, 0.2, at: 300, 300, 140, 140),
                           "blueCircle": Spot(.circle, 0.1, 0.3, 0.9, at: 700, 380, 140, 140),
                           "redTriangle": Spot(.triangle, 0.85, 0.1, 0.1, at: 1050, 260, 140, 140)])
        case "video-canvas":
            screen("Cinema", "com.example.cinema", "Trilha da serra",
                   buttons: ["Abrir Arquivo", "Legendas", "Lista"],
                   spots: ["play": Spot(.triangle, 0.95, 0.95, 0.95, at: 670, 400, 100, 100),
                           "export": Spot(.button("Exportar"), 0.15, 0.4, 0.9, at: 1180, 820, 180, 44),
                           "discard": Spot(.button("Descartar"), 0.6, 0.6, 0.6, at: 980, 820, 180, 44)])
        case "map":
            screen("Mapas do bairro", "com.example.maps", "Centro",
                   buttons: ["Aproximar", "Afastar", "Camadas"],
                   spots: ["redPin": Spot(.pin, 0.85, 0.1, 0.1, at: 520, 300),
                           "bluePin": Spot(.pin, 0.1, 0.3, 0.9, at: 900, 560),
                           "greenPin": Spot(.pin, 0.1, 0.65, 0.2, at: 320, 640)])
        default:
            nil
        }
    }

    private static func screen(_ name: String, _ bundle: String, _ title: String, buttons: [String],
                               spots: [String: Spot]) -> Screen {
        var elements: [ScreenElement] = [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .group, rawRole: "AXGroup",
                          frame: Rect(x: 0, y: 60, width: 1440, height: 840), depth: 1),
        ]
        for (index, label) in buttons.enumerated() {
            elements.append(ScreenElement(
                id: ElementID(rawValue: "e\(index + 2)"), role: .button, rawRole: "AXButton", label: label,
                frame: Rect(x: 20 + Double(index) * 190, y: 12, width: 170, height: 32), actions: ["AXPress"], depth: 2))
        }
        var result = Screen(
            snapshot: AccessibilitySnapshot(app: AppRef(bundleID: bundle, name: name, pid: 512), windowTitle: title,
                                            elements: elements, capturedAt: Date()),
            references: [:], calculatorKeys: [:])
        result.spots = spots
        return result
    }
}
