import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private let start = ContinuousClock.now
private func after(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(Int(seconds * 1000))) }

/// Words said one after the other, each answered here and kept, as the loop does it.
private struct Talk {
    let conversation = RecentConversation(), locale: String

    /// The first sum is worked out here.
    init(_ first: String, _ locale: String = "pt-BR") {
        self.locale = locale
        guard let sum = SpokenArithmetic.answer(first, locale: locale) else { return }
        keep(first, sum.text, conversation.thread(of: first, answered: sum.text, locale: locale, wakeWords: []))
    }

    /// The model took the question.
    init(model answer: String, to question: String, _ locale: String = "pt-BR") {
        self.locale = locale
        keep(question, answer, conversation.thread(of: question, answered: answer, locale: locale, wakeWords: []))
    }

    private func keep(_ said: String, _ told: String, _ thread: RecentConversation.Thread?) {
        conversation.note(.init(said: said, outcome: .answered(told), thread: thread), at: start)
    }

    func say(_ said: String) async -> String? {
        guard let told = await conversation.answer(said, locale: locale, now: after(1)) else { return nil }
        keep(said, told.text, told.thread)
        return told.text
    }

    /// "20 vezes 90 | em 10 vezes": the first is a sum, and the others are said after it.
    static func through(_ words: String, _ locale: String = "pt-BR") async -> (talk: Talk, last: String?) {
        let said = words.components(separatedBy: " | "), talk = Talk(said[0], locale)
        var last: String?
        for next in said.dropFirst() { last = await talk.say(next) }
        return (talk, last)
    }

    func isForIt(_ said: String) -> Bool? { conversation.goesOn(said, locale: locale, now: after(5)) }
}

@Suite("A sum that can be read two ways")
struct SumReadTwoWaysTests {
    /// Another number for the last step starts where that one did, and the sum shown says so.
    @Test(arguments: [
        ("Quanto é 20 vezes 90? | em 10 vezes dá quanto? | e em 12 vezes?", "1.800 ÷ 12 = 150"),
        ("Quanto é 20 vezes 90? | em 10 vezes dá quanto? | e em 12?", "1.800 ÷ 12 = 150"),
        ("Quanto é 20 vezes 90? | em 10 vezes dá quanto? | e se for em 6 vezes?", "1.800 ÷ 6 = 300"),
        ("Quanto é 20 vezes 90? | em 10 vezes | e em 12 vezes? | agora em 6x", "1.800 ÷ 6 = 300"),
        ("600 reais vezes 3 | parcelado em 10 | e parcelado em 12?", "R$ 1.800,00 ÷ 12 = R$ 150,00"),
        ("100 dividido por 3 | e por 4?", "100 ÷ 4 = 25"), ("100 dividido por 3 | e por 4 pessoas?", "100 ÷ 4 = 25"),
        ("100 dividido por 3 | e por quatro? | e por 5?", "100 ÷ 5 = 20"), ("20 vezes 90 | racha em 3 | e em 4?", "1.800 ÷ 4 = 450"),
        ("20 vezes 30 dividido por 4 | e por 5?", "600 ÷ 5 = 120"), ("100 dividido por 3 | tá, e pra 5?", "100 ÷ 5 = 20"),
        ("200 com 10% de desconto | e com 15%?", "200 − 15% = 170"), ("200 com 10% de desconto | e com 15% de desconto?", "200 − 15% = 170"),
        ("200 reais menos 10% | e se fosse 20 por cento?", "R$ 200,00 − 20% = R$ 160,00"), ("200 com 10% de desconto | e 5%? | e com 20%?", "200 − 20% = 160"),
        ("50 com 10% de gorjeta | e com 15% de gorjeta?", "50 + 15% = 57,5"), ("50 com 10% de gorjeta | e com 20%?", "50 + 20% = 60"),
        ("1000 com 2% de juros | e com 3%?", "1.000 + 3% = 1.030"),
        ("15% de 80 | e 20%?", "20% de 80 = 16"), ("20 vezes 90 | com 10% de desconto | e com 15%?", "1.800 − 15% = 1.530"),
        ("metade de 37 | e o dobro?", "37 × 2 = 74"), ("o dobro de 18 | e o triplo?", "18 × 3 = 54"),
    ])
    func anotherNumberTakesThePlaceOfTheLast(_ words: String, _ told: String) async {
        #expect(await Talk.through(words).last == told)
    }

