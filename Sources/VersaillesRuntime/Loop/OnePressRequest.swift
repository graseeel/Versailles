import Foundation
import VersaillesCore

/// A request that one press on the screen it was said on answers, with nothing else in the words: "entra no primeiro",
/// "volta pra outra aba", "skip this one", "continua a série". Once that press opened another page, or moved on to the next
/// item, the request is over. Asked again, the model reads the same words over the new page and finds a "first" there too.
///
/// So it is with one scroll all the way, for "volta pro começo", and with what selects the text of "select this paragraph".
///
/// A name or one more thing to do leaves it to the model, as before: "abre o primeiro e-mail da Ana" may be about a screen
/// still to be reached, and "entra no primeiro e rola até o fim" has only begun.
enum OnePressRequest {
    /// Whether the last step of the turn, taken on `before`, did what `request` asks, with `now` the screen it left.
    static func isDone(
        _ request: String, by last: RepeatedStepGuard.Worked?, on before: AccessibilitySnapshot?, leaving now: AccessibilitySnapshot?,
        system: HostSystem = .current
    ) -> Bool {
        guard let last, last.byModel else { return false }
        if case let .scroll(_, dx, dy) = last.action {
            guard end(of: request).map({ $0 == ScrollWay(dx: dx, dy: dy) }) == true else { return false }
            guard system == .windows else { return true }
            // On Windows a wheel sent is not a page moved: only the screen it left proves the request is done.
            if last.changedScreen { return true }
            guard let before, let now else { return false }
            return now.isAnotherPage(than: before) || ContinuousScreenChange.fingerprint(before) != ContinuousScreenChange.fingerprint(now)
        }
        if selectsText(last.action), asksOnlyToSelect(request) { return true }
        guard !last.scene.isInDialog, let before, let now, let way = way(of: request) else { return false }
        switch last.action {
        case .click, .performElementAction, .press: break
        default: return false
        }
        if now.isAnotherPage(than: before) { return true }
        // A question that opened over the window is still to be answered.
        guard !now.elements.contains(where: DialogText.isDialog) || before.elements.contains(where: DialogText.isDialog) else { return false }
        if isAnotherWindow(now, than: before) { return true }
        return way == .onward && last.changedScreen
            && last.scene.targetName.map { !onwardNames.isDisjoint(with: words($0)) } == true
    }

    enum Way: Equatable {
        /// Opens or shows what is pointed at.
        case there
        /// Leaves this one for the next or the one before, which some players show on the same page.
        case onward
    }

    /// What the words ask one press for; nil when they ask for more, or name something.
    static func way(of request: String) -> Way? {
        var said = words(request)[...]
        said = said.drop(while: courtesy.contains)
        while let last = said.last, courtesy.contains(last) { said.removeLast() }
        guard let first = said.first else { return nil }
        let isVerb = opening.contains(first) || onward.contains(first) || goingOn.contains(first)
        let object = (isVerb ? said.dropFirst() : said).drop(while: small.contains)
        guard let pointed = object.first else { return nil }
        let things = object.dropFirst()
        // "Pula a abertura", "continua a série": the one thing on the screen the verb can be about.
        if goingOn.contains(first) || skipping.contains(first), object.count == 1 { return skipping.contains(first) ? .onward : .there }
        guard pointing.contains(pointed) || neighbour.contains(pointed), things.count <= 1,
              things.allSatisfy({ onScreen.contains($0) || neighbour.contains(pointed) && played.contains($0) }) else { return nil }
        return onward.contains(first) || neighbour.contains(pointed) ? .onward : .there
    }

    /// The end of the page the words ask to go to, and nothing more: "volta lá pro começo", "scroll to the bottom of the page".
    static func end(of request: String) -> ScrollWay? {
        let said = words(request).filter { !courtesy.contains($0) && !small.contains($0) && !["ate", "of"].contains($0) }
        guard said.count == 2 || said.count == 3 && ["pagina", "page"].contains(said[2]), opening.contains(said[0]) || scrolling.contains(said[0]) else { return nil }
        if ["comeco", "inicio", "topo", "top", "beginning"].contains(said[1]) { return .top }
        return ["fim", "final", "bottom", "end"].contains(said[1]) ? .bottom : nil
    }

