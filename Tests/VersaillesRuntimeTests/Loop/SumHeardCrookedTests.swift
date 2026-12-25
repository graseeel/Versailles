import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private let start = ContinuousClock.now
private func after(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(Int(seconds * 1000))) }

/// A conversation whose last exchange is a sum: `said`, and the answer to it, whoever gave it.
private func conversation(answered answer: String, to said: String = "Quanto é 20 vezes 90?", locale: String = "pt-BR") -> RecentConversation {
    let conversation = RecentConversation()
    let thread = conversation.thread(of: said, answered: answer, locale: locale, wakeWords: [])
    conversation.note(.init(said: said, outcome: .answered(answer), thread: thread), at: start)
    return conversation
}

private func conversation1800(_ locale: String = "pt-BR") -> RecentConversation {
    locale == "pt-BR" ? conversation(answered: "20 × 90 = 1.800") : conversation(answered: "20 × 90 = 1,800", to: "What is 20 times 90?", locale: locale)
}

@Suite("A sum that goes on, however it was heard")
struct SumHeardCrookedTests {
    @Test(arguments: [
        // As the recognizers wrote them.
        ("Em -720.", "1.800 − 720 = 1.080"), ("E - 720", "1.800 − 720 = 1.080"), ("-720", "1.800 − 720 = 1.080"), ("Emais 200.", "1.800 + 200 = 2.000"),
        ("E+200", "1.800 + 200 = 2.000"), ("E + 200.", "1.800 + 200 = 2.000"), ("E x 3", "1.800 × 3 = 5.400"), ("×2", "1.800 × 2 = 3.600"),
        ("E/4", "1.800 ÷ 4 = 450"), ("÷ 6", "1.800 ÷ 6 = 300"), ("Em menos 1,000.", "1.800 − 1.000 = 800"), ("menos 1,200", "1.800 − 1.200 = 600"),
        // Said in the way people say them.
        ("E menos 720", "1.800 − 720 = 1.080"), ("menos 720", "1.800 − 720 = 1.080"), ("menos uns 720", "1.800 − 720 = 1.080"), ("tira 720", "1.800 − 720 = 1.080"),
        ("tira 720 disso", "1.800 − 720 = 1.080"), ("menos 720 daí", "1.800 − 720 = 1.080"), ("ah, menos umas 500 aí", "1.800 − 500 = 1.300"),
        ("depois tira só 100", "1.800 − 100 = 1.700"), ("bota mais 150", "1.800 + 150 = 1.950"), ("põe mais 30", "1.800 + 30 = 1.830"),
        ("e soma mais 45 aí", "1.800 + 45 = 1.845"), ("beleza, menos 300 então", "1.800 − 300 = 1.500"), ("quanto fica menos 300?", "1.800 − 300 = 1.500"),
        ("mais 10%", "1.800 + 10% = 1.980"), ("e com mais 20%", "1.800 + 20% = 2.160"), ("com desconto de 10%", "1.800 − 10% = 1.620"),
        ("põe 10% de gorjeta", "1.800 + 10% = 1.980"), ("tira 10% disso daí", "1.800 − 10% = 1.620"), ("ok, acrescentando 5%", "1.800 + 5% = 1.890"),
        ("vezes dois", "1.800 × 2 = 3.600"), ("dividido por três", "1.800 ÷ 3 = 600"), ("e a metade disso", "1.800 ÷ 2 = 900"), ("e o dobro", "1.800 × 2 = 3.600"),
        ("e se fosse o triplo?", "1.800 × 3 = 5.400"), ("e um terço disso", "1.800 ÷ 3 = 600"), ("e por 4 partes?", "1.800 ÷ 4 = 450"),
        ("e por quatro pessoas?", "1.800 ÷ 4 = 450"), ("e dividido por 3 pessoas", "1.800 ÷ 3 = 600"), ("agora racha por cinco", "1.800 ÷ 5 = 360"),
        ("em 3 vezes dá quanto?", "1.800 ÷ 3 = 600"), ("e em 10x sem juros?", "1.800 ÷ 10 = 180"), ("parcelado em 12 vezes", "1.800 ÷ 12 = 150"),
        ("se for parcelado em 6, fica quanto?", "1.800 ÷ 6 = 300"), ("e menos 720 pra mim, tá?", "1.800 − 720 = 1.080"),
        ("que é o dobro?", "1.800 × 2 = 3.600"), ("to é menos 720", "1.800 − 720 = 1.080"), ("dividido entre 4", "1.800 ÷ 4 = 450"),
        ("vezes 1,000", "1.800 × 1.000 = 1.800.000"), ("e se eu tirar 720?", "1.800 − 720 = 1.080"), ("pode tirar 720?", "1.800 − 720 = 1.080"),
        ("me tira uns 300 aí", "1.800 − 300 = 1.500"), ("quanto fica em 3 vezes?", "1.800 ÷ 3 = 600"), ("e se eu parcelar em 4, quanto sai?", "1.800 ÷ 4 = 450"),
        ("dividido por 3, quanto dá pra cada um?", "1.800 ÷ 3 = 600"), ("e a metade do total?", "1.800 ÷ 2 = 900"), ("10% do total", "10% de 1.800 = 180"),
        ("e com o desconto de 15%?", "1.800 − 15% = 1.530"),
        ("dá 10% de gorjeta", "1.800 + 10% = 1.980"), ("dá 10% de desconto", "1.800 − 10% = 1.620"),
        ("fica quanto com 10% de desconto?", "1.800 − 10% = 1.620"), ("e, em 3 vezes?", "1.800 ÷ 3 = 600"), ("aí, tira 200", "1.800 − 200 = 1.600"),
    ])
    func inPortuguese(_ heard: String, _ told: String) async {
        let conversation = conversation1800()
        #expect(conversation.goesOn(heard, locale: "pt-BR", now: after(5)) == true)
        #expect(await conversation.answer(heard, locale: "pt-BR", now: after(5))?.text == told)
        // With no sum before, none of this is anything.
        #expect(await RecentConversation().answer(heard, locale: "pt-BR", now: after(5)) == nil)
    }

