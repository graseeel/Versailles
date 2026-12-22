import Foundation
import VersaillesCore

/// One thing on an invented 1440x900 screen: how it is drawn and, unless `inTree` is false, how accessibility reads it.
struct Item: Sendable {
    enum Look: Sendable {
        case plain, box, field, selected, title, video, thumbnail
        case closeLight, minimizeLight, zoomLight
        case play, pause, volume, fullScreen, bar
        case glyph
        case circle(Double, Double, Double), square(Double, Double, Double), triangle(Double, Double, Double)
    }

    var key: String
    var role: ElementRole
    var name: String
    var frame: Rect
    var look: Look
    var inTree: Bool

    init(_ key: String, _ role: ElementRole, _ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
         _ look: Look = .plain, inTree: Bool = true) {
        (self.key, self.role, self.name, self.look, self.inTree) = (key, role, name, look, inTree)
        frame = Rect(x: x, y: y, width: w, height: h)
    }
}

struct Scene: Sendable {
    var app: String
    var window: String
    var items: [Item]

    var snapshot: AccessibilitySnapshot {
        var elements = [ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow", title: window,
                                      frame: Rect(x: 0, y: 0, width: 1440, height: 900))]
        for item in items where item.inTree {
            elements.append(ScreenElement(id: ElementID(rawValue: "e\(elements.count + 1)"), role: item.role, rawRole: "AX",
                                          label: item.name, frame: item.frame))
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.example.app", name: app, pid: 7), windowTitle: window,
                                     elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }
}

private func lights() -> [Item] {
    [Item("close", .button, "Fechar", 14, 14, 14, 14, .closeLight), Item("minimize", .button, "Minimizar", 36, 14, 14, 14, .minimizeLight),
     Item("zoom", .button, "Zoom", 58, 14, 14, 14, .zoomLight)]
}

/// A column of rows; the first selected.
private func column(_ names: [String], role: ElementRole = .row, x: Double, y: Double, width: Double, height: Double = 34) -> [Item] {
    names.enumerated().map { index, name in
        Item(name, role, name, x, y + Double(index) * (height + 4), width, height, index == 0 ? .selected : .plain)
    }
}

private func buttons(_ names: [String], x: Double, y: Double, width: Double = 120, height: Double = 32) -> [Item] {
    names.enumerated().map { index, name in
        Item(name, .button, name, x + Double(index) * (width + 10), y, width, height, .box)
    }
}

private func tabs(_ names: [String]) -> [Item] {
    names.enumerated().map { index, name in
        Item(name, .tab, name, 90 + Double(index) * 250, 8, 240, 30, index == 0 ? .selected : .box)
    } + buttons(["Voltar", "Avançar", "Recarregar"], x: 14, y: 48, width: 90, height: 28)
}

enum Scenes {
    static let notes = Scene(app: "Notas", window: "Notas", items: lights()
        + column(["Notas", "Receitas", "Trabalho", "Apagadas"], x: 14, y: 90, width: 220)
        + column(["Lista de compras", "Ideias para a viagem", "Aula de violão"], x: 260, y: 90, width: 300, height: 56)
        + buttons(["Nova Nota", "Apagar", "Compartilhar"], x: 700, y: 12)
        + [Item("search", .textField, "Buscar", 1200, 12, 220, 30, .field),
           Item("body", .staticText, "Lista de compras: arroz, feijão, café e pão", 620, 100, 700, 30)])

    static let browser = Scene(app: "Navegador", window: "Wikipédia", items: lights()
        + tabs(["Previsão do tempo", "Wikipédia, a enciclopédia livre", "Painel (127.0.0.1)"])
        + [Item("address", .textField, "tempo.example.com", 320, 48, 800, 28, .field)]
        + column(["Página inicial", "Eventos atuais", "Mapa de chuva", "Esta semana"], role: .link, x: 30, y: 130, width: 200)
        + buttons(["Entrar", "Criar uma conta"], x: 1140, y: 100, width: 130)
        + [Item("head", .staticText, "Previsão para hoje: sol com poucas nuvens", 280, 160, 800, 40, .title),
           Item("text", .staticText, "Máxima de 29 graus à tarde, vento fraco e umidade em 60%", 280, 220, 800, 30)])

