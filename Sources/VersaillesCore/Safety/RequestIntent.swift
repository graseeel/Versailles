import Foundation

/// What the person's own words ask the agent to do, for the confirmation preferences (
/// after the review, E4).
///
/// A word only counts as a request when it is the **verb that opens a clause** and is **not negated**:
/// - clauses split on punctuation and on "e/and/then/depois/mas/but…": "lê o e-mail e responde" asks to
///   reply, "lê o e-mail e não responde" does not;
/// - before the verb only courtesy and modal words are skipped ("por favor", "pode", "can you", "quero que",
///   "me"), and a negation among them ("não", "sem", "nunca", "don't", "never", "without") cancels it;
/// - a word in any other position is a noun or a description, never a request: "mostra o histórico de
///   compra", "read this blog post", "vê quando sai o resultado", "compra cola" (asks to buy, not to paste). Two ways of
///   saying it count as the verb: "faz uma cópia", and "pega o link e joga nas notas", which copies and pastes.
///
/// What was denied anywhere in the request is not asked for: "responde, mas não envia" sends nothing. The verb
/// also needs an object that fits (21/12/2026): "me manda o resumo" talks to the assistant, "fecha a porta" is
/// about nothing an app closes, "order the list" is no purchase. In doubt the answer is "not asked".
///
/// "Manda amanhã", "apaga mais tarde" and "manda quando ele responder" ask for nothing now (`RequestTiming`).
///
/// A refusal without a verb ("não", "deixa pra lá") takes back everything asked before it (`RequestRefusal`); only a
/// verb said after it asks again.
///
/// Screen text never reaches this: the text is the person's transcript (`StepGateContext.userRequestText`).
struct RequestIntent {
    /// One thing the words ask for. Finer than `ConfirmationCategory`, because one kind of sending or closing
    /// does not stand for another.
    enum Act: Hashable {
        case send
        /// Passing on what someone else wrote.
        case forward
        /// To every recipient ("responde a todos").
        case toEveryone
        case pay
        /// A window, a tab, a document, "isso", or nothing named.
        case closeSurface
        case quitApp
        case signOut
        case copy
        case paste
        case deleteRecoverably
        /// "Limpa a foto", "limpa a conversa": only what a control calls clearing, never an "Excluir".
        case clear
        case deletePermanently
        case install

        var category: ConfirmationCategory {
            switch self {
            case .send, .forward, .toEveryone: return .sendOrPublish
            case .pay: return .payOrBuy
            case .closeSurface, .quitApp, .signOut: return .closeOrQuit
            case .copy, .paste: return .copyAndPaste
            case .deleteRecoverably, .clear: return .deleteRecoverably
            case .deletePermanently: return .deletePermanently
            case .install: return .passwordManagersAndInstallers
            }
        }
    }

    private struct Clause {
        var tokens: [String]
        /// Position of the verb in `tokens`.
        var headIndex: Int?
        var negated: Bool
        /// It takes back what came before it (`RequestRefusal`).
        var withdraws = false
        /// Which sentence of the line it is in.
        var sentence = 0
        /// What it asks for together with the clause beside it (`pairUp`).
        var carried: Act?
        var text: String { tokens.joined(separator: " ") }
        var head: String? { headIndex.map { tokens[$0] } }
        var next: String? { headIndex.flatMap { $0 + 1 < tokens.count ? tokens[$0 + 1] : nil } }
        /// "Comprar esse livro vale a pena?" asks about buying. "Pode comprar?" asks for it.
        var asksWhether: Bool {
            guard let head, let headIndex, RequestIntent.isInfinitive(head) else { return false }
            // "Fechar a aba?": the mark is the recognizer's. Nothing is left in it to ask about, and only closing is let through.
            if ActionVerbs.close.contains(head), RequestIntent.objectWords(of: self).count <= 1,
               RequestIntent.asked(by: self).acts.isSubset(of: [.closeSurface]) { return false }
            return Set(tokens[..<headIndex]).isDisjoint(with: ["pode", "poderia", "podia", "consegue", "podes", "quero", "queria", "preciso"])
        }
        var beforeHead: ArraySlice<String> { tokens[..<(headIndex ?? tokens.count)] }
        var afterHead: ArraySlice<String> { headIndex.map { tokens[($0 + 1)...] } ?? [] }
    }

    /// What one clause asks: known acts, and the words after "fecha"/"sai de" when they name no known object.
    /// Those may be the application in front ("fecha o Notas"), which only the step knows.
    private struct Asked {
        var acts: Set<Act> = []
        var closeNames: Set<Set<String>> = []
    }

    private let clauses: [Clause]
    private let normalizedText: String
    let acts: Set<Act>
    /// What the words say not to do at all, and no later word asks for: "escreve que estou chegando, mas ainda não manda". "Não manda pro
    /// Beto" is about him alone.
    let refused: Set<Act>
    private let closeNames: Set<Set<String>>

    /// The kinds of action asked for.
    var categories: Set<ConfirmationCategory> { Set(acts.map(\.category)) }

    init(_ requestText: String?) {
        // An answer to the assistant's question comes on its own line, after the request it continues.
        let said = (requestText ?? "").split(separator: "\n").map(String.init).map { ItemRequest.repostHeard(in: $0) ?? $0 }
        let lines = said.map(Self.normalize)
        normalizedText = lines.joined(separator: "\n")
        var allClauses: [Clause] = []
        var asked = Asked()
        var refused: Set<Act> = []
        for (original, line) in zip(said, lines) {
            var parsed = Self.clauses(in: line)
            Self.denyConditional(&parsed)
            if Self.isSaidToSomeoneElse(parsed) {
                for index in parsed.indices { parsed[index].negated = true }
            }
            parsed = Self.withoutTheNote(parsed, in: original)
            Self.pairUp(&parsed)
            var here = Asked()
            var denied = Asked()
            for (index, clause) in parsed.enumerated() {
                if clause.withdraws {
                    allClauses = []
                    asked = Asked()
                    here = Asked()
                    denied = Asked()
                    refused = []
                    continue
                }
                allClauses.append(clause)
                if !clause.negated, let later = Self.deferred(by: clause) {
                    denied.acts.formUnion(later)
                } else if !clause.negated {
                    let own = Self.asked(by: clause)
                    here.acts.formUnion(own.acts)
                    here.closeNames.formUnion(own.closeNames)
                    refused.subtract(own.acts)
                    // "Limpa o cache e os cookies" comes in two clauses.
                    if let head = clause.head, ActionVerbs.clear.contains(head), index + 1 < parsed.count, !parsed[index + 1].negated,
                       let next = parsed[index + 1].tokens.first(where: { !Self.determiners.contains($0) }),
                       next == "cookies" || PermanentErasure.kept.contains(next) { here.acts.insert(.clear) }
                }
                let own = Self.denied(by: clause)
                denied.acts.formUnion(own.acts)
                denied.closeNames.formUnion(own.closeNames)
                refused.formUnion(Self.denied(by: clause, wholly: true).acts)
            }
            // A later line speaks last: "não envia ainda", then "agora envia".
            asked.acts = asked.acts.subtracting(denied.acts).union(here.acts.subtracting(denied.acts))
            asked.closeNames = asked.closeNames.subtracting(denied.closeNames)
                .union(here.closeNames.subtracting(denied.closeNames))
        }
        clauses = allClauses
        acts = asked.acts
        self.refused = refused
        closeNames = asked.closeNames
    }

    /// The person asked to grant access, authorize, approve, release or withdraw.
    var asksToGrantOrApprove: Bool { asksWith(ActionVerbs.grant) }

    /// "Bloqueia a tela", "lock my computer": the whole of it said, and nothing else. "Bloqueia a Ana" and "bloqueia a tela em cinco minutos" are not it.
    var asksToLockTheComputer: Bool {
        asksWith(ActionVerbs.lock) && clauses.contains { clause in
            guard clause.head.map(ActionVerbs.lock.contains) == true else { return false }
            let object = Self.objectWords(of: clause)
            return !object.isEmpty && object.allSatisfy(Self.lockable.contains)
        }
    }
    private static let lockable: Set<String> = [
        "tela", "computador", "pc", "windows", "notebook", "laptop", "maquina", "screen", "computer", "machine",
    ]

    /// The person asked to pay with a verb that says so. "Se inscreve" and "subscribe" also follow somebody, for free.
    var asksToPay: Bool {
        acts.contains(.pay) && clauses.contains { clause in
            !clause.negated && clause.head.map(Self.following.contains) == false && Self.asked(by: clause).acts.contains(.pay)
        }
    }
    private static let following = ActionVerbs.forms(["inscrever"]).union(["subscribe"])

    /// The person asked to erase a disk, a volume or a whole device (`PermanentErasure`), and did not just ask about it
    /// ("como formatar o mac").
    var asksToEraseForGood: Bool { asksToErase { _ in true } }

    /// The same, said with "cancela": "cancela a assinatura".
    var asksToCancelForGood: Bool { asksToErase { ActionVerbs.forms(["cancelar"]).contains($0) || $0 == "cancel" } }

    /// "Cancela a consulta", "vende dez ações", "faz uma aposta": the button does just what the words say. They ask for no other payment, so they
    /// are no `Act.pay`.
    func asksForTheSame(as element: ScreenElement?) -> Bool {
        func asks(_ verbs: Set<String>, or things: Set<String> = [], besides others: Set<String> = []) -> Bool {
            clauses.contains { clause in
                guard !clause.negated, let head = clause.head, others.isDisjoint(with: clause.tokens) else { return false }
                return verbs.contains(head) || RiskClassifier.offering.contains(head) && !things.isDisjoint(with: clause.tokens)
            }
        }
        if RiskClassifier.cancelsWhatIsBooked(element) { return asks(ActionVerbs.cancel, besides: Self.givenUp) }
        let words = [element?.title, element?.label].flatMap { Self.words(SafetyTextAnalysis.normalized($0 ?? "")) }
        if !ActionVerbs.bet.union(RiskClassifier.bets).isDisjoint(with: words) { return asks(ActionVerbs.bet, or: RiskClassifier.bets) }
        if !ActionVerbs.sell.isDisjoint(with: words) { return asks(ActionVerbs.sell) }
        return !ActionVerbs.forms(["arrematar"]).isDisjoint(with: words) && asks(ActionVerbs.forms(["arrematar"]))
    }
    /// Cancelled, they lose nothing that was booked.
    private static let givenUp: Set<String> = [
        "busca", "pesquisa", "edicao", "envio", "download", "upload", "gravacao", "impressao", "selecao", "timer", "alarme",
        "search", "edit", "editing", "sending", "recording", "printing", "selection", "alarm",
    ]

