import Foundation
import Testing
@testable import VersaillesCore

/// Requests that go on after the first one, with no name, and what people say with the same words and the same endings.
/// Written before the rules they test. The rules were made with one half and read the other only once they were finished.
@Suite("Words with no name: posts, players, forms, and who is being called")
struct RequestsInTheOpenWindowTests {
    private func passes(_ text: String) -> Bool { OpenMicrophoneFilterTests.passes(text) }

    @Test func sentencesTheRulesWereMadeWith() {
        let ignored = Self.requests.filter { !passes($0) }, taken = Self.talk.filter(passes)
        #expect(ignored == [])
        #expect(taken.count <= 2, "\(taken)")
    }

    /// The limits are what they got.
    @Test func sentencesReadOnlyOnceTheyWereFinished() {
        let ignored = Self.lastRequests.filter { !passes($0) }, taken = Self.lastTalk.filter(passes)
        #expect(ignored.count <= 1, "\(ignored)")
        #expect(taken.count <= 3, "\(taken)")
    }

    @Test("somebody is called at the end only when the last word is not part of what is asked", arguments: [
        ("Clica em abrir plano pessoal", true), ("Seleciona a conta pessoal", true), ("Abre o e-mail pessoal", true), ("Ordena da mais cara", true),
        ("Clica em assinar, gente", true), ("Digita o título, cara", true), ("Rola pra baixo, pessoal", true), ("Aperta o botão verde, cara", true),
        ("Click the green button, man", true), ("Type the title, dear", true), ("Scroll down, guys", true),
        ("Fecha a porta, pessoal", false), ("Fecha a porta pessoal", false), ("Fecha a porta bem", false), ("Escuta isso, gente", false), ("Aperta o passo, gente", false),
        ("Guarda isso, bem", false), ("Rola um churrasco, pessoal", false), ("Come direito, cara", false), ("Tá tudo bem", false), ("Chama o pessoal", false),
        ("Espera a gente", false), ("Close the door, man", false), ("Wait for the kids", false), ("Press on, guys", false),
    ])
    func whoIsCalled(said: String, isForIt: Bool) { #expect(passes(said) == isForIt) }

    @Test("a verb of a page, said of a page; the same verb, said of the day", arguments: [
        ("Curte a foto da Lia", true), ("Curta esse post", true), ("Curte isso aqui", true), ("Descurte", true), ("Dá RT", true), ("Dá um like nesse aqui", true),
        ("Expande os comentários", true), ("Escolhe a última opção", true), ("Me inscreve nesse canal", true), ("Aceita os cookies", true), ("Abre o feed", true),
        ("Like this one", true), ("Follow this profile", true), ("Star this email", true), ("Collapse the sidebar", true), ("Sign in", true), ("Choose the last option", true),
        ("Curte a festa", false), ("Curte a música e relaxa", false), ("Curti muito", false), ("Dá um abraço nela", false), ("Dá uma olhada no feijão", false),
        ("Expande a mesa da sala", false), ("Escolhe logo", false), ("Aceita um conselho", false), ("Recolhe tudo do chão", false), ("Reabre a janela do quarto", false),
        ("Like father, like son", false), ("Follow me", false), ("Entra na minha página e me segue", false), ("Follow me on my profile", false), ("Segue esse perfil", true), ("Star of the show", false), ("Sign here for me", false), ("Choose a side", false), ("Pick up the cart", false),
    ])
    func pagesAndDays(said: String, isForIt: Bool) { #expect(passes(said) == isForIt) }

    @Test("called by name, they are requests; told of the name, they are not", arguments: [
        ("curte esse post", CalledByName.Reading.request), ("dá um like nesse vídeo", .request), ("expande os comentários", .request), ("like this post", .request),
        ("recolhe impostos", .unclear), ("aceita visitantes", .unclear), ("convida turistas", .unclear), ("like no other", .unclear), ("da França", .about),
    ])
    func afterTheName(rest: String, reading: CalledByName.Reading) { #expect(CalledByName.reading(of: rest, paused: false) == reading) }

    /// What a button may commit to is read with `imperatives`: a verb added there would change when the gate asks.
    @Test func theGateReadsTheSameVerbs() { #expect(CalledByName.imperatives.isDisjoint(with: ["curtir", "expandir", "recolher", "editar", "escolher", "deslizar", "expand", "collapse", "edit"])) }

    @Test("a scroll said with how much is done at once", arguments: [
        ("Suba mais para cima.", 400), ("Desce mais pra baixo", -400), ("Role mais um pouco para baixo", -400), ("Desça para baixo um pouquinho", -400), ("Rola a página mais pra cima", 400),
        ("Scroll further down", -400), ("Scroll up a little more", 400), ("Scroll down some more", -400),
    ])
    func howMuch(said: String, way: Double) {
        #expect(CommandGrammar.spokenScroll(TextNormalizer.words(TextNormalizer.normalize(said))) == .scroll(target: .focused, dx: 0, dy: way))
    }

    @Test("not a scroll", arguments: ["Rola mais", "Suba mais para baixo", "Desce mais o quadro", "Scroll further", "Move further down", "Role mais um churrasco"])
    func noScroll(said: String) { #expect(CommandGrammar.spokenScroll(TextNormalizer.words(TextNormalizer.normalize(said))) == nil) }

    @Test("what may be a name on the screen, and what is not worth reading it for", arguments: [
        ("Clique em assinar o plano pessoal", "em assinar o plano pessoal"), ("assinar o plano pessoal", "assinar o plano pessoal"), ("entra em configurações", "em configuracoes"),
        ("open billing and payments", "billing and payments"),
        ("abre a porta", nil), ("entra logo", nil), ("open the door", nil), ("liga pra sua mãe", nil), ("o seu irmão chegou", nil), ("fecha a conta?", nil),
        ("abre isso, pessoal", nil), ("apagar tudo da lista", nil), ("sair de casa", nil), ("a gente vai jantar na casa da tia hoje de noite", nil),
    ] as [(String, String?)])
    func namesWorthReading(said: String, words: String?) { #expect(OpenMicrophoneFilter.mayBeNamed(said)?.words == words) }

    private static let requests = [
        "Curte essa foto pra mim.", "Reposta isso no meu perfil.", "Desce mais um pouco pra baixo.", "Escolhe a segunda opção.",
        "Dá zoom na imagem.", "Recusa esse convite da agenda.", "Edita o último comentário.", "Localiza a palavra garantia no documento.",
        "Descurte a publicação.", "Sobe mais pra cima.", "Adianta o vídeo dois minutos.", "Desliza a página pra direita.",
        "Divide o total por quatro na planilha.", "Abre as configurações da conta pessoal.", "Aplica o filtro de menor preço.",
        "Abre o perfil da Joana.", "Comenta parabéns nesse post.", "Dá play no segundo vídeo.", "Preenche o formulário com os meus dados.",
        "Role mais para baixo.", "Retuíta esse aqui.", "Aperta no botão azul, cara.", "Volta pro feed.", "Tira o filtro de data.",
        "Digita gente no campo de busca.", "Like this post.", "Repost this to my feed.", "Unfollow that channel.", "Expand the first comment.",
        "Click on personal plan.", "Log out of this site.", "Subscribe to this channel.", "Star this email.", "Pin this tab.",
        "Block this account.", "Open the settings page.", "Accept the invitation on screen.", "Click the blue button, man.",
        "Comment nice work on this post.", "Open the first result.", "Fill in the form with my address.", "Show me the newest comments.",
        "Resume the video.", "Zoom in on this picture.", "Unpin the chat.", "Sum the values in column C.", "Invite Paula to this document.",
        "Swipe to the next photo.", "Turn on notifications for this channel.", "Select the personal account.",
    ]
    private static let talk = [
        "Fecha a porta, pessoal.", "Tá tudo bem.", "Curte a praia, vai.", "Escolhe logo.", "Me dá uma opção melhor.",
        "Curte o feriado com as crianças.", "Dá uma mão aqui.", "Aceita um café?", "Recusa se ele oferecer carona.",
        "Divide a pizza com o seu irmão.", "Soma aí quanto deu o almoço.", "Recolhe os brinquedos do chão.", "Escolhe a camisa azul.",
        "Edita esse jeito de falar.", "Adianta nada reclamar.", "O perfil dele é de liderança.", "Os ajustes do vestido ficaram prontos.",
        "O filtro do café acabou.", "Assina o boletim da escola.", "Clicou errado e perdeu tudo.", "Desce daí agora.", "Gente, que calor.",
        "Vamos embora, pessoal.", "A live dela foi ontem à noite.", "Inscreve o menino na natação.", "I saw her post yesterday.",
        "Like I said, it's fine.", "Follow me, it's this way.", "Comment on it later, I'm busy.", "Block the door with the chair.",
        "Edit your tone, please.", "Mute your feelings for a second.", "Collapse the stroller before we get in.", "Sign the permission slip.",
        "Pick one already.", "Decline politely if they offer dessert.", "Divide the cake into eight.", "Come on, man.", "Close the door, guys.",
        "Sit down, dear.", "The channel was full of boats.", "The results came back from the doctor.", "The shopping cart had a broken wheel.",
        "The settings on the oven are wrong.", "Log the hours before you leave.", "Reopen the shop on Monday.", "Move further down the bench.",
        "Turn around, buddy.", "You have to follow your heart.", "That post is about to fall over.",
    ]
    private static let lastRequests = [
        "Dá um like nesse vídeo.", "Expande os comentários.", "Clica em continuar, por favor.", "Assina esse canal.",
        "Aceita os termos e continua.", "Recolhe a barra lateral.", "Convida a Marta pra essa reunião.", "Favorita essa postagem.",
        "Clica em plano pessoal.", "Retoma o vídeo de onde parou.", "Reabre a aba que eu fechei.", "Soma os valores da coluna B.",
        "Loga na minha conta do banco de imagens.", "Marca a caixa de aceito receber novidades.", "Coloca esse livro no carrinho.",
        "Vai pro próximo story.", "Muda a foto do perfil.", "Dá enter.", "Clique no ícone de engrenagem.", "Abre o primeiro resultado.",
        "Me inscreve nesse canal.", "Mostra os comentários mais recentes.", "Entra na live da Renata.", "Escolhe a opção mais barata.",
        "Seleciona a conta pessoal.", "Unlike that photo.", "Follow this account.", "Scroll further down.", "Collapse the sidebar.",
        "Sign in with my work account.", "Bookmark this page.", "Upvote the top comment.", "Mute this conversation.", "Report this post.",
        "Edit my last message.", "Pick the cheapest option.", "Decline that meeting.", "Scroll down a little more.", "Go to my profile.",
        "Add this to the cart.", "Clear the filters.", "Play the next story.", "Undo the last edit.", "Click sign up.", "Go back to the feed.",
        "Divide this cell by twelve.", "Reopen the last tab.", "Tap the gear icon.", "Scroll up some more.", "Hit the like button.",
    ]
    private static let lastTalk = [
        "Come direito, cara.", "Vi o post dela ontem.", "Assina aqui pra mim.", "O canal do dentista inflamou de novo.", "Curti muito o show.",
        "Dá um beijo na sua avó.", "Dá licença, gente.", "Aceita mais um pedaço de bolo.", "Convida a Marta pro churrasco.",
        "Divide a conta comigo.", "Recolhe a roupa do varal.", "Localiza a sua mochila antes de sair.", "Escolhe um lugar pra gente sentar.",
        "Adianta o jantar enquanto eu tomo banho.", "Reabre a janela do quarto.", "Ela deixou o carrinho do bebê na garagem.",
        "O resultado do exame sai amanhã.", "Troca o filtro da água.", "Assina o recibo e devolve pro moço.", "Sobe logo, menina.",
        "Desce mais, tá muito alto o quadro.", "Fala sério, cara.", "Ela é uma pessoa muito legal, entendeu?", "Isso é opção sua.",
        "Retoma o tratamento na segunda.", "He really likes that song.", "Like father, like son.", "Follow your brother to the car.",
        "Star player, that kid.", "Report to the principal's office.", "Pin the badge on your shirt.", "Expand on that a bit.",
        "Sign here for me.", "Pick a seat, guys.", "Accept the apology and move on.", "Invite Paula to the barbecue.", "Split the bill with me.",
        "That's fine, dear.", "It's all good, man.", "The profile of the mountain is beautiful.", "We have no other option.",
        "Change the filter in the vacuum.", "Her story made me cry.", "Subscribe to that idea if you want.", "Swipe your card at the gate.",
        "Scoot down a little more.", "Go up and get your shoes.", "Tap him on the shoulder.", "I like this place.",
        "Resume your seats, everyone.",
    ]
}
