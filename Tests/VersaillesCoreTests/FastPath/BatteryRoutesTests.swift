import Foundation
import Testing
@testable import VersaillesCore

/// The battery's 33 requests through the local grammar alone, on each system: whether the Mac resolves it with
/// no model, and whether Windows does. One row has the Mac local while Windows needs the model: `configuracoes-wifi`,
/// which the Mac answers with "not found" (`settingsOfSomething`). The battery's other
/// no-model failures are shared grammar gaps (planner on both) or execution, not a Windows-only fast path gap.
/// Two rows (`hora`, `conta-percentual`) read `planner` here but the router answers them locally
/// (`SpokenClock`, arithmetic), as the battery runs showed.
private struct CatalogApps: FastPathApplicationResolving {
    struct Entry: Sendable {
        var display: String
        var bundleID: String
        var alternates: [String] = []
        var app: FastPathApplication { FastPathApplication(displayName: display, bundleID: bundleID) }
        var file: String { bundleID.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? bundleID }
    }

    var entries: [Entry]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let said = TextNormalizer.normalize(name)
        return entries.first { entry in
            entry.bundleID == name || entry.file.caseInsensitiveCompare(name) == .orderedSame
                || TextNormalizer.normalize(entry.display) == said
                || entry.alternates.contains { TextNormalizer.normalize($0) == said }
        }?.app
    }

    static let windows = CatalogApps(entries: [
        Entry(display: "Notepad", bundleID: #"C:\Windows\System32\notepad.exe"#, alternates: ["Bloco de Notas"]),
        Entry(display: "Calculator", bundleID: #"C:\Windows\System32\win32calc.exe"#, alternates: ["Calculadora", "CalculatorApp"]),
        Entry(display: "Microsoft Edge", bundleID: #"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#, alternates: ["Edge"]),
        Entry(display: "File Explorer", bundleID: #"C:\Windows\explorer.exe"#, alternates: ["Explorador", "Explorer"]),
        Entry(display: "Settings", bundleID: #"C:\Windows\ImmersiveControlPanel\SystemSettings.exe"#, alternates: ["Configurações", "Configuracoes"]),
    ])

    static let mac = CatalogApps(entries: [
        Entry(display: "Finder", bundleID: "com.apple.finder"),
        Entry(display: "TextEdit", bundleID: "com.apple.TextEdit"),
        Entry(display: "Calculator", bundleID: "com.apple.calculator", alternates: ["Calculadora"]),
        Entry(display: "Safari", bundleID: "com.apple.Safari"),
        Entry(display: "Notes", bundleID: "com.apple.Notes", alternates: ["Notas"]),
        Entry(display: "System Settings", bundleID: "com.apple.systempreferences", alternates: ["Ajustes do Sistema", "Configurações"]),
        Entry(display: "Calendar", bundleID: "com.apple.iCal", alternates: ["Calendário"]),
    ])
}

@Suite("Battery routes by system")
struct BatteryRoutesTests {
    private func route(_ text: String, on system: HostSystem) -> FastPathRoute {
        var config = FastPathConfig.default
        if system == .windows {
            config.systemFolders = FastPathConfig.windowsSystemFolders
        }
        let catalog: CatalogApps = system == .windows ? .windows : .mac
        let now = Date()
        return FastPathEngine(config: config, appResolver: catalog, system: system).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil).route
    }

    /// (id, pedido)
    private static let pedidos: [(String, String)] = [
        ("abrir-calculadora", "abre a calculadora"),
        ("abrir-bloco", "abre o bloco de notas"),
        ("voltar-bloco", "volta pro bloco de notas"),
        ("voltar-edge", "volta pro edge"),
        ("fechar-bloco", "fecha o bloco de notas"),
        ("maximiza-janela", "maximiza essa janela"),
        ("minimiza-janela", "minimiza essa janela"),
        ("fecha-janela-salvar", "fecha essa janela"),
        ("abre-aba", "abre uma nova aba"),
        ("fecha-aba", "fecha essa aba"),
        ("vai-aba-g1", "vai pra aba do g1"),
        ("rola-baixo", "rola a página pra baixo"),
        ("rola-cima", "rola a página pra cima"),
        ("fim-da-pagina", "vai pro fim da página"),
        ("pesquisar-google", "pesquisa receita de pão de queijo no google"),
        ("hora", "que horas são?"),
        ("conta-percentual", "quanto é 17% de 2350?"),
        ("open-calculator-en", "open the calculator"),
        ("desfaz", "desfaz isso"),
        ("pare", "pare"),
        ("abre-calculadora-calcula", "abre a calculadora e calcula 85 vezes 28"),
        ("tira-print", "tira um print da tela"),
        ("abre-youtube", "abre o youtube"),
        ("aumenta-volume", "aumenta o volume"),
        ("abaixa-volume", "abaixa o volume"),
        ("bloqueia-tela", "bloqueia a tela"),
        ("copia-isso", "copia isso"),
        ("cola-aqui", "cola aqui"),
        ("seleciona-tudo", "seleciona tudo"),
        ("configuracoes-wifi", "abre as configurações do wi-fi"),
        ("pasta-downloads", "abre a pasta downloads"),
        ("metade-esquerda", "coloca essa janela na metade esquerda"),
        ("roteiro-falso-calc", "abre a calculadora e fecha a calculadora depois"),
    ]

    /// (id, Mac sem modelo, Windows sem modelo) — `local` dispensa modelo; `decision`/`planner` pedem.
    private static let esperado: [(String, FastPathRoute, FastPathRoute)] = [
        ("abrir-calculadora", .local, .local), ("abrir-bloco", .local, .local),
        ("voltar-bloco", .planner, .local), ("voltar-edge", .planner, .local),
        ("fechar-bloco", .decision, .decision),
        ("maximiza-janela", .local, .local), ("minimiza-janela", .local, .local),
        ("fecha-janela-salvar", .local, .local),
        ("abre-aba", .local, .local), ("fecha-aba", .local, .local), ("vai-aba-g1", .local, .local),
        ("rola-baixo", .local, .local), ("rola-cima", .local, .local), ("fim-da-pagina", .local, .local),
        ("pesquisar-google", .local, .local),
        ("hora", .planner, .planner), ("conta-percentual", .planner, .planner),
        ("open-calculator-en", .local, .local), ("desfaz", .local, .local), ("pare", .local, .local),
        ("abre-calculadora-calcula", .planner, .planner), ("tira-print", .planner, .planner),
        ("abre-youtube", .local, .local), ("aumenta-volume", .local, .local), ("abaixa-volume", .local, .local),
        ("bloqueia-tela", .planner, .planner),
        ("copia-isso", .decision, .decision), ("cola-aqui", .decision, .decision),
        ("seleciona-tudo", .local, .local), ("configuracoes-wifi", .local, .decision),
        ("pasta-downloads", .local, .local), ("metade-esquerda", .planner, .planner),
        ("roteiro-falso-calc", .planner, .planner),
    ]

    @Test("each request of the battery goes the same way with no model on both systems, except going back to an app, which Windows does by itself, and the settings of something, which it asks the model for")
    func batteryRoutes() {
        #expect(Self.pedidos.count == Self.esperado.count)
        for (id, pedido) in Self.pedidos {
            guard let row = Self.esperado.first(where: { $0.0 == id }) else { Issue.record("sem linha para \(id)"); continue }
            #expect(route(pedido, on: .mac) == row.1, "\(id) no Mac")
            #expect(route(pedido, on: .windows) == row.2, "\(id) no Windows")
        }
    }
}