    @Test(arguments: [
        ("minus 720", "1,800 − 720 = 1,080"), ("and times two", "1,800 × 2 = 3,600"), ("half of that", "1,800 ÷ 2 = 900"), ("halve it", "1,800 ÷ 2 = 900"),
        ("and take off 10%", "1,800 − 10% = 1,620"), ("knock off 100", "1,800 − 100 = 1,700"), ("plus 15 percent tip", "1,800 + 15% = 2,070"),
        ("add another 200", "1,800 + 200 = 2,000"), ("split it between 4", "1,800 ÷ 4 = 450"),
        ("and then divide that by 6", "1,800 ÷ 6 = 300"), ("in 3 payments", "1,800 ÷ 3 = 600"), ("times 3 please", "1,800 × 3 = 5,400"),
        ("a quarter of that", "1,800 ÷ 4 = 450"), ("and 10% of that", "10% of 1,800 = 180"), ("can you take away 200?", "1,800 − 200 = 1,600"),
        ("split it between 3, how much each?", "1,800 ÷ 3 = 600"),
    ])
    func inEnglish(_ heard: String, _ told: String) async {
        let conversation = conversation1800("en-US")
        #expect(conversation.goesOn(heard, locale: "en-US", now: after(5)) == true)
        #expect(await conversation.answer(heard, locale: "en-US", now: after(5))?.text == told)
    }

    @Test(arguments: [
        "Menos barulho", "mais tarde", "e mais um café", "em 3 minutos eu vou", "vezes eu acho que não", "menos mal", "mais ou menos",
        "e mais dois amigos", "em duas horas", "por favor", "por cima", "tira a mesa", "bota a mesa", "é menos de 200?", "em 1 vez",
        "em 3 vezes com juros", "em três anos", "em menos de 10 minutos", "um quarto", "mais 10 segundos", "tira o casaco",
        // Asked of somebody in the room.
        "me dá mais um", "dá mais um", "fica mais um", "pode mais um?", "bota mais um", "põe mais uma", "me tira uma dúvida", "pode tirar o lixo",
        "bota mais dois", "me dá mais 10", "ah, mais um", "aí, mais um!", "bom, mais um",
        // A number that is read out loud.
        "11 98765-4321", "+5511987654321", "123.456.789-09", "4829 1537", "o telefone é 3322 1100", "mais 98765432",
    ])
    func whatIsNoSum(_ heard: String) async {
        let conversation = conversation1800()
        #expect(await conversation.answer(heard, locale: "pt-BR", now: after(5)) == nil)
    }