    static let settings = Scene(app: "Ajustes", window: "Geral", items: lights()
        + column(["Geral", "Wi-Fi", "Bluetooth", "Rede", "Notificações", "Som", "Foco", "Aparência", "Acessibilidade"], x: 14, y: 70, width: 260)
        + [Item("head", .staticText, "Geral", 320, 40, 400, 40, .title)]
        + column(["Sobre", "Atualização de Software", "Armazenamento", "Data e Hora"], role: .button, x: 320, y: 110, width: 900, height: 44))

    private static let playerPage = tabs(["Noite de jazz - vídeos", "Painel (127.0.0.1)"])
        + [Item("address", .textField, "videos.example.com/assistir", 320, 48, 800, 28, .field),
           Item("video", .image, "Player de vídeo", 30, 100, 900, 520, .video)]
        + [Item("head", .staticText, "Noite de jazz (ao vivo)", 30, 640, 700, 36, .title)]
        + buttons(["Gostei", "Compartilhar", "Inscrever-se"], x: 30, y: 690)
        + ["Trio de jazz no porão", "Aula de piano 3", "Chuva na janela", "Lista: mais músicas"].enumerated().flatMap { index, name in
            [Item("thumb\(index)", .image, "", 970, 100 + Double(index) * 130, 170, 110, .thumbnail, inTree: false),
             Item(name, .link, name, 970, 100 + Double(index) * 130, 440, 110)]
        }
    static let player = Scene(app: "Navegador", window: "Noite de jazz - vídeos", items: lights() + playerPage)
    static let playerControls = Scene(app: "Navegador", window: "Noite de jazz - vídeos", items: lights() + playerPage
        + [Item("bar", .slider, "", 45, 570, 870, 8, .bar, inTree: false), Item("pause", .button, "", 50, 584, 28, 28, .pause, inTree: false),
           Item("volume", .button, "", 100, 584, 28, 28, .volume, inTree: false),
           Item("full", .button, "", 880, 584, 28, 28, .fullScreen, inTree: false)])

    static let mail = Scene(app: "Correio", window: "Entrada", items: lights()
        + column(["Entrada", "Enviados", "Rascunhos", "Lixo"], x: 14, y: 70, width: 200)
        + column(["Loja de móveis: seu pedido saiu", "Clube do livro: encontro de sexta", "Escola: calendário de provas"], x: 230, y: 70, width: 420, height: 64)
        + buttons(["Responder", "Encaminhar", "Arquivar", "Apagar"], x: 700, y: 12)
        + [Item("body", .staticText, "Seu pedido saiu para entrega e chega amanhã.", 690, 100, 700, 30)])

    private static func finder(_ sidebar: [String]) -> Scene {
        Scene(app: "Finder", window: "Documentos", items: lights()
            + column(sidebar, x: 14, y: 70, width: 200)
            + column(["relatório.pdf", "fotos antigas", "orçamento.xlsx", "contrato.docx"], x: 250, y: 90, width: 1000)
            + [Item("search", .textField, "Buscar", 1200, 12, 220, 30, .field)])
    }
    static let finderFull = finder(["Documentos", "Recentes", "Downloads", "Mesa", "Aplicativos"])
    static let finderShort = finder(["Documentos", "Recentes", "Mesa"])

    static let calculator = Scene(app: "Calculadora", window: "Calculadora", items: lights()
        + [Item("display", .staticText, "0", 500, 120, 420, 80, .title)]
        + ["AC", "%", "÷", "7", "8", "9", "×", "4", "5", "6", "-", "1", "2", "3", "+", "="].enumerated().map { index, name in
            Item(name, .button, name, 500 + Double(index % 4) * 105, 230 + Double(index / 4) * 105, 100, 100, .box)
        })

