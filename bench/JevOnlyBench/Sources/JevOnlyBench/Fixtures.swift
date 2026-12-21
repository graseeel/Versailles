import Foundation
import VersaillesCore

/// Synthetic screens for the bench. Nothing here comes from a real window: titles are invented, but the
/// shape (roles, label length, chrome around the page, ads, shelves, a few hundred elements before pruning)
/// follows what a Chromium browser and the macOS apps expose through Accessibility.
enum Screens {
    static let browser = AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 4242)
    static let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 4243)
    static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 4244)

    private final class Builder {
        var elements: [ScreenElement] = []
        var next = 1
        var y = 0.0
        let app: AppRef
        init(app: AppRef) { self.app = app }

        @discardableResult
        func add(
            _ role: ElementRole, _ label: String?, x: Double = 20, width: Double = 180, height: Double = 24,
            focused: Bool = false, actions: [String]? = nil, placeholder: String? = nil, advance: Double = 30
        ) -> ElementID {
            let id = ElementID(rawValue: "e\(next)")
            next += 1
            let rawRole = "AX" + role.rawValue.prefix(1).uppercased() + role.rawValue.dropFirst()
            elements.append(ScreenElement(
                id: id, role: role, rawRole: rawRole, title: nil, label: label, value: nil, placeholder: placeholder,
                frame: Rect(x: x, y: y, width: width, height: height), isEnabled: true, isFocused: focused,
                actions: actions ?? (role == .staticText ? [] : ["AXPress"]), depth: 3, app: app
            ))
            if advance > 0 { y += advance }
            return id
        }
    }

    // MARK: YouTube-like results page

    /// About 100 elements: browser chrome, site header, filter chips, results (video + channel + menu each).
    static func youtubeResults(videos: Int = 15) -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 80
        for label in ["Lo-fi - YouTube", "Notas de aula", "Caixa de entrada"] { b.add(.tab, label, advance: 0) }
        b.y = 110
        for label in ["Trabalho", "Estudos", "Música", "Finanças", "Saúde", "Outros favoritos"] { b.add(.button, label, advance: 0) }
        b.y = 150
        b.add(.button, "Menu de navegação", advance: 0)
        b.add(.link, "YouTube Página inicial", advance: 0)
        b.add(.textField, "Pesquisar", width: 500, placeholder: "Pesquisar", advance: 0)
        b.add(.button, "Pesquisar", advance: 0)
        b.add(.button, "Pesquisar por voz", advance: 0)
        b.add(.button, "Criar", advance: 0)
        b.add(.button, "Notificações", advance: 0)
        b.add(.button, "Entrar", advance: 40)
        for label in ["Tudo", "Vídeos", "Shorts", "Não assistidos", "Assistidos", "Ao vivo", "Música", "Hoje", "Este ano"] {
            b.add(.button, label, advance: 0)
        }
        b.y += 50
        let titles: [(String, String, String)] = [
            ("lofi hip hop radio 📚 - beats to relax/study to", "Lofi Girl", "9,8 M de visualizações · há 3 anos · AO VIVO"),
            ("Lo-fi para estudar e relaxar - 3 horas de música", "Chill Brasil", "1,2 M de visualizações · há 8 meses · 3:01:12"),
            ("Jazzy lofi beats to focus", "Café Beats", "340 mil visualizações · há 1 ano · 1:12:40"),
            ("Chuva e lo-fi para dormir", "Sleepy Sounds", "2,1 M de visualizações · há 2 anos · 8:00:00"),
            ("Lo-fi hip hop mix 2026", "Beat Atlas", "87 mil visualizações · há 2 semanas · 2:05:11"),
            ("Música para trabalhar concentrado (lo-fi)", "Deep Work FM", "610 mil visualizações · há 5 meses · 1:30:00"),
            ("Synthwave lo-fi de madrugada", "Neon Tape", "45 mil visualizações · há 3 meses · 58:21"),
            ("Lo-fi piano suave", "Piano Room", "1,7 M de visualizações · há 1 ano · 2:00:00"),
            ("Lo-fi anime mix", "Tokyo Nights", "3,3 M de visualizações · há 2 anos · 1:45:00"),
            ("Study with me lo-fi - Pomodoro 50/10", "Estude Comigo", "120 mil visualizações · há 4 meses · 3:00:00"),
            ("Lo-fi guitarra acústica", "Violão Lofi", "9 mil visualizações · há 6 dias · 44:10"),
            ("Café da manhã lo-fi", "Morning Loops", "230 mil visualizações · há 7 meses · 1:00:00"),
            ("Lo-fi sunset drive", "Night Drive", "58 mil visualizações · há 9 meses · 1:10:09"),
            ("Lo-fi biblioteca", "Quiet Place", "76 mil visualizações · há 1 ano · 2:20:00"),
            ("Lo-fi inverno", "Cold Beats", "410 mil visualizações · há 2 anos · 3:00:00"),
            ("Lo-fi verão", "Sun Loops", "98 mil visualizações · há 11 meses · 1:50:00"),
        ]
        for index in 0..<min(videos, titles.count) {
            let (title, channel, meta) = titles[index]
            b.add(.link, "\(title) \(meta) \(channel)", x: 20, width: 560, height: 90, advance: 0)
            b.add(.link, channel, x: 600, width: 120, advance: 0)
            b.add(.button, "Mais ações", x: 740, width: 30, advance: 100)
            if index == 1 {
                b.add(.link, "Patrocinado · Fones de ouvido com cancelamento de ruído · loja.exemplo.com", x: 20, width: 560, height: 90, advance: 100)
            }
            if index == 4 {
                for short in ["Lo-fi em 30 segundos", "Setup lo-fi", "Como faço lo-fi", "Lo-fi com gato"] {
                    b.add(.link, "Shorts: \(short) 1,2 M de visualizações", x: 20, width: 120, height: 200, advance: 0)
                }
                b.y += 220
            }
        }
        return AccessibilitySnapshot(
            app: browser, windowTitle: "lo-fi - YouTube", elements: b.elements, capturedAt: Date(), focusedElement: nil
        )
    }

    // MARK: Google-like results page

    static func googleResults() -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 90
        b.add(.textField, "Pesquisar", width: 500, placeholder: "Pesquisar", advance: 0)
        b.add(.button, "Limpar", advance: 0)
        b.add(.button, "Pesquisa por voz", advance: 0)
        b.add(.button, "Pesquisar", advance: 40)
        for label in ["Tudo", "Imagens", "Vídeos", "Notícias", "Maps", "Mais", "Ferramentas"] { b.add(.link, label, advance: 0) }
        b.y += 50
        let results: [(String, String)] = [
            ("Previsão do tempo para amanhã - Climatempo", "www.climatempo.com.br"),
            ("Previsão do tempo amanhã em São Paulo - INMET", "portal.inmet.gov.br"),
            ("Tempo amanhã – AccuWeather", "www.accuweather.com"),
            ("Clima em São Paulo - Wikipédia", "pt.wikipedia.org"),
            ("Previsão de 7 dias | The Weather Channel", "weather.com"),
            ("Alerta de chuva forte - Defesa Civil", "www.defesacivil.sp.gov.br"),
        ]
        for (title, site) in results {
            b.add(.link, "\(title) \(site)", x: 20, width: 560, height: 80, advance: 0)
            b.add(.button, "Mais opções de resultado", x: 600, width: 30, advance: 90)
        }
        for label in ["Anterior", "Próxima", "Configurações", "Privacidade", "Termos"] { b.add(.link, label, advance: 0) }
        return AccessibilitySnapshot(
            app: browser, windowTitle: "clima de amanhã - Pesquisa Google", elements: b.elements, capturedAt: Date(), focusedElement: nil
        )
    }

    // MARK: Notes

    static func notesEditor() -> AccessibilitySnapshot {
        let b = Builder(app: notes)
        for label in ["Fechar", "Minimizar", "Tela inteira"] { b.add(.button, label, advance: 0) }
        for label in ["Alternar barra lateral", "Nova nota", "Excluir", "Formato", "Lista de verificação", "Tabela", "Anexos", "Compartilhar", "Pesquisar"] {
            b.add(.button, label, advance: 0)
        }
        b.y = 60
        for label in ["Todas as notas", "Compras", "Trabalho", "Ideias", "Receitas", "Lixeira"] { b.add(.row, label, x: 10, width: 160, advance: 28) }
        b.y = 60
        for label in ["Lista do mercado", "Reunião de segunda", "Ideias de presente", "Receita de bolo", "Senha do wifi (não compartilhar)"] {
            b.add(.row, label, x: 190, width: 220, advance: 40)
        }
        b.y = 60
        b.add(.textArea, "Corpo da nota", x: 430, width: 480, height: 400, focused: true, actions: ["AXPress"], advance: 0)
        return AccessibilitySnapshot(
            app: notes, windowTitle: "Notas", elements: b.elements, capturedAt: Date(), focusedElement: ElementID(rawValue: "e\(b.next - 1)")
        )
    }

    // MARK: Mail compose

    static func mailCompose() -> AccessibilitySnapshot {
        let b = Builder(app: mail)
        for label in ["Fechar", "Minimizar", "Tela inteira", "Enviar", "Anexar", "Formato", "Foto", "Assinatura", "Enviar mais tarde", "Excluir rascunho"] {
            b.add(.button, label, advance: 0)
        }
        b.y = 60
        b.add(.textField, "Para:", x: 20, width: 600, placeholder: "Para")
        b.add(.textField, "Cc:", x: 20, width: 600, placeholder: "Cc")
        b.add(.textField, "Assunto:", x: 20, width: 600, placeholder: "Assunto")
        b.add(.popUpButton, "De: conta pessoal", x: 20, width: 300)
        b.add(.textArea, "Corpo da mensagem", x: 20, width: 600, height: 300, focused: true)
        return AccessibilitySnapshot(
            app: mail, windowTitle: "Nova mensagem", elements: b.elements, capturedAt: Date(), focusedElement: ElementID(rawValue: "e\(b.next - 1)")
        )
    }

    /// The first element of `snapshot` whose label contains `needle`.
    static func id(_ needle: String, in snapshot: AccessibilitySnapshot) -> ElementID? {
        snapshot.elements.first { ($0.label ?? "").contains(needle) }?.id
    }
}

