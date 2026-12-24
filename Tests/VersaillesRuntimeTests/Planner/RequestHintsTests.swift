import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What the planner is told only when the request needs it. No other request pays for it, and none changes the fixed text.
@Suite("Hints for the request at hand")
struct RequestHintsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -3 * 3600) ?? .gmt
        return calendar
    }()
    /// Thursday, 24 December 2026, 14:05 in São Paulo.
    private static let now = Date(timeIntervalSince1970: 1_798_131_900)

    private func note(_ request: String) -> String? { RequestHints.note(for: request, now: Self.now, calendar: Self.calendar) }

    @Test("Copying", arguments: ["copia o título", "Copie esse parágrafo.", "copia o link", "copy the headline"])
    func copying(_ request: String) { #expect(note(request)?.contains("cmd+c copies only what is selected") == true) }

    @Test("An address to be kept somewhere else", arguments: ["salva o link nas notas", "manda a url pro João", "Save the link in my notes.", "copy the link and paste it in the note"])
    func keepingTheAddress(_ request: String) { #expect(note(request)?.contains("first press cmd+l and press cmd+c, then open the app to keep it in and stop without done") == true) }

    @Test("A message to someone", arguments: [
        "escreve um e-mail pro Rafael", "encaminha pra Beatriz", "põe a Luísa em cópia", "responde esse email", "e-mail pra Ana",
        "write an email to Sam", "forward this to Ana", "cc Dana", "send an email about the meeting",
    ])
    func addressing(_ request: String) { #expect(note(request)?.contains("A name is enough in To and Cc") == true) }

    @Test("Someone called to an event", arguments: ["convida a Luísa", "Chama o Diego.", "invite Sam to it"])
    func inviting(_ request: String) { #expect(note(request)?.contains("type the name in its invitees field") == true) }

    @Test("A reminder with a day or an hour carries the day it is", arguments: [
        "me lembra de pagar o aluguel amanhã", "cria um lembrete pra hoje à noite", "me lembra às 9 de ligar pro banco", "me lembra daqui a vinte minutos",
        "me lembra ao meio-dia de almoçar", "remind me to call the bank tomorrow", "set a reminder for 6 pm", "remind me in ten minutes",
    ])
    func reminding(_ request: String) {
        #expect(note(request)?.contains("Now it is Thursday 2026-12-24, 14:05.") == true)
    }

    @Test("An event with a day or an hour is asked for its fields, and told no date to write after the person's", arguments: [
        "marca dentista na sexta às três da tarde", "Me marca uma consulta amanhã.", "cria uma reunião amanhã às dez", "agenda almoço com a Ana pra quinta",
        "book the dentist for Friday at three", "create a meeting tomorrow at ten", "please schedule lunch today",
    ])
    func scheduling(_ request: String) {
        #expect(note(request)?.contains("A new event must end with the title, the day and the hour") == true)
        #expect(note(request)?.contains("2026") == false)
    }

    @Test("At the start of the text", arguments: ["põe um título no começo", "escreve a data no início", "add a title at the top", "write the date at the beginning"])
    func atTheStart(_ request: String) { #expect(note(request)?.contains("press cmd+up, then type") == true) }

    @Test("Going up or down a page", arguments: [
        "desce até a tabela", "volta lá pro começo", "vai pro fim da página", "rola até os comentários", "scroll to the comments", "go back to the top", "go down a bit",
    ])
    func scrolling(_ request: String) { #expect(note(request)?.contains("scroll TARGET down, up, top or bottom") == true) }

    @Test("Any other request is asked as it always was", arguments: [
        "abre o primeiro", "faz uma cópia do arquivo", "tira uma cópia", "pega meio quilo de farinha", "lê esse e-mail", "procura o e-mail da Ana", "chama um táxi",
        "chama a atenção dele", "me lembra de comprar pão", "que dia é hoje", "volta pra aba da receita", "marca a segunda como lida",
        "marca o segundo", "abre a agenda de hoje", "põe um alarme pra amanhã", "o que eu marquei pra sexta", "set an alarm for seven", "mark the second one as done",
        "make a copy of this file", "read my last email", "find the email from Sam", "remind me to buy bread", "what day is it tomorrow", "go back to the recipe", "back up my files", "open the link",
    ])
    func nothingToSay(_ request: String) { #expect(note(request) == nil) }

    @Test("The hint goes after the request: the fixed text that is kept from round to round is the same, and nothing said is repeated")
    func fixedTextStays() {
        var builder = PlannerPromptBuilder()
        builder.calendar = Self.calendar
        func texts(_ request: String) -> [String] {
            var transcript = PlannerTestFixtures.transcript(request)
            transcript.updatedAt = Self.now
            return builder.makeRequest(transcript: transcript, snapshot: PlannerTestFixtures.snapshot()).messages.flatMap(\.content).compactMap { part in
                if case let .text(text) = part { text } else { nil }
            }
        }
        let plain = texts("abre a conta"), hinted = texts("me lembra de abrir a conta amanhã")
        #expect(plain.first == hinted.first)
        #expect(plain.count == 2 && hinted.count == 3)
        #expect(hinted.last?.hasPrefix("<runtime>") == true && hinted.last?.contains("conta") == false)
    }
}
