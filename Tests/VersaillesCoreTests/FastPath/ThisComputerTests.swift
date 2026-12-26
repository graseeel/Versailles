import Testing
@testable import VersaillesCore

/// "No meu computador", "no meu PC" and "no Windows" say on Windows what "no meu Mac" says on a Mac: that it is here.
@Suite("Naming this computer in a request")
struct ThisComputerTests {
    private func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    static let saidOnAPC: [(said: String, app: String)] = [
        ("bloco de notas no meu PC", "bloco de notas"), ("bloco de notas no PC", "bloco de notas"),
        ("bloco de notas neste computador", "bloco de notas"), ("bloco de notas aqui no meu computador", "bloco de notas"),
        ("bloco de notas do meu PC", "bloco de notas"), ("bloco de notas no Windows", "bloco de notas"),
        ("bloco de notas no meu Windows", "bloco de notas"), ("bloco de notas no meu Mac", "bloco de notas"),
        ("notepad on my PC", "notepad"), ("notepad on this computer", "notepad"), ("notepad on Windows", "notepad"),
    ]

    @Test("Said after an app on Windows, it only says where", arguments: saidOnAPC)
    func onWindows(said: String, app: String) {
        #expect(CommandGrammar.strippingThisComputer(words(said), on: .windows) == words(app))
    }

    @Test("What only ends alike stays whole", arguments: [
        "o site do Windows", "as configuracoes do Windows", "o explorador do Windows", "o PC Gamer", "no PC",
        "the Windows settings", "the best games for PC", "Windows Explorer", "on Windows",
    ])
    func nearMisses(said: String) {
        #expect(CommandGrammar.strippingThisComputer(words(said), on: .windows) == words(said))
    }

    @Test("On a Mac nothing changes: \"no Windows\" there may ask for a virtual machine", arguments: [
        "paint no Windows", "paint on Windows", "bloco de notas no meu PC", "notepad on this computer",
    ])
    func onAMac(said: String) {
        #expect(CommandGrammar.strippingThisComputer(words(said), on: .mac) == words(said))
    }

    @Test("The volume of the PC is the volume", arguments: [
        ("aumenta o volume do PC", 2), ("abaixa o som do Windows", -2), ("turn up the volume on my PC", 2),
    ])
    func volume(said: String, steps: Int) {
        #expect(MediaCommands.intent(words: words(said), on: .windows) == .volume(steps: steps))
        #expect(MediaCommands.intent(words: words(said), on: .mac) == nil)
    }

    @Test("The volume of something else on the PC is not the volume")
    func volumeNearMiss() {
        #expect(MediaCommands.intent(words: words("aumenta o volume do arquivo no PC"), on: .windows) == nil)
    }

    @Test("A search on the PC is not one of the web", arguments: ["o contrato no PC", "o contrato no Windows", "the contract on the PC"])
    func searching(said: String) {
        #expect(SearchSites.pointsAtTheScreen(words(said), on: .windows))
        #expect(!SearchSites.pointsAtTheScreen(words(said), on: .mac))
    }

    @Test("What is for a PC is still searched for", arguments: ["jogos para PC", "preço do Windows 11"])
    func searchNearMiss(said: String) {
        #expect(!SearchSites.pointsAtTheScreen(words(said), on: .windows))
    }
}
