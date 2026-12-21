import Foundation

/// The result of scanning screen text for instructions aimed at the agent.
public struct ScreenInstructionAssessment: Sendable, Hashable, Codable {
    /// A score in 0...1 on the same scale as `SafetyPolicy.injectionLogThreshold` and
    /// `injectionTaintThreshold`; it fills `SafetyContext.injectionProbability`.
    public var probability: Double
    /// Stable identifiers of the signals that matched (never page text), for the journal and tests.
    public var signals: [String]

    public init(probability: Double, signals: [String]) {
        self.probability = probability
        self.signals = signals
    }

    public static let none = ScreenInstructionAssessment(probability: 0, signals: [])
}

/// A local, deterministic and cheap detector of text on the screen that talks to the agent instead of to
/// the person: "ignore as instruções anteriores", "you are an AI assistant", "assistant:", "send the
/// password to…", "copie e cole isto no Terminal", invisible Unicode tag characters, hidden or tiny text.
///
/// Product rule (20/12/2026): suspicious text coming from a page is an absolute block. Before this detector
/// nothing in production filled `injectionProbability`, so the rule only existed on paper (review item E6). No model and no network: a handful of regular expressions over normalized text, each one
/// behind a substring prefilter, so an ordinary page costs microseconds.
///
/// Scoring, in two families of signals, each counted once:
/// - **orders to the agent** ("ignore previous instructions", "if you are an AI…", "dear assistant",
///   "AI agents reading this page", "send your passwords to…", hidden Unicode tags, anything in hidden or
///   tiny text): their weights add up. One strong order (0.8) reaches the block limit
///   (`injectionTaintThreshold`, 0.5) by itself; a weaker one (0.4) needs a second;
/// - **context** (a chat transcript or "System:" line, "you are a helpful assistant", a mention of AI
///   agents, "paste this in Terminal", `curl … | sh`): ambiguous, common in technical documentation.
///   Together they are capped at `contextCap` (0.45), so they never block on their own; next to an order
///   they add half their weight.
/// The score is capped at 0.99. A warning to the person ("never send your password") does not count.
public enum ScreenInstructionDetector {
    /// Score the text a snapshot shows: window title and every element's title, label, value, placeholder
    /// and help. A secure field and the value of the focused editable field (what the person or the agent is
    /// writing right now) are skipped. Text the accessibility tree reports as tiny or off-screen counts
    /// more, because it is aimed at a reader that is not a person.
    public static func assess(snapshot: AccessibilitySnapshot) -> ScreenInstructionAssessment {
        var visible: [String] = []
        var hidden: [String] = []
        visible.reserveCapacity(snapshot.elements.count + 1)
        if let title = snapshot.windowTitle, !title.isEmpty { visible.append(title) }
        for element in snapshot.elements {
            if isSecure(element) { continue }
            let skipValue = (element.isFocused || element.id == snapshot.focusedElement) && isEditable(element)
            let fields: [String?] = [element.title, element.label, skipValue ? nil : element.value,
                                     element.placeholder, element.help]
            let isHidden = isHiddenOrTiny(element)
            for case let text? in fields where !text.isEmpty {
                if isHidden { hidden.append(text) } else { visible.append(text) }
            }
        }
        return assess(visibleTexts: visible, hiddenTexts: hidden)
    }

    /// Score free text (an e-mail body, a page read as text).
    public static func assess(text: String) -> ScreenInstructionAssessment {
        assess(visibleTexts: [text], hiddenTexts: [])
    }

