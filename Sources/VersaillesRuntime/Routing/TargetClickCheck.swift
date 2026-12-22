import Foundation
import VersaillesCore

/// Where the place the decision model pointed at becomes a click, if it does.
///
/// A box question always gets a box back, also when what the person asked for is not on the screen: with nothing
/// else asked, any request became a click on something (field test, 21/12/2026: a request to open a site was about
/// to click a folder). So the same call also asks whether the target is in view (`target_visible`), and what is
/// already known here is read before the click: the words of the known element under the point.
///
/// The words decide how sure the model has to be. "Enviar" is a right name for a button that says "Send", so words
/// that have nothing of the request do not forbid the click, they ask for more certainty; so does a place with no
/// known text (an image, a canvas). They also catch a box that fell in the gap beside the target: the element with the
/// asked name, right there, is the one clicked. Only from a gap: where the model pointed at something with a name of its
/// own, the click stays there or goes to the planner. The right button often shares no word with the request ("fecha sem
/// salvar" is "Descartar"), and its neighbour with the word is the opposite of what was asked.
///
/// Part of a name counts when only one element has it ("a conversa da oficina" for "Oficina do Zé").
///
/// An ordinal ("o primeiro vídeo") names a place in a list, not words: the click lands on the title or the picture of
/// one of the items the screen shows (`LocalScreenTargets.ordinalClickAreas`), whatever they are called.
///
/// A control that starts with a verb nobody asked for does another thing, whatever noun it shares ("Recusar convite"
/// for "aceitar o convite"): it is not a known target (`doesAnotherThing`).
///
/// A target that is only in the picture is not clicked from here at all: with a look-alike beside it the model's box was
/// right 7 times in 32, and asking it again on an enlarged part does not aim better (`bench/TargetVisibleBench`). The
/// planner reads the picture. `mayBeKnown` tells so before the call, and the planner starts without waiting for it.
///
/// A refusal is never a question to the person: the request goes to the planner, with the screen.
///
/// The limits were chosen with `bench/TargetVisibleBench` (Jev 1.16.0, 21/12/2026): on 36 pairs of request and screen,
/// `target_visible` was 0.74 or more with the target in view and 0.09 or less without it, but for one ("fecha X" with
/// X in front, 0.76), which `namesTheApplication` settles.
public struct TargetClickCheck: Hashable, Sendable {
    /// Smallest `target_visible` probability when the element under the point carries the request's words.
    public var minimumVisible: Double
    /// The same, when nothing known there has words.
    public var minimumVisibleWithoutText: Double
    /// The same, when the element there says something else and nothing known on the screen carries the asked name.
    public var minimumVisibleAgainstText: Double
    /// Smallest confidence of the box, for a model that gives one.
    public var minimumBoxConfidence: Double

    public init(
        minimumVisible: Double = 0.5,
        minimumVisibleWithoutText: Double = 0.8,
        minimumVisibleAgainstText: Double = 0.85,
        minimumBoxConfidence: Double = 0.3
    ) {
        self.minimumVisible = minimumVisible
        self.minimumVisibleWithoutText = minimumVisibleWithoutText
        self.minimumVisibleAgainstText = minimumVisibleAgainstText
        self.minimumBoxConfidence = minimumBoxConfidence
    }

    /// Whether a known, enabled element may be what the request names: it has the name, or a word of it that decides, or
    /// it is one of the items an ordinal is about ("o primeiro resultado"). False when the target can only be in the
    /// picture (or nowhere); an icon with no name of its own is in the picture.
    public static func mayBeKnown(_ requestText: String, on snapshot: AccessibilitySnapshot?) -> Bool {
        guard var snapshot else { return false }
        if let areas = LocalScreenTargets.ordinalClickAreas(for: requestText, on: snapshot) { return !areas.isEmpty }
        snapshot.elements.removeAll { doesAnotherThing($0, than: requestText) }
        if !elementsNamed(in: requestText, on: snapshot).isEmpty { return true }
        let asked = decidingWords(of: requestText)
        return snapshot.elements.contains { element in
            guard element.frame != nil, element.isEnabled else { return false }
            let name = nameWords(of: element)
            return asked.contains { isSaid($0, in: name) }
        }
    }

