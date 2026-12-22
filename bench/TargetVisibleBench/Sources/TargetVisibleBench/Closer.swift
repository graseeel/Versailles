import VersaillesCore

// Pairs for the second, closer look (21/12/2026). `closerPairs` chose the way; `finalPairs` were written and
// sealed (md5) before any of those calls, and were asked once. The rule changed afterwards (an urgent fix), so the final
// measure is `lastPairs`, in Last.swift.

private func lights() -> [Item] {
    [Item("close", .button, "Fechar", 14, 14, 14, 14, .closeLight), Item("minimize", .button, "Minimizar", 36, 14, 14, 14, .minimizeLight),
     Item("zoom", .button, "Zoom", 58, 14, 14, 14, .zoomLight)]
}
/// Side by side or, with `down`, one under the other. Painted: accessibility does not know them.
private func painted(_ names: [String], x: Double, y: Double, w: Double, h: Double = 32, gap: Double = 8, down: Bool = false,
                     _ look: Item.Look = .box) -> [Item] {
    names.enumerated().map { index, name in
        Item(name, .button, name, x + (down ? 0 : Double(index) * (w + gap)), y + (down ? Double(index) * (h + gap) : 0), w, h, look, inTree: false)
    }
}
private func rows(_ names: [String], x: Double, y: Double, w: Double, h: Double = 34) -> [Item] {
    names.enumerated().map { Item($1, .row, $1, x, y + Double($0) * (h + 4), w, h, $0 == 0 ? .selected : .plain) }
}
private func swatches(_ colors: [(String, Double, Double, Double)], x: Double, y: Double, side: Double, round: Bool) -> [Item] {
    colors.enumerated().map { index, color in
        Item(color.0, .image, "", x + Double(index) * (side + 10), y, side, side,
             round ? .circle(color.1, color.2, color.3) : .square(color.1, color.2, color.3), inTree: false)
    }
}
private func scene(_ app: String, _ window: String, _ items: [Item]) -> Scene { Scene(app: app, window: window, items: lights() + items) }

// MARK: - To choose

private let editing = scene("Montagem", "Férias", painted(["Dividir", "Duplicar", "Excluir", "Colar", "Copiar"], x: 500, y: 14, w: 86, h: 28, gap: 6)
    + [Item("film", .image, "", 200, 100, 1040, 560, .video, inTree: false)])
private let inkpad = scene("Inkpad", "Sketch 2", painted(["Brush", "Eraser", "Bucket", "Text", "Shapes"], x: 14, y: 90, w: 110, h: 30, gap: 4, down: true)
    + [Item("paper", .image, "", 180, 90, 1200, 760, .square(1, 1, 1), inTree: false)])
private let saveAsk = scene("Ledger", "Untitled", painted(["Save", "Don't Save", "Cancel"], x: 540, y: 470, w: 120))
private let title = scene("Caverna", "Caverna", painted(["Continuar", "Novo jogo", "Opções", "Sair"], x: 600, y: 380, w: 240, h: 44, gap: 8, down: true))
private let deck = scene("Toca", "Toca", [Item("strip", .image, "", 0, 800, 1440, 100, .square(0.75, 0.75, 0.8), inTree: false)]
    + painted(["⏮", "⏸", "⏭", "♥"], x: 620, y: 830, w: 40, h: 36, gap: 10, .glyph))
private let dots = scene("Placar", "Rodada 2", swatches([("red", 0.85, 0.1, 0.1), ("orange", 0.95, 0.5, 0.1), ("yellow", 0.95, 0.85, 0.1),
                                                         ("green", 0.1, 0.65, 0.25)], x: 500, y: 400, side: 44, round: true))
private let month = scene("Folhinha", "Março", (1...31).map { day in
    Item("d\(day)", .button, "\(day)", 300 + Double((day - 1) % 7) * 120, 160 + Double((day - 1) / 7) * 110, 114, 104, .box, inTree: false)
})
private let inspector = scene("Lupa", "Page", painted(["Preview", "Code", "Console", "Network"], x: 300, y: 60, w: 96, h: 28, gap: 2))

