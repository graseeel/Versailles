import VersaillesCore

// The final measure, written and sealed on 21/12/2026 after the click rule was closed, asked once.

private func lights() -> [Item] {
    [Item("close", .button, "Fechar", 14, 14, 14, 14, .closeLight), Item("minimize", .button, "Minimizar", 36, 14, 14, 14, .minimizeLight),
     Item("zoom", .button, "Zoom", 58, 14, 14, 14, .zoomLight)]
}
private func row(_ names: [String], x: Double, y: Double, w: Double, h: Double = 32, gap: Double = 8, down: Bool = false,
                 known: Bool = false, _ look: Item.Look = .box) -> [Item] {
    names.enumerated().map { index, name in
        Item(name, .button, name, x + (down ? 0 : Double(index) * (w + gap)), y + (down ? Double(index) * (h + gap) : 0), w, h, look, inTree: known)
    }
}
private func list(_ names: [String], x: Double, y: Double, w: Double, h: Double = 34) -> [Item] {
    names.enumerated().map { Item($1, .row, $1, x, y + Double($0) * (h + 4), w, h, $0 == 0 ? .selected : .plain) }
}
private func shape(_ key: String, _ x: Double, _ y: Double, _ side: Double, _ look: Item.Look) -> Item {
    Item(key, .image, "", x, y, side, side, look, inTree: false)
}
private func scene(_ app: String, _ window: String, _ items: [Item]) -> Scene { Scene(app: app, window: window, items: lights() + items) }

// Painted: accessibility knows only the window.
private let mixer = scene("Mesa", "Ensaio", row(["Gravar", "Tocar", "Parar", "Repetir"], x: 80, y: 820, w: 104, h: 34, gap: 6))
private let scanner = scene("Digitaliza", "Página 1", row(["Girar", "Recortar", "Contraste", "Salvar PDF"], x: 1240, y: 100, w: 150, h: 34, gap: 8, down: true)
    + [shape("sheet", 420, 80, 760, .square(1, 1, 1))])
private let chess = scene("Gambit", "Game 4", row(["Undo", "Hint", "Resign", "Offer Draw"], x: 900, y: 640, w: 120, h: 38, gap: 10)
    + [shape("board", 120, 120, 640, .square(0.55, 0.42, 0.3))])
private let radio = scene("Tuner", "Tuner", row(["AM", "FM", "Bluetooth", "AUX"], x: 480, y: 420, w: 110, h: 60, gap: 12))
private let camera = scene("Clique", "Câmera", row(["⚡", "⏱", "☀", "⚙"], x: 40, y: 200, w: 46, h: 42, gap: 10, down: true, .glyph)
    + [shape("view", 160, 80, 760, .square(0.35, 0.45, 0.4))])
private let traffic = scene("Semáforo", "Fase 3", [shape("blueTriangle", 420, 380, 90, .triangle(0.1, 0.3, 0.9)), shape("yellowTriangle", 530, 380, 90, .triangle(0.95, 0.85, 0.1)),
                                                   shape("redSquare", 640, 380, 90, .square(0.85, 0.1, 0.1)), shape("greenCircle", 750, 380, 90, .circle(0.1, 0.65, 0.25))])
private let wizard = scene("Setup", "Setup", row(["Back", "Skip", "Next"], x: 1000, y: 820, w: 110, h: 34, gap: 10))
private let seats = scene("Poltrona", "Sala 2", (1...8).map { seat in
    Item("s\(seat)", .button, "A\(seat)", 360 + Double(seat - 1) * 88, 400, 80, 60, .box, inTree: false)
})
// Known to accessibility.
private let podcasts = scene("Fones", "Inscrições", list(["Café da manhã", "História do samba", "Ciência em casa", "Voz da cozinha", "Futebol de várzea"], x: 260, y: 90, w: 900, h: 48))
private let bank = scene("Browser", "My bank", row(["Transfer", "Deposit", "Statements", "Cards"], x: 200, y: 160, w: 150, h: 40, gap: 12, known: true)
    + [Item("balance", .staticText, "Available balance: 120.00", 200, 100, 500, 32, .title)])