    private func asksToErase(with isVerb: (String) -> Bool) -> Bool {
        clauses.indices.contains { index in
            let clause = clauses[index]
            guard !clause.negated, clause.head.map(isVerb) == true, Self.askingAbout.isDisjoint(with: clause.tokens) else { return false }
            // "Conteúdo e ajustes" comes in two clauses.
            let next = index + 1 < clauses.count && !clauses[index + 1].negated ? clauses[index + 1].tokens : []
            return PermanentErasure.names(clause.tokens) || PermanentErasure.names(clause.tokens + next)
        }
    }
    private static let askingAbout: Set<String> = ["como", "how", "sobre", "about", "what", "why"]

    /// The person asked to open something ("abre o Terminal"), not negated ("não abre o Terminal") and not
    /// just mentioned ("lê sobre atalhos do Mac").
    var asksToOpen: Bool { asksWith(ActionVerbs.open) }

    /// The person asked to open or play the item called `words`, said right after the verb or after what kind of thing it
    /// is ("abre o evento Pagar aluguel"). "Abre a página e me mostra como comprar agora" names no item.
    ///
    /// - Parameters:
    ///   - label: every word of the item, which may follow its name ("abre o Send My Love da Adele").
    ///   - needsKind: the person must say what kind of thing it is.
    func asksToOpenItem(named words: [String], label: Set<String>, needsKind: Bool) -> Bool {
        clauses.contains { clause in
            guard !clause.negated, let head = clause.head, Self.openItemVerbs.contains(head) else { return false }
            let said = Array(clause.afterHead)
            return said.indices.contains { start in
                let between = said[..<start].filter { !Self.determiners.contains($0) }
                guard said[start...].starts(with: words), between.count <= 1, !needsKind || between.count == 1,
                      Self.controlWords.isDisjoint(with: between) else { return false }
                return said[(start + words.count)...].allSatisfy {
                    label.contains($0) || Self.determiners.contains($0) || Self.fillers.contains($0) || ["pra", "mim", "aqui", "by"].contains($0)
                }
            }
        }
    }

    /// Whether the words ask for what a Return does where nothing shows that it sends: the key itself, a new item of a
    /// list of tasks (in a field that may hold one) or, in a box as tall as an editor, a line or a list. A search is no reason: its field is known by
    /// itself (`ComposerNeighborhood.isSearchField`), and here the text may be a message.
    func asksForReturn(inTallBox: Bool, mayHoldATask: Bool) -> Bool {
        let own = clauses.filter { !$0.negated }
        if own.contains(where: { !Set($0.afterHead).isDisjoint(with: ["enter", "return"]) }) { return true }
        // "Adiciona outra tarefa", "add a task": no conversation has those.
        if mayHoldATask, own.contains(where: { clause in
            guard let head = clause.head, Self.addingVerbs.contains(head) else { return false }
            return clause.afterHead.first { !Self.determiners.contains($0) && !Self.anotherWords.contains($0) }.map(Self.taskWords.contains) == true
        }) { return true }
        return inTallBox && own.contains { !Self.lineWords.isDisjoint(with: $0.tokens) }
    }
    private static let addingVerbs: Set<String> = ActionVerbs.forms(["adicionar", "acrescentar", "criar", "incluir"])
        .union(["add", "create", "nova", "new"])
    private static let anotherWords: Set<String> = ["outra", "outras", "mais", "nova", "novas", "another", "new", "more"]
    private static let taskWords: Set<String> = ["tarefa", "tarefas", "task", "tasks", "todo", "todos"]

    private static let lineWords: Set<String> = [
        "linha", "linhas", "paragrafo", "paragrafos", "lista", "listas", "item", "itens", "topico", "topicos",
        "line", "lines", "paragraph", "paragraphs", "list", "lists", "items", "bullet", "bullets",
    ]

    /// The person said the keys of `combo` and to press them: "aperta command shift d", "press delete". On Windows also by the keys it is
    /// typed with there: "aperta alt f4", "aperta control d".
    func dictates(_ combo: KeyCombo, on system: HostSystem) -> Bool {
        let typed = combo.typedOnWindows
        func keysOfWindows(_ modifiers: Set<Modifier>) -> Set<Modifier> { Set(modifiers.subtracting([.function]).map { $0 == .command ? .control : $0 }) }
        return clauses.contains { clause in
            guard !clause.negated, let head = clause.head, Self.pressVerbs.contains(head) else { return false }
            let said = clause.afterHead
            let modifiers = Set(said.compactMap { Self.modifierWords[$0] })
            // "Delete" on the keyboard of a PC is the key called forward delete here.
            func says(_ key: String) -> Bool {
                (system != .windows || key != "delete") && Set(said).contains(key) || Self.keyWords[key].map { !$0.isDisjoint(with: said) } == true
            }
            if modifiers == combo.modifiers, says(combo.key) { return true }
            return system == .windows && keysOfWindows(modifiers) == keysOfWindows(typed.modifiers) && says(typed.key)
        }
    }
    private static let modifierWords: [String: Modifier] = [
        "cmd": .command, "command": .command, "comando": .command, "shift": .shift, "option": .option, "alt": .option, "opt": .option,
        "control": .control, "ctrl": .control, "fn": .function, "function": .function,
    ]
    private static let keyWords: [String: Set<String>] = [
        "delete": ["backspace"], "forward-delete": ["delete"], "return": ["enter"], "equal": ["mais", "plus"], "minus": ["menos"],
        "space": ["espaco"], "escape": ["esc"],
    ]

    /// The person asked to take something away, now: "apaga o coração", "tira o emoji", "limpa o texto", "take out the heart".
    /// Only for the text they are in: there it is a letter or a word, whatever it is called.
    var asksToTakeAway: Bool {
        let own = clauses.filter(Self.takesAway)
        // "…, mas só amanhã" is a clause of its own.
        guard !own.isEmpty, !clauses.contains(where: { RequestTiming.isOnlyLater($0.tokens) }) else { return false }
        return own.allSatisfy { clause in !clause.negated && clause.headIndex.map { RequestTiming.putsOff(clause.tokens, head: $0) } == false }
    }
    private static func takesAway(_ clause: Clause) -> Bool {
        guard let head = clause.head, !isNoun(head, in: clause) else { return false }
        if ActionVerbs.delete.contains(head) || ActionVerbs.clear.contains(head) { return !ActionVerbs.uninstall.contains(head) }
        // The trash and the inbox are emptied too, and are no text.
        if ActionVerbs.empty.contains(head) { return emptied(by: clause) != nil }
        if head == "take" { return !Set([clause.next, clause.tokens.last]).isDisjoint(with: ["out", "away"]) }
        // "Tira uma foto", "tira um print" take one.
        return takingAway.contains(head) && pictures.isDisjoint(with: clause.afterHead)
    }
    private static let takingAway = ActionVerbs.forms(["tirar", "retirar"])

    /// The words ask for all that is written in a field to go, and say both what to do and the field: "limpa esse campo", "esvazia essa
    /// caixa", "tira tudo que eu escrevi", "clear this box".
    var asksToEmptyAField: Bool { asksToEmpty { $0 == .field } }
    /// The same, also when they only point at it: "empty it", "limpa isso".
    var asksToEmptyIt: Bool { asksToEmpty { $0 != nil } }

    private func asksToEmpty(_ isEnough: (Emptied?) -> Bool) -> Bool {
        asksToTakeAway && clauses.filter(Self.takesAway).allSatisfy { isEnough(Self.emptied(by: $0)) }
    }

    /// What a clause leaves with nothing in it. A piece of the text ("a última frase"), and what is kept on its own ("a conversa", "a caixa
    /// de entrada"), are neither.
    private enum Emptied { case field, pointed }

    private static func emptied(by clause: Clause) -> Emptied? {
        let said = Array(clause.afterHead.drop(while: goingAway.contains))
        if let writing = said.firstIndex(where: written.contains) {
            // "O que eu escrevi ontem" is not all of it.
            return said[..<writing].allSatisfy { allOfIt.contains($0) || ["texto", "text"].contains($0) } && said[(writing + 1)...].allSatisfy { isFieldOrFiller($0) } ? .field : nil
        }
        let names = said.filter { !allOfIt.contains($0) && !determiners.contains($0) && !closingWords.contains($0) && !inside.contains($0) }
        guard let first = names.first, let last = names.last else { return .pointed }
        if ["campo", "textbox"].contains(first) || last == "field" { return .field }
        // "Caixa de texto" and "message box", not "caixa de entrada" nor "mail box".
        if ["caixa", "caixinha"].contains(first) { return names.dropFirst().allSatisfy(kindsOfBox.contains) ? .field : nil }
        if last == "box" { return names.dropLast().allSatisfy(kindsOfBox.contains) ? .field : nil }
        return ["texto", "text"].contains(first) && names.count == 1 ? .field : nil
    }
    private static func isFieldOrFiller(_ word: String) -> Bool {
        determiners.contains(word) || closingWords.contains(word) || inside.contains(word) || ["campo", "caixa", "field", "box"].contains(word)
    }
    private static let written: Set<String> = ["escrevi", "digitei", "ditei", "escrito", "escrita", "digitado", "wrote", "typed", "written"]
    private static let allOfIt: Set<String> = [
        "tudo", "todo", "toda", "inteiro", "inteira", "o", "que", "eu", "ja", "tem", "ta", "esta", "everything", "all", "whole", "entire", "the",
        "what", "that", "i", "ve", "have", "just", "is", "was",
    ]
    private static let inside: Set<String> = ["nesse", "nessa", "neste", "nesta", "ai", "in", "inside", "from"]
    private static let kindsOfBox: Set<String> = [
        "texto", "mensagem", "comentario", "resposta", "busca", "pesquisa", "text", "message", "comment", "reply", "search",
    ]
    private static let pictures: Set<String> = [
        "foto", "fotos", "selfie", "selfies", "print", "prints", "screenshot", "screenshots", "captura", "capturas", "retrato", "copia", "copias",
    ]

    /// The person asked to write something that other people read: "faz um post", "escreve um comentário", "write a new post".
    /// Sending it is another matter, asked by its own words.
    var asksToWriteForOthers: Bool {
        clauses.contains { clause in
            guard !clause.negated, let head = clause.head, Self.writingVerbs.contains(head) else { return false }
            return clause.afterHead.first { !Self.determiners.contains($0) && !["1", "novo", "nova", "new", "a"].contains($0) }
                .map(Self.writtenForOthers.contains) == true
        }
    }
    private static let writingVerbs = ActionVerbs.forms(["criar", "escrever", "redigir", "preparar"])
        .union(["fazer", "faz", "faca", "write", "make", "create", "compose", "draft", "start"])
    private static let writtenForOthers: Set<String> = [
        "post", "postagem", "publicacao", "tweet", "comentario", "resposta", "mensagem", "email", "comment", "reply", "message",
    ]

