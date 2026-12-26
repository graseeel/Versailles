import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What the planner is told only when the request needs it. No other request pays for it, and none changes the fixed text.
@Suite("Hints for the request at hand")
struct RequestHintsTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo") ?? .gmt
        return calendar
    }()
    /// Thursday, 24 December 2026, 14:05 in São Paulo.
    private static let now = Date(timeIntervalSince1970: 1_798_131_900)

    private static let clock = "Now it is Thursday 2026-12-24, 14:05, America/Sao_Paulo, UTC-3."

    private func note(_ request: String) -> String? { RequestHints.note(for: request, on: .mac, now: Self.now, calendar: Self.calendar) }

    @Test("Copying", arguments: ["copia o título", "Copie esse parágrafo.", "copia o link", "copy the headline"])
    func copying(_ request: String) { #expect(note(request)?.contains("cmd+c copies only what is selected") == true) }

    @Test("An address to be kept somewhere else", arguments: ["salva o link nas notas", "manda a url pro João", "Save the link in my notes.", "copy the link and paste it in the note"])
    func keepingTheAddress(_ request: String) { #expect(note(request)?.contains("first press cmd+l and press cmd+c, then open the app to keep it in and stop without done") == true) }

    @Test("A message to someone", arguments: [
        "escreve um e-mail pro Rafael", "encaminha pra Beatriz", "põe a Luísa em cópia", "responde esse email", "e-mail pra Ana",
        "write an email to Sam", "forward this to Ana", "cc Dana", "send an email about the meeting",
    ])
    func addressing(_ request: String) { #expect(note(request)?.contains("A name is enough in To and Cc") == true) }

    /// The verb that has no "write" in it has the same fields to fill in. Whether sending was asked for is another matter: `OfferedAct` takes that
    /// from `writesToSomeone`, and "faz um e-mail" is no order to send it.
    @Test("A message that is made, put together or prepared is told the same, and is not taken as sent", arguments: [
        "faz um e-mail pro Rafael dizendo que eu atraso", "monta um e-mail pra Ana sobre a reunião", "prepara um email pra equipe", "faz aí um e-mail pra Beatriz",
        "rascunha um e-mail pro condomínio", "novo e-mail pra Ana", "make an email to Sam about the invoice", "put together an email to the team",
        "prepare a short email to Dana", "start an email to Sam", "new email to Sam",
    ])
    func aMessageThatIsMade(_ request: String) {
        #expect(note(request)?.contains("type each text into its own @eN, never with tab") == true)
        #expect(!RequestHints.writesToSomeone(RequestHints.words(request)))
    }

    @Test("What is made of a message, or with one, is no new message", arguments: [
        "make this email shorter", "faz um resumo do e-mail", "make a summary of the email", "faz uma lista de e-mails", "make the email bold",
        "faz uma assinatura de e-mail", "make an email signature", "faz esse e-mail ficar menor", "prepara a sala pra reunião",
    ])
    func notANewMessage(_ request: String) { #expect(note(request) == nil) }

    @Test("Someone called to an event", arguments: ["convida a Luísa", "Chama o Diego.", "invite Sam to it"])
    func inviting(_ request: String) { #expect(note(request)?.contains("type the name in its invitees field") == true) }

    @Test("A reminder with a day or an hour carries the day it is, in whatever words it is asked for", arguments: [
        "me lembra de pagar o aluguel amanhã", "cria um lembrete pra hoje à noite", "me lembra às 9 de ligar pro banco", "me lembra ao meio-dia de almoçar",
        "me lembra daqui a uma hora de tirar o bolo", "me avisa às seis que eu tenho que buscar a encomenda", "me chama daqui a vinte minutinhos pra ver o forno",
        "não me deixa esquecer da reunião de amanhã", "não deixa eu esquecer o bolo às cinco", "não posso esquecer da consulta na segunda", "me dá um toque na sexta",
        "me dá um alô às 4 pra eu sair", "amanhã às oito me avisa pra levar o casaco", "quero que você me avise na quinta que tem feira", "me cutuca às três pra eu ligar pro João",
        "me lembra daqui a três dias de pagar a conta", "me avisa mês que vem pra renovar o seguro", "me avisa em duas semanas que o prazo acaba", "me lembra em março de renovar o passaporte",
        "Oi Versailles, me avisa às seis de sair", "dá pra me avisar às seis de sair?", "remind me in two weeks to renew the passport", "remind me on March 3 to pay the rent",
        "avisa-me às nove que tem consulta", "me avisa quando der seis horas", "Versailles, me avisa às seis que eu tenho que sair",
        "remind me to call the bank tomorrow", "set a reminder for 6 pm", "don't let me forget to call Ann tomorrow at noon", "I can't forget the dentist on Monday",
        "nudge me at five to water the plants", "let me know at six that the cake is ready", "give me a shout at noon", "ping me at 3 to call Sam",
        "call me in twenty minutes to check the oven", "at eight remind me to take the pills", "can you remind me on Friday to send the invoice",
    ])
    func reminding(_ request: String) {
        #expect(note(request)?.hasPrefix(Self.clock + " This is a reminder, made in the Reminders app: open it, never a site.") == true)
        #expect(RequestHints.asksForAReminderInTime(RequestHints.words(request)))
    }

    @Test("A reminder for a day that is counted to, or named, has it worked out", arguments: [
        ("me lembra daqui a três dias de pagar a conta", "In 3 days it is Sunday 2026-12-27."), ("me lembra dia 5 de pagar o condomínio", "That day is Tuesday 2027-01-05."),
        ("me lembra na segunda, dia 28, de pagar o boleto", "That day is Monday 2026-12-28."), ("remind me on Monday the 28th to pay the rent", "That day is Monday 2026-12-28."),
        ("me avisa em duas semanas que o prazo acaba", "In 14 days it is Thursday 2027-01-07."), ("remind me on March 3 to pay the rent", "That day is Wednesday 2027-03-03."),
    ])
    func dayOfTheReminder(_ request: String, _ day: String) { #expect(note(request)?.hasSuffix(" " + day) == true, "\(note(request) ?? "")") }

    @Test("A reminder with no time is told where it lives, and no hour", arguments: [
        "me lembra de comprar pão", "não me deixa esquecer de comprar leite", "cria um lembrete pra comprar ração", "novo lembrete: regar as plantas",
        "me lembra que o Beto vem jantar", "preciso lembrar de regar as plantas", "remind me to buy bread", "remind me later to call Sam", "don't let me forget the keys",
        "add a reminder to call Sam",
    ])
    func remindingOfNoHour(_ request: String) {
        #expect(note(request) == "This is a reminder, made in the Reminders app: open it, never a site. Never say you cannot.")
        #expect(!RequestHints.asksForAReminderInTime(RequestHints.words(request)))
    }

    @Test("So many minutes with nothing said to remember is a timer, and waking up is an alarm", arguments: [
        ("me lembra daqui a vinte minutos", "timer"), ("me avisa daqui a dez minutos", "timer"), ("me chama daqui a meia hora", "timer"), ("me avisa daqui a uma horinha", "timer"),
        ("me dá um toque daqui a quinze minutos", "timer"), ("me acorda daqui a vinte minutos", "timer"), ("remind me in ten minutes", "timer"),
        ("let me know in ten minutes", "timer"), ("ping me in half an hour", "timer"), ("wake me up in twenty minutes", "timer"),
        ("me acorda às sete", "alarm"), ("me acorda amanhã às seis e meia", "alarm"), ("wake me up at seven", "alarm"), ("can you wake me up tomorrow at six", "alarm"),
    ])
    func timersAndAlarms(_ request: String, _ kind: String) {
        #expect(note(request)?.contains("\(kind) of the Clock app: open it, never a site") == true)
        #expect(!RequestHints.asksForAReminderInTime(RequestHints.words(request)), "the end of the request asks for no date of a timer")
    }

    @Test("The hour that was taken back does not count", arguments: [
        "me avisa às cinco, não, às seis, que eu tenho que sair", "me lembra na quinta, aliás, na sexta de pagar o aluguel", "marca dentista na sexta às três, quer dizer, às quatro",
        "me acorda às sete não às oito", "remind me at 3, no, make it 4, to call Sam", "wake me up at six, sorry, seven",
    ])
    func theLastHourCounts(_ request: String) { #expect(note(request)?.contains("only the last one counts") == true) }

    @Test("One hour said against another is no slip", arguments: [
        "me avisa às 5 e não às 6", "me lembra na segunda, não na terça, de pagar", "me lembra na segunda que não tem aula na terça", "remind me on Monday, not on Tuesday",
    ])
    func bothHoursStand(_ request: String) { #expect(note(request)?.contains("only the last one counts") == false) }

    @Test("Told, asked of somebody else, or waiting for something: no reminder", arguments: [
        "me avisa quando terminar", "me avisa quando o download acabar", "me avisa se chegar e-mail da Ana hoje", "me avisa assim que ela responder", "me avisa se chover amanhã",
        "me avisa quando ela chegar amanhã", "me acorda às seis se chover",
        "me chama de Ana", "me chama de Segunda", "me chama um táxi às seis", "ela me avisou ontem", "a Ana me avisa amanhã", "não me avisa amanhã", "avisa a Ana que a festa é às seis",
        "me avisa que horas é o jogo hoje", "me avisa o placar de hoje", "essa música me lembra a praia", "me lembra quem é o autor", "diz pra Ana me chamar às oito",
        "apaga o lembrete de amanhã", "mostra meus lembretes de hoje", "a Ana me chamou às oito", "põe um alarme pra amanhã",
        "let me know when it's done", "let me know when she gets here tomorrow", "let me know if Sam writes today", "call me Ana", "call me a cab at six", "let me know what time it starts tomorrow", "tell Ana to call me at six",
        "play wake me up", "don't wake me up tomorrow", "she reminded me yesterday", "this reminds me of the beach", "delete tomorrow's reminder", "set an alarm for seven",
    ])
    func noReminder(_ request: String) { #expect(RequestHints.later(RequestHints.words(request)) == nil && note(request)?.contains("remind") != true) }

    @Test("An event with a day or an hour is asked for its fields, and told no date to write after the person's", arguments: [
        "marca dentista na sexta às três da tarde", "Me marca uma consulta amanhã.", "cria uma reunião amanhã às dez", "agenda almoço com a Ana pra quinta",
        "book the dentist for Friday at three", "create a meeting tomorrow at ten", "please schedule lunch today",
    ])
    func scheduling(_ request: String) {
        #expect(note(request)?.contains("A new event must end with the title, the day and the hour") == true)
        #expect(note(request)?.contains("2026") == false)
    }

    @Test("The hour, the date and what counts from them carry the clock, with its place", arguments: [
        "que horas são", "que horas são em Tóquio e em Lisboa", "que dia é hoje", "que dia da semana é hoje", "qual a data de hoje", "que dia é amanhã", "daqui a duas semanas é que dia",
        "quanto falta pro ano novo", "quanto tempo falta pras seis", "quantos dias faltam pro Natal", "já passou das três", "já é tarde pra ligar pro Japão", "que dia cai o Natal",
        "hoje é feriado", "em que ano estamos", "what time is it", "what time is it in Tokyo", "what day is it tomorrow", "what's the date today", "what's today's date",
        "how long until midnight", "how many days until Christmas", "is it too late to call Tokyo", "is it past three yet", "is today Friday", "what day does Christmas fall on",
    ])
    func tellingTheTime(_ request: String) { #expect(note(request)?.hasPrefix(Self.clock + " So you know the hour and the day") == true) }

    @Test("The hour in UTC is there to count another place from")
    func hourOfAnotherPlace() {
        #expect(note("que horas são em Lisboa e em Nova York")?.hasSuffix("The hour of another place is Thursday 17:05 UTC plus its own offset today.") == true)
        // Already tomorrow in UTC.
        let night = RequestHints.note(for: "what time is it in Tokyo and in Paris", on: .mac, now: Self.now.addingTimeInterval(9 * 3600), calendar: Self.calendar)
        #expect(night?.contains("Thursday 2026-12-24, 23:05, America/Sao_Paulo") == true && night?.contains("is Friday 02:05 UTC") == true)
    }

    @Test("The weekday of a day counted to, or named, is worked out here", arguments: [
        ("daqui a dez dias é que dia da semana?", "In 10 days it is Sunday 2027-01-03."), ("que dia vai ser daqui a duas semanas", "In 14 days it is Thursday 2027-01-07."),
        ("que dia foi há três dias", "3 days ago it was Monday 2026-12-21."), ("what day of the week was it three days ago?", "3 days ago it was Monday 2026-12-21."),
        ("what day is it 45 days from now", "In 45 days it is Sunday 2027-02-07."), ("what day will it be in a week", "In 7 days it is Thursday 2026-12-31."),
        ("que dia da semana cai o dia 15 de março", "That day is Monday 2027-03-15."), ("15 de março cai em que dia da semana?", "That day is Monday 2027-03-15."),
        ("que dia da semana cai o primeiro de maio", "That day is Saturday 2027-05-01."), ("que dia da semana caiu 7 de setembro de 1822", "That day is Saturday 1822-09-07."),
        ("what day is March 15th", "That day is Monday 2027-03-15."), ("what day was July 4 2026", "That day is Saturday 2026-07-04."),
        ("dia 15 cai em que dia da semana?", "That day is Friday 2027-01-15."), ("what day is the 31st", "That day is Thursday 2026-12-31."),
        ("que dia da semana foi dia 25", "That day is Wednesday 2026-11-25."), ("que dia da semana cai 24 de dezembro", "That day is Thursday 2026-12-24."), ("que dia da semana foi 24 de março", "That day is Tuesday 2026-03-24."),
    ])
    func weekdayAsked(_ request: String, _ day: String) { #expect(note(request)?.hasSuffix(" " + day) == true, "\(note(request) ?? "")") }

    @Test("No day is worked out where none is counted to", arguments: ["quantos dias faltam pro Natal", "que dia é hoje", "que dia da semana cai 31 de fevereiro", "que dia da semana cai 31 de fevereiro de 2027",
        "how many days until March",
    ])
    func noDayAsked(_ request: String) { #expect(note(request)?.hasSuffix("with no search.") == true, "\(note(request) ?? "")") }

    @Test("The place of the clock is the one of this Mac, in hours and minutes from UTC")
    func placeOfTheClock() {
        func clock(_ zone: String, _ kind: Calendar.Identifier = .gregorian) -> String? {
            var calendar = Calendar(identifier: kind)
            calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
            return RequestHints.note(for: "que horas são", on: .mac, now: Self.now, calendar: calendar)
        }
        #expect(clock("Asia/Kolkata")?.hasPrefix("Now it is Thursday 2026-12-24, 22:35, Asia/Kolkata, UTC+5:30.") == true)
        #expect(clock("America/St_Johns")?.hasPrefix("Now it is Thursday 2026-12-24, 13:35, America/St_Johns, UTC-3:30.") == true)
        #expect(clock("Asia/Tokyo", .japanese)?.hasPrefix("Now it is Friday 2026-12-25, 02:05, Asia/Tokyo, UTC+9.") == true, "the year the model knows")
    }

    @Test("When something else is, how long it takes, or a date to be written: no clock", arguments: [
        "que horas é o jogo", "que horas começa o filme", "que dia é o show", "quanto falta pro download", "que horas o mercado fecha", "que horas são no relógio da foto",
        "quanto tempo leva pra cozinhar feijão", "já terminou ou ainda falta muito", "how long to boil an egg", "how long is this movie", "what time does the store close",
        "leave out the date", "tell Ana to change the date",
    ])
    func noClock(_ request: String) { #expect(note(request) == nil) }

    @Test("What only the person has is looked for where it is kept, never on the web", arguments: [
        "Chegou e-mail novo?", "que horas a Ana combinou comigo?", "que horas é a minha reunião mesmo?", "procura o e-mail da Ana", "o que eu marquei pra sexta", "o que eu tenho amanhã",
        "que compromissos eu tenho amanhã", "lê minha última mensagem", "any new mail?", "did Sam write back?", "find the email from Sam", "when is my next flight",
        "what do I have tomorrow", "read my last email", "check my calendar for tomorrow",
    ])
    func theirThings(_ request: String) { #expect(note(request)?.hasPrefix("This is about the user's own things, which the web does not have: never search there.") == true) }

    /// Told to answer, or to open the Calendar, the model leaves undone what was asked.
    @Test("Something of theirs that is only named in an order is no question about it", arguments: [
        "abre o link que a Ana me mandou", "clica no link que ela me enviou", "apaga o e-mail que a loja me mandou", "avisa a Ana que a nossa reunião já acabou", "fecha minhas notas quando terminar",
        "open the link Sam sent me", "delete the email they sent me", "ask Tom when our meeting is", "tell Mark that my flight is delayed",
        "Versailles, abre o link que a Ana me mandou", "você pode abrir o link que a Ana me mandou",
        "diz pra Ana que a nossa reunião já acabou", "fala à minha mãe que a nossa reunião já acabou",
    ])
    func theirThingsInAnOrder(_ request: String) { #expect(note(request) == nil) }

    @Test("The day and the hour to be written or sent come with the clock, and with no order to say them", arguments: [
        "escreve a data de hoje aqui", "põe a data de hoje no título", "manda uma mensagem pro Beto dizendo que já é muito tarde", "put today's date in the title",
    ])
    func theHourInAnOrder(_ request: String) { #expect(note(request)?.contains(Self.clock) == true && note(request)?.contains("tell it with answer") == false) }

    @Test("Asked of the app in an order, they are told", arguments: [
        "fala pra mim que horas são", "fala aí a data de hoje", "diz a data de hoje pra mim", "conta quantos dias faltam pro Natal", "calcula quanto falta pro Natal",
        "show me what time it is", "tell us what time it is", "give me today's date",
    ])
    func theHourAskedOfTheApp(_ request: String) { #expect(note(request)?.contains("tell it with answer") == true) }

    @Test("What has a date to be looked up, or no date, is not counted from the clock", arguments: [
        "que dia cai o carnaval ano que vem", "quanto tempo falta pro jogo começar", "quanto falta pra bater a meta", "quanto falta pra completar cem reais", "how long until the meeting",
        "is today's meeting cancelled",
    ])
    func nothingToCount(_ request: String) { #expect(note(request)?.contains("tell it with answer") != true) }

    @Test("Words to write that sound like a reminder are written", arguments: [
        "escreve me avisa às cinco que eu desço", "Versailles, escreve me avisa às cinco que eu desço", "escreve me lembra amanhã de levar o livro", "digita não me deixa esquecer do bolo", "write call me at five", "write remind me tomorrow about the cake",
    ])
    func aReminderInTheText(_ request: String) {
        #expect(RequestHints.later(RequestHints.words(request)) == nil && note(request)?.contains("To write is not to send") == true)
    }

    @Test func aReminderToBeWrittenIsMadeInItsApp() {
        let hint = note("escreve um lembrete pra amanhã às nove: ligar pro banco")
        #expect(hint?.contains("made in the Reminders app") == true && hint?.contains("the field with the focus") == false)
    }

    @Test("The day of what is to be remembered is not the day of the reminder", arguments: [
        "me lembra amanhã de pagar o boleto do dia 15", "me lembra às oito de ligar pro pessoal da festa do dia 20", "me lembra na segunda de ver as fotos do 7 de setembro",
        "remind me tomorrow to send the notes from the 15th",
    ])
    func theDayInTheTitle(_ request: String) { #expect(note(request)?.contains(Self.clock) == true && note(request)?.contains("That day is") == false) }

    @Test("The way to a place is shown by Maps", arguments: [
        "Como eu chego na rodoviária?", "traça a rota até o aeroporto", "como faço pra chegar no centro", "qual o melhor caminho pra casa", "quanto tempo daqui até a rodoviária",
        "how do I get to the station?", "directions to the museum", "what's the fastest way home", "how far is the airport from here",
    ])
    func directions(_ request: String) { #expect(note(request)?.contains("open-url https://maps.apple.com/?daddr=NAME+OF+PLACE") == true) }

    @Test("The way inside an app, or on another map, is not", arguments: [
        "como eu chego nas configurações", "como chego no fim da página", "como eu chego nessa conclusão", "como ir pra próxima aba", "qual o caminho do arquivo",
        "traça a rota até o aeroporto no Waze", "como volto pra versão antiga", "como chegar a 10 mil inscritos", "quanto tempo daqui até o Natal", "copia o caminho pra área de transferência",
        "how do I get to the settings", "how do I get to the next level", "how to get to the top of the page", "how do I get to sleep faster", "how do I get to know people",
        "stop at the bakery on the way home",
        "qual o caminho pra exportar em PDF", "me mostra o caminho pra trocar a senha", "como chego na parte dos comentários", "como eu vou pra segunda coluna aqui", "como chego na lixeira",
        "how do I get to my account", "how do I get to the trash",
    ])
    func noPlace(_ request: String) { #expect(note(request)?.contains("maps") != true) }

    @Test("A file is renamed without its extension", arguments: [
        "renomeia o contrato pra contrato assinado", "troca o nome da foto pra praia", "muda o nome do arquivo pra proposta", "renomeia a nota fiscal pra nota de dezembro",
        "renomeia o contrato pra lista de preços", "rename the file to final report", "rename budget to budget 2027", "change the name of the photo to beach",
    ])
    func renaming(_ request: String) { #expect(note(request)?.contains("type only the new name, with no extension (the Finder keeps it)") == true) }

    @Test("What is no file, and the extension itself, are renamed as they always were", arguments: [
        "muda a extensão pra txt", "troca o nome do grupo", "renomeia a conversa pra trabalho", "renomeia a nota pra compras", "muda meu nome", "troca o nome do contato",
        "rename the tab", "rename the variable", "rename the title to Tides", "change my name to Sam",
    ])
    func noFile(_ request: String) { #expect(note(request) == nil) }

    /// Told nothing, the model finds the day by itself, and writes "amanhã, quinta-feira"; told only the date, it writes that.
    @Test("A text with a day, a month or an hour comes with today's date, and with the rule to write what was said", arguments: [
        "Escreve um aviso pros moradores dizendo que a água vai faltar na quinta", "faz um comunicado pra equipe que a reunião mudou pra sexta", "escreve um e-mail pro Rafael falando que entrego amanhã",
        "manda uma mensagem pra Bia dizendo que o almoço é ao meio-dia", "avisa a Ana que ontem chegou um pacote", "redija um convite pra festa em março", "responde que segunda às 10 eu posso",
        "ô, bota aí um recado pro porteiro: hoje não tem entrega", "monta um texto pro grupo dizendo que dia 3 de maio tem mutirão", "diz pra Ana que eu chego às oito", "Versailles, escreva um bilhete pra faxineira vir no sábado",
        "write a notice that the water will be off on Thursday", "text Mia that dinner is at 8", "tell Sam the invoice is due tomorrow", "draft an announcement that the gym reopens in May",
        "let Sam know I'm back on Friday", "make a sign saying we are closed today", "reply that yesterday was fine",
        "abre as notas e escreve um aviso que a água falta na quinta", "quero mandar uma mensagem pra Bia: amanhã eu chego cedo", "open Notes and write that the plumber comes on Monday",
    ])
    func datesAsSaid(_ request: String) throws {
        let hint = try #require(note(request))
        #expect(hint.contains("Today is Thursday 2026-12-24") && hint.contains("names days, dates and hours only as the user did"))
        // A question about the hour has the clock, and this is none.
        #expect(!hint.contains("Now it is"))
    }

    @Test("With no day in it, or with nothing to be written, no date is told", arguments: [
        "escreve um aviso pros moradores dizendo que a água vai faltar", "escreve pra ela que eu chego mais tarde", "escreve um e-mail pro Marco", "faz um texto sobre o dia das mães", "abre a agenda de hoje",
        "toca a música de sexta", "o que eu tenho amanhã", "me diz se quinta é feriado", "let me know when the store opens tomorrow", "write a note that she may come", "tell me what is on Friday",
        "marca dentista na sexta às três", "me lembra amanhã de pagar a luz", "faz um backup hoje", "abre a mensagem que a Ana mandou na quinta", "read the text from Friday", "open the post from yesterday",
    ])
    func noDateToldOf(_ request: String) { #expect(note(request)?.contains("Today is") != true) }

    @Test("Asked for the date itself, the model works it out", arguments: ["escreve a data de hoje aqui", "write today's date here"])
    func theDateItself(_ request: String) { #expect(note(request)?.contains("only when they ask for the date itself") == true) }

    /// The model that only writes sees no screen and gets no hints: the same line goes after the words, and what comes before them stays.
    @Test func theWriterIsToldTheSame() {
        var writer = DirectTextWriter(fastPath: FastPathEngine(), generator: nil)
        (writer.now, writer.calendar) = ({ Self.now }, Self.calendar)
        let asked = "escreve um aviso dizendo que a água vai faltar na quinta"
        #expect(writer.dated(asked).hasPrefix(asked + "\n\n<runtime>\nToday is Thursday 2026-12-24"))
        #expect(writer.dated("escreve um aviso dizendo que a água vai faltar") == "escreve um aviso dizendo que a água vai faltar")
        let plain = DirectTextWriter.request(instruction: asked, locale: "pt-BR"), dated = DirectTextWriter.request(instruction: writer.dated(asked), locale: "pt-BR")
        #expect(plain.messages.first?.content == dated.messages.first?.content)
    }

    @Test("At the start of the text", arguments: ["põe um título no começo", "escreve a data no início", "add a title at the top", "write the date at the beginning"])
    func atTheStart(_ request: String) { #expect(note(request)?.contains("press cmd+up, then type") == true) }

    @Test("The answer is what is written down", arguments: [
        "anota quanto custa a obra e quem escreveu", "Anota aí que horas começa.", "anota na nota quem ganhou", "põe na minha lista quando termina", "anota o que falta comprar",
        "Versailles, anota quanto custa a obra", "jot down when it starts", "write down who wrote it", "make a note of how much it costs", "add to my note where it is",
    ])
    func answering(_ request: String) { #expect(note(request)?.contains("is the answer, never the question") == true) }

    @Test("Asked to write, it does not send, and types no order about the text", arguments: [
        "escreve pra ela que eu chego mais tarde", "Escreve aí que eu topo, mas não manda", "escreve o total", "digita oi, tudo bem?", "escreve quem avisa amigo é",
        "write her that I'm running late", "type the total", "write I'm in, but don't send it",
    ])
    func writing(_ request: String) {
        #expect(note(request)?.contains("To write is not to send") == true && note(request)?.contains("never the question") == false)
    }

    @Test("With no field in focus, it is told to find one before it types", arguments: ["escreve oi, tudo bem?", "digita comprar pão", "anota quanto custa a obra", "write the total", "jot down when it starts"])
    func noFieldInFocus(_ request: String) {
        func texts(_ focused: Bool) -> String {
            let field = ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", label: "Mensagem", frame: Rect(x: 0, y: 0, width: 300, height: 40), isFocused: focused)
            let snapshot = AccessibilitySnapshot(app: AppRef(name: "Conversa", pid: 9), elements: [field], capturedAt: Self.now, focusedElement: focused ? field.id : nil)
            return PlannerPromptBuilder().makeRequest(transcript: PlannerTestFixtures.transcript(request), snapshot: snapshot).messages.flatMap(\.content)
                .compactMap { part in if case let .text(text) = part { text } else { nil } }.joined()
        }
        #expect(texts(false).contains("No listed field has the focus") && !texts(true).contains("No listed field has the focus"))
    }

    @Test("Going up or down a page", arguments: [
        "desce até a tabela", "volta lá pro começo", "vai pro fim da página", "rola até os comentários", "scroll to the comments", "go back to the top", "go down a bit",
    ])
    func scrolling(_ request: String) { #expect(note(request)?.contains("scroll TARGET down, up, top or bottom") == true) }

    @Test("Any other request is asked as it always was", arguments: [
        "abre o primeiro", "faz uma cópia do arquivo", "tira uma cópia", "pega meio quilo de farinha", "lê esse e-mail", "chama um táxi",
        "chama a atenção dele", "volta pra aba da receita", "marca a segunda como lida",
        "marca o segundo", "abre a agenda de hoje", "põe um alarme pra amanhã", "set an alarm for seven", "mark the second one as done",
        "make a copy of this file", "go back to the recipe", "back up my files", "open the link",
        "anota que a reunião mudou", "anota: quando chover, fechar a janela", "anota quando der", "anota comprar pão", "quanto custa a obra", "escreve um poema sobre o mar", "escreve mais", "write a poem", "põe a música que ele gosta",
        "jot down buy milk", "write down: who dares wins", "take a note when you can", "when does it start",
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
