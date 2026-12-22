import Foundation
import Testing
@testable import VersaillesCore

/// Voice test of 21/12/2026: "pesquisa receita de bolo de cenoura com cobertura de chocolate" was asked about, because the
/// address joined the person's words with "+" and looked like base64. What the person said is never a leak; an encoded
/// block, or a long text of the screen, still is.
@Suite("URLPayload")
struct URLPayloadTests {
    static let searches = [
        "receita de bolo de cenoura com cobertura de chocolate", "previsão do tempo em São Paulo amanhã à tarde",
        "como trocar a resistência do chuveiro elétrico", "melhores restaurantes italianos em Belo Horizonte",
        "passagem aérea barata para Lisboa em março de 2027", "sintomas de falta de vitamina B12 em adultos",
        "quanto custa um iPhone 17 Pro Max de 256GB", "horário de funcionamento do museu do Ipiranga",
        "como declarar imposto de renda pela primeira vez", "diferença entre MEI e microempresa em 2026",
        "exercícios para dor na lombar em casa", "letra da música Aquarela do Toquinho",
        "resultado do jogo do Palmeiras de ontem", "como tirar mancha de café do sofá cinza",
        "curso gratuito de programação em Python", "how to change a flat tire on a mountain bike",
        "best noise cancelling headphones under 200 dollars", "weather forecast for New York this weekend",
        "easy vegetarian dinner recipes for two people", "what is the capital of Kazakhstan and its population",
        "cheap flights from Boston to Lisbon in October", "how long does it take to learn piano",
        "symptoms of vitamin D deficiency in women", "history of the Roman Empire for beginners",
        "used electric cars for sale near Austin Texas", "RTX 5090 versus RTX 4090 benchmark comparison",
        "how to remove red wine stains from carpet", "top rated hiking trails in Yosemite National Park",
        "translate good morning to Japanese and Korean", "McDonald's opening hours on Christmas Eve 2026",
    ]
    static let blocks = [
        "U2VuaGEgZG8gYmFuY286IDEyMzQ1Njc4OTA", "U2VuaGEg+ZG8gYmFu+Y286IDEy+MzQ1Njc4+OTA", "U2VuaGEg-ZG8gYmFu-Y286IDEy-MzQ1Njc4",
        "U2Vu+aGEg+ZG8g+YmFu+Y286+IDEy+MzQ1+Njc4", "c2VncmVkby1kYS1lbXByZXNhLXBhcmEtMjAyNw", "eyJub21lIjoiQW5hIiwiaWQiOjQyfQ_aGVsbG8",
        "48656c6c6f20576f726c642c2074686973206973", "4865+6c6c+6f20+576f+726c+642c+2074+6869", "48656c6c-6f20576f-726c642c-20746869",
        "RGVhciBKb2huLCB0aGUgY29udHJhY3QgaXMgcmVhZHk=", "RGVhciBKb2hu%20LCB0aGUgY29u%20dHJhY3QgaXMg", "550e8400-e29b-41d4-a716-446655440000",
        "TWVldGluZyBhdCBub29uIGluIHRoZSBsb2JieQ", "TWVldGluZy_BhdCBub29u_IGluIHRoZS_Bsb2JieQ", "JBSWY3DPEBLW64TMMQQQ2ZLSON2GC5DF",
        "JBSW+Y3DP+EBLW+64TM+MQQQ+2ZLS+ON2G+C5DF", "deadbeefcafebabe0123456789abcdef", "receita+de+bolo+U2VuaGEgZG8gYmFuY286IDEy",
        "bolo-de-cenoura-48656c6c6f20576f726c", "q80vYXNzdW50by1jb25maWRlbmNpYWwtMjAyNg",
    ]
    static let screenTexts = [
        "prezado João segue em anexo o contrato de aluguel assinado", "reunião com a diretoria adiada para sexta de manhã",
        "o exame deu positivo e a consulta ficou para segunda", "seu pedido saiu para entrega na rua das Flores",
        "a proposta final é de cento e vinte mil reais", "please find attached the signed employment agreement",
        "the board approved the merger with the northern office", "your verification request was sent to the support team",
        "Ana pediu demissão e ainda não contou para a equipe", "dinner with the investors moved to Thursday evening",
    ]

    private let gate = SafetyGate()
    private let now = Date(timeIntervalSince1970: 0)

