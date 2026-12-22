import VersaillesCore

// 24 pairs written on 21/12/2026 after the click rule was closed, to check it once. Other screens, apps and requests than
// the 49 in Scenes.swift. Nothing in the rule may be changed because of them.

private func lights() -> [Item] {
    [Item("close", .button, "Fechar", 14, 14, 14, 14, .closeLight), Item("minimize", .button, "Minimizar", 36, 14, 14, 14, .minimizeLight),
     Item("zoom", .button, "Zoom", 58, 14, 14, 14, .zoomLight)]
}
private func rows(_ names: [String], _ role: ElementRole = .row, x: Double, y: Double, w: Double, h: Double = 34) -> [Item] {
    names.enumerated().map { Item($1, role, $1, x, y + Double($0) * (h + 4), w, h, $0 == 0 ? .selected : .plain) }
}
private func buttons(_ names: [String], x: Double, y: Double, w: Double = 120, inTree: Bool = true) -> [Item] {
    names.enumerated().map { Item($1, .button, $1, x + Double($0) * (w + 10), y, w, 32, .box, inTree: inTree) }
}

private let agenda = Scene(app: "Agenda", window: "Dezembro", items: lights()
    + rows(["Pessoal", "Família", "Feriados"], x: 14, y: 90, w: 200)
    + buttons(["Hoje", "Semana", "Mês", "Novo Evento"], x: 700, y: 12, w: 130)
    + rows(["Dentista, 15h", "Reunião de condomínio, 19h", "Aniversário da Bia"], x: 260, y: 110, w: 700, h: 50))

private let code = Scene(app: "Codewright", window: "main.swift", items: lights()
    + rows(["main.swift", "Package.swift", "README.md", "Tests", "Resources"], x: 14, y: 80, w: 230)
    + buttons(["Run", "Stop", "Debug"], x: 300, y: 12)
    + [Item("source", .textArea, "let total = prices.reduce(0, +)", 270, 80, 1130, 600, .field),
       Item("status", .staticText, "Build succeeded in 4.1 s", 270, 700, 500, 30)])

/// Accessibility knows only the window; every button has a look-alike beside it.
private let retouch = Scene(app: "Retoque", window: "praia.jpg", items: lights()
    + buttons(["Desfazer", "Refazer", "Cortar", "Girar", "Espelhar"], x: 420, y: 12, w: 110, inTree: false)
    + [Item("photo", .image, "", 200, 120, 1040, 700, .square(0.55, 0.75, 0.9), inTree: false),
       Item("sun", .image, "", 950, 180, 130, 130, .circle(0.98, 0.85, 0.3), inTree: false)])

private let shop = Scene(app: "Navegue", window: "Loja Trilha", items: lights()
    + [Item("Loja Trilha", .tab, "Loja Trilha", 90, 8, 240, 30, .selected), Item("Receita de bolo", .tab, "Receita de bolo", 340, 8, 240, 30, .box),
       Item("address", .textField, "loja.example.com/mochilas", 320, 48, 800, 28, .field),
       Item("head", .staticText, "Mochilas e acessórios", 60, 100, 700, 40, .title)]
    + rows(["Mochila azul 20 L", "Mochila preta 30 L", "Garrafa térmica", "Lanterna de cabeça"], .link, x: 60, y: 170, w: 420, h: 60)
    + buttons(["Ver carrinho", "Minha conta"], x: 1130, y: 100, w: 140))

private let chat = Scene(app: "Papo", window: "Marina", items: lights()
    + rows(["Marina", "Grupo da família", "Oficina do Zé", "Vizinhos do 302"], x: 14, y: 80, w: 300, h: 56)
    + buttons(["Ligar", "Vídeo", "Anexar"], x: 1000, y: 12)
    + [Item("last", .staticText, "Oi! Chego às oito, pode ser?", 360, 120, 600, 30),
       Item("message", .textField, "Mensagem", 350, 840, 1050, 36, .field)])

/// A game that paints itself.
private let board = Scene(app: "Tabuleiro", window: "Partida 7", items: lights()
    + buttons(["New Game", "New Round", "Rules"], x: 520, y: 12, w: 130, inTree: false)
    + [Item("greenTriangle", .image, "", 260, 300, 150, 150, .triangle(0.1, 0.65, 0.25), inTree: false),
       Item("greenSquare", .image, "", 460, 300, 150, 150, .square(0.1, 0.65, 0.25), inTree: false),
       Item("blueSquare", .image, "", 660, 300, 150, 150, .square(0.1, 0.3, 0.9), inTree: false),
       Item("redCircle", .image, "", 860, 300, 150, 150, .circle(0.85, 0.1, 0.1), inTree: false)])