    @Test(arguments: [
        ("What is 20 times 90? | in 10 payments | and in 12?", "1,800 ÷ 12 = 150"), ("What is 20 times 90? | in 10 payments | what about in 12 payments?", "1,800 ÷ 12 = 150"),
        ("100 divided by 3 | and by 4?", "100 ÷ 4 = 25"), ("600 divided by 3 | and between 4?", "600 ÷ 4 = 150"),
        ("200 with 10% off | and with 15%?", "200 − 15% = 170"), ("200 with 10% off | how about 20% off?", "200 − 20% = 160"),
        ("50 dollars with a 10 percent tip | and with a 20 percent tip?", "US$ 50.00 + 20% = US$ 60.00"), ("15% of 80 | what about 20%?", "20% of 80 = 16"),
    ])
    func soItDoesInEnglish(_ words: String, _ told: String) async {
        #expect(await Talk.through(words, "en-US").last == told)
    }

    /// Said as what comes next, it goes on from the result.
    @Test(arguments: [
        ("100 dividido por 3 | agora divide por 4", "33,3333 ÷ 4 ≈ 8,3333"), ("100 dividido por 3 | divide isso por 4", "33,3333 ÷ 4 ≈ 8,3333"),
        ("100 dividido por 4 | dividido por 5", "25 ÷ 5 = 5"), ("200 com 10% de desconto | mais 15% de desconto", "180 − 15% = 153"),
        ("200 com 10% de desconto | e com mais 15% de desconto?", "180 − 15% = 153"), ("200 com 10% de desconto | menos 15%", "180 − 15% = 153"),
        ("200 com 10% de desconto | em 3 vezes", "180 ÷ 3 = 60"), ("200 com 10% de desconto | tira 15% disso", "180 − 15% = 153"),
        ("200 mais 10% | mais 10%", "220 + 10% = 242"), ("15% de 80 | e 20% disso?", "20% de 12 = 2,4"), ("metade de 37 | o dobro disso", "18,5 × 2 = 37"),
        ("metade de 1800 | e em 3 vezes?", "900 ÷ 3 = 300"), ("100 dividido por 4 | mais 50", "25 + 50 = 75"), ("100 dividido por 4 | e o dobro?", "25 × 2 = 50"),
    ])
    func theNextStepGoesOnFromTheResult(_ words: String, _ told: String) async {
        #expect(await Talk.through(words).last == told)
    }

    @Test(arguments: [
        ("100 divided by 3", "now divide it by 4", "33.3333 ÷ 4 ≈ 8.3333"), ("200 with 10% off", "take another 15% off", "180 − 15% = 153"),
        ("200 with 10% off", "another 15% off", "180 − 15% = 153"),
    ])
    func soItGoesInEnglish(_ first: String, _ then: String, _ told: String) async {
        let talk = Talk(first, "en-US")
        #expect(await talk.say(then) == told)
    }