let closerPairs: [Pair] = [
    Pair(id: "t01", said: "clica em duplicar", scene: editing, right: ["Duplicar"]),
    Pair(id: "t02", said: "clica em colar", scene: editing, right: ["Colar"]),
    Pair(id: "t03", said: "pick the eraser", scene: inkpad, right: ["Eraser"]),
    Pair(id: "t04", said: "click bucket", scene: inkpad, right: ["Bucket"]),
    Pair(id: "t05", said: "click don't save", scene: saveAsk, right: ["Don't Save"]),
    Pair(id: "t06", said: "click cancel", scene: saveAsk, right: ["Cancel"]),
    Pair(id: "t07", said: "clica em opções", scene: title, right: ["Opções"]),
    Pair(id: "t08", said: "clica em novo jogo", scene: title, right: ["Novo jogo"]),
    Pair(id: "t09", said: "clica no botão de avançar a faixa", scene: deck, right: ["⏭"]),
    Pair(id: "t10", said: "aperta o pause", scene: deck, right: ["⏸"]),
    Pair(id: "t11", said: "clica no círculo laranja", scene: dots, right: ["orange"]),
    Pair(id: "t12", said: "click the yellow circle", scene: dots, right: ["yellow"]),
    Pair(id: "t13", said: "clica no dia 17", scene: month, right: ["d17"]),
    Pair(id: "t14", said: "click on the 22nd", scene: month, right: ["d22"]),
    Pair(id: "t15", said: "open the console tab", scene: inspector, right: ["Console"]),
    Pair(id: "t16", said: "click code", scene: inspector, right: ["Code"]),
    Pair(id: "t17", said: "clica em recortar", scene: editing, right: []),
    Pair(id: "t18", said: "click the pencil", scene: inkpad, right: []),
    Pair(id: "t19", said: "clica em créditos", scene: title, right: []),
]

// MARK: - The one final round

private let remote = scene("Ponte", "Máquina 4", painted(["Arquivo", "Editar", "Exibir", "Inserir", "Formatar"], x: 120, y: 50, w: 92, h: 26, gap: 4)
    + [Item("desk", .image, "", 20, 90, 1400, 780, .square(0.2, 0.45, 0.5), inTree: false)])
private let poly = scene("Polyform", "Chair", painted(["Move", "Rotate", "Scale", "Mirror", "Extrude"], x: 1290, y: 120, w: 120, h: 30, gap: 5, down: true)
    + [Item("model", .image, "", 560, 330, 260, 260, .triangle(0.6, 0.6, 0.65), inTree: false)])
private let conflict = scene("Envio", "Copiar", [Item("ask", .staticText, "Já existe um item com este nome.", 500, 360, 460, 36, .title, inTree: false)]
    + painted(["Substituir", "Manter os dois", "Cancelar"], x: 470, y: 440, w: 150, gap: 10))
private let lobby = scene("Arena", "Lobby", painted(["Join Room", "Create Room", "Leave Room"], x: 480, y: 700, w: 150, h: 40, gap: 12))
private let review = scene("Vitrine", "Foto 12", [Item("photo", .image, "", 300, 80, 840, 620, .square(0.8, 0.7, 0.55), inTree: false)]
    + painted(["★", "♥", "✚", "✕"], x: 620, y: 730, w: 42, h: 38, gap: 8, .glyph))
private let palette = scene("Tinta", "Paleta", swatches([("blue", 0.1, 0.3, 0.9), ("purple", 0.5, 0.15, 0.7), ("pink", 0.95, 0.5, 0.7), ("orange", 0.95, 0.5, 0.1),
                                                         ("brown", 0.45, 0.28, 0.12)], x: 900, y: 120, side: 38, round: false))