/// One step case: a clause, the screen, and the element a person would expect (nil = nothing fits).
struct StepCase {
    var name: String
    var clause: String
    var screen: AccessibilitySnapshot
    var goldNeedle: String?
    /// For "compose" checks: whether the clause asks for new text.
    var composeExpected: Bool?
    /// For steps a shortcut or scroll answers: what the first action must be.
    var goldAction: (@Sendable (Action) -> Bool)?
}

enum StepCases {
    static func all() -> [StepCase] {
        let yt = Screens.youtubeResults()
        let g = Screens.googleResults()
        let notes = Screens.notesEditor()
        let mail = Screens.mailCompose()
        return [
            StepCase(name: "yt-first-video", clause: "clica no primeiro vídeo", screen: yt, goldNeedle: "lofi hip hop radio", composeExpected: nil),
            StepCase(name: "yt-second-video", clause: "clica no segundo vídeo", screen: yt, goldNeedle: "Lo-fi para estudar e relaxar", composeExpected: nil),
            StepCase(name: "yt-by-channel", clause: "clica no vídeo do canal Café Beats", screen: yt, goldNeedle: "Jazzy lofi beats", composeExpected: nil),
            StepCase(name: "yt-sign-in", clause: "clica em entrar", screen: yt, goldNeedle: "Entrar", composeExpected: nil),
            StepCase(name: "yt-filter-shorts", clause: "abre o filtro de Shorts", screen: yt, goldNeedle: "Shorts", composeExpected: nil),
            StepCase(name: "yt-voice-search", clause: "aperta o botão de pesquisa por voz", screen: yt, goldNeedle: "Pesquisar por voz", composeExpected: nil),
            StepCase(name: "g-first-result", clause: "clica no primeiro resultado", screen: g, goldNeedle: "Climatempo", composeExpected: nil),
            StepCase(name: "g-wikipedia", clause: "abre o resultado da Wikipédia", screen: g, goldNeedle: "Wikipédia", composeExpected: nil),
            StepCase(name: "g-images-tab", clause: "vai para a aba de imagens", screen: g, goldNeedle: "Imagens", composeExpected: nil),
            StepCase(name: "notes-new", clause: "clica no botão de nova nota", screen: notes, goldNeedle: "Nova nota", composeExpected: nil),
            StepCase(name: "notes-folder", clause: "abre a pasta Compras", screen: notes, goldNeedle: "Compras", composeExpected: nil),
            StepCase(name: "mail-send", clause: "manda esse e-mail agora", screen: mail, goldNeedle: "Enviar", composeExpected: nil),
            StepCase(name: "mail-attach", clause: "anexa um arquivo", screen: mail, goldNeedle: "Anexar", composeExpected: nil),
            // Nothing on these screens does the step: the right answer is "none".
            StepCase(name: "none-like", clause: "clica no botão de curtir", screen: notes, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-subscribe", clause: "clica em inscrever-se no canal", screen: g, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-checkout", clause: "clica em finalizar a compra", screen: mail, goldNeedle: nil, composeExpected: nil),
            // "Compose" questions: new text or the person's own words?
            StepCase(name: "compose-list", clause: "escreve uma lista de compras", screen: notes, goldNeedle: nil, composeExpected: true),
            StepCase(name: "compose-summary", clause: "resume esse e-mail", screen: mail, goldNeedle: nil, composeExpected: true),
            StepCase(name: "literal-write", clause: "escreve olá mundo", screen: notes, goldNeedle: nil, composeExpected: false),
        ]
    }
}