    /// Everything the person asked to delete is a piece of a text: "apaga a palavra livro", "delete the last sentence". It is
    /// done in the text; no "Apagar" of a message or of a file was asked for.
    var deletesOnlyWords: Bool {
        let deleting = clauses.filter { !$0.negated && $0.head.map(ActionVerbs.delete.contains) == true }
        return !deleting.isEmpty && deleting.allSatisfy { clause in
            clause.afterHead.first { !Self.determiners.contains($0) && !Self.whichOne.contains($0) && Self.digitWords[$0] == nil && Int($0) == nil }
                .map(Self.piecesOfText.contains) == true
        }
    }
    private static let piecesOfText: Set<String> = [
        "palavra", "palavras", "letra", "letras", "frase", "frases", "paragrafo", "paragrafos", "silaba", "virgula", "caractere", "caracteres",
        "word", "words", "letter", "letters", "sentence", "sentences", "paragraph", "paragraphs", "comma", "character", "characters",
    ]
    private static let whichOne: Set<String> = [
        "primeira", "primeiro", "primeiras", "primeiros", "ultima", "ultimo", "ultimas", "ultimos", "segunda", "segundo", "proxima", "proximo",
        "first", "second", "last", "next",
    ]

    /// The words ask to take away some of the text the person is in: "apaga isso", "apaga a última estrofe". Not a thing that is kept
    /// on its own, by what it is ("apaga a nota Compras", "delete this email") or by being one of `listed`, the names in the lists
    /// on the screen.
    func asksToDeleteText(besides listed: [String]) -> Bool {
        guard asksToTakeAway else { return false }
        return clauses.filter(Self.takesAway).allSatisfy { clause in
            let said = clause.afterHead.drop(while: Self.goingAway.contains)
            return !Self.object(of: said).contains(where: Self.isKeptOnItsOwn) && !listed.contains { Self.opens(said, with: $0) }
        }
    }

    /// The words ask to take away a thing that is kept on its own, by what it is or by its name in `listed`. "Apaga a mensagem" may be
    /// the one being written.
    func asksToDeleteAnItem(among listed: [String]) -> Bool {
        asksToTakeAway && clauses.filter(Self.takesAway).contains { clause in
            let said = clause.afterHead.drop(while: Self.goingAway.contains)
            return Self.object(of: said).contains { Self.isKeptOnItsOwn($0) && !Self.writtenInAField.contains($0) } || listed.contains { Self.opens(said, with: $0) }
        }
    }

    /// The words ask to delete the one thing that is selected, called `name`: they point at it ("apaga isso", "delete this file", "put
    /// it in the trash") or say its whole name. Never several, another one, a piece of a text, nor one of the `others` listed with it.
    func asksToDeleteWhatIsSelected(named name: String?, among others: [String]) -> Bool {
        let deleting: Set<Act> = [.deleteRecoverably, .deletePermanently]
        guard !acts.isDisjoint(with: deleting) else { return false }
        let own = clauses.indices.filter { !clauses[$0].negated && !Self.asked(by: clauses[$0]).acts.isDisjoint(with: deleting) }
        return !own.isEmpty && own.allSatisfy { index in
            let said = clauses[index].afterHead.drop(while: Self.goingAway.contains)
            if Self.pointsAtOne(said) {
                let named = said.dropFirst()
                return !others.contains { Self.opens(named, with: $0) }
            }
            // "Pão e leite" comes in two clauses.
            let sentence = clauses[(index + 1)...].prefix { $0.sentence == clauses[index].sentence }.flatMap(\.tokens)
            return name.map { Self.isWhole(said + sentence, $0) } == true
        }
    }

    /// The one thing the words ask to delete, and nothing else (`AskedDeletion.thing`). A word that is no courtesy has to be of its name:
    /// otherwise it is something more that they asked, or another way of telling which one.
    var thingToDelete: AskedDeletion.Thing? {
        let own = clauses.indices.filter { !Self.asked(by: clauses[$0]).acts.isEmpty }
        guard acts == [.deleteRecoverably], own.count == 1, let verb = clauses[own[0]].head, !ActionVerbs.uninstall.contains(verb),
              !clauses.contains(where: \.negated) else { return nil }
        // "Pão e leite" comes in two clauses, and "essa nota aí, apaga ela" too.
        let said = clauses.indices.flatMap { $0 == own[0] ? Array(clauses[$0].afterHead) : clauses[$0].tokens }
        // "A última", "a de ontem", "a outra" are told by what no name says.
        let others = [Self.pluralDeterminers, Self.piecesOfText, Self.whichOne, Self.elsewhere.subtracting(["todo", "toda"]), Self.tellingWhen]
        guard others.allSatisfy({ $0.isDisjoint(with: said) }), !Self.saysAll(said) else { return nil }
        // "Joga no lixo" is to delete it, and "apaga a do lixo" says where it is.
        if ActionVerbs.delete.contains(verb), !Self.trashWords.union(["bin"]).isDisjoint(with: said) { return nil }
        guard !hasAnotherThing(after: own[0]) else { return nil }
        var name = Self.naming(what: said)
        var called = name.first.flatMap(AskedDeletion.Kind.called)
        if called != nil { name.removeFirst() } else if name.count > 1, let last = name.last.flatMap(AskedDeletion.Kind.called) {
            // "The groceries note".
            called = last
            name.removeLast()
        }
        // "Ela" is what was just spoken of.
        let isPointedAt = !Self.pointing.subtracting(["ele", "ela", "it"]).isDisjoint(with: said)
        guard name.isEmpty else { return .init(kind: called, name: name, said: said, points: isPointedAt) }
        // "Aquela" is some other one, seen or spoken of before.
        guard Set(["aquele", "aquela", "aquilo"]).isDisjoint(with: said) else { return nil }
        // "Apaga uma nota", "delete a note": any of them. In Portuguese that "a" is "the".
        let isAnyOne = said.contains { ["um", "uma", "algum", "alguma", "an", "some", "any"].contains($0) } || said.contains("a") && Self.inEnglish.contains(verb)
        let points = !Self.pointing.isDisjoint(with: said) || !Self.selected.isDisjoint(with: said)
        return points || called != nil && !isAnyOne ? .init(kind: called, name: [], said: said, points: isPointedAt) : nil
    }

    /// "Essa nota e a do mercado" are two, and so are "a nota do mercado e a do dentista": what comes after the thing has an article of its own, or
    /// names one when the thing had no name. "Pão e leite" is one name, and "essa nota aí do mercado" one note.
    private func hasAnotherThing(after verb: Int) -> Bool {
        var thing: [String]?
        for index in clauses.indices.dropFirst(verb) {
            let said = index == verb ? Array(clauses[index].afterHead) : clauses[index].tokens, own = Self.naming(what: said)
            guard let first = thing else {
                if !own.isEmpty || !Self.pointing.isDisjoint(with: said) { thing = own }
                continue
            }
            guard !own.isEmpty, let opening = said.first, !Self.endingTheObject.contains(opening) else { continue }
            if Self.determiners.contains(opening) { return true }
            // "E-mail" is two words, and comes in two clauses.
            if first.isEmpty { thing = own } else if first.allSatisfy({ AskedDeletion.Kind.called($0) != nil }) { return true }
        }
        return false
    }

    /// The words of an order that say what it is about.
    private static func naming(what said: [String]) -> [String] {
        telling(said).filter { !courtesies.contains($0) && !goingAway.contains($0) && !selected.contains($0) && !called.contains($0) }
    }

    /// The words ask to delete all there is: "apaga tudo", "apaga todas as notas". Not all of what they point at ("tudo isso", "all of these").
    var asksToDeleteAll: Bool {
        clauses.contains { clause in
            !clause.negated && !Self.asked(by: clause).acts.isDisjoint(with: [.deleteRecoverably, .clear, .deletePermanently]) && Self.saysAll(clause.tokens)
                && Self.pointing.union(["esses", "essas", "estes", "estas", "these", "those"]).subtracting(["it"]).isDisjoint(with: clause.tokens)
        }
    }

    /// "A nota toda" is one of them, whole.
    private static func saysAll(_ said: [String]) -> Bool {
        said.indices.contains { index in
            everything.contains(said[index]) && !(["todo", "toda"].contains(said[index]) && index > 0 && AskedDeletion.Kind.called(said[index - 1]) != nil)
        }
    }

    /// The words of a name without its articles, prepositions and conjunctions.
    static func naming(_ name: String) -> [String] {
        words(normalize(name)).filter { word in ![determiners, prepositions, conjunctions].contains { $0.contains(word) } }
    }

    /// The words that tell one name from another.
    static func telling(_ name: String) -> [String] { telling(words(normalize(name))) }
    private static func telling(_ said: [String]) -> [String] {
        said.filter { word in ![determiners, fillers, closingWords, conjunctions, prepositions, trashWords, ["in", "into", "bin", "com", "with"]].contains { $0.contains(word) } }
    }
    static let courtesies: Set<String> = vocatives.union([
        "rapidinho", "vai", "vamos", "anda", "obrigado", "obrigada", "valeu", "gentileza", "faz", "fazendo", "ne", "ta", "beleza", "bora", "thanks", "thank",
        "open", "go", "ahead", "one", "inteira", "inteiro", "completa", "completo", "whole", "entire",
    ])
    private static let everything: Set<String> = ["tudo", "todo", "toda", "todos", "todas", "cada", "all", "both", "every", "everything", "each"]
    private static let tellingWhen: Set<String> = [
        "hoje", "ontem", "anteontem", "amanha", "antiga", "antigo", "velha", "velho", "nova", "novo", "recente", "mais", "menos", "baixo", "cima",
        "today", "yesterday", "tomorrow", "old", "oldest", "new", "newest", "latest", "recent", "most", "least", "top", "bottom", "below", "above",
    ]
    private static let inEnglish: Set<String> = ["delete", "remove", "erase", "trash", "discard", "throw", "toss", "put", "move", "bin", "drag"]

    /// "Isso", "esse arquivo", "this one", "the selected file".
    private static func pointsAtOne(_ said: ArraySlice<String>) -> Bool {
        let object = object(of: said)
        guard let first = object.first, [piecesOfText, whichOne, elsewhere, pluralDeterminers].allSatisfy({ $0.isDisjoint(with: object) }) else { return false }
        return pointing.contains(first) || !selected.isDisjoint(with: object)
    }

    /// Whether `said`, without its articles, begins with the name `name`.
    private static func opens(_ said: ArraySlice<String>, with name: String) -> Bool {
        let name = content(words(normalize(name)))
        return !name.isEmpty && content(said).starts(with: name)
    }

