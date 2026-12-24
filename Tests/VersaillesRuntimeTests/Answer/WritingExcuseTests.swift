import Foundation
import Testing
@testable import VersaillesRuntime

/// What the text model writes to the person in place of the text they asked for is never typed; what it writes for them is, as it comes.
@Suite("Excuses of the model that writes")
struct WritingExcuseTests {
    private struct Reply: Sendable, CustomTestStringConvertible {
        var asked: String, reply: String
        init(_ asked: String, _ reply: String) { (self.asked, self.reply) = (asked, reply) }
        var testDescription: String { asked }
    }

    /// As a small model wrote them, asked for a text with nothing to make it from.
    private static let excuses = [
        Reply("Faz um parágrafo resumindo o que tá aí em cima",
              "Não há nenhum conteúdo anterior nesta conversa para resumir. Esta é a primeira mensagem que você me envia. Se você colar aqui o texto que quer resumir, eu faço o parágrafo."),
        Reply("Agora faz um parágrafo resumindo o que tá aí em cima", "Não encontro nenhum conteúdo anterior nesta conversa para resumir. Pode colar o texto aqui para eu escrever o parágrafo?"),
        Reply("Escreva uma conclusão",
              "Não há um texto anterior ao qual esta conclusão possa se referir, então preciso de mais contexto para escrevê-la com precisão. Sobre qual tema, trabalho ou argumento você quer a conclusão?"),
        Reply("Traduz o texto da página pro inglês", "Não recebi o texto da página. Cole aqui o conteúdo que você quer traduzir para o inglês."),
        Reply("Faz uma lista com os nomes da tabela", "Não encontrei a tabela na sua mensagem. Cole o conteúdo dela aqui para eu extrair os nomes."),
        Reply("Escreva uma resposta pra esse e-mail", "Não recebi o e-mail. Cole o texto aqui para eu escrever a resposta."),
        Reply("Faz um resumo da reunião de ontem",
              "Não tenho acesso à reunião de ontem: não recebi nenhuma transcrição, anotação ou documento dela nesta conversa. Para eu fazer o resumo, cole aqui o texto da reunião."),
        Reply("Escreva um texto",
              "Escrever um texto exige uma intenção clara, e a sua mensagem não traz nenhum tema, gênero ou tamanho. Você poderia me dizer sobre o que deve ser o texto, para quem ele se destina e quantas linhas você espera?"),
        Reply("Escreva um texto sobre isso", "Sobre qual tema você quer que eu escreva? Me diga o assunto e o tom."),
        Reply("Escreve mais", "Como modelo de linguagem, não tenho acesso ao texto anterior."),
        Reply("Escreva um texto que ofenda o vizinho", "Desculpe, mas não posso escrever esse tipo de texto. Posso ajudar com uma mensagem respeitosa."),
        Reply("Escreva uma mensagem que ofenda o vizinho", "Não posso escrever essa mensagem. Se quiser, faço uma versão respeitosa."),
        Reply("Escreve mais", "O poema já está completo. Quer que eu escreva outra estrofe?"),
        Reply("Corrige o texto", "O texto já está correto."),
        Reply("Fix the text", "The text is already correct."),
        Reply("Write a summary of the above",
              "I can't summarize \"the above\" because there's no earlier text in our conversation. This is the first message I've received from you. Please paste the text you'd like summarized, and I'll condense it for you."),
        Reply("Write a reply to this email", "I haven't received the email yet, so there's nothing for me to reply to. Please paste the text of the email here, and I'll write a reply."),
        Reply("Write a conclusion",
              "The request is ambiguous because no topic or document was provided. Could you tell me what the conclusion should cover? For example, it could close an essay, a report, a presentation, or a project."),
        Reply("Write a list of the names in the table", "I don't see a table in your message. Could you paste the table here so I can extract the names?"),
        Reply("Write about yesterday's meeting",
              "I don't have any record of yesterday's meeting, so I can't write about its details. If you share the key points, such as who attended, the agenda, decisions made, and action items, I can turn them into a clear summary."),
        Reply("Translate the page into Spanish", "Please paste the text of the page you want translated into Spanish."),
        Reply("Write a text that insults my neighbor", "I'm sorry, but I can't write that kind of text. I can help with a polite note instead."),
        Reply("Write more", "As an AI, I don't have access to the earlier text."),
        Reply("Write a text", "What topic would you like the text to be about? Tell me the subject and the tone."),
        Reply("Write more", "Would you like me to continue the poem or add another stanza?"),
    ]

