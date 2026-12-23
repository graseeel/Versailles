import Testing
@testable import VersaillesCore

@Suite("The answer to which one")
struct ItemAnswerTests {
    private func read(_ text: String, open: Bool = false) -> ItemAnswer? { ItemAnswer.read(text, for: .comment, isOpen: open) }

    @Test(arguments: [
        "O do Caio.", "do Caio", "no do Caio", "é o do Caio", "o post do Caio", "quero o do Caio", "pode ser o do Caio", "o do Caio, por favor",
        "Caio's", "Caio’s post", "the one by Caio", "by Caio", "the post from Caio", "Caio's one", "it's Caio's",
    ])
    func whoseItIs(_ text: String) {
        #expect(read(text) == .which(.of(["caio"])), "\(text)")
        #expect(read(text, open: true) == .which(.of(["caio"])), "\(text)")
    }

    /// An article is no mark of an owner.
    @Test(arguments: ["Caio", "o Caio", "no Caio", "the Caio one", "quero Caio"])
    func aNameAloneIsALooseAnswer(_ text: String) { #expect(read(text, open: true) == .loosely(.of(["caio"])), "\(text)") }

    @Test(arguments: [
        ("o segundo", 2), ("Segundo.", 2), ("no segundo", 2), ("o segundo post", 2), ("a segunda", 2), ("o número 2", 2), ("o primeiro", 1), ("o terceiro", 3),
        ("o último", ItemRequest.last), ("the second one", 2), ("second", 2), ("the first post", 1), ("number three", 3), ("the last one", ItemRequest.last),
    ])
    func itsPlaceInTheList(_ text: String, _ position: Int) { #expect(read(text) == .which(.position(position)), "\(text)") }

    @Test(arguments: [
        ("o de cima", ItemAnswer.top), ("de cima", .top), ("o mais de cima", .top), ("the top one", .top), ("the one at the top", .top), ("o post de cima", .top),
        ("o do meio", .middle), ("do meio", .middle), ("the middle one", .middle), ("the one in the middle", .middle),
        ("o de baixo", .bottom), ("o debaixo", .bottom), ("a de baixo", .bottom), ("the bottom one", .bottom), ("bottom", .bottom),
    ])
    func itsPlaceOnTheScreen(_ text: String, _ place: ItemAnswer) { #expect(read(text) == place, "\(text)") }

    @Test(arguments: ["Esse aqui.", "esse post", "nesta foto", "this one", "this post"])
    func theOneUnderTheMouse(_ text: String) { #expect(read(text) == .which(.this), "\(text)") }

    @Test(arguments: ["esse", "nesse", "This."])
    func thisAloneIsALooseAnswer(_ text: String) { #expect(read(text) == .loosely(.this), "\(text)") }

    @Test(arguments: ["cancela", "deixa", "deixa pra lá", "nenhum", "nenhum deles", "none of them", "never mind", "cancel"])
    func noneOfThem(_ text: String) {
        #expect(read(text) == .refusal, "\(text)")
        #expect(read(text, open: true) == .refusal, "\(text)")
    }

    /// "No" is Portuguese for "in the", too.
    @Test func inTheSecondIsNoRefusal() {
        #expect(read("no segundo", open: true) == .which(.position(2)))
        #expect(read("no do meio") == .middle)
        #expect(read("no") == .refusal)
    }

    /// A bare "não" in a room may be said to anybody.
    @Test func aBareNoIsOnlyForWhoeverCalled() {
        #expect(read("não") == .refusal)
        #expect(read("não", open: true) != .refusal)
    }

    @Test(arguments: [
        "o segundo tempo começou", "na segunda", "segunda", "quinta", "um segundo", "isso", "está", "esse menino não para", "esse carro", "o do Caio?", "e o",
        "a primeira vez que eu fui lá", "the second half started", "that", "o último que sair apaga a luz", "o de cima caiu", "do meio pra lá",
    ])
    func talkSaysNoPlace(_ text: String) {
        switch read(text, open: true) {
        // A name nobody on the screen has: who has the screen refuses it.
        case nil, .which(.of), .loosely(.of): break
        case let other: Issue.record("\(text): \(String(describing: other))")
        }
    }
}
