import Foundation

/// Where pressing "Enviar" may do more than send: under "Será cobrado R$ 50,00", in a form with a card in it, where sending accepts
/// terms, or beside "Pessoas com acesso". It decides what still asks when the person chose not to be asked without the shortcut.
public enum SendingPlace {
    /// - Parameters:
    ///   - dialog: what the dialog around the button says; nil when there is none.
    ///   - elements: the screen, in reading order. Posts and messages say anything, so there a payment is told by its controls,
    ///     and terms by the sentence of a form.
    public static func doesMoreThanSend(dialog: String?, elements: [ScreenElement]) -> Bool {
        if let dialog, [.pay, .erase].contains(DialogPurpose.read(dialog))
            || SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.normalized(dialog), ["termos", "terms"]) { return true }
        let hasPage = elements.contains { $0.rawRole == "AXWebArea" }
        var page: Int?, row: Int?, read: [ScreenElement] = []
        for element in elements {
            if let depth = page, element.depth <= depth { page = nil }
            if let depth = row, element.depth <= depth { row = nil }
            if page == nil, element.rawRole == "AXWebArea" { page = element.depth }
            if row == nil, [.row, .cell].contains(element.role) { row = element.depth }
            // A button that some extension put beside the address says nothing of the page.
            if hasPage, page == nil { continue }
            read.append(element)
            switch element.role {
            // What is written in a field is the person's. Its name says what it is for.
            case .textField, .textArea: if isForAPayment(element) || isAWayToPay(element, chosen: nil) { return true }
            case .comboBox: if isForAPayment(element) || isAWayToPay(element, chosen: element.value) { return true }
            case .radio, .popUpButton: if isAWayToPay(element, chosen: element.value) || element.role == .radio && accepts(element) { return true }
            // In a list of messages the box of each one has its subject for a name: "Fatura do cartão".
            case .checkbox: if row == nil, isAWayToPay(element, chosen: nil) || accepts(element) { return true }
            case .staticText:
                let texts = [element.value, element.label, element.title].compactMap { $0 }
                if texts.contains(where: saysItAccepts) || row == nil && texts.contains(where: SubscriptionButton.isACard) { return true }
            default: continue
            }
        }
        return sentences(cutIn: read).contains(where: saysItAccepts)
    }

    private static func isForAPayment(_ field: ScreenElement) -> Bool {
        PaymentAndIdentityData.isBlockedField(field, flows: [.checkout]) || ConfirmationCategoryPolicy.isPaymentDetail(field)
    }

    private static func isAWayToPay(_ element: ScreenElement, chosen: String?) -> Bool {
        [element.title, element.label, element.placeholder, element.help, chosen].contains { $0.map(SubscriptionButton.isAWayToPay) == true }
    }

    /// A box already marked, or an option already chosen, whose name accepts something. One whose mark was not read may have it.
    private static func accepts(_ box: ScreenElement) -> Bool {
        let name = SafetyTextAnalysis.normalized([box.title, box.label, box.help].compactMap { $0 }.joined(separator: " "))
        return !["0", "false", "off"].contains(box.value?.lowercased()) && SafetyTextAnalysis.containsAnyTerm(name, ConfirmationCategoryPolicy.acceptingTerms)
            && !SafetyTextAnalysis.containsAnyTerm(name, ["cookie", "cookies"])
    }

    /// The sentences that a bold word or a link cuts in several texts of the tree, whole again. Another paragraph, a control, a full
    /// stop or a blank line ends one.
    private static func sentences(cutIn elements: [ScreenElement]) -> [String] {
        var sentences: [String] = [], pieces: [String] = [], depth = 0, last: Rect?
        func end() {
            if pieces.count > 1 { sentences.append(pieces.joined(separator: " ")) }
            pieces = []
        }
        for element in elements {
            let words = [element.value, element.label, element.title].compactMap { $0 }.first { !$0.isEmpty }
            guard element.role == .staticText else {
                // What holds the bold word is inside the paragraph, and has no name.
                if element.depth < depth || element.role != .link && (element.role != .group || words != nil) { end() }
                continue
            }
            guard let words else { continue }
            if let last, let line = element.frame,
               max(line.minY - last.maxY, last.minY - line.maxY) > 0.75 * min(line.size.height, last.size.height) { end() }
            depth = pieces.isEmpty ? element.depth : min(depth, element.depth)
            pieces.append(words)
            last = element.frame
            if words.last(where: { !$0.isWhitespace }).map(".!?".contains) == true { end() }
        }
        end()
        return sentences
    }

    /// "Ao se cadastrar, você concorda com…", "Clicando em Enviar, …", "By signing up, you agree to…", "You agree to … by clicking…".
    private static func saysItAccepts(_ text: String) -> Bool { SecretPatternMatcher.containsMatch(regex: accepting, in: text) }
    private static let accepting: NSRegularExpression? = {
        let youAccept = "voc[eê] (concorda|aceita|declara|autoriza|consente|reconhece|est[aá] (de acordo|ciente))"
        let accept = "(\(youAccept)|concordo|aceito|declaro|autorizo|consinto|reconhe[cç]o|estou (de acordo|ciente))"
        let agree = #"(['’](re|m)| are| am)?( also| hereby)? (agree|accept|consent|acknowledge?|authori[sz]e?)(ing)?"#
        // What is done to a form. People write the rest: "Pensando bem, você concorda?".
        let does = "(clica|aperta|toca|pressiona|envia|continua|avan[cç]a|cadastra|registra|participa|prossegui|inscreve|preenche|cria(?=\\p{L}+ (uma |a |sua )?conta\\b))"
        let doing = "(clicking|tapping|pressing|submitting|sending|continuing|proceeding|registering|signing|joining|creating (an |your )?account)"
        return try? NSRegularExpression(pattern: [
            #"\bao (se )?\p{L}+[aei]r\b.{0,80}\b\#(accept)\b"#, #"(^|[.!?:])\s*\#(does)ndo\b.{0,80}\b\#(accept)\b"#, #"\b\#(youAccept)\b.{0,80}\bao (se )?\#(does)r\b"#,
            #"\bby \p{L}+ing\b.{0,80}\b(you|i)\#(agree)\b"#, #"(^|[.!?:])\s*\#(doing)\b.{0,80}\b(you|i)\#(agree)\b"#, #"\byou\#(agree)\b.{0,80}\bby \#(doing)\b"#,
        ].joined(separator: "|"), options: [.caseInsensitive])
    }()

    // MARK: The words of a dialog

    /// Whether what a dialog says gives access to somebody: "Compartilhar “Relatório”", "Pessoas com acesso", "Convidar para o
    /// projeto". "Compartilhe suas ideias" only asks for a text.
    public static func letsSomebodyIn(_ dialog: String) -> Bool {
        let words = RequestIntent.words(SafetyTextAnalysis.normalized(DialogPurpose.withoutNames(dialog)))
        return words.indices.contains { index in
            if lettingIn.contains(words[index]) { return true }
            return sharing.contains(words[index]) && words[(index + 1)...].first { !beforeANoun.contains($0) }.map(whatPeopleWrite.contains) != true
        }
    }

    private static let lettingIn = ActionVerbs.forms(["convidar"]).union([
        "convite", "convites", "invite", "invites", "invitation", "invitations", "acesso", "acessos", "access", "permissao", "permissoes", "permission", "permissions",
    ])
    private static let sharing = ActionVerbs.forms(["compartilhar"]).union([
        "compartilhado", "compartilhada", "compartilhados", "compartilhadas", "compartilhamento", "share", "shared", "sharing",
    ])
    private static let beforeANoun: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "seu", "sua", "seus", "suas", "este", "esta", "esse", "essa", "com", "no", "na", "em", "the", "an", "your", "this", "some", "with",
        "to", "in", "on",
    ]
    /// What a page asks people to write, and who reads it there.
    private static let whatPeopleWrite: Set<String> = [
        "ideia", "ideias", "pensamento", "pensamentos", "novidade", "novidades", "opiniao", "historia", "momento", "experiencia", "atualizacao", "algo", "que", "post", "publicacao",
        "comentario", "feed", "seguidores", "idea", "ideas", "thought", "thoughts", "news", "opinion", "story", "moment", "experience", "update", "something", "what", "comment", "followers",
    ]

    // MARK: The button

    /// Whether the button of `context`, which sends, says that it does something else too: it pays, deletes, accepts, signs, offers or
    /// lets somebody in, or does not say what it confirms. `ignoring`: what counts as sending.
    static func doesMoreThanSend(button context: SafetyContext, ignoring: Set<SafetyReason> = [.send, .submit, .sharing]) -> Bool {
        let target = context.target
        guard !RiskClassifier.takesSomethingOn(target), !commitsSomebody(target.element) else { return true }
        let (risk, rest) = RiskClassifier.classifyClickLike(context: context, ignoring: ignoring)
        return !(risk <= .low && rest.isEmpty || rest == [.sensitiveFlow] && target.sensitiveFlows == [.messaging])
    }

    /// "Enviar convite", "Submit offer", "Sign and send". Read only in a button that sends: a tab may be called "Convites".
    private static func commitsSomebody(_ button: ScreenElement?) -> Bool {
        let words = RequestIntent.words(SafetyTextAnalysis.elementText(button))
        return !words.allSatisfy { !lettingIn.contains($0) && !committing.contains($0) }
            || signs(words)
    }

    /// "Sign", "Adopt and sign": what "assinar" says. "Sign in", "sign me up" and "sign out" are about an account.
    static func signs(_ words: [String]) -> Bool {
        words.indices.contains { index in
            words[index] == "sign" && words[(index + 1)...].first { $0 != "me" }.map(["up", "in", "on", "out"].contains) != true
        }
    }
    private static let committing: Set<String> = [
        "signature", "signatures", "signed", "assinado", "assinada", "assinados", "assinadas", "aceite", "aceites", "aceitacao", "acceptance", "oferta", "ofertas", "offer", "offers",
        "proposta", "propostas", "proposal", "proposals", "lance", "lances", "bid", "bids", "autorizacao", "autorizacoes", "authorization", "authorizations", "authorisation",
        "consentimento", "consent",
    ]
}