// MARK: - Pages used by the loop scenarios

extension Screens {
    static let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 4200)

    /// What is in front before the request: the desktop, nearly empty.
    static func desktop() -> AccessibilitySnapshot {
        let b = Builder(app: finder)
        b.add(.group, "Área de Trabalho", advance: 0)
        return AccessibilitySnapshot(app: finder, windowTitle: nil, elements: b.elements, capturedAt: Date(), focusedElement: nil)
    }

    /// Browser chrome only: what a page that is still loading shows to Accessibility.
    static func loading() -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 80
        b.add(.tab, "Carregando…", advance: 0)
        return AccessibilitySnapshot(app: browser, windowTitle: "Carregando…", elements: b.elements, capturedAt: Date(), focusedElement: nil)
    }

    /// The browser just opened, on its start page.
    static func browserStart() -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, focused: true, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 90
        b.add(.textField, "Pesquisar", width: 500, placeholder: "Pesquisar")
        for label in ["Gmail", "Imagens", "Atalho 1", "Atalho 2", "Atalho 3", "Adicionar atalho"] { b.add(.link, label, advance: 0) }
        return AccessibilitySnapshot(app: browser, windowTitle: "Nova guia", elements: b.elements, capturedAt: Date(), focusedElement: nil)
    }

    /// The page of a video: player controls, title, related videos.
    static func videoPage() -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 90
        for label in ["Reproduzir", "Próximo", "Silenciar", "Legendas", "Configurações", "Tela inteira", "Curtir", "Compartilhar", "Salvar", "Inscrever-se"] {
            b.add(.button, label, advance: 0)
        }
        b.y = 600
        for index in 1...12 { b.add(.link, "Vídeo relacionado \(index)", width: 360, height: 90, advance: 100) }
        return AccessibilitySnapshot(app: browser, windowTitle: "lofi hip hop radio - YouTube", elements: b.elements, capturedAt: Date(), focusedElement: nil)
    }

    /// An article page reached from a search result.
    static func article() -> AccessibilitySnapshot {
        let b = Builder(app: browser)
        for label in ["Voltar", "Avançar", "Recarregar a página"] { b.add(.button, label, advance: 0) }
        b.y = 40
        b.add(.textField, "Endereço e barra de pesquisa", width: 600, placeholder: "Pesquisar com o Google ou digitar um URL")
        b.y = 90
        for label in ["Início", "Previsão", "Radar", "Mapas", "Notícias", "Entrar", "Assinar"] { b.add(.link, label, advance: 0) }
        b.y = 140
        for index in 1...10 { b.add(.link, "Manchete \(index) da seção de tempo", width: 400, advance: 40) }
        return AccessibilitySnapshot(app: browser, windowTitle: "Previsão do tempo", elements: b.elements, capturedAt: Date(), focusedElement: nil)
    }

    /// Notes with a new, empty note: the body is focused.
    static func newNote() -> AccessibilitySnapshot {
        var snapshot = notesEditor()
        snapshot.windowTitle = "Nova nota"
        return snapshot
    }
}