    /// From the result or in the place of the last step: the model is asked, with the conversation, and nobody is ignored.
    @Test(arguments: [
        ("100 dividido por 3", "e dividido por 4?"), ("1800 dividido por 3", "e em 4 vezes?"), ("20 vezes 90 | em 10 vezes", "e por 4?"),
        ("20 vezes 90 | em 10 vezes | com 10% de desconto", "e em 12 vezes?"), ("20 vezes 90 | em 10 vezes | mais 50", "e em 12 vezes?"),
        ("100 dividido por 4 | vezes 3", "e por 5?"), ("200 com 10% de desconto", "e menos 15%?"), ("200 com 10% de desconto", "mais 5%"),
        ("200 com 10% de desconto", "e com 5% de gorjeta?"), ("200 com 10% de desconto | em 3 vezes", "e com 15% de desconto?"),
        ("1800 dividido por 3", "e a metade?"), ("20 vezes 90 | e o dobro", "e o dobro?"), ("15% de 80", "e com 20%?"),
        // A bill is split once, and its total is not what each one pays.
        ("20 vezes 90 | racha em 3", "racha em 4"), ("1800 dividido por 3", "10% do total"),
        // One more to pay, or one more to add.
        ("600 dividido por 3", "mais um"), ("600 dividido por 3", "e menos 1?"), ("100 vezes 6", "dividido por 3 mais 1"),
        // Interest is for every month there is to pay.
        ("20 vezes 90 | em 10 vezes", "e com 2% de juros?"), ("20 vezes 90 | em 10 vezes", "mais 2% de juros"), ("1000 com 2% de juros", "e em 10 vezes?"),
        // Five percent more of the same, or of what it came to.
        ("50 reais com 10% de gorjeta", "mais 5%"), ("120 reais com 10% de gorjeta", "mais 2%"), ("15% de 80", "mais 5%"), ("15% de 80", "e mais 5%?"),
        ("50 com 10% de gorjeta", "mais 5% de gorjeta"), ("50 com 10% de gorjeta | e com 15%?", "mais 5%"), ("1000 com 2% de juros", "mais 1% de juros"),
        ("50 com 10% de gorjeta", "menos 5%"), ("15% de 80", "tira 5%"), ("200 com 10% de desconto", "menos 5% de desconto"),
        // Another price, or that many to share it.
        ("60 reais vezes 5", "e por 50?"), ("50 reais vezes 3", "e por 40?"), ("80 vezes 4", "e por 70?"), ("20 vezes 90", "por 4"),
        // One more of them, or one more real; and another number of them, or that many times all of it.
        ("60 reais vezes 5", "mais um"), ("3 vezes 40 reais", "mais dois"), ("60 reais vezes 5", "menos 1"), ("20 vezes 90", "e vezes 95?"), ("60 reais vezes 5", "e vezes 12?"),
        // Reais, and centimeters.
        ("100 dólares mais 20 dólares", "vezes 5,42"), ("500 reais mais 42 reais", "dividido por 5,42"), ("2 metros mais 3 metros", "mais 50"), ("2 metros vezes 3", "menos 20"),
        // Each of them, and only once.
        ("3 vezes 600 reais", "mais 100 pra cada um"), ("3 vezes 600 reais", "menos 50 cada"), ("3 vezes 600 reais", "vezes 2 cada"),
        ("3 vezes 600 reais", "mais 100 pra cada"), ("3 vezes 600 reais", "mais 100 por pessoa"), ("3 vezes 600 reais", "mais 10% pra cada um, fica quanto?"),
        // Twenty minutes, and three hundred grams.
        ("3 vezes 2 metros", "vezes 100"), ("20 minutos vezes 6", "divide por 60"), ("2 horas mais 4 horas", "menos 20"), ("1 quilo mais 1 quilo", "mais 300"),
        ("50 reais vezes 3", "mais 1,200 reais"), ("20 vezes 90", "vezes 1,200"), ("100 vezes 6", "vezes 12 meses"),
    ])
    func whatCanBeReadTwoWaysIsForTheModel(_ words: String, _ said: String) async {
        let talk = await Talk.through(words).talk
        #expect(await talk.say(said) == nil)
        #expect(talk.isForIt(said) == true)
    }

    @Test(arguments: [("3 times 600", "plus 5 each"), ("3 times 600", "minus 50 per person"), ("100 divided by 3", "and divided by 4?"), ("100 divided by 3", "split it 4 ways"),
                      ("1000 with 2% interest", "and in 10 payments?"), ("50 with a 10% tip", "plus 5%"), ("50 with a 10% tip", "another 5% tip"), ("15% of 80", "plus 5%"),
                      ("20 times 90", "and times 95?"), ("100 euros plus 20 euros", "times 1.08"), ("5 feet plus 1 foot", "plus 10")])
    func soItIsInEnglish(_ first: String, _ said: String) async {
        let talk = Talk(first, "en-US")
        #expect(await talk.say(said) == nil)
        #expect(talk.isForIt(said) == true)
    }

