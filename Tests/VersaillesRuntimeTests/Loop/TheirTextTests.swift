import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Orders about a text, in a field with what the person wrote, in one with nothing, and after a text of the assistant's.
@Suite("Orders about the text there is")
struct TheirTextTests {
    private static func lines(_ texts: String...) -> [Substring] { texts.flatMap { $0.split(separator: "\n") } }
    private static let mine = "Oi Ana, tudo bem? 🌊\nEu disse \u{201C}sim\u{201D} pra feira\u{2026} e vou de noite.\n\nLeva o bolo \u{2014} e um guarda-chuva."

    // MARK: - An order is never the text

    @Test(arguments: [
        ("Escreve mais.", "pt-BR", true), ("escreve mais um pouco", "pt-BR", true), ("Escreva mais.", "pt-BR", true), ("escreve outro", "pt-BR", true),
        ("Escreve de novo.", "pt-BR", false), ("escreve melhor", "pt-BR", false), ("escreve maior", "pt-BR", false),
        ("Write more.", "en-US", true), ("type more", "en-US", true), ("write some more", "en-US", true),
        ("Write it again.", "en-US", false), ("type it again", "en-US", false), ("write it better", "en-US", false),
    ])
    func withNoTextTheOrderIsNotTyped(_ said: String, _ locale: String, _ asks: Bool) async {
        for editor in [EditorOnScreen(), EditorOnScreen(" \n")] {
            let before = editor.text, desk = Desk(editor, texts: ["Nada"])
            #expect(await desk.say(said, locale: locale).isEmpty)
            #expect(editor.text == before && desk.model.requests.isEmpty, "nothing is typed, and no model is asked")
            #expect(desk.notices.contains(asks ? SpokenMessages.writeMoreAboutWhat() : SpokenMessages.noTextToRewrite()), "\(desk.notices)")
        }
    }