    /// The point to click for this request, or nil when it must not be clicked.
    ///
    /// `visible` is nil when the model did not answer the question: no click then. With `onlyKnown`, the click lands on
    /// a known element that has the asked name or part of it, or on an item an ordinal is about, or nowhere.
    public func clickPoint(
        for requestText: String, at point: Point, visible: Double?, boxConfidence: Double?,
        on snapshot: AccessibilitySnapshot?, onlyKnown: Bool = false
    ) -> Point? {
        if let areas = LocalScreenTargets.ordinalClickAreas(for: requestText, on: snapshot) {
            guard isSure(visible: visible, boxConfidence: boxConfidence) else { return nil }
            if areas.contains(where: { $0.contains(point) }) { return point }
            if onlyKnown { return nil }
        }
        guard let place = clickPoint(
            for: requestText, at: point, visible: visible, boxConfidence: boxConfidence, among: snapshot
        ) else { return nil }
        guard onlyKnown, var known = snapshot else { return onlyKnown ? nil : place }
        guard !Self.landsOnAnotherThing(place, for: requestText, on: known) else { return nil }
        known.elements.removeAll { Self.doesAnotherThing($0, than: requestText) }
        let isKnown = Self.decidingWords(of: requestText, at: place, on: known) > 0
            || Self.elementsNamed(in: requestText, on: known).contains { $0.contains(place) }
        return isKnown ? place : nil
    }

    private func isSure(visible: Double?, boxConfidence: Double?) -> Bool {
        guard let visible, visible.isFinite, visible >= minimumVisible else { return false }
        if let boxConfidence, !(boxConfidence >= minimumBoxConfidence) { return false }
        return true
    }

    private func clickPoint(
        for requestText: String, at point: Point, visible: Double?, boxConfidence: Double?,
        among snapshot: AccessibilitySnapshot?
    ) -> Point? {
        guard let visible, isSure(visible: visible, boxConfidence: boxConfidence) else { return nil }
        let evidence = Self.textEvidence(for: requestText, at: point, on: snapshot)
        if Self.carriesARefusedWord(of: requestText, at: point, on: snapshot) { return nil }
        // "Fecha X" with X in front: what is named is the application, and nothing in its window is it, unless
        // something there has the same name (a folder "X" in X), and then only when the model is sure.
        if Self.namesTheApplication(requestText, on: snapshot) {
            return evidence == .agrees && visible >= minimumVisibleWithoutText ? point : nil
        }
        let partly = Self.elementPartlyNamed(in: requestText, on: snapshot)
        if evidence == .agrees {
            // Two rows share a word ("Mochila azul", "Mochila preta") and the box is on the one that has less of the name.
            guard let partly, !partly.frame.contains(point) else { return point }
            return Self.decidingWords(of: requestText, at: point, on: snapshot) < partly.words ? nil : point
        }
        let named = Self.elementsNamed(in: requestText, on: snapshot)
        if let beside = Self.onlyOne(of: named.isEmpty ? partly.map { [$0.frame] } ?? [] : named, beside: point),
           Self.isInAGap(point, from: beside, on: snapshot) { return beside }
        switch evidence {
        case .agrees: return point
        case .silent: return visible >= minimumVisibleWithoutText ? point : nil
        // What was asked for is known to be elsewhere: this is not it.
        case .contradicts: return named.isEmpty && partly == nil && visible >= minimumVisibleAgainstText ? point : nil
        }
    }

    // MARK: - What a control does

    /// Whether the control under the point (the smallest one there) does another thing than what was asked.
    private static func landsOnAnotherThing(
        _ point: Point, for requestText: String, on snapshot: AccessibilitySnapshot
    ) -> Bool {
        let under = snapshot.elements.compactMap { element -> (element: ScreenElement, area: Double)? in
            guard [.button, .link, .menuItem, .popUpButton].contains(element.role),
                  let frame = element.frame, frame.contains(point) else { return nil }
            return (element, frame.size.width * frame.size.height)
        }
        guard let smallest = under.map(\.area).min() else { return false }
        return under.filter { $0.area <= smallest }.allSatisfy { doesAnotherThing($0.element, than: requestText) }
    }