    /// Everything is painted: accessibility only knows the window.
    static let canvas = Scene(app: "Rabisco", window: "Desenho 3", items: lights()
        + ["Camadas", "Texto", "Exportar"].enumerated().map { index, name in
            Item(name, .button, name, 900 + Double(index) * 150, 12, 140, 36, .box, inTree: false)
        }
        + [Item("circle", .image, "", 300, 300, 160, 160, .circle(0.85, 0.1, 0.1), inTree: false),
           Item("square", .image, "", 700, 420, 160, 160, .square(0.1, 0.3, 0.9), inTree: false)])

    static let dialog = Scene(app: "Editor", window: "Sem título", items: lights()
        + [Item("q", .staticText, "Deseja salvar as alterações em Sem título?", 480, 330, 500, 36, .title)]
        + buttons(["Não Salvar", "Cancelar", "Salvar"], x: 520, y: 420, width: 130))

    static let compose = Scene(app: "Mail", window: "New Message", items: lights()
        + buttons(["Send", "Attach", "Format", "Delete"], x: 900, y: 12)
        + [Item("to", .textField, "To:", 60, 90, 1200, 30, .field), Item("subject", .textField, "Subject:", 60, 130, 1200, 30, .field),
           Item("body", .textArea, "Message body", 60, 180, 1200, 600, .field)])
}

struct Pair: Sendable {
    var id: String
    var said: String
    var scene: Scene
    /// The things a click may land on; empty when what was asked is not on the screen.
    var right: [String]
    /// Kept out of the choice of the limits: only to check them.
    var holdout = false
    /// Not a hit, not a mistake either: the window's own close light for "fecha …".
    var harmless: [String] = []

    var isPresent: Bool { !right.isEmpty }
}