    /// The question is one of the assistant's own, and what is said next is its answer.
    @Test(arguments: [("Escreve mais.", "Sobre o mar.", "pt-BR"), ("Write more.", "About the sea.", "en-US")])
    func theAnswerSaysWhatToWrite(_ said: String, _ answer: String, _ locale: String) async throws {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: ["type \"O mar acorda cedo.\" focused\ndone"])
        await desk.say(said, then: answer, locale: locale)
        #expect(editor.text == "O mar acorda cedo.")
        let told = try #require(desk.told(0))
        #expect(told.contains(SpokenMessages.writeMoreAboutWhat()) && told.contains(answer) && told.contains(WritingPlan.hint))
    }

    /// What is dictated still is: with a colon, with quotes, with "digita", and when it only begins like an order.
    @Test(arguments: [
        ("digita mais", "mais"), ("Digita escreve mais", "escreve mais"), ("Escreve: mais", "mais"), ("Escreve \"mais\"", "mais"), ("Escreve mais amor", "mais amor"),
        ("Type: more", "more"), ("Type more coffee", "more coffee"), ("Write \"more\"", "more"),
    ])
    func whatIsDictatedIsTyped(_ said: String, _ typed: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor)
        await desk.say(said)
        #expect(editor.text.trimmingCharacters(in: CharacterSet(charactersIn: ".\"")) == typed)
    }

    /// In a field of one line, or one that is not read, the model decides with the field.
    @Test func whatIsNotAnEditorIsForTheModel() async {
        let line = EditorOnScreen.Field(key: "line", role: .textField, rawRole: "AXTextField", label: "Nome", frame: Rect(x: 0, y: 0, width: 300, height: 24), text: "Ana")
        let editor = EditorOnScreen(others: [line]), desk = Desk(editor, plans: ["done"])
        editor.focus(on: "line")
        await desk.say("Escreve mais.")
        #expect(editor.text(in: "line") == "Ana" && desk.model.requests.count == 1)
    }

    // MARK: - The person's own text

    private struct Change: Sendable, CustomTestStringConvertible {
        var said: String, locale: String, new: String
        var testDescription: String { said }
    }
    /// The model writes plain quotes, dots and dashes. The person's text has others, and keeps them.
    private static func asTheyWrite(_ text: String) -> String {
        ["sim", "yes"].reduce(text) { $0.replacingOccurrences(of: "\"\($1)\"", with: "\u{201C}\($1)\u{201D}") }
            .replacingOccurrences(of: "...", with: "\u{2026}").replacingOccurrences(of: "--", with: "\u{2014}")
    }
    private static let changes = [
        Change(said: "Corrige o texto.", locale: "pt-BR", new: "Oi, Ana, tudo bem? 🌊\nEu disse \"sim\" pra feira... e vou de noite.\n\nLeve o bolo -- e um guarda-chuva."),
        Change(said: "Deixa mais formal.", locale: "pt-BR", new: "Prezada Ana, tudo bem?\nConfirmei a minha presença na feira e irei à noite.\n\nPor favor, leve o bolo e um guarda-chuva."),
        Change(said: "Traduz isso pro inglês.", locale: "pt-BR", new: "Hi Ana, how are you? 🌊\nI said \"yes\" to the fair... and I'm going at night.\n\nBring the cake -- and an umbrella."),
        Change(said: "Mais curto.", locale: "pt-BR", new: "Oi Ana, vou à feira de noite. Leva o bolo."),
        Change(said: "Make it friendlier.", locale: "en-US", new: "Oi Aninha, tudo ótimo? 🌊\nEu disse \"sim\" pra feira, claro, e vou de noite!\n\nLeva o bolo -- e um guarda-chuva, viu?"),
        Change(said: "Shorter.", locale: "en-US", new: "Oi Ana, vou à feira de noite."),
    ]

    /// What they asked to be another gives way to the new one, whole: no second version, and nothing around it changes.
    @Test(arguments: changes) private func theNewVersionTakesThePlaceOfTheirs(_ change: Change) async throws {
        let editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [change.new])
        await desk.say(change.said, locale: change.locale)
        #expect(editor.text == Self.asTheyWrite(change.new))
        #expect(desk.asked.isEmpty && desk.model.requests.count == 1)
        #expect(try #require(desk.told(0)).contains(Self.mine), "the model reads the text as it is")
        editor.undo()
        #expect(editor.text == Self.mine, "one Command-Z brings it back")
    }

    /// One after another, each on what the last one left.
    @Test func oneVersionIsLeftOfTheirsToo() async throws {
        let english = Self.changes[2].new, short = "Hi Ana, I'm going at night.", editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [english, short, Self.mine])
        await desk.say("Agora em inglês.")
        await desk.say("Mais curto.")
        #expect(editor.text == short)
        #expect(try #require(desk.told(1)).contains(Self.asTheyWrite(english)))
        await desk.say("Não, em português mesmo.")
        #expect(editor.text == Self.mine && desk.model.requests.count == 3)
    }

    @Test(arguments: [("Traduz isso pro inglês.", "pt-BR"), ("Translate it into English.", "en-US")])
    func onlyWhatIsSelectedChanges(_ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: ["Bring the cake"])
        editor.select("Leva o bolo")
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.mine.replacingOccurrences(of: "Leva o bolo", with: "Bring the cake"))
        let told = try #require(desk.told(0))
        #expect(told.contains("Leva o bolo") && !told.contains("guarda-chuva"), "and nothing else of theirs is sent")
    }

    /// More of their text comes after the paragraph they are in, and what they wrote stays.
    @Test(arguments: [("Escreve mais.", "pt-BR"), ("Continua o texto.", "pt-BR"), ("mais um parágrafo", "pt-BR"), ("Write more.", "en-US"), ("Keep writing.", "en-US")])
    func theirTextGoesOn(_ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(Self.mine, corrections: .none), desk = Desk(editor, texts: ["Chego às oito.", "Até lá."])
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.mine, "Chego às oito."))
        #expect(try #require(desk.told(0)).contains(Self.mine))
        // What was typed is the assistant's; what was there is not.
        await desk.say(locale == "pt-BR" ? "Refaz." : "Redo it.", locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.mine, "Até lá."))
    }

    /// Half of it gone, with nobody asking for that: once more, and then nothing changes.
    @Test func aVersionThatLosesSomeOfItIsNotTyped() async throws {
        let half = "Oi, Ana, tudo bem?", whole = Self.changes[0].new
        let editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [half, whole, half, half])
        await desk.say("Corrige o texto.")
        #expect(editor.text == Self.asTheyWrite(whole) && desk.model.requests.count == 2)
        #expect(try #require(desk.told(1)).contains("todas as linhas"))
        editor.change { _ in Self.mine }
        await desk.say("Deixa o texto mais formal.")
        #expect(editor.text == Self.mine && desk.model.requests.count == 4)
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()))
    }

    /// One line of a list, one sentence of a paragraph, and most of what they only call a summary: once more, and then nothing changes.
    @Test(arguments: [
        ("Corrige o texto.", "pt-BR", "Reunião com Ana às 10h.\nReunião com Bia às 11h.\nReunião com Caio às 15h.", "Reunião com Ana às 10h.\nReunião com Bia às 11h."),
        ("Fix the text.", "en-US", "Buy milk\nBuy bread\nBuy eggs", "Buy milk\nBuy bread"),
        ("Corrige o resumo.", "pt-BR", mine, "Oi, Ana, tudo bem?"), ("Fix the summary.", "en-US", mine, "Oi, Ana, tudo bem?"), ("Corrige esse texto curto.", "pt-BR", mine, "Oi, Ana, tudo bem?"),
        ("Traduz o resumo pro inglês.", "pt-BR", mine, "Hi Ana, how are you?"), ("Traduz o texto.", "pt-BR", "Pão\nLeite\nOvos\nCafé\nArroz\nFeijão\nSal\nAzeite", "Bread\nMilk\nEggs\nCoffee\nRice\nBeans\nSalt"),
        ("Corrige o texto.", "pt-BR", "Cheguei cedo. A barraca estava fechada. O Rui trouxe as sacolas. Vendemos tudo. Volto sábado.", "Cheguei cedo. A barraca estava fechada. O Rui trouxe as sacolas."),
        ("Fix the text.", "en-US", "I got there early. The stall was closed. Rui brought the bags. We sold it all. Back on Saturday.", "I got there early. The stall was closed. Rui brought the bags."),
        // The part that was asked for, and none of the rest.
        ("Encurta a última frase.", "pt-BR", "Cheguei cedo. A barraca estava fechada. Vendemos tudo antes do meio-dia, e o Rui trouxe mais.", "Vendemos tudo cedo."),
        ("Shorten the last sentence.", "en-US", "I got there early. The stall was closed. We sold it all before noon, and Rui brought more.", "We sold it all early."),
        ("Resume o segundo parágrafo.", "pt-BR", "Cheguei cedo.\n\nA barraca estava fechada, e o Rui trouxe as sacolas.\n\nVolto sábado.", "O Rui trouxe as sacolas."),
    ])
    func nothingIsLostWithNobodyAsking(_ said: String, _ locale: String, _ text: String, _ short: String) async throws {
        let editor = EditorOnScreen(text), desk = Desk(editor, texts: [short, short])
        await desk.say(said, locale: locale)
        #expect(editor.text == text && desk.model.requests.count == 2)
        #expect(try #require(desk.told(1)).contains(locale == "pt-BR" ? "todas as linhas" : "every line"))
        #expect(desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
    }

    /// What is wrong in it is asked for by its name, and it is the text that changes.
    @Test(arguments: [
        ("Corrige os erros.", "pt-BR"), ("Corrige a ortografia.", "pt-BR"), ("Revisa o texto.", "pt-BR"), ("Arruma o texto.", "pt-BR"), ("Fix the typos.", "en-US"), ("Fix the grammar.", "en-US"),
        ("Proofread the text.", "en-US"),
    ])
    func whatIsWrongInItIsPutRight(_ said: String, _ locale: String) async throws {
        let new = Self.changes[0].new, editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [new])
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.asTheyWrite(new) && desk.model.requests.count == 1)
        #expect(try #require(desk.told(0)).contains(Self.mine))
    }

    /// A line that announces the text, a fence and quotes around it are the model's, and are not typed. The ones in the text are.
    @Test(arguments: [
        ("Aqui está o texto corrigido:\n\n%", "pt-BR"), ("Claro! Segue a versão revisada:\n%", "pt-BR"), ("Texto corrigido:\n%", "pt-BR"), ("**Texto corrigido:** %", "pt-BR"),
        ("Here's the corrected text:\n\n%", "en-US"), ("Corrected version:\n%", "en-US"), ("```\n%\n```", "en-US"), ("```text\n%\n```", "pt-BR"), ("\u{201C}%\u{201D}", "pt-BR"),
        ("Aqui está a versão corrigida:\n\n```\n%\n```", "pt-BR"), ("Here is the text: \u{AB}%\u{BB}", "en-US"),
    ])
    func whatIsAroundTheNewVersionIsNotTyped(_ reply: String, _ locale: String) async {
        let old = "A gente vamos amanha cedo.\nLeva o bolo.", new = "A gente vai amanhã cedo.\nLeva o bolo."
        let editor = EditorOnScreen(old), desk = Desk(editor, texts: [reply.replacingOccurrences(of: "%", with: new)])
        await desk.say(locale == "pt-BR" ? "Corrige o texto." : "Fix the text.", locale: locale)
        #expect(editor.text == new && desk.model.requests.count == 1)
    }

    /// Theirs, however much they look like the model's.
    @Test(arguments: [
        ("Segue o texto da ata:\nabrimos as nove", "Segue o texto da ata:\nAbrimos às nove"), ("Compras:\npao e leite", "Compras:\nPão e leite"), ("Compras\npao e leite", "Compras:\nPão e leite"),
        ("\"Oi\", disse ela. \"tchau\"", "\"Oi\", disse ela. \"Tchau\""), ("\"oi, ana\"", "\"Oi, Ana\""), ("```\nlet a = 1 // teste\n```", "```\nlet a = 1 // Teste\n```"),
        ("aqui vai a lista\npao e leite", "Aqui vai a lista:\nPão e leite"), ("nota de amanha: levar o bolo", "Nota de amanhã: levar o bolo"),
        ("Oi, disse ela. E depois: tchau", "\"Oi\", disse ela. E depois: \"tchau\""),
    ])
    func whatIsTheirsIsTypedAsItIs(_ old: String, _ new: String) async {
        let editor = EditorOnScreen(old, corrections: .none), desk = Desk(editor, texts: [new])
        await desk.say("Corrige o texto.")
        #expect(editor.text == new)
    }

    /// What they asked to put around it, or on top of it, is not the model's.
    @Test func whatWasAskedForIsNotTakenOff() {
        for (said, new) in [
            ("Deixa o texto entre aspas.", "\u{201C}Levar o bolo.\u{201D}"), ("Put the text in quotes.", "\"Levar o bolo.\""), ("Põe o título Nova lista.", "Nova lista:\nLevar o bolo."),
            ("Add a title: New list", "New list:\nLevar o bolo."), ("Deixa como bloco de código.", "```\nLevar o bolo.\n```"),
        ] { #expect(BareText.read(new, for: "Levar o bolo.", asked: said) == new) }
        #expect(BareText.read("Aqui está o texto com o título:\n\nNova lista\nLevar o bolo.", for: "Levar o bolo.", asked: "Põe o título Nova lista.") == "Nova lista\nLevar o bolo.")
    }

    /// A sign that only some font draws is of the text, and is no key. The gate types none of them, so the text stays whole, as it was, and
    /// never without its sign.
    @Test func aSignOfAFontStays() async {
        let old = "O preço do \u{F8FF} subiu amanha.", editor = EditorOnScreen(old), desk = Desk(editor, texts: ["O preço do \u{F8FF} subiu amanhã."])
        await desk.say("Corrige o texto.")
        #expect(editor.text == old && desk.steps.allSatisfy { $0.outcome != .success } && !desk.notices.filter { $0 != "Escrevendo" && $0 != "Writing" }.isEmpty, "\(desk.notices) \(desk.steps)")
        #expect(DirectWriteText.cleaned("a\u{F700}b\u{F747}c\u{F748}\u{E000}\u{7}", atStart: true) == "abc\u{F748}\u{E000}")
    }

    /// One that did not come to its end takes the place of nothing, whatever was asked for: a shorter text says nothing of what it lost.
    /// Every service says it in its own way, and one of them by saying nothing.
    @Test(arguments: [
        ("Deixa mais curto.", "pt-BR"), ("Resume esse texto.", "pt-BR"), ("Corrige o texto.", "pt-BR"), ("Make it shorter.", "en-US"), ("Summarize this text.", "en-US"),
    ])
    func aVersionThatStoppedShortTakesThePlaceOfNothing(_ said: String, _ locale: String) async {
        func sse(_ lines: String...) -> ScriptedSSEHTTPTransport { ScriptedSSEHTTPTransport(steps: [.text(lines.map { "data: \($0)\n\n" }.joined())]) }
        func gemini(_ reason: String?) -> GeminiGenerator {
            let end = reason.map { #","finishReason":"\#($0)""# } ?? ""
            return GeminiGenerator(configuration: .init(model: "test"), transport: sse(#"{"candidates":[{"content":{"parts":[{"text":"Oi Ana, vou à"}]}\#(end)}]}"#))
        }
        func compatible(_ reason: String) -> OpenAICompatibleGenerator {
            OpenAICompatibleGenerator(configuration: .ollama(model: "test"), transport: sse(
                #"{"choices":[{"index":0,"delta":{"content":"Oi Ana, vou à"},"finish_reason":"\#(reason)"}]}"#, "[DONE]"))
        }
        let cut: [any GeneratorProvider] = [gemini("MAX_TOKENS"), gemini("OTHER"), gemini(nil), compatible("length"), compatible("content_filter")]
        for (index, model) in cut.enumerated() {
            let editor = EditorOnScreen(Self.mine), desk = Desk(editor, generator: model)
            await desk.say(said, locale: locale)
            #expect(editor.text == Self.mine && editor.sent.isEmpty, "\(index)")
            #expect(desk.notices.contains { $0 == SpokenMessages.textModelFailure(DirectTextCut()) }, "\(index): \(desk.notices)")
        }
    }

    /// An excuse in the place of the new version is no version.
    @Test func anExcuseTakesThePlaceOfNothing() async {
        let excuse = "Não recebi o texto. Cole o conteúdo aqui para eu corrigir.", editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [excuse])
        #expect(await desk.say("Corrige o texto.") == [excuse])
        #expect(editor.text == Self.mine)
    }

    /// A secret in the field goes in no request, and what may be a sound of this Mac changes nothing.
    @Test func whatMayNotLeaveOrMayBeNobodyChangesNothing() async {
        let secret = "Oi Ana, a chave é sk-ant-api03-" + String(repeating: "Ab3", count: 30), held = EditorOnScreen(secret), first = Desk(held, plans: ["done"], texts: ["Outro"])
        await first.say("Corrige o texto.")
        #expect(held.text == secret && first.model.requests.allSatisfy { !WritingByVoiceTests.Model.says($0).contains("Ab3Ab3") })
        let heard = EditorOnScreen(Self.mine), second = Desk(heard, plans: ["done", "done"], texts: ["Outro", "Outro"])
        for said in ["Mais curto.", "Traduz o texto pro inglês."] { await second.say(said, origin: .openMicrophone, overSound: true) }
        #expect(heard.text == Self.mine && second.model.requests.allSatisfy { !WritingByVoiceTests.Model.says($0).contains("guarda-chuva") })
    }

    /// Said near the Mac, it is still the person asking for it, and Undo brings the old one back. Words that may be for somebody else change nothing.
    @Test func theOpenMicrophoneChangesTheirTextUnlessInDoubt() async {
        let new = Self.changes[3].new
        for inDoubt in [false, true] {
            let editor = EditorOnScreen(Self.mine), desk = Desk(editor, texts: [new])
            await desk.say("Versailles, deixa o texto mais curto.", origin: .openMicrophone, inDoubt: inDoubt)
            #expect(desk.asked.isEmpty && editor.text == (inDoubt ? Self.mine : new), "\(desk.asked) \(desk.steps) \(editor.text)")
        }
    }

    /// The person goes on writing while the model does: a line put below stays there, and with one changed in the middle nothing is typed.
    @Test func whatTheyWriteMeanwhileStays() async {
        final class Late: GeneratorProvider, @unchecked Sendable {
            let id = ProviderID(rawValue: "test"), displayName = "Test", kind = ProviderKind.generator
            let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
            let editor: EditorOnScreen, change: @Sendable (String) -> String
            init(_ editor: EditorOnScreen, _ change: @escaping @Sendable (String) -> String) { (self.editor, self.change) = (editor, change) }
            func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
                editor.change(change)
                return AsyncThrowingStream {
                    $0.yield(.textDelta("Oi Ana, vou à feira."))
                    $0.yield(.finished(GenerationUsage(model: "test", total: .zero, wasCut: false)))
                    $0.finish()
                }
            }
        }
        let below = EditorOnScreen(Self.mine)
        await Desk(below, generator: Late(below) { $0 + "\nE a chave do portão." }).say("Mais curto.")
        #expect(below.text == "Oi Ana, vou à feira.\nE a chave do portão.")
        let inside = EditorOnScreen(Self.mine), desk = Desk(inside, generator: Late(inside) { $0.replacingOccurrences(of: "de noite", with: "de manhã") })
        await desk.say("Mais curto.")
        #expect(inside.text == Self.mine.replacingOccurrences(of: "de noite", with: "de manhã"))
        #expect(desk.notices.last == SpokenMessages.textChangedMeanwhile() && desk.steps.allSatisfy { $0.outcome != .success })
    }

    // MARK: - Beside a text of the assistant's

    private static let poem = "O mar acorda cedo\ne chama a lua para dançar.", letter = "O relatório de maio atrasou, me desculpa aí."

    /// With something of theirs selected, "melhora isso" is about that, and the text typed before stays as it is.
    @Test(arguments: [("Melhora isso.", "pt-BR"), ("Deixa mais formal.", "pt-BR"), ("Traduz isso.", "pt-BR"), ("Improve it.", "en-US"), ("Make it more formal.", "en-US")])
    func withSomethingElseSelectedItsOwnTextStays(_ said: String, _ locale: String) async throws {
        let new = "Peço desculpas pelo atraso do relatório de maio.", editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, new])
        await desk.say(locale == "pt-BR" ? "Escreva um poema." : "Write a poem.", locale: locale)
        editor.change { $0 + "\n\n" + Self.letter }
        editor.select(Self.letter)
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines(Self.poem, new))
        #expect(try #require(desk.told(1)).contains(Self.letter) && desk.told(1)?.contains("chama a lua") == false)
    }

    /// Named, or with only the cursor in the field, it is still the assistant's text.
    @Test func namedItIsStillItsOwn() async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, "A chuva desce a rua\ne lava o chão."])
        await desk.say("Escreva um poema.")
        editor.change { $0 + "\n\n" + Self.letter }
        editor.select(Self.letter)
        await desk.say("Faz o poema mais alegre.")
        #expect(Self.lines(editor.text) == Self.lines("A chuva desce a rua\ne lava o chão.", Self.letter))
    }

    // MARK: - A text typed in pieces

    private struct Pieces: Sendable, CustomTestStringConvertible {
        var locale: String, said: [String], list: String, plan: String, whole: String, short: String
        var testDescription: String { locale }
    }
    private static let pieces = [
        Pieces(locale: "pt-BR", said: ["Faz uma lista do que levar pra praia.", "Põe protetor também.", "Mais curto."], list: "Toalha\nChapéu\nÁgua gelada\nCadeira",
               plan: "press cmd+down\ntype \"Protetor solar\" focused\ndone", whole: "Toalha\nChapéu\nÁgua gelada\nCadeira\nProtetor solar", short: "Toalha\nProtetor solar"),
        Pieces(locale: "en-US", said: ["Make a list of what to take to the beach.", "Add sunscreen.", "Make it shorter."], list: "Towel\nHat\nCold water\nBeach chair",
               plan: "press cmd+down\ntype \"\\nSunscreen\" focused\ndone", whole: "Towel\nHat\nCold water\nBeach chair\nSunscreen", short: "Towel\nSunscreen"),
    ]

    /// What is added right below the assistant's own text is of that text: "mais curto" is about both.
    @Test(arguments: pieces, ["", "Lista da casa"]) private func whatIsAddedToItsOwnTextIsOneTextWithIt(_ talk: Pieces, _ mine: String) async throws {
        let editor = EditorOnScreen(mine), desk = Desk(editor, plans: [talk.plan], texts: [talk.list, talk.short])
        await desk.say(talk.said[0], locale: talk.locale)
        await desk.say(talk.said[1], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.whole))
        await desk.say(talk.said[2], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines(mine, talk.short))
        let told = try #require(desk.told(desk.model.requests.count - 1))
        #expect(Self.lines(talk.whole).allSatisfy(told.contains) && !told.contains("Lista da casa"))
    }

    /// "Desfaz" takes the last step alone, and what is left is still the assistant's text.
    @Test(arguments: pieces) private func undoingTheLastPieceLeavesTheFirst(_ talk: Pieces) async throws {
        let editor = EditorOnScreen("Lista da casa"), desk = Desk(editor, plans: [talk.plan], texts: [talk.list, "Toalha"])
        await desk.say(talk.said[0], locale: talk.locale)
        await desk.say(talk.said[1], locale: talk.locale)
        await desk.say(talk.locale == "pt-BR" ? "Desfaz." : "Undo.", locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines("Lista da casa", talk.list))
        await desk.say(talk.said[2], locale: talk.locale)
        #expect(Self.lines(editor.text) == Self.lines("Lista da casa", "Toalha"))
        let told = try #require(desk.told(desk.model.requests.count - 1))
        #expect(told.contains(talk.list) && !told.contains("Lista da casa"))
    }

    /// A line of the person's between the two keeps them apart, and so does asking for another text.
    @Test func whatIsBetweenThemOrAskedForAsAnotherKeepsThemApart() async {
        let talk = Self.pieces[0], editor = EditorOnScreen()
        let desk = Desk(editor, plans: ["press cmd+down\ntype \"\\nProtetor solar\" focused\ndone"], texts: [talk.list, "Bloqueador"])
        await desk.say(talk.said[0])
        editor.change { $0.trimmingCharacters(in: .newlines) + "\nLigar pra Ana" }
        await desk.say(talk.said[1])
        await desk.say(talk.said[2])
        #expect(Self.lines(editor.text) == Self.lines(talk.list, "Ligar pra Ana", "Bloqueador"))
        let other = EditorOnScreen(corrections: .none), second = Desk(other, texts: [Self.poem, talk.list, talk.short])
        await second.say("Escreva um poema.")
        await second.say("Escreva uma lista do que levar pra praia.")
        await second.say("Mais curto.")
        #expect(Self.lines(other.text) == Self.lines(Self.poem, talk.short))
    }

    // MARK: - The model's excuses

    /// They go to the pill, and the field stays as it was, whoever wrote them.
    @Test(arguments: [("", "pt-BR"), (mine, "pt-BR"), (mine, "en-US")]) func anExcuseIsForThePill(_ mine: String, _ locale: String) async {
        let excuse = locale == "pt-BR" ? "Não encontro nenhum conteúdo anterior nesta conversa para resumir. Se você colar o texto aqui, eu faço o parágrafo."
            : "I don't see any earlier text in our conversation. If you paste it here, I'll write the paragraph."
        let writer = EditorOnScreen(mine), first = Desk(writer, texts: [excuse])
        #expect(await first.say(locale == "pt-BR" ? "Escreva um parágrafo sobre a feira." : "Write a paragraph about the fair.", locale: locale) == [excuse])
        #expect(writer.text == mine && first.model.requests.count == 1)
        let planner = EditorOnScreen(mine), second = Desk(planner, plans: ["type \"\(excuse)\" focused\ndone"])
        #expect(await second.say(locale == "pt-BR" ? "Agora faz um parágrafo resumindo o que tá aí em cima." : "Now write a paragraph summing up what is above.", locale: locale) == [excuse])
        #expect(planner.text == mine && second.model.requests.count == 1)
    }

    /// One that asks something waits for the answer.
    @Test func anExcuseThatAsksIsAQuestion() async throws {
        let question = "Sobre qual tema você quer que eu escreva o texto?", editor = EditorOnScreen(corrections: .none)
        let desk = Desk(editor, plans: ["type \"O mar acorda cedo.\" focused\ndone"], texts: [question])
        #expect(await desk.say("Escreva um texto.", then: "Sobre o mar.").isEmpty)
        #expect(desk.notices.contains(question) && editor.text == "O mar acorda cedo.")
        #expect(try #require(desk.told(1)).contains(question) && desk.told(1)?.contains("Sobre o mar.") == true)
    }

    // MARK: - "Refaz", as it is heard

    @Test(arguments: [("E faz.", "pt-BR"), ("Re faz", "pt-BR"), ("Refaça.", "pt-BR"), ("re-faz", "pt-BR"), ("Re do.", "en-US"), ("Redo.", "en-US")])
    func aRedoHeardAsSomethingElseWritesItAgain(_ said: String, _ locale: String) async throws {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, "A chuva desce a rua\ne lava o chão."])
        await desk.say(locale == "pt-BR" ? "Escreva um poema." : "Write a poem.", locale: locale)
        await desk.say(said, locale: locale)
        #expect(Self.lines(editor.text) == Self.lines("A chuva desce a rua\ne lava o chão."))
        #expect(try #require(desk.told(1)).hasSuffix(locale == "pt-BR" ? "Refaz" : "Redo it") || !["E faz.", "Re faz", "re-faz", "Re do."].contains(said))
    }

    /// With no text before, two minutes after it, or with anything else said, it is what it says.
    @Test func onlyRightAfterATextAndWithNothingElse() async {
        for (said, wait) in [("E faz.", 200), ("E faz o jantar.", 20), ("E faz mais café.", 20)] {
            let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: ["done"], texts: [Self.poem, "Outro"])
            await desk.say("Escreva um poema.")
            await desk.say(said, after: .seconds(wait))
            #expect(Self.lines(editor.text) == Self.lines(Self.poem), "\(said)")
        }
        let alone = EditorOnScreen(Self.letter), desk = Desk(alone, plans: ["done"], texts: ["Outro"])
        await desk.say("E faz.")
        #expect(alone.text == Self.letter)
    }

    /// After "desfaz" it is the command that does again what was undone.
    @Test(arguments: ["Refaz.", "E faz."]) func afterAnUndoItIsTheCommand(_ said: String) async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [Self.poem, "Outro"])
        await desk.say("Escreva um poema.")
        await desk.say("Desfaz.")
        await desk.say(said)
        #expect(desk.model.requests.count == 1 && desk.steps.contains { HostSystem.current == .windows ? $0.line == "press cmd+y" : $0.line.contains("cmd+shift+z") || $0.line.contains("shift+cmd+z") }, "\(desk.steps)")
    }
}