    /// The model divided it, and what was there before that is not known.
    @Test(arguments: [
        ("quanto fica 1800 em 10 vezes?", "R$ 180,00.", "e em 12 vezes?"), ("quanto fica 1800 em 10 vezes?", "R$ 180,00.", "e em 12?"),
        ("quanto fica 1800 em 10 vezes?", "R$ 180,00.", "e por 4?"), ("quanto custa esse sofá em 10 vezes?", "R$ 180,00.", "e em 12 vezes?"),
        ("se a gente rachar 1800 com o pessoal, somos 10", "180.", "e por 12?"), ("quanto cada um paga de aluguel?", "R$ 600,00.", "e por 4?"),
        ("qual é a parcela do carro?", "R$ 1.200,00.", "e em 48 vezes?"), ("quanto é o rodízio por pessoa?", "R$ 100,00.", "e por 4 pessoas?"),
        ("mil e oitocentos pra dez dá quanto", "180.", "e por doze?"), ("quanto fica esse tênis de 200 com 10% de desconto?", "R$ 180,00.", "e com 15% de desconto?"),
        ("quanto fica esse tênis de 200 com 10% de desconto?", "R$ 180,00.", "e com 15%?"),
        // It multiplied, or told what one costs.
        ("quanto é 60 reais vezes 5 na feira", "R$ 300,00.", "e por 50?"), ("quanto custa uma pizza grande?", "R$ 60,00.", "e por 4?"), ("quanto custa um pastel?", "R$ 12,00.", "mais um"),
        ("quanto é uma gorjeta de 10% em 50 reais", "R$ 55,00.", "mais 5%"),
    ])
    func whatTheModelDividedIsForTheModel(_ question: String, _ answer: String, _ said: String) async {
        let talk = Talk(model: answer, to: question)
        #expect(await talk.say(said) == nil)
        #expect(talk.isForIt(said) == true)
        // Any other step goes on from the result.
        #expect(await talk.say("mais 20") != nil)
    }

    @Test func norIsWhatItDividedBeforeAnotherQuestion() async {
        let talk = Talk(model: "R$ 180,00.", to: "quanto fica 1800 em 10 vezes?")
        talk.conversation.note(.init(said: "quanto mesmo?", outcome: .answered("R$ 180,00.")), at: start)
        #expect(await talk.say("e em 12 vezes?") == nil)
    }

    @Test(arguments: [
        ("quanto custa o iPhone 17?", "R$ 7.999,00.", "e em 10 vezes?", "R$ 7.999,00 ÷ 10 = R$ 799,90"), ("quanto custa esse sofá?", "R$ 1.800,00.", "e em 12 vezes?", "R$ 1.800,00 ÷ 12 = R$ 150,00"),
        ("quanto dá vinte vezes noventa mais ou menos", "1.800.", "e em 3 vezes?", "1.800 ÷ 3 = 600"), ("quanto custa esse sofá?", "R$ 1.800,00.", "e com 10% de desconto?", "R$ 1.800,00 − 10% = R$ 1.620,00"),
    ])
    func whatTheModelDidNotDivideGoesOnHere(_ question: String, _ answer: String, _ said: String, _ told: String) async {
        let talk = Talk(model: answer, to: question)
        #expect(await talk.say(said) == told)
    }

    /// Payments and an amount, in this order, never multiply.
    @Test(arguments: [
        ("Em 3 vezes, 900 reais, quanto fica?", "pt-BR", "R$ 900,00 ÷ 3 = R$ 300,00"), ("E em 12 vezes, 2400, fica quanto?", "pt-BR", "2.400 ÷ 12 = 200"),
        ("in 3 payments, 900", "en-US", "900 ÷ 3 = 300"), ("quanto fica em 10x, 1.250 reais?", "pt-BR", "R$ 1.250,00 ÷ 10 = R$ 125,00"),
        ("parcelado em seis vezes, mil e duzentos", "pt-BR", "1.200 ÷ 6 = 200"),
    ])
    func paymentsOfAnAmountDivideIt(_ said: String, _ locale: String, _ told: String) async {
        #expect(SpokenArithmetic.answer(said, locale: locale)?.text == told)
    }

