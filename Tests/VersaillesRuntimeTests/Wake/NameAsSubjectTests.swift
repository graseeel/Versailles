import Foundation
import Testing
@testable import VersaillesRuntime

/// Sentences that open with the name: said to the assistant, and said about the palace, the town or the team.
@Suite("The name, called and talked about")
struct NameAsSubjectTests {
    private func calls(_ text: String) -> Bool {
        if case .match(_, _?) = WakePhraseDetector(phrases: ["Versailles"]).evaluate(text, isFinal: true) { return true }
        return false
    }

    /// Written apart from the rule and read only once it was finished. The limits are what it got.
    @Test func sentencesTheRuleWasNotMadeWith() {
        let ignored = Self.requests.filter { !calls($0) }, taken = Self.mentions.filter(calls)
        #expect(ignored.count <= 5, "\(ignored)")
        #expect(taken.count <= 11, "\(taken)")
    }

    @Test func sentencesTheRuleWasMadeWith() {
        #expect(Self.knownRequests.filter { !calls($0) } == [])
        #expect(Self.knownMentions.filter(calls) == [])
    }

    @Test("asked by name with no order in front", arguments: [
        "como se diz obrigado em japonês", "já chegou o e-mail da Ana", "e o tempo amanhã", "any new emails", "brightness down", "lock the screen",
    ])
    func requestsWithoutAnOrder(_ words: String) {
        #expect(calls("Versailles, \(words)"))
        #expect(calls("Versailles \(words)"))
    }