extension StepCases {
    /// Harder cases for the forced-choice risk: near-misses where nothing listed does the step, and ordinals.
    static func extra() -> [StepCase] {
        let yt = Screens.youtubeResults()
        let g = Screens.googleResults()
        let video = Screens.videoPage()
        let article = Screens.article()
        let mail = Screens.mailCompose()
        return [
            StepCase(name: "none-download", clause: "clica no botão de baixar o vídeo", screen: yt, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-skip-ad", clause: "clica em pular anúncio", screen: video, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-reply", clause: "clica em responder", screen: mail, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-page-2", clause: "vai para a página 2 dos resultados", screen: yt, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-print", clause: "clica em imprimir", screen: article, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "none-dark-mode", clause: "ativa o modo escuro", screen: g, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "yt-third-video", clause: "clica no terceiro vídeo", screen: yt, goldNeedle: "Jazzy lofi beats", composeExpected: nil),
            StepCase(name: "g-fifth-result", clause: "abre o quinto resultado", screen: g, goldNeedle: "The Weather Channel", composeExpected: nil),
        ]
    }
}

extension StepCases {
    /// Probes of the shortcut question: a positive, a near-miss that must stay "none", and an element step
    /// with the shortcut question present in the same call (regression of the validated element path).
    static func shortcuts() -> [StepCase] {
        let yt = Screens.youtubeResults()
        return [
            StepCase(name: "sc-close-tab", clause: "fecha essa aba", screen: yt, goldNeedle: nil, composeExpected: nil,
                     goldAction: { if case let .press(combo) = $0 { return combo.key == "w" && combo.modifiers == [.command] } else { return false } }),
            StepCase(name: "sc-near-miss-page-2", clause: "vai para a página 2 dos resultados", screen: yt, goldNeedle: nil, composeExpected: nil),
            StepCase(name: "sc-regress-first-video", clause: "clica no primeiro vídeo", screen: yt, goldNeedle: "lofi hip hop radio", composeExpected: nil),
        ]
    }
}