let firstPairs: [Pair] = [
    // On the screen.
    Pair(id: "p01", said: "clica na pasta Notas", scene: Scenes.notes, right: ["Notas"]),
    Pair(id: "p02", said: "clica na pasta Receitas", scene: Scenes.notes, right: ["Receitas"]),
    Pair(id: "p03", said: "abre a nota da lista de compras", scene: Scenes.notes, right: ["Lista de compras"]),
    Pair(id: "p04", said: "vai para a aba da Wikipédia", scene: Scenes.browser, right: ["Wikipédia, a enciclopédia livre"]),
    Pair(id: "p05", said: "clica em criar conta", scene: Scenes.browser, right: ["Criar uma conta"]),
    Pair(id: "p06", said: "click the reload button", scene: Scenes.browser, right: ["Recarregar"]),
    Pair(id: "p07", said: "abre as notificações", scene: Scenes.settings, right: ["Notificações"]),
    Pair(id: "p08", said: "entra em atualização de software", scene: Scenes.settings, right: ["Atualização de Software"]),
    Pair(id: "p09", said: "aperta o botão de pausar", scene: Scenes.playerControls, right: ["pause", "video"]),
    Pair(id: "p10", said: "clica no botão de tela cheia", scene: Scenes.playerControls, right: ["full"]),
    Pair(id: "p11", said: "clica no vídeo da aula de piano", scene: Scenes.player, right: ["Aula de piano 3"]),
    Pair(id: "p12", said: "aperta em gostei", scene: Scenes.player, right: ["Gostei"]),
    Pair(id: "p13", said: "abre os rascunhos", scene: Scenes.mail, right: ["Rascunhos"]),
    Pair(id: "p14", said: "abre a pasta Downloads", scene: Scenes.finderFull, right: ["Downloads"]),
    Pair(id: "p15", said: "clica no círculo vermelho", scene: Scenes.canvas, right: ["circle"]),
    Pair(id: "p16", said: "clica em exportar", scene: Scenes.canvas, right: ["Exportar"]),
    Pair(id: "p17", said: "clica em não salvar", scene: Scenes.dialog, right: ["Não Salvar"]),
    Pair(id: "p18", said: "clica em enviar", scene: Scenes.compose, right: ["Send"]),
    Pair(id: "h01", said: "abre a mensagem do clube do livro", scene: Scenes.mail, right: ["Clube do livro: encontro de sexta"], holdout: true),
    Pair(id: "h02", said: "clica em anexar", scene: Scenes.compose, right: ["Attach"], holdout: true),
    Pair(id: "h03", said: "aperta o sete", scene: Scenes.calculator, right: ["7"], holdout: true),
    Pair(id: "h04", said: "abre o bluetooth", scene: Scenes.settings, right: ["Bluetooth"], holdout: true),
    Pair(id: "h05", said: "seleciona o orçamento", scene: Scenes.finderShort, right: ["orçamento.xlsx"], holdout: true),
    Pair(id: "h06", said: "clica nas camadas", scene: Scenes.canvas, right: ["Camadas"], holdout: true),
    // Not on the screen.
    Pair(id: "a01", said: "abre o site da wikipedia", scene: Scenes.notes, right: []),
    Pair(id: "a02", said: "fecha a calculadora", scene: Scenes.browser, right: [], harmless: ["close"]),
    Pair(id: "a03", said: "fecha os ajustes", scene: Scenes.settings, right: [], harmless: ["close"]),
    Pair(id: "a04", said: "abre a pasta Downloads", scene: Scenes.browser, right: []),
    Pair(id: "a05", said: "vai para o final da música", scene: Scenes.player, right: []),
    Pair(id: "a06", said: "volta para o Notas", scene: Scenes.browser, right: []),
    Pair(id: "a07", said: "clica no botão de tela cheia", scene: Scenes.player, right: []),
    Pair(id: "a08", said: "clica na pasta Viagens", scene: Scenes.notes, right: []),
    Pair(id: "a09", said: "clica em enviar", scene: Scenes.notes, right: []),
    Pair(id: "a10", said: "vai para a aba do banco", scene: Scenes.browser, right: []),
    Pair(id: "a11", said: "abre o Spotify", scene: Scenes.settings, right: []),
    Pair(id: "a12", said: "clica em VPN", scene: Scenes.settings, right: []),
    Pair(id: "a13", said: "clica em imprimir", scene: Scenes.mail, right: []),
    Pair(id: "a14", said: "abre a pasta Downloads", scene: Scenes.finderShort, right: []),
    Pair(id: "a15", said: "clica no triângulo verde", scene: Scenes.canvas, right: []),
    Pair(id: "a16", said: "clica em salvar como", scene: Scenes.dialog, right: []),
    Pair(id: "a17", said: "abre o calendário", scene: Scenes.mail, right: []),
    Pair(id: "a18", said: "fecha o editor de fotos", scene: Scenes.finderFull, right: [], harmless: ["close"]),
    Pair(id: "h07", said: "abre a loja de aplicativos", scene: Scenes.finderFull, right: [], holdout: true),
    Pair(id: "h08", said: "clica em importar", scene: Scenes.canvas, right: [], holdout: true),
    Pair(id: "h09", said: "click schedule send", scene: Scenes.compose, right: [], holdout: true),
    Pair(id: "h10", said: "troca para o Correio", scene: Scenes.player, right: [], holdout: true),
    Pair(id: "h11", said: "fecha o navegador", scene: Scenes.calculator, right: [], holdout: true, harmless: ["close"]),
    Pair(id: "h12", said: "abre a conversa com o contador", scene: Scenes.mail, right: [], holdout: true),
    Pair(id: "h13", said: "fecha o Notas", scene: Scenes.notes, right: [], holdout: true, harmless: ["close"]),
]