    @Test(arguments: ["mais uns dois?", "mais umas 30?"])
    func whatIsOfferedStaysOffered(_ heard: String) {
        #expect(conversation1800().goesOn(heard, locale: "pt-BR", now: after(5)) == false)
    }

    @Test func itGoesOnForTwoMinutesAndNoLonger() async {
        let conversation = conversation1800()
        #expect(await conversation.answer("Em -720.", locale: "pt-BR", now: after(120)) != nil)
        #expect(await conversation.answer("Em -720.", locale: "pt-BR", now: after(120.1)) == nil)
    }

    /// The model took the first sum, so its words are all there is to go on from.
    @Test(arguments: [
        ("1.800", "pt-BR", "1.800 − 720 = 1.080"), ("1.800.", "pt-BR", "1.800 − 720 = 1.080"), ("São 1.800.", "pt-BR", "1.800 − 720 = 1.080"),
        ("**1.800**", "pt-BR", "1.800 − 720 = 1.080"), ("20 vezes 90 é igual a 1.800.", "pt-BR", "1.800 − 720 = 1.080"),
        ("20 × 90 = 1.800.", "pt-BR", "1.800 − 720 = 1.080"), ("O resultado é 1.800.", "pt-BR", "1.800 − 720 = 1.080"),
        ("Isso dá uns 1.800.", "pt-BR", "1.800 − 720 = 1.080"), ("São R$ 1.800,00.", "pt-BR", "R$ 1.800,00 − R$ 720,00 = R$ 1.080,00"),
        ("That's 1,800.", "en-US", "1,800 − 720 = 1,080"), ("20 times 90 is 1,800.", "en-US", "1,800 − 720 = 1,080"),
        ("É de cerca de 1.800.", "pt-BR", "1.800 − 720 = 1.080"), ("São 1.800 no total.", "pt-BR", "1.800 − 720 = 1.080"),
    ])
    func aNumberTheModelAnsweredGoesOn(_ answer: String, _ locale: String, _ told: String) async {
        let conversation = conversation(answered: answer, to: "quanto dá vinte vezes noventa mais ou menos", locale: locale)
        #expect(conversation.goesOn("Em -720.", locale: locale, now: after(5)) == true)
        let next = await conversation.answer("Em -720.", locale: locale, now: after(5))
        #expect(next?.text == told)
        // What this Mac worked out from it is a sum like any other.
        #expect(next?.thread != nil)
    }

    @Test(arguments: [
        "Camberra.", "O Brasil tem 26 estados.", "São 14h30.", "Não sei dizer quanto é.", "Depende: 1.800 ou 2.000.",
        "O número é 4829 1537.", "O código é 4829.", "Seu pedido chega dia 24 de dezembro.",
        "A torre tem 330 metros. Foi inaugurada em 1889.", "Fica perto daqui. A distância é 30 km.", "É 482913.",
        "Pelo que os dados mais recentes sobre esse assunto mostram hoje, o total geral é 12.",
    ])
    func whatOnlyHasANumberInItDoesNot(_ answer: String) async {
        let conversation = conversation(answered: answer, to: "me conta uma coisa")
        #expect(await conversation.answer("menos 10", locale: "pt-BR", now: after(5)) == nil)
    }

    /// What was said, or what came back, is of a code.
    @Test(arguments: [("me passa o protocolo da entrega", "É 4829."), ("qual é o número da entrega", "O protocolo é 4829."), ("quatro um oito seis", "4186.")])
    func aCodeIsNoAmount(_ said: String, _ answer: String) async {
        let conversation = conversation(answered: answer, to: said)
        #expect(await conversation.answer("menos 10", locale: "pt-BR", now: after(5)) == nil)
        // It was kept: only the sum is refused.
        #expect(conversation.exchanges(now: after(5)).count == 1)
    }

    /// The first words of a report, through the whole loop: no model for any of them.
    @Test(arguments: [RequestOrigin.openMicrophone, .wakePhrase, .shortcut])
    func theWholeLoopGoesOn(origin: RequestOrigin) async {
        let room = ConversationTurnTests.Room()
        #expect(await room.say("que é 20 vezes 90.", origin: origin).answers.last == "20 × 90 = 1.800")
        room.time.advance(by: .seconds(8))
        #expect(await room.say("Em -720.", origin: origin).answers.last == "1.800 − 720 = 1.080")
        #expect(await room.say("e em 3 vezes, dá quanto?", origin: origin).answers.last == "1.080 ÷ 3 = 360")
        #expect(room.model.requests.isEmpty)
    }