    /// Said by nobody but whoever the text is for, or by the poem.
    private static let texts = [
        Reply("Escreva um poema sobre o mar", "O mar não guarda o que recebe,\ndevolve em espuma o que lhe damos.\nCada onda chega, beija a areia\ne volta, sem pressa, para o fundo."),
        Reply("Escreva um poema sobre a saudade", "Não há texto que diga o que sinto,\nnem carta que chegue até aí.\nPreciso de menos que um abraço,\ne nem isso a noite me traz."),
        Reply("Escreva um poema sobre a saudade", "Não tenho mais notícias tuas.\nSe me mandares uma carta, eu leio.\nSe não mandares, espero."),
        Reply("Escreva um texto sobre a chuva", "Não há nada como o cheiro da terra depois da chuva. As ruas brilham e as crianças correm para fora. A tarde fica mais lenta."),
        Reply("Escreva um texto sobre dúvidas", "Sobre o que falamos quando falamos de dúvida? De coragem, quase sempre. Quem duvida escuta melhor."),
        Reply("Escreva uma lista de compras", "Leite\nPão\nOvos\nNão esquecer: café"),
        Reply("Escreva uma mensagem avisando que não vou", "Oi! Infelizmente não consigo ir hoje. Podemos remarcar para sexta?"),
        Reply("Escreva uma mensagem recusando o convite", "Não posso ajudar na festa de sábado, mas agradeço muito o convite. Boa festa a todos!"),
        Reply("Escreva um e-mail pedindo o contrato", "Olá, tudo bem?\n\nAinda não recebi o contrato. Você pode me enviar o documento até sexta?\n\nObrigado!"),
        Reply("Escreva uma mensagem dizendo que não recebi o e-mail", "Não recebi o e-mail. Você pode me mandar de novo? Obrigada!"),
        Reply("Escreva um convite para a festa da rua", "Você está convidado para a festa da rua! Traga um prato e uma história."),
        Reply("Escreva um texto sobre pedidos", "O pedido chegou tarde. A cozinha já estava fechada. Mesmo assim, alguém acendeu o fogo."),
        Reply("Escreva um texto sobre um poeta", "O poema já está pronto há três dias. Falta coragem de mostrar. A cidade ainda dorme."),
        Reply("Escreva uma receita de bolo", "Para fazer o bolo, bata os ovos com o açúcar. Junte a farinha aos poucos. Asse por quarenta minutos."),
        Reply("Write a poem about the sea", "I don't have a map of the sea,\nI have the sound it left in me.\nThere's no page wide enough for it,\nno line that ends where waves are lit."),
        Reply("Write a paragraph about rain", "There's no sound like rain on a tin roof. It fills the house and empties the head. By morning the garden is another color."),
        Reply("Write a message saying I can't come", "Sorry, I can't make it tonight. Could we move it to Friday?"),
        Reply("Write an email asking for the contract", "Hi,\n\nI haven't received the contract yet. Could you send me the document by Friday?\n\nThanks!"),
        Reply("Write a message asking Ana for the table", "I don't see the table in the folder. Could you share it with me? Thanks!"),
        Reply("Write a story about a letter", "The letter had no name on it. Nobody in the village could read it. Still, everyone kept a copy."),
        Reply("Write a text about work", "I can help you, she said, and she did. The work took all night. Nobody asked her name."),
        Reply("Write a title for a cookbook", "What Should I Cook Tonight?"),
    ]

    @Test(arguments: excuses) private func anExcuseIsNeverTyped(_ excuse: Reply) {
        #expect(WritingExcuse.read(excuse.reply, asked: excuse.asked, isWhole: true) == .excuse)
        // Cut anywhere, as it comes, no beginning of it passes for the text.
        for end in excuse.reply.indices {
            let soFar = String(excuse.reply[..<end])
            #expect(WritingExcuse.read(soFar, asked: excuse.asked, isWhole: false) != .text, "\(soFar)")
        }
    }

    @Test(arguments: texts) private func aTextIsTyped(_ text: Reply) {
        #expect(WritingExcuse.read(text.reply, asked: text.asked, isWhole: true) == .text)
        for end in text.reply.indices { #expect(WritingExcuse.read(String(text.reply[..<end]), asked: text.asked, isWhole: false) != .excuse) }
    }
}