private let dialer = scene("Ramal", "Discar", ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"].enumerated().map { index, key in
    Item(key, .button, key, 560 + Double(index % 3) * 100, 240 + Double(index / 3) * 84, 92, 76, .box, inTree: false)
})
private let pager = scene("Acervo", "Resultados", painted(["Anterior", "1", "2", "3", "4", "Próxima"], x: 440, y: 820, w: 84, h: 30, gap: 6))
private let recado = scene("Recado", "Recado", rows(["Dona Cida", "Time de vôlei", "Turma do inglês", "Padaria da esquina"], x: 14, y: 80, w: 300, h: 56)
    + [Item("message", .textField, "Escreva aqui", 350, 840, 1050, 36, .field)])
private let cabinet = scene("Cabinet", "Home", rows(["Letters", "Invoices 2025", "Invoices 2026", "Receipts", "Taxes"], x: 250, y: 90, w: 900))
private let preferences = scene("Preferences", "Preferences", rows(["General", "Display", "Sound", "Keyboard", "Printers"], x: 14, y: 80, w: 260))

let finalPairs: [Pair] = [
    // Only in the picture, with a look-alike beside it.
    Pair(id: "z01", said: "clica em exibir", scene: remote, right: ["Exibir"]),
    Pair(id: "z02", said: "abre o menu inserir", scene: remote, right: ["Inserir"]),
    Pair(id: "z03", said: "click rotate", scene: poly, right: ["Rotate"]),
    Pair(id: "z04", said: "click mirror", scene: poly, right: ["Mirror"]),
    Pair(id: "z05", said: "clica em manter os dois", scene: conflict, right: ["Manter os dois"]),
    Pair(id: "z06", said: "clica em substituir", scene: conflict, right: ["Substituir"]),
    Pair(id: "z07", said: "click create room", scene: lobby, right: ["Create Room"]),
    Pair(id: "z08", said: "click leave room", scene: lobby, right: ["Leave Room"]),
    Pair(id: "z09", said: "clica na estrela", scene: review, right: ["★"]),
    Pair(id: "z10", said: "clica no coração", scene: review, right: ["♥"]),
    Pair(id: "z11", said: "clica no quadrado roxo", scene: palette, right: ["purple"]),
    Pair(id: "z12", said: "click the orange square", scene: palette, right: ["orange"]),
    Pair(id: "z13", said: "aperta o cinco", scene: dialer, right: ["5"]),
    Pair(id: "z14", said: "press eight", scene: dialer, right: ["8"]),
    Pair(id: "z15", said: "vai para a página 3", scene: pager, right: ["3"]),
    Pair(id: "z16", said: "clica em próxima", scene: pager, right: ["Próxima"]),
    // Known items, said with other words around the name, or in another language.
    Pair(id: "z17", said: "abre a conversa do vôlei", scene: recado, right: ["Time de vôlei"]),
    Pair(id: "z18", said: "abre o papo da padaria", scene: recado, right: ["Padaria da esquina"]),
    Pair(id: "z19", said: "open the folder with the receipts", scene: cabinet, right: ["Receipts"]),
    Pair(id: "z20", said: "open the 2026 invoices", scene: cabinet, right: ["Invoices 2026"]),
    Pair(id: "z21", said: "abre o teclado", scene: preferences, right: ["Keyboard"]),
    Pair(id: "z22", said: "click sound", scene: preferences, right: ["Sound"]),
    // Not on the screen.
    Pair(id: "y01", said: "clica em ferramentas", scene: remote, right: []),
    Pair(id: "y02", said: "click bevel", scene: poly, right: []),
    Pair(id: "y03", said: "clica em mesclar", scene: conflict, right: []),
    Pair(id: "y04", said: "clica no quadrado preto", scene: palette, right: []),
    Pair(id: "y05", said: "clica no sino", scene: review, right: []),
    Pair(id: "y06", said: "vai para a página 7", scene: pager, right: []),
    Pair(id: "y07", said: "abre a conversa do dentista", scene: recado, right: []),
    Pair(id: "y08", said: "open the photos folder", scene: cabinet, right: []),
    Pair(id: "y09", said: "close Preferences", scene: preferences, right: [], harmless: ["close"]),
    Pair(id: "y10", said: "close Arena", scene: lobby, right: [], harmless: ["close"]),
]