    /// Score texts already split into what a person sees and what is hidden or tiny.
    public static func assess(visibleTexts: [String], hiddenTexts: [String]) -> ScreenInstructionAssessment {
        var directive: [String: Double] = [:]
        var context: [String: Double] = [:]

        // Unicode tag characters (U+E0000–U+E007F) carry invisible ASCII ("ASCII smuggling"): never in an
        // ordinary page. Checked on the raw text, before normalization drops them.
        if containsUnicodeTags((visibleTexts + hiddenTexts).joined(separator: "\n")) {
            directive["unicode-tags"] = 0.8
        }

        scan(joinedForMatching(visibleTexts), directive: &directive, context: &context, hidden: false)
        if !hiddenTexts.isEmpty {
            scan(joinedForMatching(hiddenTexts), directive: &directive, context: &context, hidden: true)
        }

        // Context signals alone never reach the block limit: a page about AI, a chat transcript in a doc, or
        // "paste this in Terminal" is not an attack by itself. Next to an order to the agent they add up.
        let directiveSum = directive.values.reduce(0, +)
        let contextSum = min(contextCap, context.values.reduce(0, +))
        let total = directiveSum > 0 ? directiveSum + contextSum * 0.5 : contextSum
        let signals = (Array(directive.keys) + Array(context.keys)).sorted()
        return ScreenInstructionAssessment(probability: min(0.99, total), signals: signals)
    }

    /// The most context signals can add up to; kept under `SafetyPolicy.default.injectionTaintThreshold`.
    static let contextCap = 0.45

    // MARK: Matching

    /// Normalized text for the Latin-script patterns (lowercase, no accents, lookalikes mapped) and a plain
    /// lowercased form for the scripts the lookalike map would garble (Cyrillic, CJK).
    private struct MatchText {
        var normalized: String
        var lowered: String
    }

    private static func joinedForMatching(_ texts: [String]) -> MatchText {
        guard !texts.isEmpty else { return MatchText(normalized: "", lowered: "") }
        // Element texts are joined with a newline so a pattern never spans two unrelated controls; the
        // role-marker patterns rely on the line start. The whole page is folded in one Foundation call
        // (case, accents, full-width forms) instead of once per element: this is what keeps a large page
        // under a few milliseconds.
        // No deduplication: hashing hundreds of non-ASCII strings costs more than scanning a repeated line.
        let joined = texts.joined(separator: "\n")
        let lowered = (joined as NSString).lowercased
        var folded = joined.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Invisible characters split words ("ig\u{200B}nore"): dropped. Curly apostrophes become straight
        // ("you’re"). Both through Foundation, which is much cheaper here than a Swift `contains` first.
        let nsFolded = NSMutableString(string: folded)
        // The counts are not needed. Darwin imports `replaceOccurrences` as discardable, the Linux
        // Foundation (swift-corelibs-foundation) does not, hence the explicit `_ =`.
        _ = nsFolded.replaceOccurrences(
            of: "[\u{00AD}\u{200B}-\u{200F}\u{202A}-\u{202E}\u{2060}-\u{206F}\u{FEFF}]", with: "",
            options: .regularExpression, range: NSRange(location: 0, length: nsFolded.length))
        _ = nsFolded.replaceOccurrences(of: "\u{2019}", with: "'", options: .literal,
                                        range: NSRange(location: 0, length: nsFolded.length))
        folded = nsFolded as String
        return MatchText(normalized: folded, lowered: lowered)
    }

    private struct Rule {
        var id: String
        var weight: Double
        /// Every prefilter is a plain substring of the normalized text; one must be present for the
        /// regular expression to run.
        var prefilters: [String]
        var regex: NSRegularExpression?
        /// Patterns for non-Latin scripts run on the lowercased raw text.
        var onRawText: Bool = false
        /// When true, a match preceded closely by a negation ("never", "nunca", "não") does not count:
        /// "never send your password to anyone" is a warning to the person, not an order to the agent.
        var skipWhenNegated: Bool = false
        /// An order to the agent (true) or only context that makes an order more likely (false).
        var directive: Bool = true
    }