    private static func selectsText(_ action: Action) -> Bool {
        switch action {
        case let .click(_, .left, count): count >= 2
        case .drag: true
        case let .press(combo): combo.key == "a" && combo.modifiers == [.command]
        default: false
        }
    }

    /// "Seleciona o primeiro parágrafo", and nothing to do with it after.
    static func asksOnlyToSelect(_ request: String) -> Bool {
        let pieces = request.split(whereSeparator: ",;".contains).map { words(String($0)).drop(while: courtesy.contains) }.filter { !$0.isEmpty }
        guard pieces.count == 1, let verb = pieces[0].first, ["seleciona", "selecione", "selecionar", "select"].contains(verb) else { return false }
        return !RequestHints.copies(Array(pieces[0])) && pieces[0].allSatisfy { !["e", "and", "then", "depois"].contains($0) }
    }

    /// Another application, or a window with another title. The counter some pages put before the title is not part of it.
    static func isAnotherWindow(_ now: AccessibilitySnapshot, than before: AccessibilitySnapshot) -> Bool {
        if now.app.pid != before.app.pid { return true }
        guard let was = before.windowTitle, let title = now.windowTitle, !title.isEmpty else { return false }
        return TabSearch.comparable(was) != TabSearch.comparable(title)
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    private static let opening: Set<String> = [
        "abre", "abra", "abrir", "entra", "entre", "entrar", "clica", "clique", "clicar", "vai", "va", "ir", "volta", "volte", "voltar",
        "seleciona", "selecione", "escolhe", "escolha", "acessa", "acesse", "mostra", "mostre",
        "open", "enter", "go", "click", "select", "choose", "pick", "switch", "show", "return",
    ]
    private static let scrolling: Set<String> = ["sobe", "suba", "subir", "desce", "desca", "descer", "rola", "role", "rolar", "scroll", "jump"]
    private static let skipping: Set<String> = ["pula", "pule", "pular", "skip"]
    private static let onward: Set<String> = skipping.union(["passa", "passe", "passar", "avanca", "avance", "avancar"])
    private static let goingOn: Set<String> = ["continua", "continue", "continuar", "retoma", "retome", "retomar"]
    private static let small: Set<String> = [
        "o", "a", "ao", "no", "na", "pro", "pra", "para", "em", "do", "da", "the", "to", "on", "in", "into", "back", "over",
    ]
    private static let pointing: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta", "ultimo", "ultima",
        "outro", "outra", "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "ele", "ela", "nele", "nela", "nesse", "nessa",
        "neste", "nesta", "naquele", "naquela", "first", "second", "third", "fourth", "fifth", "last", "other", "this", "that", "it",
    ]
    private static let neighbour: Set<String> = ["proximo", "proxima", "seguinte", "anterior", "next", "previous"]
    /// Things every screen has. Any other name may be of a screen that is not this one.
    private static let onScreen: Set<String> = [
        "aba", "guia", "janela", "pagina", "link", "item", "resultado", "opcao", "tab", "window", "page", "result", "option", "1",
    ]
    private static let played: Set<String> = [
        "musica", "faixa", "video", "episodio", "capitulo", "slide", "foto", "song", "track", "episode", "chapter", "photo",
    ]
    private static let onwardNames: Set<String> = [
        "proximo", "proxima", "seguinte", "avancar", "pular", "anterior", "voltar", "next", "skip", "forward", "previous", "back",
    ]
    private static let courtesy: Set<String> = [
        "por", "favor", "please", "ai", "la", "agora", "now", "entao", "then", "ok", "okay", "so", "pode", "mim", "can", "could", "you", "for", "me",
    ]
}