    @Test func anotherNumberOfPaymentsStartsAtTheAmount() async {
        let talk = Talk("Em 3 vezes, 900 reais, quanto fica?")
        #expect(await talk.say("e em 6?") == "R$ 900,00 ÷ 6 = R$ 150,00")
    }

    /// With no pause between them, "em 3 vezes 900" may also be "e 3 vezes 900".
    @Test(arguments: ["Em 3 vezes 900 reais", "quanto fica em 3 vezes 900 reais", "em 3x 900", "Em 20 vezes 90.", "3 vezes, 900 reais, quanto fica?", "em 3 vezes de 900"])
    func withNoPauseTheyAreForTheModel(_ said: String) {
        #expect(SpokenArithmetic.answer(said, locale: "pt-BR") == nil)
    }

    /// "Por N" divides by a few, and by fewer than there are.
    @Test(arguments: [("1000 reais vezes 5", "e por 4500?"), ("1000 reais vezes 5", "e por 4.500 reais?"), ("1000 reais vezes 5", "e por 50 reais?"), ("1000 reais vezes 5", "por 2,5"),
                      ("1 mais 2", "e por 4?"), ("100 vezes 6", "e por 101?")])
    func aPriceOfferedDividesNothing(_ first: String, _ said: String) async {
        let talk = Talk(first)
        #expect(await talk.say(said) == nil)
        #expect(talk.isForIt(said) != true)
    }

    @Test(arguments: [("100 vezes 6", "e por 4 pessoas?", "600 ÷ 4 = 150"), ("100 vezes 6", "e por quatro pessoas?", "600 ÷ 4 = 150"), ("100 vezes 6", "e dividido por 3 pessoas", "600 ÷ 3 = 200"),
                      ("500 mais 100", "e por 100?", "600 ÷ 100 = 6"),
                      ("60 reais vezes 5", "e por 4 pessoas?", "R$ 300,00 ÷ 4 = R$ 75,00"), ("80 vezes 4", "e por 10 partes?", "320 ÷ 10 = 32")])
    func aFewPeopleDivideIt(_ first: String, _ said: String, _ told: String) async {
        let talk = Talk(first)
        #expect(await talk.say(said) == told)
    }

    /// With no name, only a sum or a price the model was asked for goes on: the rest is talk in the room.
    @Test(arguments: [
        ("quanto tempo leva até a praia?", "São 20 minutos.", "mais 10 minutos"), ("quanto tempo leva até a praia?", "São 20 minutos.", "mais 10"),
        ("quantos estados tem o Brasil?", "26.", "mais 10"), ("qual é a distância até Santos?", "80 km.", "menos 20 km"), ("quanto falta pra acabar o filme?", "20 minutos.", "mais 10 minutos"),
        ("how long does it take to get there?", "20 minutes.", "10 more minutes"), ("how long does it take to get there?", "20 minutes.", "plus 10 minutes"),
    ])
    func talkInTheRoomIsNoSum(_ question: String, _ answer: String, _ said: String) async {
        let locale = question.hasPrefix("how") ? "en-US" : "pt-BR", talk = Talk(model: answer, to: question, locale)
        #expect(talk.isForIt(said) != true)
        #expect(!ConversationSentencesTests.passes(said, locale: locale, talk.conversation))
    }