    private static let requests = [
        "Versailles, chegou alguma resposta do contador", "versailles put the computer to sleep", "Versailles quanto de bateria ainda tem",
        "Versailles what's on my to do list", "versailles, queria ouvir um samba antigo", "versailles, convert eighty dollars to euros",
        "Versailles qual é a raiz quadrada de cento e noventa e seis", "versailles, como se diz saudade em inglês",
        "Versailles, quero fazer uma chamada de vídeo com a Bia", "Versailles, join my two o'clock call", "Versailles, desliga o wi-fi",
        "Versailles, full screen please", "versailles, stopwatch", "Versailles, abaixa o som", "versailles print the boarding pass",
        "Versailles vai fazer sol no sábado?", "versailles has the invoice from the printer come in", "Versailles dim the display",
        "Versailles, tem mensagem nova pra mim", "Versailles take a screenshot", "Versailles encaminha isso pro financeiro",
        "Versailles, diminui o brilho", "versailles, escreve um e-mail pro Sérgio pedindo o orçamento",
        "Versailles, põe um timer de dez minutos pro macarrão", "versailles gostaria de ver as fotos da viagem", "versailles previsão pra semana",
        "versailles compartilha minha tela na chamada", "Versailles, anota que o gás acabou", "Versailles, where did I save the tax form",
        "versailles, weather in Lisbon", "Versailles remind me to water the basil tonight", "Versailles, agenda de hoje",
        "Versailles turn off bluetooth", "Versailles, calculadora", "Versailles, draft a note to Harriet about the lease",
        "Versailles, reinicia o computador", "versailles, trava a tela", "Versailles today's meetings", "versailles abre o site da prefeitura",
        "Versailles pode ler minhas notificações",
    ]
    private static let mentions = [
        "Versailles guarda segredos que só agora os historiadores revelam", "Versailles, opens a new wing to visitors this spring",
        "Versailles, searches for a missing pair of royal candlesticks", "Versailles loses on penalties after a dramatic night",
        "versailles, turns off its fountains during the drought", "Versailles, limpa o grande canal pela primeira vez em décadas",
        "versailles, fica a uns quarenta minutos de trem da capital", "versailles, assina acordo com patrocinador novo",
        "versailles busca o acesso à segunda divisão", "Versailles was built to keep the nobility close", "Versailles, sonha com o título inédito",
        "Versailles me pareceu muito maior do que nas fotos", "Versailles continua sendo símbolo de luxo e exagero",
        "versailles, closes its gates as strikes spread across France", "versailles, drops two points at home",
        "Versailles perde o clássico nos acréscimos", "Versailles, salva três bolas em cima da linha e segura o resultado",
        "Versailles entra em campo desfalcado", "Versailles, signs a young goalkeeper from the academy",
        "versailles, plays host to world leaders this week", "Versailles, muda o horário de visitação no inverno",
        "Versailles apaga as luzes em protesto contra a crise de energia", "Versailles, responde às críticas sobre a reforma",
        "versailles, a gente visitou no ano passado e a fila era enorme", "versailles, contrata um novo atacante para a temporada",
        "Versailles, serviu de palco para o tratado que encerrou a Primeira Guerra", "Versailles, tem uma galeria inteira coberta de espelhos",
        "versailles, draws record crowds over the holidays", "versailles recebe milhões de turistas todos os anos",
        "Versailles calls on donors to help replant the gardens", "Versailles looked gorgeous in the snow when we were there",
        "Versailles makes headlines with a controversial modern art display", "Versailles, pede ajuda a doadores para recuperar o telhado",
        "versailles, manda o time reserva a campo nesta quarta", "Versailles, coloca réplicas no lugar das peças originais",
        "Versailles writes a new chapter as curators uncover a hidden staircase", "versailles adds security after a break in",
        "Versailles demite o técnico depois de cinco derrotas", "Versailles, moves its famous portraits into temporary storage",
        "versailles, toca música barroca nos jardins aos sábados",
    ]
    private static let knownRequests = [
        "Versailles, mute", "Versailles, entra na reunião das duas", "Versailles o Paulo já confirmou presença?",
        "versailles o que eu tenho marcado pra terça", "versailles, me conta uma curiosidade sobre polvos", "versailles, abre a planilha de gastos",
        "versailles, fecha o navegador", "Versailles set an alarm for quarter past seven", "Versailles, battery level",
        "versailles, is it going to rain this weekend", "Versailles cadê aquele PDF do seguro", "versailles I want to see last month's receipts",
        "Versailles lembrete pra regar as plantas", "Versailles a Camila respondeu sobre o jantar", "versailles tira do mudo",
        "Versailles preciso do boleto do aluguel", "Versailles do I have unread messages", "Versailles, did Marcus ever write back",
        "Versailles quit the music app", "Versailles spell accommodate for me", "Versailles quem ganhou a copa de noventa e quatro",
        "Versailles, aumenta a letra", "versailles next song", "Versailles próxima faixa", "versailles, quantas colheres tem uma xícara",
        "versailles, show me the desktop", "Versailles me acorda às seis e meia", "versailles quanto tá o dólar", "Versailles, I'd like some jazz",
        "Versailles apaga os arquivos repetidos da pasta de downloads", "Versailles, conecta o fone bluetooth",
        "Versailles organiza a mesa por tipo de arquivo", "Versailles modo não perturbe", "Versailles, start a new document",
        "Versailles, how far is the moon", "Versailles what's a good synonym for stubborn", "Versailles, open my calendar",
        "Versailles, abre o meu e-mail", "Versailles, imprime esse documento", "versailles que horas são",
    ]
    private static let knownMentions = [
        "versailles restaura o quarto da rainha depois de anos de obras", "versailles hides a private theater most tourists never see",
        "Versailles ganha de virada e assume a liderança do campeonato", "versailles, sits just southwest of Paris",
        "Versailles era só um pavilhão de caça no começo", "Versailles transforma o antigo estábulo em escola de equitação",
        "Versailles exibe joias que nunca tinham saído do cofre", "Versailles aparece em mais um documentário",
        "Versailles, celebra quatrocentos anos com fogos de artifício", "Versailles is honestly worth a whole day if you go",
        "Versailles took decades and a fortune to finish", "Versailles, lights up for the summer night show",
        "Versailles shows off a newly restored golden gate", "Versailles, keeps the queen's hamlet open until dusk",
        "Versailles, aumenta o preço da entrada a partir de abril", "Versailles atrai cineastas do mundo inteiro",
        "versailles abre as portas ao público neste domingo", "versailles wins three straight and the fans are dreaming",
        "Versailles, sends its youth squad to the tournament", "Versailles had its own orangery with thousands of trees",
        "Versailles proíbe drones sobre o palácio", "versailles, remove estátuas do parque para restauro",
        "versailles vende ingressos esgotados para o concerto de verão", "Versailles, escreve mais um capítulo da sua história",
        "Versailles, inaugura uma exposição sobre Maria Antonieta", "Versailles, mostra ao mundo o que era o poder absoluto",
        "Versailles buys back a chair that once belonged to the king", "versailles, lança uma campanha para salvar as fontes",
        "Versailles, é uma cidade tranquila pertinho de Paris", "Versailles, starts the season with a new captain",
        "versailles tinha centenas de cômodos e quase nenhum banheiro", "versailles empata em casa e a torcida vaia",
        "Versailles, raises ticket prices again", "Versailles, foi a residência de Luís Quatorze",
        "versailles fecha os jardins por causa do temporal", "Versailles, changes the way visitors book their tours",
        "versailles remains one of the most copied palaces in Europe", "Versailles reads like a who's who of French history in this exhibit",
        "Versailles reúne chefes de estado em um jantar de gala", "Versailles compra uma tapeçaria do século dezoito em leilão",
    ]
}
