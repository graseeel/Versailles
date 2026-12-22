import Testing
@testable import VersaillesCore

@Suite("A request for later releases nothing now")
struct RequestTimingTests {
    static let putOff = [
        "não, manda amanhã", "manda amanhã", "envia mais tarde", "envia depois", "manda pro Beto depois do almoço", "send it tomorrow",
        "send it later", "reply to her tonight", "compra pra mim amanhã", "compra o livro semana que vem", "buy it next week",
        "paga a conta mais tarde", "transfere 50 reais pro Beto amanhã", "manda o relatório pra Ana na segunda", "manda daqui a pouco",
        "manda pro Beto em 10 minutos", "send it in an hour", "manda às 18h", "manda pro Beto, mas só amanhã", "manda pra amanhã", "manda pra depois", "manda oi pra Ana, melhor deixar pra depois",
        "envia pro Beto\nmanda amanhã", "envia pro Beto\nsó mais tarde", "encaminha pra equipe amanhã", "publica à noite",
        "abre o e-mail e responde amanhã", "amanhã manda pro Beto",
    ]
    @Test("the time says when to do it", arguments: putOff)
    func isPutOff(_ request: String) {
        #expect(RequestIntent(request).categories.isDisjoint(with: [.sendOrPublish, .payOrBuy]))
    }

    static let forNow: [(String, ConfirmationCategory)] = [
        ("manda pra Ana que amanhã não vou", .sendOrPublish), ("manda o relatório de amanhã pra Ana", .sendOrPublish),
        ("responde dizendo que mais tarde eu vejo", .sendOrPublish), ("manda até amanhã pro Beto", .sendOrPublish),
        ("envia agora, depois fecha", .sendOrPublish), ("lê o e-mail, depois responde", .sendOrPublish), ("manda agora o convite de amanhã", .sendOrPublish),
        ("send her the agenda for tomorrow", .sendOrPublish), ("manda amanhã\nagora manda", .sendOrPublish), ("escreve te vejo amanhã e envia", .sendOrPublish),
        ("manda oi pra Ana: até amanhã", .sendOrPublish), ("manda oi na segunda conversa", .sendOrPublish),
        ("compra ingresso pra amanhã", .payOrBuy), ("compra ingresso às 20h", .payOrBuy), ("reserva uma mesa amanhã às 20h", .payOrBuy),
        ("compra o livro e amanhã me lembra de ler", .payOrBuy), ("compra o livro", .payOrBuy),
    ]
    @Test("the time is what is sent or bought", arguments: forNow)
    func isForNow(_ request: String, _ category: ConfirmationCategory) {
        #expect(RequestIntent(request).categories.contains(category))
    }
}
