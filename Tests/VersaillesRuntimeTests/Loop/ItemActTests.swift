import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The act of a question said back is worth a yes in other words")
struct ItemActTests {
    /// The question about Davi's post, or about the channel of a video. `isAsked`: it shows the act, and not a price or a text.
    private static func act(_ said: String, isAsked: Bool = true) -> ItemAct? {
        for screen in [PostScreens.feed(), PostScreens.video()] {
            guard let request = ItemRequest.read(said), case let .press(item) = ItemButtonFinder(screen).find(request) else { continue }
            return ItemAct(request: request, item: item, isAsked: isAsked)
        }
        return nil
    }

    private static func evaluation(_ approval: VoiceApproval, _ risk: RiskLevel = .medium, reasons: [SafetyReason] = [.send], byVoice: Bool = true) -> SafetyEvaluation {
        SafetyEvaluation(verdict: .confirm, risk: risk, reasons: reasons, summary: "?", requiresPhysicalConfirmation: !byVoice,
                         voiceConfirmationAllowed: byVoice, sessionRememberAllowed: false, voiceApproval: approval)
    }

    private static func read(_ text: String, _ act: ItemAct?, _ evaluation: SafetyEvaluation = evaluation(.alone), terms: [String] = []) -> ConfirmationUtteranceClassification {
        ConfirmationMatcher.classify(text, to: act, evaluation: evaluation, voiceAllowed: evaluation.voiceConfirmationAllowed, expectedTerms: terms)
    }

    /// Whoever could approve with the word on the button still can, and nobody else.
    @Test(arguments: [("Dá RT no post do Davi", "dá RT"), ("Dá RT no post do Davi", "Pode repostar."), ("Dá RT no post do Davi", "retweet it")])
    func fromTheSameVoiceAsBefore(_ request: String, _ answer: String) throws {
        let act = try #require(Self.act(request))
        for approval in [VoiceApproval.byHand, .withTheShortcut, .byName, .alone] {
            for (risk, terms) in [(RiskLevel.medium, []), (.medium, ["enviar"]), (.high, ["enviar"])] {
                let evaluation = Self.evaluation(approval, risk, byVoice: approval != .byHand)
                for origin in [RequestOrigin.typed, .shortcut, .wakePhrase, .openMicrophone] {
                    for (isSilent, isInTheRoom) in [(true, false), (false, true), (false, false)] {
                        for speaker in [RequestSpeaker.person, .caller, .anyone, .loudspeaker] {
                            func approves(_ words: String, _ act: ItemAct?) -> Bool {
                                Self.read(words, act, evaluation, terms: terms) == .approve && SpokenApproval.counts(
                                    origin, inSilence: isSilent, inTheRoom: isInTheRoom, requestedBy: speaker, evaluation: evaluation, words: words, act: act)
                            }
                            #expect(approves(answer, act) == approves("confirmar", nil), "\(approval) \(risk) \(origin) \(isSilent) \(isInTheRoom) \(speaker)")
                        }
                    }
                }
            }
        }
    }

    /// A word of any talk, or the question itself heard back with the name a little wrong: alone in an open microphone, no answer.
    @Test(arguments: [("Se inscreve nesse canal", "segue"), ("Se inscreve nesse canal", "Subscribe."), ("Dá RT no post do Davi", "reposta o post do Davi"),
                      ("Dá RT no post do Davi", "Repostar o post de David Rocha"), ("Dá RT no post do Davi", "Repost the post by Davi Rocha"),
                      ("Se inscreve nesse canal", "pode seguir"), ("Se inscreve nesse canal", "yes, follow"), ("Se inscreve nesse canal", "yes, subscribe"),
                      ("Responde o post do Davi: que lindo", "pode responder"), ("Responde o post do Davi: que lindo", "yes, reply"),
                      ("Comenta no post do Davi: que lindo", "pode comentar")])
    func whatNeedsTheNameOrTheShortcut(_ request: String, _ answer: String) throws {
        let act = try #require(Self.act(request)), evaluation = Self.evaluation(.alone)
        #expect(Self.read(answer, act) == .approve)
        // It says what it approves, which a "sim" does not: at high risk that one is not enough.
        #expect(Self.read(answer, act, Self.evaluation(.alone, .high), terms: ["enviar"]) == .approve)
        #expect(Self.read("sim", act, Self.evaluation(.alone, .high), terms: ["enviar"]) == .nonAuthorizingAffirmative)
        for (origin, counts) in [(RequestOrigin.shortcut, true), (.wakePhrase, true), (.openMicrophone, false)] {
            #expect(SpokenApproval.counts(origin, inSilence: true, requestedBy: .person, evaluation: evaluation, words: answer, act: act) == counts, "\(origin)")
        }
    }