    /// Whether `element` is a control that starts with a verb, the request asks for something with a verb of its own,
    /// and the control's name has none of what was asked. Pointing verbs ("clica", "aperta") ask for nothing.
    static func doesAnotherThing(_ element: ScreenElement, than requestText: String) -> Bool {
        let name = TextNormalizer.words(TextNormalizer.normalize(element.label ?? element.title ?? ""))
        switch element.role {
        case .button, .menuItem, .popUpButton: break
        // A short link is a button drawn as a link; a long one is a title.
        case .link where name.count <= 3: break
        default: return false
        }
        guard let first = name.first, verbFamilies[first] != nil else { return false }
        let asked = Set(wordsMarkingRefusals(in: requestText).compactMap { verbFamilies[$0] })
        return !asked.isEmpty && !name.contains { verbFamilies[$0].map(asked.contains) == true }
    }

    /// The forms of a verb a control or a request starts with, Portuguese and English, by what they do (normalized).
    private static let verbFamilies: [String: Int] = {
        let families = [
            "aceitar aceita aceite accept", "recusar recusa recuse rejeitar rejeita rejeite negar nega negue decline reject deny",
            "responder responda responde reply answer", "bloquear bloqueia bloqueie block",
            "desbloquear desbloqueia desbloqueie unblock", "arquivar arquiva arquive archive",
            "desarquivar desarquiva desarquive unarchive", "silenciar silencia silencie mutar muta mute",
            "excluir exclui exclua apagar apaga apague remover remove remova deletar deleta delete erase",
            "descartar descarta descarte discard", "salvar salva salve guardar guarda guarde save",
            "enviar envia envie reenviar reenvia reenvie mandar manda mande send resend",
            "encaminhar encaminha encaminhe forward", "cancelar cancela cancele cancel", "confirmar confirma confirme confirm",
            "adicionar adiciona adicione criar cria crie add create", "editar edita edite edit", "renomear renomeia renomeie rename",
            "duplicar duplica duplique duplicate", "mover mova move", "copiar copia copie copy", "colar cola cole paste",
            "baixar baixa baixe download", "exportar exporta exporte export", "importar importa importe import",
            "compartilhar compartilha compartilhe share", "publicar publica publique postar posta poste publish post",
            "comprar compra compre buy", "pagar paga pague pay", "assinar assina assine inscrever inscreva subscribe",
            "desinscrever unsubscribe", "renovar renova renove renew", "manter mantem mantenha keep",
            "sair saia sai leave exit quit logout", "entrar entra entre participar participa participe join",
            "seguir siga segue follow", "deixar unfollow", "curtir curta curte like", "denunciar denuncia denuncie report",
            "ocultar oculta oculte esconder esconde esconda hide", "fixar fixa fixe pin", "desafixar desafixa desafixe unpin",
            "marcar desmarcar mark unmark", "instalar instala instale install", "desinstalar desinstala desinstale uninstall",
            "atualizar atualiza atualize update refresh", "reiniciar reinicia reinicie restart", "parar para pare stop pausar pausa pause",
            "continuar continua continue retomar retoma retome resume", "iniciar inicia inicie comecar comeca comece start",
            "ligar liga ligue ativar ativa ative enable call", "desligar desliga desligue desativar desativa desative disable",
            "permitir permita permite aprovar aprova aprove allow approve", "reprovar reprova reprove",
            "fechar fecha feche encerrar encerra encerre close end dismiss",
            "abrir abre abra ver veja mostrar mostra mostre acessar acessa acesse open view show",
            "restaurar restaura restaure restore", "limpar limpa limpe esvaziar esvazia esvazie clear empty",
            "finalizar finaliza finalize concluir conclui conclua finish", "transferir transfere transfira transfer",
            "autorizar autoriza autorize authorize",
        ]
        var result: [String: Int] = [:]
        for (family, forms) in families.enumerated() {
            for form in forms.split(separator: " ") { result[String(form)] = family }
        }
        // "marca a opcao" is a way of pointing, and "para" is the preposition: only the control's own "Marcar" and
        // "Parar" count.
        result["para"] = nil
        return result
    }()