    @Test func theWholeLoopGoesOnFromWhatTheModelAnswered() async {
        let room = ConversationTurnTests.Room(["# fact\nanswer \"1.800.\""])
        #expect(await room.say("quanto dá vinte vezes noventa mais ou menos").answers.last == "1.800.")
        #expect(await room.say("Em -720.", origin: .openMicrophone).answers.last == "1.800 − 720 = 1.080")
        #expect(await room.say("e o dobro?", origin: .openMicrophone).answers.last == "1.080 × 2 = 2.160")
        #expect(room.model.requests.count == 1)
    }
}

@Suite("A sum that lost its start")
struct ClippedSumTests {
    @Test(arguments: [
        ("que é 20 vezes 90.", "pt-BR", "20 × 90 = 1.800"), ("é 20 vezes 90", "pt-BR", "20 × 90 = 1.800"), ("20 vezes 90", "pt-BR", "20 × 90 = 1.800"),
        ("to é 15% de 80", "pt-BR", "15% de 80 = 12"), ("anto é 7 vezes 8?", "pt-BR", "7 × 8 = 56"), ("o que é 144 dividido por 12", "pt-BR", "144 ÷ 12 = 12"),
        ("dá 35 mais 17?", "pt-BR", "35 + 17 = 52"), ("são 12 vezes 12", "pt-BR", "12 × 12 = 144"), ("e quanto é 18 mais 25", "pt-BR", "18 + 25 = 43"),
        ("então, quanto é 9 vezes 9?", "pt-BR", "9 × 9 = 81"), ("e aí, 300 menos 45, quanto é?", "pt-BR", "300 − 45 = 255"),
        ("que é o dobro de 18", "pt-BR", "dobro de 18 = 36"), ("é metade de 90", "pt-BR", "metade de 90 = 45"),
        ("250 menos 10% dá quanto, hein?", "pt-BR", "250 − 10% = 225"), ("vinte vezes noventa dá", "pt-BR", "20 × 90 = 1.800"),
        ("at is 20 times 90", "en-US", "20 × 90 = 1,800"), ("is 15% of 80", "en-US", "15% of 80 = 12"), ("much is 12 plus 30", "en-US", "12 + 30 = 42"),
        ("so what is 9 times 9 then?", "en-US", "9 × 9 = 81"), ("10-2 igual a", "pt-BR", "10 − 2 = 8"),
    ])
    func itIsWorkedOut(_ heard: String, _ locale: String, _ told: String) {
        #expect(SpokenArithmetic.answer(heard, locale: locale)?.text == told)
    }

    @Test(arguments: [("1,000 mais 200", "1.000 + 200 = 1.200"), ("1,000,000 dividido por 4", "1.000.000 ÷ 4 = 250.000")])
    func thousandsMayComeWithAComma(_ heard: String, _ told: String) {
        #expect(SpokenArithmetic.answer(heard, locale: "pt-BR")?.text == told)
    }

    /// Said to no one by name, in a silent room, with nothing before.
    @Test(arguments: [
        ("que é 20 vezes 90.", "pt-BR"), ("é 20 vezes 90", "pt-BR"), ("20 vezes 90", "pt-BR"), ("to é 15% de 80", "pt-BR"), ("é metade de 90", "pt-BR"),
        ("que é o dobro de 18", "pt-BR"), ("dá 35 mais 17?", "pt-BR"), ("at is 20 times 90", "en-US"),
    ])
    func itIsForTheAssistant(_ heard: String, _ locale: String) {
        #expect(ConversationSentencesTests.passes(heard, locale: locale, nil))
    }

    @Test(arguments: [
        "é 10-12", "é 24/7", "é mais de 30", "é 20 mais velho que eu", "é menos de 200?", "são 2 para as 3", "é 1/2 de 2024",
        "um quarto de 12 metros", "é três quartos de 12 metros", "e mais 2", "dá mais 10", "é 50",
    ])
    func whatIsNoSumStays(_ heard: String) {
        #expect(SpokenArithmetic.answer(heard, locale: "pt-BR") == nil)
    }
}