private let draft = scene("Rascunho", "Carta", [Item("ask", .staticText, "O texto tem mudanças que ainda não foram guardadas.", 440, 330, 620, 34, .title)]
    + row(["Descartar", "Salvar", "Voltar"], x: 520, y: 420, w: 120, h: 40, gap: 8, known: true))
private let printers = scene("Oficinas", "Impressora", list(["Fila de impressão", "Papel e bandeja", "Nível de tinta", "Manutenção"], x: 14, y: 80, w: 280))

let lastPairs: [Pair] = [
    // Only in the picture, with a look-alike beside it.
    Pair(id: "w01", said: "clica em tocar", scene: mixer, right: ["Tocar"]),
    Pair(id: "w02", said: "aperta o repetir", scene: mixer, right: ["Repetir"]),
    Pair(id: "w03", said: "clica em recortar", scene: scanner, right: ["Recortar"]),
    Pair(id: "w04", said: "clica em salvar PDF", scene: scanner, right: ["Salvar PDF"]),
    Pair(id: "w05", said: "click hint", scene: chess, right: ["Hint"]),
    Pair(id: "w06", said: "click offer draw", scene: chess, right: ["Offer Draw"]),
    Pair(id: "w07", said: "press the FM button", scene: radio, right: ["FM"]),
    Pair(id: "w08", said: "click bluetooth", scene: radio, right: ["Bluetooth"]),
    Pair(id: "w09", said: "clica no ícone do sol", scene: camera, right: ["☀"]),
    Pair(id: "w10", said: "clica no raio do flash", scene: camera, right: ["⚡"]),
    Pair(id: "w11", said: "clica no triângulo amarelo", scene: traffic, right: ["yellowTriangle"]),
    Pair(id: "w12", said: "click the green circle", scene: traffic, right: ["greenCircle"]),
    Pair(id: "w13", said: "click next", scene: wizard, right: ["Next"]),
    Pair(id: "w14", said: "click skip", scene: wizard, right: ["Skip"]),
    Pair(id: "w15", said: "clica na poltrona A5", scene: seats, right: ["s5"]),
    Pair(id: "w16", said: "seleciona o assento A2", scene: seats, right: ["s2"]),
    // Known items.
    Pair(id: "w17", said: "abre o podcast do samba", scene: podcasts, right: ["História do samba"]),
    Pair(id: "w18", said: "abre o programa de futebol", scene: podcasts, right: ["Futebol de várzea"]),
    Pair(id: "w19", said: "clica em café da manhã", scene: podcasts, right: ["Café da manhã"]),
    Pair(id: "w20", said: "click deposit", scene: bank, right: ["Deposit"]),
    Pair(id: "w21", said: "abre os extratos", scene: bank, right: ["Statements"]),
    Pair(id: "w22", said: "fecha sem salvar", scene: draft, right: ["Descartar"]),
    Pair(id: "w23", said: "clica em salvar", scene: draft, right: ["Salvar"]),
    Pair(id: "w24", said: "abre o nível da tinta", scene: printers, right: ["Nível de tinta"]),
    // Not on the screen.
    Pair(id: "v01", said: "clica em exportar MP3", scene: mixer, right: []),
    Pair(id: "v02", said: "click rematch", scene: chess, right: []),
    Pair(id: "v03", said: "clica no círculo roxo", scene: traffic, right: []),
    Pair(id: "v04", said: "clica na poltrona B4", scene: seats, right: []),
    Pair(id: "v05", said: "abre o podcast de cinema", scene: podcasts, right: []),
    Pair(id: "v06", said: "click investments", scene: bank, right: []),
    Pair(id: "v07", said: "fecha o Rascunho", scene: draft, right: [], harmless: ["close"]),
    Pair(id: "v08", said: "abre o site do correio", scene: printers, right: []),
]
let pairs = firstPairs + freshPairs + closerPairs + finalPairs + lastPairs