    @Test func aQuestionIsNoAnswerInAnOpenMicrophone() throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        for words in ["Pode repostar?", "Dá RT?", "Retweet it?", "Pode repostar\u{FF1F}"] {
            #expect(!ConfirmationMatcher.isAnswerAlone(words, to: act), "\(words)")
            #expect(ConfirmationMatcher.isAnswer(words, to: act), "\(words)")
        }
    }

    /// Nothing is approved, and nothing else is begun: the question stays.
    @Test(arguments: ["reposta esse post", "pode repostar esse", "repost this one", "yes, retweet this post"])
    func whatMayBeAnotherOneIsNoRequest(_ answer: String) throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        #expect(Self.read(answer, act) == .nonAuthorizingAffirmative)
        #expect(Self.read(answer, nil) == .bargeIn)
    }

    @Test(arguments: ["reposta o post do Caio", "repost the post by Caio", "reposta o segundo post", "curte esse post", "não reposta", "don't retweet it", "abre o Mail"])
    func whatIsAboutSomethingElseIsWhatItWas(_ answer: String) throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        #expect(Self.read(answer, act) == Self.read(answer, nil))
        #expect(Self.read(answer, act) == .bargeIn)
        #expect(!ConfirmationMatcher.isAnswer(answer, to: act))
    }

    @Test func whatRefusesStillDoes() throws {
        let undo = try #require(Self.act("Dá RT no post do Davi").map { act in
            var request = act.request
            request.undoes = true
            return ItemAct(request: request, item: act.item, isAsked: true)
        })
        for words in ["cancela", "não", "cancel", "no"] { #expect(Self.read(words, undo) == .reject, "\(words)") }
        #expect(Self.read("pode desfazer", undo) == .approve)
    }

    /// "Assinar por R$ 20?": to follow is not to pay. What already approved it still does.
    @Test func theActIsNoYesToAnotherQuestion() throws {
        let act = try #require(Self.act("Se inscreve nesse canal", isAsked: false)), paying = Self.evaluation(.byName, reasons: [.payment])
        for words in ["pode seguir", "yes, follow", "segue"] {
            #expect(Self.read(words, act, paying, terms: ["pagar"]) == .nonAuthorizingAffirmative, "\(words)")
            #expect(!ConfirmationMatcher.isAnswerAlone(words, to: act), "\(words)")
        }
        for words in ["pode assinar", "confirmar", "yes, subscribe"] { #expect(Self.read(words, act, paying, terms: ["pagar"]) == .approve, "\(words)") }
    }

    /// "Clicar em “Repostar”?", as of the choice in a menu: nobody knows of which item, so the act keeps the question and begins nothing.
    @Test(arguments: [
        ("Repostar", ["dá RT", "pode repostar", "retweet it", "reposta esse post"]), ("Undo repost", ["pode desfazer", "undo it"]),
        ("Inscrever-se por R$ 20/mês", ["pode se inscrever", "yes, subscribe"]), ("12 respostas. Responder", ["pode responder", "yes, reply"]),
    ])
    func theActOfAButtonBeginsNothing(_ label: String, _ answers: [String]) throws {
        func named(_ label: String) -> ItemAct? {
            PostScreens.screen("Página", [PostScreens.button("b", label, at: 0, 0)]).elements.last.flatMap(ItemAct.init(of:))
        }
        let act = try #require(named(label))
        for words in answers {
            #expect(Self.read(words, act) == .nonAuthorizingAffirmative, "\(words)")
            #expect(Self.read(words, nil) == .bargeIn, "\(words)")
            #expect(ConfirmationMatcher.isAnswerAlone(words, to: act) == ConfirmationMatcher.isAnswerAlone(words, to: nil), "\(words)")
        }
        for words in ["reposta o do Davi", "curte esse post", "não reposta", "abre o Mail"] { #expect(Self.read(words, act) == .bargeIn, "\(words)") }
        #expect(named("Enviar") == nil)
    }

    /// Whatever the words, a hand has to do it.
    @Test func whereNoVoiceCountsTheQuestionStays() throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        for words in ["dá RT", "pode repostar", "reposta esse post"] {
            #expect(Self.read(words, act, Self.evaluation(.byHand, byVoice: false)) == .nonAuthorizingAffirmative, "\(words)")
        }
    }

    // MARK: - The microphone that only hears a stop

    private func answer(_ text: String, aloud: String? = nil, _ act: ItemAct?) -> String? {
        var question = ExpectedAnswer(aloud: aloud)
        question.act = act
        let reading = RequestStopSpotter.reading(of: text, isFinal: true, names: WakePhraseDetector(phrases: ["Versailles"]), question: question)
        guard case let .answer(answer, isOver: true) = reading else { return nil }
        return answer.words
    }

    @Test(arguments: [("pode repostar", "pode repostar"), ("Dá RT.", "Dá RT"), ("Sim. Dá RT", "Dá RT"), ("retweet it", "retweet it"), ("Versailles, dá RT", "dá RT"),
                      ("Versailles, reposta o do Davi", "reposta o do Davi")])
    func itHearsTheAct(_ text: String, _ words: String) throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        #expect(answer(text, act) == words)
        // Of a question about something else they say nothing.
        if words != "pode repostar" { #expect(answer(text, nil) == nil) }
    }

    @Test(arguments: ["Pode repostar?", "ela disse que ele reposta", "reposta o do Davi", "reposta esse post", "dá RT no post do Caio", "não dá RT", "Repostar o post de David Rocha"])
    func andNothingElse(_ text: String) throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        #expect(answer(text, act) == nil)
    }

    /// Whoever asked by name has only this microphone to say it to while the question waits.
    @Test(arguments: [("Versailles, não, o da Débora", "não, o da Débora"), ("Versailles, no, the one by Débora", "no, the one by Débora")])
    func itHearsTheOtherPost(_ text: String, _ words: String) throws {
        let act = try #require(Self.act("Dá RT no post do Davi"))
        #expect(answer(text, act) == words)
        // Of a question about something else it says nothing, and talk names no post.
        #expect(answer(text, nil) == nil)
        for talk in ["Versailles, não, o jogo acabou", "Versailles, no, the game is over"] { #expect(answer(talk, act) == nil, "\(talk)") }
    }

    /// It has a "não" too, and it stops everything.
    @Test(arguments: ["Versailles, não, para", "Versailles, no, stop", "Versailles, não, cancela"])
    func aStopStillStops(_ text: String) {
        var question = ExpectedAnswer(aloud: nil)
        question.act = Self.act("Dá RT no post do Davi")
        #expect(RequestStopSpotter.reading(of: text, isFinal: true, names: WakePhraseDetector(phrases: ["Versailles"]), question: question) == .command(.stop))
    }

    @Test func afterTheQuestionReadAloud() throws {
        let act = try #require(Self.act("Dá RT no post do Davi")), aloud = "Repostar o post de Davi Rocha?"
        #expect(answer("Repostar o post de Davi Rocha dá RT", aloud: aloud, act) == "dá RT")
        #expect(answer("Repostar o post de Davi Rocha", aloud: aloud, act) == nil)
        #expect(answer("Repostar o post de Davi Rocha não dá RT", aloud: aloud, act) == nil)
    }
}