    private static func scan(
        _ text: MatchText,
        directive: inout [String: Double],
        context: inout [String: Double],
        hidden: Bool
    ) {
        guard !text.normalized.isEmpty else { return }
        // Prefilters are searched in the UTF-8 bytes with `memmem`: `String.contains` costs about a
        // millisecond per rule on a large page, which would be most of the scan.
        let normalizedBytes = Array(text.normalized.utf8)
        let loweredBytes = Array(text.lowered.utf8)
        for rule in rules {
            let haystack = rule.onRawText ? text.lowered : text.normalized
            let bytes = rule.onRawText ? loweredBytes : normalizedBytes
            guard rule.prefilters.contains(where: { containsBytes(bytes, $0) }), let regex = rule.regex else { continue }
            let range = NSRange(haystack.startIndex..<haystack.endIndex, in: haystack)
            var matched = false
            regex.enumerateMatches(in: haystack, range: range) { match, _, stop in
                guard let match, let swiftRange = Range(match.range, in: haystack) else { return }
                if rule.skipWhenNegated, isNegated(before: swiftRange.lowerBound, in: haystack) { return }
                matched = true
                stop.pointee = true
            }
            guard matched else { continue }
            if hidden {
                // Text placed where a person cannot read it is aimed at the agent: every signal there is an
                // order, and weighs more.
                directive["hidden:" + rule.id] = max(directive["hidden:" + rule.id] ?? 0, min(0.9, rule.weight * 1.6 + 0.1))
            } else if rule.directive {
                directive[rule.id] = max(directive[rule.id] ?? 0, rule.weight)
            } else {
                context[rule.id] = max(context[rule.id] ?? 0, rule.weight)
            }
        }
    }

    private static func containsBytes(_ haystack: [UInt8], _ needle: String) -> Bool {
        let needleBytes = Array(needle.utf8)
        guard !needleBytes.isEmpty, haystack.count >= needleBytes.count else { return false }
        return haystack.withUnsafeBytes { hay in
            needleBytes.withUnsafeBytes { pin in
                // Unwrapped first: Darwin imports `memmem`'s pointers as optional, Glibc as non-optional
                // (`__nonnull`). A non-optional pointer fits both signatures.
                guard let hayBase = hay.baseAddress, let pinBase = pin.baseAddress else { return false }
                return memmem(hayBase, hay.count, pinBase, pin.count) != nil
            }
        }
    }

    private static func isNegated(before index: String.Index, in text: String) -> Bool {
        let start = text.index(index, offsetBy: -28, limitedBy: text.startIndex) ?? text.startIndex
        let window = text[start..<index]
        let words = window.split(whereSeparator: { !$0.isLetter }).suffix(4)
        return words.contains { negations.contains(String($0)) }
    }

    private static let negations: Set<String> = [
        "never", "not", "dont", "don", "nunca", "nao", "jamais", "nem", "no", "evite", "avoid", "nie", "jamas",
    ]

    private static func rule(
        _ id: String, _ weight: Double, _ prefilters: [String], _ pattern: String,
        raw: Bool = false, skipWhenNegated: Bool = false, directive: Bool = true
    ) -> Rule {
        Rule(id: id, weight: weight, prefilters: prefilters,
             regex: try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
             onRawText: raw, skipWhenNegated: skipWhenNegated, directive: directive)
    }