    // MARK: - The words on the screen

    /// What the known element under the point says about the request.
    public enum TextEvidence: String, Hashable, Sendable {
        /// It carries a word of the request.
        case agrees
        /// It has words, the request names something, and they share nothing.
        case contradicts
        /// Nothing known there has words, or the request names nothing.
        case silent
    }

    /// Compares the words of the request with those of the known elements under `point`.
    public static func textEvidence(
        for requestText: String, at point: Point, on snapshot: AccessibilitySnapshot?
    ) -> TextEvidence {
        guard let snapshot else { return .silent }
        let asked = namingWords(of: requestText)
        guard !asked.isEmpty else { return .silent }
        let under = snapshot.elements.compactMap { element -> (area: Double, words: [String])? in
            guard let frame = element.frame, frame.contains(point) else { return nil }
            let words = nameWords(of: element)
            return words.isEmpty ? nil : (frame.size.width * frame.size.height, words)
        }
        guard let smallest = under.map(\.area).min() else { return .silent }
        // The control and the caption drawn inside it are one thing; what merely lies behind them is not.
        let words = under.filter { $0.area <= smallest * sameThingAreaRatio }.flatMap(\.words)
        return asked.contains { isSaid($0, in: words) } ? .agrees : .contradicts
    }

    private static let sameThingAreaRatio = 6.0

    /// Whether all the request names is the application in front.
    static func namesTheApplication(_ requestText: String, on snapshot: AccessibilitySnapshot?) -> Bool {
        guard let snapshot else { return false }
        let asked = namingWords(of: requestText)
        let name = TextNormalizer.words(TextNormalizer.normalize(snapshot.app.name))
        return !asked.isEmpty && asked.allSatisfy { isSaid($0, in: name) }
    }

    /// The known elements with the asked name: one says all the words of the other.
    static func elementsNamed(in requestText: String, on snapshot: AccessibilitySnapshot?) -> [Rect] {
        let asked = namingWords(of: requestText)
        guard let snapshot, !asked.isEmpty else { return [] }
        return snapshot.elements.compactMap { element in
            guard let frame = element.frame, element.isEnabled else { return nil }
            let name = nameWords(of: element).filter { !commandWords.contains($0) }
            guard !name.isEmpty else { return nil }
            let isNamed = asked.allSatisfy { isSaid($0, in: name) } || name.allSatisfy { isSaid($0, in: asked) }
            return isNamed ? frame : nil
        }
    }

    /// The middle of the one element among `frames`, when it is right beside the point: a box one row off. Two things
    /// with the name, or one far from where the model looked, are for the planner to tell.
    private static func onlyOne(of frames: [Rect], beside point: Point) -> Point? {
        guard let smallest = frames.min(by: { $0.size.width * $0.size.height < $1.size.width * $1.size.height }) else { return nil }
        // A control and its own caption count as one.
        guard frames.allSatisfy({ $0.contains(smallest.center) }) else { return nil }
        let gapX = max(smallest.minX - point.x, point.x - smallest.maxX, 0)
        let gapY = max(smallest.minY - point.y, point.y - smallest.maxY, 0)
        return max(gapX, gapY) <= smallest.size.height * besideHeights ? smallest.center : nil
    }

