import Foundation
import VersaillesCore
import VersaillesProviders

/// Short sentences the person reads on the pill or hears, in the language of the system.
///
/// Portuguese when the first preferred language is Portuguese, English otherwise (the two languages the
/// app speaks). The language list is a parameter so a test does not depend on the machine it runs on.
public enum SpokenMessages: Sendable {
    public static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
    }

    /// "Ajustes › Provedores", by what each system calls the app's settings. In English they are "Settings" on both.
    private static func providersPage(_ system: HostSystem) -> String { "\(SystemNames.on(system).settings) › Provedores" }

    /// The keys that take the last change back, as they are written and as they are said.
    private static func undoKeys(_ system: HostSystem, isSpoken: Bool = false) -> String {
        switch system {
        case .mac: isSpoken ? "Command Z" : "⌘Z"
        case .windows, .linux: isSpoken ? "Control Z" : "Ctrl+Z"
        }
    }

    /// The approved element changed, or something else came over it, before the click: nothing was done.
    public static func targetChanged(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "A janela mudou enquanto eu ia clicar. Tente de novo."
            : "The window changed while I was about to click. Try again."
    }

    /// The first Esc while a request runs: stopping takes a second Esc within the window (Esc is not taken from
    /// other apps on one press), and the pill says so while that window is open (test 5.1, 21/12/2026).
    public static func pressEscapeAgainToStop(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Aperte Esc de novo para parar" : "Press Esc again to stop"
    }

    /// A drag was interrupted halfway and given up (Esc, pointer back to where it began, then released).
    public static func dragStopped(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Parei o arraste no meio." : "I stopped the drag halfway."
    }

    /// The result pressed for something asked by name. The title comes from the page: it is only shown.
    public static func playing(title: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let shown = shortened(title, maxCharacters: 60)
        return isPortuguese(preferredLanguages) ? "Tocando: \(shown)" : "Playing: \(shown)"
    }

    /// Several videos or songs in view may be the one asked for: nothing is pressed until the person says which. The first
    /// `naming` are named.
    static func whichToPlay(_ titles: [String], naming: Int, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages)
        let named = titles.prefix(naming).map { "“\(shortened($0, maxCharacters: 40))”" }
        guard Set(named).count == named.count else { return pt ? "Qual deles?" : "Which one?" }
        let all = named + (titles.count > naming ? [pt ? "outro" : "another one"] : [])
        return pt ? "Qual deles: \(joined(all, last: "ou"))?" : "Which one: \(joined(all, last: "or"))?"
    }

    /// No result of the search says anything like what was asked for: the list stays open.
    static func searchOpenedWhichOne(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Abri a pesquisa. Qual deles?" : "I opened the search. Which one?"
    }

    /// Several installed apps answer to the name equally well: nothing opens until the person says which.
    public static func chooseApplication(
        options: [FastPathApplication],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let names = options.map(\.displayName)
        if isPortuguese(preferredLanguages) { return "Qual: \(joined(names, last: "ou"))?" }
        return "Which one: \(joined(names, last: "or"))?"
    }

    /// The name asked for matches no installed app: nothing is clicked and no model is asked.
    public static func applicationNotFound(
        name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = shortened(name, maxCharacters: 60)
        return isPortuguese(preferredLanguages)
            ? "Não achei o app “\(shown)”."
            : "I could not find the app “\(shown)”."
    }

    /// Asked to close an app that is not running: said, and the app stays closed.
    public static func applicationNotRunning(
        name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = shortened(name, maxCharacters: 60)
        return isPortuguese(preferredLanguages)
            ? "O app “\(shown)” não está aberto."
            : "The app “\(shown)” is not open."
    }

    /// An address with a scheme other than http and https is never opened.
    public static func unsupportedAddress(
        scheme: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        _ = scheme
        return isPortuguese(preferredLanguages)
            ? "Só abro endereços de site (http e https)."
            : "I only open web addresses (http and https)."
    }

    /// The sentence that answers an open request the FastPath settled without an action.
    public static func clarification(
        _ clarification: FastPathClarification,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch clarification {
        case let .chooseApplication(_, options):
            return chooseApplication(options: options, preferredLanguages: preferredLanguages)
        case let .applicationNotFound(name):
            return applicationNotFound(name: name, preferredLanguages: preferredLanguages)
        case let .applicationNotRunning(name):
            return applicationNotRunning(name: name, preferredLanguages: preferredLanguages)
        case let .unsupportedAddress(scheme):
            return unsupportedAddress(scheme: scheme, preferredLanguages: preferredLanguages)
        case let .confirmApplication(_, application):
            return chooseApplication(options: [application], preferredLanguages: preferredLanguages)
        }
    }

    /// Why the decision model gave no answer for a request only it or a text model could route.
    public enum DecisionProblem: Equatable, Sendable {
        /// No readable key for a decision model.
        case notConfigured
        /// One is saved, and the system did not let it be read.
        case unreadableKey(SecretAccessProblem)
        /// There is a key, and the person chose local mode.
        case localMode
        case timedOut
        case rateLimited
        case refusedKey
        case openCode(OpenCodeRefusal)
        case failed

        /// What a failed decision call means for the person: a limit and a refused key have their own sentence.
        init(failure error: Error) {
            if let refusal = OpenCodeRefusal(error) {
                self = .openCode(refusal)
                return
            }
            switch error as? VersaillesError {
            case .http(429, _): self = .rateLimited
            case .http(401, _), .http(403, _): self = .refusedKey
            default: self = .failed
            }
        }
    }

    /// A request with several steps, or text to write, and no text model to plan it.
    public static func needsTextModel(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        appText("Para esse pedido eu preciso de um modelo de texto (ChatGPT, Claude ou Gemini). Conecte um em \(providersPage(system)).",
                "For this request I need a text model (ChatGPT, Claude or Gemini). Connect one in Settings › Providers.",
                preferredLanguages: preferredLanguages)
    }

    /// "Me conta uma piada", with no text model connected.
    public static func talkNeedsTextModel(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        appText("Para conversar eu preciso de um modelo de texto: conecte um em \(providersPage(system)).",
                "To chat I need a text model: connect one in Settings › Providers.",
                preferredLanguages: preferredLanguages)
    }

    /// A search or a page was opened locally, and finishing needs a text model that is not connected.
    public static func openedButNeedsTextModel(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        appText("Abri a busca, mas para terminar preciso de um modelo de texto (ChatGPT, Claude ou Gemini). Clique no que quiser ou conecte um em \(providersPage(system)).",
                "I opened the search, but to finish I need a text model (ChatGPT, Claude or Gemini). Click the one you want, or connect one in Settings › Providers.",
                preferredLanguages: preferredLanguages)
    }

    /// Nothing is assembled without a decision model, so this is what is missing whatever text model is connected.
    public static func needsDecisionKey(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        appText("Falta a chave de decisão. Adicione uma do Jev, Gemini, OpenCode ou QuebraGalho em \(providersPage(system)).",
                "The decision key is missing. Add one from Jev, Gemini, OpenCode, or QuebraGalho in Settings › Providers.",
                preferredLanguages: preferredLanguages)
    }

    public static func localModeOnly(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        // There the switch is on the page itself.
        if system != .mac {
            return appText("O modo local só faz comandos simples. Desligue-o em \(providersPage(system)).",
                           "Local mode only runs simple commands. Turn it off in Settings › Providers.",
                           preferredLanguages: preferredLanguages)
        }
        return appText("O modo local só faz comandos simples. Desligue-o em \(providersPage(system)) › Decisão.",
                       "Local mode only runs simple commands. Turn it off in Settings › Providers › Decision.",
                       preferredLanguages: preferredLanguages)
    }

    /// The first step of a compound request ran; the rest needs a text model that is not connected.
    /// `missingDecision`: no decision model either, which comes first.
    public static func restNeedsTextModel(
        firstStep: Action,
        remainder: String?,
        missingDecision: DecisionProblem? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages,
        on system: HostSystem = .current
    ) -> String {
        let portuguese = isPortuguese(preferredLanguages)
        let done: String
        if case let .openApplication(name) = firstStep {
            done = portuguese ? "Abri o \(name)." : "I opened \(name)."
        } else {
            done = portuguese ? "Fiz o primeiro passo." : "I did the first step."
        }
        if let missingDecision {
            return "\(done) " + decisionUnavailable(missingDecision, preferredLanguages: preferredLanguages, on: system)
        }
        let rest = remainder.map { " (“\(shortened($0, maxCharacters: 80))”)" } ?? ""
        return portuguese
            ? "\(done) Para fazer o resto\(rest), conecte um modelo de texto (ChatGPT, Claude ou Gemini) em \(providersPage(system))."
            : "\(done) To do the rest\(rest), connect a text model (ChatGPT, Claude or Gemini) in Settings › Providers."
    }

    /// The decision model gave no answer and no text model can take over.
    public static func decisionUnavailable(
        _ problem: DecisionProblem,
        preferredLanguages: [String] = Locale.preferredLanguages,
        on system: HostSystem = .current
    ) -> String {
        let portuguese = isPortuguese(preferredLanguages)
        switch problem {
        case .notConfigured:
            return needsDecisionKey(preferredLanguages: preferredLanguages, on: system)
        case let .unreadableKey(problem):
            return problem.message(preferredLanguages: preferredLanguages, on: system)
        case .localMode:
            return localModeOnly(preferredLanguages: preferredLanguages, on: system)
        case .timedOut:
            return portuguese
                ? "O modelo de decisão demorou demais para responder. Tente de novo; com um modelo de texto conectado, eu teria outro caminho."
                : "The decision model took too long to answer. Try again; with a text model connected I would have another way."
        case .rateLimited:
            return portuguese
                ? "O modelo de decisão atingiu o limite de uso. Espere um minuto e tente de novo; se continuar, o limite do dia pode ter acabado."
                : "The decision model hit its usage limit. Wait a minute and try again; if it keeps happening, today's limit may be used up."
        case .refusedKey:
            return portuguese
                ? "O modelo de decisão recusou a chave. Confira a chave em \(providersPage(system))."
                : "The decision model refused the key. Check the key in Settings › Providers."
        case let .openCode(refusal):
            return openCodeRefusal(refusal, preferredLanguages: preferredLanguages, on: system)
        case .failed:
            return portuguese
                ? "O modelo de decisão não respondeu. Confira a conexão e a chave em \(providersPage(system))."
                : "The decision model did not answer. Check the connection and the key in Settings › Providers."
        }
    }

    /// A spoken yes that does not count. Return does not answer: it would go to the app in front.
    /// `shortcut` and `saying` are nil when no words approve the question, or no shortcut can be held.
    public static func howToConfirm(
        shortcut: String?, saying words: String?, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let portuguese = isPortuguese(preferredLanguages)
        guard let shortcut, let words else {
            return portuguese ? "Para confirmar, clique no botão" : "To confirm, click the button"
        }
        return portuguese ? "Clique no botão ou segure \(shortcut) e diga “\(words)”"
            : "Click the button, or hold \(shortcut) and say “\(words)”"
    }

    /// A yes that would count after the name.
    public static func howToConfirm(calling name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Clique no botão ou diga “\(name), confirmar”" : "Click the button, or say “\(name), confirm”"
    }

    /// Under a question that a voice can answer: the two buttons, in the words they show, after the name when it takes one.
    public static func answerByVoice(after name: String? = nil, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let call = name.map { "\($0), " } ?? ""
        return isPortuguese(preferredLanguages) ? "Diga “\(call)confirmar” ou “cancelar”" : "Say “\(call)confirm” or “cancel”"
    }

    /// Under a question that a voice answers only with the shortcut held.
    public static func answerWithTheShortcut(
        _ shortcut: String, saying words: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        isPortuguese(preferredLanguages) ? "Segure \(shortcut) e diga “\(words)”" : "Hold \(shortcut) and say “\(words)”"
    }

    /// The answer came after the question's time was over.
    public static func questionExpired(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O tempo da pergunta acabou; nada foi feito. Peça de novo."
            : "The question timed out and nothing was done. Ask again."
    }

    /// The microphone opened for a request, and nobody spoke.
    public static func heardNoRequest(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não ouvi nenhum pedido. Segure o atalho e fale de novo."
            : "I didn't hear a request. Hold the shortcut and speak again."
    }

    /// Somebody spoke, and no words came of it.
    public static func requestNotUnderstood(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não entendi o pedido. Tente de novo." : "I didn't understand the request. Try again."
    }

    /// Neither the end of the speech nor its words came in ``InvocationConfiguration/speechLimit``.
    public static func transcriptionSilent(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "A transcrição não respondeu. Tente de novo." : "Transcription didn't respond. Try again."
    }

    /// The shortcut was held to answer and the microphone did not open.
    public static func answerUnheard(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O microfone não abriu; clique no botão" : "The microphone did not open; click the button"
    }

    /// The text model answered, but with nothing that is an action (prose, a refusal): nothing was done.
    /// A question about the person's own things (a spreadsheet, a message) that the screen does not answer.
    public static func notFoundOnTheScreen(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não achei isso na tela." : "I couldn't find that on the screen."
    }

    public static func plannerGaveNoAction(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        isPortuguese(preferredLanguages)
            ? "O modelo de texto respondeu sem nenhuma ação que eu possa fazer. Tente de novo ou escolha um modelo maior em \(providersPage(system))."
            : "The text model answered without any action I can take. Try again or pick a larger model in Settings › Providers."
    }

    /// The first answer was `done` and nothing was done: the request was not understood, with the words that were heard, so
    /// a mishearing shows itself.
    public static func requestNotUnderstood(
        heard: String, preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        let shown = shortened(heard.trimmingCharacters(in: .whitespacesAndNewlines), maxCharacters: 60)
        guard !shown.isEmpty else { return notARequest(.nothingHeard, preferredLanguages: preferredLanguages, on: system) }
        return isPortuguese(preferredLanguages)
            ? "Não entendi o pedido “\(shown)”. Não fiz nada."
            : "I didn't understand the request “\(shown)”. I did nothing."
    }

    /// OpenCode answered, and what is missing is in the person's account.
    public static func openCodeRefusal(
        _ refusal: OpenCodeRefusal, preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        switch refusal {
        case .noBalance:
            appText("O OpenCode está sem saldo da API. Adicione crédito em opencode.ai/console ou, se você assina o Go, escolha “Plano Go” em \(providersPage(system)).",
                    "OpenCode has no API balance. Add credit at opencode.ai/console or, if you subscribe to Go, choose “Go Plan” in Settings › Providers.",
                    preferredLanguages: preferredLanguages)
        case .goLimit:
            appText("O plano Go do OpenCode chegou ao limite de uso. Espere ele renovar ou escolha “Saldo da API” em \(providersPage(system)).",
                    "The OpenCode Go plan reached its usage limit. Wait for it to renew or choose “API Balance” in Settings › Providers.",
                    preferredLanguages: preferredLanguages)
        case .modelOff:
            appText("Este modelo está desligado na sua conta do OpenCode. Ligue-o em opencode.ai/console, na página do Go, ou escolha outro em \(providersPage(system)).",
                    "This model is turned off in your OpenCode account. Turn it on at opencode.ai/console, on the Go page, or choose another in Settings › Providers.",
                    preferredLanguages: preferredLanguages)
        }
    }

    /// Why the text model gave no plan, for the pill. Nil for an error that is not the model's
    /// (the caller keeps its own wording). Never quotes the server's message: it can echo anything.
    public static func textModelFailure(
        _ error: Error,
        preferredLanguages: [String] = Locale.preferredLanguages,
        on system: HostSystem = .current
    ) -> String? {
        let pt = isPortuguese(preferredLanguages)
        if let timedOut = error as? TextModelTimedOut {
            let seconds = max(1, Int(timedOut.limit.components.seconds))
            switch timedOut.phase {
            case .firstText:
                return pt
                    ? "O modelo de texto demorou demais para responder (\(timedOut.providerName), mais de \(seconds) s). Tente de novo ou escolha um modelo mais rápido em \(providersPage(system))."
                    : "The text model took too long to answer (\(timedOut.providerName), over \(seconds) s). Try again or pick a faster model in Settings › Providers."
            case .stalled:
                return pt
                    ? "O modelo de texto parou de responder no meio do plano (\(timedOut.providerName)). Tente de novo ou escolha outro modelo em \(providersPage(system))."
                    : "The text model stopped answering halfway through the plan (\(timedOut.providerName)). Try again or pick another model in Settings › Providers."
            }
        }
        if let error = error as? ClaudeCodeError {
            return error.message(preferredLanguages: preferredLanguages, on: system)
        }
        if error is DirectTextCut {
            return pt
                ? "O texto novo parou antes do fim, e nada mudou. Tente de novo."
                : "The new text stopped before its end, and nothing was changed. Try again."
        }
        if let refusal = OpenCodeRefusal(error) {
            return openCodeRefusal(refusal, preferredLanguages: preferredLanguages, on: system)
        }
        guard let error = error as? VersaillesError else { return nil }
        switch error {
        case .timeout:
            return pt
                ? "O modelo de texto demorou demais para responder. Tente de novo ou escolha um modelo mais rápido em \(providersPage(system))."
                : "The text model took too long to answer. Try again or pick a faster model in Settings › Providers."
        case .http(401, _), .http(403, _):
            return pt
                ? "O modelo de texto recusou a chave. Confira a chave em \(providersPage(system))."
                : "The text model refused the key. Check the key in Settings › Providers."
        case .http(402, _):
            return pt
                ? "O modelo de texto recusou o pedido por falta de créditos ou de plano. Confira a sua conta do provedor."
                : "The text model refused the request for lack of credits or plan. Check your provider account."
        case .http(404, _):
            return pt
                ? "O modelo de texto escolhido não existe para essa chave. Confira o nome do modelo em \(providersPage(system))."
                : "The chosen text model does not exist for this key. Check the model name in Settings › Providers."
        case .http(429, _):
            return pt
                ? "O modelo de texto atingiu o limite. Espere um minuto; se continuar, tente amanhã ou use outro modelo."
                : "The text model hit its limit. Wait a minute; if it keeps happening, try tomorrow or use another model."
        case let .http(status, _) where (500...599).contains(status):
            return modelDown(pt, system)
        case .providerUnavailable:
            return modelDown(pt, system)
        case .network:
            return pt
                ? "Não consegui falar com o modelo de texto. Confira sua conexão com a internet."
                : "I could not reach the text model. Check your internet connection."
        case .decoding:
            return pt
                ? "O modelo de texto mandou uma resposta que não consegui ler. Tente de novo ou escolha outro modelo em \(providersPage(system))."
                : "The text model sent an answer I could not read. Try again or pick another model in Settings › Providers."
        case .invalidInput:
            // The plan parser gives up on an answer made of lines that are not actions.
            return pt
                ? "O modelo de texto respondeu num formato que não sei seguir. Tente de novo ou escolha outro modelo em \(providersPage(system))."
                : "The text model answered in a format I cannot follow. Try again or pick another model in Settings › Providers."
        case .http, .cancelled, .unsupported, .missingCapability, .permissionDenied, .system, .elementNotFound:
            return nil
        }
    }

    private static func modelDown(_ portuguese: Bool, _ system: HostSystem) -> String {
        portuguese
            ? "O modelo de texto está fora do ar agora (o serviço respondeu com erro). Tente de novo ou escolha outro modelo em \(providersPage(system))."
            : "The text model is down right now (the service answered with an error). Try again or pick another model in Settings › Providers."
    }

    /// Why a spoken or typed request ended with nothing done, for a turn the person started on purpose.
    public enum NotARequestReason: Sendable {
        /// Nothing usable was heard (a sound, one short word).
        case nothingHeard
        /// It began a command and stopped ("abre o").
        case incomplete
        /// It did not read as a request to the assistant.
        case notACommand
    }

    /// The pill's answer when the request was set aside without any action: never silence.
    public static func notARequest(
        _ reason: NotARequestReason,
        preferredLanguages: [String] = Locale.preferredLanguages,
        on system: HostSystem = .current
    ) -> String {
        let pt = isPortuguese(preferredLanguages), names = SystemNames.on(system)
        switch reason {
        case .nothingHeard:
            return pt
                ? "Não ouvi um pedido. Segure o atalho e diga o que fazer, por exemplo: “abre o \(names.notes)”."
                : "I did not hear a request. Hold the shortcut and say what to do, for example: “open \(names.englishNotes)”."
        case .incomplete:
            return pt
                ? "O pedido ficou pela metade. Diga de novo, inteiro, por exemplo: “abre o \(names.notes)”."
                : "The request was cut short. Say it again in full, for example: “open \(names.englishNotes)”."
        case .notACommand:
            return pt
                ? "Não entendi isso como um pedido. Comece pelo que fazer, por exemplo: “abre o \(names.notes) e escreve…”."
                : "I did not take that as a request. Start with what to do, for example: “open \(names.englishNotes) and write…”."
        }
    }

    /// A volume request: the action contract has no volume keys yet, so nothing can be done.
    /// The app the request opened did not come to the front in time, so its shortcut was not sent anywhere.
    public static func openedApplicationNotInFront(
        _ name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        isPortuguese(preferredLanguages)
            ? "O app \(name) não ficou na frente a tempo, então não usei o atalho. Tente de novo."
            : "\(name) did not come to the front in time, so I did not use the shortcut. Try again."
    }

    /// The text model stopped while its text was being typed: part of it is on the screen.
    /// What the pill says while text is written straight into the item the request created: short, in the
    /// system's language.
    public static func writing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Escrevendo" : "Writing"
    }

    /// "Escreva nas notas", with the text there as it was written.
    static func alreadyWritten(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Já está escrito aqui." : "It is already written here."
    }

    /// "Escreve mais", with no text to go on with.
    static func writeMoreAboutWhat(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Escrever mais sobre o quê?" : "Write more about what?"
    }

    /// "Escreve de novo", with no text there.
    static func noTextToRewrite(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não achei nenhum texto para reescrever. Clique no texto e peça de novo."
            : "I found no text to rewrite. Click the text and ask again."
    }

    static func textTooLongToChange(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Esse texto é grande demais para eu mudar de uma vez. Selecione um trecho e peça de novo."
            : "That text is too long for me to change at once. Select a part of it and ask again."
    }

    /// The new version left out part of what the person wrote, twice.
    static func newTextLeftSomeOut(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "A nova versão perdia parte do seu texto, então não mexi nele. Tente pedir de outro jeito."
            : "The new version left out part of your text, so I did not change it. Try asking another way."
    }

    /// The Return meant for a field of a bar would have fallen in the text.
    static func returnNotSent(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        let key = SystemNames.on(system).returnKey
        return isPortuguese(preferredLanguages)
            ? "Não apertei \(key): o cursor já tinha voltado para o texto, e ele seria apagado."
            : "I didn't press \(key): the cursor was already back in the text, which would have been erased."
    }

    /// The new version is the text there is: there was nothing to correct, or the part they named is not in it.
    static func nothingToChange(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não achei nada para mudar no texto." : "I found nothing to change in the text."
    }

    /// What the new text was to take the place of is not there as it was read.
    static func textChangedMeanwhile(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "O texto mudou enquanto eu escrevia, então não mexi nele. Peça de novo."
            : "The text changed while I was writing, so I left it as it is. Ask again."
    }

    /// The screen changed while a text was typed over, so half of the new one is there. `isSpoken`: a voice does not read the sign of the key.
    static func stoppedHalfway(
        isSpoken: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        let undo = undoKeys(system, isSpoken: isSpoken)
        return isPortuguese(preferredLanguages)
            ? "Parei no meio da troca. \(undo) traz o texto de antes."
            : "I stopped halfway through. \(undo) brings the old text back."
    }

    /// Said beside the new text, which is on the pill: in that box its line break could send it.
    static func newTextToCopy(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não mexi no seu texto: ali, pular linha poderia enviar. O novo está aqui para você copiar."
            : "I left your text as it is: a new line there could send it. The new one is here for you to copy."
    }

    /// The model ran out of room in a text that is new. What it wrote stays.
    static func textStoppedShort(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "O texto parou antes do fim. Diga “continua” para eu seguir dali."
            : "The text stopped before its end. Say “continue” and I'll go on from there."
    }

    public static func directWriteStopped(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Comecei a escrever, mas o modelo de texto parou de responder. Confira o que ficou escrito."
            : "I started writing, but the text model stopped answering. Check what was written."
    }

    /// What the pill says after a web search opened in the browser because the screen could not be read.
    /// What the pill says to "dá play" when nothing on the screen offers to play: it plays already.
    public static func alreadyPlaying(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Já está tocando" : "It is already playing"
    }

    /// The screen already shows what was asked for (full screen, a paused video).
    public static func alreadySo(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Já está assim." : "It is already like that."
    }

    public static func noCaptions(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Este vídeo não tem legenda." : "This video has no captions."
    }

    public static func captionsButtonNotFound(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não achei o botão de legenda." : "I could not find the captions button."
    }

    public static func searchedInBrowser(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Pesquisei no navegador" : "Searched in the browser"
    }

    /// The app in front could not be read (it may be Versailles itself), so there is nothing to plan from.
    public static func noScreenToPlan(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não consegui ler a janela em frente. Clique no app que você quer usar e peça de novo."
            : "I could not read the window in front. Click the app you want to use and ask again."
    }

    /// The request asked to fill in data Versailles never types (M16): said before the question or at the end,
    /// so whoever confirms knows the rest of the form stays empty. "Não preencho senha nem cartão."
    public static func withheldData(
        _ kinds: [WithheldRequestData.Kind],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        guard !kinds.isEmpty else { return nil }
        let portuguese = isPortuguese(preferredLanguages)
        let names = kinds.map { kind -> String in
            switch kind {
            case .password: portuguese ? "senha" : "passwords"
            case .card: portuguese ? "cartão" : "cards"
            case .cpf: "CPF"
            case .payment: portuguese ? "dados de pagamento" : "payment details"
            }
        }
        return portuguese
            ? "Não preencho \(joined(names, last: "nem"))."
            : "I don't fill in \(joined(names, last: "or"))."
    }

    /// A step failed and nothing after it worked, yet the plan ended with `done` (M13): never "Pronto" over
    /// that. `reason` is the failed step's own words for the person, when there are any.
    public static func requestNotFinished(
        reason: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let portuguese = isPortuguese(preferredLanguages)
        let lead = portuguese ? "Não consegui terminar o pedido." : "I couldn't finish the request."
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return lead }
        // The step's message already says it did not work ("Não consegui concluir essa ação."): one sentence.
        let alreadyFailure = portuguese
            ? reason.hasPrefix("Não ")
            : ["I couldn", "I could not", "I can't", "I didn't", "I won't"].contains { reason.hasPrefix($0) }
        return alreadyFailure ? reason : lead + " " + reason
    }

    /// The plan wrote into an item that was already open when the request asked for a new one (M8), and the
    /// one new round did not make the item first: nothing was written.
    public static func newItemNotCreated(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não consegui criar o item novo, então não escrevi no que já estava aberto."
            : "I couldn't create the new item, so I didn't write into the one already open."
    }

    /// The tab asked to close by name was pressed, and the screen does not show it in front: nothing was closed.
    public static func tabNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não consegui confirmar que essa aba ficou na frente, então não fechei nada."
            : "I couldn't confirm that tab came to the front, so I didn't close anything."
    }

    /// The tab chosen in the app's tab search did not show in the window's title.
    public static func tabSwitchNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não consegui confirmar que essa aba ficou na frente."
            : "I couldn't confirm that tab came to the front."
    }

    /// The app's list of open tabs was read and none answers to the name.
    public static func tabNotFound(
        name: String, said: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        isPortuguese(preferredLanguages)
            ? "Não achei a aba \(asSaid(name, in: said))."
            : "I couldn't find the \(shortened(name, maxCharacters: 60)) tab."
    }

    /// A close by name that tabs with different titles answer to: none is closed.
    public static func tabAmbiguous(
        name: String, said: String, closing: Bool = true, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        isPortuguese(preferredLanguages)
            ? "Há mais de uma aba \(asSaid(name, in: said)); \(closing ? "não fechei nenhuma" : "diga o título dela")."
            : "More than one tab matches \(shortened(name, maxCharacters: 60)); \(closing ? "I closed none" : "say its title")."
    }

    /// Asked to close something by a name that neither the page in front, nor another tab of its window, nor an open app has.
    public static func nothingOpenByThatName(
        _ name: String, said: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = asSaid(name, in: said, quotesOnly: true)
        return isPortuguese(preferredLanguages)
            ? "Não achei nenhuma aba desta janela nem app aberto com o nome \(shown). Não fechei nada."
            : "I found no tab in this window and no open app called \(shown). I closed nothing."
    }

    /// The name with the article and the spelling the person's request had ("do Brasil"), or quoted.
    private static func asSaid(_ name: String, in said: String, quotesOnly: Bool = false) -> String {
        let words = said.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .punctuationCharacters) }
        let plain = words.map { TextNormalizer.normalize($0) }
        let wanted = TextNormalizer.words(TextNormalizer.normalize(name))
        if !wanted.isEmpty, plain.count >= wanted.count {
            for start in 0...(plain.count - wanted.count) where Array(plain[start..<start + wanted.count]) == wanted {
                let spelled = shortened(words[start..<start + wanted.count].joined(separator: " "), maxCharacters: 60)
                if !quotesOnly, start > 0, ["de", "da", "do", "das", "dos"].contains(plain[start - 1]) {
                    return "\(words[start - 1].lowercased()) \(spelled)"
                }
                return "“\(spelled)”"
            }
        }
        return "“\(shortened(name, maxCharacters: 60))”"
    }

    /// The model asked for a step more times than the request: it ran as many as were asked, and the person can ask for more.
    public static func repeatedOnce(times: Int = 1, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard times == 1 else {
            return isPortuguese(preferredLanguages)
                ? "Fiz isso \(times) vezes, como você pediu. Se era para repetir mais, peça de novo."
                : "I did that \(times) times, as you asked. If you wanted more, ask again."
        }
        return isPortuguese(preferredLanguages)
            ? "Fiz isso uma vez só. Se era para repetir, peça de novo."
            : "I did that only once. If you wanted it repeated, ask again."
    }

    /// The text was written into a field, and right after it the field did not hold it (N3): it lost the focus or
    /// cleared itself. Starts with "Não consegui", so the end of the turn says it as it is (M13).
    public static func textNotKept(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Não consegui deixar o texto no campo: ele ficou vazio ou não mudou."
            : "I couldn't keep the text in the field: it ended up empty or unchanged."
    }

    /// A window asked to one side of the screen, where neither the application nor this macOS has the command.
    static func windowNotPlaced(
        _ half: WindowHalf, preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        let pt = isPortuguese(preferredLanguages)
        let side = half == .left ? (pt ? "esquerda" : "left") : (pt ? "direita" : "right")
        return switch system {
        case .mac:
            pt ? "Não deu pra pôr a janela na \(side): este app ou esta versão do macOS não tem esse comando no menu Janela."
                : "I couldn't put the window on the \(side): this app or this version of macOS has no such command in the Window menu."
        // There it is not a command of a menu, so nothing is said about why.
        case .windows:
            pt ? "Não deu pra pôr a janela na \(side)." : "I couldn't put the window on the \(side)."
        case .linux:
            pt ? "Não deu pra pôr a janela na \(side): este programa não deixa." : "I couldn't put the window on the \(side): this program doesn't allow it."
        }
    }

    // MARK: - One item, deleted

    /// "Apaguei a nota “Mercado”. Ela está em “Apagadas Recentemente”." `place`: where the window says that deleted things stay, as it calls it.
    /// `canUndo`: the application offers to take it back. `messages`: how many went, of a line that stood for a whole conversation; zero when nobody
    /// knows how many. `isForGood`: it was in such a place already, and is nowhere now. `isSpoken`: what was read from the screen is only drawn, since a
    /// voice is heard by whoever is near.
    static func itemDeleted(
        _ kind: AskedDeletion.Kind?, name: String?, messages: Int? = nil, place: String?, canUndo: Bool = false, isForGood: Bool = false, isSpoken: Bool = false,
        preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        let pt = isPortuguese(preferredLanguages), noun = (kind ?? .item).portuguese
        if isForGood || isSpoken {
            let what = itemDeleted(kind, name: isSpoken ? nil : name, messages: messages, isSpoken: isSpoken, portuguese: pt)
            return pt ? "Apaguei \(isForGood ? "para sempre " : "")\(what)." : "Deleted \(what)\(isForGood ? what.contains(", ") && messages != nil && !isSpoken ? ", forever" : " forever" : "")."
        }
        let kept = place.map { pt ? " \(noun.hasPrefix("a ") ? "Ela" : "Ele") está em “\($0)”." : " It is in “\($0)”." }
            ?? (canUndo ? pt ? " \(undoKeys(system)) traz de volta." : " \(undoKeys(system)) brings it back." : "")
        return (pt ? "Apaguei " : "Deleted ") + itemDeleted(kind, name: name, messages: messages, isSpoken: false, portuguese: pt) + "." + kept
    }

    /// "A conversa “Fatura”, com 3 mensagens".
    private static func itemDeleted(_ kind: AskedDeletion.Kind?, name: String?, messages: Int?, isSpoken: Bool, portuguese pt: Bool) -> String {
        let all = isSpoken ? "" : messages.map { count in
            count > 1 ? pt ? ", com \(count) mensagens" : ", with \(count) messages" : pt ? ", com todas as mensagens dela" : ", with all of its messages"
        } ?? ""
        return deletedItem(messages == nil ? kind : .called("conversa"), name, portuguese: pt) + all
    }

    static func itemNotDeleted(_ kind: AskedDeletion.Kind?, name: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages), what = deletedItem(kind, name, portuguese: pt)
        return pt ? "Não consegui apagar \(what)." : "I couldn't delete \(what)."
    }

    /// The application asks something of its own before it deletes.
    static func itemAskedAboutByItsApplication(_ app: AppRef, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O app \(app.shownName(english: false)) pediu uma confirmação: responda na janela dele."
            : "\(app.shownName(english: true)) is asking you to confirm: answer in its window."
    }

    /// Not called by a name that holds something private.
    private static func deletedItem(_ kind: AskedDeletion.Kind?, _ name: String?, portuguese: Bool) -> String {
        let what = kind ?? .item
        let shown = name.flatMap { PrivacyRedactor().redactText($0).text == $0 ? " “\(shortened($0, maxCharacters: 60))”" : nil } ?? ""
        return (portuguese ? what.portuguese : "the \(what.english)") + shown
    }

    // MARK: - One item of the screen

    /// "Curti o post de Débora Lima." `item` is `ItemRequest.item(named:…)`.
    static func itemDone(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages)
        return switch (request.action, request.undoes) {
        case (.like, false): pt ? "Curti \(item)." : "Liked \(item)."
        case (.like, true): pt ? "Tirei a curtida: \(item)." : "Unliked \(item)."
        case (.save, false): pt ? "Salvei \(item)." : "Saved \(item)."
        case (.save, true): pt ? "Tirei \(item) dos itens salvos." : "Removed \(item) from saved items."
        case (.repost, false): pt ? "Repostei \(item)." : "Reposted \(item)."
        case (.repost, true): pt ? "Desfiz o repost: \(item)." : "Undid the repost of \(item)."
        case (.comment, _): pt ? "Publiquei sua resposta: \(item)." : "Posted your reply to \(item)."
        case (.follow, false): pt ? "Agora você segue \(item)." : "You now follow \(item)."
        case (.follow, true): pt ? "Você deixou de seguir \(item)." : "You no longer follow \(item)."
        }
    }

    /// After "não, o de baixo": what was done on another one was taken back. `wrong` is empty when it has no name.
    static func itemMoved(_ request: ItemRequest, _ item: String, from wrong: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages), done = String(itemDone(request, item, preferredLanguages: preferredLanguages).dropLast())
        guard !wrong.isEmpty else { return pt ? "\(done), e desfiz no outro." : "\(done), and undid the other one." }
        return pt ? "\(done), e desfiz no de \(wrong)." : "\(done), and undid the one by \(wrong)."
    }

    /// Whether `text` only lets the person know that there was nothing to do, or nowhere to do it: it answers no question.
    static func isNotice(_ text: String) -> Bool {
        if [alreadyPlaying(), alreadySo(), noCaptions(), notFoundOnTheScreen()].contains(text) { return true }
        return ItemRequest.Action.allCases.contains { action in
            [false, true].contains { undoes in
                let around = itemAlreadySo(ItemRequest(action: action, undoes: undoes), "\n").components(separatedBy: "\n")
                return around.count == 1 ? text == around[0] : text.hasPrefix(around[0]) && text.hasSuffix(around[1])
            }
        }
    }

    /// Pressing again would take it back, so nothing was pressed.
    static func itemAlreadySo(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages)
        return switch (request.action, request.undoes) {
        case (.like, false): pt ? "Já está curtido." : "It's already liked."
        case (.like, true): pt ? "Não está curtido." : "It isn't liked."
        case (.save, false): pt ? "Já está salvo." : "It's already saved."
        case (.save, true): pt ? "Não está nos itens salvos." : "It isn't in your saved items."
        case (.repost, false): pt ? "Você já repostou." : "You already reposted it."
        case (.repost, true): pt ? "Você não repostou esse." : "You haven't reposted it."
        case (.comment, _): pt ? "Já está publicado." : "It's already posted."
        case (.follow, false): pt ? "Você já segue \(item)." : "You already follow \(item)."
        case (.follow, true): pt ? "Você não segue \(item)." : "You don't follow \(item)."
        }
    }

    /// The same, when part of the page was not read: only what other people see is in doubt then (`ItemButtonFinder.mayBeAnother`).
    static func itemSeenAlreadySo(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if isPortuguese(preferredLanguages) { return "Você \(request.undoes ? "não" : "já") repostou \(item). Pode haver outro." }
        return "\(request.undoes ? "You haven't reposted" : "You already reposted") \(item). There may be another one."
    }

    /// Several items fit as well: nothing is pressed until the person says which.
    static func chooseItem(_ names: [(name: String, isPerson: Bool)], preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages)
        guard Set(names.map(\.name)).count == names.count, names.allSatisfy({ !$0.name.isEmpty }) else {
            return pt ? "Há mais de um igual na tela. Diga a posição, como “o primeiro” ou “o segundo”."
                : "There's more than one like that on the screen. Say its place, like “the first” or “the second”."
        }
        let shown = names.map { item in
            let name = shortened(item.name, maxCharacters: 40)
            return item.isPerson ? (pt ? "o de \(name)" : "the one by \(name)") : "“\(name)”"
        }
        return pt ? "Qual: \(joined(shown, last: "ou"))?" : "Which one: \(joined(shown, last: "or"))?"
    }

    /// The person said which one, and it is not on the screen any more, or has nothing to press.
    static func chosenItemGone(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Esse não está mais na tela. Não fiz nada." : "That one is no longer on the screen. I did nothing."
    }

    /// The only button that would do it charges for it, so it was not pressed. `button` is shown with its price. Not `isKnown`: it only may,
    /// as "Subscribe" on a page where others say "Follow".
    static func itemCharges(_ button: ScreenElement, isKnown: Bool = true, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let name = PrivacyRedactor().redactText(ConfirmationQuestion.shownName(of: button) ?? "").text
        guard isKnown else {
            return isPortuguese(preferredLanguages)
                ? "Só achei “\(name)”, que pode ser pago, então não cliquei. Se quiser mesmo, diga “clica em” e o nome dele."
                : "I only found “\(name)”, which may be paid, so I didn't click it. If you do want it, say “click” and its name."
        }
        return isPortuguese(preferredLanguages)
            ? "O botão “\(name)” é pago, então não cliquei. Se quiser mesmo, diga “clica em” e o nome dele."
            : "The “\(name)” button is paid, so I didn't click it. If you do want it, say “click” and its name."
    }

    /// The button was pressed and the screen has not changed in the time it usually takes.
    static func itemNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Cliquei no botão, mas a tela ainda não mostrou a mudança. Confira antes de repetir."
            : "I clicked the button, but the screen hasn't shown the change yet. Check before asking again."
    }

    static func commentLacksText(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Diga o comentário junto: “comenta nesse post, que lindo”."
            : "Say the comment along with it: “comment on this post, so nice”."
    }

    static func repostChoiceMissing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Cliquei em repostar, mas não vi a opção de confirmar. Confira na tela."
            : "I clicked repost, but didn't see the option to confirm. Check the screen."
    }

    static func replyFieldMissing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O campo da resposta não apareceu. Não escrevi nada."
            : "The reply field didn't show up. I wrote nothing."
    }

    static func replyFieldTaken(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "O campo da resposta já tem um texto. Não mexi nele."
            : "The reply field already has text in it. I left it alone."
    }

    static func replyNotPublished(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Escrevi a resposta, mas não publiquei: não achei o botão de publicar pronto."
            : "I wrote the reply but didn't post it: I couldn't find the post button ready."
    }

    private static func shortened(_ text: String, maxCharacters: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters else { return trimmed }
        return String(trimmed.prefix(maxCharacters - 1)) + "…"
    }

    private static func joined(_ names: [String], last conjunction: String) -> String {
        guard let final = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " \(conjunction) " + final
    }
}
