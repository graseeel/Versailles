import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Versailles, aba anterior" and "Versailles abriu notas" were taken for talk about the name.
@Suite("The name before a short order")
struct NameBeforeAnOrderTests {
    private static let engine = FastPathEngine(appResolver: InstalledAppResolver(apps: [
        InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
        InstalledApp(displayName: "Mail", bundleID: "com.apple.mail", path: "/System/Applications/Mail.app"),
        InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
    ]))
    private let plain = WakePhraseDetector(phrases: ["Versailles"])
    private let knowing = WakePhraseDetector(phrases: ["Versailles"], isOrder: { engine.isAnOrderHeardWrong($0) })

    private func calls(_ detector: WakePhraseDetector, _ text: String) -> Bool {
        if case .match(_, _?) = detector.evaluate(text, isFinal: true) { return true }
        return false
    }

    @Test(arguments: [
        "Versailles, aba anterior.", "Versailles aba anterior", "Versailles, terceira aba.", "Versailles, Nova Abba.", "Versailles, Ava anterior.",
        "Versailles, reabre a aba fechada.", "Versailles reabre a aba", "Versailles, fecha-o notas.",
    ])
    func needsNoListOfApps(text: String) { #expect(calls(plain, text), "\(text)") }

    @Test(arguments: [
        "Versailles abriu notas.", "Versailles fecham notas.", "Versailles abriu notas e cria uma nova nota.", "Versailles abriu o YouTube.",
        "Versailles, é criar uma nova nota", "Versailles, disfaz.",
    ])
    func needsToKnowWhatOpens(text: String) {
        #expect(calls(knowing, text), "\(text)")
        #expect(!calls(plain, text), "\(text)")
    }

    @Test(arguments: [
        "Versailles abriu as portas", "Versailles abriu notas de protesto", "Versailles abriu o tempo todo", "Versailles reabre as portas em maio",
        "Versailles fechou o ano com lucro", "Versailles, a antiga residência dos reis", "Versailles é lindo", "Versailles, cidade a oeste de Paris",
    ])
    func isStillAboutTheName(text: String) { #expect(!calls(knowing, text), "\(text)") }

    @Test(arguments: [
        "Versailles, a nota comprar leite", "Versailles, a nota, comprar leite", "Versailles, ele abre o Safari", "Versailles, é abre o Safari",
        "Versailles, ó, abre o Safari", "Versailles, hum, abre o Safari", "Versailles, leu a página", "Versailles, copio o texto",
        "Versailles, aumento o volume", "Versailles, resumo a página", "Versailles a nota comprar leite", "Versailles ele abre o Safari",
    ])
    func aRequestWrittenWrongIsACall(text: String) { #expect(calls(knowing, text), "\(text)") }

    @Test(arguments: [
        "Versailles é um palácio", "Versailles, é um palácio", "o Versailles abre às nove", "Versailles abre às nove", "Versailles, ele abre às nove",
        "Versailles, ele fecha às segundas", "Versailles, eu nunca vi", "Versailles leu a página", "Versailles, a nota da prova saiu",
        "Versailles é abrir a mente", "Versailles é voltar no tempo", "Versailles, resumo da visita", "Versailles, rifas", "Versailles fechou o Safari",
        "em Versailles, ele mostra a foto", "fui a Versailles, ele abre a página do museu", "o hotel de Versailles, ó, que bonito",
        "chegando em Versailles, leio o texto da placa", "sobre Versailles, resumo o texto",
    ])
    func talkThatNamesItIsNoCall(text: String) { #expect(!calls(knowing, text), "\(text)") }

    /// With or without a pause after the name.
    @Test("a request that this Mac does or answers to the last word is a call", arguments: [
        "página anterior", "aba quatro", "aba do YouTube", "dez segundos para frente", "ten more seconds", "favorita essa receita", "follow this account",
        "tá, rola para baixo", "alright, scroll down", "para baixo", "dois mais dois", "15% de 80", "twelve times twelve",
    ])
    func allOfItIsDoneHere(request: String) {
        for text in ["Versailles, " + request, "Versailles " + request] { #expect(calls(knowing, text), "\(text)") }
    }

    @Test("a word left over, something only written down or named, or a denial makes it none", arguments: [
        "Versailles recebeu visitantes e rola para baixo", "Versailles, escreve mais um capítulo da sua história", "Versailles, 1682", "Versailles, 300 metros",
        "Versailles, dez segundos depois", "Versailles, a página do palácio desce a página", "Versailles acho que não rola para baixo", "Versailles dois séculos depois",
        "Versailles página virada", "Versailles, fotos", "Versailles notas de viagem", "Versailles ten years later", "Versailles, eles não fecham a aba",
        "Versailles, the people here don't close this tab",
    ])
    func notAllOfItIsDoneHere(text: String) { #expect(!calls(knowing, text), "\(text)") }

    @Test func theAppIsWaitedForWhileThePersonSpeaks() {
        #expect(knowing.evaluate("Versailles abriu o", isFinal: false) == .pending)
        #expect(plain.evaluate("Versailles abriu o", isFinal: false) == .noMatch)
        #expect(knowing.evaluate("Versailles abriu as portas ao público", isFinal: false) == .noMatch)
    }

    @Test func aWordThatOnlyResemblesMailOpensNothing() {
        let resolver = Self.engine
        for text in ["vai para o meio", "abre um app", "vai para a aula"] {
            let now = Date.now
            let said = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "p", origin: .shortcut)
            #expect(resolver.evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions.isEmpty, "\(text)")
        }
    }
}