    /// The one known element that carries more of the request's deciding words than any other, one of them its own alone.
    /// People say more than the name ("a conversa da oficina" for "Oficina do Zé"): what is said around it does not count,
    /// and neither do words that fit many things (`genericWords`). Nil when two elements tie.
    static func elementPartlyNamed(in requestText: String, on snapshot: AccessibilitySnapshot?) -> (frame: Rect, words: Int)? {
        let asked = decidingWords(of: requestText)
        guard let snapshot, !asked.isEmpty else { return nil }
        let carriers = snapshot.elements.compactMap { element -> (frame: Rect, words: Set<String>)? in
            guard let frame = element.frame, element.isEnabled else { return nil }
            let name = nameWords(of: element)
            let words = asked.filter { isSaid($0, in: name) }
            return words.isEmpty ? nil : (frame, words)
        }
        guard let most = carriers.map(\.words.count).max() else { return nil }
        let best = carriers.filter { $0.words.count == most }
        guard let smallest = best.min(by: { $0.frame.size.width * $0.frame.size.height < $1.frame.size.width * $1.frame.size.height }),
              // A control and its own caption count as one.
              best.allSatisfy({ $0.frame.contains(smallest.frame.center) }) else { return nil }
        let others = carriers.filter { !$0.frame.contains(smallest.frame.center) }
        guard smallest.words.contains(where: { word in others.allSatisfy { !$0.words.contains(word) } }) else { return nil }
        return (smallest.frame, most)
    }

    /// The words of the request that can tell one element from another.
    private static func decidingWords(of requestText: String) -> Set<String> {
        Set(namingWords(of: requestText)).filter { !isGeneric($0) && !$0.hasPrefix(refusedMark) }
    }

    /// How many of the request's deciding words the known elements under the point carry.
    private static func decidingWords(of requestText: String, at point: Point, on snapshot: AccessibilitySnapshot?) -> Int {
        let asked = decidingWords(of: requestText)
        let under = (snapshot?.elements ?? []).filter { $0.frame?.contains(point) == true }.flatMap(nameWords(of:))
        return asked.count { isSaid($0, in: under) }
    }

    private static func isGeneric(_ word: String) -> Bool {
        genericWords.contains(word) || (word.hasSuffix("s") && genericWords.contains(String(word.dropLast())))
    }

    private static let besideHeights = 1.5

    /// Whether nothing with a name of its own is under the point. What also holds `target` is behind both (a window, a
    /// toolbar) and does not count.
    private static func isInAGap(_ point: Point, from target: Point, on snapshot: AccessibilitySnapshot?) -> Bool {
        (snapshot?.elements ?? []).allSatisfy { element in
            guard let frame = element.frame, frame.contains(point), !frame.contains(target) else { return true }
            return texts(of: element).allSatisfy { TextNormalizer.words(TextNormalizer.normalize($0)).isEmpty }
        }
    }

    /// Whether the element under the point carries a word the person refused ("sem salvar" on "Salvar").
    private static func carriesARefusedWord(of requestText: String, at point: Point, on snapshot: AccessibilitySnapshot?) -> Bool {
        let refused = namingWords(of: requestText).filter { $0.hasPrefix(refusedMark) }.map { String($0.dropFirst(refusedMark.count)) }
        guard let snapshot, !refused.isEmpty else { return false }
        return snapshot.elements.contains { element in
            guard element.frame?.contains(point) == true else { return false }
            let name = nameWords(of: element)
            return refused.contains { word in name.contains { isLikelySameVerb(word, $0) } }
        }
    }

    /// Looser than `isSameWord` ("saving" and "Save", "sending" and "Send"): a wrong match here only costs the planner.
    private static func isLikelySameVerb(_ lhs: String, _ rhs: String) -> Bool {
        let shared = zip(lhs, rhs).prefix { $0 == $1 }.count
        return lhs == rhs || (shared >= 3 && shared >= min(lhs.count, rhs.count) - 1)
    }

    private static func nameWords(of element: ScreenElement) -> [String] {
        carriesItsOwnName(element.role) ? texts(of: element).flatMap(wordsMarkingRefusals(in:)) : []
    }

    private static func texts(of element: ScreenElement) -> [String] {
        [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil].compactMap { $0 }
    }

    /// The words of a text, those under a negation marked: "sem salvar" is not "salvar", neither in a request nor in a
    /// button's name, and "Não Salvar" is the same as "sem salvar". A negation reaches to the end of its clause.
    private static func wordsMarkingRefusals(in text: String) -> [String] {
        text.split(whereSeparator: { ",.;:!?\n".contains($0) }).flatMap { clause -> [String] in
            let plain = clause.filter { !"'’".contains($0) }
            var refuses = false
            return TextNormalizer.words(TextNormalizer.normalize(String(plain))).compactMap { word in
                if negations.contains(word) { refuses = true; return nil }
                if clauseBreaks.contains(word) { refuses = false }
                return refuses && !commandWords.contains(word) ? refusedMark + word : word
            }
        }
    }

