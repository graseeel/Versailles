import CWinNative
import Testing
import VersaillesCore
@testable import VersaillesWindows

/// The icon by the clock and what its menu offers.
@Suite struct WindowsTrayTests {
    private static func titles(_ state: AgentState, _ language: String = "pt-BR", version: String? = nil) -> [String] {
        WindowsTray.menu(state, version: version, [language]).map {
            switch $0 {
            case let .choice(_, title), let .text(title): title
            case .divider: "—"
            }
        }
    }

    @Test func theMenuIsTheOneOfTheMac() {
        #expect(Self.titles(.idle, version: "1.2.3") == ["Ativar escuta", "Digitar comando…", "—", "Configurações…", "Relatar falha…", "Assistente inicial…", "—",
                                                         "Versailles 1.2.3", "Procurar atualização…", "—", "Sair do Versailles"])
        #expect(Self.titles(.idle, "en-US") == ["Start Listening", "Type a Command…", "—", "Settings…", "Report a problem…", "Welcome Guide…", "—",
                                               "Check for Updates…", "—", "Quit Versailles"])
    }

    @Test func reportOpensTheReportScreen() {
        #expect(WindowsTray.Choice.report.action == .openReport)
        #expect(WindowsTray.Choice.report.rawValue == 1009)
    }

    /// "Parar" was always there, even with nothing to stop.
    @Test func stoppingIsOfferedOnlyWhileThereIsSomethingToStop() {
        for state in AgentState.allCases {
            let menu = WindowsTray.menu(state, version: nil, ["pt-BR"])
            #expect(menu.contains(.choice(.stop, "Parar")) == (state != .idle), "\(state)")
            #expect(menu.contains(.choice(.listen, "Ativar escuta")) == (state == .idle), "\(state)")
        }
    }

    /// The other side takes it apart by lines and tabs.
    @Test func theMenuGoesWholeToTheNativeSide() {
        #expect(WindowsTray.encode([.choice(.type, "Digitar"), .divider, .text("Versailles 1.2.3"), .choice(.quit, "Sair")])
            == "1001\tmain\tDigitar\n\n1\toff\tVersailles 1.2.3\n1006\t\tSair")
    }

    private static func drawing(_ state: AgentState, size: Int = 16, ink: UInt32 = 0xFFFFFF) -> [UInt32] {
        var pixels = [UInt32](repeating: 0, count: size * size)
        versailles_win_tray_draw(Int32(WindowsOverlay.stateCode(for: state)), Int32(size), ink, &pixels)
        return pixels
    }

    /// The icon was always the same one.
    @Test(arguments: [16, 20, 24, 32]) func eachStateHasItsOwnDrawing(size: Int) {
        let drawings = AgentState.allCases.map { Self.drawing($0, size: size) }
        for (index, drawing) in drawings.enumerated() {
            #expect(!drawings[..<index].contains(drawing), "\(AgentState.allCases[index])")
            // Neither empty nor a full square.
            #expect((size * size / 6...size * size * 2 / 3).contains(drawing.count { $0 >> 24 > 127 }))
        }
    }

    /// White on a dark bar and black on a light one, with nothing else in it.
    @Test func itIsOfOneColor() {
        let (onDark, onLight) = (Self.drawing(.listening), Self.drawing(.listening, ink: 0))
        #expect(onDark.map { $0 >> 24 } == onLight.map { $0 >> 24 })
        #expect(onLight.allSatisfy { $0 & 0xFFFFFF == 0 })
        #expect(onDark.allSatisfy { pixel in [16, 8, 0].allSatisfy { pixel >> $0 & 0xFF == pixel >> 24 } })
    }
}