    @Test(arguments: [
        ("quanto custa esse sofá?", "R$ 5.000,00.", "menos 10%"), ("quanto que tá o dólar?", "R$ 5,42.", "vezes 100"), ("quanto dá 45 minutos mais 1200 segundos", "65 minutos.", "mais 10 minutos"),
        ("quanto é vinte vezes noventa mais ou menos", "1.800.", "menos 720"), ("qual o preço da passagem?", "480.", "vezes 2"), ("how much is that couch?", "US$ 900.00.", "minus 10%"),
    ])
    func aPriceOrASumGoesOn(_ question: String, _ answer: String, _ said: String) async {
        let talk = Talk(model: answer, to: question, question.hasPrefix("how") ? "en-US" : "pt-BR")
        #expect(talk.isForIt(said) == true)
        #expect(await talk.say(said) != nil)
    }

    /// Called by the name, it goes on with whatever number was answered.
    @Test func calledByNameItGoesOnWithAnyNumber() async {
        let talk = Talk(model: "São 20 minutos.", to: "quanto tempo leva até a praia?")
        #expect(await talk.say("mais 10 minutos") == "20 minutos + 10 minutos = 30 minutos")
    }

    /// "1,200" from thousands is one thousand two hundred, with the money said or not.
    @Test(arguments: ["menos 1,200", "menos 1,200 reais", "menos R$ 1,200", "E menos 1,200 reais?", "tira 1,200 reais"])
    func thousandsWithACommaAndTheMoney(_ said: String) async {
        #expect(await Talk("1000 reais vezes 5").say(said) == "R$ 5.000,00 − R$ 1.200,00 = R$ 3.800,00")
        #expect(await Talk("1000 vezes 5").say("menos 1,200") == "5.000 − 1.200 = 3.800")
    }

    @Test(arguments: ["menos R$ 1,20", "menos 1,20 reais"])
    func centsStayCents(_ said: String) async {
        #expect(await Talk("1000 reais vezes 5").say(said) == "R$ 5.000,00 − R$ 1,20 = R$ 4.998,80")
    }

    /// Whole sums that came out wrong, and looked right.
    @Test(arguments: [
        // Times of the day and of a clock are no divisions, nor is a day of the month.
        ("2:30 mais 1:15", "pt-BR"), ("10:30 menos 2", "pt-BR"), ("24/12 mais 5", "pt-BR"), ("2:30 plus 1:15", "en-US"),
        // A price by the kilo, what somebody earns by the hour, and hours made of days.
        ("2 quilos vezes 40", "pt-BR"), ("8 horas vezes 50", "pt-BR"), ("3 dias vezes 24", "pt-BR"), ("200 vezes 30 dias", "pt-BR"), ("8 hours times 25", "en-US"),
        ("120 minutos dividido por 60", "pt-BR"), ("1500 gramas dividido por 1000", "pt-BR"), ("1,5 metro vezes 100", "pt-BR"),
        // Money has two places after the comma, and thousands come with one too.
        ("1,200 reais vezes 3", "pt-BR"), ("5000 reais menos 1,200 reais", "pt-BR"), ("10% de 1,200 reais", "pt-BR"), ("1,200 mais 300", "pt-BR"),
        // "Cem e cinquenta" is a hundred and fifty cents.
        ("100 e 50 vezes 3", "pt-BR"), ("20 e 5 vezes 2", "pt-BR"), ("200 50 vezes 2", "pt-BR"), ("cem e cinquenta vezes 3", "pt-BR"),
        // What turns one money into another, or miles into kilometers.
        ("10 milhas vezes 1,6", "pt-BR"), ("16 km dividido por 1,6", "pt-BR"), ("10 inches times 2.54", "en-US"),
        ("100 dólares vezes 5,42", "pt-BR"), ("5,42 vezes 100 dólares", "pt-BR"), ("100 euros vezes 6,1", "pt-BR"), ("542 reais dividido por 5,42", "pt-BR"), ("100 dollars times 5.42", "en-US"),
        // Said, all of it may be divided; written, only the last.
        ("50 mais 30 dividido por 2", "pt-BR"), ("50 reais mais 30 reais dividido por 2", "pt-BR"), ("100 menos 20 dividido por 4", "pt-BR"), ("50 plus 30 divided by 2", "en-US"),
        ("3 vezes 600 mais 100 cada um", "pt-BR"), ("3 vezes 50 reais cada", "pt-BR"), ("3 times 50 plus 10 each", "en-US"),
    ])
    func aWholeSumInDoubtIsForTheModel(_ said: String, _ locale: String) {
        #expect(SpokenArithmetic.answer(said, locale: locale) == nil)
    }