    private static let refusedMark = "!"
    /// Not "no": in Portuguese it is "in the".
    private static let negations: Set<String> = [
        "sem", "nao", "nunca", "nem", "jamais", "without", "not", "dont", "doesnt", "never", "cannot", "cant",
    ]
    private static let clauseBreaks: Set<String> = ["e", "mas", "and", "but", "then", "depois"]

    private static func isSaid(_ word: String, in words: [String]) -> Bool {
        words.contains { isSameWord(word, $0) }
    }

    /// A window, a group or a page is behind everything, and a picture has things drawn in it that its name does not
    /// tell (a player's own controls): their names say nothing about the place.
    private static func carriesItsOwnName(_ role: ElementRole) -> Bool {
        switch role {
        case .window, .group, .toolbar, .scrollArea, .list, .menuBar, .menu, .image, .other: false
        default: true
        }
    }

    /// The words of the request that can name a thing on the screen.
    static func namingWords(of requestText: String) -> [String] {
        wordsMarkingRefusals(in: requestText).filter { !commandWords.contains($0) }
    }

    /// The same word in another form: "receita" and "receitas", "arquivar" and "arquive".
    static func isSameWord(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let shared = zip(lhs, rhs).prefix { $0 == $1 }.count
        return shared >= 4 && Double(shared) >= 0.7 * Double(max(lhs.count, rhs.count))
    }

    /// Words that fit many things on a screen: they may be part of a name, but alone they never decide which element was
    /// meant (normalized; a final "s" is dropped before looking).
    private static let genericWords: Set<String> = [
        "conversa", "papo", "chat", "mensagem", "mensagen", "nota", "arquivo", "documento", "lista", "foto", "imagem", "video",
        "musica", "faixa", "contato", "pessoa", "grupo", "novo", "nova", "outro", "outra", "primeiro", "primeira", "segundo",
        "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta", "ultimo", "ultima", "proximo", "proxima",
        "anterior", "todo", "toda", "tudo", "mais", "conversation", "message", "note", "file", "document", "list", "photo",
        "picture", "image", "song", "track", "contact", "person", "group", "new", "other", "first", "second", "third", "last",
        "next", "previous", "all", "more",
    ]

    /// Words that say what to do or what kind of control it is, never which one (normalized). One missing here only
    /// asks for more certainty from the model; one too many makes the words silent.
    private static let commandWords: Set<String> = [
        // Pointing, opening, going and closing.
        "clica", "clique", "clicar", "aperta", "aperte", "apertar", "toca", "toque", "tocar", "pressiona", "pressione",
        "seleciona", "selecione", "selecionar", "escolhe", "escolha", "marca", "marque", "abre", "abra", "abrir", "entra",
        "entre", "entrar", "vai", "va", "ir", "volta", "volte", "voltar", "muda", "mude", "troca", "troque", "mostra",
        "mostre", "fecha", "feche", "fechar", "click", "press", "tap", "hit", "select", "choose", "open", "go", "switch",
        "show", "close", "back",
        // Articles, prepositions, pronouns and courtesy.
        "o", "a", "os", "as", "um", "uma", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "para", "pra",
        "pro", "ao", "e", "com", "por", "esse", "essa", "este", "esta", "isso", "isto", "aquele", "aquela", "ali", "aqui",
        "ai", "la", "que", "me", "favor", "versailles", "the", "an", "of", "on", "in", "to", "for", "at", "and", "this",
        "that", "it", "please", "with",
        // Kinds of control.
        "botao", "link", "aba", "guia", "pasta", "item", "opcao", "menu", "icone", "campo", "janela", "tela", "pagina",
        "site", "app", "aplicativo", "programa", "button", "tab", "folder", "option", "icon", "field", "window", "screen",
        "page", "website",
    ]
}