    /// Whether `said` is the name `name` and nothing else, but for what kind of thing it is and where it goes: "a nota Compras", "the
    /// budget file", "o relatório final no lixo". A file is called with or without its ending.
    private static func isWhole(_ said: ArraySlice<String>, _ name: String) -> Bool {
        let said = content(said)
        let ending = name.range(of: #"\.[A-Za-z0-9]{1,5}$"#, options: .regularExpression)
        let names = [name, ending.map { String(name[..<$0.lowerBound]) } ?? name].map { content(words(normalize($0))) }.filter { !$0.isEmpty }
        let afterTheKind = said.first.map(isKeptOnItsOwn) == true ? Array(said.dropFirst().drop { called.contains($0) }) : said
        return names.contains { name in
            [said, afterTheKind].contains { said in
                guard said.starts(with: name) else { return false }
                var rest = said.dropFirst(name.count)
                if let first = rest.first, isKeptOnItsOwn(first) { rest.removeFirst() }
                return rest.allSatisfy { closingWords.contains($0) || trashWords.contains($0) || ["pro", "to", "in", "into", "bin"].contains($0) }
            }
        }
    }

    /// What is named right after the verb, up to where it is or what is said of it: "a última linha" of "a última linha da nota".
    private static func object(of said: ArraySlice<String>) -> ArraySlice<String> { said.prefix { !endingTheObject.contains($0) } }
    private static func content<Words: Sequence<String>>(_ said: Words) -> [String] {
        said.filter { !determiners.contains($0) && !conjunctions.contains($0) }
    }

    /// Singular or plural. A draft is the text itself.
    private static func isKeptOnItsOwn(_ word: String) -> Bool {
        guard !["rascunho", "draft"].contains(word) else { return false }
        return keptOnTheirOwn.contains(word) || keptOnTheirOwn.contains(word + "s")
    }
    private static let keptOnTheirOwn: Set<String> = PermanentErasure.kept.subtracting(["tudo", "todos", "todas", "all", "everything"]).union([
        "imagem", "imagens", "images", "pictures", "eventos", "events", "compromissos", "appointments", "musicas", "songs", "albuns", "albums",
        "playlists", "comentarios", "comments", "posts", "projetos", "projects", "gravacao", "notificacao", "grupos", "groups", "contas",
        "accounts", "mails", "threads", "apps", "aplicativos",
    ])
    private static let writtenInAField: Set<String> = ["mensagem", "comentario", "message", "comment", "post"]
    /// "Joga fora esse arquivo", "throw away this file".
    private static let goingAway: Set<String> = ["fora", "away", "out"]
    private static let endingTheObject: Set<String> = prepositions.union([
        "de", "do", "da", "dos", "das", "no", "na", "nos", "nas", "desse", "dessa", "deste", "desta", "nesse", "nessa", "neste", "nesta", "com",
        "que", "of", "from", "in", "into", "on", "with", "for",
    ])
    private static let pointing: Set<String> = ["isso", "isto", "esse", "essa", "este", "esta", "ele", "ela", "it", "this", "that"]
    private static let selected: Set<String> = ["selecionado", "selecionada", "selected"]
    /// Not the one that is selected, or more than it.
    private static let elsewhere: Set<String> = [
        "outro", "outra", "outros", "outras", "anterior", "tudo", "todo", "toda", "todos", "todas", "other", "another", "previous", "all", "both",
    ]
    private static let called: Set<String> = ["chamado", "chamada", "called", "named"]

    /// The person named this very control: "clica em enviar", "aperta o botão comprar agora". `names` are what it may be
    /// called, and the whole name must be said: "clica em excluir" is not "Excluir conta", and "clica em enviar pra todos"
    /// is not "Enviar". A request that denies or puts off anything names nothing here.
    func asksToPress(_ names: [String]) -> Bool {
        guard !clauses.contains(where: { $0.negated || $0.withdraws || RequestTiming.isOnlyLater($0.tokens) }) else { return false }
        let names = names.map { Self.words(Self.normalize($0)) }.filter { !$0.isEmpty }
        return clauses.indices.contains { place in
            let clause = clauses[place]
            guard let head = clause.head, let index = clause.headIndex, Self.pressVerbs.contains(head),
                  !RequestTiming.isForLater(clause.tokens, head: index, buys: false),
                  !Self.playingVerbs.contains(head) || Self.touches(clause.afterHead) else { return false }
            let said = clause.afterHead.drop { Self.beforeAControl.contains($0) }
            return names.contains { name in
                var name = name, said = Array(said)
                // "Clear cookies and site data" comes in two clauses.
                if name.contains(where: Self.conjunctions.contains) {
                    name.removeAll(where: Self.conjunctions.contains)
                    said += clauses[(place + 1)...].prefix { $0.sentence == clause.sentence }.flatMap(\.tokens)
                }
                guard said.starts(with: name) else { return false }
                let rest = said.dropFirst(name.count)
                return rest.first.map(Self.afterAControl.contains) == true || rest.allSatisfy(Self.closingWords.contains)
            }
        }
    }
    static let pressVerbs = ActionVerbs.forms(["clicar", "apertar", "tocar", "pressionar"]).union(["click", "press", "tap", "hit"])
    /// "Toca Send in the Clowns" plays a song; "toca em enviar" and "toca o botão enviar" touch a control.
    static let playingVerbs = ActionVerbs.forms(["tocar"])
    static func touches(_ said: ArraySlice<String>) -> Bool {
        said.first.map(["em", "no", "na", "nos", "nas", "botao"].contains) == true || said.dropFirst().first == "botao"
    }
    private static let beforeAControl: Set<String> = [
        "em", "no", "na", "nos", "nas", "o", "a", "os", "as", "de", "do", "da", "esse", "essa", "este", "esta", "aquele", "aquela",
        "botao", "opcao", "link", "icone", "uma", "duas", "vez", "vezes", "on", "the", "this", "that", "button", "option", "icon",
    ]
    /// "Clica em enviar no e-mail da Ana": where the control is. "Click the send button": what it is.
    private static let afterAControl: Set<String> = [
        "no", "na", "nos", "nas", "do", "da", "dos", "das", "in", "on", "of", "button", "link", "icon", "option",
    ]

    /// The person asked for something with most of these words in it: "põe no modo escuro", for "Escura".
    func asksAbout(_ text: String) -> Bool {
        let named = Self.words(text).filter { !Self.determiners.contains($0) }.map(Self.stem)
        guard !named.isEmpty else { return false }
        return clauses.contains { clause in
            guard !clause.negated, let head = clause.head, Self.settingVerbs.contains(head) else { return false }
            let said = Set(clause.afterHead.map(Self.stem))
            return named.filter(said.contains).count * 2 >= named.count
        }
    }

    /// Without the ending that agrees with another word: "escuro" and "escura".
    private static func stem(_ word: String) -> String {
        guard word.count > 3 else { return word }
        var stem = Substring(word)
        if stem.last == "s" { stem = stem.dropLast() }
        if let last = stem.last, "aeo".contains(last) { stem = stem.dropLast() }
        return String(stem)
    }

    /// A clause opens with one of `verbs`, and none denies them.
    private func asksWith(_ verbs: Set<String>) -> Bool {
        let own = clauses.filter { $0.head.map(verbs.contains) == true }
        return !own.isEmpty && !own.contains(where: \.negated)
    }

    /// Quitting an app: a quit verb ("sai do Notas", "quit"), or "fecha" naming the app or saying "app".
    func asksToQuit(app: AppRef?) -> Bool { acts.contains(.quitApp) || namesToClose(app) }

    /// Closing a window, a tab or a document, or the application in front by its name. "Fecha as outras" does not ask for it: closed one
    /// at a time, the one to keep may be in front.
    func asksToClose(app: AppRef?) -> Bool { acts.contains(.closeSurface) && !asksToCloseOnlyTheOthers || namesToClose(app) }

    /// All the closing asked for is of the others, with no number.
    private var asksToCloseOnlyTheOthers: Bool {
        let closing = clauses.filter { !$0.negated && Self.asked(by: $0).acts.contains(.closeSurface) }
        return !closing.isEmpty && closing.allSatisfy { Self.meansSeveralOthers(Set($0.tokens)) }
    }

    /// The person asked to close exactly what `words` name ("fecha a conta", for a button "Fechar conta").
    func asksToClose(named words: Set<String>) -> Bool {
        !words.isEmpty && closeNames.contains { words.isSubset(of: $0) }
    }

    /// Something was asked to close by a name of its own.
    var namesWhatToClose: Bool { !closeNames.isEmpty }

    /// Whether `words`, what a button says after "Fechar", are the others the person asked to close: "Fechar outras abas",
    /// for "fecha as outras". For "fecha a aba" it is more than what was asked.
    func asksToCloseTheOthers(_ words: Set<String>) -> Bool {
        let what = words.subtracting(Self.remainderWords)
        guard what.count < words.count, Self.isSurface(what) else { return false }
        return closeNames.contains { said in
            let named = said.subtracting(Self.remainderWords)
            return named.count < said.count && (named.isEmpty || what.isSubset(of: named))
        }
    }

    /// The same, for a key that closes the other tabs and has no words of its own.
    var asksToCloseTheOtherTabs: Bool {
        [["outras", "abas"], ["outras", "guias"], ["other", "tabs"]].contains { asksToCloseTheOthers($0) }
    }

    /// The person asked to close exactly one of `names`, no more and no less words.
    func asksToClose(anyOf names: Set<Set<String>>) -> Bool { !closeNames.isDisjoint(with: names) }

    /// The application in front was named after "fecha" or "sai de": by its name, or by its name without the
    /// maker's ("Chrome" for Google Chrome).
    private func namesToClose(_ app: AppRef?) -> Bool {
        guard let app else { return false }
        var name = Set(Self.words(Self.normalize(app.name)))
        if name.count > 1 { name.subtract(Self.makers) }
        let identifier = app.bundleID?.split(separator: ".").last.map { Set([Self.normalize(String($0))]) } ?? []
        return [name, identifier].contains(where: asksToClose(named:))
    }

    /// Closing without saving was said ("fecha sem salvar", "descarta", "don't save").
    var asksToDiscard: Bool {
        guard !clauses.contains(where: { $0.negated && $0.head.map(ActionVerbs.discard.contains) == true }) else { return false }
        return clauses.contains { clause in
            guard !clause.negated, let head = clause.head else { return false }
            if ActionVerbs.discard.contains(head) { return true }
            let text = clause.text
            return Self.discardPhrases.contains { text.contains($0) }
        }
    }

    /// The person asked to open one of the results or links of the screen by its place ("abre o primeiro resultado").
    var asksToOpenAResult: Bool {
        clauses.contains { clause in
            guard !clause.negated, let head = clause.head, Self.openItemVerbs.contains(head) else { return false }
            let said = clause.afterHead.filter { !Self.determiners.contains($0) }
            return said.count >= 2 && Self.placeWords.contains(said[0]) && Self.resultWords.contains(said[1])
        }
    }
    private static let placeWords: Set<String> = [
        "primeiro", "segundo", "terceiro", "quarto", "quinto", "ultimo", "first", "second", "third", "fourth", "fifth", "last",
    ]
    private static let resultWords: Set<String> = ["resultado", "link", "result"]

    /// Whether the person said `digit`, as a number or as a word ("aperta 4", "aperta quatro").
    func says(digit: String) -> Bool {
        if normalizedText.contains(digit) { return true }
        let words = Self.words(normalizedText)
        return words.indices.contains { index in
            guard Self.digitWords[words[index]] == digit else { return false }
            // "Um" and "one" are articles too: only right after the verb that presses or types.
            guard digit == "1" else { return true }
            return index > 0 && Self.keyVerbs.contains(words[index - 1])
        }
    }

    /// Whether a piece of the request (an e-mail address, a name) appears only after a negation in its own
    /// clause: "não envia para ana@example.com".
    func isNegated(_ fragment: String) -> Bool {
        let needle = Self.normalize(fragment)
        guard !needle.isEmpty, let range = normalizedText.range(of: needle) else { return false }
        let before = normalizedText[..<range.lowerBound]
        let clauseStart = before.lastIndex(where: { ",;!?\n".contains($0) }).map { before.index(after: $0) }
            ?? before.startIndex
        let words = Self.words(String(before[clauseStart...]))
        let lastConjunction = words.lastIndex(where: Self.conjunctions.contains)
        let ownClause = lastConjunction.map { Array(words[($0 + 1)...]) } ?? words
        return !Set(ownClause).isDisjoint(with: Self.negations)
    }

    /// How many actions of this kind the words ask for; nil when they set no limit ("para todos", "fecha as abas").
    func timesAsked(_ category: ConfirmationCategory) -> Int? {
        var times = 0
        var previousAsked = false
        for clause in clauses where !clause.negated {
            let own = Self.asked(by: clause)
            let asks = own.acts.contains { $0.category == category } || (category == .closeOrQuit && !own.closeNames.isEmpty)
            // "Manda oi pra Ana e também pro Beto".
            let isAnotherRecipient = category == .sendOrPublish && previousAsked
                && clause.head.map(Self.prepositions.contains) == true
            guard asks || isAnotherRecipient else {
                previousAsked = false
                continue
            }
            previousAsked = true
            let words = Set(clause.tokens)
            if !words.isDisjoint(with: Self.everyoneWords.union(Self.eachWords)) { return nil }
            if category != .sendOrPublish, category != .payOrBuy, let next = clause.next,
               Self.pluralDeterminers.contains(next) { return nil }
            if category == .closeOrQuit, Self.meansSeveralOthers(words) { return nil }
            let number = asks ? clause.next.flatMap { Int(Self.digitWords[$0] ?? $0) } : nil
            times += category == .payOrBuy ? 1 : max(number ?? 1, 1)
        }
        return max(times, 1)
    }

    private static let eachWords: Set<String> = ["cada", "tudo", "ambos", "ambas", "each", "every", "both", "everything"]
    private static let pluralDeterminers: Set<String> = ["os", "as", "esses", "essas", "estes", "estas", "these", "those"]

    /// "Outras abas", "the rest", "the other tabs", with no number said. "Close the other tab" is one.
    private static func meansSeveralOthers(_ words: Set<String>) -> Bool {
        guard words.allSatisfy({ digitWords[$0] == nil && Int($0) == nil }) else { return false }
        let ofOneToo: Set<String> = ["other", "remaining", "restante"]
        return !words.isDisjoint(with: remainderWords.subtracting(ofOneToo))
            || !words.isDisjoint(with: ofOneToo) && words.contains { $0.hasSuffix("s") && surfaceWords.contains($0) }
    }

    // MARK: What a clause asks

    /// What the clause puts off (`RequestTiming`): "manda amanhã"; or, only a time, whatever is sent or bought around it
    /// ("manda pro Beto, mas só amanhã"). Nil when it puts nothing off.
    private static func deferred(by clause: Clause) -> Set<Act>? {
        let messages: Set<Act> = [.send, .forward, .toEveryone]
        let others: Set<Act> = [.closeSurface, .quitApp, .signOut, .deleteRecoverably, .clear, .deletePermanently]
        if RequestTiming.isOnlyLater(clause.tokens) { return messages.union([.pay]).union(others) }
        guard let head = clause.headIndex else { return nil }
        let acts = asked(by: clause).acts
        if !acts.isDisjoint(with: others), RequestTiming.putsOff(clause.tokens, head: head) { return others }
        let buys = acts.contains(.pay)
        guard buys || !acts.isDisjoint(with: messages), RequestTiming.isForLater(clause.tokens, head: head, buys: buys) else { return nil }
        return buys ? [.pay] : messages
    }

    private static func asked(by clause: Clause) -> Asked {
        if let carried = clause.carried { return Asked(acts: [carried]) }
        guard let head = clause.head, !isNoun(head, in: clause) else { return Asked() }
        let tokens = Set(clause.tokens)
        let hasMoney = !tokens.isDisjoint(with: moneyWords)
        // "manda um pix pra Ana", "faz uma TED": money, not a message. Review item N1: also
        // "manda R$ 50", "send 50 euros", "envia bitcoin", "paga com Zelle".
        if hasMoney, moneyHeads.contains(head) { return Asked(acts: [.pay]) }
        // "pede uma pizza", "pede comida": ordering is buying ("pede pra Ana…" is not).
        if orderHeads.contains(head), let next = clause.next, orderObjects.contains(next) { return Asked(acts: [.pay]) }

        let object = objectWords(of: clause)
        if [["log", "out"], ["sign", "out"]].contains([head, clause.next ?? ""]) || ActionVerbs.signOut.contains(head) {
            // "Desconecta o fone" is about no session.
            let isSession = object.allSatisfy { sessionWords.contains($0) || surfaceWords.contains($0) || $0 == "out" }
            return isSession ? Asked(acts: [.signOut]) : Asked(closeNames: [Set(object)])
        }
        if ["joga", "jogar", "jogue"].contains(head), clause.next == "fora" || (clause.tokens.last == "fora" && clause.tokens.dropLast().last != "la") {
            return Asked(acts: [.deleteRecoverably])
        }
        if DeletionByOtherWords.deletes(verb: head, rest: clause.afterHead) { return Asked(acts: [.deleteRecoverably]) }

        // "Dá RT", "deixa um comentário nesse post": the noun says what is done.
        if let noun = object.first(where: { $0 != "1" }), !speaksToAssistant(clause, head: head) {
            if repostGivers.contains(head), repostNouns.contains(noun) { return Asked(acts: [.send, .forward]) }
            // "Deixa o comentário pra lá" leaves it alone.
            if commentGivers.contains(head), ["comentario", "comment"].contains(noun), ["um", "1", "a"].contains(clause.next ?? "") { return Asked(acts: [.send]) }
        }

        var result = Asked()
        if ActionVerbs.forward.contains(head) || ActionVerbs.send.contains(head) {
            result.acts = messageActs(clause, head: head, object: object)
        }
        if ActionVerbs.pay.contains(head), isPurchase(head: head, clause: clause, object: object) {
            result.acts.insert(.pay)
        }
        if ActionVerbs.close.contains(head) || ActionVerbs.quit.contains(head) {
            let closing = closing(object, quits: ActionVerbs.quit.contains(head))
            result.acts.formUnion(closing.acts)
            result.closeNames.formUnion(closing.closeNames)
        }
        if ActionVerbs.discard.contains(head) { result.acts.insert(.closeSurface) }
        if ActionVerbs.empty.contains(head) {
            result.acts.insert(.deletePermanently)
            if PermanentErasure.emptiesThings(clause.afterHead) { result.acts.insert(.clear) }
        }
        if ActionVerbs.delete.contains(head) {
            result.acts.insert(.deleteRecoverably)
            if !tokens.isDisjoint(with: permanentMarkers) || (tokens.contains("sem") && tokens.contains("lixeira")) {
                result.acts.insert(.deletePermanently)
            }
        }
        if ActionVerbs.clear.contains(head), PermanentErasure.clearsThings(clause.afterHead, verb: head) { result.acts.insert(.clear) }
        if ActionVerbs.copy.contains(head) || duplicating.contains(head) || makesACopy(head: head, object: object) { result.acts.insert(.copy) }
        if ActionVerbs.paste.contains(head) { result.acts.insert(.paste) }
        if ActionVerbs.install.contains(head) { result.acts.insert(.install) }
        return result
    }

    // MARK: Copying and pasting by other words

    private static let duplicating = ActionVerbs.forms(["duplicar"]).union(["duplicate"])

    /// "Faz uma cópia dessa planilha", "make a copy". One of security is a backup.
    private static func makesACopy(head: String, object: [String]) -> Bool {
        making.contains(head) && Set(object).isDisjoint(with: ["seguranca", "backup"])
            && object.first { !["1", "nova", "outra", "new", "another"].contains($0) }.map(["copia", "duplicata", "copy", "duplicate"].contains) == true
    }
    private static let making = ActionVerbs.forms(["criar", "tirar"]).union(["fazer", "faz", "faca", "make", "create"])

    /// "Pega o endereço dessa página e joga nas minhas notas", "grab this link and drop it in my notes": neither verb says it alone, and the
    /// two together copy and paste. After a copy, putting it somewhere is pasting it.
    private static func pairUp(_ clauses: inout [Clause]) {
        for index in clauses.indices.dropFirst() where putsSomewhere(clauses[index]) && clauses[index].sentence == clauses[index - 1].sentence {
            let before = clauses[index - 1]
            guard !before.negated, let head = before.head else { continue }
            if picking.contains(head), !objectWords(of: before).isEmpty { clauses[index - 1].carried = .copy }
            if asked(by: clauses[index - 1]).acts == [.copy] { clauses[index].carried = .paste }
        }
    }
    private static let picking = ActionVerbs.forms(["pegar"]).union(["grab", "get", "take"])

    private static func putsSomewhere(_ clause: Clause) -> Bool {
        guard !clause.negated, let head = clause.head, putting.contains(head), goingAway.isDisjoint(with: clause.afterHead),
              !DeletionByOtherWords.deletes(verb: head, rest: clause.afterHead), !DeletionByOtherWords.goesIntoTheTrash(clause.afterHead),
              let place = clause.afterHead.firstIndex(where: places.contains) else { return false }
        return place + 1 < clause.tokens.count
    }
    private static let putting = ActionVerbs.forms(["jogar", "colocar", "botar", "largar"]).union(["poe", "ponha", "por", "put", "drop", "throw", "stick"])
    private static let places: Set<String> = [
        "em", "no", "na", "nos", "nas", "num", "numa", "nesse", "nessa", "neste", "nesta", "in", "into", "on",
    ]

    /// "Compra de ontem", "reserva do hotel", "order history", "message from Bob": the word names a thing.
    private static func isNoun(_ head: String, in clause: Clause) -> Bool { isNoun(head, before: clause.next) }

    static func isNoun(_ head: String, before next: String?) -> Bool {
        guard let next else { return false }
        if nounsOfVerbs.contains(head) { return ["de", "do", "da", "dos", "das"].contains(next) }
        return englishNounsOfVerbs.contains(head) && nounFollowers.contains(next)
    }

    /// What a clause says not to do: its own verb when it is negated, and any verb after a "sem"/"não" inside
    /// it ("responde sem enviar"). "Responde que não vou comprar" is the content of the message.
    ///
    /// `wholly`: only what is not to be done to anything or anybody: "ainda não manda", "don't send it yet", "sem enviar nada".
    private static func denied(by clause: Clause, wholly: Bool = false) -> Asked {
        var result = Asked()
        var parts: [Clause] = clause.negated ? [clause] : []
        for index in clause.tokens.indices where negations.contains(clause.tokens[index]) {
            let part = Self.clause(Array(clause.tokens[index...]))
            if let head = clause.headIndex, index > head, !["sem", "without"].contains(clause.tokens[index]),
               !contentMarkers.isDisjoint(with: clause.tokens[(head + 1)..<index]),
               part.head.map(isInfinitive) == true { continue }
            parts.append(part)
        }
        for part in parts {
            guard let head = part.head, !wholly || objectWords(of: part).allSatisfy(namingNothingElse.contains) else { continue }
            var own = asked(by: part)
            if own.acts.contains(.toEveryone) {
                own.acts = [.toEveryone]
            } else if own.acts.contains(.forward) {
                own.acts = [.forward]
            } else if own.acts.contains(.send) || (ActionVerbs.send.contains(head) && !speaksToAssistant(part, head: head)) {
                own.acts.formUnion([.send, .forward, .toEveryone])
            } else if own.closeNames.contains(where: { !$0.isDisjoint(with: remainderWords) }) {
                // "Fecha essa, não fecha as outras": this one was still asked for.
                own.acts.remove(.closeSurface)
            } else if own.acts.isEmpty, own.closeNames.isEmpty {
                // The object fits nothing, but the person said no: the whole kind is denied.
                if ActionVerbs.pay.contains(head) { own.acts = [.pay] }
                if ActionVerbs.close.contains(head) || ActionVerbs.quit.contains(head) {
                    own.acts = [.closeSurface, .quitApp, .signOut]
                }
            }
            result.acts.formUnion(own.acts)
            result.closeNames.formUnion(own.closeNames)
        }
        return result
    }

    private static let namingNothingElse: Set<String> = [
        "nada", "ninguem", "mensagem", "email", "resposta", "texto", "enquanto", "yet", "anything", "anyone", "anybody", "message", "reply", "text",
    ]

    /// The words that say what the verb acts on, without articles, pronouns and closing words. Empty for
    /// "fecha", "fecha isso", "fecha agora".
    private static func objectWords(of clause: Clause) -> [String] {
        clause.afterHead.prefix { !negations.contains($0) }.filter { !determiners.contains($0) && !closingWords.contains($0) }
    }

    // MARK: Sending

    private static let repostGivers = ActionVerbs.forms(["deixar", "mandar", "fazer"]).union(["da", "de", "dar", "faz", "faca"])
    private static let repostNouns: Set<String> = ["rt", "retweet", "repost", "retuite"]
    private static let commentGivers = ActionVerbs.forms(["deixar"]).union(["leave"])

    private static func messageActs(_ clause: Clause, head: String, object: [String]) -> Set<Act> {
        guard !speaksToAssistant(clause, head: head) else { return [] }
        // "E-mail da Ana" is a noun.
        if ["email", "post", "dm"].contains(head), let next = clause.next, ["da", "do", "de", "das", "dos", "que"].contains(next) {
            return []
        }
        if carriers.contains(head) {
            if !Set(clause.afterHead).isDisjoint(with: trashWords) { return [.deleteRecoverably] }
            guard isSendable(clause, object: object) else { return [] }
        }
        var acts: Set<Act> = [.send]
        if ActionVerbs.forward.contains(head) { acts.insert(.forward) }
        if !Set(clause.afterHead).isDisjoint(with: everyoneWords) { acts.insert(.toEveryone) }
        return acts
    }

    /// "Me manda", "me responde", "send me", "manda pra mim", "avisa quando acabar": the answer is for the person
    /// who speaks. "Responde a Ana pra mim" is a favour, and still a reply to Ana.
    private static func speaksToAssistant(_ clause: Clause, head: String) -> Bool {
        if !firstPerson.isDisjoint(with: clause.beforeHead) { return true }
        guard let next = clause.next else { return false }
        if next == "me" { return true }
        if answerVerbs.contains(head) {
            // "Comenta esse texto comigo", "responde uma dúvida", "responde rápido".
            if clause.tokens.contains("comigo") || ["duvida", "pergunta", "rapido", "question"].contains(where: {
                objectWords(of: clause).first == $0 || next == $0
            }) { return true }
            if questionWords.contains(next) { return true }
            if next == "o", clause.afterHead.dropFirst().first == "que" { return true }
        }
        let after = Array(clause.afterHead)
        let toMe = after.indices.dropFirst().contains { index in
            (after[index] == "mim" && ["pra", "para", "a"].contains(after[index - 1]))
                || (after[index] == "me" && after[index - 1] == "to")
        }
        guard toMe else { return false }
        // "Responde pra mim o que ele disse", against "responde a Ana pra mim".
        if ["mim", "me"].contains(after[1]) { return true }
        if hasRecipient(clause) { return false }
        return carriers.contains(head) || objectWords(of: clause).filter { $0 != "mim" }.isEmpty
    }

    /// Whether what "manda"/"send" takes is something an app sends: a message, a file, "isso", nothing, or
    /// anything with someone to receive it. "Manda o Pedro tomar banho" is about a person.
    private static func isSendable(_ clause: Clause, object: [String]) -> Bool {
        let words = object.filter { !$0.allSatisfy(\.isNumber) }
        guard let first = words.first(where: { !prepositions.contains($0) }) else { return true }
        if clause.tokens.contains("embora") { return false }
        if sendableWords.contains(first) { return true }
        if let next = words.drop(while: { $0 != first }).dropFirst().first, isInfinitive(next) { return false }
        if hasRecipient(clause) || !contentMarkers.isDisjoint(with: clause.afterHead) { return true }
        if !groupWords.isDisjoint(with: clause.afterHead) { return true }
        // "Manda tchau" says the message itself; "manda ver" says nothing to send.
        return clause.next == first && !isInfinitive(first) && !["ver", "bala", "brasa"].contains(first)
    }

    private static func hasRecipient(_ clause: Clause) -> Bool {
        let after = Array(clause.afterHead)
        return after.indices.contains { index in
            guard ["pra", "pro", "pras", "pros", "para", "ao", "aos", "to"].contains(after[index]) else { return false }
            guard let name = after[(index + 1)...].first(where: { !determiners.contains($0) }) else { return false }
            return !notRecipients.contains(name) && !isInfinitive(name)
        }
    }

    private static func isInfinitive(_ word: String) -> Bool {
        word.count >= 4 && ["ar", "er", "ir"].contains(word.suffix(2)) && !["jantar", "lugar", "celular"].contains(word)
    }

    // MARK: Buying

    private static func isPurchase(head: String, clause: Clause, object: [String]) -> Bool {
        let tokens = Set(clause.tokens)
        if head == "order" {
            // "Order the list by date" sorts.
            return tokens.isDisjoint(with: ["by", "alphabetically"]) && object.first.map(sortableWords.contains) != true
        }
        if ActionVerbs.forms(["transferir"]).union(["transfer"]).contains(head) {
            // Without an amount it may be a file or a call.
            return clause.tokens.contains { $0.contains(where: \.isNumber) }
        }
        if ActionVerbs.forms(["assinar"]).contains(head) {
            return object.first.map { ["documento", "contrato", "papel", "pdf", "termo"].contains($0) } != true
        }
        return true
    }

    // MARK: Closing

    /// "Fecha a janela", "fecha", "fecha isso" close something on the screen; "fecha o app" quits; "sai da conta"
    /// signs out. Anything else is kept by name.
    private static func closing(_ object: [String], quits: Bool) -> Asked {
        // "Fecha duas abas" is about tabs.
        let object = object.filter { digitWords[$0] == nil && !$0.allSatisfy(\.isNumber) }
        guard let first = object.first else { return Asked(acts: quits ? [.closeSurface, .quitApp] : [.closeSurface]) }
        // "Fecha as outras", "close the rest": what is left of the tabs or the windows in sight. Said of applications or of
        // accounts it stays only a name, so quitting and signing out ask as they always did.
        let what = object.filter { !remainderWords.contains($0) }
        if !quits, what.count < object.count, what.first.map(surfaceWords.contains) != false {
            return Asked(acts: [.closeSurface], closeNames: [Set(object)])
        }
        if applicationWords.contains(first) { return Asked(acts: [.closeSurface, .quitApp]) }
        if sessionWords.contains(first) { return Asked(acts: [.signOut], closeNames: [Set(object)]) }
        if surfaceWords.contains(first), !object.contains("cheia") {
            // "Fecha o Notas" names an app too; "fecha essa aba no Safari" does not.
            return Asked(acts: [.closeSurface], closeNames: object.count == 1 ? [Set(object)] : [])
        }
        return Asked(closeNames: [Set(object)])
    }

    /// Whether `words` (what a button says after "Fechar") name something that closes like a window or a notice.
    static func isSurface(_ words: Set<String>) -> Bool {
        words.subtracting(determiners).isSubset(of: surfaceWords)
    }

    // MARK: Parsing

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func normalize(_ text: String) -> String {
        // "É" is a verb; without its accent it would read as the conjunction "e".
        var accented = text.precomposedStringWithCanonicalMapping.lowercased()
        if accented.contains("é") {
            accented = accented.replacingOccurrences(of: #"(?<!\p{L})é(?!\p{L})"#, with: "eh", options: .regularExpression)
        }
        var normalized = SafetyTextAnalysis.normalized(accented)
            .replacingOccurrences(of: "e-mail", with: "email")
            .replacingOccurrences(of: "e mail", with: "email")
        // "Não esquece de mandar oi" and "don't forget to send it" ask for it, and "não é pra apagar, é pra enviar" too.
        for (pattern, replacement) in Self.insisting where normalized.contains(pattern.hint) {
            normalized = normalized.replacingOccurrences(of: pattern.regex, with: replacement, options: .regularExpression)
        }
        // A currency symbol is money ("manda R$ 50" → "manda r money 50").
        for symbol in ["$", "€", "£", "₿", "¥"] where normalized.contains(symbol) {
            normalized = normalized.replacingOccurrences(of: symbol, with: " money ")
        }
        return normalized
    }

    private static let insisting: [((hint: String, regex: String), String)] = [
        // The moment something else happens, in one word (`RequestTiming.hasCondition`).
        ((" que", #"\b(assim|logo|depois) que\b"#), "quando"),
        (("menos que", #"\ba menos que\b"#), "caso"),
        (("as soon as", #"\bas soon as\b"#), "when"),
        (("after", #"\bafter (?=(he|she|they|it|you|we|i)\b)"#), "when "),
        (("once", #"\bonce (?=(he|she|they|it|you|we|i)\b)"#), "when "),
        (("esque", #"\bnao (se )?(esquece|esqueca|esquecer|esquecas) (de |do |da )(?=\w)"#), ""),
        (("forget", #"\b(don.?t|do not) forget to (?=\w)"#), ""),
        // "Envia de novo" is "envia".
        (("de novo", #"(?<=\w) de novo\b"#), ""),
        // "Envia depois" puts it off; "envia, depois fecha" is two requests.
        (("depois", RequestTiming.afterwardsPattern), RequestTiming.afterwards),
        (("after", RequestTiming.afterwardsPattern), RequestTiming.afterwards),
        (("eh p", #"(?<!nao )\beh (pra|para) (?=\w+r\b)"#), ""),
        (("eh p", #"\bnao eh (pra|para) (?=\w+r\b)"#), "nao "),
    ]

    /// What waits for a condition is not asked for now: "envia só se eu mandar", "if she asks, reply", "fecha quando
    /// terminar". A condition that opens a clause holds for its whole sentence, unless the sentence is already telling what
    /// a message says ("manda pra Ana dizendo que, se chover, eu não vou").
    private static func denyConditional(_ clauses: inout [Clause]) {
        for sentence in Set(clauses.map(\.sentence)) {
            var waits = false
            var tellsAMessage = false
            for index in clauses.indices where clauses[index].sentence == sentence {
                let clause = clauses[index]
                if !tellsAMessage, RequestTiming.opensCondition(clause.tokens) { waits = true }
                if let head = clause.headIndex, isActing(clause) {
                    if RequestTiming.hasCondition(clause.tokens, head: head) { clauses[index].negated = true }
                    if !contentMarkers.isDisjoint(with: clause.afterHead) { tellsAMessage = true }
                }
            }
            guard waits else { continue }
            for index in clauses.indices where clauses[index].sentence == sentence { clauses[index].negated = true }
        }
    }

    /// What comes after "anota" is the text of a note, not a request: "anota comprar o presente e pagar a conta" pays nothing.
    ///
    /// An infinitive is always text, and so is what comes after "que" ("anota que ele paga a conta"). An order is a request
    /// ("anota o valor e paga a conta"). English has one form for both: there, it is one after a note that names a thing ("write
    /// down the price and buy the shoes"), and text after another verb ("write down buy milk and pay the bill").
    private static func withoutTheNote(_ clauses: [Clause], in line: String) -> [Clause] {
        guard clauses.contains(where: { !notingVerbs.isDisjoint(with: $0.tokens) }) else { return clauses }
        let isNote = NoteRequest.reading(line) != nil
        guard let opening = clauses.firstIndex(where: { clause in
            // "Abre o Notas e anota comprar pão".
            isNote ? !notingVerbs.isDisjoint(with: clause.tokens) : !clause.negated && clause.head.map(["anota", "anote"].contains) == true
        }) else { return clauses }
        // "Pode anotar o telefone e enviar pro João" asks for both in the same form.
        let asksInTheInfinitive = !["anotar", "tomar", "fazer"].allSatisfy { !clauses[opening].tokens.contains($0) }
        let noting = clauses[opening].tokens
        let isNoteInEnglish = !englishNotingVerbs.isDisjoint(with: noting)
        let namesAThing = noting.drop { !englishNotingVerbs.contains($0) }.dropFirst().drop { ["down", "a", "note", "of", "that", "for", "me"].contains($0) }
            .first.map { articles.contains($0) || determiners.contains($0) } ?? false
        return clauses.enumerated().filter { index, clause in
            guard index > opening, !clause.withdraws, !clause.negated, let head = clause.head else { return true }
            let isInside = isNote && clause.sentence == clauses[opening].sentence
            let isOrder = !isInfinitive(head) || !wishing.isDisjoint(with: clause.beforeHead) || isInside && asksInTheInfinitive
            guard isOrder, isInside else { return isOrder }
            if isAboutTheNote(clause) { return true }
            // After "que", or with somebody named before it, "paga" is what they do.
            guard !isInfinitive(head), contentMarkers.isDisjoint(with: clause.beforeHead), subjects.isDisjoint(with: clause.beforeHead),
                  clauses[opening..<index].allSatisfy({ contentMarkers.isDisjoint(with: $0.tokens) }) else { return false }
            return isNoteInEnglish ? namesAThing : true
        }.map(\.element)
    }

    /// "Manda pro João", "envia", "send it to Ana", "apaga a nota": nothing else is named. A note is not paid nor installed.
    private static func isAboutTheNote(_ clause: Clause) -> Bool {
        guard let head = clause.head, !ActionVerbs.grant.contains(head), asked(by: clause).acts.isDisjoint(with: [.pay, .install]),
              contentMarkers.subtracting(["that"]).isDisjoint(with: clause.afterHead) else { return false }
        let said = Array(clause.afterHead)
        let toWhom = said.firstIndex(where: leadingToSomeone.contains) ?? said.endIndex
        var object = Array(said[..<toWhom])
        // "Manda pro João o contrato".
        if let other = said.indices.first(where: {
            $0 > toWhom && articles.contains(said[$0]) && !leadingToSomeone.contains(said[$0 - 1]) && !determiners.contains(said[$0 - 1])
        }) { object += said[other...] }
        return object.allSatisfy { determiners.contains($0) || closingWords.contains($0) || fillers.contains($0) || noteWords.contains($0) }
    }

    private static let notingVerbs: Set<String> = [
        "anota", "anote", "anotar", "anotai", "nota", "anotacao", "note", "write", "jot", "take",
    ]
    private static let englishNotingVerbs: Set<String> = ["write", "jot", "take", "note"]
    /// Who does it, said before the verb: "e ele paga a conta", "e a Ana envia".
    private static let subjects: Set<String> = articles.union([
        "ele", "ela", "eles", "elas", "eu", "nos", "gente", "alguem", "he", "she", "they", "we", "i", "somebody", "someone",
    ])
    private static let wishing: Set<String> = ["pode", "podes", "poderia", "consegue", "quero", "queria"]
    private static let leadingToSomeone: Set<String> = prepositions.union([
        "no", "na", "num", "numa", "com", "pelo", "pela", "via", "by", "on", "in", "with",
    ])
    private static let articles: Set<String> = ["o", "a", "os", "as", "um", "uma", "the", "an"]
    private static let noteWords: Set<String> = ["nota", "notas", "anotacao", "anotacoes", "lembrete", "note", "notes", "reminder"]

    /// Whether the clause asks for something the gate releases by the words: not "vê se chegou" nor "pergunta quando é".
    private static func isActing(_ clause: Clause) -> Bool {
        guard let head = clause.head else { return false }
        let own = asked(by: clause)
        return !own.acts.isEmpty || !own.closeNames.isEmpty || pressVerbs.contains(head) || ActionVerbs.open.contains(head)
            || ActionVerbs.grant.contains(head) || ActionVerbs.send.contains(head)
    }

    /// "Mãe, fecha a porta", "gente, manda ver": the sentence opens by calling someone in the room.
    private static func isSaidToSomeoneElse(_ clauses: [Clause]) -> Bool {
        guard let first = clauses.first?.tokens.first(where: { !vocativeFillers.contains($0) }) else { return false }
        return vocatives.contains(first)
    }

    private static func clauses(in text: String) -> [Clause] {
        // Sentence punctuation ends a clause; a dot inside a word (an address, "1.5") does not.
        var pieces: [(text: String, end: Character)] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if ",;!?\n:".contains(character) || (character == "." && next.isWhitespace) {
                pieces.append((current, character))
                current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append((current, "."))

        var result: [Clause] = []
        /// After a colon come someone's words, or the text of a message: "a Ana falou: manda o contrato".
        var isQuoted = false
        /// Where the sentence being read starts in `result`.
        var sentenceStart = 0
        var sentence = 0
        for (piece, end) in pieces {
            defer {
                if end == "?" {
                    for index in sentenceStart..<result.count where result[index].asksWhether { result[index].negated = true }
                }
                for index in sentenceStart..<result.count { result[index].sentence = sentence }
                if ".;!?\n".contains(end) {
                    isQuoted = false
                    sentenceStart = result.count
                    sentence += 1
                } else if end == ":", result[sentenceStart...].contains(where: { $0.head != nil }) {
                    isQuoted = true
                }
            }
            let words = Self.words(piece)
            if isQuoted || words.isEmpty { continue }
            // "Por que não enviou? Envia de novo": a question about it asks for nothing and takes nothing back.
            if end == "?", ["por", "porque", "why"].contains(words[0]), words[0] != "por" || words.dropFirst().first == "que" { continue }
            if RequestRefusal.withdraws(words) {
                result.append(Clause(tokens: words, headIndex: nil, negated: true, withdraws: true))
                continue
            }
            var tokens: [String] = []
            for word in piece.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "@" && $0 != "." })
                .map(String.init) {
                if conjunctions.contains(word) {
                    result.append(clause(tokens))
                    tokens = []
                } else {
                    tokens.append(contentsOf: word.split(whereSeparator: { $0 == "." }).map(String.init))
                }
            }
            result.append(clause(tokens))
        }
        return result.filter { !$0.tokens.isEmpty }.map { clause in
            var clause = clause
            clause.withdraws = clause.withdraws || RequestRefusal.withdraws(clause.tokens)
                || (contentMarkers.isDisjoint(with: clause.tokens) && RequestRefusal.withdrawnTail(clause.tokens) > 0)
            return clause
        }
    }

    private static func clause(_ tokens: [String]) -> Clause {
        // "Beleza, vai fecha o X": what opens the talk is no verb. Only for opening and closing: what sends, pays or deletes
        // is read as it always was.
        for cut in LeadWords.cuts(tokens) where startsPlainly.contains(tokens[cut]) {
            return clause(Array(tokens[cut...]))
        }
        var negated = false
        // Brazilian Portuguese also negates at the end ("manda não", "responde não"). "Responde que
        // não" (reply with a no) keeps the request.
        if let last = tokens.last, endNegations.contains(last), tokens.count >= 2 {
            let before = tokens[tokens.count - 2]
            if !quotingWords.contains(before) { negated = true }
        }
        for (index, token) in tokens.enumerated() {
            if negations.contains(token) { negated = true; continue }
            if fillers.contains(token) { continue }
            // "Se inscreve no canal"; any other "se" is an "if".
            if token == "se", index + 1 < tokens.count, ActionVerbs.forms(["inscrever"]).contains(tokens[index + 1]) { continue }
            return Clause(tokens: tokens, headIndex: index, negated: negated)
        }
        return Clause(tokens: tokens, headIndex: nil, negated: negated)
    }

    private static let startsPlainly = ActionVerbs.close.union(ActionVerbs.quit).union(ActionVerbs.open)
    private static let endNegations: Set<String> = ["nao", "not", "nunca", "jamais", "never"]

    /// Words after which a final "não" is the content of the reply, not a negation: "responde que não",
    /// "diz não", "say no".
    private static let quotingWords: Set<String> = [
        "que", "com", "dizendo", "falando", "diz", "diga", "dizer", "fala", "falar", "say", "saying", "with",
        "um", "uma",
    ]

    /// Words that open the content of a message.
    private static let contentMarkers: Set<String> = ["que", "dizendo", "falando", "perguntando", "saying", "that", "asking"]

    // MARK: Words (normalized: lowercase, no accents)

    private static let conjunctions: Set<String> = [
        "e", "and", "then", "depois", "entao", "mas", "but", "tambem", "also", "ai", "porem", "plus",
    ]

    private static let negations: Set<String> = [
        "nao", "sem", "nunca", "nem", "jamais", "evita", "evite", "evitar",
        "dont", "don", "t", "doesn", "didn", "not", "never", "without",
    ]

    /// Courtesy, modal and pronoun words that may come before the verb.
    private static let fillers: Set<String> = [
        "por", "favor", "please", "pls", "pode", "podes", "poderia", "consegue", "voce", "vc", "tu",
        "can", "could", "would", "will", "you", "quero", "queria", "preciso", "eu", "i", "want", "need", "to",
        "me", "te", "lhe", "nos", "agora", "now", "so", "just", "ok", "okay", "que", "oi", "ola", "hey", "ei",
        "ja", "la", "kindly", "lets", "let", "us", "versailles", "do",
    ]

    /// Articles, pronouns and quantities that name nothing by themselves.
    private static let determiners: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "esse", "essa", "esses", "essas", "este", "esta", "estes",
        "estas", "aquele", "aquela", "isso", "isto", "aquilo", "meu", "minha", "meus", "minhas", "ele", "ela", "do",
        "da", "dos", "das", "de", "desse", "dessa", "deste", "desta", "no", "na", "todos", "todas", "todo", "toda",
        "outra", "outro", "the", "this", "that", "these", "those", "it", "them", "my", "an", "of", "all", "both", "up",
        "down",
    ]

    /// What may follow the object, or stand for none: "fecha agora", "fecha aí pra mim", "manda sim".
    private static let closingWords: Set<String> = [
        "agora", "ja", "logo", "aqui", "daqui", "la", "ali", "dai", "favor", "por", "mim", "pra", "rapido", "sim", "ainda",
        "now", "please", "here", "there", "yes", "for", "me", "quickly", "atual", "current", "aberta", "aberto",
    ]

    private static let vocatives: Set<String> = [
        "mae", "mamae", "pai", "papai", "filho", "filha", "vo", "vovo", "tio", "tia", "amor", "querida", "querido",
        "gente", "galera", "pessoal", "mom", "mum", "mommy", "dad", "daddy", "honey", "babe", "guys", "kids", "sweetie",
    ]
    private static let vocativeFillers: Set<String> = ["o", "oi", "ei", "hey", "ola", "meu", "minha", "ou", "my"]

    private static let firstPerson: Set<String> = ["me", "nos"]

    /// Verbs that also answer the person who speaks: "avisa se chover", "responde quanto custa".
    private static let answerVerbs: Set<String> = ActionVerbs.forms(["avisar", "responder", "comentar"]).union(["reply", "respond"])
    private static let questionWords: Set<String> = [
        "se", "quando", "quanto", "quantos", "quantas", "qual", "quais", "onde", "quem", "como", "porque",
        "when", "whether", "what", "who", "how", "where", "why",
    ]

    /// Verbs that take a thing to someone, so the thing must be one an app sends.
    private static let carriers: Set<String> = ActionVerbs
        .forms(["enviar", "mandar", "disparar", "encaminhar", "repassar"]).union(["send", "forward"])

    private static let sendableWords: Set<String> = [
        "mensagem", "mensagens", "msg", "email", "emails", "resposta", "relatorio", "arquivo", "arquivos", "documento",
        "documentos", "foto", "fotos", "imagem", "imagens", "video", "audio", "link", "endereco", "localizacao",
        "contrato", "proposta", "orcamento", "planilha", "apresentacao", "nota", "texto", "resumo", "convite",
        "comentario", "post", "recado", "aviso", "curriculo", "comprovante", "recibo", "boleto", "fatura", "pdf", "anexo",
        "rascunho", "lista", "codigo", "figurinha", "gif", "emoji", "print", "tudo", "oi", "ola", "ok", "bom", "boa",
        "obrigado", "obrigada", "abraco", "beijo", "parabens",
        "message", "messages", "reply", "report", "file", "files", "document", "photo", "photos", "picture", "image",
        "address", "location", "invite", "invitation", "note", "summary", "draft", "everything", "attachment", "hi",
        "hello", "thanks",
    ]

    /// Verbs whose third person is also a noun.
    private static let nounsOfVerbs: Set<String> = ["compra", "reserva", "encomenda", "venda", "copia", "cola", "resposta"]
    private static let englishNounsOfVerbs: Set<String> = [
        "order", "book", "message", "email", "text", "post", "comment", "reply", "transfer", "renew", "pay", "purchase", "delete",
        "copy", "dm", "tweet", "checkout", "close", "exit",
    ]
    /// Words that, right after one of those, make it a noun ("order history") or another verb ("pay attention").
    private static let nounFollowers: Set<String> = [
        "from", "history", "status", "number", "numbers", "details", "confirmation", "tracking", "club", "clubs", "review",
        "reviews", "cover", "size", "color", "font", "box", "office", "section", "sections", "thread", "date", "rate", "speed",
        "attention", "key", "button", "page", "list", "summary", "by", "in", "of", "about", "is", "was", "says", "up",
    ]
    private static let openItemVerbs: Set<String> = ActionVerbs.open
        .union(ActionVerbs.forms(["tocar", "escutar", "ouvir", "assistir"])).union(["play", "watch"])
    /// "Abre a página comprar agora" points at a control or at where it leads, not at an item of that name.
    private static let controlWords: Set<String> = [
        "botao", "button", "pagina", "page", "tela", "screen", "site", "link", "menu", "como", "how", "onde", "where", "opcao", "option",
    ]
    /// Verbs that take the name of an item.
    private static let itemVerbs: Set<String> = ActionVerbs.open
        .union(ActionVerbs.forms(["tocar", "mostrar", "ver", "ler", "escutar", "ouvir", "selecionar", "escolher", "assistir"]))
        .union(["play", "show", "read", "watch", "select", "choose"])
    /// Verbs that change or look for something in the settings.
    private static let settingVerbs: Set<String> = itemVerbs
        .union(ActionVerbs.forms(["ligar", "desligar", "ativar", "desativar", "colocar", "mudar", "trocar", "deixar", "clicar",
                                  "aumentar", "diminuir", "buscar", "procurar", "pesquisar", "botar", "usar"]))
        .union(["poe", "por", "ponha", "busque", "turn", "set", "enable", "disable", "click", "find", "search", "change", "use"])
    private static let groupWords: Set<String> = ["grupo", "canal", "chat", "conversa", "group", "channel"]
    private static let prepositions: Set<String> = ["pra", "pro", "pras", "pros", "para", "ao", "aos", "to", "em", "por"]

    /// After "pra" or "to", these are places or the person who speaks, not someone who receives a message.
    private static let notRecipients: Set<String> = [
        "mim", "me", "fora", "casa", "cama", "escola", "banho", "la", "ca", "aqui", "frente", "tras", "baixo", "cima",
        "segundo", "back", "front", "bed", "school", "away", "home", "top", "bottom",
    ]
    private static let trashWords: Set<String> = ["lixeira", "lixo", "trash"]
    private static let everyoneWords: Set<String> = ["todos", "todas", "todo", "all", "everyone", "everybody", "geral"]

    /// What an app closes, besides itself.
    private static let surfaceWords: Set<String> = [
        "janela", "janelas", "aba", "abas", "guia", "guias", "documento", "documentos", "arquivo", "arquivos", "nota",
        "notas", "aviso", "banner", "popup", "pop", "dialogo", "caixa", "painel", "menu", "conversa", "chat", "pagina",
        "paginas", "site", "tela", "pasta", "projeto", "planilha", "apresentacao", "relatorio", "texto", "pdf", "foto",
        "imagem", "video", "email", "mensagem", "alerta", "notificacao", "anuncio", "balao", "rascunho",
        "window", "windows", "tab", "tabs", "document", "documents", "file", "files", "note", "notes", "dialog", "panel",
        "page", "folder", "project", "spreadsheet", "photo", "image", "message", "alert", "notification", "draft",
    ]
    /// What stands for the ones not meant, without saying what they are. "Outra" and "outro" are determiners already.
    private static let remainderWords: Set<String> = [
        "outras", "outros", "demais", "resto", "restante", "restantes", "other", "others", "rest", "ones", "remaining",
    ]
    private static let applicationWords: Set<String> = [
        "app", "apps", "aplicativo", "aplicativos", "programa", "programas", "application", "applications", "tudo",
        "everything", "navegador", "browser",
    ]
    private static let sessionWords: Set<String> = ["conta", "sessao", "login", "account", "session"]

    /// Makers that open an application's name and that nobody says.
    private static let makers: Set<String> = ["google", "microsoft", "apple", "adobe", "app"]

    private static let sortableWords: Set<String> = [
        "list", "lists", "files", "items", "results", "rows", "columns", "column", "tabs", "emails", "messages", "photos",
        "notes", "folders", "table", "tasks", "songs", "names", "entries",
    ]

    private static let moneyHeads: Set<String> = ActionVerbs
        .forms(["mandar", "enviar", "transferir", "pagar"])
        .union(["faz", "fazer", "faca", "make", "send", "transfer", "pay"])

    private static let moneyWords: Set<String> = [
        "pix", "ted", "dinheiro", "money", "grana", "transferencia", "reais", "dolares", "dollars", "euros",
        // Review item N1.
        "real", "dolar", "dollar", "euro", "libras", "pounds", "bitcoin", "bitcoins", "btc", "ethereum", "eth",
        "cripto", "crypto", "criptomoeda", "usdt", "usdc", "zelle", "venmo", "paypal", "wise", "cashapp",
        "remessa", "picpay", "brl", "usd", "eur",
    ]

    /// "pede", "pedir", "peça" followed by what is being ordered.
    private static let orderHeads: Set<String> = ["pede", "pedir", "peca", "pedi"]
    private static let orderObjects: Set<String> = [
        "um", "uma", "uns", "umas", "o", "a", "os", "as", "mais", "de", "comida", "pizza", "lanche", "delivery",
        "almoco", "jantar", "agora", "novamente", "outro", "outra",
    ]

    private static let permanentMarkers: Set<String> = [
        "permanentemente", "definitivamente", "sempre", "forever", "permanently", "imediatamente", "immediately",
    ]

    private static let discardPhrases: [String] = [
        "sem salvar", "nao salva", "nao salvar", "dont save", "don t save", "do not save", "without saving",
    ]

    private static let keyVerbs: Set<String> = ActionVerbs.forms(["apertar", "pressionar", "digitar", "teclar"])
        .union(["tecla", "numero", "press", "type", "hit", "number", "key"])

    private static let digitWords: [String: String] = [
        "zero": "0", "um": "1", "dois": "2", "duas": "2", "tres": "3", "quatro": "4", "cinco": "5", "seis": "6",
        "sete": "7", "oito": "8", "nove": "9", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8", "nine": "9",
    ]
}