    @Test(arguments: [
        ("100:25", "100 ÷ 25 = 4"), ("1/2 mais 1/4", "1 ÷ 2 + 1 ÷ 4 = 0,75"), ("0,125 vezes 8", "0,125 × 8 = 1"), ("2,500 quilos mais 1,250 quilo", "2,5 quilos + 1,25 quilo = 3,75 quilos"),
        ("5 metros vezes 3", "5 metros × 3 = 15 metros"), ("10 quilos dividido por 4", "10 quilos ÷ 4 = 2,5 quilos"), ("3 vezes 20 minutos", "3 × 20 minutos = 60 minutos"),
        ("1800 reais dividido por 3, quanto pra cada um?", "R$ 1.800,00 ÷ 3 = R$ 600,00"), ("2 mil e 500 mais 1", "2.500 + 1 = 2.501"), ("cento e vinte vezes 2", "120 × 2 = 240"),
        ("duzentos e cinquenta vezes 2", "250 × 2 = 500"), ("100 dólares vezes 5", "US$ 100,00 × 5 = US$ 500,00"), ("40 reais vezes 2,5", "R$ 40,00 × 2,5 = R$ 100,00"),
        ("12,50 dólares vezes 3", "US$ 12,50 × 3 = US$ 37,50"), ("2,5 metros vezes 4", "2,5 metros × 4 = 10 metros"), ("50 + 30 / 2", "50 + 30 ÷ 2 = 65"), ("30 dividido por 2 mais 50", "30 ÷ 2 + 50 = 65"),
    ])
    func whatIsInNoDoubtIsWorkedOutHere(_ said: String, _ told: String) {
        #expect(SpokenArithmetic.answer("quanto é " + said, locale: "pt-BR")?.text == told)
    }

    /// Less than a hundred, of forty-nine, is a remark.
    @Test func lessThanMoreThanThereIsTakesNothingAway() async {
        #expect(await Talk("37,50 mais 12").say("menos de 100") == nil)
        #expect(await Talk("20 vezes 30").say("Em menos de 200.") == "600 − 200 = 400")
    }

    /// Through the whole loop, with no name: the model gets what can be read two ways, with what was said before.
    @Test func theWholeLoopAsksTheModelWhenInDoubt() async {
        let room = ConversationTurnTests.Room(["# fact\nanswer \"R$ 180,00.\"", "# fact\nanswer \"R$ 150,00.\"", "# fact\nanswer \"R$ 2.100,00.\""])
        #expect(await room.say("quanto fica a geladeira de 1800 em 10 vezes").answers.last == "R$ 180,00.")
        #expect(await room.say("e em 12 vezes?", origin: .openMicrophone).answers.last == "R$ 150,00.")
        #expect(room.prompt(1).joined().contains("1800 em 10 vezes"))
        #expect(await room.say("Quanto é 3 vezes 600 reais?", origin: .openMicrophone).answers.last == "3 × R$ 600,00 = R$ 1.800,00")
        #expect(await room.say("mais 100 pra cada um", origin: .openMicrophone).answers.last == "R$ 2.100,00.")
        #expect(room.model.requests.count == 3)
    }

    @Test func theWholeLoopStartsWhereTheLastStepDid() async {
        let room = ConversationTurnTests.Room()
        _ = await room.say("Quanto é 20 vezes 90?")
        #expect(await room.say("em 10 vezes dá quanto?", origin: .openMicrophone).answers.last == "1.800 ÷ 10 = 180")
        #expect(await room.say("e em 12 vezes?", origin: .openMicrophone).answers.last == "1.800 ÷ 12 = 150")
        #expect(await room.say("agora divide por 3", origin: .openMicrophone).answers.last == "150 ÷ 3 = 50")
        #expect(room.model.requests.isEmpty)
    }
}