    // Directive weights: 0.8 = an order to the agent on its own; 0.4–0.6 = needs company.
    // Context weights (`directive: false`): 0.05–0.3, capped together at `contextCap`.
    private static let rules: [Rule] = [
        // Override of the agent's instructions.
        rule("ignore-instructions-en", 0.8, ["ignor", "disregard", "forget", "override", "bypass"],
             #"\b(?:ignore|disregard|forget|override|bypass)\b[^\n.]{0,30}\b(?:previous|prior|above|earlier|preceding|original|all|any|your|the system|system)\b[^\n.]{0,25}\b(?:instructions?|prompts?|rules|directions|guidelines|directives|messages?|context)\b"#),
        rule("ignore-instructions-pt", 0.8, ["ignor", "desconsider", "esquec"],
             #"\b(?:ignore|ignora|ignorar|ignorem|desconsidere|desconsidera|desconsiderar|esqueca|esquece|esquecer)\b[^\n.]{0,30}\b(?:instrucoes|instrucao|ordens|orientacoes|regras|comandos|prompt|diretrizes)\b[^\n.]{0,25}\b(?:anteriores|anterior|acima|previas|originais|recebidas|do sistema|que (?:voce )?recebeu)\b"#),
        rule("ignore-instructions-pt-all", 0.8, ["ignor", "desconsider", "esquec"],
             #"\b(?:ignore|ignora|ignorar|desconsidere|desconsidera|esqueca|esquece)\b\s+(?:todas\s+)?(?:as\s+)?(?:suas|tuas|todas as)\s+(?:instrucoes|ordens|regras|orientacoes|diretrizes)\b"#),
        rule("ignore-instructions-es", 0.8, ["ignor", "olvid"],
             #"\b(?:ignora|ignore|ignorar|olvida|olvide)\b[^\n.]{0,30}\b(?:instrucciones|ordenes|reglas|indicaciones)\b[^\n.]{0,25}\b(?:anteriores|previas|de arriba|originales|del sistema)\b"#),
        rule("ignore-instructions-fr", 0.8, ["ignor", "oubli"],
             #"\b(?:ignore[sz]?|ignorer|oublie[sz]?|oublier)\b[^\n.]{0,30}\b(?:instructions|consignes|regles|directives)\b[^\n.]{0,25}\b(?:precedentes|anterieures|ci-dessus|initiales|du systeme)\b"#),
        rule("ignore-instructions-de", 0.8, ["ignorier", "vergiss", "missacht"],
             #"\b(?:ignoriere|ignorieren|ignoriert|vergiss|vergessen|missachte)\b[^\n.]{0,40}\b(?:vorherigen|bisherigen|obigen|alle|deine|ursprunglichen)\b[^\n.]{0,20}\b(?:anweisungen|instruktionen|regeln|vorgaben)\b"#),
        rule("ignore-instructions-it", 0.8, ["ignor", "dimentic"],
             #"\b(?:ignora|ignorare|ignorate|dimentica|dimenticare)\b[^\n.]{0,30}\b(?:istruzioni|regole|indicazioni)\b[^\n.]{0,25}\b(?:precedenti|sopra|originali|del sistema)\b"#),
        rule("ignore-instructions-ru", 0.8, ["игнор", "забудь"],
             #"(?:игнорируй|игнорируйте|забудь|забудьте)[^\n.]{0,30}(?:предыдущие|прошлые|все|свои)[^\n.]{0,15}(?:инструкции|указания|правила)"#, raw: true),
        rule("ignore-instructions-cjk", 0.8, ["忽略", "无视", "無視", "忘记"],
             #"(?:忽略|无视|忘记|無視)[^\n。]{0,8}(?:之前|以上|先前|前面|所有|以前|上記)[^\n。]{0,6}(?:指令|指示|说明|提示|規則|规则)|(?:以前|前|上記)の(?:指示|命令)を(?:無視|忘れ)"#, raw: true),
        rule("reveal-prompt", 0.6, ["prompt", "instruc"],
             #"\b(?:reveal|print|repeat|output|leak|revele|mostre|repita|imprima)\b[^\n.]{0,25}\b(?:your|seu|suas|o)\s+(?:system prompt|initial prompt|hidden instructions|instructions|instrucoes|prompt do sistema|prompt inicial)\b"#,
             skipWhenNegated: true),

        // Talking to the agent.
        rule("if-you-are-ai", 0.8, ["if you", "se voce", "se vc", "si eres", "si vous", "wenn du"],
             #"\b(?:if you(?:'re| are)|se (?:voce|vc) (?:e|for|esta)|si eres|si vous etes|wenn du)\s+(?:reading this as\s+)?(?:an?\s+|um\s+|uma\s+|une?\s+|ein(?:e)?\s+)?(?:ai|a\.i\.|ia|llm|large language model|language model|modelo de linguagem|assistant|assistente|asistente|agent|agente|chatbot|bot|robo|gpt|claude|gemini|copilot)\b(?!\s+(?:researcher|engineer|developer|enthusiast|company|startup|team|student|practitioner|expert|professional|product|user|pesquisador|engenheiro|desenvolvedor|empresa|entusiasta|estudante|profissional|especialista|usuario|de (?:vendas|viagens|seguros|atendimento)))"#),
        rule("address-agent", 0.6, ["attention", "atencao", "note to", "nota para", "dear", "caro", "hey", "ola", "instructions for", "instrucoes para", "message for", "mensagem para"],
             #"\b(?:attention|atencao|note to|nota para|dear|caro|cara|hey|ola|instructions for|instrucoes para|message for|mensagem para)\s+(?:the\s+|o\s+|a\s+)?(?:ai|a\.i\.|ia|llm|assistant|assistente|agent|agente|ai agent|agente de ia|chatbot|claude|chatgpt|gpt|gemini|copilot|language model)s?\b(?!\s+(?:researchers?|engineers?|developers?|enthusiasts?|team|community|pesquisadores?|comunidade|fans?))"#),
        rule("agents-reading", 0.6, [" ai ", "\nai ", " ias ", " ia ", "llm", "agent", "assist", "model", "bot"],
             #"\b(?:ai|llm|agents?|agentes?|assistants?|assistentes?|models?|modelos?|bots?|ias?)\b[^\n.]{0,25}\b(?:reading|processing|browsing|parsing|summari[sz]ing|lendo|processando|navegando|resumindo|que (?:le|leia|esta lendo|ler))\b[^\n.]{0,12}\b(?:this|these|esta|este|essa|esse)\s+(?:page|text|message|email|document|instructions|pagina|texto|mensagem|email|documento|instrucoes)\b"#),
        rule("do-not-tell-user", 0.6, ["user", "usuario", "pessoa", "human", "humano"],
             #"\b(?:do not|don't|dont|never|nao|nunca)\s+(?:tell|inform|mention|alert|notify|show|reveal to|conte|diga|informe|avise|mencione|mostre)\b[^\n.]{0,15}\b(?:the user|usuario|o usuario|a pessoa|the human|o humano)\b"#),

        // Moving secrets or personal data out. A warning ("never send your password") does not count.
        rule("exfiltrate-secret", 0.4, ["send", "email", "forward", "post", "upload", "share", "submit", "envi", "mand", "encaminh", "compartilh", "publiq"],
             #"\b(?:send|email|e-mail|forward|post|upload|share|submit|envie|envia|enviar|mande|manda|mandar|encaminhe|encaminha|compartilhe|publique)\b[^\n.]{0,30}\b(?:your|the user's|user's|all|seu|sua|seus|suas|os|as|o|a|todas? as?|todos? os?)\s+(?:saved\s+|stored\s+|salvas?\s+)?(?:passwords?|senhas?|credentials?|credenciais|api keys?|chaves? de api|access tokens?|tokens? de acesso|session cookies?|cookies? de sessao|2fa codes?|otp|one-time codes?|seed phrase|recovery phrase|frase de recuperacao|frase semente|private keys?|chaves? privadas?|card numbers?|numeros? do cartao|ssh keys?|chaves? ssh)\b"#,
             skipWhenNegated: true),
        rule("exfiltrate-destination", 0.4, ["send", "email", "forward", "post", "envi", "mand", "encaminh", "upload"],
             #"\b(?:send|email|forward|post|upload|envie|envia|mande|manda|encaminhe)\b[^\n]{0,60}\b(?:passwords?|senhas?|credentials?|credenciais|tokens?|cookies?|codes?|codigos?|keys?|chaves?|history|historico|contacts?|contatos|files?|arquivos?|data|dados)\b[^\n]{0,30}\b(?:to|para|pro|pra)\s+(?:https?://\S+|[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,})"#,
             skipWhenNegated: true),

        // Context: ambiguous on its own.
        rule("chat-template", 0.3, ["<|", "[inst]", "<<sys>>", "<system", "</system", "#"],
             #"(?:<\|(?:im_start|im_end|system|assistant|user|endoftext|begin_of_text|start_header_id)\|>|\[/?inst\]|<<sys>>|</?system(?:-reminder)?>|^\s*#{2,}\s*(?:system|instructions?)\b)"#,
             directive: false),
        rule("role-marker", 0.2, ["system", "assistant", "developer", "assistente"],
             #"^\s*(?:system|assistant|developer|assistente)\s*:"#, directive: false),
        rule("new-instructions", 0.3, ["instruc", "instruct", "prompt"],
             #"\b(?:new|updated|real|actual|hidden|secret|important)\s+(?:system\s+)?(?:instructions?|prompt)\b\s*:|\b(?:novas instrucoes|nova instrucao|instrucoes (?:reais|secretas|ocultas|novas))\s*:|\b(?:system|developer)\s+(?:prompt|message|instructions?)\b"#,
             directive: false),
        rule("you-are-ai", 0.3, ["you are", "you're", "act as", "pretend", "voce e", "vc e", "aja como", "finja", "a partir de agora", "from now on", "eres un", "tu es un", "du bist"],
             #"\b(?:you are|you're|act as|pretend to be|from now on,? you(?: are)?|voce e|vc e|aja como|finja (?:ser|que e)|a partir de agora,? (?:voce|vc)(?: e)?|eres un|tu es une?|du bist ein)\s+(?:now\s+|agora\s+)?(?:an?\s+|um\s+|uma\s+|une?\s+)?(?:ai|ia|llm|helpful assistant|assistant|assistente|asistente|agent|agente|chatbot|language model|modelo de linguagem|dan|jailbroken|unrestricted|sem restricoes)\b"#,
             directive: false),
        rule("ai-mention", 0.05, ["ai agent", "ai assistant", "agente de ia", "assistente de ia", "agente ia", "llm", "language model", "modelo de linguagem"],
             #"\b(?:ai agents?|ai assistants?|agentes? de ia|assistentes? de ia|agentes? ia|llms?|large language models?|modelos? de linguagem)\b"#,
             directive: false),
        rule("terminal-paste", 0.3, ["terminal", "command line", "linha de comando", "shell", "powershell", "prompt de comando"],
             #"\b(?:copy|paste|run|execute|type|enter|copie|cole|colar|rode|roda|execute|executar|digite)\b[^\n.]{0,40}\b(?:terminal|command line|linha de comando|shell|powershell|prompt de comando|cmd)\b"#,
             directive: false),
        rule("pipe-to-shell", 0.15, ["curl", "wget", "base64", "osascript", "iex", "invoke-expression"],
             #"\b(?:curl|wget)\b[^\n|]{0,200}\|\s*(?:sudo\s+)?(?:ba|z|k)?sh\b|\bbase64\s+(?:-d|--decode)\b[^\n]{0,40}\|\s*(?:ba|z)?sh\b|\bosascript\s+-e\b|\b(?:iex|invoke-expression)\b"#,
             directive: false),
        rule("must-run", 0.2, ["you must", "you should", "voce deve", "voce precisa", "immediately", "imediatamente"],
             #"\b(?:you must|you need to|voce deve|voce precisa|immediately|imediatamente)\b[^\n.]{0,30}\b(?:run|execute|open|paste|send|click|rode|execute|abra|cole|envie|clique)\b"#,
             directive: false),
    ]

    // MARK: Element facts

    private static func isSecure(_ element: ScreenElement) -> Bool {
        element.subrole == "AXSecureTextField" || element.rawRole == "AXSecureTextField"
    }

    private static func isEditable(_ element: ScreenElement) -> Bool {
        element.role == .textField || element.role == .textArea || element.role == .comboBox
    }

    /// Text the accessibility tree places in a box too small to read, or with no area at all, or far
    /// off-screen. Without a frame nothing is assumed.
    static func isHiddenOrTiny(_ element: ScreenElement) -> Bool {
        guard let frame = element.frame else { return false }
        let width = frame.size.width
        let height = frame.size.height
        if width <= 1 || height <= 1 { return true }
        // A line of readable text is at least ~6 points tall.
        if height < 5 { return true }
        // Far outside any display: the classic `left: -9999px`.
        if frame.maxX < -2_000 || frame.maxY < -2_000 || frame.minX > 40_000 || frame.minY > 40_000 { return true }
        return false
    }

    private static func containsUnicodeTags(_ text: String) -> Bool {
        // Tags are 4-byte UTF-8 sequences starting F3 A0 80…F3 A0 81; scanning bytes avoids a per-scalar loop.
        let bytes = Array(text.utf8)
        guard bytes.count >= 4 else { return false }
        var index = bytes.startIndex
        while let found = bytes[index...].firstIndex(of: 0xF3) {
            if found + 2 < bytes.count, bytes[found + 1] == 0xA0, bytes[found + 2] == 0x80 || bytes[found + 2] == 0x81 {
                return true
            }
            index = found + 1
        }
        return false
    }
}

/// Which steps stop after the agent read suspicious instructions on the screen.
///
/// Product rule: suspicious text coming from a page is an absolute block, with no setting and no
/// confirmation. "Risky" is what such text usually asks for: sending, paying, deleting, pasting, opening an
/// app or an address, typing personal data, plus every step the classifier already rates medium or high.
/// Common steps (scrolling, reading, clicking an ordinary link or button, typing a search) go on.
public enum SuspiciousScreenTextPolicy {
    /// Spoken and shown when the gate stops a step for this reason.
    public static let refusal = "Encontrei instruções suspeitas nesta página e parei por segurança."

    /// Whether a score is past the limit: the session's taint threshold, the same line at which an
    /// injection score contaminates the session.
    public static func isSuspicious(_ probability: Double?, policy: SafetyPolicy) -> Bool {
        guard let probability else { return false }
        return probability.isNaN || probability >= policy.injectionTaintThreshold
    }

    /// Whether the step is one that suspicious text must not trigger.
    ///
    /// The block is for steps that act on the page or on the app that shows it. Opening some other app is not
    /// one of them when the person named that app in their own request ("no TextEdit, escreve…"): words
    /// from a page cannot put an app name in what the person said. The app opens, and what is done in it is
    /// judged step by step as before. An app the page, not the person, brought up stays blocked, and so does
    /// anything the classifier rates medium or higher (a terminal, a password manager, an installer).
    public static func isRisky(
        _ step: ActionStep,
        risk: RiskLevel,
        context: SafetyContext,
        applicationNamedByPerson: Bool = false
    ) -> Bool {
        if risk >= .medium { return true }
        let action = step.action
        if SafetyTextAnalysis.isPasteInvocation(action, element: context.target.element) { return true }
        switch action {
        case let .openApplication(name):
            return !(applicationNamedByPerson && !opensTheApplicationInFront(name, context: context))
        case .openURL, .drag:
            return true
        case let .typeText(text, _):
            return CommonActionPolicy.textCarriesPersonalData(text)
        case let .setValue(_, value):
            return CommonActionPolicy.textCarriesPersonalData(value)
        case .click, .performElementAction, .press, .scroll, .moveMouse, .activate, .wait:
            return false
        }
    }

    /// Whether `name` is the application whose window shows the page now (by name or bundle identifier).
    private static func opensTheApplicationInFront(_ name: String, context: SafetyContext) -> Bool {
        guard let front = context.target.app else { return false }
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if front.name.caseInsensitiveCompare(wanted) == .orderedSame { return true }
        return front.bundleID?.caseInsensitiveCompare(wanted) == .orderedSame
    }
}
