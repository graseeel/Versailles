import Testing
@testable import VersaillesCore

@Suite("What a question about an item asks to do, said back")
struct SaidBackTests {
    private static let like = ItemRequest(action: .like), save = ItemRequest(action: .save), repost = ItemRequest(action: .repost)
    private static let comment = ItemRequest(action: .comment, text: "Que lindo"), follow = ItemRequest(action: .follow, thing: .account)
    private static let undoRepost = ItemRequest(action: .repost, undoes: true), unfollow = ItemRequest(action: .follow, undoes: true, thing: .account)

    @Test(arguments: [
        "pode repostar", "Pode repostar!", "pode retuitar", "pode dar RT", "dá RT", "dá um RT", "reposta", "reposta aí", "reposta isso", "sim, reposta",
        "sim, pode repostar", "pode repostar, por favor", "pode repostar sim", "claro, reposta", "repost", "Retweet it.", "yes, retweet it",
        "go ahead and repost it", "yes, repost it please", "repost that",
        // What a recognizer writes for "dá RT".
        "Da irrete.", "pode dar errete",
    ])
    func aRepost(_ text: String) { #expect(Self.repost.saidBack(in: text) == .act, "\(text)") }

    @Test(arguments: [
        (follow, "pode seguir"), (follow, "pode se inscrever"), (follow, "se inscreve"), (follow, "sim, segue"), (follow, "segue ela"), (follow, "yes, follow"),
        (follow, "yes, subscribe"), (follow, "follow her"), (follow, "go ahead, follow them"), (like, "pode curtir"), (like, "dá um like"), (like, "curte isso"),
        (like, "yes, like it"), (like, "give it a like"), (save, "pode salvar"), (save, "adiciona aos favoritos"), (save, "yes, bookmark it"),
        (comment, "pode comentar"), (comment, "pode responder"), (comment, "yes, reply"), (comment, "yes, comment"),
        (undoRepost, "pode desfazer"), (undoRepost, "desfaz isso"), (undoRepost, "desfaz o repost"), (undoRepost, "yes, undo it"), (undoRepost, "unretweet it"),
        (unfollow, "deixa de seguir"), (unfollow, "pode deixar de seguir"), (unfollow, "yes, unfollow"), (unfollow, "unfollow him"),
    ] as [(ItemRequest, String)])
    func eachAct(_ request: ItemRequest, _ text: String) { #expect(request.saidBack(in: text) == .act, "\(text)") }

    /// People say these to each other about anything.
    @Test(arguments: [
        (follow, "segue"), (follow, "Ok, segue."), (follow, "follow"), (follow, "Subscribe."), (like, "curte"), (like, "like"), (save, "salva"), (save, "save"),
        (comment, "comenta"), (comment, "reply"), (undoRepost, "desfaz"), (undoRepost, "undo"), (unfollow, "unfollow"),
    ] as [(ItemRequest, String)])
    func theVerbAlone(_ request: ItemRequest, _ text: String) { #expect(request.saidBack(in: text) == .verb, "\(text)") }

    @Test(arguments: [
        (repost, "reposta o do Davi", .of(["davi"])), (repost, "pode repostar o post do Davi", .of(["davi"])), (repost, "yes, retweet Davi's post", .of(["davi"])),
        (repost, "repost the post by Davi Rocha", .of(["davi", "rocha"])), (follow, "segue a Lia Souza", .of(["lia", "souza"])),
        (repost, "reposta esse post", .this), (repost, "pode repostar esse", .this), (repost, "repost this one", .this), (like, "like this post", .this),
        (comment, "comenta nesse post", .this), (repost, "reposta o segundo", .position(2)), (repost, "repost the first post", .position(1)),
    ] as [(ItemRequest, String, ItemRequest.Which)])
    func whichItem(_ request: ItemRequest, _ text: String, _ which: ItemRequest.Which) { #expect(request.saidBack(in: text) == .item(which), "\(text)") }

    @Test(arguments: [
        (repost, "não reposta"), (repost, "pode repostar não"), (repost, "não, reposta o da Débora"), (repost, "reposta amanhã"), (repost, "reposta e curte"),
        (repost, "don't retweet it"), (repost, "retweet it tomorrow"), (repost, "yes, but retweet the other one"), (repost, "reposta na quinta"),
        (repost, "tá irritado"), (repost, "dá erro"), (repost, "dá raiva"), (repost, "curte"), (repost, "pode comentar"), (repost, "desfaz o repost"),
        (repost, "sim"), (repost, "pode"), (repost, "yes"), (repost, "ok"), (repost, ""),
        (follow, "segue em frente"), (follow, "pode seguir viagem"), (follow, "yes, follow up with them"), (follow, "deixa de seguir"), (follow, "unfollow her"),
        (comment, "comenta: que foto linda"), (comment, "responde que sim"), (save, "salva o arquivo"), (like, "I like the show"),
        // "Cancela" refuses the question, whatever it is about.
        (undoRepost, "cancela"), (undoRepost, "cancela isso"), (undoRepost, "cancel it"), (undoRepost, "não desfaz"), (undoRepost, "don't undo it"),
        (undoRepost, "pode repostar"), (unfollow, "pode seguir"), (unfollow, "deixa"),
    ] as [(ItemRequest, String)])
    func whatSaysSomethingElse(_ request: ItemRequest, _ text: String) { #expect(request.saidBack(in: text) == nil, "\(text)") }
}
