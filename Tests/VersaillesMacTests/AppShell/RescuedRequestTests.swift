import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesMac

@Suite("Second hearing: the chosen recognizer first")
struct RescuedRequestTests {
    private let grammar = SecondHearing.Grammar(FastPathEngine(appResolver: DefaultBrowserApplicationResolver(
        base: InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
            InstalledApp(displayName: "Terminal", bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app"),
        ]), defaultBrowser: { nil }, isRunning: { _ in true })), locale: "pt-BR")

    @Test("done at once, a stop or an answer: nobody is waited for", arguments: ["Nova aba.", "Rola para baixo.", "Pare.", "Sim.", "Confirmar.", "New tab.", "Vai pro meio.", "Go to the middle."])
    func standsAlone(text: String) { #expect(SecondHearing.standsAlone(text, grammar: grammar)) }

    @Test(arguments: ["Now będzie.", "Besser sagen.", "Me explica esse gráfico.", ""])
    func waits(text: String) { #expect(!SecondHearing.standsAlone(text, grammar: grammar)) }

    private func rescues(_ second: String, from first: String) -> Bool {
        #expect(!SecondHearing.standsAlone(first, grammar: grammar), "\(first)")
        return SecondHearing.rescues(second, from: first, grammar: grammar,
                                     isAnotherLanguage: { HeardLanguage.isPlainlyAnother($0, spoken: ["pt", "en"]) })
    }

    @Test("a short order written in another language, or as nothing", arguments: [
        ("Now będzie.", "Nova janela."), ("Te la chiedo.", "Tela cheia."), ("Besser sagen.", "Fecha essa aba."), ("Next hub.", "Next tab."),
        ("", "Nova aba."), ("", "Fecha a janela."), ("Aí para o fim da página.", "Vai pro fim da página."),
    ])
    func rescued(first: String, second: String) { #expect(rescues(second, from: first)) }

    @Test("the same verb with its object misheard", arguments: [
        ("Fecha genial.", "Fecha a janela."), ("Fecha, sofária.", "Feche o Safari."), ("Sai da tela chia.", "Saia da tela cheia."),
        ("Close this tower.", "Close this tab."), ("Create a new node.", "Create a new note."), ("Go to the medal.", "Go to the middle."),
    ])
    func sameVerb(first: String, second: String) { #expect(rescues(second, from: first)) }

    @Test("another order or a question goes to the model as it was heard, even against what does no harm", arguments: [
        ("Resume essa página.", "Rola para baixo."), ("Summarize this page.", "Scroll down."), ("Resume essa página.", "Fecha a janela."),
        ("Summarize this page.", "Close this window."), ("Me explica esse gráfico.", "Nova aba."), ("Qual é a capital da França?", "Rola para baixo."),
        ("Resume essa página.", "Abre o Terminal."),
    ])
    func anotherRequest(first: String, second: String) {
        #expect(grammar.doesAtOnce(second))
        #expect(!rescues(second, from: first))
    }

    @Test("talk is not nothing: nothing is closed out of it", arguments: [
        "A reunião de ontem foi muito boa.", "Minha mãe chega no domingo.", "Me passa o sal.", "Te ligo depois.", "Vou almoçar agora.", "Que legal.",
        "Senta direito.", "I know.", "Peixe o safari.",
    ])
    func talk(first: String) {
        for second in ["Fecha a janela.", "Fecha o Safari.", "Abre o Terminal."] { #expect(!rescues(second, from: first), "\(second)") }
    }

    @Test("a piece of what was said", arguments: [
        ("Abre o Safari e procura passagens para Lisboa.", "Abre o Safari."), ("Open Safari and look for flights to Lisbon.", "Open Safari."),
        ("Ontem foi dia de cinema.", "Nova aba."),
    ])
    func aPiece(first: String, second: String) {
        #expect(grammar.doesAtOnce(second))
        #expect(!rescues(second, from: first))
    }

    @Test("not done at once, or it stops or answers something", arguments: ["Me explica esse gráfico.", "Now będzie.", "", "Pare.", "Sim.", "Confirmar.", "Cancelar.", "Stop."])
    func secondSaysNothingToDo(second: String) { #expect(!rescues(second, from: "Besser sagen.") && !rescues(second, from: "")) }

    @Test("a não that only the first one heard", arguments: [
        ("Não, nova já nela.", "Nova janela."), ("Don't, knew tap.", "New tab."), ("Jamais fecha a janela.", "Fecha a janela."),
    ])
    func denied(first: String, second: String) { #expect(!rescues(second, from: first)) }

    @Test func theReportSaysWhichStoodAndTheLinesDoNotSayTheWords() {
        var timeline = AgentTestVoiceTimeline()
        timeline.decided(.init(stood: .second, first: "Now będzie.", second: "Nova janela.", waited: .milliseconds(40), secondSound: .milliseconds(900)), atMs: 1_000)
        timeline.decided(.init(stood: .first, first: "Nova aba.", second: nil, waited: .zero, secondSound: .milliseconds(1_800)), atMs: 2_000)
        let report = timeline.report(options: .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .hold),
                                     recording: AgentTestWAV(samples: Array(repeating: 0, count: 16_000)), microphone: [])
        #expect(report.hearings?.map(\.stood) == [.apple, .chosen])
        #expect(report.hearings?.map(\.apple) == ["Nova janela.", nil])
        #expect(report.hearings?.map(\.appleSoundMs) == [900, 1_800])
        #expect(report.summary.contains("audio two hearings: 1000 ms stood=apple waited=40 ms apple read=true sound=900 ms"))
        #expect(!report.summary.joined().contains("janela"))
        #expect(AgentTestVoiceTimeline().report(options: .init(file: URL(fileURLWithPath: "/tmp/a.wav"), mode: .hold),
                                                recording: AgentTestWAV(samples: [0]), microphone: []).hearings == nil)
    }
}