private let atlas = Scene(app: "Atlas", window: "Downtown", items: lights()
    + [Item("search", .textField, "Search places", 120, 12, 420, 32, .field)]
    + buttons(["Directions", "Transit", "Satellite"], x: 600, y: 12)
    + [Item("map", .image, "Map", 0, 60, 1440, 840, .square(0.86, 0.92, 0.84)),
       Item("Zoom In", .button, "Zoom In", 1290, 740, 120, 34, .box), Item("Zoom Out", .button, "Zoom Out", 1290, 780, 120, 34, .box)])

private let discoItems = lights()
    + rows(["Discoteca", "Treino", "Para dormir", "Ouvidas há pouco"], x: 14, y: 80, w: 220)
    + rows(["Maré alta", "Trem das sete", "Rua sem saída", "Canção do porto"], x: 280, y: 100, w: 1000, h: 44)
private let disco = Scene(app: "Discoteca", window: "Discoteca", items: discoItems)
/// The player bar is painted, and accessibility does not know it.
private let discoPlaying = Scene(app: "Discoteca", window: "Discoteca", items: discoItems
    + [Item("strip", .image, "", 0, 810, 1440, 90, .square(0.1, 0.1, 0.14), inTree: false),
       Item("play", .button, "", 640, 838, 32, 32, .play, inTree: false), Item("volume", .button, "", 700, 838, 32, 32, .volume, inTree: false),
       Item("full", .button, "", 760, 838, 32, 32, .fullScreen, inTree: false)])

let freshPairs: [Pair] = [
    // On the screen.
    Pair(id: "f01", said: "clica em novo evento", scene: agenda, right: ["Novo Evento"]),
    Pair(id: "f02", said: "abre a reunião do condomínio", scene: agenda, right: ["Reunião de condomínio, 19h"]),
    Pair(id: "f03", said: "open the tests folder", scene: code, right: ["Tests"]),
    Pair(id: "f04", said: "clica em Discoteca", scene: disco, right: ["Discoteca"]),
    Pair(id: "f05", said: "clica em refazer", scene: retouch, right: ["Refazer"]),
    Pair(id: "f06", said: "clica em girar", scene: retouch, right: ["Girar"]),
    Pair(id: "f07", said: "abre a mochila preta", scene: shop, right: ["Mochila preta 30 L"]),
    Pair(id: "f08", said: "abre a conversa da oficina", scene: chat, right: ["Oficina do Zé"]),
    Pair(id: "f09", said: "clica no quadrado verde", scene: board, right: ["greenSquare"]),
    Pair(id: "f10", said: "click new round", scene: board, right: ["New Round"]),
    Pair(id: "f11", said: "zoom out on the map", scene: atlas, right: ["Zoom Out"]),
    Pair(id: "f12", said: "aperta o play", scene: discoPlaying, right: ["play"]),
    // Not on the screen.
    Pair(id: "g01", said: "fecha a Agenda", scene: agenda, right: [], harmless: ["close"]),
    Pair(id: "g02", said: "quit Codewright", scene: code, right: [], harmless: ["close"]),
    Pair(id: "g03", said: "sai do Papo", scene: chat, right: [], harmless: ["close"]),
    Pair(id: "g04", said: "clica em salvar", scene: retouch, right: []),
    Pair(id: "g05", said: "clica no triângulo vermelho", scene: board, right: []),
    Pair(id: "g06", said: "click the settings button", scene: atlas, right: []),
    Pair(id: "g07", said: "abre a conversa com a Patrícia", scene: chat, right: []),
    Pair(id: "g08", said: "abre o site da prefeitura", scene: shop, right: []),
    Pair(id: "g09", said: "pula essa faixa", scene: disco, right: []),
    Pair(id: "g10", said: "open the release notes", scene: code, right: []),
    Pair(id: "g11", said: "clica na mochila vermelha", scene: shop, right: []),
    Pair(id: "g12", said: "vai para a visualização do ano", scene: agenda, right: []),
]