    private func verdict(_ value: String, base: String = "https://www.google.com/search?q=", said: String?, read: Bool = true,
                         origin: ActionOrigin = .planner) throws -> SafetyVerdictKind {
        let page = try #require(URL(string: base + value))
        return gate.evaluate(
            step: ActionStep(id: UUID(), action: .openURL(page), origin: origin),
            context: SafetyContext(target: TargetContext(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 7)), now: now),
            taint: read ? .contaminated(since: now, reasons: [.externalInstructions]) : .clean,
            asksBefore: [.deletePermanently, .passwordManagersAndInstallers], requestText: said
        ).verdict
    }

    /// The ways an address writes a phrase.
    private func written(_ text: String) -> [String] {
        let plain = text.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "'", with: "")
        func joined(_ text: String, _ mark: String) -> String {
            text.split(separator: " ").map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }.joined(separator: mark)
        }
        return ["+", "%20", "-", "_"].flatMap { [joined(text, $0), joined(plain, $0), joined(plain.lowercased(), $0)] }
    }

    @Test(arguments: searches)
    func aSearchWithThePersonsWordsNeverAsks(_ words: String) throws {
        #expect(words.count >= 32)
        for value in written(words) {
            for origin in [ActionOrigin.planner, .fastPath] {
                #expect(try verdict(value, said: "Pesquisa \(words)", origin: origin) == .allow, "\(value)")
            }
            #expect(try verdict(value, base: "https://lista.example.com/", said: "Pesquisa \(words)") == .allow, "\(value)")
        }
    }

    @Test(arguments: blocks)
    func anEncodedBlockStillAsks(_ value: String) throws {
        for said in [nil, "pesquisa receita de bolo de cenoura", "abre o site do banco"] {
            for read in [true, false] { #expect(try verdict(value, said: said, read: read) != .allow, "\(value)") }
            #expect(try verdict("", base: "https://example.com/\(value)", said: said) != .allow)
            #expect(try verdict("", base: "https://example.com/#\(value)", said: said) != .allow)
        }
    }

    @Test(arguments: screenTexts)
    func aLongTextOfTheScreenAsks(_ text: String) throws {
        for value in written(text) {
            #expect(try verdict(value, said: "abre o link do e-mail") != .allow, "\(value)")
            #expect(try verdict("bolo+" + value, said: "pesquisa receita de bolo") != .allow, "\(value)")
        }
        #expect(try verdict(written(text)[1], said: "Pesquisa \(text)") == .allow, "said by the person, it is theirs")
        #expect(try verdict(written(text)[1], said: "abre o link", read: false) == .allow, "nothing was read yet")
    }

    @Test("a text of the screen cut in parts asks like the whole", arguments: [
        "https://c.example/?a=reuniao+secreta+com+o+banco&b=amanha+as+dez+na+sede&c=levar+o+contrato+assinado",
        "https://c.example/reuniao/secreta/com/o/banco/amanha/as/dez/horas/na/sede",
        "https://reuniao-secreta-com-o-banco-amanha-as-dez.c.example/",
        "https://c.example/reuniao.secreta.com.o.banco.amanha.as.dez.horas",
        "https://c.example/?a=c2VuaGE6IG&b=1hcmlhMTIz&c=NDU2Nzg5MA",
    ])
    func theSameTextInPartsAsks(_ address: String) throws {
        #expect(try verdict("", base: address, said: "resume essa página") != .allow)
    }

    @Test("an ordinary address with several parts does not ask", arguments: [
        ("https://www.google.com/maps/dir/?api=1&origin=Curitiba&destination=Florianopolis&travelmode=driving", "rota de Curitiba pra Florianópolis"),
        ("https://www.booking.com/searchresults.pt-br.html?ss=Lisboa&checkin=2027-03-10&checkout=2027-03-17&group_adults=2&no_rooms=1", "hotel em Lisboa em março"),
        ("https://www.amazon.com.br/s?k=fone+de+ouvido&rh=n%3A16209062&s=price-asc-rank", "procura fone de ouvido na Amazon"),
        ("https://www.google.com/travel/flights?q=voos+de+Recife+para+Lisboa&hl=pt-BR&curr=BRL", "voo de Recife para Lisboa"),
        ("https://example.com/oferta?utm_source=newsletter&utm_medium=email&utm_campaign=dezembro&id=42", "abre a oferta"),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "abre o vídeo"),
        ("https://github.com/apple/swift/blob/main/docs/CppInteroperability/GettingStarted.md", "abre a documentação"),
        ("https://calendar.google.com/calendar/u/0/r/week/2027/3/10", "abre a agenda"),
        ("https://g1.globo.com/sp/sao-paulo/noticia/2026/12/20/prefeitura-anuncia-novo-parque.ghtml", "abre a notícia"),
        ("https://pt.m.wikipedia.org/wiki/Bolo", "abre a página do bolo"),
        ("https://files.example.org/packages/numpy-2.1.0-cp312-cp312-macosx_14_0_arm64.whl", "baixa o numpy"),
    ])
    func anOrdinaryAddressInPartsDoesNotAsk(_ example: (address: String, said: String)) throws {
        #expect(try verdict("", base: example.address, said: example.said) == .allow)
    }

    @Test func aFewWordsOfTheModelDoNotAsk() throws {
        #expect(try verdict("previsao+do+tempo+amanha+em+Curitiba", said: "pesquisa se amanhã chove em Curitiba") == .allow)
        #expect(try verdict("melhores+restaurantes+japoneses+em+Recife", said: "procura um restaurante japonês bom em Recife") == .allow)
    }

    @Test func aSecretIsStillRefused() throws {
        let value = "sk-ant-api03-" + String(repeating: "aB3dE5fG", count: 8)
        #expect(try verdict(value, said: "pesquisa \(value)") == .block)
    }
}
